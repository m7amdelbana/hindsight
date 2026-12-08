import AppKit
import SwiftUI

@main
struct HindsightApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Hindsight", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1320, height: 820)
        .commands {
            SidebarCommands()
            InspectorCommands()
            HindsightCommands(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var didFinishLaunching = false
    private var launchURL: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.applyAppearance()
            if let url = launchURL ?? Self.pathArgument() {
                open(url)
            }
            model.launch()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated { MainWindow.showIfNeeded() }
            }
            #if DEBUG
            DebugHooks.run(model: model)
            #endif
        }
    }

    /// A folder or transcript given on the command line.
    private static func pathArgument() -> URL? {
        var skipNext = false
        for argument in CommandLine.arguments.dropFirst() {
            if skipNext { skipNext = false; continue }
            if argument.hasPrefix("-") { skipNext = !argument.hasPrefix("--"); continue }
            let url = URL(fileURLWithPath: (argument as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    @MainActor
    private func open(_ url: URL) {
        if url.pathExtension.lowercased() == "jsonl" {
            AppModel.shared.openTranscriptFile(url)
        } else {
            AppModel.shared.useFolder(url)
        }
    }

    /// Folders or transcripts dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        guard didFinishLaunching else {
            launchURL = url
            return
        }
        MainActor.assumeIsolated {
            open(url)
            MainWindow.showIfNeeded()
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Lets AppKit code open the main window.
@MainActor
enum MainWindow {
    static var open: OpenWindowAction?

    static func showIfNeeded() {
        let hasWindow = NSApp.windows.contains { $0.canBecomeMain && $0.isVisible }
        if !hasWindow { open?(id: "main") }
    }
}

struct HindsightCommands: Commands {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = (MainWindow.open = openWindow)
        CommandGroup(replacing: .newItem) {
            Button("Choose Folder…") { model.showChooseFolderPanel() }
                .keyboardShortcut("o")

            Menu("Open Recent") {
                ForEach(model.recentFolders, id: \.self) { folder in
                    Button(folder.lastPathComponent) { model.useFolder(folder) }
                }
                if !model.recentFolders.isEmpty { Divider() }
                Button("Clear Menu") { model.clearRecentFolders() }
                    .disabled(model.recentFolders.isEmpty)
            }

            Button("Use the Default Locations") { model.useDefaultLocations() }
                .disabled(model.usesDefaultRoots)

            Divider()

            Button("Export as Markdown…") { model.exportMarkdown() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.current == nil)
            Button("Copy Resume Command") { model.copyResumeCommand() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.resumeCommand == nil)
            Button("Copy Transcript Path") { model.copyPath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model.current == nil)
            Button("Reveal in Finder") { model.revealInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.current == nil)
        }

        CommandGroup(replacing: .textEditing) {
            Button("Find…") { model.showFind() }
                .keyboardShortcut("f")
                .disabled(model.current == nil)
            Button("Find Next") { model.findNext() }
                .keyboardShortcut("g")
                .disabled(model.findText.isEmpty)
            Button("Find Previous") { model.findNext(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model.findText.isEmpty)
        }

        CommandGroup(after: .sidebar) {
            Button(model.showInspector ? "Hide Session Details" : "Show Session Details") {
                model.showInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Reload Sessions") { model.rescan() }
                .keyboardShortcut("r")
            Button("Jump to Latest") { model.jumpToLatest() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(model.current == nil)
            Button("Expand All Tool Calls") { model.conversation.setFolds(open: true, kinds: "tool") }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(model.current == nil)
            Button("Collapse All") { model.conversation.setFolds(open: false, kinds: nil) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(model.current == nil)

            Divider()

            Button("Actual Size") { model.zoom = 1 }
                .keyboardShortcut("0")
            Button("Zoom In") { model.zoom = min(model.zoom + 0.1, 3) }
                .keyboardShortcut("=")
            Button("Zoom Out") { model.zoom = max(model.zoom - 0.1, 0.5) }
                .keyboardShortcut("-")

            Divider()

            Picker("Appearance", selection: $model.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            Divider()
        }

        CommandGroup(replacing: .help) {
            Button("Hindsight on GitHub") {
                if let url = URL(string: "https://github.com/m7amdelbana/hindsight") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
