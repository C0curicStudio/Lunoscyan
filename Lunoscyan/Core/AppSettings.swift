// SPDX-License-Identifier: Apache-2.0
import Foundation
import SwiftUI

/// Every user-tunable option in one place. Backed by UserDefaults; secrets live in the Keychain.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // MARK: Appearance
    @Published var accentHex: String { didSet { d.set(accentHex, forKey: "accentHex") } }
    @Published var colorScheme: Int { didSet { d.set(colorScheme, forKey: "colorScheme") } } // 0 system 1 light 2 dark
    @Published var compactDashboard: Bool { didSet { d.set(compactDashboard, forKey: "compactDashboard") } }
    @Published var galleryColumns: Int { didSet { d.set(galleryColumns, forKey: "galleryColumns") } }
    @Published var hapticsEnabled: Bool { didSet { d.set(hapticsEnabled, forKey: "hapticsEnabled") } }

    // MARK: Glasses / BLE
    @Published var autoReconnect: Bool { didSet { d.set(autoReconnect, forKey: "autoReconnect") } }
    @Published var lastPeripheralId: String { didSet { d.set(lastPeripheralId, forKey: "lastPeripheralId") } }
    @Published var nameFilter: String { didSet { d.set(nameFilter, forKey: "nameFilter") } }
    @Published var showAllBleDevices: Bool { didSet { d.set(showAllBleDevices, forKey: "showAllBleDevices") } }
    @Published var syncTimeOnConnect: Bool { didSet { d.set(syncTimeOnConnect, forKey: "syncTimeOnConnect") } }
    @Published var requestTimeoutSeconds: Double { didSet { d.set(requestTimeoutSeconds, forKey: "requestTimeoutSeconds") } }

    // MARK: BLE fast photo
    @Published var bleFastPhoto: Bool { didSet { d.set(bleFastPhoto, forKey: "bleFastPhoto") } }
    @Published var blePacketSizeOverride: Int { didSet { d.set(blePacketSizeOverride, forKey: "blePacketSizeOverride") } } // 0 = negotiate
    @Published var blePhotoTimeout: Double { didSet { d.set(blePhotoTimeout, forKey: "blePhotoTimeout") } }
    @Published var blePhotoRetry: Bool { didSet { d.set(blePhotoRetry, forKey: "blePhotoRetry") } }
    @Published var strictPhotoEnd: Bool { didSet { d.set(strictPhotoEnd, forKey: "strictPhotoEnd") } }
    @Published var savePhotosToCameraRoll: Bool { didSet { d.set(savePhotosToCameraRoll, forKey: "savePhotosToCameraRoll") } }

    // MARK: Wi-Fi / local network transfer
    /// 0 = glasses join iPhone Personal Hotspot (no special entitlement), 1 = iPhone joins glasses AP.
    @Published var wifiRoute: Int { didSet { d.set(wifiRoute, forKey: "wifiRoute") } }
    @Published var hotspotSSID: String { didSet { d.set(hotspotSSID, forKey: "hotspotSSID") } }
    @Published var glassesApSSID: String { didSet { d.set(glassesApSSID, forKey: "glassesApSSID") } }
    @Published var wifiModeOverride: Int { didSet { d.set(wifiModeOverride, forKey: "wifiModeOverride") } } // -1 auto
    @Published var wifiChannel: Int { didSet { d.set(wifiChannel, forKey: "wifiChannel") } }
    @Published var manualEndpoint: String { didSet { d.set(manualEndpoint, forKey: "manualEndpoint") } }
    @Published var fileManagerTimeout: Double { didSet { d.set(fileManagerTimeout, forKey: "fileManagerTimeout") } }
    @Published var downloadConcurrency: Int { didSet { d.set(downloadConcurrency, forKey: "downloadConcurrency") } }
    @Published var downloadRetries: Int { didSet { d.set(downloadRetries, forKey: "downloadRetries") } }
    @Published var resumeDownloads: Bool { didSet { d.set(resumeDownloads, forKey: "resumeDownloads") } }
    @Published var skipAlreadyDownloaded: Bool { didSet { d.set(skipAlreadyDownloaded, forKey: "skipAlreadyDownloaded") } }
    @Published var syncPhotosOverWifi: Bool { didSet { d.set(syncPhotosOverWifi, forKey: "syncPhotosOverWifi") } }
    @Published var syncVideosOverWifi: Bool { didSet { d.set(syncVideosOverWifi, forKey: "syncVideosOverWifi") } }
    @Published var syncAudioOverWifi: Bool { didSet { d.set(syncAudioOverWifi, forKey: "syncAudioOverWifi") } }
    @Published var smallestFirst: Bool { didSet { d.set(smallestFirst, forKey: "smallestFirst") } }

    // MARK: Idle auto-sync
    @Published var idleAutoSync: Bool { didSet { d.set(idleAutoSync, forKey: "idleAutoSync") } }
    @Published var autoEnhancePhotos: Bool { didSet { d.set(autoEnhancePhotos, forKey: "autoEnhancePhotos") } }
    @Published var aiPhotoPrep: Bool { didSet { d.set(aiPhotoPrep, forKey: "aiPhotoPrep") } }
    @Published var instantPhotoSync: Bool { didSet { d.set(instantPhotoSync, forKey: "instantPhotoSync") } }
    @Published var showTabLabels: Bool { didSet { d.set(showTabLabels, forKey: "showTabLabels") } }
    @Published var glassStyle: Bool { didSet { d.set(glassStyle, forKey: "glassStyle") } }
    @Published var protocolEngine: String { didSet { d.set(protocolEngine, forKey: "protocolEngine") } }
    @Published var webModulesEnabled: Bool { didSet { d.set(webModulesEnabled, forKey: "webModulesEnabled") } }
    @Published var webBaseURL: String { didSet { d.set(webBaseURL, forKey: "webBaseURL") } }
    @Published var webInspectable: Bool { didSet { d.set(webInspectable, forKey: "webInspectable") } }
    @Published var remoteConfigEnabled: Bool { didSet { d.set(remoteConfigEnabled, forKey: "remoteConfigEnabled") } }
    @Published var remoteConfigURL: String { didSet { d.set(remoteConfigURL, forKey: "remoteConfigURL") } }
    @Published var idleSeconds: Double { didSet { d.set(idleSeconds, forKey: "idleSeconds") } }
    @Published var idleOnlyWhenCharging: Bool { didSet { d.set(idleOnlyWhenCharging, forKey: "idleOnlyWhenCharging") } }
    @Published var idleMinGlassesBattery: Int { didSet { d.set(idleMinGlassesBattery, forKey: "idleMinGlassesBattery") } }
    @Published var idleMinPending: Int { didSet { d.set(idleMinPending, forKey: "idleMinPending") } }

    // MARK: AI
    /// "anthropic" or "openai" (any OpenAI-compatible server).
    @Published var aiProvider: String { didSet { d.set(aiProvider, forKey: "aiProvider") } }
    @Published var aiBaseURL: String { didSet { d.set(aiBaseURL, forKey: "aiBaseURL") } }
    @Published var aiModel: String { didSet { d.set(aiModel, forKey: "aiModel") } }
    @Published var aiMaxTokens: Int { didSet { d.set(aiMaxTokens, forKey: "aiMaxTokens") } }
    /// OpenAI-compatible servers only; Claude ignores sampling parameters on current models.
    @Published var aiTemperature: Double { didSet { d.set(aiTemperature, forKey: "aiTemperature") } }
    /// Claude effort: low / medium / high / xhigh / max.
    @Published var aiEffort: String { didSet { d.set(aiEffort, forKey: "aiEffort") } }
    /// Claude server-side fallback when a request is declined.
    @Published var aiFallbacks: Bool { didSet { d.set(aiFallbacks, forKey: "aiFallbacks") } }
    @Published var aiSystemPrompt: String { didSet { d.set(aiSystemPrompt, forKey: "aiSystemPrompt") } }
    @Published var aiStream: Bool { didSet { d.set(aiStream, forKey: "aiStream") } }
    @Published var aiHistoryTurns: Int { didSet { d.set(aiHistoryTurns, forKey: "aiHistoryTurns") } }
    @Published var aiImagePrompt: String { didSet { d.set(aiImagePrompt, forKey: "aiImagePrompt") } }
    @Published var aiAutoAnswerGlassesPhoto: Bool { didSet { d.set(aiAutoAnswerGlassesPhoto, forKey: "aiAutoAnswerGlassesPhoto") } }

    // MARK: Voice
    @Published var speechLocale: String { didSet { d.set(speechLocale, forKey: "speechLocale") } }
    @Published var onDeviceRecognition: Bool { didSet { d.set(onDeviceRecognition, forKey: "onDeviceRecognition") } }
    @Published var speakAnswers: Bool { didSet { d.set(speakAnswers, forKey: "speakAnswers") } }
    @Published var ttsVoiceId: String { didSet { d.set(ttsVoiceId, forKey: "ttsVoiceId") } }
    @Published var ttsRate: Double { didSet { d.set(ttsRate, forKey: "ttsRate") } }
    @Published var ttsPitch: Double { didSet { d.set(ttsPitch, forKey: "ttsPitch") } }
    @Published var listenOnGlassesWake: Bool { didSet { d.set(listenOnGlassesWake, forKey: "listenOnGlassesWake") } }
    @Published var silenceSeconds: Double { didSet { d.set(silenceSeconds, forKey: "silenceSeconds") } }
    @Published var voiceVerifyEnabled: Bool { didSet { d.set(voiceVerifyEnabled, forKey: "voiceVerifyEnabled") } }
    @Published var voiceVerifyThreshold: Double { didSet { d.set(voiceVerifyThreshold, forKey: "voiceVerifyThreshold") } }

    // MARK: Recordings
    @Published var autoTranscribe: Bool { didSet { d.set(autoTranscribe, forKey: "autoTranscribe") } }
    @Published var autoSummarize: Bool { didSet { d.set(autoSummarize, forKey: "autoSummarize") } }
    @Published var summaryPrompt: String { didSet { d.set(summaryPrompt, forKey: "summaryPrompt") } }

    /// Optional separate model for photo questions (some vendors need a vision model).
    @Published var aiVisionModel: String { didSet { d.set(aiVisionModel, forKey: "aiVisionModel") } }

    // MARK: Personal profile (sent to the AI and used by speech recognition)
    @Published var meName: String { didSet { d.set(meName, forKey: "meName") } }
    @Published var meAbout: String { didSet { d.set(meAbout, forKey: "meAbout") } }
    @Published var meGrade: String { didSet { d.set(meGrade, forKey: "meGrade") } }
    @Published var meSubjects: String { didSet { d.set(meSubjects, forKey: "meSubjects") } }
    @Published var meLanguages: String { didSet { d.set(meLanguages, forKey: "meLanguages") } }
    @Published var meStyle: String { didSet { d.set(meStyle, forKey: "meStyle") } }
    /// Words the recognizer should expect (names, terms), comma or newline separated.
    @Published var meVocabulary: String { didSet { d.set(meVocabulary, forKey: "meVocabulary") } }
    @Published var meIncludeInPrompt: Bool { didSet { d.set(meIncludeInPrompt, forKey: "meIncludeInPrompt") } }

    var vocabulary: [String] {
        meVocabulary.components(separatedBy: CharacterSet(charactersIn: ",，、\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The personal context appended to every system prompt.
    var personalContext: String {
        guard meIncludeInPrompt else { return "" }
        var parts: [String] = []
        if !meName.isEmpty { parts.append("称呼：\(meName)") }
        if !meGrade.isEmpty { parts.append("年级/身份：\(meGrade)") }
        if !meSubjects.isEmpty { parts.append("在学：\(meSubjects)") }
        if !meLanguages.isEmpty { parts.append("语言：\(meLanguages)") }
        if !meStyle.isEmpty { parts.append("希望的回答方式：\(meStyle)") }
        if !meAbout.isEmpty { parts.append("关于我：\(meAbout)") }
        if !vocabulary.isEmpty { parts.append("常用词：\(vocabulary.joined(separator: "、"))") }
        return parts.isEmpty ? "" : "\n\n【用户资料】\n" + parts.joined(separator: "\n")
    }

    // MARK: Secrets (Keychain)
    /// Each AI server keeps its own key, so switching vendors does not lose keys.
    var apiKeySlot: String { "aiApiKey_" + (URL(string: aiBaseURL)?.host ?? aiBaseURL) }
    var apiKey: String {
        get { Keychain.get(apiKeySlot) ?? Keychain.get("aiApiKey") ?? "" }
        set { Keychain.set(newValue, for: apiKeySlot); objectWillChange.send() }
    }
    var hotspotPassword: String {
        get { Keychain.get("hotspotPassword") ?? "" }
        set { Keychain.set(newValue, for: "hotspotPassword"); objectWillChange.send() }
    }
    var glassesApPassword: String {
        get { Keychain.get("glassesApPassword") ?? "" }
        set { Keychain.set(newValue, for: "glassesApPassword"); objectWillChange.send() }
    }

    static let defaultSystemPrompt = "你是戴在用户智能眼镜上的助手。回答简短、直接、口语化，适合语音播放。用用户提问的语言回答。"
    static let defaultImagePrompt = "这是我眼镜刚拍的照片，简要描述我看到的内容，并指出重要信息。"
    static let defaultSummaryPrompt = "把下面的录音转写整理成：1. 一句话摘要 2. 要点列表 3. 待办事项。保持原语言。"

    private init() {
        d.register(defaults: [
            "accentHex": "#2BB3C0", "colorScheme": 0, "compactDashboard": false, "galleryColumns": 3, "hapticsEnabled": true,
            "autoReconnect": true, "lastPeripheralId": "", "nameFilter": "", "showAllBleDevices": false,
            "syncTimeOnConnect": true, "requestTimeoutSeconds": 10.0,
            "bleFastPhoto": true, "blePacketSizeOverride": 0, "blePhotoTimeout": 60.0, "blePhotoRetry": true,
            "strictPhotoEnd": false, "savePhotosToCameraRoll": false,
            "wifiRoute": 0, "hotspotSSID": "", "glassesApSSID": "", "wifiModeOverride": -1, "wifiChannel": 0,
            "manualEndpoint": "", "fileManagerTimeout": 60.0, "downloadConcurrency": 3, "downloadRetries": 3,
            "resumeDownloads": true, "skipAlreadyDownloaded": true,
            "syncPhotosOverWifi": true, "syncVideosOverWifi": true, "syncAudioOverWifi": true, "smallestFirst": true,
            "idleAutoSync": true, "instantPhotoSync": true, "autoEnhancePhotos": true, "aiPhotoPrep": true, "showTabLabels": false, "glassStyle": true,
            "remoteConfigEnabled": true, "webModulesEnabled": true, "protocolEngine": "script", "webBaseURL": WebModuleStore.defaultBase, "webInspectable": false, "remoteConfigURL": RemoteConfig.defaultURL, "idleSeconds": 20.0, "idleOnlyWhenCharging": false, "idleMinGlassesBattery": 30,
            "idleMinPending": 1,
            "aiProvider": "anthropic", "aiBaseURL": "https://api.anthropic.com", "aiModel": "claude-opus-5-5",
            "aiMaxTokens": 4096, "aiEffort": "medium", "aiFallbacks": true, "aiTemperature": 0.7, "aiSystemPrompt": AppSettings.defaultSystemPrompt, "aiStream": true,
            "aiHistoryTurns": 12, "aiVisionModel": "",
            "meName": "", "meAbout": "", "meGrade": "初三", "meSubjects": "数学、物理、化学、英语、法语", "meLanguages": "中文；在学法语",
            "meStyle": "简洁，切中要点，先给答案再讲思路", "meVocabulary": "", "meIncludeInPrompt": true, "aiImagePrompt": AppSettings.defaultImagePrompt, "aiAutoAnswerGlassesPhoto": true,
            "speechLocale": "zh-CN", "onDeviceRecognition": true, "speakAnswers": true, "ttsVoiceId": "",
            "ttsRate": 0.5, "ttsPitch": 1.0, "listenOnGlassesWake": true, "silenceSeconds": 1.6,
            "voiceVerifyEnabled": false, "voiceVerifyThreshold": 0.92,
            "autoTranscribe": true, "autoSummarize": false, "summaryPrompt": AppSettings.defaultSummaryPrompt,
        ])
        accentHex = d.string(forKey: "accentHex")!
        colorScheme = d.integer(forKey: "colorScheme")
        compactDashboard = d.bool(forKey: "compactDashboard")
        galleryColumns = d.integer(forKey: "galleryColumns")
        hapticsEnabled = d.bool(forKey: "hapticsEnabled")
        autoReconnect = d.bool(forKey: "autoReconnect")
        lastPeripheralId = d.string(forKey: "lastPeripheralId")!
        nameFilter = d.string(forKey: "nameFilter")!
        showAllBleDevices = d.bool(forKey: "showAllBleDevices")
        syncTimeOnConnect = d.bool(forKey: "syncTimeOnConnect")
        requestTimeoutSeconds = d.double(forKey: "requestTimeoutSeconds")
        bleFastPhoto = d.bool(forKey: "bleFastPhoto")
        blePacketSizeOverride = d.integer(forKey: "blePacketSizeOverride")
        blePhotoTimeout = d.double(forKey: "blePhotoTimeout")
        blePhotoRetry = d.bool(forKey: "blePhotoRetry")
        strictPhotoEnd = d.bool(forKey: "strictPhotoEnd")
        savePhotosToCameraRoll = d.bool(forKey: "savePhotosToCameraRoll")
        wifiRoute = d.integer(forKey: "wifiRoute")
        hotspotSSID = d.string(forKey: "hotspotSSID")!
        glassesApSSID = d.string(forKey: "glassesApSSID")!
        wifiModeOverride = d.integer(forKey: "wifiModeOverride")
        wifiChannel = d.integer(forKey: "wifiChannel")
        manualEndpoint = d.string(forKey: "manualEndpoint")!
        fileManagerTimeout = d.double(forKey: "fileManagerTimeout")
        downloadConcurrency = d.integer(forKey: "downloadConcurrency")
        downloadRetries = d.integer(forKey: "downloadRetries")
        resumeDownloads = d.bool(forKey: "resumeDownloads")
        skipAlreadyDownloaded = d.bool(forKey: "skipAlreadyDownloaded")
        syncPhotosOverWifi = d.bool(forKey: "syncPhotosOverWifi")
        syncVideosOverWifi = d.bool(forKey: "syncVideosOverWifi")
        syncAudioOverWifi = d.bool(forKey: "syncAudioOverWifi")
        smallestFirst = d.bool(forKey: "smallestFirst")
        idleAutoSync = d.bool(forKey: "idleAutoSync")
        instantPhotoSync = d.bool(forKey: "instantPhotoSync")
        autoEnhancePhotos = d.bool(forKey: "autoEnhancePhotos")
        aiPhotoPrep = d.bool(forKey: "aiPhotoPrep")
        showTabLabels = d.bool(forKey: "showTabLabels")
        glassStyle = d.bool(forKey: "glassStyle")
        remoteConfigEnabled = d.bool(forKey: "remoteConfigEnabled")
        webModulesEnabled = d.bool(forKey: "webModulesEnabled")
        protocolEngine = d.string(forKey: "protocolEngine") ?? "script"
        webBaseURL = d.string(forKey: "webBaseURL") ?? WebModuleStore.defaultBase
        webInspectable = d.bool(forKey: "webInspectable")
        remoteConfigURL = d.string(forKey: "remoteConfigURL") ?? RemoteConfig.defaultURL
        idleSeconds = d.double(forKey: "idleSeconds")
        idleOnlyWhenCharging = d.bool(forKey: "idleOnlyWhenCharging")
        idleMinGlassesBattery = d.integer(forKey: "idleMinGlassesBattery")
        idleMinPending = d.integer(forKey: "idleMinPending")
        aiProvider = d.string(forKey: "aiProvider")!
        aiBaseURL = d.string(forKey: "aiBaseURL")!
        aiModel = d.string(forKey: "aiModel")!
        aiMaxTokens = d.integer(forKey: "aiMaxTokens")
        aiTemperature = d.double(forKey: "aiTemperature")
        aiEffort = d.string(forKey: "aiEffort")!
        aiFallbacks = d.bool(forKey: "aiFallbacks")
        aiSystemPrompt = d.string(forKey: "aiSystemPrompt")!
        aiStream = d.bool(forKey: "aiStream")
        aiHistoryTurns = d.integer(forKey: "aiHistoryTurns")
        aiVisionModel = d.string(forKey: "aiVisionModel")!
        meName = d.string(forKey: "meName")!
        meAbout = d.string(forKey: "meAbout")!
        meGrade = d.string(forKey: "meGrade")!
        meSubjects = d.string(forKey: "meSubjects")!
        meLanguages = d.string(forKey: "meLanguages")!
        meStyle = d.string(forKey: "meStyle")!
        meVocabulary = d.string(forKey: "meVocabulary")!
        meIncludeInPrompt = d.bool(forKey: "meIncludeInPrompt")
        aiImagePrompt = d.string(forKey: "aiImagePrompt")!
        aiAutoAnswerGlassesPhoto = d.bool(forKey: "aiAutoAnswerGlassesPhoto")
        speechLocale = d.string(forKey: "speechLocale")!
        onDeviceRecognition = d.bool(forKey: "onDeviceRecognition")
        speakAnswers = d.bool(forKey: "speakAnswers")
        ttsVoiceId = d.string(forKey: "ttsVoiceId")!
        ttsRate = d.double(forKey: "ttsRate")
        ttsPitch = d.double(forKey: "ttsPitch")
        listenOnGlassesWake = d.bool(forKey: "listenOnGlassesWake")
        silenceSeconds = d.double(forKey: "silenceSeconds")
        voiceVerifyEnabled = d.bool(forKey: "voiceVerifyEnabled")
        voiceVerifyThreshold = d.double(forKey: "voiceVerifyThreshold")
        autoTranscribe = d.bool(forKey: "autoTranscribe")
        autoSummarize = d.bool(forKey: "autoSummarize")
        summaryPrompt = d.string(forKey: "summaryPrompt")!
    }

    var accentColor: Color { Color(hex: accentHex) ?? .teal }

    var preferredScheme: ColorScheme? {
        switch colorScheme { case 1: return .light; case 2: return .dark; default: return nil }
    }

    /// Exports every non-secret setting as JSON (local backup instead of a paid cloud sync).
    func exportJSON() -> Data {
        let keys = d.dictionaryRepresentation().filter { k, _ in AppSettings.exportedKeys.contains(k) }
        return (try? JSONSerialization.data(withJSONObject: keys, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    static let exportedKeys: Set<String> = [
        "accentHex", "colorScheme", "compactDashboard", "galleryColumns", "hapticsEnabled", "autoReconnect", "nameFilter",
        "showAllBleDevices", "syncTimeOnConnect", "requestTimeoutSeconds", "bleFastPhoto", "blePacketSizeOverride",
        "blePhotoTimeout", "blePhotoRetry", "strictPhotoEnd", "savePhotosToCameraRoll", "wifiRoute", "hotspotSSID",
        "glassesApSSID", "wifiModeOverride", "wifiChannel", "manualEndpoint", "fileManagerTimeout", "downloadConcurrency",
        "downloadRetries", "resumeDownloads", "skipAlreadyDownloaded", "syncPhotosOverWifi", "syncVideosOverWifi",
        "syncAudioOverWifi", "smallestFirst", "idleAutoSync", "instantPhotoSync", "autoEnhancePhotos", "aiPhotoPrep", "showTabLabels", "glassStyle", "remoteConfigEnabled", "remoteConfigURL", "webModulesEnabled", "protocolEngine", "webBaseURL", "webInspectable", "idleSeconds", "idleOnlyWhenCharging",
        "idleMinGlassesBattery", "idleMinPending", "aiProvider", "aiBaseURL", "aiModel", "aiMaxTokens", "aiTemperature", "aiEffort", "aiFallbacks",
        "aiSystemPrompt", "aiStream", "aiHistoryTurns", "aiVisionModel", "meName", "meAbout", "meGrade", "meSubjects",
        "meLanguages", "meStyle", "meVocabulary", "meIncludeInPrompt", "aiImagePrompt", "aiAutoAnswerGlassesPhoto", "speechLocale",
        "onDeviceRecognition", "speakAnswers", "ttsVoiceId", "ttsRate", "ttsPitch", "listenOnGlassesWake",
        "silenceSeconds", "voiceVerifyEnabled", "voiceVerifyThreshold", "autoTranscribe", "autoSummarize", "summaryPrompt",
    ]

    /// Re-reads every option from UserDefaults (after an import or a remote config), so it applies at once.
    func reloadFromDefaults() {
        accentHex = d.string(forKey: "accentHex")!
        colorScheme = d.integer(forKey: "colorScheme")
        compactDashboard = d.bool(forKey: "compactDashboard")
        galleryColumns = d.integer(forKey: "galleryColumns")
        hapticsEnabled = d.bool(forKey: "hapticsEnabled")
        autoReconnect = d.bool(forKey: "autoReconnect")
        lastPeripheralId = d.string(forKey: "lastPeripheralId")!
        nameFilter = d.string(forKey: "nameFilter")!
        showAllBleDevices = d.bool(forKey: "showAllBleDevices")
        syncTimeOnConnect = d.bool(forKey: "syncTimeOnConnect")
        requestTimeoutSeconds = d.double(forKey: "requestTimeoutSeconds")
        bleFastPhoto = d.bool(forKey: "bleFastPhoto")
        blePacketSizeOverride = d.integer(forKey: "blePacketSizeOverride")
        blePhotoTimeout = d.double(forKey: "blePhotoTimeout")
        blePhotoRetry = d.bool(forKey: "blePhotoRetry")
        strictPhotoEnd = d.bool(forKey: "strictPhotoEnd")
        savePhotosToCameraRoll = d.bool(forKey: "savePhotosToCameraRoll")
        wifiRoute = d.integer(forKey: "wifiRoute")
        hotspotSSID = d.string(forKey: "hotspotSSID")!
        glassesApSSID = d.string(forKey: "glassesApSSID")!
        wifiModeOverride = d.integer(forKey: "wifiModeOverride")
        wifiChannel = d.integer(forKey: "wifiChannel")
        manualEndpoint = d.string(forKey: "manualEndpoint")!
        fileManagerTimeout = d.double(forKey: "fileManagerTimeout")
        downloadConcurrency = d.integer(forKey: "downloadConcurrency")
        downloadRetries = d.integer(forKey: "downloadRetries")
        resumeDownloads = d.bool(forKey: "resumeDownloads")
        skipAlreadyDownloaded = d.bool(forKey: "skipAlreadyDownloaded")
        syncPhotosOverWifi = d.bool(forKey: "syncPhotosOverWifi")
        syncVideosOverWifi = d.bool(forKey: "syncVideosOverWifi")
        syncAudioOverWifi = d.bool(forKey: "syncAudioOverWifi")
        smallestFirst = d.bool(forKey: "smallestFirst")
        idleAutoSync = d.bool(forKey: "idleAutoSync")
        instantPhotoSync = d.bool(forKey: "instantPhotoSync")
        autoEnhancePhotos = d.bool(forKey: "autoEnhancePhotos")
        aiPhotoPrep = d.bool(forKey: "aiPhotoPrep")
        showTabLabels = d.bool(forKey: "showTabLabels")
        glassStyle = d.bool(forKey: "glassStyle")
        remoteConfigEnabled = d.bool(forKey: "remoteConfigEnabled")
        webModulesEnabled = d.bool(forKey: "webModulesEnabled")
        protocolEngine = d.string(forKey: "protocolEngine") ?? "script"
        webBaseURL = d.string(forKey: "webBaseURL") ?? WebModuleStore.defaultBase
        webInspectable = d.bool(forKey: "webInspectable")
        remoteConfigURL = d.string(forKey: "remoteConfigURL") ?? RemoteConfig.defaultURL
        idleSeconds = d.double(forKey: "idleSeconds")
        idleOnlyWhenCharging = d.bool(forKey: "idleOnlyWhenCharging")
        idleMinGlassesBattery = d.integer(forKey: "idleMinGlassesBattery")
        idleMinPending = d.integer(forKey: "idleMinPending")
        aiProvider = d.string(forKey: "aiProvider")!
        aiBaseURL = d.string(forKey: "aiBaseURL")!
        aiModel = d.string(forKey: "aiModel")!
        aiMaxTokens = d.integer(forKey: "aiMaxTokens")
        aiTemperature = d.double(forKey: "aiTemperature")
        aiEffort = d.string(forKey: "aiEffort")!
        aiFallbacks = d.bool(forKey: "aiFallbacks")
        aiSystemPrompt = d.string(forKey: "aiSystemPrompt")!
        aiStream = d.bool(forKey: "aiStream")
        aiHistoryTurns = d.integer(forKey: "aiHistoryTurns")
        aiVisionModel = d.string(forKey: "aiVisionModel")!
        meName = d.string(forKey: "meName")!
        meAbout = d.string(forKey: "meAbout")!
        meGrade = d.string(forKey: "meGrade")!
        meSubjects = d.string(forKey: "meSubjects")!
        meLanguages = d.string(forKey: "meLanguages")!
        meStyle = d.string(forKey: "meStyle")!
        meVocabulary = d.string(forKey: "meVocabulary")!
        meIncludeInPrompt = d.bool(forKey: "meIncludeInPrompt")
        aiImagePrompt = d.string(forKey: "aiImagePrompt")!
        aiAutoAnswerGlassesPhoto = d.bool(forKey: "aiAutoAnswerGlassesPhoto")
        speechLocale = d.string(forKey: "speechLocale")!
        onDeviceRecognition = d.bool(forKey: "onDeviceRecognition")
        speakAnswers = d.bool(forKey: "speakAnswers")
        ttsVoiceId = d.string(forKey: "ttsVoiceId")!
        ttsRate = d.double(forKey: "ttsRate")
        ttsPitch = d.double(forKey: "ttsPitch")
        listenOnGlassesWake = d.bool(forKey: "listenOnGlassesWake")
        silenceSeconds = d.double(forKey: "silenceSeconds")
        voiceVerifyEnabled = d.bool(forKey: "voiceVerifyEnabled")
        voiceVerifyThreshold = d.double(forKey: "voiceVerifyThreshold")
        autoTranscribe = d.bool(forKey: "autoTranscribe")
        autoSummarize = d.bool(forKey: "autoSummarize")
        summaryPrompt = d.string(forKey: "summaryPrompt")!
    }

    /// Imports a JSON backup; the app reloads the values on next launch.
    func importJSON(_ data: Data) -> Bool {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        for (k, v) in dict where AppSettings.exportedKeys.contains(k) { d.set(v, forKey: k) }
        reloadFromDefaults()
        return true
    }
}

struct AIPreset: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let provider: String // anthropic / openai / custom
    let baseURL: String
    let model: String
    let visionModel: String
    let note: String

    /// Model names are editable defaults; check each vendor's console for the current ones.
    static let all: [AIPreset] = [
        AIPreset(name: "Claude（Anthropic）", provider: "anthropic", baseURL: "https://api.anthropic.com", model: "claude-opus-5-5", visionModel: "", note: "console.anthropic.com 获取 Key"),
        AIPreset(name: "Claude Haiku（便宜快速）", provider: "anthropic", baseURL: "https://api.anthropic.com", model: "claude-haiku-5-5", visionModel: "", note: "同一个 Anthropic Key"),
        AIPreset(name: "DeepSeek", provider: "openai", baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat", visionModel: "", note: "platform.deepseek.com 拿 Key（很便宜）。DeepSeek 接口不能看图，拍题请用能看图的厂商"),
        AIPreset(name: "通义千问", provider: "openai", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-plus", visionModel: "qwen-vl-max", note: "阿里云百炼"),
        AIPreset(name: "Kimi（月之暗面）", provider: "openai", baseURL: "https://api.moonshot.cn/v1", model: "moonshot-v1-8k", visionModel: "moonshot-v1-8k-vision-preview", note: ""),
        AIPreset(name: "免费：智谱 GLM-Flash（能看图）", provider: "openai", baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-4-flash", visionModel: "glm-4v-flash", note: "Flash 系列免费，注册 bigmodel.cn 拿 Key；拍题能用"),
        AIPreset(name: "智谱 GLM", provider: "openai", baseURL: "https://open.bigmodel.cn/api/paas/v4", model: "glm-4-plus", visionModel: "glm-4v-plus", note: ""),
        AIPreset(name: "豆包（火山方舟）", provider: "openai", baseURL: "https://ark.cn-beijing.volces.com/api/v3", model: "", visionModel: "", note: "模型填你在方舟创建的接入点 ID"),
        AIPreset(name: "硅基流动", provider: "openai", baseURL: "https://api.siliconflow.cn/v1", model: "Qwen/Qwen2.5-72B-Instruct", visionModel: "Qwen/Qwen2.5-VL-72B-Instruct", note: ""),
        AIPreset(name: "OpenAI", provider: "openai", baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini", visionModel: "", note: ""),
        AIPreset(name: "Gemini", provider: "openai", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.0-flash", visionModel: "", note: "OpenAI 兼容接口"),
        AIPreset(name: "OpenRouter", provider: "openai", baseURL: "https://openrouter.ai/api/v1", model: "anthropic/claude-opus-5-5", visionModel: "", note: "一个 Key 用多家模型"),
        AIPreset(name: "自建服务器", provider: "custom", baseURL: "http://192.168.1.10:8787/ask", model: "", visionModel: "", note: "以后连你自己的机器，见 README"),
    ]
}

extension AppSettings {
    func apply(_ p: AIPreset) {
        aiProvider = p.provider
        aiBaseURL = p.baseURL
        if !p.model.isEmpty { aiModel = p.model }
        aiVisionModel = p.visionModel
    }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
