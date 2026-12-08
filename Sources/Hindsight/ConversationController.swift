import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Where the bundled renderer (HTML, JavaScript, CSS) lives.
enum RendererResources {
    static let directory: URL = {
        let fileManager = FileManager.default
        func hasIndex(_ url: URL) -> Bool {
            fileManager.fileExists(atPath: url.appendingPathComponent("index.html").path)
        }
        // Inside Hindsight.app
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Renderer"), hasIndex(bundled) {
            return bundled
        }
        // `swift run` from a checkout: walk up from the executable to the repository.
        var folder = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<6 {
            guard let current = folder else { break }
            let candidate = current.appendingPathComponent("Resources/Renderer")
            if hasIndex(candidate) { return candidate }
            folder = current.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Renderer")
    }()
}

/// Serves `hindsight://app/…` from the renderer folder, and nothing else.
/// Transcripts never reach the page as files: only as text the app sends.
final class RendererSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "hindsight"

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url, url.host == "app" else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let root = RendererResources.directory.standardizedFileURL
        let file = root.appendingPathComponent(url.path).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let headers = [
            "Content-Type": Self.mimeType(for: file),
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: headers["Content-Type"], expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        default:
            return UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

/// Owns the conversation's web view: loads the renderer once, sends it items
/// and receives its requests (copy, show all, images, subagents, links).
@MainActor
final class ConversationController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    weak var model: AppModel?

    private var isReady = false
    /// Calls made before the page is ready, run in order once it is.
    private var queued: [(String, [String: Any])] = []

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(RendererSchemeHandler(), forURLScheme: RendererSchemeHandler.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = false

        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "hindsight")
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        webView.isInspectable = true
        #endif
        loadRenderer()
    }

    private func loadRenderer() {
        isReady = false
        if let url = URL(string: "\(RendererSchemeHandler.scheme)://app/index.html") {
            webView.load(URLRequest(url: url))
        }
    }

    // MARK: Commands

    private func call(_ script: String, _ arguments: [String: Any] = [:]) {
        guard isReady else {
            queued.append((script, arguments))
            return
        }
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
            if case .failure(let error) = result {
                NSLog("Hindsight: renderer call failed: \(error.localizedDescription)")
            }
        }
    }

    func reset() {
        queued.removeAll()
        call("HindsightRenderer.reset();")
    }

    func append(_ json: String, container: String? = nil) {
        call("return HindsightRenderer.append(json, container);", ["json": json, "container": container ?? NSNull()])
    }

    func update(_ json: String) {
        call("HindsightRenderer.update(json);", ["json": json])
    }

    func setLive(_ live: Bool) {
        call("HindsightRenderer.setLive(live);", ["live": live])
    }

    func fill(id: String, field: String, text: String) {
        call("HindsightRenderer.fill(id, field, text);", ["id": id, "field": field, "text": text])
    }

    func showImage(id: String, field: String, index: Int, dataURL: String) {
        call("HindsightRenderer.showImage(id, field, index, url);", ["id": id, "field": field, "index": index, "url": dataURL])
    }

    func scrollToItem(_ id: String) {
        call("HindsightRenderer.scrollToItem(id);", ["id": id])
    }

    func scrollToBottom() {
        call("HindsightRenderer.scrollToBottom();")
    }

    func setFolds(open: Bool, kinds: String?) {
        call("HindsightRenderer.setFolds(open, kinds);", ["open": open, "kinds": kinds ?? NSNull()])
    }

    func find(_ text: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        guard !text.isEmpty else {
            completion(true)
            return
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        webView.find(text, configuration: configuration) { result in
            completion(result.matchFound)
        }
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let id = body["id"] as? String
        switch type {
        case "ready":
            isReady = true
            let pending = queued
            queued.removeAll()
            for (script, arguments) in pending { call(script, arguments) }
        case "copy":
            if let id { model?.copyMessage(id) }
        case "expand":
            if let id, let field = body["field"] as? String { model?.expand(id, field: field) }
        case "image":
            if let id, let field = body["field"] as? String {
                model?.loadImage(id, field: field, index: (body["index"] as? NSNumber)?.intValue ?? 0)
            }
        case "agent":
            if let id, let container = body["container"] as? String { model?.loadAgent(itemId: id, container: container) }
        case "external":
            if let string = body["url"] as? String, let url = URL(string: string),
               let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        let isRenderer = url?.scheme == RendererSchemeHandler.scheme && url?.host == "app" && url?.path == "/index.html"
        // The page never navigates away; links are handled by the renderer script.
        decisionHandler(isRenderer && navigationAction.navigationType != .linkActivated ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadRenderer()
        model?.reloadConversation()
    }
}

/// Breaks the retain cycle between WKUserContentController and its handler.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Puts the controller's web view in the SwiftUI hierarchy.
struct ConversationWebView: NSViewRepresentable {
    let controller: ConversationController

    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
