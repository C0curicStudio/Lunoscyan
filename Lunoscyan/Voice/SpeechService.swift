// SPDX-License-Identifier: Apache-2.0
import Foundation
import AVFoundation
import Speech

/// Speech-to-text (Apple, on-device when available) from the glasses' BLE microphone or the phone,
/// and text-to-speech that plays through the glasses (they are the iPhone's Bluetooth audio output).
@MainActor
final class SpeechService: NSObject, ObservableObject {
    static let shared = SpeechService()

    enum Source: String { case glasses, phone }

    @Published private(set) var isListening = false
    @Published private(set) var partial = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var activeSource: Source?
    @Published private(set) var isSpeaking = false

    private let settings = AppSettings.shared
    private let synth = AVSpeechSynthesizer()
    private var speakCont: CheckedContinuation<Void, Never>?
    private var engine: AVAudioEngine?
    private var cancelRequested = false

    override init() {
        super.init()
        synth.delegate = self
    }

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    func cancelListening() { cancelRequested = true }

    /// Set when on-device recognition fails (model not downloaded): later turns use Apple's server.
    static var onDeviceFailed = false

    /// Listens until silence or `maxSeconds`. Returns the transcript and the 16 kHz samples heard.
    func listen(preferGlasses: Bool, maxSeconds: Double = 15) async -> (text: String, samples: [Float])? {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: settings.speechLocale)), recognizer.isAvailable else {
            Log.e("Speech", "语音识别不可用（\(settings.speechLocale)）")
            return nil
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if settings.onDeviceRecognition && recognizer.supportsOnDeviceRecognition && !Self.onDeviceFailed { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = true
        // Personal vocabulary (names, school terms) helps the recognizer understand you.
        request.contextualStrings = settings.vocabulary + Assistant.shared.commands.flatMap(\.keywords)

        cancelRequested = false
        isListening = true
        partial = ""
        let st = ListenState()
        let started = Date()

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                if let r = result {
                    self?.partial = r.bestTranscription.formattedString
                    st.finalText = r.bestTranscription.formattedString
                    if r.isFinal { st.finished = true }
                }
                if let error {
                    // Keep recording (voiceprint needs the audio even if recognition fails).
                    Log.w("Speech", "识别出错：\(error.localizedDescription)")
                    if request.requiresOnDeviceRecognition { SpeechService.onDeviceFailed = true }
                    if st.heardVoice { st.finished = true }
                }
            }
        }

        let feed: (AVAudioPCMBuffer) -> Void = { [weak self] buf in
            request.append(buf)
            guard let ch = buf.floatChannelData?[0] else { return }
            let n = Int(buf.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = sqrt(sum / Float(max(n, 1)))
            Task { @MainActor in
                guard let self else { return }
                self.level = rms
                if rms > 0.008 { st.lastVoice = Date(); st.heardVoice = true }
            }
            if buf.format.sampleRate == 16_000 {
                let copy = Array(UnsafeBufferPointer(start: ch, count: n))
                Task { @MainActor in st.samples.append(contentsOf: copy) }
            }
        }

        var usedGlasses = false
        if preferGlasses && GlassesManager.shared.isReady {
            let decoder = OpusStreamDecoder()
            if decoder.isAvailable {
                await GlassesManager.shared.openMic { data in
                    st.gotAudio = true
                    for pcm in decoder.append(data) { feed(pcm) }
                }
                for _ in 0..<35 where !st.gotAudio { try? await Task.sleep(nanoseconds: 100_000_000) }
                if st.gotAudio { usedGlasses = true; activeSource = .glasses; Log.i("Speech", "使用眼镜麦克风（蓝牙）") }
                else { await GlassesManager.shared.closeMic(); Log.w("Speech", "眼镜麦克风没有声音，改用手机/耳机麦克风") }
            }
        }
        if !usedGlasses {
            do { try startPhoneMic(feed) ; activeSource = .phone } catch {
                Log.e("Speech", "无法打开麦克风：\(error.localizedDescription)")
                task.cancel(); isListening = false; activeSource = nil
                return nil
            }
        }

        while !cancelRequested && !st.finished {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let now = Date()
            if now.timeIntervalSince(started) > maxSeconds { break }
            if st.heardVoice && now.timeIntervalSince(st.lastVoice) > settings.silenceSeconds { break }
            if !st.heardVoice && now.timeIntervalSince(started) > 6 { break }
        }

        if usedGlasses { await GlassesManager.shared.closeMic() } else { stopPhoneMic() }
        request.endAudio()
        for _ in 0..<20 where !st.finished { try? await Task.sleep(nanoseconds: 100_000_000) }
        task.cancel()
        isListening = false
        activeSource = nil
        level = 0
        let text = st.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        Log.i("Speech", "识别结果：\(text.isEmpty ? "（空）" : text)")
        return cancelRequested ? nil : (text, st.samples)
    }

    private func startPhoneMic(_ feed: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetooth, .defaultToSpeaker, .duckOthers])
        try s.setActive(true, options: .notifyOthersOnDeactivation)
        // The glasses' Bluetooth headset mic is often silent: record with the iPhone's own mic.
        if let builtIn = s.availableInputs?.first(where: { $0.portType == .builtInMic }) { try? s.setPreferredInput(builtIn) }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let converter = AVAudioConverter(from: fmt, to: target)
        input.installTap(onBus: 0, bufferSize: 2048, format: fmt) { buf, _ in
            guard let converter else { feed(buf); return }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16_000 / fmt.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            var done = false
            _ = converter.convert(to: out, error: nil) { _, st in
                if done { st.pointee = .noDataNow; return nil }
                done = true; st.pointee = .haveData; return buf
            }
            feed(out)
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    private func stopPhoneMic() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: TTS

    func speak(_ text: String) async {
        guard !text.isEmpty else { return }
        stopSpeaking()
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        let u = AVSpeechUtterance(string: Self.speakable(text))
        if !settings.ttsVoiceId.isEmpty, let v = AVSpeechSynthesisVoice(identifier: settings.ttsVoiceId) { u.voice = v }
        else { u.voice = AVSpeechSynthesisVoice(language: settings.speechLocale) }
        u.rate = Float(settings.ttsRate) * AVSpeechUtteranceMaximumSpeechRate
        u.pitchMultiplier = Float(settings.ttsPitch)
        isSpeaking = true
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            speakCont = c
            synth.speak(u)
        }
        isSpeaking = false
        try? s.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func stopSpeaking() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        speakCont?.resume(); speakCont = nil
    }

    /// Removes Markdown so it is not read aloud.
    static func speakable(_ md: String) -> String {
        var s = md
        for token in ["**", "__", "`", "#", "$"] { s = s.replacingOccurrences(of: token, with: "") }
        s = s.replacingOccurrences(of: "(?m)^\\s*([-*>]|\\d+\\.)\\s+", with: "", options: .regularExpression)
        return s
    }

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.speakCont?.resume(); self.speakCont = nil }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.speakCont?.resume(); self.speakCont = nil }
    }
}


/// Mutable state shared by the recognizer and audio callbacks (always touched on the main actor).
final class ListenState {
    var samples: [Float] = []
    var lastVoice = Date()
    var heardVoice = false
    var finalText = ""
    var finished = false
    var gotAudio = false
}
