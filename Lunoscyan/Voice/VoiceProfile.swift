// SPDX-License-Identifier: Apache-2.0
import Foundation
import Accelerate
import AVFoundation

/// Personal voice profile ("个人音色记录"): enrollment takes are saved as WAV files and turned into a
/// simple on-device voiceprint (MFCC statistics, no ML model and no cloud). Used to ignore
/// questions spoken by other people when verification is on.
@MainActor
final class VoiceProfileStore: ObservableObject {
    static let shared = VoiceProfileStore()

    struct Take: Identifiable, Codable, Hashable { var id = UUID(); var file: String; var phrase: String; var date = Date(); var seconds: Double }
    struct Profile: Codable { var name: String; var takes: [Take]; var vector: [Float]; var updated: Date }

    static let phrases = [
        "今天天气不错，我们出去走走吧。",
        "请帮我看一下这道数学题怎么做。",
        "Bonjour, je m'appelle et j'apprends le français.",
        "眼镜，帮我拍一张照片。",
        "一二三四五六七八九十。",
    ]

    @Published private(set) var profile: Profile?
    @Published var lastScore: Float?

    private let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("profile.json") }

    private init() {
        folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: indexURL) { profile = try? JSONDecoder().decode(Profile.self, from: d) }
    }

    func url(for take: Take) -> URL { folder.appendingPathComponent(take.file) }

    var isEnrolled: Bool { (profile?.takes.count ?? 0) >= 3 && !(profile?.vector.isEmpty ?? true) }

    func addTake(samples: [Float], phrase: String) -> String? {
        guard samples.count > 16_000 else { return "太短了，请完整读一遍" }
        let peak = samples.map(abs).max() ?? 0
        if peak < 0.01 { return "没有听到声音，靠近手机再读一遍" }
        if peak > 0.99 { return "声音太大（削波），离麦克风远一点" }
        let file = "take_\(Int(Date().timeIntervalSince1970)).wav"
        Self.writeWav(samples, to: folder.appendingPathComponent(file))
        var p = profile ?? Profile(name: "我", takes: [], vector: [], updated: Date())
        p.takes.append(Take(file: file, phrase: phrase, seconds: Double(samples.count) / 16_000))
        p.vector = recompute(p.takes)
        p.updated = Date()
        profile = p
        save()
        return nil
    }

    func removeTake(_ t: Take) {
        guard var p = profile else { return }
        try? FileManager.default.removeItem(at: url(for: t))
        p.takes.removeAll { $0.id == t.id }
        p.vector = recompute(p.takes)
        profile = p
        save()
    }

    func reset() {
        profile?.takes.forEach { try? FileManager.default.removeItem(at: url(for: $0)) }
        profile = nil
        try? FileManager.default.removeItem(at: indexURL)
    }

    func rename(_ name: String) { profile?.name = name; save() }

    /// Similarity of `samples` with the enrolled voice, 0…1.
    func score(_ samples: [Float]) -> Float? {
        guard let p = profile, !p.vector.isEmpty, samples.count > 8_000 else { return nil }
        let v = VoicePrint.vector(samples)
        guard !v.isEmpty else { return nil }
        let s = VoicePrint.cosine(v, p.vector)
        lastScore = s
        return s
    }

    private func recompute(_ takes: [Take]) -> [Float] {
        let vectors = takes.compactMap { Self.readWav(url(for: $0)) }.map(VoicePrint.vector).filter { !$0.isEmpty }
        guard let first = vectors.first else { return [] }
        var mean = [Float](repeating: 0, count: first.count)
        for v in vectors { for i in mean.indices { mean[i] += v[i] / Float(vectors.count) } }
        return mean
    }

    private func save() {
        if let p = profile, let d = try? JSONEncoder().encode(p) { try? d.write(to: indexURL, options: .atomic) }
    }

    static func writeWav(_ samples: [Float], to url: URL) {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        if let f = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) {
            try? f.write(from: buf)
        }
    }

    static func readWav(_ url: URL) -> [Float]? {
        guard let f = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
    }
}

/// MFCC mean + standard deviation (c1…c12), computed on voiced frames only.
enum VoicePrint {
    static let n = 512, hop = 160, win = 400, mels = 26, ceps = 13

    private static let melBank: [[Float]] = {
        func hz2mel(_ f: Float) -> Float { 2595 * log10(1 + f / 700) }
        func mel2hz(_ m: Float) -> Float { 700 * (pow(10, m / 2595) - 1) }
        let lo = hz2mel(80), hi = hz2mel(7600)
        let pts = (0...(mels + 1)).map { mel2hz(lo + (hi - lo) * Float($0) / Float(mels + 1)) }
        let bins = pts.map { Int(($0 / 16_000) * Float(n)) }
        return (1...mels).map { m in
            (0...(n / 2)).map { k -> Float in
                if k < bins[m - 1] || k > bins[m + 1] { return 0 }
                if k <= bins[m] { return Float(k - bins[m - 1]) / Float(max(1, bins[m] - bins[m - 1])) }
                return Float(bins[m + 1] - k) / Float(max(1, bins[m + 1] - bins[m]))
            }
        }
    }()

    private static let window: [Float] = (0..<win).map { 0.54 - 0.46 * cos(2 * .pi * Float($0) / Float(win - 1)) }
    private static let dft = vDSP.DFT(count: n, direction: .forward, transformType: .complexComplex, ofType: Float.self)

    static func vector(_ x: [Float]) -> [Float] {
        guard let dft, x.count > win else { return [] }
        var frames: [[Float]] = []
        var energies: [Float] = []
        var start = 0
        let zeros = [Float](repeating: 0, count: n)
        while start + win <= x.count {
            var re = [Float](repeating: 0, count: n)
            for i in 0..<win { re[i] = x[start + i] * window[i] }
            var outR = [Float](repeating: 0, count: n), outI = [Float](repeating: 0, count: n)
            dft.transform(inputReal: re, inputImaginary: zeros, outputReal: &outR, outputImaginary: &outI)
            var power = [Float](repeating: 0, count: n / 2 + 1)
            for k in 0...(n / 2) {
                let r: Float = outR[k]
                let im: Float = outI[k]
                power[k] = r * r + im * im
            }
            var melE = [Float](repeating: 0, count: mels)
            for m in 0..<mels {
                let filt: [Float] = melBank[m]
                var e: Float = 0
                for k in 0..<min(filt.count, power.count) { e += filt[k] * power[k] }
                melE[m] = log(max(Float(1e-10), e))
            }
            var c = [Float](repeating: 0, count: ceps)
            for k in 0..<ceps {
                var s: Float = 0
                for m in 0..<mels { s += melE[m] * cos(Float.pi * Float(k) * (Float(m) + 0.5) / Float(mels)) }
                c[k] = s
            }
            frames.append(c)
            energies.append(c[0])
            start += hop
        }
        guard !frames.isEmpty else { return [] }
        // Keep the louder 60 % of frames (voiced speech).
        let cut = energies.sorted()[Int(Double(energies.count) * 0.4)]
        let voiced = frames.enumerated().filter { energies[$0.offset] >= cut }.map(\.element)
        guard voiced.count > 10 else { return [] }
        var mean = [Float](repeating: 0, count: ceps), sd = [Float](repeating: 0, count: ceps)
        for f in voiced { for k in 0..<ceps { mean[k] += f[k] / Float(voiced.count) } }
        for f in voiced { for k in 0..<ceps { sd[k] += pow(f[k] - mean[k], 2) / Float(voiced.count) } }
        return Array(mean[1...]) + sd[1...].map { sqrt($0) }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        let dot = vDSP.dot(a, b), na = sqrt(vDSP.sumOfSquares(a)), nb = sqrt(vDSP.sumOfSquares(b))
        return na > 0 && nb > 0 ? max(0, dot / (na * nb)) : 0
    }
}
