import AppKit
import HindsightCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// A project: the sessions that ran in one folder.
struct ProjectGroup: Identifiable, Hashable {
    var id: String
    var name: String
    var path: String?
    var sessions: [SessionSummary]
    var lastActivity: Date
}

enum SidebarSelection: Hashable {
    case all
    case project(String)
}

/// Search hits of one session.
struct SearchGroup: Identifiable {
    var session: SessionSummary
    var hits: [SearchHit]
    var id: String { session.id }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // MARK: Sources

    private(set) var roots: [URL] = Library.defaultRoots
    private(set) var usesDefaultRoots = true
    private(set) var recentFolders: [URL] = []

    // MARK: Library

    private(set) var sessions: [SessionSummary] = []
    private(set) var projects: [ProjectGroup] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false

    var sidebarSelection: SidebarSelection? = .all {
        didSet { if sidebarSelection == nil { sidebarSelection = oldValue } }
    }

    var sessionFilter = ""

    var selectedSessionID: String? {
        didSet {
            guard selectedSessionID != oldValue, let id = selectedSessionID,
                  let summary = sessions.first(where: { $0.id == id }), summary.id != current?.id else { return }
            open(summary)
        }
    }

    // MARK: Search

    var searchText = "" {
        didSet { if searchText != oldValue { scheduleSearch() } }
    }

    private(set) var searchResults: [SearchGroup] = []
    private(set) var isSearching = false

    // MARK: Open session

    private(set) var current: SessionSummary?
    private(set) var stats: SessionStats?
    private(set) var sessionTitle: String?
    private(set) var isLoading = false
    private(set) var loadProgress: Double = 0
    private(set) var isLive = false
    private(set) var subagentUsage: (count: Int, usage: TokenUsage)?
    private(set) var lastLoadSeconds: Double?
    @ObservationIgnored private(set) var firstBatchSeconds: Double?

    var showInspector: Bool = UserDefaults.standard.object(forKey: Keys.showInspector) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInspector, forKey: Keys.showInspector) }
    }

    // MARK: Find

    var isFindVisible = false
    var findText = ""
    var findNotFound = false
    var findFocusRequest = 0

    private(set) var notice: String?

    var appearance: AppearanceMode = AppearanceMode(rawValue: UserDefaults.standard.string(forKey: Keys.appearance) ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance)
            applyAppearance()
        }
    }

    var zoom: Double = {
        let saved = UserDefaults.standard.double(forKey: Keys.zoom)
        return saved > 0 ? saved : 1
    }() {
        didSet {
            UserDefaults.standard.set(zoom, forKey: Keys.zoom)
            conversation.webView.pageZoom = zoom
        }
    }

    @ObservationIgnored let conversation = ConversationController()
    @ObservationIgnored private var session: TranscriptSession?
    @ObservationIgnored private var agentSessions: [String: TranscriptSession] = [:]
    @ObservationIgnored private var agentContainers: [String: String] = [:]
    @ObservationIgnored private var agentCounter = 0
    @ObservationIgnored private var summaryCache: [String: SessionSummary] = [:]
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var rescanTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchCancellation: FullTextSearch.Cancellation?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var liveTimer: Timer?
    @ObservationIgnored private var pendingScrollOffset: Int64?
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var persistsSources = true
    @ObservationIgnored var onLoaded: [() -> Void] = []

    private enum Keys {
        static let roots = "roots"
        static let recentFolders = "recentFolders"
        static let showInspector = "showInspector"
        static let appearance = "appearance"
        static let zoom = "zoom"
    }

    private init() {
        recentFolders = (UserDefaults.standard.stringArray(forKey: Keys.recentFolders) ?? [])
            .map { URL(fileURLWithPath: $0) }
        if let saved = UserDefaults.standard.stringArray(forKey: Keys.roots), !saved.isEmpty {
            roots = saved.map { URL(fileURLWithPath: $0) }
            usesDefaultRoots = false
        }
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["HINDSIGHT_ROOTS"] {
            roots = override.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            usesDefaultRoots = false
            persistsSources = false
        }
        #endif
        conversation.model = self
        conversation.webView.pageZoom = zoom
    }

    // MARK: Launch

    func launch() {
        applyAppearance()
        startWatching()
        scanLibrary(isFirstScan: true)
        liveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLiveState() }
        }
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.appearance
    }

    // MARK: Sources

    func showChooseFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder of Transcripts"
        panel.message = "Choose a folder with Claude Code or Codex transcripts (.jsonl files)."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            useFolder(url)
        }
    }

    /// Reads transcripts from `folder` instead of the default locations.
    func useFolder(_ folder: URL) {
        let folder = folder.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSSound.beep()
            return
        }
        roots = [folder]
        usesDefaultRoots = false
        addRecent(folder)
        if persistsSources { UserDefaults.standard.set([folder.path], forKey: Keys.roots) }
        NSDocumentController.shared.noteNewRecentDocumentURL(folder)
        resetLibrary()
    }

    func useDefaultLocations() {
        roots = Library.defaultRoots
        usesDefaultRoots = true
        if persistsSources { UserDefaults.standard.removeObject(forKey: Keys.roots) }
        resetLibrary()
    }

    private func resetLibrary() {
        closeSession()
        sessions = []
        projects = []
        searchText = ""
        sidebarSelection = .all
        startWatching()
        scanLibrary(isFirstScan: true)
    }

    private func addRecent(_ folder: URL) {
        recentFolders.removeAll { $0 == folder }
        recentFolders.insert(folder, at: 0)
        if recentFolders.count > 10 { recentFolders.removeLast(recentFolders.count - 10) }
        if persistsSources { UserDefaults.standard.set(recentFolders.map(\.path), forKey: Keys.recentFolders) }
    }

    func clearRecentFolders() {
        recentFolders = []
        UserDefaults.standard.removeObject(forKey: Keys.recentFolders)
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    var rootsDescription: String {
        roots.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")
    }

    /// True for a path inside one of the transcript folders. Hindsight never writes there.
    func isInsideRoots(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let protected = roots + [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
        ]
        return protected.contains { root in
            let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
            return path == rootPath || path.hasPrefix(rootPath + "/")
        }
    }

    // MARK: Scanning

    private func startWatching() {
        watcher = FolderWatcher(urls: roots) { [weak self] events in
            MainActor.assumeIsolated { self?.handle(events) }
        }
    }

    func rescan() {
        scanLibrary(isFirstScan: false)
    }

    private func scanLibrary(isFirstScan: Bool) {
        scanGeneration += 1
        let generation = scanGeneration
        let roots = self.roots
        let cache = summaryCache
        isScanning = true
        Task {
            let summaries = await Task.detached(priority: .userInitiated) {
                let files = roots.flatMap { Library.transcriptFiles(in: $0) }
                return Library.summaries(for: files, cache: cache)
            }.value
            guard generation == self.scanGeneration else { return }
            self.isScanning = false
            self.hasScanned = true
            self.apply(summaries)
        }
    }

    private func apply(_ summaries: [SessionSummary]) {
        summaryCache = Dictionary(summaries.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        sessions = summaries.sorted { $0.lastActivity > $1.lastActivity }
        var groups: [String: ProjectGroup] = [:]
        for summary in sessions {
            let key = summary.projectKey
            if groups[key] == nil {
                groups[key] = ProjectGroup(
                    id: key, name: summary.projectName, path: summary.cwd,
                    sessions: [], lastActivity: summary.lastActivity
                )
            }
            groups[key]?.sessions.append(summary)
        }
        projects = groups.values.sorted { $0.lastActivity > $1.lastActivity }
        if case .project(let key) = sidebarSelection, groups[key] == nil {
            sidebarSelection = .all
        }
        if let current, let updated = summaryCache[current.url.path] {
            self.current = updated
        }
        updateLiveState()
    }

    private func handle(_ events: [FolderWatcher.Event]) {
        var libraryChanged = false
        for event in events {
            if let current, event.path == current.url.path {
                schedulePoll()
            }
            for agent in agentSessions.values where agent.url.path == event.path {
                agent.poll()
            }
            if event.path.hasSuffix(".jsonl"), !event.path.contains("/subagents/") {
                libraryChanged = true
            } else if event.changesListing {
                libraryChanged = true
            }
        }
        if libraryChanged {
            rescanTask?.cancel()
            rescanTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self.scanLibrary(isFirstScan: false)
            }
        }
    }

    private func schedulePoll() {
        guard pollTask == nil else { return }
        pollTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            self.pollTask = nil
            self.session?.poll()
            self.isLive = true
        }
    }

    private func updateLiveState() {
        guard let current else {
            isLive = false
            return
        }
        let modified = JSONLines.modificationDate(of: current.url)
        isLive = modified.map { Date().timeIntervalSince($0) < 90 } ?? false
    }

    // MARK: Lists

    var visibleSessions: [SessionSummary] {
        let base: [SessionSummary]
        switch sidebarSelection {
        case .project(let key):
            base = projects.first(where: { $0.id == key })?.sessions ?? []
        default:
            base = sessions
        }
        let query = sessionFilter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return base }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return base.filter {
            $0.title.range(of: query, options: options) != nil
                || $0.projectName.range(of: query, options: options) != nil
                || ($0.model?.range(of: query, options: options) != nil)
                || $0.sessionId.range(of: query, options: options) != nil
        }
    }

    var selectedProject: ProjectGroup? {
        if case .project(let key) = sidebarSelection { return projects.first { $0.id == key } }
        return nil
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        searchCancellation?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        let sessions = self.sessions
        let cancellation = FullTextSearch.Cancellation()
        searchCancellation = cancellation
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let hits = await Task.detached(priority: .userInitiated) {
                FullTextSearch.search(query, in: sessions, cancellation: cancellation)
            }.value
            guard !Task.isCancelled, !cancellation.isCancelled else { return }
            self.searchResults = sessions.compactMap { summary in
                guard let found = hits[summary.url] else { return nil }
                return SearchGroup(session: summary, hits: found)
            }
            self.isSearching = false
        }
    }

    func openHit(_ hit: SearchHit) {
        guard let summary = sessions.first(where: { $0.url == hit.url }) else { return }
        if current?.id == summary.id, !isLoading {
            scrollToLine(hit.lineOffset)
            return
        }
        pendingScrollOffset = hit.lineOffset
        if current?.id == summary.id {
            // Still loading: scrolls once it's done.
            return
        }
        selectedSessionID = summary.id
    }

    private func scrollToLine(_ offset: Int64) {
        guard let session else { return }
        Task {
            if let id = await session.itemId(forLineOffset: offset) {
                self.conversation.scrollToItem(id)
            }
        }
    }

    // MARK: Opening sessions

    func open(_ summary: SessionSummary) {
        closeSession(keepSelection: true)
        current = summary
        sessionTitle = summary.title
        isLoading = true
        loadProgress = 0
        openedAt = Date()
        lastLoadSeconds = nil
        firstBatchSeconds = nil
        if selectedSessionID != summary.id { selectedSessionID = summary.id }
        updateLiveState()
        conversation.reset()
        let session = TranscriptSession(url: summary.url, format: summary.format)
        session.onBatch = { [weak self] batch in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(batch, from: session) }
            }
        }
        self.session = session
        session.start()
    }

    /// Opens a single transcript file that isn't in the library.
    func openTranscriptFile(_ url: URL) {
        guard let summary = Library.summarize(url) else {
            showNotice("No messages found in \(url.lastPathComponent)")
            return
        }
        open(summary)
    }

    func reloadConversation() {
        guard let current else { return }
        open(current)
    }

    private func closeSession(keepSelection: Bool = false) {
        session?.cancel()
        session = nil
        for agent in agentSessions.values { agent.cancel() }
        agentSessions = [:]
        agentContainers = [:]
        current = nil
        stats = nil
        sessionTitle = nil
        isLoading = false
        isLive = false
        subagentUsage = nil
        isFindVisible = false
        findNotFound = false
        if !keepSelection { selectedSessionID = nil }
    }

    private func receive(_ batch: TranscriptSession.Batch, from source: TranscriptSession) {
        guard source === session else { return }
        if batch.reset {
            conversation.reset()
            isLoading = true
            return
        }
        if let json = batch.appended {
            if firstBatchSeconds == nil, let openedAt { firstBatchSeconds = Date().timeIntervalSince(openedAt) }
            conversation.append(json)
        }
        if let json = batch.updated { conversation.update(json) }
        stats = batch.stats
        if let title = batch.title { sessionTitle = Library.cleanTitle(title) }
        if batch.totalBytes > 0 {
            loadProgress = min(Double(batch.loadedBytes) / Double(batch.totalBytes), 1)
        }
        if batch.done && isLoading {
            isLoading = false
            conversation.setLive(true)
            if let openedAt { lastLoadSeconds = Date().timeIntervalSince(openedAt) }
            if let offset = pendingScrollOffset {
                pendingScrollOffset = nil
                scrollToLine(offset)
            }
            loadSubagentUsage(for: source)
            let callbacks = onLoaded
            onLoaded = []
            callbacks.forEach { $0() }
        }
    }

    private func loadSubagentUsage(for source: TranscriptSession) {
        guard source.format == .claudeCode else { return }
        Task {
            let files = await source.allAgentTranscripts()
            guard !files.isEmpty else { return }
            let usage = await Task.detached(priority: .utility) {
                files.map { UsageScan.usage(of: $0) }.reduce(TokenUsage(), +)
            }.value
            guard source === self.session else { return }
            self.subagentUsage = (files.count, usage)
        }
    }

    // MARK: Requests from the conversation

    private func owner(ofItem id: String) -> TranscriptSession? {
        if id.hasPrefix("a"), let separator = id.firstIndex(of: "_") {
            return agentSessions[String(id[...separator])]
        }
        return session
    }

    func copyMessage(_ id: String) {
        guard let owner = owner(ofItem: id) else { return }
        Task {
            guard let text = await owner.messageText(forItem: id) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    func expand(_ id: String, field: String) {
        guard let owner = owner(ofItem: id) else { return }
        Task {
            let text = await owner.fullText(forItem: id, field: field) ?? "(The full text couldn't be read.)"
            self.conversation.fill(id: id, field: field, text: text)
        }
    }

    func loadImage(_ id: String, field: String, index: Int) {
        guard let owner = owner(ofItem: id) else { return }
        Task {
            guard let url = await owner.imageData(forItem: id, field: field, index: index) else {
                self.showNotice("This image couldn't be read")
                return
            }
            self.conversation.showImage(id: id, field: field, index: index, dataURL: url)
        }
    }

    func loadAgent(itemId: String, container: String) {
        guard let owner = owner(ofItem: itemId) else { return }
        Task {
            guard let url = await owner.agentTranscript(forItem: itemId) else {
                self.showNotice("The subagent's transcript wasn't found")
                return
            }
            self.agentCounter += 1
            let prefix = "a\(self.agentCounter)_"
            let agent = TranscriptSession(url: url, format: .claudeCode, prefix: prefix)
            self.agentSessions[prefix] = agent
            self.agentContainers[prefix] = container
            agent.onBatch = { [weak self] batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.agentSessions[prefix] === agent else { return }
                        if let json = batch.appended { self.conversation.append(json, container: container) }
                        if let json = batch.updated { self.conversation.update(json) }
                    }
                }
            }
            agent.start()
        }
    }

    // MARK: Find in page

    func showFind() {
        guard current != nil else { return }
        isFindVisible = true
        findFocusRequest += 1
    }

    func hideFind() {
        isFindVisible = false
        findNotFound = false
    }

    func findNext(backwards: Bool = false) {
        guard !findText.isEmpty else {
            findNotFound = false
            return
        }
        if !isFindVisible { isFindVisible = true }
        conversation.find(findText, backwards: backwards) { [weak self] found in
            self?.findNotFound = !found
        }
    }

    // MARK: Actions

    func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self.notice = nil
        }
    }

    var resumeCommand: String? {
        guard let current, current.format == .claudeCode else { return nil }
        let id = stats?.sessionId ?? current.sessionId
        let command = "claude --resume \(id)"
        guard let cwd = stats?.cwd ?? current.cwd else { return command }
        return "cd \(shellQuote(cwd)) && \(command)"
    }

    func copyResumeCommand() {
        guard let command = resumeCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        showNotice("Copied the resume command")
    }

    private func shellQuote(_ text: String) -> String {
        let safe = text.allSatisfy { $0.isLetter || $0.isNumber || "/._-+~".contains($0) }
        if safe { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func revealInFinder() {
        guard let current else { return }
        NSWorkspace.shared.activateFileViewerSelecting([current.url])
    }

    func copyPath() {
        guard let current else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(current.url.path, forType: .string)
        showNotice("Copied the transcript's path")
    }

    func jumpToItem(_ id: String) {
        conversation.scrollToItem(id)
    }

    func jumpToLatest() {
        conversation.scrollToBottom()
    }

    func exportMarkdown() {
        guard let session else { return }
        let panel = NSSavePanel()
        panel.title = "Export as Markdown"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = safeFileName(sessionTitle ?? "Session") + ".md"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportMarkdown(from: session, to: url)
    }

    func exportMarkdown(to url: URL) {
        guard let session else { return }
        exportMarkdown(from: session, to: url)
    }

    private func exportMarkdown(from session: TranscriptSession, to url: URL) {
        guard !isInsideRoots(url) else {
            let alert = NSAlert()
            alert.messageText = "Choose another folder"
            alert.informativeText = "Hindsight never writes into the folders your transcripts live in. Save the export somewhere else, such as Downloads."
            alert.runModal()
            return
        }
        let fallbackTitle = sessionTitle
        Task {
            let snapshot = await session.snapshot()
            let markdown = await Task.detached(priority: .userInitiated) {
                MarkdownExport.render(items: snapshot.items, stats: snapshot.stats, title: snapshot.title ?? fallbackTitle)
            }.value
            do {
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                self.showNotice("Exported \(url.lastPathComponent)")
            } catch {
                self.showNotice("Couldn't export: \(error.localizedDescription)")
            }
        }
    }

    private func safeFileName(_ text: String) -> String {
        let cleaned = text.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }
        return String(String(cleaned).prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Titles

    var windowTitle: String {
        sessionTitle ?? "Hindsight"
    }

    var windowSubtitle: String {
        guard let current else {
            if case .project = sidebarSelection, let project = selectedProject { return project.name }
            return ""
        }
        return current.projectName
    }
}

extension Library {
    static func cleanTitle(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.trimmingCharacters(in: .whitespaces)
    }
}
