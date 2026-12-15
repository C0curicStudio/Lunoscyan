// SPDX-License-Identifier: Apache-2.0
import SwiftUI

struct ChatView: View {
    @ObservedObject var chat = ChatStore.shared
    @ObservedObject var assistant = Assistant.shared
    @ObservedObject var speech = SpeechService.shared
    @EnvironmentObject var glasses: GlassesManager
    @EnvironmentObject var settings: AppSettings
    @State private var input = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if chat.messages.isEmpty { emptyHint }
                            ForEach(chat.messages) { m in
                                MessageBubble(message: m).id(m.id)
                                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)),
                                                            removal: .opacity))
                            }
                            if let s = chat.streaming {
                                MessageBubble(message: ChatMessage(role: .assistant, text: s.isEmpty ? "…" : s)).id("streaming")
                            }
                        }
                        .padding()
                    }
                    .onChange(of: chat.messages.count) { _, _ in withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { proxy.scrollTo(chat.messages.last?.id) } }
                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chat.messages.count)
                    .onChange(of: chat.streaming) { _, _ in proxy.scrollTo("streaming", anchor: .bottom) }
                }
                if speech.isListening {
                    HStack {
                        Image(systemName: speech.activeSource == .glasses ? "eyeglasses" : "iphone")
                        Text(speech.partial.isEmpty ? "正在听…" : speech.partial).lineLimit(2)
                        Spacer()
                        Button("停止") { speech.cancelListening() }
                    }
                    .padding(10).glassCard(radius: 18).padding(.horizontal, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                inputBar
            }
            .navigationTitle("助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { ModelSwitcher() }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("清空对话", role: .destructive) { chat.clear() }
                        Toggle("朗读答案", isOn: $settings.speakAnswers)
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("怎么用").font(.headline)
            Text("• 戴着眼镜按 AI 键：眼镜通过蓝牙把照片传给手机，Claude 解题后在眼镜里读出答案。手机可以锁屏放口袋。")
            Text("• 对眼镜说它的唤醒词，再说「这道题」「翻译」「看看」，或者直接提问。")
            Text("• 也可以在这里打字，或者点 📷 用眼镜拍照提问。")
            Text("指令和提示词都能在 设置 → 语音指令 里改。").foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding()
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    let text = input.isEmpty ? (assistant.commands.first { $0.takesPhoto }?.prompt ?? settings.aiImagePrompt) : input
                    input = ""
                    await assistant.capture(prompt: text, label: "提问", source: "phone")
                }
            } label: { Image(systemName: "camera.viewfinder").font(.title3).frame(width: 40, height: 40) }
            .glassCircle()
            .disabled(!glasses.isReady)

            Button {
                Task { await assistant.runVoiceTurn(preferGlasses: glasses.isReady) }
            } label: { Image(systemName: "mic").font(.title3).frame(width: 40, height: 40) }
            .glassCircle()

            TextField("问点什么…", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .glassCard(radius: 20)
                .focused($focused)

            Button {
                let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                input = ""
                sending = true
                Task {
                    await assistant.ask(text: text, image: nil, system: nil, source: "phone")
                    sending = false
                }
            } label: {
                if sending { ProgressView().frame(width: 40, height: 40) }
                else { Image(systemName: "arrow.up").font(.title3.weight(.semibold)).frame(width: 40, height: 40) }
            }
            .glassCircle(prominent: true)
            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || sending)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: sending)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .glassContainer(spacing: 10, barFallback: true)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: speech.isListening)
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    var isUser: Bool { message.role == .user }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
                if let f = message.imageFile, let img = UIImage(contentsOfFile: MediaLibrary.shared.folder.appendingPathComponent(f).path) {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Text(.init(message.display ?? message.text))
                    .textSelection(.enabled)
                    .padding(10)
                    .background(isUser ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                if !isUser {
                    HStack(spacing: 14) {
                        Button { UIPasteboard.general.string = message.text } label: { Image(systemName: "doc.on.doc") }
                        Button { Task { await SpeechService.shared.speak(message.text) } } label: { Image(systemName: "speaker.wave.2") }
                        Button { NotesStore.shared.add(title: String(message.text.prefix(20)), body: message.text, tags: ["助手"]) } label: { Image(systemName: "note.text.badge.plus") }
                        ShareLink(item: message.text) { Image(systemName: "square.and.arrow.up") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !isUser { Spacer(minLength: 40) }
        }
        .contextMenu {
            Button("复制") { UIPasteboard.general.string = message.text }
            Button("删除", role: .destructive) { ChatStore.shared.delete(message) }
        }
    }
}

/// Title-bar menu: switch vendor and model right from the assistant (any provider, not only Claude).
struct ModelSwitcher: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var remote = RemoteConfig.shared
    @State private var custom = false
    @State private var customName = ""

    private var recent: [String] { UserDefaults.standard.stringArray(forKey: "recentModels") ?? [] }
    private var vendor: String {
        (remote.presets + AIPreset.all).first { $0.baseURL == settings.aiBaseURL }?.name ?? settings.aiProvider
    }

    private func use(model: String) {
        settings.aiModel = model
        var r = recent.filter { $0 != model }
        r.insert(model, at: 0)
        UserDefaults.standard.set(Array(r.prefix(8)), forKey: "recentModels")
    }

    var body: some View {
        Menu {
            Section("厂商") {
                ForEach(remote.presets + AIPreset.all) { p in
                    Button {
                        settings.apply(p); use(model: settings.aiModel)
                    } label: {
                        if p.baseURL == settings.aiBaseURL && p.model == settings.aiModel { Label(p.name, systemImage: "checkmark") }
                        else { Text(p.name) }
                    }
                }
            }
            if !recent.isEmpty {
                Section("最近用过的模型") {
                    ForEach(recent, id: \.self) { m in
                        Button { use(model: m) } label: {
                            if m == settings.aiModel { Label(m, systemImage: "checkmark") } else { Text(m) }
                        }
                    }
                }
            }
            Button { customName = settings.aiModel; custom = true } label: { Label("输入模型名…", systemImage: "pencil") }
        } label: {
            VStack(spacing: 0) {
                Text("助手").font(.headline)
                HStack(spacing: 3) {
                    Text("\(vendor) · \(settings.aiModel)").lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .contentTransition(.numericText())
            .animation(.smooth, value: settings.aiModel)
        }
        .alert("模型名", isPresented: $custom) {
            TextField("例如 deepseek-chat、qwen-vl-max", text: $customName)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("使用") {
                let m = customName.trimmingCharacters(in: .whitespaces)
                if !m.isEmpty { use(model: m) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("用当前厂商（\(vendor)）的这个模型。换厂商的 Key 在 设置 → AI 里填，每个厂商单独保存。")
        }
    }
}
