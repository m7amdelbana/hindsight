import Foundation

/// Finds transcripts under a folder and builds their sidebar summaries from a
/// cheap scan: a few lines at the start and the end, and a count of the
/// messages without parsing them.
public enum Library {
    /// Default places the tools keep their transcripts.
    public static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".claude/projects", isDirectory: true),
            home.appendingPathComponent(".codex/sessions", isDirectory: true),
        ]
    }

    private static let skippedFolders: Set<String> = ["subagents", "tool-results", "memory", "node_modules"]

    /// Every `.jsonl` file under `root`, a few levels deep, except subagent transcripts.
    public static func transcriptFiles(in root: URL, maxDepth: Int = 5) -> [URL] {
        var results: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey]
        func walk(_ folder: URL, depth: Int) {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { return }
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true {
                    if depth < maxDepth, !skippedFolders.contains(entry.lastPathComponent) {
                        walk(entry, depth: depth + 1)
                    }
                } else if values?.isRegularFile == true, entry.pathExtension.lowercased() == "jsonl" {
                    results.append(entry)
                }
            }
        }
        walk(root, depth: 0)
        return results
    }

    /// Summaries for `files`, scanned in parallel. A file whose size and date
    /// match its entry in `cache` is not read again.
    public static func summaries(for files: [URL], cache: [String: SessionSummary]) -> [SessionSummary] {
        var results = [SessionSummary?](repeating: nil, count: files.count)
        results.withUnsafeMutableBufferPointer { output in
            DispatchQueue.concurrentPerform(iterations: files.count) { index in
                let url = files[index]
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate ?? .distantPast
                if let cached = cache[url.path], cached.fileSize == size, cached.modified == modified {
                    output[index] = cached
                } else {
                    output[index] = summarize(url, size: size, modified: modified)
                }
            }
        }
        return results.compactMap { $0 }
    }

    private static let typeKey = Array("\"type\":\"".utf8)
    private static let userValue = Array("user\"".utf8)
    private static let assistantValue = Array("assistant\"".utf8)

    /// True for a Claude Code `user` or `assistant` entry, found in one pass
    /// over the line's `"type":"…"` keys. Inside JSON strings quotes are
    /// escaped, so the raw key only ever matches real keys.
    static func isClaudeMessage(_ line: UnsafeRawBufferPointer) -> Bool {
        guard let base = line.baseAddress else { return false }
        let count = line.count
        var position = 0
        return typeKey.withUnsafeBytes { key -> Bool in
            while position < count {
                guard let found = memmem(base + position, count - position, key.baseAddress!, key.count) else { return false }
                let valueStart = base.distance(to: UnsafeRawPointer(found)) + key.count
                if hasBytes(line, at: valueStart, userValue) || hasBytes(line, at: valueStart, assistantValue) { return true }
                // A line that starts with its type is a bookkeeping entry.
                if valueStart == key.count + 1 { return false }
                position = valueStart
            }
            return false
        }
    }

    private static func hasBytes(_ line: UnsafeRawBufferPointer, at start: Int, _ bytes: [UInt8]) -> Bool {
        guard start + bytes.count <= line.count else { return false }
        for (offset, byte) in bytes.enumerated() where line[start + offset] != byte { return false }
        return true
    }
    private static let codexMessagePattern = Array("\"type\":\"message\"".utf8)
    private static let titlePatterns: [[UInt8]] = ["custom-title", "ai-title", "summary"].map { Array("{\"type\":\"\($0)\"".utf8) }

    /// Reads one transcript cheaply. Returns nil for a file with no messages.
    public static func summarize(_ url: URL, size: Int64? = nil, modified: Date? = nil) -> SessionSummary? {
        guard let data = try? JSONLines.readAll(url) else { return nil }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSize = size ?? Int64(values?.fileSize ?? data.count)
        let fileDate = modified ?? values?.contentModificationDate ?? .distantPast

        var firstLine: Data?
        JSONLines.forEachLine(in: data.prefix(64_000), includeUnterminatedTail: true) { line, _ in
            if firstLine == nil { firstLine = JSONLines.data(line) }
        }
        let format = TranscriptFormat.detect(url, firstLine: firstLine)

        var count = 0
        var headParsed = 0
        var firstPrompt: String?
        var cwd: String?
        var branch: String?
        var sessionId: String?
        var start: Double?
        var model: String?
        var title: String?
        var titlePriority = 0
        var tail: [LineRef] = []

        JSONLines.forEachLine(in: data, includeUnterminatedTail: true) { line, ref in
            let isMessage = format == .codex
                ? JSONLines.contains(line, codexMessagePattern)
                : isClaudeMessage(line)
            if isMessage { count += 1 }

            if format == .claudeCode {
                for pattern in titlePatterns where JSONLines.hasPrefixWithin(line, pattern, limit: pattern.count) {
                    if let object = JSONLines.parse(JSONLines.data(line)) {
                        let parsed = LineParser.parseClaude(object)
                        if parsed.kind == .title, let text = parsed.text, parsed.titlePriority >= titlePriority {
                            title = text
                            titlePriority = parsed.titlePriority
                        }
                    }
                }
            }

            // The head: where the session started, and its first real prompt.
            let needHead = firstPrompt == nil || cwd == nil || start == nil
            if needHead, headParsed < 600, isMessage || format == .codex || start == nil {
                headParsed += 1
                if line.count < 4_000_000, let object = JSONLines.parse(JSONLines.data(line)) {
                    let parsed = format == .codex ? LineParser.parseCodex(object) : LineParser.parseClaude(object)
                    if start == nil, let time = parsed.time, parsed.kind != .title { start = time }
                    if cwd == nil, let value = parsed.cwd, !value.isEmpty { cwd = value }
                    if branch == nil, let value = parsed.gitBranch, !value.isEmpty { branch = value }
                    if sessionId == nil { sessionId = parsed.sessionId }
                    if model == nil, parsed.kind == .meta { model = parsed.model }
                    if firstPrompt == nil, let prompt = promptText(parsed) { firstPrompt = prompt }
                }
            }

            if isMessage || format == .codex {
                tail.append(ref)
                if tail.count > 48 { tail.removeFirst(tail.count - 48) }
            }
        }
        guard count > 0 else { return nil }

        // The tail: when it was last active, and with which model.
        var end: Double?
        var lastBranch: String?
        var tailModel: String?
        for ref in tail.reversed() {
            let range = Int(ref.offset)..<Int(ref.offset) + ref.length
            guard ref.length < 4_000_000, range.upperBound <= data.count,
                  let object = JSONLines.parse(data.subdata(in: range)) else { continue }
            let parsed = format == .codex ? LineParser.parseCodex(object) : LineParser.parseClaude(object)
            if end == nil, let time = parsed.time { end = time }
            if lastBranch == nil, let value = parsed.gitBranch, !value.isEmpty { lastBranch = value }
            if tailModel == nil, parsed.kind == .assistant, let value = parsed.model, value != "<synthetic>" {
                tailModel = value
            }
            if end != nil, tailModel != nil || format == .codex { break }
        }
        model = tailModel ?? model

        if titlePriority < 3, format == .claudeCode {
            let sidecar = url.deletingPathExtension().appendingPathComponent("custom-title.json")
            if let sidecarData = try? Data(contentsOf: sidecar), sidecarData.count < 100_000,
               let object = JSONLines.parse(sidecarData), let custom = object["customTitle"] as? String,
               !custom.trimmingCharacters(in: .whitespaces).isEmpty {
                title = custom
                titlePriority = 3
            }
        }

        let id = sessionId ?? Self.sessionId(fromFileName: url)
        return SessionSummary(
            url: url,
            format: format,
            sessionId: id,
            title: clean(title) ?? firstPrompt ?? "Untitled session",
            hasCustomTitle: titlePriority >= 2,
            cwd: cwd,
            gitBranch: lastBranch ?? branch,
            start: start,
            end: end ?? start,
            messageCount: count,
            model: model,
            fileSize: fileSize,
            modified: fileDate
        )
    }

    /// The first thing the person typed: not a tool result, a reminder or a command wrapper.
    static func promptText(_ line: ParsedLine) -> String? {
        guard line.kind == .user, !line.isMeta, !line.isCompactSummary, !line.isSidechain else { return nil }
        for block in line.blocks {
            if case .text(let text) = block {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("<") else { continue }
                return clean(trimmed)
            }
        }
        return nil
    }

    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = ToolFormatting.oneLine(text, limit: 140)
        return line.isEmpty ? nil : line
    }

    /// `rollout-2026-11-30T09-41-07-<uuid>.jsonl` → the uuid; `<uuid>.jsonl` → the uuid.
    static func sessionId(fromFileName url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasPrefix("rollout-"), name.count >= 36 {
            return String(name.suffix(36))
        }
        return name
    }
}
