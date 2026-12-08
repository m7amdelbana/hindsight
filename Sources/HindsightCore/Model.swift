import Foundation

/// Which tool wrote a transcript.
public enum TranscriptFormat: String, Sendable, Codable, Hashable {
    case claudeCode
    case codex

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    /// Codex names its files `rollout-<date>-<id>.jsonl` and starts them with `session_meta`.
    public static func detect(_ url: URL, firstLine: Data? = nil) -> TranscriptFormat {
        if url.lastPathComponent.hasPrefix("rollout-") { return .codex }
        if let firstLine, let text = String(data: firstLine.prefix(200), encoding: .utf8),
           text.contains("\"type\":\"session_meta\"") {
            return .codex
        }
        return .claudeCode
    }
}

/// Token counts. For Claude Code they are summed from each reply's `usage`;
/// for Codex they come from its running `token_count` totals.
public struct TokenUsage: Sendable, Hashable, Codable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0

    public init() {}

    public var total: Int { input + output + cacheRead + cacheWrite }
    public var isEmpty: Bool { total == 0 && reasoning == 0 }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        var sum = lhs
        sum.input += rhs.input
        sum.output += rhs.output
        sum.cacheRead += rhs.cacheRead
        sum.cacheWrite += rhs.cacheWrite
        sum.reasoning += rhs.reasoning
        return sum
    }
}

/// One row of the conversation, as sent to the renderer.
public struct Item: Sendable, Encodable {
    public enum Kind: String, Sendable, Encodable {
        case user          // a prompt the person typed
        case assistant     // the agent's reply text
        case thinking      // the agent's reasoning (folded)
        case tool          // a tool call and its result (folded)
        case command       // a slash command
        case notice        // something the tool added: reminders, notifications, command output
        case summary       // the summary written when the conversation was compacted
        case compact       // the "conversation compacted" divider
        case error         // an API error
        case unsupported   // an entry Hindsight doesn't understand
    }

    public var id: String
    public var kind: Kind
    /// "user", "assistant" or "meta": the renderer starts a new block when it changes.
    public var role: String
    public var time: Double?
    public var text: String?
    public var title: String?
    public var name: String?
    public var summary: String?
    public var input: String?
    public var inputLang: String?
    public var inputMore: Bool?
    public var result: String?
    public var resultMore: Bool?
    public var isError: Bool?
    public var pending: Bool?
    public var images: [ImageInfo]?
    public var resultImages: [ImageInfo]?
    public var model: String?
    public var side: Bool?
    public var agent: AgentInfo?

    public init(id: String, kind: Kind, role: String) {
        self.id = id
        self.kind = kind
        self.role = role
    }
}

public struct ImageInfo: Sendable, Encodable, Hashable {
    public var mediaType: String
    public var bytes: Int
    /// Where the image sits in its line: content block index, then the index
    /// inside a tool result's content (or -1).
    public var block: Int
    public var sub: Int
}

public struct AgentInfo: Sendable, Encodable, Hashable {
    public var type: String?
    public var description: String?
    /// The subagent's own transcript exists and can be opened.
    public var hasTranscript: Bool
}

public struct FileTouch: Sendable, Hashable, Identifiable {
    public var path: String
    public var count: Int
    public var firstItem: String
    public var id: String { path }
}

public struct CommandRun: Sendable, Hashable, Identifiable {
    public var command: String
    public var item: String
    public var id: String { item }
}

/// What the inspector shows about a session.
public struct SessionStats: Sendable {
    public var sessionId: String?
    public var format: TranscriptFormat = .claudeCode
    public var start: Double?
    public var end: Double?
    public var cwd: String?
    public var branches: [String] = []
    public var models: [String] = []
    public var usage = TokenUsage()
    public var files: [FileTouch] = []
    public var commands: [CommandRun] = []
    public var prompts = 0
    public var replies = 0
    public var toolCalls = 0
    public var toolErrors = 0
    public var subagents = 0
    public var unsupported = 0
    public var version: String?

    public init() {}

    public var duration: Double? {
        guard let start, let end, end >= start else { return nil }
        return end - start
    }
}

/// A session as listed in the sidebar, from a cheap scan of its file.
public struct SessionSummary: Sendable, Hashable, Identifiable {
    public var url: URL
    public var format: TranscriptFormat
    public var sessionId: String
    public var title: String
    public var hasCustomTitle: Bool
    public var cwd: String?
    public var gitBranch: String?
    public var start: Double?
    public var end: Double?
    public var messageCount: Int
    public var model: String?
    public var fileSize: Int64
    public var modified: Date

    public var id: String { url.path }

    /// The time the session was last active: its last entry, else the file's date.
    public var lastActivity: Date {
        end.map { Date(timeIntervalSince1970: $0) } ?? modified
    }

    /// Folder name of the project the session ran in.
    public var projectName: String {
        if let cwd, !cwd.isEmpty { return (cwd as NSString).lastPathComponent }
        return url.deletingLastPathComponent().lastPathComponent
    }

    public var projectKey: String {
        if let cwd, !cwd.isEmpty { return cwd }
        return url.deletingLastPathComponent().path
    }
}
