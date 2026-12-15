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
                }
        }
    }
}

struct RootView: View {
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView().tabItem { Label("眼镜", systemImage: "eyeglasses") }.tag(0)
            ChatView().tabItem { Label("助手", systemImage: "sparkles") }.tag(1)
            GalleryView().tabItem { Label("媒体", systemImage: "photo.on.rectangle") }.tag(2)
            RecordingsView().tabItem { Label("录音", systemImage: "waveform") }.tag(3)
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag(4)
        }
    }
}
