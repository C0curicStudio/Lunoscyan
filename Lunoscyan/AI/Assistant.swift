// SPDX-License-Identifier: Apache-2.0
import Foundation
import UIKit
import Combine

/// Voice commands spoken to the glasses after their wake word / AI gesture.
struct VoiceCommand: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Any of these words in the transcript triggers the command.
    var keywords: [String]
    var takesPhoto: Bool
    var prompt: String
    var enabled = true

    static let defaults: [VoiceCommand] = [
        VoiceCommand(name: "拍题", keywords: ["拍题", "这道题", "这题", "做题", "解题", "看题", "这个题", "题目", "拍一下", "拍个照", "拍照", "帮我拍"], takesPhoto: true,
                     prompt: "这是我眼镜拍到的一道题。先直接给出答案，再用不超过五步讲清楚解题思路。语言简洁，适合朗读，不要用表格和公式符号，公式用口语读法。"),
        VoiceCommand(name: "翻译", keywords: ["翻译这", "翻译一下这", "这句什么意思", "这上面写", "translate this"], takesPhoto: true,
                     prompt: "把照片里的外文翻译成中文；如果是中文就翻译成法语。只读出译文和必要的读音提示。"),
        VoiceCommand(name: "看看", keywords: ["看看", "这是什么", "这是啥", "我看到", "描述", "看一下", "眼前", "面前", "这个东西", "这上面", "图上", "这张"], takesPhoto: true,
                     prompt: "简要描述我眼前看到的东西，指出最重要的信息。"),
        VoiceCommand(name: "法语老师", keywords: ["法语", "french", "français"], takesPhoto: false,
                     prompt: "你是法语老师。回答我的问题，给出法语例句和中文解释，句子短，便于朗读。"),
    ]
}

/// The hands-free loop: glasses wake → listen (glasses mic over BLE) → optional BLE photo →
/// AI → answer read aloud through the glasses. Also handles the AI-button photo.
@MainActor
final class Assistant: ObservableObject {
    static let shared = Assistant()

    enum Phase: Equatable { case idle, listening, capturing, thinking, speaking, error(String) }

    @Published private(set) var phase: Phase = .idle
    @Published var commands: [VoiceCommand] { didSet { saveCommands() } }
    @Published var photoButtonCommandId: UUID? { didSet { UserDefaults.standard.set(photoButtonCommandId?.uuidString, forKey: "photoButtonCommand") } }

    private let glasses = GlassesManager.shared
    private let settings = AppSettings.shared
    private let speech = SpeechService.shared
    private let chat = ChatStore.shared
    private var bag = Set<AnyCancellable>()
    private var busy = false
    private var expectingPhoto = false

    private init() {
        if UserDefaults.standard.integer(forKey: "commandsVersion") < 2 {
            UserDefaults.standard.removeObject(forKey: "voiceCommands") // new default keywords (photo only when asked)
            UserDefaults.standard.set(2, forKey: "commandsVersion")
        }
        if let d = UserDefaults.standard.data(forKey: "voiceCommands"), let c = try? JSONDecoder().decode([VoiceCommand].self, from: d) {
            commands = c
        } else {
            commands = VoiceCommand.defaults
        }
        photoButtonCommandId = UserDefaults.standard.string(forKey: "photoButtonCommand").flatMap(UUID.init) ?? commands.first?.id

        glasses.wakeEvents.sink { [weak self] _ in self?.onGlassesWake() }.store(in: &bag)
        // A photo the glasses push on their own (AI button) answers with the chosen command.
        glasses.photos.sink { [weak self] data in self?.onUnsolicitedPhoto(data) }.store(in: &bag)
    }

    private func saveCommands() {
        if let d = try? JSONEncoder().encode(commands) { UserDefaults.standard.set(d, forKey: "voiceCommands") }
    }

    /// Remote config: swap in a new command list, keeping the AI-button choice by name when possible.
    func replaceCommands(_ new: [VoiceCommand]) {
        let chosen = photoButtonCommand?.name
        commands = new
        photoButtonCommandId = (new.first { $0.name == chosen } ?? new.first)?.id
    }

    var photoButtonCommand: VoiceCommand? {
        commands.first { $0.id == photoButtonCommandId } ?? commands.first
    }

    // MARK: Triggers

    private func onGlassesWake() {
        guard settings.listenOnGlassesWake, !busy else { return }
        Log.i("Assistant", "眼镜唤醒，开始听")
        Task {
            await glasses.closeAiChat() // the phone answers instead of the glasses' own assistant
            await runVoiceTurn(preferGlasses: true)
        }
    }

    private func onUnsolicitedPhoto(_ data: Data) {
        if expectingPhoto { return } // our own capture; handled by the caller
        guard settings.aiAutoAnswerGlassesPhoto, !busy, let cmd = photoButtonCommand else { return }
        Task { await answer(photo: data, prompt: cmd.prompt, label: cmd.name, source: "glasses") }
    }

    /// From the app UI (or a shortcut): listen, then route the spoken request.
    func runVoiceTurn(preferGlasses: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false; if case .error = phase {} else { phase = .idle } }
        let bg = beginBackground()
        defer { UIApplication.shared.endBackgroundTask(bg) }

        phase = .listening
        guard let heard = await speech.listen(preferGlasses: preferGlasses), !heard.text.isEmpty else {
            phase = .idle; return
        }
        if settings.voiceVerifyEnabled, VoiceProfileStore.shared.isEnrolled,
           let s = VoiceProfileStore.shared.score(heard.samples), Double(s) < settings.voiceVerifyThreshold {
            Log.w("Assistant", String(format: "声纹不匹配（%.2f），忽略", s))
            return
        }
        let lower = heard.text.lowercased()
        let cmd = commands.first { c in c.enabled && c.keywords.contains { !$0.isEmpty && lower.contains($0.lowercased()) } }
        if let cmd, cmd.takesPhoto {
            await capture(prompt: cmd.prompt + "\n\n我的原话：" + heard.text, label: cmd.name, source: "voice")
        } else {
            let system = cmd.map { settings.aiSystemPrompt + "\n\n" + $0.prompt }
            await ask(text: heard.text, image: nil, system: system, source: "voice")
        }
    }

    /// Takes a BLE photo and answers it (used by the voice command, the app and shortcuts).
    func capture(prompt: String, label: String, source: String) async {
        phase = .capturing
        expectingPhoto = true
        defer { expectingPhoto = false }
        do {
            let jpeg = try await glasses.capturePhotoOverBLE()
            await answer(photo: jpeg, prompt: prompt, label: label, source: source)
        } catch {
            fail("拍照失败：\(error.localizedDescription)")
        }
    }

    func answer(photo: Data, prompt: String, label: String, source: String) async {
        func recent() -> MediaItem? {
            MediaLibrary.shared.items.first { $0.kind == .photo && $0.source == .ble && Date().timeIntervalSince($0.date) < 10 }
        }
        // The transfer coordinator saves (and enhances) every BLE photo; wait briefly for it instead of saving twice.
        var found = recent()
        var waited = 0
        while found == nil && settings.autoEnhancePhotos && waited < 30 {
            try? await Task.sleep(nanoseconds: 100_000_000); waited += 1
            found = recent()
        }
        let item = found ?? MediaLibrary.shared.add(data: photo, kind: .photo, source: .ble)
        // On-device prep for the AI: flatten the page, sharpen, whiter paper / darker ink.
        var sent = photo
        if settings.aiPhotoPrep {
            sent = await Task.detached { ImageLab.enhance(photo, .homework) }.value
        }
        await ask(text: prompt, image: (sent, item?.fileName), system: nil, source: source, display: "📷 \(label)")
    }

    func ask(text: String, image: (Data, String?)?, system: String?, source: String, display: String? = nil) async {
        let bg = beginBackground()
        defer { UIApplication.shared.endBackgroundTask(bg) }
        phase = .thinking
        do {
            let answer = try await chat.send(text: text, displayText: display, image: image, system: system, source: source)
            if settings.speakAnswers {
                phase = .speaking
                await speech.speak(answer)
            }
            phase = .idle
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        Log.e("Assistant", message)
        phase = .error(message)
        if settings.speakAnswers { Task { await speech.speak(message) } }
    }

    private func beginBackground() -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: "assistant") {}
    }
}

/// Conversation history (kept on the phone).
@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var streaming: String?

    private let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("chat.json")

    private init() {
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([ChatMessage].self, from: d) { messages = m }
    }

    private func save() { if let d = try? JSONEncoder().encode(messages) { try? d.write(to: url, options: .atomic) } }

    func clear() { messages.removeAll(); save() }

    func delete(_ m: ChatMessage) { messages.removeAll { $0.id == m.id }; save() }

    @discardableResult
    func send(text: String, displayText: String? = nil, image: (Data, String?)?, system: String?, source: String) async throws -> String {
        var user = ChatMessage(role: .user, text: text, imageFile: image?.1, source: source)
        user.display = displayText
        messages.append(user)
        save()
        var images: [UUID: Data] = [:]
        if let img = image?.0 { images[user.id] = Self.shrink(img) }
        streaming = ""
        defer { streaming = nil }
        do {
            let answer = try await AIClient().send(history: messages, system: system, imageData: images) { [weak self] delta in
                self?.streaming = (self?.streaming ?? "") + delta
            }
            messages.append(ChatMessage(role: .assistant, text: answer, source: source))
            save()
            return answer
        } catch {
            messages.append(ChatMessage(role: .assistant, text: "⚠️ " + error.localizedDescription, source: source))
            save()
            throw error
        }
    }

    /// Downscales big photos to keep requests fast and cheap (long edge ≤ 1568 px).
    static func shrink(_ jpeg: Data, maxEdge: CGFloat = 1568) -> Data {
        guard let img = UIImage(data: jpeg) else { return jpeg }
        let s = img.size
        let scale = min(1, maxEdge / max(s.width, s.height))
        if scale >= 1 && jpeg.count < 1_500_000 { return jpeg }
        let size = CGSize(width: s.width * scale, height: s.height * scale)
        let r = UIGraphicsImageRenderer(size: size)
        let out = r.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return out.jpegData(compressionQuality: 0.85) ?? jpeg
    }
}
