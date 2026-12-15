// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AVKit

struct RecordingsView: View {
    @ObservedObject var store = RecordingStore.shared
    @ObservedObject var notes = NotesStore.shared
    @State private var section = 0

    var body: some View {
        NavigationStack {
            List {
                Picker("", selection: $section) { Text("录音").tag(0); Text("笔记").tag(1) }.pickerStyle(.segmented)
                if section == 0 {
                    Section {
                        Button {
                            store.isRecording ? store.stop() : store.start()
                        } label: {
                            HStack {
                                Image(systemName: store.isRecording ? "stop.circle.fill" : "record.circle").font(.title).foregroundStyle(.red)
                                Text(store.isRecording ? String(format: "停止  %02d:%02d", Int(store.elapsed) / 60, Int(store.elapsed) % 60) : "开始录音（课堂 / 会议）")
                            }
                        }
                    } footer: { Text("在手机上转写，可选择让 AI 总结成要点和待办。") }
                    ForEach(store.items) { r in
                        NavigationLink(value: r) {
                            VStack(alignment: .leading) {
                                Text(r.title)
                                HStack {
                                    Text(String(format: "%d:%02d", Int(r.seconds) / 60, Int(r.seconds) % 60))
                                    if r.transcript != nil { Image(systemName: "text.quote") }
                                    if r.summary != nil { Image(systemName: "sparkles") }
                                    if store.working == r.id { ProgressView().controlSize(.mini) }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in idx.map { store.items[$0] }.forEach(store.delete) }
                } else {
                    Button { notes.add(title: "新笔记", body: "") } label: { Label("新建笔记", systemImage: "plus") }
                    ForEach($notes.notes) { $n in
                        NavigationLink { NoteEditor(note: $n) } label: {
                            VStack(alignment: .leading) {
                                Text(n.title.isEmpty ? "无标题" : n.title)
                                Text(n.body).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { notes.notes.remove(atOffsets: $0) }
                }
            }
            .navigationTitle(section == 0 ? "录音" : "笔记")
            .navigationDestination(for: Recording.self) { RecordingDetail(id: $0.id) }
        }
    }
}

struct NoteEditor: View {
    @Binding var note: Note
    var body: some View {
        Form {
            TextField("标题", text: $note.title)
            TextEditor(text: $note.body).frame(minHeight: 300)
            ShareLink(item: note.title + "\n\n" + note.body)
        }
        .navigationTitle("笔记")
    }
}

struct RecordingDetail: View {
    let id: UUID
    @ObservedObject var store = RecordingStore.shared

    var body: some View {
        if let r = store.items.first(where: { $0.id == id }) {
            List {
                Section {
                    VideoPlayer(player: AVPlayer(url: store.url(for: r))).frame(height: 60)
                    TextField("标题", text: Binding(get: { r.title }, set: { var x = r; x.title = $0; store.update(x) }))
                }
                Section("AI 总结") {
                    if let s = r.summary { Text(.init(s)).textSelection(.enabled) }
                    Button(r.summary == nil ? "生成总结" : "重新总结") { Task { await store.summarize(r) } }
                        .disabled(r.transcript == nil || store.working == r.id)
                }
                Section("转写") {
                    if let t = r.transcript { Text(t).textSelection(.enabled) }
                    Button(r.transcript == nil ? "开始转写" : "重新转写") { Task { await store.transcribe(r) } }
                        .disabled(store.working == r.id)
                }
                Section {
                    ShareLink(item: [r.title, r.summary ?? "", r.transcript ?? ""].joined(separator: "\n\n"))
                    ShareLink(item: store.url(for: r)) { Label("分享音频", systemImage: "waveform") }
                    Button("存为笔记") { NotesStore.shared.add(title: r.title, body: (r.summary ?? "") + "\n\n" + (r.transcript ?? ""), tags: ["录音"]) }
                }
            }
            .navigationTitle(r.title)
            .navigationBarTitleDisplayMode(.inline)
        } else {
            Text("已删除")
        }
    }
}
