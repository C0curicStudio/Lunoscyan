// SPDX-License-Identifier: Apache-2.0
import Foundation
import JavaScriptCore

/// Runs web/protocol/tunebuds.js (downloaded from GitHub with the web modules) in JavaScriptCore.
/// The script owns the TuneBuds protocol; Swift only moves bytes and shows status.
/// Everything runs on the main thread (JSContext is not thread-safe).
@MainActor
final class ProtocolScript {
    static let relativePath = "protocol/tunebuds.js"

    struct Hooks {
        var write: (Data, Bool) async throws -> Void
        var status: ([String: Any]) -> Void
        var photo: (Data) -> Void
        var photoProgress: ([String: Any]) -> Void
        var wake: (Int) -> Void
        var mic: (Data) -> Void
        var settings: () -> [String: Any]
    }

    let context: JSContext
    let version: String
    private let api: JSValue
    private let timers: TimerBox

    final class TimerBox {
        var items: [Int: DispatchWorkItem] = [:]
        var next = 1
    }

    /// nil when the script is missing or fails to load (the native protocol is used then).
    static func load(hooks: Hooks) -> ProtocolScript? {
        let url = WebModuleStore.shared.root.appendingPathComponent(relativePath)
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return ProtocolScript(source: source, hooks: hooks)
    }

    private init?(source: String, hooks: Hooks) {
        guard let ctx = JSContext() else { return nil }
        context = ctx
        ctx.name = "TuneBuds"
        var loadError: String?
        ctx.exceptionHandler = { _, ex in
            let msg = "脚本错误：\(ex?.toString() ?? "?") @\(ex?.objectForKeyedSubscript("line")?.toString() ?? "?")"
            loadError = msg
            Log.e("Script", msg)
        }

        let native = JSValue(newObjectIn: ctx)!
        // Timers.
        let box = TimerBox()
        timers = box
        let setTimeoutBlock: @convention(block) (JSValue, Double) -> Int = { [weak box] fn, ms in
            guard let box else { return 0 }
            let id = box.next; box.next += 1
            let item = DispatchWorkItem { [weak box] in
                box?.items[id] = nil
                fn.call(withArguments: [])
            }
            box.items[id] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, ms) / 1000, execute: item)
            return id
        }
        let clearTimeoutBlock: @convention(block) (Int) -> Void = { [weak box] id in
            box?.items[id]?.cancel(); box?.items[id] = nil
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        let logBlock: @convention(block) (String, String) -> Void = { level, msg in
            switch level { case "e": Log.e("Script", msg); case "w": Log.w("Script", msg); default: Log.i("Script", msg) }
        }
        let writeBlock: @convention(block) (JSValue, Bool) -> JSValue = { bytes, reliable in
            let data = ProtocolScript.bytes(bytes)
            return JSValue(newPromiseIn: JSContext.current()) { resolve, reject in
                Task { @MainActor in
                    do { try await hooks.write(data, reliable); resolve?.call(withArguments: []) }
                    catch { reject?.call(withArguments: [error.localizedDescription]) }
                }
            }
        }
        let statusBlock: @convention(block) (JSValue) -> Void = { v in hooks.status(v.toDictionary() as? [String: Any] ?? [:]) }
        let photoBlock: @convention(block) (JSValue) -> Void = { v in hooks.photo(ProtocolScript.bytes(v)) }
        let progressBlock: @convention(block) (JSValue) -> Void = { v in hooks.photoProgress(v.toDictionary() as? [String: Any] ?? [:]) }
        let wakeBlock: @convention(block) (Int) -> Void = { m in hooks.wake(m) }
        let micBlock: @convention(block) (JSValue) -> Void = { v in hooks.mic(ProtocolScript.bytes(v)) }
        let settingsBlock: @convention(block) () -> [String: Any] = { hooks.settings() }

        native.setObject(logBlock, forKeyedSubscript: "log" as NSString)
        native.setObject(writeBlock, forKeyedSubscript: "write" as NSString)
        native.setObject(statusBlock, forKeyedSubscript: "status" as NSString)
        native.setObject(photoBlock, forKeyedSubscript: "photo" as NSString)
        native.setObject(progressBlock, forKeyedSubscript: "photoProgress" as NSString)
        native.setObject(wakeBlock, forKeyedSubscript: "wake" as NSString)
        native.setObject(micBlock, forKeyedSubscript: "mic" as NSString)
        native.setObject(settingsBlock, forKeyedSubscript: "settings" as NSString)
        ctx.setObject(native, forKeyedSubscript: "native" as NSString)

        ctx.evaluateScript(source, withSourceURL: URL(string: "lunoweb://app/" + Self.relativePath))
        guard loadError == nil, let api = ctx.objectForKeyedSubscript("TuneBuds"), api.isObject,
              api.objectForKeyedSubscript("onData")?.isObject == true else {
            Log.e("Script", "协议脚本加载失败，改用内置协议：\(loadError ?? "缺少 TuneBuds 对象")")
            return nil
        }
        self.api = api
        version = api.objectForKeyedSubscript("version")?.toString() ?? "?"
        ctx.exceptionHandler = { _, ex in Log.e("Script", "脚本错误：\(ex?.toString() ?? "?")") }
        Log.i("Script", "已加载 TuneBuds 协议脚本 \(version)")
    }

    func stop() {
        timers.items.values.forEach { $0.cancel() }
        timers.items.removeAll()
    }

    // MARK: Calls

    func onData(_ data: Data) {
        api.invokeMethod("onData", withArguments: [Self.array(data)])
    }

    /// Calls `TuneBuds[name](args...)` and awaits its Promise.
    @discardableResult
    func call(_ name: String, _ args: [Any] = []) async throws -> JSValue {
        guard let result = api.invokeMethod(name, withArguments: args) else {
            throw GlassesError.protocolError("脚本没有 \(name)")
        }
        guard result.hasProperty("then") else { return result }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSValue, Error>) in
            var done = false
            let ok: @convention(block) (JSValue) -> Void = { v in if !done { done = true; c.resume(returning: v) } }
            let fail: @convention(block) (JSValue) -> Void = { e in
                if !done {
                    done = true
                    let m: JSValue? = e.objectForKeyedSubscript("message")
                    let text: String? = (m != nil && !m!.isUndefined) ? m!.toString() : e.toString()
                    let msg = text ?? "脚本出错"
                    c.resume(throwing: ScriptError(message: msg))
                }
            }
            result.invokeMethod("then", withArguments: [JSValue(object: ok, in: context)!, JSValue(object: fail, in: context)!])
        }
    }

    struct ScriptError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Bytes

    static func array(_ d: Data) -> [NSNumber] { d.map { NSNumber(value: $0) } }

    static func bytes(_ v: JSValue) -> Data {
        guard let arr = v.toArray() else { return Data() }
        var d = Data(capacity: arr.count)
        for x in arr { d.append(UInt8(truncatingIfNeeded: (x as? NSNumber)?.intValue ?? 0)) }
        return d
    }
}
