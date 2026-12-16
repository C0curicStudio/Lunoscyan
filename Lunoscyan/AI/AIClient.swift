// SPDX-License-Identifier: Apache-2.0
import Foundation

struct ChatMessage: Identifiable, Codable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    /// JPEG attached to a user message (stored in the media library).
    var imageFile: String?
    var date = Date()
    var source: String? // "glasses", "voice", "phone"
    /// Shown in the chat instead of `text` (e.g. "📷 拍题" instead of the long prompt).
    var display: String?
}

enum AIError: LocalizedError {
    case noKey, http(Int, String), refused(String), empty
    var errorDescription: String? {
        switch self {
        case .noKey: return "还没有填写 API Key（设置 → AI）"
        case .http(let c, let m): return "AI 请求失败 \(c)：\(m)"
        case .refused(let m): return "AI 拒绝回答：\(m)"
        case .empty: return "AI 没有返回内容"
        }
    }
}

/// Claude Messages API (raw HTTP; Swift has no official SDK) or any OpenAI-compatible server.
struct AIClient {
    let settings: AppSettings

    @MainActor init(settings: AppSettings = .shared) { self.settings = settings }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 600
        return URLSession(configuration: c)
    }()

    /// Sends the conversation; `onDelta` receives streamed text. Returns the full answer.
    @MainActor
    func send(history: [ChatMessage], system: String? = nil, imageData: [UUID: Data] = [:],
              onDelta: @escaping (String) -> Void = { _ in }) async throws -> String {
        let key = settings.apiKey
        guard !key.isEmpty || settings.aiProvider == "custom" else { throw AIError.noKey }
        let turns = Array(history.suffix(max(1, settings.aiHistoryTurns)))
        let sys = (system ?? settings.aiSystemPrompt) + settings.personalContext
        if settings.aiProvider == "custom" {
            return try await sendCustom(turns, system: sys, key: key, images: imageData, onDelta: onDelta)
        }
        if settings.aiProvider == "openai" {
            if settings.aiModel.isEmpty { _ = try await autoConfigure() }
            do {
                return try await sendOpenAI(turns, system: sys, key: key, images: imageData, onDelta: onDelta)
            } catch AIError.http(let code, let msg) where [400, 401, 403, 404].contains(code) && Self.looksLikeModelError(msg) {
                // The token can't use this model: pick one it can, once.
                Log.w("AI", "模型不可用（\(msg)），自动换模型")
                _ = try await autoConfigure(skip: [settings.aiModel])
                return try await sendOpenAI(turns, system: sys, key: key, images: imageData, onDelta: onDelta)
            }
        }
        return try await sendClaude(turns, system: sys, key: key, images: imageData, onDelta: onDelta)
    }

    // MARK: Claude

    @MainActor
    private func sendClaude(_ turns: [ChatMessage], system: String, key: String, images: [UUID: Data],
                            onDelta: @escaping (String) -> Void) async throws -> String {
        let base = settings.aiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/v1/messages") else { throw AIError.http(0, "地址无效") }
        var messages: [[String: Any]] = []
        for m in turns {
            var content: [[String: Any]] = []
            if let img = images[m.id] {
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                                           "data": img.base64EncodedString()]])
            }
            content.append(["type": "text", "text": m.text.isEmpty ? "(图片)" : m.text])
            messages.append(["role": m.role.rawValue, "content": content])
        }
        var body: [String: Any] = [
            "model": model(hasImage: !images.isEmpty),
            "max_tokens": settings.aiMaxTokens,
            "system": system,
            "messages": messages,
            "stream": settings.aiStream,
        ]
        let effort = settings.aiEffort
        if !effort.isEmpty && settings.aiModel.hasPrefix("claude-") && !settings.aiModel.contains("haiku-4") {
            body["output_config"] = ["effort": effort]
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if settings.aiFallbacks && base.contains("api.anthropic.com") && Self.supportsFallbacks(settings.aiModel) {
            req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        if settings.aiStream {
            let (bytes, resp) = try await Self.session.bytes(for: req)
            try await Self.check(resp, bytes: bytes)
            var text = ""
            var stop: String?
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { continue }
                switch obj["type"] as? String {
                case "content_block_delta":
                    if let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String {
                        text += t; onDelta(t)
                    }
                case "message_delta":
                    if let d = obj["delta"] as? [String: Any], let s = d["stop_reason"] as? String { stop = s }
                case "error":
                    let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "流式错误"
                    throw AIError.http(0, msg)
                default: break
                }
            }
            if stop == "refusal" && text.isEmpty { throw AIError.refused("请换个问法") }
            if text.isEmpty { throw AIError.empty }
            return text
        } else {
            let (data, resp) = try await Self.session.data(for: req)
            try Self.check(resp, data: data)
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if obj["stop_reason"] as? String == "refusal" { throw AIError.refused("请换个问法") }
            let blocks = obj["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if text.isEmpty { throw AIError.empty }
            onDelta(text)
            return text
        }
    }

    @MainActor private func model(hasImage: Bool) -> String {
        hasImage && !settings.aiVisionModel.isEmpty ? settings.aiVisionModel : settings.aiModel
    }

    static func supportsFallbacks(_ model: String) -> Bool {
        ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"].contains(model)
    }

    // MARK: OpenAI-compatible

    @MainActor
    private func sendOpenAI(_ turns: [ChatMessage], system: String, key: String, images: [UUID: Data],
                            onDelta: @escaping (String) -> Void) async throws -> String {
        let base = settings.aiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/chat/completions") else { throw AIError.http(0, "地址无效") }
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for m in turns {
            if let img = images[m.id] {
                messages.append(["role": m.role.rawValue, "content": [
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + img.base64EncodedString()]],
                    ["type": "text", "text": m.text.isEmpty ? "(图片)" : m.text],
                ]])
            } else {
                messages.append(["role": m.role.rawValue, "content": m.text])
            }
        }
        let body: [String: Any] = ["model": model(hasImage: !images.isEmpty), "messages": messages, "max_tokens": settings.aiMaxTokens,
                                   "temperature": settings.aiTemperature, "stream": settings.aiStream]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        if settings.aiStream {
            let (bytes, resp) = try await Self.session.bytes(for: req)
            try await Self.check(resp, bytes: bytes)
            var text = ""
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if json == "[DONE]" { break }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                      let choice = (obj["choices"] as? [[String: Any]])?.first,
                      let delta = choice["delta"] as? [String: Any], let t = delta["content"] as? String else { continue }
                text += t; onDelta(t)
            }
            if text.isEmpty { throw AIError.empty }
            return text
        }
        let (data, resp) = try await Self.session.data(for: req)
        try Self.check(resp, data: data)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let text = ((obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String ?? ""
        if text.isEmpty { throw AIError.empty }
        onDelta(text)
        return text
    }

    // MARK: Auto model (OpenAI-compatible relays: just paste the address and the token)

    static func looksLikeModelError(_ m: String) -> Bool {
        let l = m.lowercased()
        return ["model", "模型", "无权", "not found", "does not exist", "no available", "无可用"].contains { l.contains($0) }
    }

    /// Lists the token's models (/models), then tries the best candidates until one answers.
    /// Sets the chat model and, when one exists, a vision model. Returns a short summary.
    @MainActor
    func autoConfigure(skip: [String] = []) async throws -> String {
        let key = settings.apiKey
        let base = settings.aiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else { throw AIError.http(0, "地址无效") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        let (data, resp) = try await Self.session.data(for: req)
        try Self.check(resp, data: data)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let ids = ((obj["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.filter { !skip.contains($0) }
        guard !ids.isEmpty else { throw AIError.http(0, "这个令牌没有可用模型") }
        let skipWords = ["embed", "whisper", "tts", "dall", "image-", "rerank", "moderation", "audio", "realtime", "search", "midjourney", "suno", "flux", "sora", "veo", "kling"]
        let chat = ids.filter { id in !skipWords.contains { id.lowercased().contains($0) } }
        func rank(_ id: String) -> Int {
            let l = id.lowercased()
            let order = ["claude-opus", "claude-sonnet", "gpt-5", "gemini-3", "gemini-2.5-pro", "gpt-4.1", "gpt-4o", "claude", "gemini",
                         "deepseek-v", "deepseek-chat", "qwen3", "qwen-max", "qwen-plus", "glm-4", "kimi", "moonshot", "doubao", "deepseek", "qwen", "gpt"]
            let i = order.firstIndex { l.contains($0) } ?? order.count
            return i * 10 + (l.contains("mini") || l.contains("flash") || l.contains("lite") ? 5 : 0)
        }
        let candidates = (chat.isEmpty ? ids : chat).sorted { rank($0) < rank($1) }
        let visionWords = ["claude", "gpt-4o", "gpt-4.1", "gpt-5", "gemini", "vl", "vision", "4v", "omni", "doubao-seed", "kimi-k2"]
        var picked: String?
        for id in candidates.prefix(8) {
            settings.aiModel = id
            do {
                _ = try await sendOpenAI([ChatMessage(role: .user, text: "回复：好")], system: "简短回答", key: key, images: [:], onDelta: { _ in })
                picked = id; break
            } catch { Log.w("AI", "\(id) 不可用：\(error.localizedDescription)") }
        }
        guard let model = picked else { throw AIError.http(403, "令牌下的模型都试过了，都没有权限") }
        let vision = visionWords.contains { model.lowercased().contains($0) } ? "" :
            (candidates.first { c in visionWords.contains { c.lowercased().contains($0) } } ?? "")
        settings.aiVisionModel = vision
        Log.i("AI", "自动选择模型：\(model)\(vision.isEmpty ? "" : "，看图用 \(vision)")")
        return "已自动选择 \(model)" + (vision.isEmpty ? "" : "，看图用 \(vision)") + "（共 \(ids.count) 个模型可选）"
    }

    // MARK: One-tap setup: identify the vendor from the token (and optional address)

    /// Works out interface type, address and model from just the key. With an address (relay /
    /// 中转站) it checks OpenAI and Claude styles there; without one it asks every known vendor.
    @MainActor
    func autoDetect(key rawKey: String, address: String) async throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AIError.noKey }
        var addr = address.trimmingCharacters(in: CharacterSet(charactersIn: "/ \n"))
        if !addr.isEmpty && !addr.hasPrefix("http") { addr = "https://" + addr }

        func use(provider: String, base: String) {
            settings.aiProvider = provider
            settings.aiBaseURL = base
            settings.apiKey = key // keys are stored per address
        }
        func okOpenAI(_ base: String) async -> Bool {
            guard let u = URL(string: base + "/models") else { return false }
            var r = URLRequest(url: u); r.timeoutInterval = 10
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            guard let (d, resp) = try? await Self.session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            return ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["data"] as? [Any]) != nil
        }
        func okClaude(_ base: String) async -> Bool {
            guard let u = URL(string: base + "/v1/models") else { return false }
            var r = URLRequest(url: u); r.timeoutInterval = 10
            r.setValue(key, forHTTPHeaderField: "x-api-key"); r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            guard let (_, resp) = try? await Self.session.data(for: r) else { return false }
            return (resp as? HTTPURLResponse)?.statusCode == 200
        }

        if addr.isEmpty && key.hasPrefix("sk-ant-") {
            use(provider: "anthropic", base: "https://api.anthropic.com")
            if settings.aiModel.isEmpty || !settings.aiModel.hasPrefix("claude") { settings.aiModel = "claude-opus-5-5" }
            settings.aiVisionModel = ""
            return "识别为 Claude（Anthropic），模型 \(settings.aiModel)"
        }

        if !addr.isEmpty {
            var bases = [addr]
            if !addr.hasSuffix("/v1") { bases.append(addr + "/v1") }
            for b in bases {
                guard await okOpenAI(b) else { continue }
                use(provider: "openai", base: b)
                return "识别为 OpenAI 兼容接口（\(b)）。" + (try await autoConfigure())
            }
            let root = addr.hasSuffix("/v1") ? String(addr.dropLast(3)) : addr
            if await okClaude(root) {
                use(provider: "anthropic", base: root)
                if !settings.aiModel.hasPrefix("claude") { settings.aiModel = "claude-opus-5-5" }
                return "识别为 Claude 接口（\(root)），模型 \(settings.aiModel)"
            }
            throw AIError.http(0, "这个地址用这个令牌连不上（试过 OpenAI 和 Claude 两种接口）。检查地址和令牌")
        }

        // No address: ask every known vendor at once; the one that accepts the key wins.
        let presets = (RemoteConfig.shared.presets + AIPreset.all).filter { $0.provider == "openai" }
        var seen = Set<String>(); let unique = presets.filter { seen.insert($0.baseURL).inserted }
        let found: AIPreset? = await withTaskGroup(of: AIPreset?.self) { group in
            for p in unique { group.addTask { await okOpenAI(p.baseURL) ? p : nil } }
            for await r in group { if let r { group.cancelAll(); return r } }
            return nil
        }
        if let p = found {
            settings.apply(p)
            settings.apiKey = key
            settings.aiModel = ""
            return "识别为 \(p.name)。" + (try await autoConfigure())
        }
        if await okClaude("https://api.anthropic.com") {
            use(provider: "anthropic", base: "https://api.anthropic.com")
            settings.aiModel = "claude-opus-5-5"
            return "识别为 Claude（Anthropic）"
        }
        throw AIError.http(0, "认不出这个令牌是哪家的。如果是中转站，把中转站地址也填上再试")
    }

    // MARK: Your own server

    /// Simple JSON contract for a server you run yourself (see README "自建服务器"):
    /// POST {"system", "messages":[{"role","text","image_base64"?}], "model"} → {"text": "..."} or plain text.
    @MainActor
    private func sendCustom(_ turns: [ChatMessage], system: String, key: String, images: [UUID: Data],
                            onDelta: @escaping (String) -> Void) async throws -> String {
        guard let url = URL(string: settings.aiBaseURL.trimmingCharacters(in: .whitespaces)) else { throw AIError.http(0, "地址无效") }
        let messages: [[String: Any]] = turns.map { m in
            var o: [String: Any] = ["role": m.role.rawValue, "text": m.text]
            if let img = images[m.id] { o["image_base64"] = img.base64EncodedString() }
            return o
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["system": system, "messages": messages, "model": settings.aiModel])
        let (data, resp) = try await Self.session.data(for: req)
        try Self.check(resp, data: data)
        let text: String
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            text = (obj["text"] as? String) ?? (obj["answer"] as? String) ?? (obj["result"] as? String) ?? ""
        } else {
            text = String(decoding: data, as: UTF8.self)
        }
        if text.isEmpty { throw AIError.empty }
        onDelta(text)
        return text
    }

    // MARK: Errors

    private static func check(_ resp: URLResponse, data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw AIError.http(http.statusCode, errorMessage(data)) }
    }

    private static func check(_ resp: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count > 8192 { break } }
        throw AIError.http(http.statusCode, errorMessage(data))
    }

    private static func errorMessage(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = obj["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = obj["message"] as? String { return m }
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }
}
