// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import CoreImage
import AVFoundation

/// Photo / video editor: one-tap enhance, homework mode, filters, fine sliders. Saves a new copy.
struct MediaEditorView: View {
    let item: MediaItem
    @Environment(\.dismiss) private var dismiss
    @State private var params = EditParams.auto
    @State private var base: CIImage?          // downscaled source for fast previews
    @State private var shown: UIImage?
    @State private var original: UIImage?
    @State private var thumbs: [String: UIImage] = [:]
    @State private var comparing = false
    @State private var working = false
    @State private var message: String?
    @State private var renderTask: Task<Void, Never>?

    private var isVideo: Bool { item.kind == .video }
    private var url: URL { MediaLibrary.shared.url(for: item) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                preview
                quickRow
                filterStrip
                sliders
                if let m = message {
                    Text(m).font(.footnote).foregroundStyle(.secondary)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding()
            .animation(.smooth(duration: 0.3), value: message)
        }
        .navigationTitle(isVideo ? "增强视频" : "编辑照片")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isVideo ? "导出" : "保存") { save() }
                    .glassButton(prominent: true)
                    .disabled(working || base == nil)
            }
        }
        .task { await loadSource() }
        .onChange(of: params) { _, _ in scheduleRender() }
    }

    // MARK: Pieces

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.secondary.opacity(0.08))
            if let img = comparing ? original : shown {
                Image(uiImage: img).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .transition(.opacity)
                    .id(comparing)
            } else {
                ProgressView()
            }
            if working { ProgressView().controlSize(.large).padding(20).glassCard(radius: 18) }
            VStack {
                Spacer()
                HStack {
                    Text(comparing ? "原图" : "效果").font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 5).glassCard(radius: 12)
                    Spacer()
                    Image(systemName: "hand.tap").font(.caption).padding(8).glassCard(radius: 14)
                }
                .padding(10)
            }
        }
        .frame(minHeight: 260, maxHeight: 460)
        .animation(.smooth(duration: 0.2), value: comparing)
        .onLongPressGesture(minimumDuration: 0.05, maximumDistance: 40, perform: {}, onPressingChanged: { comparing = $0 })
        .accessibilityHint("按住看原图")
    }

    private var quickRow: some View {
        GlassRow(spacing: 10) {
            preset("一键增强", "wand.and.stars", .auto)
            if !isVideo { preset("作业模式", "doc.text.viewfinder", .homework) }
            preset("原图", "arrow.uturn.backward", .none)
        }
    }

    private func preset(_ title: String, _ icon: String, _ p: EditParams) -> some View {
        BigButton(title: title, icon: icon) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                var n = p
                n.filter = params.filter
                params = n
            }
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(ImageLab.filters, id: \.id) { f in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { params.filter = f.id }
                    } label: {
                        VStack(spacing: 4) {
                            Group {
                                if let t = thumbs[f.id] { Image(uiImage: t).resizable().scaledToFill() }
                                else { Color.secondary.opacity(0.15) }
                            }
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.accentColor, lineWidth: params.filter == f.id ? 3 : 0)
                            }
                            .scaleEffect(params.filter == f.id ? 1.06 : 1)
                            Text(f.name).font(.caption2)
                                .foregroundStyle(params.filter == f.id ? Color.accentColor : .secondary)
                        }
                    }
                    .buttonStyle(PressSpring())
                }
            }
            .padding(.vertical, 4)
        }
        .sensoryFeedback(.selection, trigger: params.filter)
    }

    private var sliders: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("智能增强（自动曝光、色彩）", isOn: $params.autoEnhance)
            if !isVideo {
                Toggle("拉平纸张（拍题）", isOn: $params.docCorrect)
                Toggle("纸更白、字更黑", isOn: $params.docBoost)
                Toggle("放大 2 倍", isOn: $params.upscale)
            }
            slider("清晰度", $params.sharpen, 0...2)
            slider("降噪", $params.denoise, 0...0.1)
            slider("曝光", $params.exposure, -2...2)
            slider("对比度", $params.contrast, 0.5...1.5)
            slider("饱和度", $params.saturation, 0...2)
            slider("自然饱和度", $params.vibrance, -1...1)
            slider("色温（冷 ← → 暖）", $params.warmth, -1...1)
        }
        .padding()
        .glassCard(radius: 20)
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: "%.2f", v.wrappedValue)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Slider(value: v, in: r)
        }
    }

    // MARK: Work

    private func loadSource() async {
        let src: CIImage? = await Task.detached { [url, isVideo] in
            if isVideo {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                guard let cg = try? await gen.image(at: .zero).image else { return nil }
                return CIImage(cgImage: cg)
            }
            guard let d = try? Data(contentsOf: url) else { return nil }
            return ImageLab.load(d)
        }.value
        guard let src else { message = "读不到文件"; return }
        let scale = min(1, 1400 / max(src.extent.width, src.extent.height))
        let small = src.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        base = small
        original = ImageLab.preview(small)
        scheduleRender()
        // Filter thumbnails.
        let tiny = small.transformed(by: CGAffineTransform(scaleX: 160 / max(small.extent.width, 1), y: 160 / max(small.extent.width, 1)))
        let t: [String: UIImage] = await Task.detached {
            var out: [String: UIImage] = [:]
            for f in ImageLab.filters {
                var p = EditParams.none
                p.filter = f.id
                if let u = ImageLab.preview(ImageLab.process(tiny, p), maxSide: 160) { out[f.id] = u }
            }
            return out
        }.value
        withAnimation(.smooth) { thumbs = t }
    }

    private func scheduleRender() {
        guard let base else { return }
        renderTask?.cancel()
        let p = params, video = isVideo
        renderTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)  // debounce slider drags
            if Task.isCancelled { return }
            let img = await Task.detached { ImageLab.preview(ImageLab.process(base, p, forVideo: video)) }.value
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.15)) { shown = img }
        }
    }

    private func save() {
        working = true
        let p = params, src = url, video = isVideo
        Task {
            defer { working = false }
            if video {
                do {
                    let out = try await ImageLab.processVideo(src, p)
                    _ = MediaLibrary.shared.add(fileAt: out, kind: .video, source: item.source,
                                                suggestedName: "video_\(MediaLibrary.stamp())_增强.mp4", remoteName: nil)
                    message = "已保存增强后的视频（原视频保留）"
                } catch { message = "导出失败：\(error.localizedDescription)" }
            } else {
                let data: Data? = await Task.detached {
                    guard let d = try? Data(contentsOf: src), let img = ImageLab.load(d) else { return nil }
                    return ImageLab.render(ImageLab.process(img, p))
                }.value
                guard let data else { message = "处理失败"; return }
                _ = MediaLibrary.shared.add(data: data, kind: .photo, source: item.source,
                                            suggestedName: "photo_\(MediaLibrary.stamp())_编辑.jpg")
                message = "已保存为新照片（原图保留）"
            }
        }
    }
}
