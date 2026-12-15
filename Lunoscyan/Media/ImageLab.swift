// SPDX-License-Identifier: Apache-2.0
import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import AVFoundation
import UIKit

/// Every adjustment of the editor; also the "auto" recipe applied to new glasses photos.
struct EditParams: Codable, Equatable {
    var autoEnhance = true      // Apple's automatic exposure / color / face-aware adjustments
    var denoise = 0.02          // 0…0.1
    var sharpen = 0.4           // 0…2
    var upscale = false         // 2× resample for small BLE photos
    var docCorrect = false      // find the page / sheet and flatten it (homework)
    var docBoost = false        // whiten paper, darken ink
    var exposure = 0.0          // -2…2 EV
    var contrast = 1.0          // 0.5…1.5
    var saturation = 1.0        // 0…2
    var vibrance = 0.0          // -1…1
    var warmth = 0.0            // -1 cool … 1 warm
    var filter = "none"         // see ImageLab.filters

    static let auto = EditParams()
    static let homework = EditParams(autoEnhance: true, denoise: 0.03, sharpen: 0.8, upscale: false,
                                     docCorrect: true, docBoost: true)
    static let none = EditParams(autoEnhance: false, denoise: 0, sharpen: 0)
}

/// On-device computational imaging: no upload, works offline.
enum ImageLab {
    static let filters: [(id: String, name: String)] = [
        ("none", "原图"), ("CIPhotoEffectChrome", "鲜艳"), ("CIPhotoEffectInstant", "拍立得"),
        ("CIPhotoEffectProcess", "冷调"), ("CIPhotoEffectTransfer", "暖调"), ("CIPhotoEffectFade", "褪色"),
        ("CIPhotoEffectTonal", "灰阶"), ("CIPhotoEffectMono", "黑白"), ("CIPhotoEffectNoir", "黑色电影"),
        ("film", "胶片"), ("cinema", "电影青橙"),
    ]

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    // MARK: Photos

    static func load(_ data: Data) -> CIImage? {
        CIImage(data: data, options: [.applyOrientationProperty: true])
    }

    /// Full pipeline. Safe to call off the main thread.
    static func process(_ input: CIImage, _ p: EditParams, forVideo: Bool = false) -> CIImage {
        var img = input
        let extent = input.extent

        if p.docCorrect && !forVideo, let flat = flattenDocument(img) { img = flat }

        if p.autoEnhance {
            for f in img.autoAdjustmentFilters(options: [.redEye: false]) {
                f.setValue(img, forKey: kCIInputImageKey)
                if let o = f.outputImage { img = o }
            }
        }
        if p.denoise > 0 || p.sharpen > 0 {
            let n = CIFilter.noiseReduction()
            n.inputImage = img
            n.noiseLevel = Float(p.denoise)
            n.sharpness = Float(min(2, p.sharpen))
            if let o = n.outputImage { img = o }
        }
        if p.sharpen > 0 {
            let s = CIFilter.sharpenLuminance()
            s.inputImage = img
            s.sharpness = Float(p.sharpen * 0.5)
            s.radius = 1.5
            if let o = s.outputImage { img = o }
        }
        if p.exposure != 0 {
            let e = CIFilter.exposureAdjust()
            e.inputImage = img; e.ev = Float(p.exposure)
            if let o = e.outputImage { img = o }
        }
        if p.contrast != 1 || p.saturation != 1 {
            let c = CIFilter.colorControls()
            c.inputImage = img; c.contrast = Float(p.contrast); c.saturation = Float(p.saturation); c.brightness = 0
            if let o = c.outputImage { img = o }
        }
        if p.vibrance != 0 {
            let v = CIFilter.vibrance()
            v.inputImage = img; v.amount = Float(p.vibrance)
            if let o = v.outputImage { img = o }
        }
        if p.warmth != 0 {
            let t = CIFilter.temperatureAndTint()
            t.inputImage = img
            t.neutral = CIVector(x: 6500, y: 0)
            t.targetNeutral = CIVector(x: 6500 - CGFloat(p.warmth) * 2000, y: 0)
            if let o = t.outputImage { img = o }
        }
        if p.docBoost && !forVideo { img = boostDocument(img) }
        img = applyLook(img, p.filter)

        if p.upscale && !forVideo {
            let u = CIFilter.lanczosScaleTransform()
            u.inputImage = img; u.scale = 2; u.aspectRatio = 1
            if let o = u.outputImage { img = o }
            return img
        }
        return forVideo ? img.cropped(to: extent) : img
    }

    private static func applyLook(_ img: CIImage, _ id: String) -> CIImage {
        switch id {
        case "none": return img
        case "film":
            let c = CIFilter.colorControls(); c.inputImage = img; c.saturation = 0.85; c.contrast = 1.08; c.brightness = 0.01
            let t = CIFilter.temperatureAndTint(); t.inputImage = c.outputImage
            t.neutral = CIVector(x: 6500, y: 0); t.targetNeutral = CIVector(x: 5900, y: 8)
            let v = CIFilter.vignette(); v.inputImage = t.outputImage; v.intensity = 0.6; v.radius = 1.6
            return v.outputImage ?? img
        case "cinema":
            // Teal shadows, orange highlights.
            let m = CIFilter.colorMatrix(); m.inputImage = img
            m.rVector = CIVector(x: 1.06, y: 0, z: 0, w: 0)
            m.gVector = CIVector(x: 0, y: 1.0, z: 0.02, w: 0)
            m.bVector = CIVector(x: 0, y: 0.04, z: 0.96, w: 0)
            m.biasVector = CIVector(x: -0.02, y: 0.0, z: 0.03, w: 0)
            let c = CIFilter.colorControls(); c.inputImage = m.outputImage; c.contrast = 1.12; c.saturation = 1.05
            return c.outputImage ?? img
        default:
            guard let f = CIFilter(name: id) else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            return f.outputImage ?? img
        }
    }

    /// Finds the sheet of paper (Vision) and straightens it.
    static func flattenDocument(_ img: CIImage) -> CIImage? {
        let req = VNDetectDocumentSegmentationRequest()
        let handler = VNImageRequestHandler(ciImage: img, options: [:])
        guard (try? handler.perform([req])) != nil, let r = req.results?.first, r.confidence > 0.6 else { return nil }
        let w = img.extent.width, h = img.extent.height, o = img.extent.origin
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: o.x + p.x * w, y: o.y + p.y * h) }
        // Skip tiny detections (probably not the page).
        let area = abs((r.topRight.x - r.bottomLeft.x) * (r.topRight.y - r.bottomLeft.y))
        guard area > 0.15 else { return nil }
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = img
        f.topLeft = pt(r.topLeft); f.topRight = pt(r.topRight)
        f.bottomLeft = pt(r.bottomLeft); f.bottomRight = pt(r.bottomRight)
        return f.outputImage
    }

    /// Paper whiter, ink darker: easier to read and better for the AI.
    private static func boostDocument(_ img: CIImage) -> CIImage {
        let h = CIFilter.highlightShadowAdjust(); h.inputImage = img; h.highlightAmount = 1; h.shadowAmount = -0.3
        let c = CIFilter.colorControls(); c.inputImage = h.outputImage; c.contrast = 1.25; c.saturation = 0.9; c.brightness = 0.03
        return c.outputImage ?? img
    }

    static func render(_ img: CIImage, quality: Double = 0.9) -> Data? {
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return context.jpegRepresentation(of: img, colorSpace: cs,
                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality])
    }

    static func preview(_ img: CIImage, maxSide: CGFloat = 1400) -> UIImage? {
        let scale = min(1, maxSide / max(img.extent.width, img.extent.height))
        let small = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(small, from: small.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// One call: JPEG in, enhanced JPEG out (original returned on any failure).
    static func enhance(_ data: Data, _ p: EditParams) -> Data {
        guard let img = load(data), let out = render(process(img, p)) else { return data }
        return out
    }

    // MARK: Video

    /// Applies the same color pipeline to every frame and exports an MP4.
    static func processVideo(_ src: URL, _ p: EditParams) async throws -> URL {
        let asset = AVURLAsset(url: src)
        let params = p
        let comp = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { req in
            let out = ImageLab.process(req.sourceImage.clampedToExtent(), params, forVideo: true).cropped(to: req.sourceImage.extent)
            req.finish(with: out, context: nil)
        })
        guard let s = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "ImageLab", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法导出视频"])
        }
        s.videoComposition = comp
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("enhanced_\(UUID().uuidString).mp4")
        if #available(iOS 18.0, *) {
            try await s.export(to: out, as: .mp4)
        } else {
            s.outputURL = out
            s.outputFileType = .mp4
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in s.exportAsynchronously { c.resume() } }
            if let e = s.error { throw e }
        }
        return out
    }
}
