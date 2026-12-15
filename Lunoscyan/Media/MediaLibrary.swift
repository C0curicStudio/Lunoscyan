// SPDX-License-Identifier: Apache-2.0
import Foundation
import UIKit
import Photos
import AVFoundation
import ImageIO

enum MediaKind: String, Codable, CaseIterable { case photo, video, audio
    var label: String { switch self { case .photo: return "照片"; case .video: return "视频"; case .audio: return "音频" } }
    var icon: String { switch self { case .photo: return "photo"; case .video: return "video"; case .audio: return "waveform" } }
}

enum MediaSource: String, Codable { case ble, wifi, phone
    var label: String { switch self { case .ble: return "蓝牙直传"; case .wifi: return "本地网络"; case .phone: return "手机" } }
}

struct MediaItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var fileName: String
    var kind: MediaKind
    var source: MediaSource
    var date: Date
    var size: Int64
    /// Name on the glasses, used to skip files already downloaded.
    var remoteName: String?
    var note: String?
    var favorite = false
}

@MainActor
final class MediaLibrary: ObservableObject {
    static let shared = MediaLibrary()

    @Published private(set) var items: [MediaItem] = []
    private(set) var downloadedRemoteNames: Set<String> = []

    let folder: URL
    private let indexURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Media", isDirectory: true)
        indexURL = folder.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
    }

    func url(for item: MediaItem) -> URL { folder.appendingPathComponent(item.fileName) }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([MediaItem].self, from: data) else { return }
        items = decoded.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.fileName).path) }
        downloadedRemoteNames = Set(items.compactMap(\.remoteName))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: indexURL, options: .atomic) }
    }

    private func uniqueName(_ name: String) -> String {
        var candidate = name
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = "\(base)_\(n).\(ext)"; n += 1
        }
        return candidate
    }

    @discardableResult
    func add(data: Data, kind: MediaKind, source: MediaSource, suggestedName: String? = nil, remoteName: String? = nil) -> MediaItem? {
        let ext = kind == .photo ? "jpg" : kind == .video ? "mp4" : "m4a"
        let name = uniqueName(suggestedName ?? "\(kind.rawValue)_\(Self.stamp()).\(ext)")
        let url = folder.appendingPathComponent(name)
        do { try data.write(to: url, options: .atomic) } catch { Log.e("Media", "保存失败：\(error.localizedDescription)"); return nil }
        return register(name: name, kind: kind, source: source, size: Int64(data.count), remoteName: remoteName)
    }

    /// Moves a downloaded temp file into the library.
    @discardableResult
    func add(fileAt temp: URL, kind: MediaKind, source: MediaSource, suggestedName: String, remoteName: String?) -> MediaItem? {
        let name = uniqueName(suggestedName)
        let url = folder.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: temp, to: url) } catch { Log.e("Media", "移动失败：\(error.localizedDescription)"); return nil }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        return register(name: name, kind: kind, source: source, size: size, remoteName: remoteName)
    }

    private func register(name: String, kind: MediaKind, source: MediaSource, size: Int64, remoteName: String?) -> MediaItem {
        let item = MediaItem(fileName: name, kind: kind, source: source, date: Date(), size: size, remoteName: remoteName)
        items.insert(item, at: 0)
        if let r = remoteName { downloadedRemoteNames.insert(r) }
        save()
        if kind != .audio && AppSettings.shared.savePhotosToCameraRoll { exportToPhotos(item) }
        return item
    }

    func update(_ item: MediaItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item; save()
    }

    func delete(_ item: MediaItem) {
        try? FileManager.default.removeItem(at: url(for: item))
        items.removeAll { $0.id == item.id }
        save()
    }

    /// Forget which glasses files were downloaded, so the next sync takes them again.
    func resetDownloadHistory() {
        downloadedRemoteNames.removeAll()
        for i in items.indices { items[i].remoteName = nil }
        save()
    }

    func exportToPhotos(_ item: MediaItem) {
        let url = url(for: item)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { Log.w("Media", "没有相册写入权限"); return }
            PHPhotoLibrary.shared().performChanges({
                if item.kind == .photo {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
            }) { ok, err in
                if ok { Log.i("Media", "已存入相册：\(item.fileName)") } else { Log.e("Media", "存入相册失败：\(err?.localizedDescription ?? "-")") }
            }
        }
    }

    func thumbnail(for item: MediaItem, maxPixel: CGFloat = 300) -> UIImage? {
        let url = url(for: item)
        switch item.kind {
        case .photo:
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary).map(UIImage.init(cgImage:))
        case .video:
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            return (try? gen.copyCGImage(at: .zero, actualTime: nil)).map(UIImage.init(cgImage:))
        case .audio:
            return nil
        }
    }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    static func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmmss_SSS"; return f.string(from: Date())
    }

    static func kind(forRemote name: String) -> MediaKind? {
        let l = (name as NSString).lastPathComponent.lowercased()
        if l.hasSuffix(".jpg") || l.hasSuffix(".jpeg") || l.hasSuffix(".png") { return .photo }
        if l.hasSuffix(".mp4") || l.hasSuffix(".mov") || l.hasPrefix("video-") { return .video }
        if l.hasSuffix(".opus") || l.hasSuffix(".ogg") || l.hasSuffix(".wav") || l.hasSuffix(".aac") || l.hasSuffix(".m4a") { return .audio }
        return nil
    }
}
