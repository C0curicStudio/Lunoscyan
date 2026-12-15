// SPDX-License-Identifier: Apache-2.0
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var glasses: GlassesManager
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var sync = WiFiMediaSync.shared
    @ObservedObject var coordinator = TransferCoordinator.shared
    @ObservedObject var assistant = Assistant.shared
    @ObservedObject var lan = LocalNetworkPermission.shared
    @ObservedObject var remote = RemoteConfig.shared
    @State private var showScan = false

    /// true when pushed inside another NavigationStack (from the 模块 tab).
    var embedded = false

    var body: some View {
        if embedded { content } else { NavigationStack { content } }
    }

    private var content: some View {
            List {
                if remote.notice != nil || remote.updateNote != nil {
                    Section {
                        if let n = remote.notice { Label(n, systemImage: "megaphone") }
                        if let u = remote.updateNote {
                            if let url = remote.updateURL { Link(destination: url) { Label(u, systemImage: "arrow.down.app") } }
                            else { Label(u, systemImage: "arrow.down.app") }
                        }
                    }
                }
                connectionSection
                if glasses.isReady {
                    assistantSection
                    statusSection
                    controlsSection
                }
                transferSection
            }
            .navigationTitle("Lunoscyan")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showScan = true } label: { Image(systemName: "dot.radiowaves.left.and.right") }
                }
            }
            .sheet(isPresented: $showScan) { ScanSheet() }
            .refreshable { await glasses.refreshAll() }
            .animation(.smooth(duration: 0.35), value: glasses.isReady)
            .animation(.smooth(duration: 0.35), value: sync.isRunning)
            .animation(.smooth(duration: 0.35), value: remote.notice)
    }

    private var linkText: String {
        switch glasses.link {
        case .poweredOff: return "蓝牙已关闭"
        case .unauthorized: return "没有蓝牙权限"
        case .idle: return "未连接"
        case .scanning: return "扫描中…"
        case .connecting: return "连接中…"
        case .discovering: return "建立命令通道…"
        case .ready: return "已连接"
        case .failed(let m): return "失败：\(m)"
        }
    }

    private var connectionSection: some View {
        Group {
            Section {
                StatusHero(linkText: linkText)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section("连接") {
                GlassRow(spacing: 10) {
                    Button { showScan = true } label: {
                        Label("扫描", systemImage: "magnifyingglass").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .glassButton(prominent: true)
                    Button { glasses.reconnect() } label: {
                        Label("重新连接", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .glassButton()
                }
                if glasses.isReady || glasses.link == .connecting || glasses.link == .discovering {
                    Button(role: .destructive) { glasses.disconnect() } label: {
                        Text("断开连接").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .glassButton()
                    .tint(.red)
                }
            }
        }
    }

    private func batteryIcon(_ b: Int) -> String {
        b > 75 ? "battery.100" : b > 50 ? "battery.75" : b > 25 ? "battery.50" : "battery.25"
    }

    private var phaseText: String {
        switch assistant.phase {
        case .idle: return "待命：对眼镜说唤醒词或按 AI 键"
        case .listening: return "正在听…"
        case .capturing: return "蓝牙拍照中…"
        case .thinking: return "AI 思考中…"
        case .speaking: return "正在朗读答案"
        case .error(let m): return m
        }
    }

    private var assistantSection: some View {
        Section("免手机助手") {
            Text(phaseText).font(.subheadline).foregroundStyle(assistant.phase == .idle ? Color.secondary : Color.accentColor)
            GlassRow {
                BigButton(title: "拍题", icon: "doc.text.viewfinder") {
                    coordinator.markUserAction()
                    if let c = assistant.commands.first(where: { $0.takesPhoto }) {
                        Task { await assistant.capture(prompt: c.prompt, label: c.name, source: "phone") }
                    }
                }
                BigButton(title: "说话", icon: "mic.fill") {
                    coordinator.markUserAction()
                    Task { await assistant.runVoiceTurn(preferGlasses: true) }
                }
                BigButton(title: "停止", icon: "stop.fill") {
                    SpeechService.shared.cancelListening()
                    SpeechService.shared.stopSpeaking()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var statusSection: some View {
        Section("状态") {
            LabeledContent("协议", value: glasses.status.engine)
            LabeledContent("型号", value: glasses.status.model ?? "-")
            if let s = glasses.status.serial { LabeledContent("序列号", value: s) }
            LabeledContent("固件", value: glasses.status.firmware ?? "-")
            if let c = glasses.status.coprocessor { LabeledContent("相机", value: c) }
            if let s = glasses.status.storage {
                LabeledContent("存储", value: "已用 \(s.usedMiB) MB · 剩余 \(s.freeMiB) MB")
            }
            if !settings.compactDashboard {
                LabeledContent("蓝牙包长", value: "\(glasses.status.negotiatedPacket) B（眼镜 \(glasses.status.packetSize) / iOS \(glasses.status.maxWrite)）")
                if glasses.status.malformedFrames > 0 { LabeledContent("丢帧", value: "\(glasses.status.malformedFrames)") }
            }
        }
    }

    private var controlsSection: some View {
        Section("相机") {
            GlassRow {
                BigButton(title: "蓝牙极速拍照", icon: "bolt.fill") {
                    coordinator.markUserAction()
                    Task { do { _ = try await glasses.capturePhotoOverBLE() } catch { glasses.report(error) } }
                }
                BigButton(title: glasses.status.videoRecording ? "停止录像" : "录像", icon: glasses.status.videoRecording ? "stop.circle.fill" : "video.fill") {
                    coordinator.markUserAction(); Task { await glasses.toggleVideo() }
                }
                BigButton(title: glasses.status.audioRecording ? "停止录音" : "录音", icon: glasses.status.audioRecording ? "stop.circle.fill" : "mic.circle") {
                    coordinator.markUserAction(); Task { await glasses.toggleAudio() }
                }
            }.buttonStyle(.plain)
            if glasses.photoStats.inProgress || glasses.photoStats.bytes > 0 {
                let p = glasses.photoStats
                HStack {
                    if p.inProgress { ProgressView().controlSize(.small) }
                    Text(String(format: "%@ %.0f KB · %.1f 秒 · %.1f KB/s", p.inProgress ? "接收中" : "上次", Double(p.bytes) / 1024, p.seconds, p.kbps))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Button("拍照存到眼镜（之后用 Wi-Fi 取）") { coordinator.markUserAction(); Task { await glasses.takeStoredPhoto() } }
            Button("同步时间") { Task { try? await glasses.syncTime() } }
        }
    }

    private var transferSection: some View {
        Section {
            HStack {
                Image(systemName: "wifi")
                VStack(alignment: .leading, spacing: 2) {
                    Text(sync.progress.phase).font(.subheadline)
                    if sync.progress.running {
                        ProgressView(value: Double(sync.progress.done + sync.progress.failed), total: Double(max(1, sync.progress.total)))
                        Text(String(format: "%@ · %.0f KB/s", sync.progress.currentFile ?? "", sync.progress.speedKBs))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            if let n = coordinator.idleCountdown {
                Text("空闲 \(n) 秒后自动切换本地网络同步 \(coordinator.pendingEstimate) 个文件").font(.caption).foregroundStyle(.secondary)
            } else if let note = coordinator.lastAutoSyncNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if let e = sync.progress.lastError, !sync.progress.running { Text(e).font(.caption).foregroundStyle(.orange) }
            if sync.progress.running {
                Button("取消同步", role: .destructive) { sync.cancel() }
            } else {
                Button("现在同步视频/音频（本地网络）") { coordinator.syncNow() }
                    .disabled(!glasses.isReady && settings.manualEndpoint.isEmpty)
            }
            HStack {
                Text("本地网络权限")
                Spacer()
                switch lan.state {
                case .granted: Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .denied: Label("被拒绝", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                case .checking: ProgressView()
                case .unknown: Button("请求") { lan.request() }
                }
            }.font(.subheadline)
        } header: {
            Text("传输")
        } footer: {
            Text("照片走蓝牙直传，不需要 Wi-Fi。视频和存在眼镜里的文件，在你一段时间没操作后自动用本地网络下载，已下载的会跳过，断了会续传。")
        }
    }
}

struct BigButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2)
                    .symbolEffect(.bounce, value: taps)
                    .contentTransition(.symbolEffect(.replace))
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .glassCard(radius: 16, interactive: true)
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(PressSpring())
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: icon)
    }
}

struct ScanSheet: View {
    @EnvironmentObject var glasses: GlassesManager
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(glasses.devices) { d in
                        Button {
                            glasses.connect(d.id); dismiss()
                        } label: {
                            HStack {
                                Image(systemName: d.isTuneBuds ? "eyeglasses" : "dot.radiowaves.right")
                                VStack(alignment: .leading) {
                                    Text(d.name)
                                    Text(d.alreadyConnected ? "系统已连接" : "信号 \(d.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if d.isTuneBuds { Text("TuneBuds").font(.caption2).padding(4).background(.thinMaterial, in: Capsule()) }
                            }
                        }
                    }
                } footer: {
                    Text("先在眼镜官方 App 里退出连接，或关掉它，避免抢占蓝牙。眼镜已作为蓝牙耳机连着手机也没关系。")
                }
                Section {
                    Toggle("显示所有蓝牙设备", isOn: $settings.showAllBleDevices)
                    TextField("名称过滤（可选）", text: $settings.nameFilter)
                }
            }
            .navigationTitle("选择眼镜")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { glasses.stopScan(); dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if glasses.link == .scanning { ProgressView() } else { Button("重新扫描") { glasses.startScan() } }
                }
            }
            .onAppear { glasses.startScan() }
            .onDisappear { glasses.stopScan() }
        }
    }
}

