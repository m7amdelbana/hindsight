import Foundation

/// Where an item's full content lives in the file, for "Show all" and images.
public struct ItemRefs: Sendable {
    public var line: LineRef?
    public var block = -1
    public var resultLine: LineRef?
    public var resultBlock = -1
}

/// Turns parsed lines, in file order, into conversation items and session
/// statistics. Incremental: a live session keeps feeding it new lines.
/// Not thread-safe; owned by one loader queue.
public final class TranscriptBuilder {
    public let prefix: String
    public let format: TranscriptFormat
    public private(set) var items: [Item] = []
    public private(set) var refs: [ItemRefs] = []
    public private(set) var stats = SessionStats()
    public private(set) var title: String?
    private var titlePriority = 0

    /// A subagent's own transcript marks every entry as a side chain; there
    /// it's the main line, so the flag is ignored.
    public var isSubagentTranscript = false

    /// Tells whether a tool call started a subagent with its own transcript.
    public var agentLookup: (String) -> Bool = { _ in false }

    private var toolIndex: [String: Int] = [:]
    private var usageByMessage: [String: TokenUsage] = [:]
    private var claudeUsage = TokenUsage()
    private var fileIndex: [String: Int] = [:]
    private var lastTextIndex: Int?
    private var lastTextMessage: String?
    private var changed = Set<Int>()
    private var sentCount = 0

    public init(prefix: String = "m", format: TranscriptFormat) {
        self.prefix = prefix
        self.format = format
        stats.format = format
    }

    public func index(ofItem id: String) -> Int? {
        guard id.hasPrefix(prefix), let index = Int(id.dropFirst(prefix.count)), items.indices.contains(index) else {
            return nil
        }
        return index
    }

    // MARK: Consuming

    public func consume(_ line: ParsedLine) {
        if let time = line.time, line.kind != .title {
            if stats.start.map({ time < $0 }) ?? true { stats.start = time }
            if stats.end.map({ time > $0 }) ?? true { stats.end = time }
        }
        if stats.cwd == nil, let cwd = line.cwd, !cwd.isEmpty { stats.cwd = cwd }
        if stats.sessionId == nil, let id = line.sessionId { stats.sessionId = id }
        if let version = line.version { stats.version = version }
        if let branch = line.gitBranch, !branch.isEmpty, stats.branches.last != branch, !stats.branches.contains(branch) {
            stats.branches.append(branch)
        }

        switch line.kind {
        case .skip:
            break
        case .title:
            if line.titlePriority >= titlePriority, let text = line.text {
                title = text
                titlePriority = line.titlePriority
            }
        case .meta:
            if let id = line.sessionId { stats.sessionId = id }
            addModel(line.model)
        case .usageTotal:
            if let usage = line.usage { stats.usage = usage }
        case .unknown:
            stats.unsupported += 1
            if !line.isMeta {
                var item = newItem(.unsupported, role: "meta", line: line)
                item.text = line.text ?? "entry"
                append(item, ref: ItemRefs(line: line.ref))
            }
        case .system:
            consumeSystem(line)
        case .user:
            consumeUser(line)
        case .assistant:
            consumeAssistant(line)
        }
    }

    private func newItem(_ kind: Item.Kind, role: String, line: ParsedLine) -> Item {
        var item = Item(id: "\(prefix)\(items.count)", kind: kind, role: role)
        item.time = line.time
        if line.isSidechain && !isSubagentTranscript { item.side = true }
        return item
    }

    private func append(_ item: Item, ref: ItemRefs = ItemRefs()) {
        items.append(item)
        refs.append(ref)
        if item.kind != .assistant {
            lastTextIndex = nil
            lastTextMessage = nil
        }
    }

    private func markChanged(_ index: Int) {
        if index < sentCount { changed.insert(index) }
    }

    private func consumeSystem(_ line: ParsedLine) {
        switch line.subtype {
        case "compact_boundary":
            var item = newItem(.compact, role: "meta", line: line)
            item.text = "Conversation compacted"
            if let tokens = line.number { item.summary = "\(tokens.formatted(.number)) tokens before" }
            append(item)
        case "api_error":
            var item = newItem(.error, role: "meta", line: line)
            item.text = "API error, retrying"
            append(item)
        case "stop_hook_summary":
            break
        default:
            guard let text = line.text, !text.isEmpty else { return }
            var item = newItem(.notice, role: "meta", line: line)
            item.title = line.subtype == "local_command" ? "Command output" : "Notice"
            item.text = stripTags(text)
            item.summary = ToolFormatting.oneLine(item.text ?? "", limit: 120)
            append(item, ref: ItemRefs(line: line.ref))
        }
    }

    private func consumeUser(_ line: ParsedLine) {
        var texts: [String] = []
        var images: [ImageInfo] = []
        var documents: [String] = []
        for block in line.blocks {
            switch block {
            case .toolResult(let result):
                attach(result, line: line)
            case .text(let text):
                texts.append(text)
            case .image(let image):
                images.append(image)
            case .document(let title):
                documents.append(title ?? "Document")
            case .thinking, .toolUse:
                break
            case .other(let type):
                texts.append("_[\(type)]_")
            }
        }
        var text = texts.joined(separator: "\n\n")
        if !documents.isEmpty {
            text += (text.isEmpty ? "" : "\n\n") + documents.map { "_Attached: \($0)_" }.joined(separator: "\n")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = leadingTag(trimmed)
        var item: Item
        if line.isCompactSummary {
            item = newItem(.summary, role: "meta", line: line)
            item.title = "Summary of the earlier conversation"
            item.text = text
        } else if tag == "command-name" {
            item = newItem(.command, role: "user", line: line)
            let name = innerText(of: "command-name", in: trimmed) ?? ""
            let args = innerText(of: "command-args", in: trimmed) ?? ""
            item.text = args.isEmpty ? name : "\(name) \(args)"
        } else if let tag, let title = Self.noticeTags[tag] {
            item = newItem(.notice, role: "meta", line: line)
            item.title = title
            let inner = stripTags(trimmed)
            item.text = inner
            let summary = innerText(of: "summary", in: trimmed) ?? inner
            item.summary = ToolFormatting.oneLine(summary, limit: 140)
        } else if line.isMeta {
            item = newItem(.notice, role: "meta", line: line)
            item.title = "Added by \(format.displayName)"
            item.text = text
            item.summary = ToolFormatting.oneLine(stripTags(trimmed), limit: 140)
        } else {
            item = newItem(.user, role: "user", line: line)
            item.text = text
            stats.prompts += 1
        }
        if !images.isEmpty { item.images = images }
        append(item, ref: ItemRefs(line: line.ref))
    }

    private static let noticeTags: [String: String] = [
        "system-reminder": "System reminder",
        "task-notification": "Task notification",
        "local-command-stdout": "Command output",
        "local-command-stderr": "Command output",
        "local-command-caveat": "Note",
        "ide_opened_file": "Opened in the editor",
        "ide_selection": "Selected in the editor",
        "environment_context": "Environment",
        "user_instructions": "Instructions",
        "fork-boilerplate": "Fork",
    ]

    private func attach(_ result: ToolResult, line: ParsedLine) {
        if result.isError { stats.toolErrors += 1 }
        let index: Int
        if let found = toolIndex[result.toolUseId] {
            index = found
        } else {
            var item = newItem(.tool, role: "assistant", line: line)
            item.name = "Result"
            item.summary = ToolFormatting.oneLine(result.text, limit: 120)
            append(item, ref: ItemRefs())
            index = items.count - 1
        }
        items[index].result = result.text
        items[index].resultMore = result.more ? true : nil
        items[index].isError = result.isError ? true : nil
        items[index].resultImages = result.images.isEmpty ? nil : result.images
        items[index].pending = nil
        refs[index].resultLine = line.ref
        refs[index].resultBlock = result.block
        markChanged(index)
    }

    private func consumeAssistant(_ line: ParsedLine) {
        let synthetic = line.model == "<synthetic>"
        if !synthetic { addModel(line.model) }

        if let usage = line.usage {
            if let id = line.messageId {
                if let previous = usageByMessage[id] {
                    claudeUsage = subtract(claudeUsage, previous)
                }
                usageByMessage[id] = usage
            }
            claudeUsage = claudeUsage + usage
            stats.usage = claudeUsage
        }

        if line.isApiError || synthetic {
            let text = line.blocks.compactMap { block -> String? in
                if case .text(let text) = block { return text }
                return nil
            }.joined(separator: "\n")
            var item = newItem(.error, role: "meta", line: line)
            item.text = text.isEmpty ? "The request failed" : text
            append(item)
            return
        }

        for block in line.blocks {
            switch block {
            case .text(let text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if let index = lastTextIndex, let id = line.messageId, id == lastTextMessage {
                    items[index].text = (items[index].text ?? "") + "\n\n" + text
                    markChanged(index)
                    continue
                }
                var item = newItem(.assistant, role: "assistant", line: line)
                item.text = text
                item.model = synthetic ? nil : line.model
                append(item, ref: ItemRefs(line: line.ref))
                stats.replies += 1
                lastTextIndex = items.count - 1
                lastTextMessage = line.messageId
            case .thinking(let text):
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var item = newItem(.thinking, role: "assistant", line: line)
                item.text = text
                append(item, ref: ItemRefs(line: line.ref))
            case .toolUse(let tool):
                consumeTool(tool, line: line)
            case .toolResult(let result):
                attach(result, line: line)
            case .image(let image):
                var item = newItem(.assistant, role: "assistant", line: line)
                item.text = ""
                item.images = [image]
                append(item, ref: ItemRefs(line: line.ref))
            case .document, .other:
                var item = newItem(.unsupported, role: "assistant", line: line)
                if case .other(let type) = block { item.text = type } else { item.text = "document" }
                stats.unsupported += 1
                append(item, ref: ItemRefs(line: line.ref))
            }
        }
    }

    private func consumeTool(_ tool: ToolUse, line: ParsedLine) {
        var item = newItem(.tool, role: "assistant", line: line)
        item.name = ToolFormatting.displayName(tool.name)
        item.summary = tool.summaryIsPath ? displayPath(tool.summary) : shortenPaths(tool.summary)
        item.input = tool.input
        item.inputLang = tool.inputLang
        item.inputMore = tool.inputMore ? true : nil
        item.pending = true
        if tool.name == "Agent" || tool.name == "Task" {
            item.agent = AgentInfo(type: tool.agentType, description: tool.agentDescription, hasTranscript: agentLookup(tool.id))
            stats.subagents += 1
        }
        let index = items.count
        append(item, ref: ItemRefs(line: line.ref, block: tool.block))
        if !tool.id.isEmpty { toolIndex[tool.id] = index }
        stats.toolCalls += 1
        if let path = tool.filePath, !path.isEmpty {
            if let existing = fileIndex[path] {
                stats.files[existing].count += 1
            } else {
                fileIndex[path] = stats.files.count
                stats.files.append(FileTouch(path: path, count: 1, firstItem: item.id))
            }
        }
        if let command = tool.command, !command.isEmpty {
            stats.commands.append(CommandRun(command: command, item: item.id))
        }
    }

    private func addModel(_ model: String?) {
        guard let model, !model.isEmpty, model != "<synthetic>", !stats.models.contains(model) else { return }
        stats.models.append(model)
    }

    private func subtract(_ lhs: TokenUsage, _ rhs: TokenUsage) -> TokenUsage {
        var result = lhs
        result.input -= rhs.input
        result.output -= rhs.output
        result.cacheRead -= rhs.cacheRead
        result.cacheWrite -= rhs.cacheWrite
        result.reasoning -= rhs.reasoning
        return result
    }

    /// A path inside the project is shown relative to it.
    public func displayPath(_ path: String) -> String {
        guard let cwd = stats.cwd, !cwd.isEmpty, path.hasPrefix(cwd + "/") else { return path }
        return String(path.dropFirst(cwd.count + 1))
    }

    /// Paths inside the project, anywhere in a summary, are shown relative to it.
    private func shortenPaths(_ text: String) -> String {
        guard let cwd = stats.cwd, !cwd.isEmpty, text.contains(cwd) else { return text }
        return text.replacingOccurrences(of: cwd + "/", with: "").replacingOccurrences(of: cwd, with: ".")
    }

    // MARK: Draining

    /// Items added since the last call, and earlier items that changed.
    public func drain() -> (appended: ArraySlice<Item>, updated: [Item]) {
        let appended = items[sentCount...]
        let updated = changed.sorted().map { items[$0] }
        changed.removeAll()
        sentCount = items.count
        return (appended, updated)
    }

    // MARK: Text helpers

    private func leadingTag(_ text: String) -> String? {
        guard text.hasPrefix("<") else { return nil }
        let body = text.dropFirst()
        guard let end = body.firstIndex(where: { $0 == ">" || $0 == " " }) else { return nil }
        let name = String(body[..<end])
        guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "_" }) else { return nil }
        return name
    }

    private func innerText(of tag: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
              let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes the wrapper tags the tools put around injected text.
    private func stripTags(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tag = leadingTag(trimmed),
              let open = trimmed.range(of: "<\(tag)"),
              let end = trimmed[open.upperBound...].firstIndex(of: ">") else { return trimmed }
        var inner = String(trimmed[trimmed.index(after: end)...])
        if let close = inner.range(of: "</\(tag)>", options: .backwards) {
            inner = String(inner[..<close.lowerBound]) + String(inner[close.upperBound...])
        }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
