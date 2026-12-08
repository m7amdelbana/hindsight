import Foundation

/// Sums the tokens a Claude Code transcript used, reading only its replies.
/// Used for subagent transcripts, which the inspector totals separately.
public enum UsageScan {
    public static func usage(of url: URL) -> TokenUsage {
        guard let data = try? JSONLines.readAll(url) else { return TokenUsage() }
        var byMessage: [String: TokenUsage] = [:]
        var total = TokenUsage()
        JSONLines.forEachLine(in: data, includeUnterminatedTail: true) { line, ref in
            guard Library.isClaudeMessage(line) else { return }
            let parsed = LineParser.parse(line, ref: ref, format: .claudeCode)
            guard parsed.kind == .assistant, let usage = parsed.usage else { return }
            if let id = parsed.messageId {
                byMessage[id] = usage
            } else {
                total = total + usage
            }
        }
        return byMessage.values.reduce(total, +)
    }
}
