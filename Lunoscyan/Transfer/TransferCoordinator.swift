// SPDX-License-Identifier: Apache-2.0
import Foundation
import UIKit
import Combine

/// Photos: BLE fast path (instant, no Wi-Fi). Videos / audio / photos stored on the glasses:
/// imported over the local network automatically once the glasses and the user have been idle.
@MainActor
final class TransferCoordinator: ObservableObject {
    static let shared = TransferCoordinator()

    @Published private(set) var lastUserAction = Date()
    @Published private(set) var idleCountdown: Int?
    @Published private(set) var pendingEstimate: Int = 0
    @Published private(set) var pendingPhotos: Int = 0
    private var photosSeenAt: Date?
    private var lastAutoAttempt = Date.distantPast
    @Published private(set) var lastAutoSyncNote: String?

    private let glasses = GlassesManager.shared
    private let settings = AppSettings.shared
    private let sync = WiFiMediaSync.shared
    private var timer: Timer?
    private var bag = Set<AnyCancellable>()
    private var lastCountsPoll = Date.distantPast
    private var isForeground = true

    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        glasses.photos
            .sink { [weak self] data in
                guard let self else { return }
                if self.settings.autoEnhancePhotos {
                    Task {
                        let out = await Task.detached { ImageLab.enhance(data, .auto) }.value
                        MediaLibrary.shared.add(data: out, kind: .photo, source: .ble)
                    }
                } else {
                    MediaLibrary.shared.add(data: data, kind: .photo, source: .ble)
                }
            }
            .store(in: &bag)
        glasses.$status.map(\.counts).removeDuplicates().sink { [weak self] _ in self?.updatePending() }.store(in: &bag)
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func setForeground(_ fg: Bool) { isForeground = fg; if fg { markUserAction() } }

    /// Any command from the user resets the idle timer.
    func markUserAction() { lastUserAction = Date(); idleCountdown = nil }

    private var syncedKey: String { "syncedCounts_\(settings.lastPeripheralId)" }

    func markSynced() {
        guard let c = glasses.status.counts else { return }
        UserDefaults.standard.set([Int(c.images), Int(c.videos), Int(c.audio)], forKey: syncedKey)
        updatePending()
    }

    private func updatePending() {
        guard let c = glasses.status.counts else { pendingEstimate = 0; return }
        let s = (UserDefaults.standard.array(forKey: syncedKey) as? [Int]) ?? [0, 0, 0]
        var n = 0
        let newPhotos = max(0, Int(c.images) - s[0])
        if newPhotos > pendingPhotos { photosSeenAt = Date() }
        pendingPhotos = newPhotos
        if settings.syncPhotosOverWifi { n += newPhotos }
        if settings.syncVideosOverWifi { n += max(0, Int(c.videos) - s[1]) }
        if settings.syncAudioOverWifi { n += max(0, Int(c.audio) - s[2]) }
        pendingEstimate = n
    }

    var wifiKinds: Set<MediaKind> {
        var k = Set<MediaKind>()
        if settings.syncPhotosOverWifi { k.insert(.photo) }
        if settings.syncVideosOverWifi { k.insert(.video) }
        if settings.syncAudioOverWifi { k.insert(.audio) }
        return k
    }

    func syncNow() {
        markUserAction()
        sync.start(kinds: wifiKinds, reason: "手动")
    }

    private func tick() {
        guard isForeground, glasses.isReady, !sync.isRunning else { idleCountdown = nil; return }
        let st = glasses.status
        if st.videoRecording || st.audioRecording || glasses.photoStats.inProgress { markUserAction(); return }
        let idleFor = Date().timeIntervalSince(lastUserAction)

        // Poll counts (cheap BLE request) to notice photos taken with the glasses' own button.
        let pollEvery: Double = settings.instantPhotoSync ? 15 : 120
        if (settings.instantPhotoSync || idleFor > 20) && Date().timeIntervalSince(lastCountsPoll) > pollEvery {
            lastCountsPoll = Date()
            Task { try? await glasses.refreshCounts() }
        }

        guard settings.instantPhotoSync || settings.idleAutoSync else { idleCountdown = nil; return }
        // After an automatic attempt (success or failure) wait a bit before the next one.
        guard Date().timeIntervalSince(lastAutoAttempt) > 60 else { return }
        guard pendingEstimate >= 1 else { idleCountdown = nil; return }
        if let b = st.battery, b < settings.idleMinGlassesBattery {
            lastAutoSyncNote = "眼镜电量 \(b)% 低于 \(settings.idleMinGlassesBattery)%，暂不自动同步"; return
        }
        if settings.wifiRoute == 0 && (settings.hotspotSSID.isEmpty || settings.hotspotPassword.isEmpty) && settings.manualEndpoint.isEmpty {
            lastAutoSyncNote = "未设置个人热点，无法自动传输"; return
        }

        // New photo on the glasses: fetch it a few seconds after the last shot (lets a burst finish).
        if settings.instantPhotoSync, settings.syncPhotosOverWifi, pendingPhotos > 0,
           let seen = photosSeenAt, Date().timeIntervalSince(seen) >= 4 {
            photosSeenAt = nil
            idleCountdown = nil
            lastAutoSyncNote = "眼镜里有 \(pendingPhotos) 张新照片，自动传输"
            Log.i("Auto", lastAutoSyncNote!)
            lastAutoAttempt = Date()
            sync.start(kinds: wifiKinds, reason: "新照片")
            return
        }

        guard settings.idleAutoSync, pendingEstimate >= max(1, settings.idleMinPending) else { idleCountdown = nil; return }
        if settings.idleOnlyWhenCharging {
            let s = UIDevice.current.batteryState
            if s != .charging && s != .full { lastAutoSyncNote = "等待手机充电后自动同步"; return }
        }
        let remaining = settings.idleSeconds - idleFor
        if remaining > 0 { idleCountdown = Int(remaining.rounded(.up)); return }
        idleCountdown = nil
        lastAutoSyncNote = "空闲 \(Int(settings.idleSeconds)) 秒，自动切换本地网络同步 \(pendingEstimate) 个文件"
        Log.i("Auto", lastAutoSyncNote!)
        lastAutoAttempt = Date()
        sync.start(kinds: wifiKinds, reason: "空闲自动")
    }
}
