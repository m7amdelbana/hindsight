#if DEBUG
import AppKit
import HindsightCore
import WebKit

/// Debug-build-only hooks for scripted checks and README screenshots.
///
/// HINDSIGHT_ROOTS=/a:/b               read transcripts from these folders only (nothing is saved)
/// HINDSIGHT_WINDOW_SIZE=1440x900      resize the window
/// HINDSIGHT_APPEARANCE=light|dark     force the appearance
/// HINDSIGHT_PROJECT=name              select a project in the sidebar
/// HINDSIGHT_SESSION=text              open the first session whose title or id contains text
/// HINDSIGHT_OPEN_FILE=/path.jsonl     open one transcript file
/// HINDSIGHT_FILTER=text               type into the session filter
/// HINDSIGHT_SEARCH=text               search all sessions
/// HINDSIGHT_OPEN_HIT=1                open the first search hit
/// HINDSIGHT_INSPECTOR=0|1             hide or show the inspector
/// HINDSIGHT_OPEN_FOLDS=tool,thinking  expand these kinds of folded rows (or "all")
/// HINDSIGHT_FIND=text                 open the find bar with this text
/// HINDSIGHT_SCROLL=bottom|<item id>   scroll the conversation
/// HINDSIGHT_EVAL_JS=script            run JavaScript in the conversation and log the result
/// HINDSIGHT_EXPORT=/path.md           export the open session as Markdown
/// HINDSIGHT_TIMINGS=1                 log how long the session took to load (numbers only)
/// HINDSIGHT_SNAPSHOT=/path.png        save the window as a PNG after HINDSIGHT_SNAPSHOT_DELAY seconds
/// HINDSIGHT_QUIT=1                    quit at the end
@MainActor
enum DebugHooks {
    static func run(model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard env.keys.contains(where: { $0.hasPrefix("HINDSIGHT_") }) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            let window = NSApp.windows.first { $0.canBecomeMain }
            if let size = env["HINDSIGHT_WINDOW_SIZE"], let window {
                let parts = size.split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                    window.center()
                }
            }
            if let appearance = env["HINDSIGHT_APPEARANCE"], let mode = AppearanceMode(rawValue: appearance) {
                NSApp.appearance = mode.appearance
            }
            if let value = env["HINDSIGHT_INSPECTOR"] {
                model.showInspector = value == "1"
            }

            // Wait for the library.
            for _ in 0..<100 where !model.hasScanned {
                try? await Task.sleep(for: .milliseconds(100))
            }
            log("sessions=\(model.sessions.count) projects=\(model.projects.count)")

            if let name = env["HINDSIGHT_PROJECT"], let project = model.projects.first(where: { $0.name == name }) {
                model.sidebarSelection = .project(project.id)
            }
            if let text = env["HINDSIGHT_FILTER"] {
                model.sessionFilter = text
            }

            let opened = Date()
            if let path = env["HINDSIGHT_OPEN_FILE"] {
                model.openTranscriptFile(URL(fileURLWithPath: path))
            } else if let text = env["HINDSIGHT_SESSION"],
                      let summary = model.sessions.first(where: { $0.title.localizedCaseInsensitiveContains(text) || $0.sessionId == text }) {
                model.selectedSessionID = summary.id
            }
            if let text = env["HINDSIGHT_SEARCH"] {
                model.searchText = text
                for _ in 0..<100 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !model.isSearching { break }
                }
                log("search hits=\(model.searchResults.map(\.hits.count).reduce(0, +)) sessions=\(model.searchResults.count)")
                if env["HINDSIGHT_OPEN_HIT"] == "1", let hit = model.searchResults.first?.hits.first {
                    model.openHit(hit)
                }
            }

            if model.current != nil {
                for _ in 0..<1200 where model.isLoading {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if env["HINDSIGHT_TIMINGS"] == "1" {
                    let seconds = Date().timeIntervalSince(opened)
                    let count = try? await model.conversation.webView.callAsyncJavaScript(
                        "return HindsightRenderer.count();", contentWorld: .page)
                    log(String(format: "first items sent after %.2f s, loaded in %.2f s, %@ items in the page",
                               model.firstBatchSeconds ?? -1, seconds, String(describing: count ?? "?")))
                }
                try? await Task.sleep(for: .milliseconds(400))
            }

            if let kinds = env["HINDSIGHT_OPEN_FOLDS"] {
                model.conversation.setFolds(open: true, kinds: kinds == "all" ? nil : kinds)
            }
            if let target = env["HINDSIGHT_SCROLL"] {
                if target == "bottom" { model.jumpToLatest() } else { model.jumpToItem(target) }
            }
            if let text = env["HINDSIGHT_FIND"] {
                model.showFind()
                model.findText = text
                try? await Task.sleep(for: .milliseconds(300))
                model.findNext()
            }
            if let script = env["HINDSIGHT_EVAL_JS"] {
                try? await Task.sleep(for: .seconds(Double(env["HINDSIGHT_EVAL_DELAY"] ?? "") ?? 1))
                do {
                    let result = try await model.conversation.webView.callAsyncJavaScript(script, contentWorld: .page)
                    log("eval: \(String(describing: result))")
                } catch {
                    log("eval failed: \(error)")
                }
            }
            if let path = env["HINDSIGHT_EXPORT"] {
                model.exportMarkdown(to: URL(fileURLWithPath: path))
                try? await Task.sleep(for: .milliseconds(800))
            }
            log("final sessions=\(model.sessions.count) live=\(model.isLive)")
            if let output = env["HINDSIGHT_SNAPSHOT"], let window {
                let delay = Double(env["HINDSIGHT_SNAPSHOT_DELAY"] ?? "") ?? 1.5
                try? await Task.sleep(for: .seconds(delay))
                snapshot(window, to: URL(fileURLWithPath: output))
            }
            if env["HINDSIGHT_QUIT"] == "1" {
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
            }
        }
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("Hindsight debug: \(message)\n".utf8))
    }

    private typealias WindowImageFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    private static func snapshot(_ window: NSWindow, to url: URL) {
        // An app may always capture its own windows, so this needs no permission.
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let capture = unsafeBitCast(symbol, to: WindowImageFunction.self)
            // kCGWindowListOptionIncludingWindow, kCGWindowImageBestResolution
            if let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 3)?.takeRetainedValue() {
                let rep = NSBitmapImageRep(cgImage: image)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: url)
                    log("wrote snapshot \(url.lastPathComponent) \(image.width)x\(image.height)")
                }
                return
            }
        }
        log("CGWindowListCreateImage unavailable or refused")
    }
}
#endif
