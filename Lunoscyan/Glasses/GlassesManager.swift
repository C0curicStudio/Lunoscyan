// SPDX-License-Identifier: Apache-2.0
// CoreBluetooth link + AB Mate command session for TuneBuds / xk one Pro glasses.
// Session logic ported from CyanBridge TuneBudsSession.kt (Apache-2.0).
import Foundation
import CoreBluetooth
import Combine

struct DiscoveredGlasses: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    var isTuneBuds: Bool
    var alreadyConnected: Bool
}

struct GlassesStatus: Equatable {
    var battery: Int?
    var charging = false
    var firmware: String?
    var coprocessor: String?
    var model: String?
    var serial: String?
    var storage: TBStorage?
    var counts: TBMediaCounts?
    var workState: Int?
    var videoRecording = false
    var audioRecording = false
    var packetSize = TB.defaultPacketSize
    var negotiatedPacket = TB.defaultPacketSize
    var maxWrite = 20
    var wifiSupportMask: Int?
    var wifiState: Int?
    var cameraCoprocessorType: Int?
    var videoLimit: Int?
    var lastError: String?
    var malformedFrames = 0
    /// "脚本 1.0.0" when web/protocol/tunebuds.js runs the protocol, "内置" otherwise.
    var engine = "内置"
}

struct PhotoTransferStats: Equatable {
    var bytes = 0
    var chunks = 0
    var seconds: Double = 0
    var kbps: Double { seconds > 0 ? Double(bytes) / 1024 / seconds : 0 }
    var inProgress = false
}

@MainActor
final class GlassesManager: NSObject, ObservableObject {
    static let shared = GlassesManager()

    enum LinkState: Equatable { case poweredOff, unauthorized, idle, scanning, connecting, discovering, ready, failed(String) }

    @Published private(set) var link: LinkState = .idle
    @Published private(set) var devices: [DiscoveredGlasses] = []
    @Published private(set) var status = GlassesStatus()
    @Published private(set) var connectedName: String?
    @Published private(set) var photoStats = PhotoTransferStats()
    @Published private(set) var lastActivity = Date()

    /// Photos the glasses push over BLE (AI button or `capturePhotoOverBLE`).
    let photos = PassthroughSubject<Data, Never>()
    /// The glasses opened their AI chat on their own (wake word / AI gesture).
    let wakeEvents = PassthroughSubject<Int, Never>()

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var peripheralsById: [UUID: CBPeripheral] = [:]
    private let decoder = TBFrameDecoder()
    private let photo = TBPhotoAssembler()
    private var hostSeq = 0
    private var packetSize = TB.defaultPacketSize
    private var useWriteWithoutResponse = false
    private var writeReadyWaiters: [CheckedContinuation<Void, Never>] = []
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var requestLock = AsyncLock()
    private var mediaCountsPending = false
    private var photoStart: Date?
    private var userDisconnected = false
    private var script: ProtocolScript?

    private struct Waiter { let id: UUID; let match: (TBFrame) -> Bool; let cont: CheckedContinuation<TBFrame, Error> }
    private var waiters: [Waiter] = []
    private var listeners: [UUID: (TBFrame) -> Void] = [:]

    private let settings = AppSettings.shared

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: true,
                                                                     // iOS relaunches the app in the background for glasses events.
                                                                     CBCentralManagerOptionRestoreIdentifierKey: "lunoscyan.central"])
    }

    var isReady: Bool { link == .ready }

    // MARK: - Scanning / connecting

    func startScan() {
        guard central.state == .poweredOn else { return }
        devices.removeAll()
        // Glasses that iOS already connected (paired for audio) do not advertise: list them first.
        for p in central.retrieveConnectedPeripherals(withServices: [CBUUID(string: TB.serviceUUID)]) {
            peripheralsById[p.identifier] = p
            upsert(DiscoveredGlasses(id: p.identifier, name: p.name ?? "已连接的眼镜", rssi: 0, isTuneBuds: true, alreadyConnected: true))
        }
        link = .scanning
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        Log.i("BLE", "开始扫描")
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.link == .scanning else { return }
            self.stopScan()
        }
    }

    /// Set on first launch: connect to the first TuneBuds glasses the scan finds.
    private var autoConnectFirst = false

    func stopScan() {
        autoConnectFirst = false
        central.stopScan()
        if link == .scanning { link = .idle }
    }

    func connect(_ id: UUID) {
        guard let p = peripheralsById[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else {
            Log.w("BLE", "找不到设备 \(id)")
            return
        }
        stopScan()
        userDisconnected = false
        peripheral = p
        p.delegate = self
        link = .connecting
        connectedName = p.name
        settings.lastPeripheralId = id.uuidString
        Log.i("BLE", "连接 \(p.name ?? id.uuidString)")
        central.connect(p, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }

    func disconnect() {
        userDisconnected = true
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    func forget() {
        disconnect()
        settings.lastPeripheralId = ""
    }

    /// "重新连接" button: drop the current link (if any) and connect to the last glasses again.
    func reconnect() {
        userDisconnected = false
        if let p = peripheral, p.state != .disconnected { central.cancelPeripheralConnection(p) }
        peripheral = nil
        reconnectLast()
    }

    private func reconnectLast() {
        guard settings.autoReconnect, !userDisconnected, peripheral?.state != .connected else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: TB.serviceUUID)])
        if let id = UUID(uuidString: settings.lastPeripheralId) {
            // Known glasses: connect straight away (no scan); instant if iOS already holds the link.
            if let p = connected.first(where: { $0.identifier == id }) ?? central.retrievePeripherals(withIdentifiers: [id]).first {
                peripheralsById[id] = p
                connect(id)
            }
        } else if let p = connected.first {
            // First run, glasses already paired for audio: take them without scanning.
            peripheralsById[p.identifier] = p
            connect(p.identifier)
        } else {
            autoConnectFirst = true
            startScan()
        }
    }

    private func upsert(_ d: DiscoveredGlasses) {
        if let i = devices.firstIndex(where: { $0.id == d.id }) {
            devices[i].rssi = d.rssi
            devices[i].isTuneBuds = devices[i].isTuneBuds || d.isTuneBuds
        } else {
            devices.append(d)
            devices.sort { ($0.isTuneBuds ? 1 : 0, $0.rssi) > ($1.isTuneBuds ? 1 : 0, $1.rssi) }
        }
    }

    /// Waits until the command channel is ready (or fails).
    func awaitReady(timeout: Double = 15) async -> Bool {
        if link == .ready { return true }
        return await withCheckedContinuation { cont in
            readyWaiters.append(cont)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                self?.resolveReady(false, only: true)
            }
        }
    }

    private func resolveReady(_ value: Bool, only timeoutPath: Bool = false) {
        if timeoutPath && link == .ready { return }
        let ws = readyWaiters
        readyWaiters.removeAll()
        ws.forEach { $0.resume(returning: value) }
    }

    // MARK: - Writing

    private func write(_ packet: Data, reliable: Bool = false) async throws {
        guard let p = peripheral, let c = writeChar, link == .ready || link == .discovering else { throw GlassesError.notConnected }
        let canAck = c.properties.contains(.write)
        if useWriteWithoutResponse && !(reliable && canAck) {
            while !p.canSendWriteWithoutResponse {
                await withCheckedContinuation { writeReadyWaiters.append($0) }
            }
            p.writeValue(packet, for: c, type: .withoutResponse)
        } else {
            p.writeValue(packet, for: c, type: .withResponse)
        }
    }

    private func send(_ command: Int, _ payload: Data = Data(), singleFrame: Bool = false) async throws {
        var size = packetSize
        if singleFrame { size = max(size, min(status.maxWrite, 260, payload.count + TB.headerSize)) }
        let enc = try TB.encode(command: command, payload: payload, maxPacket: size, sequence: hostSeq)
        // Fragmented commands (Wi-Fi config etc.) go with acknowledged writes so no fragment is lost.
        let reliable = enc.frames.count > 1
        for f in enc.frames { try await write(f, reliable: reliable) }
        hostSeq = enc.next
        lastActivity = Date()
    }

    /// Sends a command and waits for its response frame.
    @discardableResult
    /// `singleFrame`: send the whole payload in one BLE write (bigger than the glasses' 20-byte packet)
    /// instead of fragments; used for long commands such as the Wi-Fi config.
    func request(_ command: Int, _ payload: Data = Data(), timeout: Double? = nil, singleFrame: Bool = false) async throws -> TBFrame {
        await requestLock.lock()
        defer { requestLock.unlock() }
        let t = timeout ?? settings.requestTimeoutSeconds
        return try await waitFrame(timeout: t, label: String(format: "0x%02X", command),
                                   where: { $0.type == .response && $0.command == command }) {
            try await self.send(command, payload, singleFrame: singleFrame)
        }
    }

    func sendNoResponse(_ command: Int, _ payload: Data = Data()) async throws { try await send(command, payload) }

    /// Registers a waiter, runs `start`, then waits for the first matching frame.
    func waitFrame(timeout: Double, label: String, where match: @escaping (TBFrame) -> Bool,
                   start: (() async throws -> Void)? = nil) async throws -> TBFrame {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<TBFrame, Error>) in
                waiters.append(Waiter(id: id, match: match, cont: cont))
                Task { [weak self] in
                    if let start {
                        do { try await start() } catch { self?.failWaiter(id, error); return }
                    }
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                    self?.failWaiter(id, GlassesError.timeout(label))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.failWaiter(id, CancellationError()) }
        }
    }

    private func failWaiter(_ id: UUID, _ error: Error) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        let w = waiters.remove(at: i)
        w.cont.resume(throwing: error)
    }

    func addListener(_ block: @escaping (TBFrame) -> Void) -> UUID {
        let id = UUID(); listeners[id] = block; return id
    }

    func removeListener(_ id: UUID) { listeners[id] = nil }

    private func requireOK(_ f: TBFrame, _ label: String) throws {
        guard let s = TB.status(f.payload) else { throw GlassesError.protocolError("\(label) 无状态") }
        guard s == 0 else { throw GlassesError.status(label, s) }
    }

    // MARK: - Session

    private func initialize() async {
        script?.stop()
        script = nil
        if settings.protocolEngine == "script", let sc = ProtocolScript.load(hooks: scriptHooks()) {
            status = GlassesStatus()
            status.maxWrite = peripheral?.maximumWriteValueLength(for: useWriteWithoutResponse ? .withoutResponse : .withResponse) ?? 20
            status.engine = "脚本 \(sc.version)"
            script = sc
            do {
                try await sc.call("init")
                return
            } catch {
                Log.w("Script", "脚本初始化失败（\(error.localizedDescription)），本次改用内置协议")
                sc.stop()
                script = nil
            }
        }
        await initializeNative()
    }

    private func scriptHooks() -> ProtocolScript.Hooks {
        ProtocolScript.Hooks(
            write: { [weak self] data, reliable in try await self?.write(data, reliable: reliable) },
            status: { [weak self] d in self?.applyScriptStatus(d) },
            photo: { [weak self] data in self?.photos.send(data) },
            photoProgress: { [weak self] d in
                guard let self else { return }
                self.photoStats.bytes = (d["bytes"] as? NSNumber)?.intValue ?? 0
                self.photoStats.chunks = (d["chunks"] as? NSNumber)?.intValue ?? 0
                self.photoStats.seconds = (d["seconds"] as? NSNumber)?.doubleValue ?? 0
                self.photoStats.inProgress = (d["inProgress"] as? NSNumber)?.boolValue ?? false
            },
            wake: { [weak self] m in self?.wakeEvents.send(m) },
            mic: { [weak self] data in self?.micListener?(data) },
            settings: { [weak self] in
                guard let self else { return [:] }
                return ["requestTimeout": self.settings.requestTimeoutSeconds, "blePhotoTimeout": self.settings.blePhotoTimeout,
                        "blePhotoRetry": self.settings.blePhotoRetry, "strictPhotoEnd": self.settings.strictPhotoEnd,
                        "syncTimeOnConnect": self.settings.syncTimeOnConnect, "packetOverride": self.settings.blePacketSizeOverride,
                        "maxWrite": self.status.maxWrite]
            })
    }

    private func applyScriptStatus(_ d: [String: Any]) {
        func int(_ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
        func strv(_ k: String) -> String? { d[k] as? String }
        func has(_ k: String) -> Bool { d[k] != nil }
        var s = status
        if has("battery") { s.battery = int("battery") }
        if has("charging") { s.charging = (d["charging"] as? NSNumber)?.boolValue ?? false }
        if has("firmware") { s.firmware = strv("firmware") }
        if has("coprocessor") { s.coprocessor = strv("coprocessor") }
        if has("model") { s.model = strv("model") }
        if has("serial") { s.serial = strv("serial") }
        if let st = d["storage"] as? [String: Any], let u = st["used"] as? NSNumber, let f = st["free"] as? NSNumber {
            s.storage = TBStorage(usedMiB: u.uint32Value, freeMiB: f.uint32Value)
        }
        if let c = d["counts"] as? [String: Any], let i = c["images"] as? NSNumber, let v = c["videos"] as? NSNumber, let a = c["audio"] as? NSNumber {
            s.counts = TBMediaCounts(images: i.uint32Value, videos: v.uint32Value, audio: a.uint32Value)
        }
        if has("workState") { s.workState = int("workState") }
        if has("videoRecording") { s.videoRecording = (d["videoRecording"] as? NSNumber)?.boolValue ?? false }
        if has("audioRecording") { s.audioRecording = (d["audioRecording"] as? NSNumber)?.boolValue ?? false }
        if let v = int("packetSize") { s.packetSize = v }
        if let v = int("negotiatedPacket") { s.negotiatedPacket = v; packetSize = v }
        if let v = int("maxWrite") { s.maxWrite = v }
        if has("wifiSupportMask") { s.wifiSupportMask = int("wifiSupportMask") }
        if has("wifiState") { s.wifiState = int("wifiState") }
        if has("cameraCoprocessorType") { s.cameraCoprocessorType = int("cameraCoprocessorType") }
        if has("videoLimit") { s.videoLimit = int("videoLimit") }
        if has("lastError") { s.lastError = strv("lastError") }
        if let v = int("malformedFrames") { s.malformedFrames = v }
        status = s
    }

    /// Wi-Fi + file-manager startup through the script; nil when the built-in protocol is in use.
    func scriptOpenFileManager(mode: Int, ssid: String, password: String, channel: Int, timeout: Double) async throws -> String? {
        guard let sc = script else { return nil }
        let v = try await sc.call("openFileManager", [["mode": mode, "ssid": ssid, "password": password, "channel": channel, "timeout": timeout]])
        return v.toString()
    }

    var usingScript: Bool { script != nil }

    /// Raw request through whichever engine is active (used by web modules for experiments).
    func rawRequest(_ command: Int, _ payload: Data, singleFrame: Bool) async throws -> Data {
        if let sc = script {
            let v = try await sc.call("raw", [command, ProtocolScript.array(payload), singleFrame])
            return ProtocolScript.bytes(v)
        }
        return try await request(command, payload, singleFrame: singleFrame).payload
    }

    private func initializeNative() async {
        decoder.reset(); photo.reset(); hostSeq = 0
        packetSize = TB.defaultPacketSize
        status = GlassesStatus()
        status.maxWrite = peripheral?.maximumWriteValueLength(for: useWriteWithoutResponse ? .withoutResponse : .withResponse) ?? 20
        do {
            // Each query must fit one 20-byte frame: these glasses ignore fragmented requests over BLE.
            // Same order as the TuneBuds reference session: capabilities, battery, version, limits.
            let caps = try await requestInfo([TB.infoMaxPacket, TB.infoAiKit])
            _ = try? await requestInfo([TB.infoBattery])
            _ = try? await requestInfo([TB.infoFirmware, TB.infoModel, TB.infoSerial])
            _ = try? await requestInfo([TB.infoVideoLimit, TB.infoWifiSupport])
            if let size = caps[TB.infoMaxPacket]?.first.map(Int.init), size > TB.headerSize {
                status.packetSize = size
                packetSize = min(size, status.maxWrite, 260)
            }
            if settings.blePacketSizeOverride > TB.headerSize {
                packetSize = min(settings.blePacketSizeOverride, status.maxWrite, 260)
            }
            status.negotiatedPacket = packetSize
            Log.i("TB", "包长：眼镜 \(status.packetSize)，iOS 最大写入 \(status.maxWrite)，使用 \(packetSize)")
            if settings.syncTimeOnConnect { try? await syncTime() }
            if let ws = try? await request(TB.cmdWorkState) { status.workState = TB.status(ws.payload) }
            try? await refreshCounts()
            if let type = try? await request(TB.cmdCameraCoprocessorInfo) { status.cameraCoprocessorType = TB.status(type.payload) }
            Log.i("TB", "初始化完成：\(status.model ?? "?") 固件 \(status.firmware ?? "?") 电量 \(status.battery.map(String.init) ?? "?")%")
        } catch {
            status.lastError = "初始化失败：\(error.localizedDescription)"
            Log.e("TB", status.lastError!)
        }
    }

    @discardableResult
    private func requestInfo(_ types: [Int]) async throws -> [Int: Data] {
        let f = try await request(TB.cmdDeviceInfo, TB.deviceInfoQuery(types))
        let info = TB.parseDeviceInfo(f.payload)
        applyInfo(info)
        return info
    }

    private func applyInfo(_ info: [Int: Data]) {
        if let b = info[TB.infoBattery].flatMap(TB.battery) { status.battery = b.percent; status.charging = b.charging }
        if let v = info[TB.infoFirmware].flatMap(TB.firmware) { status.firmware = v }
        if let v = info[TB.infoModel].flatMap(TB.string) { status.model = v }
        if let v = info[TB.infoSerial].flatMap(TB.string) { status.serial = v }
        if let v = info[TB.infoVideoLimit].flatMap(TB.unsigned) { status.videoLimit = v }
        if let v = info[TB.infoWifiSupport]?.first { status.wifiSupportMask = Int(v) }
    }

    func refreshAll() async {
        if let sc = script { do { try await sc.call("refreshAll") } catch { report(error) }; return }
        do {
            try await requestInfo([TB.infoBattery, TB.infoFirmware, TB.infoModel, TB.infoSerial, TB.infoWifiSupport])
            _ = try? await request(TB.cmdCoprocessorVersion)
            try await refreshCounts()
        } catch { report(error) }
    }

    func refreshBattery() async {
        if let sc = script { _ = try? await sc.call("refreshBattery"); return }
        _ = try? await requestInfo([TB.infoBattery])
    }

    func refreshCounts() async throws {
        if let sc = script { try await sc.call("refreshCounts"); return }
        try requireOK(try await request(TB.cmdStorage), "读取存储")
        mediaCountsPending = true
        do { try requireOK(try await request(TB.cmdMediaCounts), "读取媒体数量") } catch { mediaCountsPending = false; throw error }
    }

    /// A queued media-count session must finish before the next camera session, or the firmware drops it.
    func awaitPendingMediaCounts(timeout: Double = 20) async {
        if let sc = script { _ = try? await sc.call("awaitPendingMediaCounts"); return }
        guard mediaCountsPending else { return }
        _ = try? await waitFrame(timeout: timeout, label: "媒体数量", where: { $0.type == .notification && $0.command == TB.cmdMediaCounts })
        mediaCountsPending = false
    }

    func syncTime() async throws {
        if let sc = script { try await sc.call("syncTime"); return }
        try requireOK(try await request(TB.cmdSetTime, TB.setTimePayload()), "同步时间")
    }

    /// Normal photo, stored on the glasses (fetched later over Wi-Fi).
    func takeStoredPhoto() async {
        if let sc = script { do { try await sc.call("takeStoredPhoto") } catch { report(error) }; return }
        do {
            await awaitPendingMediaCounts()
            try requireOK(try await request(TB.cmdCameraOn, Data([0])), "拍照")
            try await Task.sleep(nanoseconds: 2_500_000_000)
            try await closeCamera()
        } catch { report(error) }
    }

    /// BLE fast photo: the glasses stream the JPEG straight over Bluetooth (E3 notifications).
    func capturePhotoOverBLE() async throws -> Data {
        if let sc = script {
            let v = try await sc.call("capturePhoto")
            let jpeg = ProtocolScript.bytes(v)
            guard !jpeg.isEmpty else { throw GlassesError.protocolError("照片为空") }
            return jpeg
        }
        await awaitPendingMediaCounts()
        var attempt = 0
        while true {
            attempt += 1
            photo.reset()
            photoStart = Date()
            photoStats = PhotoTransferStats(inProgress: true)
            let started = Date()
            do {
                let frame = try await waitFrame(timeout: settings.blePhotoTimeout, label: "蓝牙照片", where: { [weak self] f in
                    f.command == TB.cmdAiPicture && f.type == .notification && (self?.photoCompleted ?? false)
                }) {
                    try self.requireOK(try await self.request(TB.cmdCameraOn, Data([1])), "蓝牙拍照")
                }
                _ = frame
                guard let jpeg = lastCompletedPhoto else { throw GlassesError.protocolError("照片为空") }
                lastCompletedPhoto = nil
                return jpeg
            } catch {
                photoStats.inProgress = false
                let quick = Date().timeIntervalSince(started) < 8
                if settings.blePhotoRetry && attempt == 1 && quick && !(error is CancellationError) {
                    Log.w("TB", "蓝牙照片失败（\(error.localizedDescription)），重试一次")
                    continue
                }
                throw error
            }
        }
    }

    private var photoCompleted = false
    private var lastCompletedPhoto: Data?

    func toggleVideo() async {
        if let sc = script { do { try await sc.call("toggleVideo") } catch { report(error) }; return }
        do {
            if status.videoRecording { try await closeCamera() } else {
                await awaitPendingMediaCounts()
                try requireOK(try await request(TB.cmdStartVideo), "开始录像")
                status.videoRecording = true; status.audioRecording = false
            }
        } catch { report(error) }
    }

    func toggleAudio() async {
        if let sc = script { do { try await sc.call("toggleAudio") } catch { report(error) }; return }
        do {
            if status.audioRecording { try await closeCamera() } else {
                await awaitPendingMediaCounts()
                try requireOK(try await request(TB.cmdStartAudio), "开始录音")
                status.audioRecording = true; status.videoRecording = false
            }
        } catch { report(error) }
    }

    /// Stops recording or ends a media transfer; retries while the glasses are still saving.
    func closeCamera() async throws {
        if let sc = script { try await sc.call("closeCamera"); return }
        for attempt in 0..<15 {
            let f = try await request(TB.cmdCameraClose)
            switch TB.status(f.payload) {
            case 0:
                status.videoRecording = false; status.audioRecording = false
                return
            case 1: if attempt < 14 { try await Task.sleep(nanoseconds: 1_000_000_000) }
            case 2: throw GlassesError.busy("正在传输媒体")
            case 3: throw GlassesError.busy("正在升级")
            case let s: throw GlassesError.status("关闭相机", s ?? -1)
            }
        }
        throw GlassesError.busy("15 秒后仍在保存")
    }

    func closeAiChat() async {
        if let sc = script { _ = try? await sc.call("closeAiChat"); return }
        try? await sendNoResponse(TB.cmdAiChatState, Data([0]))
    }

    func clearWifiState() { status.wifiState = nil }

    // MARK: Glasses microphone over BLE (0xB0 [02] → Opus 16 kHz in 0xB2 notifications)

    /// Receives raw 0xB2 bytes while set; those frames bypass the normal handling.
    var micListener: ((Data) -> Void)?

    func openMic(_ listener: @escaping (Data) -> Void) async {
        micListener = listener
        if let sc = script { _ = try? await sc.call("openMic"); return }
        // The glasses may not answer the request; audio arriving is what counts.
        _ = try? await request(TB.cmdAiChatState, Data([2]), timeout: 1.5)
    }

    func closeMic() async {
        micListener = nil
        if let sc = script { _ = try? await sc.call("closeMic"); return }
        try? await sendNoResponse(TB.cmdAiChatState, Data([0]))
    }

    func report(_ error: Error) {
        status.lastError = error.localizedDescription
        Log.e("TB", error.localizedDescription)
    }

    // MARK: - Incoming

    private func handle(_ data: Data) {
        if let sc = script {
            sc.onData(data)
            lastActivity = Date()
            return
        }
        for f in decoder.append(data) {
            if let mic = micListener, f.command == TB.cmdAiRecordData, f.type == .notification {
                mic(f.payload)
                continue
            }
            handleFrame(f)
            for l in listeners.values { l(f) }
            if let i = waiters.firstIndex(where: { $0.match(f) }) {
                let w = waiters.remove(at: i)
                w.cont.resume(returning: f)
            }
        }
        photoCompleted = false
        status.malformedFrames = decoder.malformed
        lastActivity = Date()
    }

    private func handleFrame(_ f: TBFrame) {
        let notify = f.type == .notification
        switch f.command {
        case TB.cmdDeviceInfo where f.type == .response: break // applied by requestInfo
        case TB.infoBattery: if let b = TB.battery(f.payload) { status.battery = b.percent; status.charging = b.charging }
        case TB.cmdWorkState: status.workState = TB.status(f.payload)
        case TB.cmdAiPicture where notify: handlePhotoChunk(f.payload)
        case TB.cmdCameraClose where notify && TB.status(f.payload) == 0:
            status.videoRecording = false; status.audioRecording = false
        case TB.cmdWifiState where notify: status.wifiState = TB.status(f.payload)
        case TB.cmdCoprocessorVersion where notify: status.coprocessor = TB.string(f.payload) ?? status.coprocessor
        case TB.cmdCameraCoprocessorInfo where notify: status.cameraCoprocessorType = TB.status(f.payload)
        case TB.cmdStorage where notify: if let s = TB.storage(f.payload) { status.storage = s }
        case TB.cmdMediaCounts where notify:
            mediaCountsPending = false
            if let c = TB.mediaCounts(f.payload) { status.counts = c }
        case TB.cmdAiChatState where notify:
            if micListener == nil, let m = TB.status(f.payload), m == 1 || m == 2 { wakeEvents.send(m) }
        default: break
        }
    }

    private func handlePhotoChunk(_ payload: Data) {
        guard let st = payload.first else { return }
        if photoStart == nil || photo.isAtStart { photoStart = photoStart ?? Date() }
        photoStats.chunks += 1
        photoStats.bytes = photo.received + payload.count - 1
        photoStats.seconds = Date().timeIntervalSince(photoStart ?? Date())
        photoStats.inProgress = true
        let image = photo.append(payload, strictEnd: settings.strictPhotoEnd)
        if st > 1 {
            status.lastError = "蓝牙照片失败（状态 \(st)）"
            photoStats.inProgress = false
            photoStart = nil
        } else if let err = photo.lastError {
            status.lastError = "蓝牙照片不完整：\(err)"
            photoStats.inProgress = false
            photoStart = nil
        }
        if let image {
            photoStats.bytes = image.count
            photoStats.seconds = Date().timeIntervalSince(photoStart ?? Date())
            photoStats.inProgress = false
            photoStart = nil
            Log.i("TB", String(format: "蓝牙照片完成 %d 字节，%.1f 秒，%.1f KB/s", image.count, photoStats.seconds, photoStats.kbps))
            lastCompletedPhoto = image
            photoCompleted = true
            photos.send(image)
        }
    }
}

// MARK: - CoreBluetooth delegates

extension GlassesManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            switch state {
            case .poweredOn:
                self.link = .idle
                self.reconnectLast()
            case .poweredOff: self.link = .poweredOff
            case .unauthorized: self.link = .unauthorized
            default: break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        Task { @MainActor in
            for p in restored {
                self.peripheralsById[p.identifier] = p
                p.delegate = self
                if p.state == .connected {
                    self.peripheral = p
                    self.link = .discovering
                    Log.i("BLE", "系统恢复了与 \(p.name ?? "眼镜") 的连接")
                    p.discoverServices([CBUUID(string: TB.serviceUUID)])
                }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        var company: UInt16?
        if let m = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 2 {
            company = UInt16(m[m.startIndex]) | (UInt16(m[m.startIndex + 1]) << 8)
        }
        let lower = name.lowercased()
        let isTB = services.contains(CBUUID(string: TB.serviceUUID)) || company.map { TB.companyIds.contains($0) } == true ||
            lower.contains("xk one") || lower.contains("tunebuds") || lower.contains("ab mate")
        let rssi = RSSI.intValue
        Task { @MainActor in
            let filter = self.settings.nameFilter.lowercased()
            if !filter.isEmpty && !lower.contains(filter) { return }
            if !isTB && (!self.settings.showAllBleDevices || name.isEmpty) { return }
            self.peripheralsById[peripheral.identifier] = peripheral
            if isTB && (self.autoConnectFirst || peripheral.identifier.uuidString == self.settings.lastPeripheralId)
                && self.link == .scanning {
                self.autoConnectFirst = false
                self.connect(peripheral.identifier)
                return
            }
            self.upsert(DiscoveredGlasses(id: peripheral.identifier, name: name.isEmpty ? "未命名" : name, rssi: rssi,
                                          isTuneBuds: isTB, alreadyConnected: false))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.link = .discovering
            Log.i("BLE", "已连接，发现服务中")
            peripheral.discoverServices([CBUUID(string: TB.serviceUUID)])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.link = .failed(error?.localizedDescription ?? "连接失败")
            Log.e("BLE", "连接失败：\(error?.localizedDescription ?? "-")")
            self.resolveReady(false)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            Log.w("BLE", "断开：\(error?.localizedDescription ?? "主动断开")")
            self.link = .idle
            self.writeChar = nil; self.notifyChar = nil
            for w in self.waiters { w.cont.resume(throwing: GlassesError.notConnected) }
            self.waiters.removeAll()
            self.writeReadyWaiters.forEach { $0.resume() }
            self.writeReadyWaiters.removeAll()
            self.resolveReady(false)
            if !self.userDisconnected && self.settings.autoReconnect {
                // A pending connect never times out: iOS links the moment the glasses are back in range.
                self.central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
                self.link = .connecting
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard let s = peripheral.services?.first(where: { $0.uuid == CBUUID(string: TB.serviceUUID) }) else {
                self.link = .failed("没有找到 FDB3 服务，这副眼镜可能不是 TuneBuds 协议")
                Log.e("BLE", "没有 FDB3 服务")
                self.resolveReady(false)
                return
            }
            peripheral.discoverCharacteristics([CBUUID(string: TB.writeUUID), CBUUID(string: TB.notifyUUID)], for: s)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            for c in service.characteristics ?? [] {
                if c.uuid == CBUUID(string: TB.writeUUID) { self.writeChar = c }
                if c.uuid == CBUUID(string: TB.notifyUUID) { self.notifyChar = c; peripheral.setNotifyValue(true, for: c) }
            }
            guard let w = self.writeChar, self.notifyChar != nil else {
                self.link = .failed("缺少 FF17/FF18 特征")
                self.resolveReady(false)
                return
            }
            self.useWriteWithoutResponse = self.settings.bleFastPhoto && w.properties.contains(.writeWithoutResponse)
            Log.i("BLE", "写入方式：\(self.useWriteWithoutResponse ? "无响应（快速）" : "有响应")")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            guard characteristic.uuid == CBUUID(string: TB.notifyUUID), characteristic.isNotifying else { return }
            self.link = .ready
            self.connectedName = peripheral.name
            self.resolveReady(true)
            Log.i("BLE", "命令通道就绪")
            await self.initialize()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        Task { @MainActor in self.handle(data) }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            let ws = self.writeReadyWaiters
            self.writeReadyWaiters.removeAll()
            ws.forEach { $0.resume() }
        }
    }
}

/// A tiny FIFO async mutex (one request in flight, like the Kotlin requestMutex).
final class AsyncLock {
    private var locked = false
    private var queue: [CheckedContinuation<Void, Never>] = []

    @MainActor func lock() async {
        if !locked { locked = true; return }
        await withCheckedContinuation { queue.append($0) }
    }

    @MainActor func unlock() {
        if queue.isEmpty { locked = false } else { queue.removeFirst().resume() }
    }
}
