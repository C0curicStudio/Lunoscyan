// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@main
struct LunoscyanApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var glasses = GlassesManager.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Start the long-lived services early so BLE events are handled even before a tab is opened.
        _ = TransferCoordinator.shared
        _ = Assistant.shared
        RemoteConfig.shared.refresh(force: true)
        WebModuleStore.shared.refresh(force: true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(glasses)
                .tint(settings.accentColor)
                .preferredColorScheme(settings.preferredScheme)
                .onChange(of: scenePhase) { _, phase in
                    TransferCoordinator.shared.setForeground(phase == .active)
                    if phase == .active { RemoteConfig.shared.refresh(); WebModuleStore.shared.refresh() }
                }
        }
    }
}

struct RootView: View {
    @State private var tab = "glasses"
    @ObservedObject private var remote = RemoteConfig.shared
    @ObservedObject private var web = WebModuleStore.shared
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        TabView(selection: $tab) {
            ForEach(remote.tabs, id: \.self) { id in
                page(id)
                    .tabItem { tabLabel(id) }
                    .tag(id)
            }
        }
        .glassTabBehavior()
        .animation(.smooth(duration: 0.3), value: remote.tabs)
        .onChange(of: remote.tabs) { _, tabs in if !tabs.contains(tab) { tab = tabs.first ?? "settings" } }
        // Glasses AI button → jump to the assistant.
        .onReceive(GlassesManager.shared.wakeEvents.receive(on: RunLoop.main)) { _ in
            if remote.tabs.contains("assistant") { withAnimation(.smooth) { tab = "assistant" } }
        }
    }

    @ViewBuilder private func page(_ id: String) -> some View {
        switch id {
        case "assistant": ChatView()
        case "media": GalleryView()
        case "recordings": RecordingsView()
        case "modules": WebModulesHome()
        case "settings": SettingsView()
        default:
            if id.hasPrefix("web:"), let m = web.module(String(id.dropFirst(4))) {
                NavigationStack { WebModuleView(module: m) }
            } else { DashboardView() }
        }
    }

    private func info(_ id: String) -> (String, String) {
        switch id {
        case "assistant": return ("助手", "sparkles")
        case "media": return ("媒体", "photo.on.rectangle")
        case "recordings": return ("录音", "waveform")
        case "settings": return ("设置", "gearshape")
        case "modules": return ("模块", "square.grid.2x2")
        default:
            if id.hasPrefix("web:"), let m = web.module(String(id.dropFirst(4))) { return (m.title, m.icon) }
            return ("眼镜", "eyeglasses")
        }
    }

    @ViewBuilder private func tabLabel(_ id: String) -> some View {
        let (title, icon) = info(id)
        if remote.effectiveShowLabels {
            Label(title, systemImage: icon)
        } else {
            // Icon only; the title stays for VoiceOver.
            Image(systemName: icon).accessibilityLabel(title)
        }
    }
}
