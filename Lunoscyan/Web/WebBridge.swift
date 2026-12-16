// SPDX-License-Identifier: Apache-2.0
import Foundation
import WebKit
import UIKit
import Combine

/// `window.luno` for web modules. Every call returns a Promise; errors reject with a Chinese message.
/// API keys and passwords are never exposed to pages.
@MainActor
final class WebBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let moduleId: String
    weak var webView: WKWebView?
    var loadedRevision = 0
    private var bag = Set<AnyCancellable>()

    init(moduleId: String) {
        self.moduleId = moduleId
        super.init()
        GlassesManager.shared.photos
            .sink { [weak self] data in self?.emit("glassesPhoto", ["bytes": data.count]) }
            .store(in: &bag)
        GlassesManager.shared.$status.removeDuplicates()
            .throttle(for: .milliseconds(300), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.emit("status", self?.statusDict() ?? [:]) }
            .store(in: &bag)
        GlassesManager.shared.$link.removeDuplicates()
            .sink { [weak self] _ in self?.emit("status", self?.statusDict() ?? [:]) }
            .store(in: &bag)
        GlassesManager.shared.$photoStats
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] p in self?.emit("photoProgress", ["bytes": p.bytes, "kbps": p.kbps, "inProgress": p.inProgress]) }
            .store(in: &bag)
        GlassesManager.shared.wakeEvents
            .sink { [weak self] _ in self?.emit("wake", [:]) }
            .store(in: &bag)
        WiFiMediaSync.shared.$progress
            .throttle(for: .milliseconds(300), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] p in
                var d: [String: Any] = ["phase": p.phase, "running": p.running, "total": p.total, "done": p.done,
                                        "failed": p.failed, "skipped": p.skipped, "kbps": p.speedKBs]
                if let e = p.lastError { d["error"] = e }
                if let f = p.currentFile { d["file"] = f }
                self?.emit("sync", d)
            }
            .store(in: &bag)
        MediaLibrary.shared.$items.map(\.count).removeDuplicates().dropFirst()
            .sink { [weak self] n in self?.emit("media", ["count": n]) }
            .store(in: &bag)
    }

    func stop() { bag.removeAll() }

    // MARK: JS bootstrap

    static func bootstrapJS() -> String {
        let s = AppSettings.shared
        let theme: [String: Any] = ["accent": s.accentHex, "scheme": s.colorScheme, "glass": RemoteConfig.shared.effectiveGlass]
        let themeJSON = (try? JSONSerialization.data(withJSONObject: theme)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        (function(){
          const pending = {}; let seq = 0;
          const post = (method, args) => new Promise((resolve, reject) => {
            const id = ++seq; pending[id] = {resolve, reject};
            window.webkit.messageHandlers.luno.postMessage({id, method, args: args || {}});
          });
          const handlers = {};
          const theme = \(themeJSON);
          const luno = {
            version: 1, theme,
            call: post,
            on(ev, cb){ (handlers[ev] = handlers[ev] || []).push(cb); return () => { handlers[ev] = (handlers[ev]||[]).filter(f => f !== cb); }; },
            _reply(id, ok, value){ const p = pending[id]; if (!p) return; delete pending[id]; ok ? p.resolve(value) : p.reject(new Error(value)); },
            _emit(ev, data){ (handlers[ev] || []).forEach(f => { try { f(data); } catch(e) { console.error(e); } }); },
            ai: {
              ask: (text, opts) => post('ai.ask', Object.assign({text}, opts || {})),
              chat: (text, opts) => post('ai.chat', Object.assign({text}, opts || {})),
              models: () => post('ai.models')
            },
            glasses: {
              status: () => post('glasses.status'),
              capture: (opts) => post('glasses.capture', opts),
              video: () => post('glasses.video'),
              audio: () => post('glasses.audio'),
              sync: () => post('glasses.sync'),
              storedPhoto: () => post('glasses.storedPhoto'),
              reconnect: () => post('glasses.reconnect'),
              disconnect: () => post('glasses.disconnect'),
              scan: (seconds) => post('glasses.scan', {seconds}),
              connect: (id) => post('glasses.connect', {id}),
              refresh: () => post('glasses.refresh'),
              raw: (command, payload, singleFrame) => post('glasses.raw', {command, payload, singleFrame})
            },
            voice: {
              speak: (text) => post('voice.speak', {text}),
              stop: () => post('voice.stop'),
              listen: (opts) => post('voice.listen', opts)
            },
            media: {
              list: (kind) => post('media.list', {kind}),
              read: (id) => post('media.read', {id}),
              save: (base64, kind, name) => post('media.save', {base64, kind, name}),
              enhance: (id, preset) => post('media.enhance', {id, preset}),
              remove: (id) => post('media.remove', {id})
            },
            notes: { add: (title, body, tags) => post('notes.add', {title, body, tags}), list: () => post('notes.list') },
            store: {
              get: (key) => post('store.get', {key}),
              set: (key, value) => post('store.set', {key, value}),
              remove: (key) => post('store.set', {key, value: null})
            },
            settings: { get: (key) => post('settings.get', {key}), set: (key, value) => post('settings.set', {key, value}) },
            haptic: (style) => post('haptic', {style}),
            open: (url) => post('open', {url}),
            share: (text) => post('share', {text}),
            log: (msg) => post('log', {msg: String(msg)})
          };
          window.luno = luno;
          document.documentElement.style.setProperty('--luno-accent', theme.accent);
          if (theme.scheme === 1) document.documentElement.style.colorScheme = 'light';
          if (theme.scheme === 2) document.documentElement.style.colorScheme = 'dark';
          window.addEventListener('error', e => post('log', {msg: 'JS 错误：' + e.message + ' @' + (e.filename||'') + ':' + (e.lineno||'')}));
        })();
        """
    }

    private func emit(_ event: String, _ data: [String: Any]) {
        guard let web = webView,
              let d = try? JSONSerialization.data(withJSONObject: data), let json = String(data: d, encoding: .utf8) else { return }
        let ev = event.replacingOccurrences(of: "'", with: "")
        web.evaluateJavaScript("window.luno && window.luno._emit('\(ev)', \(json));", completionHandler: nil)
    }

    // MARK: Messages

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let method = body["method"] as? String else { return }
        let id = (body["id"] as? NSNumber)?.intValue ?? 0
        let args = body["args"] as? [String: Any] ?? [:]
        Task { @MainActor in
            do { reply(id, ok: true, try await self.handle(method, args)) }
            catch { reply(id, ok: false, error.localizedDescription) }
        }
    }

    private func reply(_ id: Int, ok: Bool, _ value: Any) {
        guard let web = webView else { return }
        let wrapped: [Any] = [value is NSNull ? NSNull() : value]
        let json = (try? JSONSerialization.data(withJSONObject: wrapped, options: .fragmentsAllowed))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[null]"
        web.evaluateJavaScript("window.luno && window.luno._reply(\(id), \(ok), \(json)[0]);", completionHandler: nil)
    }

    private struct BridgeError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private func handle(_ method: String, _ a: [String: Any]) async throws -> Any {
        let glasses = GlassesManager.shared
        let lib = MediaLibrary.shared
        switch method {
        // AI (the user's own key and vendor; the key never reaches the page)
        case "ai.ask":
            guard let text = a["text"] as? String else { throw BridgeError("缺少 text") }
            var image: Data?
            if let b = a["image"] as? String { image = Data(base64Encoded: b.components(separatedBy: ",").last ?? b) }
            if let id = a["mediaId"] as? String, let item = lib.items.first(where: { $0.id.uuidString == id }) {
                image = try? Data(contentsOf: lib.url(for: item))
            }
            if a["capture"] as? Bool == true { image = try await glasses.capturePhotoOverBLE() }
            if let img = image, a["prep"] as? Bool ?? AppSettings.shared.aiPhotoPrep {
                image = await Task.detached { ImageLab.enhance(img, .homework) }.value
            }
            var history: [ChatMessage] = []
            for h in a["history"] as? [[String: Any]] ?? [] {
                if let t = h["text"] as? String { history.append(ChatMessage(role: (h["role"] as? String) == "assistant" ? .assistant : .user, text: t)) }
            }
            let msg = ChatMessage(role: .user, text: text)
            history.append(msg)
            let rid = a["requestId"] as? String ?? ""
            let stream = a["stream"] as? Bool ?? false
            let answer = try await AIClient().send(history: history, system: a["system"] as? String,
                                                   imageData: image.map { [msg.id: $0] } ?? [:]) { [weak self] delta in
                if stream { self?.emit("ai.delta", ["requestId": rid, "text": delta]) }
            }
            if a["speak"] as? Bool == true { Task { await SpeechService.shared.speak(answer) } }
            return answer
        case "ai.chat":
            // Into the 助手 chat (history, read aloud per settings).
            guard let text = a["text"] as? String else { throw BridgeError("缺少 text") }
            if a["capture"] as? Bool == true {
                await Assistant.shared.capture(prompt: text, label: a["label"] as? String ?? "模块", source: "web")
            } else {
                await Assistant.shared.ask(text: text, image: nil, system: a["system"] as? String, source: "web")
            }
            return ChatStore.shared.messages.last?.text ?? ""
        case "ai.models":
            let s = AppSettings.shared
            return ["provider": s.aiProvider, "model": s.aiModel, "visionModel": s.aiVisionModel,
                    "presets": (RemoteConfig.shared.presets + AIPreset.all).map { ["name": $0.name, "model": $0.model] }]

        // Glasses
        case "glasses.status": return statusDict()
        case "glasses.capture":
            let jpeg = try await glasses.capturePhotoOverBLE()
            var out: [String: Any] = ["bytes": jpeg.count]
            if a["base64"] as? Bool ?? true { out["base64"] = jpeg.base64EncodedString() }
            return out
        case "glasses.video": await glasses.toggleVideo(); return glasses.status.videoRecording
        case "glasses.audio": await glasses.toggleAudio(); return glasses.status.audioRecording
        case "glasses.sync": TransferCoordinator.shared.syncNow(); return true
        case "glasses.storedPhoto": await glasses.takeStoredPhoto(); return true
        case "glasses.reconnect": glasses.reconnect(); return true
        case "glasses.disconnect": glasses.disconnect(); return true
        case "glasses.scan":
            glasses.startScan()
            try? await Task.sleep(nanoseconds: UInt64((a["seconds"] as? Double ?? 4) * 1e9))
            return glasses.devices.map { ["id": $0.id.uuidString, "name": $0.name, "rssi": $0.rssi, "tunebuds": $0.isTuneBuds] }
        case "glasses.connect":
            guard let s = a["id"] as? String, let id = UUID(uuidString: s) else { throw BridgeError("缺少 id") }
            glasses.connect(id); return true
        case "glasses.refresh": await glasses.refreshAll(); return statusDict()
        case "glasses.raw":
            guard let cmd = (a["command"] as? NSNumber)?.intValue else { throw BridgeError("缺少 command") }
            let payload = Data(((a["payload"] as? [NSNumber]) ?? []).map { UInt8(truncatingIfNeeded: $0.intValue) })
            let out = try await glasses.rawRequest(cmd, payload, singleFrame: a["singleFrame"] as? Bool ?? false)
            return out.map { Int($0) }

        // Voice
        case "voice.speak": await SpeechService.shared.speak(a["text"] as? String ?? ""); return true
        case "voice.stop": SpeechService.shared.stopSpeaking(); SpeechService.shared.cancelListening(); return true
        case "voice.listen":
            let r = await SpeechService.shared.listen(preferGlasses: a["glasses"] as? Bool ?? glasses.isReady,
                                                      maxSeconds: a["maxSeconds"] as? Double ?? 15)
            return r?.text ?? ""

        // Media (shown in pages as lunomedia://m/<file>)
        case "media.list":
            let kind = (a["kind"] as? String).flatMap(MediaKind.init(rawValue:))
            return lib.items.filter { kind == nil || $0.kind == kind }.map(mediaDict)
        case "media.read":
            guard let item = item(a) else { throw BridgeError("没有这个文件") }
            return (try? Data(contentsOf: lib.url(for: item)))?.base64EncodedString() ?? ""
        case "media.save":
            guard let b = a["base64"] as? String, let d = Data(base64Encoded: b.components(separatedBy: ",").last ?? b) else { throw BridgeError("数据无效") }
            let kind = MediaKind(rawValue: a["kind"] as? String ?? "photo") ?? .photo
            guard let it = lib.add(data: d, kind: kind, source: .phone, suggestedName: a["name"] as? String) else { throw BridgeError("保存失败") }
            return mediaDict(it)
        case "media.enhance":
            guard let item = item(a), item.kind == .photo else { throw BridgeError("只能处理照片") }
            let p: EditParams = (a["preset"] as? String) == "homework" ? .homework : .auto
            let src = lib.url(for: item)
            let out = await Task.detached { () -> Data? in (try? Data(contentsOf: src)).map { ImageLab.enhance($0, p) } }.value
            guard let out, let it = lib.add(data: out, kind: .photo, source: item.source) else { throw BridgeError("处理失败") }
            return mediaDict(it)
        case "media.remove":
            guard let item = item(a) else { throw BridgeError("没有这个文件") }
            lib.delete(item); return true

        // Notes, storage, settings
        case "notes.add":
            NotesStore.shared.add(title: a["title"] as? String ?? "", body: a["body"] as? String ?? "", tags: a["tags"] as? [String] ?? ["模块"])
            return true
        case "notes.list":
            return NotesStore.shared.notes.map { ["title": $0.title, "body": $0.body, "tags": $0.tags] }
        case "store.get":
            let k = "web.\(moduleId).\(a["key"] as? String ?? "")"
            guard let s = UserDefaults.standard.string(forKey: k), let d = s.data(using: .utf8) else { return NSNull() }
            return (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) ?? NSNull()
        case "store.set":
            let k = "web.\(moduleId).\(a["key"] as? String ?? "")"
            if let v = a["value"], !(v is NSNull),
               let d = try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed) {
                UserDefaults.standard.set(String(data: d, encoding: .utf8), forKey: k)
            } else { UserDefaults.standard.removeObject(forKey: k) }
            return true
        case "settings.get":
            guard let k = a["key"] as? String, AppSettings.exportedKeys.contains(k) else { throw BridgeError("不能读取这个设置") }
            return UserDefaults.standard.object(forKey: k) ?? NSNull()
        case "settings.set":
            guard let k = a["key"] as? String, AppSettings.exportedKeys.contains(k), !["remoteConfigURL", "webBaseURL"].contains(k) else {
                throw BridgeError("不能修改这个设置")
            }
            if let v = a["value"], !(v is NSNull) { UserDefaults.standard.set(v, forKey: k) }
            AppSettings.shared.reloadFromDefaults()
            return true

        // System
        case "haptic":
            switch a["style"] as? String {
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
            case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            return true
        case "open":
            guard let s = a["url"] as? String, let u = URL(string: s) else { throw BridgeError("地址无效") }
            _ = await UIApplication.shared.open(u); return true
        case "share":
            let vc = UIActivityViewController(activityItems: [a["text"] as? String ?? ""], applicationActivities: nil)
            Self.topController()?.present(vc, animated: true); return true
        case "log":
            Log.i("Web/\(moduleId)", a["msg"] as? String ?? ""); return true
        default:
            throw BridgeError("不支持的功能：\(method)")
        }
    }

    private func item(_ a: [String: Any]) -> MediaItem? {
        guard let id = a["id"] as? String else { return nil }
        return MediaLibrary.shared.items.first { $0.id.uuidString == id }
    }

    private func mediaDict(_ m: MediaItem) -> [String: Any] {
        ["id": m.id.uuidString, "name": m.fileName, "kind": m.kind.rawValue, "source": m.source.rawValue,
         "date": m.date.timeIntervalSince1970 * 1000, "size": m.size, "url": "lunomedia://m/\(m.fileName)", "note": m.note ?? ""]
    }

    private func statusDict() -> [String: Any] {
        let g = GlassesManager.shared
        let s = g.status
        var link = "idle"
        switch g.link {
        case .poweredOff: link = "poweredOff"; case .unauthorized: link = "unauthorized"; case .idle: link = "idle"
        case .scanning: link = "scanning"; case .connecting: link = "connecting"; case .discovering: link = "discovering"
        case .ready: link = "ready"; case .failed: link = "failed"
        }
        var d: [String: Any] = ["ready": g.isReady, "link": link, "name": g.connectedName ?? "", "charging": s.charging,
                                "videoRecording": s.videoRecording, "audioRecording": s.audioRecording,
                                "engine": s.engine, "packet": s.negotiatedPacket, "malformed": s.malformedFrames]
        if let fw = s.firmware { d["firmware"] = fw }
        if let st = s.storage { d["storage"] = ["used": st.usedMiB, "free": st.freeMiB] }
        if let e = s.lastError { d["error"] = e }
        if let b = s.battery { d["battery"] = b }
        if let c = s.counts { d["counts"] = ["photos": c.images, "videos": c.videos, "audio": c.audio] }
        if let m = s.model { d["model"] = m }
        return d
    }

    // MARK: Navigation and dialogs

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if [WebModuleStore.scheme, "lunomedia", "about", "data", "blob"].contains(scheme) { return .allow }
        // Sub-frames may load the web; main-frame links leave for Safari.
        if action.targetFrame?.isMainFrame == false { return .allow }
        _ = await UIApplication.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default) { _ in c.resume() })
            if let top = Self.topController() { top.present(a, animated: true) } else { c.resume() }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in c.resume(returning: false) })
            a.addAction(UIAlertAction(title: "确定", style: .default) { _ in c.resume(returning: true) })
            if let top = Self.topController() { top.present(a, animated: true) } else { c.resume(returning: false) }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
            a.addTextField { $0.text = defaultText }
            a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in c.resume(returning: nil) })
            a.addAction(UIAlertAction(title: "确定", style: .default) { _ in c.resume(returning: a.textFields?.first?.text) })
            if let top = Self.topController() { top.present(a, animated: true) } else { c.resume(returning: nil) }
        }
    }

    static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let p = top?.presentedViewController { top = p }
        return top
    }
}
