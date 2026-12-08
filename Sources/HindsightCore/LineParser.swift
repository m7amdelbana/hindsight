import Foundation

/// One transcript line, reduced to what Hindsight shows. Built in parallel
/// from raw lines, then fed in order to a `TranscriptBuilder`.
public struct ParsedLine: Sendable {
    public enum Kind: Sendable {
        case user
        case assistant
        case system
        case title
        case meta        // Codex session_meta
        case usageTotal  // Codex running token totals
        case unknown     // an entry Hindsight can't show; `text` holds its type
        case skip
    }

    public var kind: Kind = .skip
    public var ref = LineRef(offset: 0, length: 0)
    public var time: Double?
    public var isSidechain = false
    public var isMeta = false
    public var isCompactSummary = false
    public var isApiError = false
    public var model: String?
    public var messageId: String?
    public var usage: TokenUsage?
    public var cwd: String?
    public var gitBranch: String?
    public var sessionId: String?
    public var version: String?
    public var subtype: String?
    public var level: String?
    public var text: String?
    public var titlePriority = 0
    public var number: Int?
    public var blocks: [ParsedBlock] = []
}

public enum ParsedBlock: Sendable {
    case text(String)
    case thinking(String)
    case toolUse(ToolUse)
    case toolResult(ToolResult)
    case image(ImageInfo)
    case document(String?)
    case other(String)
}

public struct ToolUse: Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var summaryIsPath: Bool
    public var input: String
    public var inputLang: String
    public var inputMore: Bool
    public var filePath: String?
    public var command: String?
    public var agentType: String?
    public var agentDescription: String?
    public var block: Int
}

public struct ToolResult: Sendable {
    public var toolUseId: String
    public var text: String
    public var more: Bool
    public var isError: Bool
    public var images: [ImageInfo]
    public var block: Int
}

public enum LineParser {
    /// Claude Code bookkeeping entries that never show in a conversation. They're
    /// skipped before parsing, which matters: some of them are very large.
    private static let skippedClaudeTypes: [[UInt8]] = [
        "api-request", "data-flow", "queue-operation", "last-prompt", "atis-latch",
        "session-owner", "mode", "file-history", "isolation-latch", "tools-used",
        "bridge-session", "cost-state", "derived-from", "fork-context-ref", "frame-link",
        "agent-name",
    ].map { Array("{\"type\":\"\($0)".utf8) }

    private static let typePrefix = Array("{\"type\":\"".utf8)

    /// Parses one raw line.
    public static func parse(_ line: UnsafeRawBufferPointer, ref: LineRef, format: TranscriptFormat) -> ParsedLine {
        if format == .claudeCode, JSONLines.hasPrefixWithin(line, typePrefix, limit: typePrefix.count) {
            for pattern in skippedClaudeTypes where JSONLines.hasPrefixWithin(line, pattern, limit: pattern.count) {
                return ParsedLine()
            }
        }
        guard let object = JSONLines.parse(JSONLines.data(line)) else {
            var parsed = ParsedLine()
            parsed.kind = .unknown
            parsed.text = "unreadable line"
            parsed.ref = ref
            return parsed
        }
        var parsed = format == .codex ? parseCodex(object) : parseClaude(object)
        parsed.ref = ref
        return parsed
    }

    // MARK: Claude Code

    public static func parseClaude(_ object: [String: Any]) -> ParsedLine {
        var line = ParsedLine()
        let type = object["type"] as? String ?? ""
        line.time = Timestamp.parse(object["timestamp"] as? String)
        line.isSidechain = object["isSidechain"] as? Bool ?? false
        line.cwd = object["cwd"] as? String
        line.gitBranch = object["gitBranch"] as? String
        line.sessionId = object["sessionId"] as? String
        line.version = object["version"] as? String

        switch type {
        case "user", "assistant":
            line.kind = type == "user" ? .user : .assistant
            line.isMeta = object["isMeta"] as? Bool ?? false
            line.isCompactSummary = object["isCompactSummary"] as? Bool ?? false
            line.isApiError = object["isApiErrorMessage"] as? Bool ?? false
            guard let message = object["message"] as? [String: Any] else {
                line.kind = .unknown
                line.text = type
                return line
            }
            line.model = message["model"] as? String
            line.messageId = message["id"] as? String
            if let usage = message["usage"] as? [String: Any] {
                var tokens = TokenUsage()
                tokens.input = int(usage["input_tokens"])
                tokens.output = int(usage["output_tokens"])
                tokens.cacheRead = int(usage["cache_read_input_tokens"])
                tokens.cacheWrite = int(usage["cache_creation_input_tokens"])
                line.usage = tokens
            }
            if let text = message["content"] as? String {
                line.blocks = [.text(text)]
            } else if let content = message["content"] as? [Any] {
                line.blocks = content.enumerated().map { index, value in
                    block(value as? [String: Any] ?? [:], index: index)
                }
            }
        case "system":
            line.kind = .system
            line.subtype = object["subtype"] as? String
            line.level = object["level"] as? String
            line.text = object["content"] as? String
            if let metadata = object["compactMetadata"] as? [String: Any] {
                line.number = int(metadata["preTokens"])
            }
        case "custom-title":
            line.kind = .title
            line.text = object["customTitle"] as? String
            line.titlePriority = 3
        case "ai-title":
            line.kind = .title
            line.text = object["aiTitle"] as? String
            line.titlePriority = 2
        case "summary":
            if let summary = object["summary"] as? String {
                line.kind = .title
                line.text = summary
                line.titlePriority = 1
            }
        case "attachment":
            line.kind = .skip
        default:
            if object["message"] != nil {
                line.kind = .unknown
                line.text = type.isEmpty ? "entry" : type
            }
        }
        if line.kind == .title, line.text?.isEmpty ?? true { line.kind = .skip }
        return line
    }

    private static func block(_ block: [String: Any], index: Int) -> ParsedBlock {
        let type = block["type"] as? String ?? ""
        switch type {
        case "text":
            return .text(block["text"] as? String ?? "")
        case "thinking":
            return .thinking(block["thinking"] as? String ?? "")
        case "tool_use":
            let name = block["name"] as? String ?? "Tool"
            let input = block["input"] as? [String: Any] ?? [:]
            let formatted = ToolFormatting.format(name: name, input: input)
            return .toolUse(ToolUse(
                id: block["id"] as? String ?? "",
                name: name,
                summary: formatted.summary,
                summaryIsPath: formatted.summaryIsPath,
                input: formatted.body,
                inputLang: formatted.lang,
                inputMore: formatted.more,
                filePath: ToolFormatting.isFileChange(name) ? formatted.filePath : nil,
                command: formatted.command,
                agentType: (name == "Agent" || name == "Task") ? input["subagent_type"] as? String : nil,
                agentDescription: (name == "Agent" || name == "Task") ? input["description"] as? String : nil,
                block: index
            ))
        case "tool_result":
            var parts: [String] = []
            var images: [ImageInfo] = []
            if let string = block["content"] as? String {
                parts.append(string)
            } else if let list = block["content"] as? [Any] {
                for (sub, element) in list.enumerated() {
                    guard let item = element as? [String: Any] else { continue }
                    switch item["type"] as? String {
                    case "text":
                        parts.append(item["text"] as? String ?? "")
                    case "image":
                        if let image = imageInfo(item, block: index, sub: sub) { images.append(image) }
                    case "tool_reference":
                        parts.append("Loaded tool: \(item["tool_name"] as? String ?? "?")")
                    case let other?:
                        parts.append("[\(other)]")
                    case nil:
                        break
                    }
                }
            }
            let (text, more) = ToolFormatting.truncate(parts.joined(separator: "\n"), limit: ToolFormatting.resultLimit)
            return .toolResult(ToolResult(
                toolUseId: block["tool_use_id"] as? String ?? "",
                text: text,
                more: more,
                isError: block["is_error"] as? Bool ?? false,
                images: images,
                block: index
            ))
        case "image":
            if let image = imageInfo(block, block: index, sub: -1) { return .image(image) }
            return .other("image")
        case "document":
            return .document(block["title"] as? String)
        default:
            return .other(type.isEmpty ? "block" : type)
        }
    }

    private static func imageInfo(_ item: [String: Any], block: Int, sub: Int) -> ImageInfo? {
        guard let source = item["source"] as? [String: Any], source["type"] as? String == "base64" else { return nil }
        let mediaType = source["media_type"] as? String ?? "image/png"
        let length = (source["data"] as? String)?.utf8.count ?? 0
        return ImageInfo(mediaType: mediaType, bytes: length * 3 / 4, block: block, sub: sub)
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    // MARK: Codex

    public static func parseCodex(_ object: [String: Any]) -> ParsedLine {
        var line = ParsedLine()
        let type = object["type"] as? String ?? ""
        let payload = object["payload"] as? [String: Any] ?? [:]
        line.time = Timestamp.parse(object["timestamp"] as? String)

        switch type {
        case "session_meta":
            line.kind = .meta
            line.sessionId = payload["id"] as? String ?? payload["session_id"] as? String
            line.cwd = payload["cwd"] as? String
            line.version = payload["cli_version"] as? String
            line.gitBranch = (payload["git"] as? [String: Any])?["branch"] as? String
            line.model = payload["model"] as? String
            if let started = Timestamp.parse(payload["timestamp"] as? String) { line.time = started }
        case "response_item":
            let payloadType = payload["type"] as? String ?? ""
            guard payloadType == "message" else {
                line.kind = .unknown
                line.text = payloadType.isEmpty ? "response item" : payloadType
                return line
            }
            let role = payload["role"] as? String ?? ""
            guard role == "user" || role == "assistant" else {
                line.kind = .unknown
                line.text = "\(role) message"
                return line
            }
            line.kind = role == "user" ? .user : .assistant
            let content = payload["content"] as? [Any] ?? []
            line.blocks = content.enumerated().map { index, value in
                let item = value as? [String: Any] ?? [:]
                switch item["type"] as? String {
                case "input_text", "output_text":
                    return .text(item["text"] as? String ?? "")
                case let other:
                    return .other(other ?? "content")
                }
            }
        case "event_msg":
            if payload["type"] as? String == "token_count",
               let info = payload["info"] as? [String: Any],
               let total = info["total_token_usage"] as? [String: Any] {
                line.kind = .usageTotal
                var usage = TokenUsage()
                // Codex counts cached tokens inside input_tokens; split them out
                // so the parts add up to its total_tokens.
                usage.cacheRead = int(total["cached_input_tokens"])
                usage.input = max(int(total["input_tokens"]) - usage.cacheRead, 0)
                usage.output = int(total["output_tokens"])
                usage.reasoning = int(total["reasoning_output_tokens"])
                line.usage = usage
            }
        default:
            line.kind = .unknown
            line.text = type.isEmpty ? "entry" : type
            line.isMeta = true // not a conversation entry: counted, not shown
        }
        return line
    }
}
