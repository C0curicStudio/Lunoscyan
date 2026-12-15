// SPDX-License-Identifier: Apache-2.0
import Foundation
import AVFoundation
import Speech

struct Recording: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var file: String
    var date = Date()
    var seconds: Double = 0
    var transcript: String?
    var summary: String?
}

/// Meeting / class recordings with on-device transcription and an AI summary (replaces the paid cloud STT).
@MainActor
final class RecordingStore: NSObject, ObservableObject {
    static let shared = RecordingStore()

    @Published private(set) var items: [Recording] = []
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var working: UUID?

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("recordings.json") }

    private override init() {
        folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        super.init()
        if let d = try? Data(contentsOf: indexURL), let r = try? JSONDecoder().decode([Recording].self, from: d) { items = r }
    }

    func url(for r: Recording) -> URL { folder.appendingPathComponent(r.file) }
    private func save() { if let d = try? JSONEncoder().encode(items) { try? d.write(to: indexURL, options: .atomic) } }

    func start() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetooth, .defaultToSpeaker])
            try s.setActive(true)
            let file = "rec_\(MediaLibrary.stamp()).m4a"
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                           AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
            let r = try AVAudioRecorder(url: folder.appendingPathComponent(file), settings: settings)
            r.record()
            recorder = r
            isRecording = true
            elapsed = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.elapsed = self?.recorder?.currentTime ?? 0 }
            }
        } catch { Log.e("Rec", "无法录音：\(error.localizedDescription)") }
    }

    func stop() {
        guard let r = recorder else { return }
        let secs = r.currentTime
        r.stop()
        timer?.invalidate()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let f = DateFormatter(); f.dateFormat = "M月d日 HH:mm"
        let rec = Recording(title: "录音 \(f.string(from: Date()))", file: r.url.lastPathComponent, seconds: secs)
        items.insert(rec, at: 0)
        save()
        if AppSettings.shared.autoTranscribe { Task { await transcribe(rec) } }
    }

    func importAudio(_ item: MediaItem) {
        let src = MediaLibrary.shared.url(for: item)
        let file = "imp_\(MediaLibrary.stamp())." + src.pathExtension
        try? FileManager.default.copyItem(at: src, to: folder.appendingPathComponent(file))
        let rec = Recording(title: "眼镜录音 \(item.fileName)", file: file)
        items.insert(rec, at: 0); save()
        if AppSettings.shared.autoTranscribe { Task { await transcribe(rec) } }
    }

    func update(_ r: Recording) {
        if let i = items.firstIndex(where: { $0.id == r.id }) { items[i] = r; save() }
    }

    func delete(_ r: Recording) {
        try? FileManager.default.removeItem(at: url(for: r))
        items.removeAll { $0.id == r.id }; save()
    }

    func transcribe(_ r: Recording) async {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: AppSettings.shared.speechLocale)) else { return }
        working = r.id
        defer { working = nil }
        let req = SFSpeechURLRecognitionRequest(url: url(for: r))
        req.addsPunctuation = true
        req.contextualStrings = AppSettings.shared.vocabulary
        if AppSettings.shared.onDeviceRecognition && rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.shouldReportPartialResults = false
        let text: String? = await withCheckedContinuation { cont in
            var resumed = false
            rec.recognitionTask(with: req) { result, error in
                if resumed { return }
                if let result, result.isFinal { resumed = true; cont.resume(returning: result.bestTranscription.formattedString) }
                else if error != nil { resumed = true; cont.resume(returning: nil) }
            }
        }
        guard var cur = items.first(where: { $0.id == r.id }) else { return }
        cur.transcript = text ?? "（转写失败）"
        update(cur)
        if AppSettings.shared.autoSummarize, text != nil { await summarize(cur) }
    }

    func summarize(_ r: Recording) async {
        guard let t = r.transcript, !t.isEmpty else { return }
        working = r.id
        defer { working = nil }
        do {
            let msg = ChatMessage(role: .user, text: AppSettings.shared.summaryPrompt + "\n\n" + t)
            let s = try await AIClient().send(history: [msg], system: "你是笔记助手。")
            var cur = items.first { $0.id == r.id } ?? r
            cur.summary = s
            update(cur)
        } catch { Log.e("Rec", "总结失败：\(error.localizedDescription)") }
    }
}

struct Note: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var body: String
    var date = Date()
    var tags: [String] = []
}

@MainActor
final class NotesStore: ObservableObject {
    static let shared = NotesStore()
    @Published var notes: [Note] = [] { didSet { save() } }
    private let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("notes.json")

    private init() {
        if let d = try? Data(contentsOf: url), let n = try? JSONDecoder().decode([Note].self, from: d) { notes = n }
    }

    private func save() { if let d = try? JSONEncoder().encode(notes) { try? d.write(to: url, options: .atomic) } }

    func add(title: String, body: String, tags: [String] = []) { notes.insert(Note(title: title, body: body, tags: tags), at: 0) }
}
