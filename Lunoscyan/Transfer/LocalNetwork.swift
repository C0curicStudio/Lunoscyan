// SPDX-License-Identifier: Apache-2.0
import Foundation
import Network
import NetworkExtension
import SystemConfiguration.CaptiveNetwork

/// Triggers and checks the iOS "Local Network" permission. Without it, HTTP to the glasses fails silently.
@MainActor
final class LocalNetworkPermission: ObservableObject {
    static let shared = LocalNetworkPermission()
    enum State: Equatable { case unknown, checking, granted, denied }
    @Published private(set) var state: State = .unknown

    private var browser: NWBrowser?
    private var listener: NWListener?

    /// Browsing a Bonjour service declared in Info.plist (NSBonjourServices) makes iOS show the prompt.
    func request() {
        guard browser == nil else { return }
        state = .checking
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_lunoscyan._tcp", domain: nil), using: params)
        browser = b
        b.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                guard let self else { return }
                switch st {
                case .ready: self.state = .granted
                case .waiting(let err), .failed(let err):
                    if case .dns(let code) = err, code == -65570 { self.state = .denied } // kDNSServiceErr_PolicyDenied
                default: break
                }
            }
        }
        b.browseResultsChangedHandler = { _, _ in }
        b.start(queue: .main)
        // A listener advertising the same service makes the check settle quickly on recent iOS.
        if let l = try? NWListener(using: .tcp) {
            l.service = NWListener.Service(name: "Lunoscyan", type: "_lunoscyan._tcp")
            l.newConnectionHandler = { $0.cancel() }
            l.stateUpdateHandler = { [weak self] st in
                if case .ready = st { Task { @MainActor in if self?.state == .checking { self?.state = .granted } } }
            }
            l.start(queue: .main)
            listener = l
        }
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            self.stop()
        }
        Log.i("LAN", "请求本地网络权限")
    }

    func stop() {
        browser?.cancel(); browser = nil
        listener?.cancel(); listener = nil
    }
}

/// Joins / leaves the glasses' own Wi-Fi (route 1). Needs the Hotspot Configuration capability;
/// with a free signing team it usually fails and the user joins manually in Settings.
enum HotspotJoiner {
    static func join(ssid: String, password: String) async -> Bool {
        let config = password.isEmpty ? NEHotspotConfiguration(ssid: ssid) : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = true
        do {
            try await NEHotspotConfigurationManager.shared.apply(config)
            Log.i("WiFi", "已加入 \(ssid)")
            return true
        } catch {
            let ns = error as NSError
            if ns.domain == NEHotspotConfigurationErrorDomain && ns.code == NEHotspotConfigurationError.alreadyAssociated.rawValue { return true }
            Log.w("WiFi", "自动加入 \(ssid) 失败：\(error.localizedDescription)")
        }
        // Some firmwares keep their own name (AiGlassDb_xxxx): join by prefix with the same password.
        for prefix in ["AiGlass", "AIGlass"] where !password.isEmpty {
            let c = NEHotspotConfiguration(ssidPrefix: prefix, passphrase: password, isWEP: false)
            c.joinOnce = true
            do { try await NEHotspotConfigurationManager.shared.apply(c); Log.i("WiFi", "已按前缀加入 \(prefix)*"); return true }
            catch {
                let ns = error as NSError
                if ns.domain == NEHotspotConfigurationErrorDomain && ns.code == NEHotspotConfigurationError.alreadyAssociated.rawValue { return true }
            }
        }
        Log.w("WiFi", "自动加入失败，请到 设置 → Wi-Fi 手动连接")
        return false
    }

    static func leave(ssid: String) {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }

    /// Current Wi-Fi SSID (needs location permission or the Wi-Fi info entitlement; may be nil).
    static func currentSSID() async -> String? {
        await withCheckedContinuation { cont in
            NEHotspotNetwork.fetchCurrent { cont.resume(returning: $0?.ssid) }
        }
    }
}
