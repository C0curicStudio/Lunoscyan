// SPDX-License-Identifier: Apache-2.0
import Foundation
import SwiftUI
import WebKit
import UniformTypeIdentifiers
import Combine

// Web modules: HTML/JS/CSS pages pulled from the GitHub repo (web/manifest.json), cached on the phone and
// served through the lunoweb:// scheme (correct MIME types, works offline). Pages call native features
// through `window.luno` (see web/README.md). New screens and features = edit the repo, no new ipa.

struct WebModule: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let entry: String
    let files: [String]
    let showInTabs: Bool
}

@MainActor
final class WebModuleStore: ObservableObject {
    static let shared = WebModuleStore()
    static let defaultBase = "https://raw.githubusercontent.com/C0curicStudio/Lunoscyan/HEAD/web/"
    static let scheme = "lunoweb"

    @Published private(set) var modules: [WebModule] = []
    @Published private(set) var version = 0
    @Published private(set) var syncing = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastSync: Date?
    /// Bumped after new files arrive, so open pages reload.
    @Published private(set) var revision = 0

    private var lastAttempt = Date.distantPast

    let root: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("web", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    var baseURL: URL? {
        let s = AppSettings.shared.webBaseURL.trimmingCharacters(in: .whitespaces)
        return URL(string: s.hasSuffix("/") ? s : s + "/")
    }

    private init() { loadManifest() }

    private func loadManifest() {
        guard let d = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        version = m["version"] as? Int ?? 0
        modules = (m["modules"] as? [[String: Any]] ?? []).compactMap { x in
            guard let id = x["id"] as? String, let entry = x["entry"] as? String else { return nil }
            return WebModule(id: id, title: x["title"] as? String ?? id, icon: x["icon"] as? String ?? "square.grid.2x2",
                             entry: entry, files: x["files"] as? [String] ?? [entry], showInTabs: x["tab"] as? Bool ?? false)
        }
    }

    /// Downloads the manifest and every listed file; keeps the old copy if anything fails.
    func refresh(force: Bool = false) {
        guard AppSettings.shared.webModulesEnabled, !syncing, let base = baseURL else { return }
        guard force || Date().timeIntervalSince(lastAttempt) > 60 else { return }
        lastAttempt = Date()
        syncing = true
        Task {
            defer { syncing = false }
            do {
                let manifest = try await fetch(base.appendingPathComponent("manifest.json"))
                guard let m = try JSONSerialization.jsonObject(with: manifest) as? [String: Any] else { throw URLError(.cannotParseResponse) }
                var files = Set<String>()
                for x in m["modules"] as? [[String: Any]] ?? [] {
                    if let e = x["entry"] as? String { files.insert(e) }
                    for f in x["files"] as? [String] ?? [] { files.insert(f) }
                }
                for f in m["shared"] as? [String] ?? [] { files.insert(f) }
                // Download into a staging folder, then swap (never a half-updated module).
                let stage = root.deletingLastPathComponent().appendingPathComponent("web-staging", isDirectory: true)
                try? FileManager.default.removeItem(at: stage)
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                try await withThrowingTaskGroup(of: (String, Data).self) { g in
                    for f in files where Self.safePath(f) {
                        g.addTask { (f, try await self.fetch(base.appendingPathComponent(f))) }
                    }
                    for try await (f, d) in g {
                        let dest = stage.appendingPathComponent(f)
                        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try d.write(to: dest)
                    }
                }
                try manifest.write(to: stage.appendingPathComponent("manifest.json"))
                _ = try FileManager.default.replaceItemAt(root, withItemAt: stage)
                loadManifest()
                lastSync = Date()
                lastError = nil
                revision += 1
                Log.i("Web", "网页模块已更新 v\(version)，\(files.count) 个文件")
            } catch {
                lastError = "更新失败（继续用本地缓存）：\(error.localizedDescription)"
                Log.w("Web", lastError!)
            }
        }
    }

    nonisolated private func fetch(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "Web", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) 下载失败"])
        }
        return d
    }

    nonisolated static func safePath(_ p: String) -> Bool { !p.contains("..") && !p.hasPrefix("/") && !p.isEmpty }

    func module(_ id: String) -> WebModule? { modules.first { $0.id == id } }
}

// MARK: - lunoweb:// scheme (serves the cached files)

final class WebSchemeHandler: NSObject, WKURLSchemeHandler {
    let root: URL
    init(root: URL) { self.root = root }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var path = url.path
        if path.hasPrefix("/") { path.removeFirst() }
        if path.isEmpty || path.hasSuffix("/") { path += "index.html" }
        let file = root.appendingPathComponent(path)
        guard WebModuleStore.safePath(path), let data = try? Data(contentsOf: file) else {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!)
            task.didReceive(Data("not found: \(path)".utf8))
            task.didFinish()
            return
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let headers = ["Content-Type": mime.hasPrefix("text/") || mime.contains("javascript") || mime.contains("json") ? "\(mime); charset=utf-8" : mime,
                       "Content-Length": "\(data.count)", "Cache-Control": "no-cache", "Access-Control-Allow-Origin": "*"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// MARK: - SwiftUI host

struct WebModuleView: View {
    let module: WebModule
    @ObservedObject private var store = WebModuleStore.shared

    var body: some View {
        WebModuleContainer(module: module, revision: store.revision)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(module.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// List of modules (the "模块" tab).
struct WebModulesHome: View {
    @ObservedObject private var store = WebModuleStore.shared
    @EnvironmentObject private var settings: AppSettings
    @State private var showRecordings = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { DashboardView(embedded: true) } label: { Label("眼镜（原生页面）", systemImage: "eyeglasses") }
                    Button { showRecordings = true } label: { Label("录音与笔记", systemImage: "waveform") }
                }
                if store.modules.isEmpty {
                    ContentUnavailableView("还没有模块", systemImage: "square.grid.2x2",
                                           description: Text(store.syncing ? "正在下载…" : "在仓库的 web/ 文件夹里添加模块，或下拉刷新"))
                }
                ForEach(store.modules) { m in
                    NavigationLink { WebModuleView(module: m) } label: { Label(m.title, systemImage: m.icon) }
                }
                if let e = store.lastError { Text(e).font(.footnote).foregroundStyle(.orange) }
            }
            .navigationTitle("模块")
            .refreshable { store.refresh(force: true) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.syncing { ProgressView() }
                    else { Button { store.refresh(force: true) } label: { Image(systemName: "arrow.clockwise") } }
                }
            }
            .animation(.smooth, value: store.modules)
            .sheet(isPresented: $showRecordings) { RecordingsView() }
        }
    }
}

struct WebModuleContainer: UIViewRepresentable {
    let module: WebModule
    let revision: Int

    func makeCoordinator() -> WebBridge { WebBridge(moduleId: module.id) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(WebSchemeHandler(root: WebModuleStore.shared.root), forURLScheme: WebModuleStore.scheme)
        cfg.setURLSchemeHandler(WebSchemeHandler(root: MediaLibrary.shared.folder), forURLScheme: "lunomedia")
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "luno")
        ucc.addUserScript(WKUserScript(source: WebBridge.bootstrapJS(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController = ucc
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.allowsBackForwardNavigationGestures = true
        if #available(iOS 16.4, *) { web.isInspectable = AppSettings.shared.webInspectable }
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.webView = web
        context.coordinator.loadedRevision = revision
        web.load(URLRequest(url: URL(string: "\(WebModuleStore.scheme)://app/\(module.entry)")!))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.loadedRevision != revision {
            context.coordinator.loadedRevision = revision
            web.reload()
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: WebBridge) {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        coordinator.stop()
    }
}
