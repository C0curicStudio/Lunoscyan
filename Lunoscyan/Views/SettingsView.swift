// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var glasses: GlassesManager

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { PersonalView() } label: { Label("个人信息与音色", systemImage: "person.crop.circle") }
                    NavigationLink { AISettingsView() } label: { Label("AI 厂商与模型", systemImage: "sparkles") }
                    NavigationLink { VoiceCommandsView() } label: { Label("语音指令与拍题", systemImage: "text.bubble") }
                    NavigationLink { VoiceSettingsView() } label: { Label("语音识别与朗读", systemImage: "waveform") }
                }
                Section {
                    NavigationLink { GlassesSettingsView() } label: { Label("眼镜与蓝牙", systemImage: "eyeglasses") }
                    NavigationLink { TransferSettingsView() } label: { Label("传输（蓝牙照片 / 本地网络）", systemImage: "arrow.left.arrow.right") }
                    NavigationLink { AppearanceView() } label: { Label("外观", systemImage: "paintpalette") }
                    NavigationLink { RemoteConfigView() } label: { Label("远程配置（GitHub）", systemImage: "icloud.and.arrow.down") }
                }
                Section {
                    NavigationLink { DataView() } label: { Label("备份与数据", systemImage: "externaldrive") }
                    NavigationLink { LogView() } label: { Label("日志（出问题时复制给我）", systemImage: "doc.plaintext") }
                    NavigationLink { AboutView() } label: { Label("关于", systemImage: "info.circle") }
                }
            }
            .navigationTitle("设置")
        }
    }
}

// MARK: - Personal

struct PersonalView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var voice = VoiceProfileStore.shared

    var body: some View {
        Form {
            Section {
                TextField("怎么称呼你", text: $settings.meName)
                TextField("年级 / 身份", text: $settings.meGrade)
                TextField("在学的科目", text: $settings.meSubjects)
                TextField("语言", text: $settings.meLanguages)
                TextField("回答风格", text: $settings.meStyle, axis: .vertical)
                TextField("关于我（爱好、目标、教材版本…）", text: $settings.meAbout, axis: .vertical).lineLimit(2...6)
                Toggle("发给 AI，让它了解我", isOn: $settings.meIncludeInPrompt)
            } header: { Text("个人资料") } footer: { Text("只存在这台手机上，每次提问时附在提示词里。") }

            Section {
                TextField("例如：二次函数，勾股定理，passé composé，班主任王老师", text: $settings.meVocabulary, axis: .vertical).lineLimit(2...6)
            } header: { Text("常用词（让识别听懂你）") } footer: { Text("人名、专业词、法语词等。会交给语音识别作为优先词，也会告诉 AI。") }

            Section {
                NavigationLink { VoiceEnrollView() } label: {
                    HStack {
                        Label("个人音色", systemImage: "person.wave.2")
                        Spacer()
                        Text(voice.isEnrolled ? "已录 \(voice.profile?.takes.count ?? 0) 段" : "未录入").foregroundStyle(.secondary)
                    }
                }
                Toggle("只回答我的声音", isOn: $settings.voiceVerifyEnabled).disabled(!voice.isEnrolled)
                if settings.voiceVerifyEnabled {
                    VStack(alignment: .leading) {
                        Text(String(format: "相似度门槛 %.2f", settings.voiceVerifyThreshold))
                        Slider(value: $settings.voiceVerifyThreshold, in: 0.5...0.99)
                        if let s = voice.lastScore { Text(String(format: "上一次说话的相似度：%.2f", s)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            } header: { Text("音色") } footer: { Text("在手机上计算的简易声纹，不上传。旁边有人说话时，可以开启「只回答我的声音」。") }
        }
        .navigationTitle("个人信息")
    }
}

struct VoiceEnrollView: View {
    @ObservedObject var voice = VoiceProfileStore.shared
    @ObservedObject var speech = SpeechService.shared
    @EnvironmentObject var glasses: GlassesManager
    @State private var index = 0
    @State private var message: String?
    @State private var recording = false
    @State private var useGlasses = false
    @State private var player: AVAudioPlayer?

    var body: some View {
        List {
            Section {
                Text("请读：").font(.caption).foregroundStyle(.secondary)
                Text(VoiceProfileStore.phrases[index % VoiceProfileStore.phrases.count]).font(.title3)
                Toggle("用眼镜麦克风录（推荐，和平时一样）", isOn: $useGlasses).disabled(!glasses.isReady)
                Button(recording ? "录音中… \(speech.partial)" : "开始读这句") {
                    recording = true; message = nil
                    Task {
                        let phrase = VoiceProfileStore.phrases[index % VoiceProfileStore.phrases.count]
                        if let r = await speech.listen(preferGlasses: useGlasses && glasses.isReady, maxSeconds: 10) {
                            message = voice.addTake(samples: r.samples, phrase: phrase) ?? "✅ 已保存（识别为：\(r.text)）"
                            if message?.hasPrefix("✅") == true { index += 1 }
                        } else { message = "没有录到：请在 设置 → 隐私 → 麦克风/语音识别 允许 Lunoscyan，再试一次" }
                        recording = false
                    }
                }.disabled(recording)
                if let m = message { Text(m).font(.caption) }
            } footer: { Text("至少录 3 句，越多越准。安静环境，正常音量。") }

            if let p = voice.profile {
                Section("已录（\(p.takes.count)）") {
                    TextField("名字", text: Binding(get: { p.name }, set: { voice.rename($0) }))
                    ForEach(p.takes) { t in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(t.phrase).lineLimit(1)
                                Text(String(format: "%.1f 秒", t.seconds)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { player = try? AVAudioPlayer(contentsOf: voice.url(for: t)); player?.play() } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { idx in idx.map { p.takes[$0] }.forEach(voice.removeTake) }
                    Button("全部清除", role: .destructive) { voice.reset() }
                }
                Section {
                    Button("测试：说一句话看相似度") {
                        Task {
                            if let r = await speech.listen(preferGlasses: useGlasses && glasses.isReady, maxSeconds: 8),
                               let s = voice.score(r.samples) {
                                message = String(format: "相似度 %.2f", s)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("个人音色")
        .task { _ = await SpeechService.requestPermissions() }
    }
}

// MARK: - AI

struct AISettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var key = ""
    @State private var testResult: String?
    @State private var testing = false
    @State private var autoKey = ""
    @State private var autoAddr = ""
    @State private var detecting = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("一键自动对接").font(.headline)
                    SecureField("粘贴令牌 / API Key", text: $autoKey)
                    TextField("中转站地址（官方厂商可留空）", text: $autoAddr).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(detecting ? "识别中…" : "自动识别厂商和模型") {
                        detecting = true; testResult = nil
                        Task {
                            do { testResult = "✅ " + (try await AIClient().autoDetect(key: autoKey, address: autoAddr)); key = settings.apiKey }
                            catch { testResult = "❌ " + error.localizedDescription }
                            detecting = false
                        }
                    }.buttonStyle(.borderedProminent).disabled(detecting || autoKey.isEmpty)
                }.padding(.vertical, 4)
                Menu {
                    ForEach(RemoteConfig.shared.presets + AIPreset.all) { p in Button(p.name) { settings.apply(p); key = settings.apiKey } }
                } label: { Label("选择厂商预设", systemImage: "list.bullet") }
                Picker("接口类型", selection: $settings.aiProvider) {
                    Text("Claude（Anthropic）").tag("anthropic")
                    Text("OpenAI 兼容（国内厂商等）").tag("openai")
                    Text("自建服务器").tag("custom")
                }
                TextField("服务器地址", text: $settings.aiBaseURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { key = settings.apiKey }
                SecureField("API Key（每个服务器单独保存）", text: $key)
                    .onChange(of: key) { _, v in settings.apiKey = v }
                TextField("模型", text: $settings.aiModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("拍照用的视觉模型（留空=同上）", text: $settings.aiVisionModel).textInputAutocapitalization(.never).autocorrectionDisabled()
                if let p = (RemoteConfig.shared.presets + AIPreset.all).first(where: { $0.baseURL == settings.aiBaseURL }), !p.note.isEmpty {
                    Text(p.note).font(.caption).foregroundStyle(.secondary)
                }
                Button(testing ? "测试中…" : "测试并自动选模型") {
                    testing = true; testResult = nil
                    Task {
                        do {
                            var note = ""
                            if settings.aiProvider == "openai" && settings.aiModel.isEmpty { note = (try? await AIClient().autoConfigure()).map { $0 + "\n" } ?? "" }
                            testResult = "✅ " + note + (try await AIClient().send(history: [ChatMessage(role: .user, text: "用一句话回复：连接成功")], system: "简短回答"))
                        }
                        catch { testResult = "❌ " + error.localizedDescription }
                        testing = false
                    }
                }.disabled(testing)
                if let t = testResult { Text(t).font(.caption) }
            } header: { Text("服务") } footer: {
                Text("Claude 用 API Key（console.anthropic.com），按用量计费，和 Claude App 的订阅是分开的。国内厂商选 OpenAI 兼容即可。")
            }

            if settings.aiProvider == "anthropic" {
                Section("Claude") {
                    Picker("思考强度", selection: $settings.aiEffort) {
                        ForEach(["low", "medium", "high", "xhigh", "max"], id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("被拒答时自动换模型重试", isOn: $settings.aiFallbacks)
                }
            } else if settings.aiProvider == "openai" {
                Section("采样") {
                    VStack(alignment: .leading) {
                        Text(String(format: "温度 %.1f", settings.aiTemperature))
                        Slider(value: $settings.aiTemperature, in: 0...1.5)
                    }
                }
            }

            Section("回答") {
                Stepper("最长 \(settings.aiMaxTokens) tokens", value: $settings.aiMaxTokens, in: 256...64000, step: 256)
                Stepper("带上最近 \(settings.aiHistoryTurns) 条对话", value: $settings.aiHistoryTurns, in: 1...50)
                Toggle("流式输出", isOn: $settings.aiStream)
                Toggle("朗读答案", isOn: $settings.speakAnswers)
            }
            Section("系统提示词") {
                TextEditor(text: $settings.aiSystemPrompt).frame(minHeight: 120)
                Button("恢复默认") { settings.aiSystemPrompt = AppSettings.defaultSystemPrompt }
            }
            Section("「问这张图」的默认问题") {
                TextEditor(text: $settings.aiImagePrompt).frame(minHeight: 80)
            }
        }
        .navigationTitle("AI")
        .onAppear { key = settings.apiKey }
    }
}

// MARK: - Voice commands

struct VoiceCommandsView: View {
    @ObservedObject var assistant = Assistant.shared
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("眼镜唤醒后由手机接管提问", isOn: $settings.listenOnGlassesWake)
                Toggle("按眼镜 AI 键拍照后自动回答", isOn: $settings.aiAutoAnswerGlassesPhoto)
                Picker("AI 键照片用哪个指令", selection: Binding(get: { assistant.photoButtonCommandId ?? UUID() }, set: { assistant.photoButtonCommandId = $0 })) {
                    ForEach(assistant.commands.filter(\.takesPhoto)) { Text($0.name).tag($0.id) }
                }
            } footer: { Text("唤醒词是眼镜自带的那个（或 AI 手势）。唤醒后说出下面的关键词，就会执行对应指令；没有匹配到时直接把你的话发给 AI。") }

            ForEach($assistant.commands) { $c in
                Section {
                    Toggle("启用", isOn: $c.enabled)
                    TextField("名称", text: $c.name)
                    TextField("关键词（逗号分隔）", text: Binding(get: { c.keywords.joined(separator: "，") },
                                                       set: { c.keywords = $0.components(separatedBy: CharacterSet(charactersIn: ",，、")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }))
                    Toggle("先用眼镜拍照", isOn: $c.takesPhoto)
                    TextEditor(text: $c.prompt).frame(minHeight: 90)
                }
            }
            .onDelete { assistant.commands.remove(atOffsets: $0) }
            Section {
                Button("添加指令") { assistant.commands.append(VoiceCommand(name: "新指令", keywords: ["关键词"], takesPhoto: true, prompt: "")) }
                Button("恢复默认指令", role: .destructive) { assistant.commands = VoiceCommand.defaults }
            }
        }
        .navigationTitle("语音指令")
    }
}

struct VoiceSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    let locales = [("zh-CN", "中文（普通话）"), ("zh-HK", "粤语"), ("en-US", "English"), ("fr-FR", "Français")]

    var body: some View {
        Form {
            Section("识别") {
                Picker("语言", selection: $settings.speechLocale) { ForEach(locales, id: \.0) { Text($0.1).tag($0.0) } }
                Toggle("尽量在手机上识别（离线、更私密）", isOn: $settings.onDeviceRecognition)
                VStack(alignment: .leading) {
                    Text(String(format: "停顿 %.1f 秒算说完", settings.silenceSeconds))
                    Slider(value: $settings.silenceSeconds, in: 0.6...4)
                }
            }
            Section("朗读") {
                Picker("声音", selection: $settings.ttsVoiceId) {
                    Text("系统默认").tag("")
                    ForEach(SpeechService.voices.filter { $0.language.hasPrefix(String(settings.speechLocale.prefix(2))) }, id: \.identifier) {
                        Text("\($0.name)（\($0.language)）").tag($0.identifier)
                    }
                }
                VStack(alignment: .leading) {
                    Text(String(format: "语速 %.2f", settings.ttsRate)); Slider(value: $settings.ttsRate, in: 0.3...0.7)
                    Text(String(format: "音调 %.2f", settings.ttsPitch)); Slider(value: $settings.ttsPitch, in: 0.6...1.6)
                }
                Button("试听") { Task { await SpeechService.shared.speak("你好，我会通过眼镜读出答案。") } }
            }
            Section {
                Button("请求麦克风和语音识别权限") { Task { _ = await SpeechService.requestPermissions() } }
            }
        }
        .navigationTitle("语音")
    }
}

// MARK: - Glasses & transfer

struct GlassesSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var glasses: GlassesManager

    var body: some View {
        Form {
            Section("连接") {
                Toggle("自动重连上次的眼镜", isOn: $settings.autoReconnect)
                Toggle("连接后同步时间", isOn: $settings.syncTimeOnConnect)
                Stepper(String(format: "命令超时 %.0f 秒", settings.requestTimeoutSeconds), value: $settings.requestTimeoutSeconds, in: 3...30)
                Button("忘记这副眼镜", role: .destructive) { glasses.forget() }
            }
            if glasses.isReady {
                Section("信息") {
                    LabeledContent("序列号", value: glasses.status.serial ?? "-")
                    LabeledContent("Wi-Fi 能力", value: glasses.status.wifiSupportMask.map { String(format: "0x%02X", $0) } ?? "-")
                    LabeledContent("相机协处理器", value: glasses.status.cameraCoprocessorType.map(String.init) ?? "-")
                    LabeledContent("工作状态", value: glasses.status.workState.map { String(format: "0x%02X", $0) } ?? "-")
                    if let v = glasses.status.videoLimit { LabeledContent("录像上限", value: "\(v) 秒") }
                }
            }
        }
        .navigationTitle("眼镜")
    }
}

struct TransferSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var hotspotPw = ""
    @State private var apPw = ""

    var body: some View {
        Form {
            Section {
                Toggle("蓝牙极速模式（无响应写入）", isOn: $settings.bleFastPhoto)
                Stepper(settings.blePacketSizeOverride == 0 ? "包长：自动协商" : "包长：\(settings.blePacketSizeOverride) B",
                        value: $settings.blePacketSizeOverride, in: 0...260, step: 20)
                Stepper(String(format: "照片超时 %.0f 秒", settings.blePhotoTimeout), value: $settings.blePhotoTimeout, in: 15...180, step: 5)
                Toggle("快速失败时自动重拍一次", isOn: $settings.blePhotoRetry)
                Toggle("严格检查 JPEG 结尾", isOn: $settings.strictPhotoEnd)
                Toggle("照片/视频同时存到系统相册", isOn: $settings.savePhotosToCameraRoll)
            } header: { Text("照片：蓝牙直传") } footer: { Text("改了极速模式或包长后，断开重连生效。") }

            Section {
                Picker("方式", selection: $settings.wifiRoute) {
                    Text("眼镜连 iPhone 个人热点").tag(0)
                    Text("iPhone 自动连眼镜热点（推荐，同原厂）").tag(1)
                }
                if settings.wifiRoute == 0 {
                    TextField("个人热点名称（设置 → 通用 → 关于本机 → 名称）", text: $settings.hotspotSSID).autocorrectionDisabled()
                    SecureField("个人热点密码", text: $hotspotPw).onChange(of: hotspotPw) { _, v in settings.hotspotPassword = v }
                } else {
                    TextField("眼镜热点名称", text: $settings.glassesApSSID).autocorrectionDisabled()
                    SecureField("眼镜热点密码（≥8 位，留空自动生成）", text: $apPw).onChange(of: apPw) { _, v in settings.glassesApPassword = v }
                }
            } header: { Text("视频：本地网络") } footer: {
                Text(settings.wifiRoute == 0
                     ? "同步时打开 设置 → 个人热点 →「允许其他人加入」，并在设置里打开「最大兼容性」。眼镜加入后就能高速下载，不消耗流量。"
                     : "同步时会弹出「想要加入无线局域网」，点「加入」即可。如果没弹窗（签名没带热点权限），到 设置 → Wi-Fi 手动连眼镜热点。")
            }

            Section("空闲自动同步") {
                Toggle("眼镜拍照后自动传到手机", isOn: $settings.instantPhotoSync)
                Toggle("新照片自动增强（清晰度、色彩）", isOn: $settings.autoEnhancePhotos)
                Toggle("拍题前拉平纸张、提高对比（AI 更准）", isOn: $settings.aiPhotoPrep)
                Toggle("空闲时自动切到本地网络同步", isOn: $settings.idleAutoSync)
                Stepper(String(format: "空闲 %.0f 秒后开始", settings.idleSeconds), value: $settings.idleSeconds, in: 10...600, step: 5)
                Stepper("至少 \(settings.idleMinPending) 个新文件", value: $settings.idleMinPending, in: 1...50)
                Stepper("眼镜电量 ≥ \(settings.idleMinGlassesBattery)%", value: $settings.idleMinGlassesBattery, in: 0...90, step: 5)
                Toggle("仅手机充电时", isOn: $settings.idleOnlyWhenCharging)
                Toggle("同步照片", isOn: $settings.syncPhotosOverWifi)
                Toggle("同步视频", isOn: $settings.syncVideosOverWifi)
                Toggle("同步音频", isOn: $settings.syncAudioOverWifi)
            }

            Section("下载优化") {
                Stepper("并行下载 \(settings.downloadConcurrency) 个", value: $settings.downloadConcurrency, in: 1...6)
                Stepper("失败重试 \(settings.downloadRetries) 次", value: $settings.downloadRetries, in: 0...8)
                Toggle("断点续传", isOn: $settings.resumeDownloads)
                Toggle("跳过已下载", isOn: $settings.skipAlreadyDownloaded)
                Toggle("先下小文件（照片 → 音频 → 视频）", isOn: $settings.smallestFirst)
                Stepper(String(format: "等待眼镜地址 %.0f 秒", settings.fileManagerTimeout), value: $settings.fileManagerTimeout, in: 20...180, step: 10)
            }

            Section {
                Picker("Wi-Fi 模式参数", selection: $settings.wifiModeOverride) {
                    Text("自动").tag(-1); Text("0 连热点").tag(0); Text("1 眼镜热点").tag(1); Text("2 直连").tag(2)
                }
                Stepper("信道 \(settings.wifiChannel == 0 ? "自动" : String(settings.wifiChannel))", value: $settings.wifiChannel, in: 0...165)
                TextField("手动服务器地址（调试，如 http://172.20.10.5:8080/）", text: $settings.manualEndpoint).keyboardType(.URL).textInputAutocapitalization(.never)
                Button("忘记下载记录（下次全部重新下载）") { MediaLibrary.shared.resetDownloadHistory() }
            } header: { Text("高级") }
        }
        .navigationTitle("传输")
        .onAppear { hotspotPw = settings.hotspotPassword; apPw = settings.glassesApPassword }
    }
}

// MARK: - Appearance / data / log / about

struct AppearanceView: View {
    @EnvironmentObject var settings: AppSettings
    let colors = ["#2BB3C0", "#5B6CFF", "#FF6B6B", "#F5A524", "#22C55E", "#A855F7", "#111827"]

    var body: some View {
        Form {
            Picker("外观", selection: $settings.colorScheme) { Text("跟随系统").tag(0); Text("浅色").tag(1); Text("深色").tag(2) }
            Section("主题色") {
                HStack {
                    ForEach(colors, id: \.self) { c in
                        Circle().fill(Color(hex: c) ?? .gray).frame(width: 32, height: 32)
                            .overlay { if settings.accentHex == c { Image(systemName: "checkmark").foregroundStyle(.white) } }
                            .onTapGesture { settings.accentHex = c }
                    }
                }
                ColorPicker("自定义", selection: Binding(get: { settings.accentColor }, set: { settings.accentHex = $0.hexString }))
            }
            Stepper("媒体每行 \(settings.galleryColumns) 个", value: $settings.galleryColumns, in: 2...6)
            Toggle("精简首页", isOn: $settings.compactDashboard)
            Section {
                Toggle("液态玻璃效果", isOn: $settings.glassStyle)
                Toggle("底栏显示文字", isOn: $settings.showTabLabels)
            } footer: { Text("液态玻璃需要 iOS 26。远程配置里的 ui 设置会覆盖这里。") }
        }
        .navigationTitle("外观")
    }
}

extension Color {
    var hexString: String {
        let c = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

struct DataView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var importing = false
    @State private var note: String?

    var exportURL: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("lunoscyan-settings.json")
        try? settings.exportJSON().write(to: u)
        return u
    }

    var body: some View {
        Form {
            Section {
                ShareLink(item: exportURL) { Label("导出设置（不含密钥）", systemImage: "square.and.arrow.up") }
                Button("导入设置") { importing = true }
                if let n = note { Text(n).font(.caption) }
            } footer: { Text("聊天、照片、录音、笔记都在本机「文件」App → Lunoscyan 里，可以直接拷走或用 iCloud 云盘备份。") }
            Section {
                Button("清空聊天记录", role: .destructive) { ChatStore.shared.clear() }
            }
        }
        .navigationTitle("数据")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            if case .success(let url) = r, url.startAccessingSecurityScopedResource() {
                defer { url.stopAccessingSecurityScopedResource() }
                if let d = try? Data(contentsOf: url), settings.importJSON(d) { note = "已导入，重启 App 生效" } else { note = "导入失败" }
            }
        }
    }
}

struct LogView: View {
    @ObservedObject var log = AppLog.shared

    var body: some View {
        List(log.entries.reversed()) { e in
            Text(e.line).font(.system(.caption, design: .monospaced))
                .foregroundStyle(e.level == .error ? Color.red : e.level == .warn ? Color.orange : Color.primary)
        }
        .navigationTitle("日志")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { UIPasteboard.general.string = log.text } label: { Image(systemName: "doc.on.doc") }
                ShareLink(item: log.text) { Image(systemName: "square.and.arrow.up") }
                Button(role: .destructive) { log.clear() } label: { Image(systemName: "trash") }
            }
        }
    }
}

struct AboutView: View {
    var body: some View {
        Form {
            Text("Lunoscyan：xk one Pro / TuneBuds 眼镜的 SwiftUI 客户端。")
            Text("基于 CyanBridge（Apache-2.0）的协议研究改写，没有付费墙，也不含本地大模型。")
            Link("CyanBridge 源码", destination: URL(string: "https://github.com/FerSaiyan/Alternative-HeyCyan-App-and-SDK")!)
            Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")").foregroundStyle(.secondary)
        }
        .navigationTitle("关于")
    }
}

struct RemoteConfigView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var remote = RemoteConfig.shared
    @ObservedObject var web = WebModuleStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("启用远程配置", isOn: $settings.remoteConfigEnabled)
                TextField("配置地址", text: $settings.remoteConfigURL, axis: .vertical)
                    .font(.footnote.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("恢复默认地址") { settings.remoteConfigURL = RemoteConfig.defaultURL }
            } header: { Text("配置文件") } footer: {
                Text("改仓库里的 config/remote.json，App 打开或回到前台时自动拉取（GitHub 有约 5 分钟缓存）。没网时用上次的缓存。仓库是公开的，不要在里面放 API Key。")
            }
            Section("状态") {
                LabeledContent("版本", value: "v\(remote.version)")
                LabeledContent("上次拉取", value: remote.lastFetch.map { $0.formatted(date: .omitted, time: .shortened) } ?? "—")
                if let e = remote.lastError { Text(e).font(.footnote).foregroundStyle(.orange) }
                Button { remote.refresh(force: true) } label: {
                    HStack { Text("立即拉取"); if remote.fetching { Spacer(); ProgressView() } }
                }
                Button("重新应用当前版本的设置和指令") { remote.reapply() }
            }
            Section {
                Toggle("启用网页模块", isOn: $settings.webModulesEnabled)
                TextField("模块地址", text: $settings.webBaseURL, axis: .vertical)
                    .font(.footnote.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("恢复默认地址") { settings.webBaseURL = WebModuleStore.defaultBase }
                Toggle("允许 Safari 网页检查器调试", isOn: $settings.webInspectable)
                Picker("眼镜协议", selection: $settings.protocolEngine) {
                    Text("脚本（web/protocol，可远程改）").tag("script")
                    Text("内置（原生）").tag("native")
                }
                LabeledContent("模块版本", value: "v\(web.version)，\(web.modules.count) 个")
                if let e = web.lastError { Text(e).font(.footnote).foregroundStyle(.orange) }
                Button { web.refresh(force: true) } label: {
                    HStack { Text("立即更新模块"); if web.syncing { Spacer(); ProgressView() } }
                }
            } header: { Text("网页模块（web/ 文件夹）") } footer: {
                Text("模块是仓库 web/ 里的网页，可以调用拍照、AI、朗读、媒体等原生功能。只填你自己信任的地址：模块能用你的 AI Key 发请求（但读不到 Key 本身）。")
            }
        }
        .navigationTitle("远程配置")
    }
}
