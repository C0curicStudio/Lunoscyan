// SPDX-License-Identifier: Apache-2.0
import Foundation
import SwiftUI

/// Remote configuration pulled from the GitHub repository (config/remote.json), so the interface and
/// features can be changed by editing one file, without rebuilding the ipa.
/// The last good copy is cached on the phone, so the app works the same offline.
///
/// Fields (all optional):
///   version   Int      bump it to re-apply `settings` and `commands` (applied once per version)
///   notice    String   banner text on the glasses tab ("" hides it)
///   update    {build, url, note}  shows "new version" when build > this app's build
///   ui        {tabs:[glasses,assistant,media,modules,recordings,settings,"web:<id>"], showTabLabels, glass, accent}
///             applied live on every fetch
///   settings  {key: value}  any option from 设置 → 数据 → 导出 (no secrets: the repo is public)
///   commands  [{name, keywords, takesPhoto, prompt, enabled}]  replaces the voice commands
///   presets   [{name, provider, baseURL, model, visionModel, note}]  extra AI vendors in the menu
@MainActor
final class RemoteConfig: ObservableObject {
    static let shared = RemoteConfig()
    static let defaultURL = "https://raw.githubusercontent.com/C0curicStudio/Lunoscyan/HEAD/config/remote.json"
    static let appBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

    /// Built-in tabs. A web module can also be a tab: "web:<module id>".
    static let builtinTabs = ["glasses", "assistant", "media", "modules", "recordings", "settings"]
    static let allTabs = ["glasses", "assistant", "media", "modules", "settings"]

    @Published private(set) var tabs: [String] = allTabs
    @Published private(set) var showTabLabels: Bool?
    @Published private(set) var glass: Bool?
    @Published private(set) var notice: String?
    @Published private(set) var updateNote: String?
    @Published private(set) var updateURL: URL?
    @Published private(set) var presets: [AIPreset] = []
    @Published private(set) var version: Int = 0
    @Published private(set) var lastFetch: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var fetching = false

    private let settings = AppSettings.shared
    private var lastAttempt = Date.distantPast
    private let appliedKey = "remoteConfigAppliedVersion"
    /// Never taken from the remote file: changing these remotely could lock the app out of its config.
    private let protectedKeys: Set<String> = ["remoteConfigEnabled", "remoteConfigURL", "lastPeripheralId"]

    private var cacheFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("remote-config.json")
    }

    private init() {
        if let data = try? Data(contentsOf: cacheFile) { apply(data, fromCache: true) }
    }

    /// Fetches at launch and when the app comes back to the foreground (at most once a minute unless forced).
    func refresh(force: Bool = false) {
        guard settings.remoteConfigEnabled, !fetching else { return }
        guard force || Date().timeIntervalSince(lastAttempt) > 60 else { return }
        guard let url = URL(string: settings.remoteConfigURL.trimmingCharacters(in: .whitespaces)) else {
            lastError = "配置地址无效"; return
        }
        lastAttempt = Date()
        fetching = true
        Task {
            defer { fetching = false }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                    lastError = "配置文件不是有效的 JSON"; return
                }
                try? data.write(to: cacheFile, options: .atomic)
                apply(data, fromCache: false)
                lastFetch = Date()
                lastError = nil
            } catch {
                lastError = "拉取失败（使用本地缓存）：\(error.localizedDescription)"
                Log.w("Remote", lastError!)
            }
        }
    }

    private func apply(_ data: Data, fromCache: Bool) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let v = root["version"] as? Int ?? 0
        version = v

        // Live parts: interface, notice, update, presets.
        let ui = root["ui"] as? [String: Any] ?? [:]
        if let t = ui["tabs"] as? [String] {
            let valid = t.filter { Self.builtinTabs.contains($0) || $0.hasPrefix("web:") }
            // Settings must stay reachable, or the remote config could never be turned off again.
            tabs = valid.contains("settings") ? valid : valid + ["settings"]
        } else { tabs = Self.allTabs }
        showTabLabels = ui["showTabLabels"] as? Bool
        glass = ui["glass"] as? Bool
        if let a = ui["accent"] as? String, Color(hex: a) != nil, settings.accentHex != a, !fromCache { settings.accentHex = a }

        let n = (root["notice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        notice = (n?.isEmpty ?? true) ? nil : n
        if let u = root["update"] as? [String: Any], let b = u["build"] as? Int, b > Self.appBuild {
            updateNote = (u["note"] as? String) ?? "有新版本"
            updateURL = (u["url"] as? String).flatMap(URL.init(string:))
        } else { updateNote = nil; updateURL = nil }

        presets = (root["presets"] as? [[String: Any]] ?? []).compactMap { p in
            guard let name = p["name"] as? String, let base = p["baseURL"] as? String, let model = p["model"] as? String else { return nil }
            return AIPreset(name: name, provider: p["provider"] as? String ?? "openai", baseURL: base, model: model,
                            visionModel: p["visionModel"] as? String ?? "", note: p["note"] as? String ?? "")
        }

        // Once per version: options and voice commands (so the user's own edits are not overwritten every launch).
        let applied = UserDefaults.standard.integer(forKey: appliedKey)
        guard v > applied else { return }
        var changed = 0
        if let s = root["settings"] as? [String: Any] {
            for (k, val) in s where AppSettings.exportedKeys.contains(k) && !protectedKeys.contains(k) && !(val is NSNull) {
                UserDefaults.standard.set(val, forKey: k); changed += 1
            }
            settings.reloadFromDefaults()
        }
        if let cs = root["commands"] as? [[String: Any]] {
            let cmds: [VoiceCommand] = cs.compactMap { c in
                guard let name = c["name"] as? String else { return nil }
                return VoiceCommand(name: name, keywords: c["keywords"] as? [String] ?? [name],
                                    takesPhoto: c["takesPhoto"] as? Bool ?? false,
                                    prompt: c["prompt"] as? String ?? "", enabled: c["enabled"] as? Bool ?? true)
            }
            if !cmds.isEmpty { Assistant.shared.replaceCommands(cmds); changed += cmds.count }
        }
        UserDefaults.standard.set(v, forKey: appliedKey)
        Log.i("Remote", "已应用远程配置 v\(v)（\(changed) 项）")
    }

    /// Lets "re-apply" in the settings page take the current version again.
    func reapply() {
        UserDefaults.standard.set(0, forKey: appliedKey)
        if let data = try? Data(contentsOf: cacheFile) { apply(data, fromCache: false) }
        refresh(force: true)
    }

    var effectiveShowLabels: Bool { showTabLabels ?? settings.showTabLabels }
    var effectiveGlass: Bool { glass ?? settings.glassStyle }
}
