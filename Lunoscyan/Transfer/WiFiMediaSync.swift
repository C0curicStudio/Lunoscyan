// SPDX-License-Identifier: Apache-2.0
// Wi-Fi media import for TuneBuds glasses. Startup sequence ported from CyanBridge
// TuneBudsFileStartup.kt / TuneBudsMediaSync.kt (Apache-2.0); iOS routes, resume, retries and
// parallel downloads are new.
import Foundation

struct RemoteMedia: Hashable { let remote: String; let fileName: String; let kind: MediaKind }

struct SyncProgress: Equatable {
    var phase = "空闲"
    var total = 0
    var done = 0
    var skipped = 0
    var failed = 0
    var bytes: Int64 = 0
    var startedAt: Date?
    var currentFile: String?
    var lastError: String?
    var running = false
    var speedKBs: Double {
        guard let s = startedAt else { return 0 }
        let t = Date().timeIntervalSince(s); return t > 0 ? Double(bytes) / 1024 / t : 0
    }
}

@MainActor
final class WiFiMediaSync: ObservableObject {
    static let shared = WiFiMediaSync()
    @Published private(set) var progress = SyncProgress()

    private let glasses = GlassesManager.shared
    private let settings = AppSettings.shared
    private let library = MediaLibrary.shared
    private var task: Task<Void, Never>?
    private var joinedSSID: String?

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 30 * 60
        c.httpMaximumConnectionsPerHost = 6
        c.waitsForConnectivity = false
        c.allowsCellularAccess = false // never send glasses traffic over cellular
        c.httpAdditionalHeaders = ["User-Agent": "TSClient/1.0"]
        return URLSession(configuration: c)
    }()

    var isRunning: Bool { progress.running }

    func start(kinds: Set<MediaKind>, reason: String) {
        guard !progress.running else { return }
        task = Task { await run(kinds: kinds, reason: reason) }
    }

    func cancel() { task?.cancel() }

    private func set(_ phase: String) { progress.phase = phase; Log.i("Sync", phase) }

    private func run(kinds: Set<MediaKind>, reason: String) async {
        progress = SyncProgress(phase: "准备（\(reason)）", startedAt: Date(), running: true)
        LocalNetworkPermission.shared.request()
        var usedBle = false
        do {
            let base: URL
            if !settings.manualEndpoint.isEmpty, let u = URL(string: settings.manualEndpoint) {
                base = normalize(u)
            } else {
                guard glasses.isReady else { throw GlassesError.notConnected }
                usedBle = true
                base = try await smartOpen()
            }
            set("读取文件列表 \(base.absoluteString)")
            let list = try await fetchManifest(base)
            var todo = list.filter { kinds.contains($0.kind) }
            if settings.skipAlreadyDownloaded {
                let before = todo.count
                todo = todo.filter { !library.downloadedRemoteNames.contains($0.remote) }
                progress.skipped = before - todo.count
            }
            if settings.smallestFirst {
                let order: [MediaKind: Int] = [.photo: 0, .audio: 1, .video: 2]
                todo.sort { order[$0.kind]! < order[$1.kind]! }
            }
            progress.total = todo.count
            set(todo.isEmpty ? "没有新文件" : "下载 0/\(todo.count)")
            try await downloadAll(todo, base: base)
            set("完成：\(progress.done) 个，跳过 \(progress.skipped)，失败 \(progress.failed)")
            TransferCoordinator.shared.markSynced()
        } catch is CancellationError {
            set("已取消")
        } catch {
            progress.lastError = error.localizedDescription
            set("失败：\(error.localizedDescription)")
        }
        if usedBle { try? await glasses.closeCamera() }
        if let ssid = joinedSSID { HotspotJoiner.leave(ssid: ssid); joinedSSID = nil }
        progress.running = false
        progress.currentFile = nil
    }

    // MARK: Startup over BLE (E6 + E7)

    /// Tries the chosen route, then guesses the server address, then the other route.
    private func smartOpen() async throws -> URL {
        let first = settings.wifiRoute
        var lastError: Error?
        for route in [first, 1 - first] {
            if route == 0 && (settings.hotspotSSID.isEmpty || settings.hotspotPassword.isEmpty) { continue }
            do { return try await openFileManager(route: route) } catch {
                lastError = error
                Log.w("Sync", "线路 \(route) 失败：\(error.localizedDescription)")
                set("没拿到地址，自动寻找眼镜…")
                if route == 1, !settings.glassesApSSID.isEmpty,
                   await HotspotJoiner.join(ssid: settings.glassesApSSID, password: settings.glassesApPassword) {
                    joinedSSID = settings.glassesApSSID
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
                if let u = await probeGlassesServer() { Log.i("Sync", "找到媒体服务器 \(u)"); return u }
                if Task.isCancelled { throw CancellationError() }
            }
        }
        throw lastError ?? GlassesError.timeout("找不到眼镜的媒体服务器")
    }

    /// Glasses AP gateways and the iPhone hotspot subnet (172.20.10.0/28), ports 8080/80.
    private func probeGlassesServer() async -> URL? {
        var hosts = ["192.168.4.1", "192.168.43.1", "192.168.1.1", "192.168.0.1", "10.0.0.1", "192.168.10.1", "192.168.100.1"]
        hosts += (2...14).map { "172.20.10.\($0)" }
        let urls = hosts.flatMap { h in [8080, 80].compactMap { URL(string: "http://\(h):\($0)/") } }
        let session = self.session
        return await withTaskGroup(of: URL?.self) { group in
            for u in urls {
                group.addTask {
                    var req = URLRequest(url: u.appendingPathComponent("media.config"))
                    req.timeoutInterval = 2.5
                    if let (_, r) = try? await session.data(for: req), let h = r as? HTTPURLResponse, h.statusCode < 500 { return u }
                    return nil
                }
            }
            for await r in group { if let r { group.cancelAll(); return r } }
            return nil
        }
    }

    private func openFileManager(route: Int) async throws -> URL {
        await glasses.awaitPendingMediaCounts()
        glasses.clearWifiState()
        let mode = settings.wifiModeOverride >= 0 ? settings.wifiModeOverride : (route == 0 ? 0 : 1)
        let ssid: String, password: String
        if route == 0 {
            ssid = settings.hotspotSSID; password = settings.hotspotPassword
            guard !ssid.isEmpty, !password.isEmpty else {
                throw GlassesError.network("请先在 设置 → 传输 填写 iPhone 个人热点的名称和密码")
            }
            set("让眼镜连接 iPhone 个人热点「\(ssid)」（请保持个人热点开启）")
        } else {
            if settings.glassesApSSID.isEmpty { settings.glassesApSSID = "Lunoscyan_\(Int.random(in: 1000...9999))" }
            if settings.glassesApPassword.count < 8 { settings.glassesApPassword = Self.randomPassword() }
            ssid = settings.glassesApSSID; password = settings.glassesApPassword
            set("让眼镜开启热点「\(ssid)」")
        }

        // Protocol script (web/protocol/tunebuds.js) handles E6/E7 when active.
        if let e = try await glasses.scriptOpenFileManager(mode: mode, ssid: ssid, password: password,
                                                             channel: settings.wifiChannel, timeout: min(settings.fileManagerTimeout, 25)) {
            guard let url = URL(string: e.hasPrefix("http") ? e : "http://\(e)") else { throw GlassesError.timeout("眼镜没有报告媒体服务器地址") }
            let base = normalize(url)
            Log.i("Sync", "媒体服务器：\(base.absoluteString)（脚本）")
            if route == 1 {
                set("加入眼镜热点「\(ssid)」")
                if await HotspotJoiner.join(ssid: ssid, password: password) { joinedSSID = ssid }
                else { set("请到 设置 → Wi-Fi 手动连接「\(ssid)」（密码见 设置 → 传输），连上后自动继续") }
                try await waitReachable(base, timeout: 120)
            } else {
                try await waitReachable(base, timeout: 30)
            }
            return base
        }

        // Listen before E6/E7: the endpoint and state notifications can precede the replies.
        var endpoint: String?
        var wifiFailed: Int?
        var enteredDownload = false
        var dropped = false
        let listener = glasses.addListener { f in
            guard f.type == .notification else { return }
            switch f.command {
            case TB.cmdFileManager: endpoint = TB.string(f.payload)
            case TB.cmdWifiState: if let s = TB.status(f.payload), [0, 4, 5].contains(s) { wifiFailed = s }
            case TB.cmdWorkState:
                let s = TB.status(f.payload)
                if s == TB.workStateDownload { enteredDownload = true }
                if s == TB.workStateConnected && enteredDownload { dropped = true }
            default: break
            }
        }
        defer { glasses.removeListener(listener) }

        // Some firmware answers E6 late or not at all while it powers up the Wi-Fi chip: retry, then go on to E7.
        let wifiPayload = TB.wifiPayload(mode: mode, ssid: ssid, password: password, channel: settings.wifiChannel)
        var configured = false
        for attempt in 1...3 where !configured {
            try Task.checkCancellation()
            do {
                // Try one big frame first (fragmented requests are ignored by some glasses), then fragments.
                let cfg = try await glasses.request(TB.cmdConfigureWifi, wifiPayload, timeout: attempt == 1 ? 6 : 12,
                                                    singleFrame: attempt != 2)
                guard TB.status(cfg.payload) == 0 else { throw GlassesError.status("配置眼镜 Wi-Fi", TB.status(cfg.payload) ?? -1) }
                configured = true
            } catch let e as GlassesError {
                if case .timeout = e {
                    if wifiFailed != nil { break }
                    Log.w("Sync", "E6 无回应（第 \(attempt) 次）")
                    set("眼镜没回应 Wi-Fi 配置，重试（\(attempt)/3）")
                } else { throw e }
            }
        }
        if let s = wifiFailed { throw GlassesError.network("眼镜 Wi-Fi 失败（状态 \(s)）。检查热点名称/密码，并保持个人热点页面打开") }
        if !configured { Log.w("Sync", "E6 一直没回应，直接尝试启动文件管理") }

        for attempt in 1...30 {
            try Task.checkCancellation()
            enteredDownload = false; dropped = false
            let r = try await glasses.request(TB.cmdFileManager)
            switch TB.status(r.payload) {
            case 0:
                let deadline = Date().addingTimeInterval(settings.fileManagerTimeout)
                while endpoint == nil && !dropped && wifiFailed == nil && Date() < deadline {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                if let s = wifiFailed { throw GlassesError.network("眼镜 Wi-Fi 失败（状态 \(s)）。检查热点名称/密码，并保持个人热点页面打开") }
                if dropped { set("眼镜放弃了这次下载会话，重试 \(attempt)"); try await Task.sleep(nanoseconds: 500_000_000); continue }
                guard let e = endpoint, let url = URL(string: e.hasPrefix("http") ? e : "http://\(e)") else {
                    throw GlassesError.timeout("眼镜没有报告媒体服务器地址")
                }
                let base = normalize(url)
                Log.i("Sync", "媒体服务器：\(base.absoluteString)")
                if route == 1 {
                    set("加入眼镜热点「\(ssid)」")
                    if await HotspotJoiner.join(ssid: ssid, password: password) { joinedSSID = ssid }
                    else { set("请到 设置 → Wi-Fi 手动连接「\(ssid)」（密码见 设置 → 传输），连上后自动继续") }
                    try await waitReachable(base, timeout: 120)
                } else {
                    try await waitReachable(base, timeout: 30)
                }
                return base
            case 1, 3, 5:
                if attempt == 30 { throw GlassesError.busy("文件管理一直忙") }
                set("眼镜忙，等待（\(attempt)）")
                try await Task.sleep(nanoseconds: 500_000_000)
            case 4: throw GlassesError.status("启动文件管理（电量低）", 4)
            case let s: throw GlassesError.status("启动文件管理", s ?? -1)
            }
        }
        throw GlassesError.busy("眼镜反复放弃下载会话")
    }

    private func waitReachable(_ base: URL, timeout: Double) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var req = URLRequest(url: base.appendingPathComponent("media.config"))
        req.timeoutInterval = 2
        while Date() < deadline {
            try Task.checkCancellation()
            if let (_, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse) != nil { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        if LocalNetworkPermission.shared.state == .denied {
            throw GlassesError.network("本地网络权限被拒绝：设置 → 隐私与安全性 → 本地网络 → 打开 Lunoscyan")
        }
        throw GlassesError.network("连不上眼镜 \(base.host ?? "")。确认手机和眼镜在同一网络，并关闭 VPN")
    }

    private func normalize(_ url: URL) -> URL {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if c.port == nil { c.port = 8080 }
        if !(c.path.hasSuffix("/")) { c.path += "/" }
        return c.url!
    }

    // MARK: Manifest

    private func fetchManifest(_ base: URL) async throws -> [RemoteMedia] {
        for name in ["media.config", "vf_list.txt"] {
            var req = URLRequest(url: base.appendingPathComponent(name))
            req.setValue("close", forHTTPHeaderField: "Connection")
            guard let (data, resp) = try? await session.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { continue }
            let items = Self.parseManifest(String(decoding: data, as: UTF8.self))
            if !items.isEmpty { return items }
        }
        return []
    }

    static func parseManifest(_ body: String) -> [RemoteMedia] {
        let headerPattern = try! NSRegularExpression(pattern: "^(Content-|Date:|Server:|Transfer-Encoding:|Connection:|Keep-Alive:|Accept|Cache-|Vary:|Set-Cookie:|Allow:)", options: .caseInsensitive)
        let lines = body.components(separatedBy: .newlines).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.uppercased().hasPrefix("HTTP/") { return false }
            if t.contains(": ") && headerPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return false }
            return true
        }
        let trimmed = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var names: [String] = []
        if let data = trimmed.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) {
            let arr = (json as? [Any]) ?? ((json as? [String: Any])?["files"] as? [Any]) ?? []
            for v in arr {
                if let s = v as? String { names.append(s) }
                else if let o = v as? [String: Any], let n = o["name"] as? String { names.append(n) }
            }
        }
        if names.isEmpty {
            names = trimmed.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var seen = Set<String>()
        return names.compactMap { raw in
            let remote = raw.replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !remote.isEmpty, !remote.contains("../"), seen.insert(remote).inserted, let kind = MediaLibrary.kind(forRemote: remote) else { return nil }
            var file = (remote as NSString).lastPathComponent
            if kind == .video && !file.contains(".") { file += ".mp4" }
            return RemoteMedia(remote: remote, fileName: file, kind: kind)
        }
    }

    // MARK: Download (parallel, resumable, retried)

    private func downloadAll(_ items: [RemoteMedia], base: URL) async throws {
        let limit = max(1, min(6, settings.downloadConcurrency))
        var index = 0
        try await withThrowingTaskGroup(of: (RemoteMedia, URL?).self) { group in
            func addNext() {
                guard index < items.count else { return }
                let item = items[index]; index += 1
                group.addTask { [weak self] in
                    guard let self else { return (item, nil) }
                    return (item, await self.downloadWithRetry(item, base: base))
                }
            }
            for _ in 0..<limit { addNext() }
            while let result = try await group.next() {
                let (item, file) = result
                try Task.checkCancellation()
                if let file {
                    library.add(fileAt: file, kind: item.kind, source: .wifi, suggestedName: item.fileName, remoteName: item.remote)
                    progress.done += 1
                } else {
                    progress.failed += 1
                }
                progress.phase = "下载 \(progress.done + progress.failed)/\(progress.total)"
                addNext()
            }
        }
    }

    private func downloadWithRetry(_ item: RemoteMedia, base: URL) async -> URL? {
        let attempts = max(1, settings.downloadRetries + 1)
        for a in 1...attempts {
            if Task.isCancelled { return nil }
            do { return try await download(item, base: base) } catch {
                Log.w("Sync", "\(item.fileName) 第 \(a) 次失败：\(error.localizedDescription)")
                progress.lastError = error.localizedDescription
                try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(a - 1)) * 4e8))
            }
        }
        return nil
    }

    private func partialURL(_ item: RemoteMedia) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("partial", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = item.remote.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent(safe)
    }

    private func download(_ item: RemoteMedia, base: URL) async throws -> URL {
        let url = item.remote.split(separator: "/").reduce(base) { $0.appendingPathComponent(String($1)) }
        let partial = partialURL(item)
        var offset: Int64 = 0
        if settings.resumeDownloads, let attrs = try? FileManager.default.attributesOfItem(atPath: partial.path) {
            offset = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        } else {
            try? FileManager.default.removeItem(at: partial)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("close", forHTTPHeaderField: "Connection")
        req.setValue("TSClient/1.0", forHTTPHeaderField: "User-Agent")
        if offset > 0 { req.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        progress.currentFile = item.fileName

        let result = try await ChunkedDownload.run(req, to: partial, resumeFrom: offset) { [weak self] delta in
            Task { @MainActor in self?.progress.bytes += delta }
        }
        if result.received == 0 && result.startOffset == 0 { throw GlassesError.network("\(item.fileName) 为空") }
        if result.expected > 0 && result.received != result.expected {
            throw GlassesError.network("\(item.fileName) 不完整 \(result.received)/\(result.expected)")
        }
        let done = partial.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: partial, to: done)
        return done
    }

    static func randomPassword() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in chars.randomElement()! })
    }
}

/// Streams an HTTP body to a file in large chunks (fast, low memory) and supports Range resume.
final class ChunkedDownload: NSObject, URLSessionDataDelegate {
    struct Result { let received: Int64; let expected: Int64; let startOffset: Int64 }

    private let destination: URL
    private var offset: Int64
    private let onBytes: (Int64) -> Void
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var expected: Int64 = -1
    private var continuation: CheckedContinuation<Result, Error>?
    private var startOffset: Int64 = 0

    private init(destination: URL, offset: Int64, onBytes: @escaping (Int64) -> Void) {
        self.destination = destination; self.offset = offset; self.onBytes = onBytes
    }

    static func run(_ request: URLRequest, to file: URL, resumeFrom offset: Int64,
                    onBytes: @escaping (Int64) -> Void) async throws -> Result {
        let d = ChunkedDownload(destination: file, offset: offset, onBytes: onBytes)
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config, delegate: d, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                d.continuation = cont
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            finish(.failure(GlassesError.network("HTTP \(code)")))
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 200 { offset = 0; try? FileManager.default.removeItem(at: destination) } // Range ignored
        startOffset = offset
        expected = http.expectedContentLength
        if !FileManager.default.fileExists(atPath: destination.path) { FileManager.default.createFile(atPath: destination.path, contents: nil) }
        do {
            handle = try FileHandle(forWritingTo: destination)
            try handle?.seekToEnd()
            completionHandler(.allow)
        } catch {
            finish(.failure(error)); completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try handle?.write(contentsOf: data) } catch { finish(.failure(error)); dataTask.cancel(); return }
        received += Int64(data.count)
        onBytes(Int64(data.count))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close(); handle = nil
        if let error { finish(.failure(error)) } else { finish(.success(Result(received: received, expected: expected, startOffset: startOffset))) }
    }

    private func finish(_ r: Swift.Result<Result, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(with: r)
    }
}
