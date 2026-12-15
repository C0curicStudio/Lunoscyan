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
                            ForEach(chat.messages) { m in MessageBubble(message: m).id(m.id) }
                            if let s = chat.streaming {
                                MessageBubble(message: ChatMessage(role: .assistant, text: s.isEmpty ? "…" : s)).id("streaming")
                            }
                        }
                        .padding()
                    }
                    .onChange(of: chat.messages.count) { _, _ in withAnimation { proxy.scrollTo(chat.messages.last?.id) } }
                    .onChange(of: chat.streaming) { _, _ in proxy.scrollTo("streaming", anchor: .bottom) }
                }
                if speech.isListening {
                    HStack {
                        Image(systemName: speech.activeSource == .glasses ? "eyeglasses" : "iphone")
                        Text(speech.partial.isEmpty ? "正在听…" : speech.partial).lineLimit(2)
                        Spacer()
                        Button("停止") { speech.cancelListening() }
                    }
                    .padding(10).background(.thinMaterial)
                }
                inputBar
            }
            .navigationTitle("助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(settings.aiModel).font(.caption).foregroundStyle(.secondary)
                }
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
            } label: { Image(systemName: "camera.viewfinder").font(.title3) }
            .disabled(!glasses.isReady)

            Button {
                Task { await assistant.runVoiceTurn(preferGlasses: glasses.isReady) }
            } label: { Image(systemName: "mic").font(.title3) }

            TextField("问点什么…", text: $input, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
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
                if sending { ProgressView() } else { Image(systemName: "arrow.up.circle.fill").font(.title2) }
            }
            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || sending)
        }
        .padding(10)
        .background(.bar)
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
