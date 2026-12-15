// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AVKit

struct GalleryView: View {
    @ObservedObject var library = MediaLibrary.shared
    @EnvironmentObject var settings: AppSettings
    @State private var filter: MediaKind?

    var filtered: [MediaItem] { library.items.filter { filter == nil || $0.kind == filter } }

    var body: some View {
        NavigationStack {
            ScrollView {
                Picker("类型", selection: $filter) {
                    Text("全部").tag(MediaKind?.none)
                    ForEach(MediaKind.allCases, id: \.self) { Text($0.label).tag(MediaKind?.some($0)) }
                }
                .pickerStyle(.segmented).padding(.horizontal)

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: max(2, settings.galleryColumns)), spacing: 4) {
                    ForEach(filtered) { item in
                        NavigationLink(value: item) { Thumb(item: item) }
                    }
                }
                .padding(4)
                if filtered.isEmpty {
                    Text("还没有文件。蓝牙拍的照片会立刻出现在这里，视频会在空闲时自动同步。")
                        .font(.subheadline).foregroundStyle(.secondary).padding()
                }
            }
            .navigationTitle("媒体")
            .navigationDestination(for: MediaItem.self) { MediaDetail(item: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text(ByteCountFormatter.string(fromByteCount: library.totalBytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct Thumb: View {
    let item: MediaItem
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Color.secondary.opacity(0.15)).aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image { Image(uiImage: image).resizable().scaledToFill() }
                    else { Image(systemName: item.kind.icon).font(.title).foregroundStyle(.secondary) }
                }
                .clipped()
            HStack(spacing: 3) {
                Image(systemName: item.source == .ble ? "bolt.fill" : item.source == .wifi ? "wifi" : "iphone")
                if item.kind == .video { Image(systemName: "play.fill") }
            }
            .font(.caption2).padding(4).background(.ultraThinMaterial, in: Capsule()).padding(4)
        }
        .task(id: item.id) {
            let lib = MediaLibrary.shared
            image = lib.thumbnail(for: item)
        }
    }
}

struct MediaDetail: View {
    @State var item: MediaItem
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false

    var url: URL { MediaLibrary.shared.url(for: item) }

    var body: some View {
        VStack {
            switch item.kind {
            case .photo:
                if let img = UIImage(contentsOfFile: url.path) { Image(uiImage: img).resizable().scaledToFit() }
            case .video, .audio:
                VideoPlayer(player: AVPlayer(url: url)).frame(minHeight: 260)
            }
            Form {
                LabeledContent("来源", value: item.source.label)
                LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                LabeledContent("时间", value: item.date.formatted(date: .abbreviated, time: .shortened))
                if let r = item.remoteName { LabeledContent("眼镜文件", value: r) }
                TextField("备注", text: Binding(get: { item.note ?? "" }, set: { item.note = $0; MediaLibrary.shared.update(item) }))
                if item.kind != .audio {
                    NavigationLink {
                        MediaEditorView(item: item)
                    } label: { Label(item.kind == .video ? "增强 / 调色视频" : "编辑 / 增强 / 滤镜", systemImage: "wand.and.stars") }
                }
                if item.kind == .photo {
                    Button(asking ? "正在问 AI…" : "问 AI 这张图") {
                        asking = true
                        Task {
                            if let d = try? Data(contentsOf: url) {
                                await Assistant.shared.ask(text: AppSettings.shared.aiImagePrompt, image: (d, item.fileName), system: nil, source: "phone", display: "📷 这张图")
                            }
                            asking = false
                        }
                    }.disabled(asking)
                }
                if item.kind == .audio { Button("转写这段音频") { RecordingStore.shared.importAudio(item) } }
                Button("存到系统相册") { MediaLibrary.shared.exportToPhotos(item) }.disabled(item.kind == .audio)
                ShareLink(item: url) { Label("分享（可发到 Claude App）", systemImage: "square.and.arrow.up") }
                Button("删除", role: .destructive) { MediaLibrary.shared.delete(item); dismiss() }
            }
        }
        .navigationTitle(item.fileName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
