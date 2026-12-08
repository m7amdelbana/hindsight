import Foundation

/// Writes a session as a Markdown document: prompts and replies in full, tool
/// calls as folded `<details>` blocks, reasoning and notices left out.
public enum MarkdownExport {
    public static func render(items: [Item], stats: SessionStats, title: String?) -> String {
        var out: [String] = []
        out.append("# \(escapeHeading(title ?? "Session"))")
        out.append("")
        var facts: [String] = []
        facts.append("- **Tool:** \(stats.format.displayName)")
        if let id = stats.sessionId { facts.append("- **Session:** `\(id)`") }
        if let cwd = stats.cwd { facts.append("- **Project:** `\(cwd)`") }
        if !stats.branches.isEmpty { facts.append("- **Branch:** " + stats.branches.map { "`\($0)`" }.joined(separator: ", ")) }
        if let start = stats.start { facts.append("- **Started:** \(iso(start))") }
        if let end = stats.end { facts.append("- **Last activity:** \(iso(end))") }
        if !stats.models.isEmpty { facts.append("- **Model:** " + stats.models.joined(separator: ", ")) }
        out.append(contentsOf: facts)
        out.append("")

        var lastRole = ""
        for item in items where item.side != true {
            switch item.kind {
            case .user, .command:
                out.append("## User" + timeSuffix(item.time))
                out.append("")
                out.append(item.kind == .command ? "`\(item.text ?? "")`" : (item.text ?? ""))
                out.append("")
                lastRole = "user"
            case .assistant:
                if lastRole != "assistant" {
                    out.append("## Assistant" + timeSuffix(item.time))
                    out.append("")
                }
                if let text = item.text, !text.isEmpty {
                    out.append(text)
                    out.append("")
                }
                lastRole = "assistant"
            case .tool:
                if lastRole != "assistant" {
                    out.append("## Assistant" + timeSuffix(item.time))
                    out.append("")
                    lastRole = "assistant"
                }
                let name = item.name ?? "Tool"
                let summary = (item.summary ?? "").isEmpty ? "" : ": " + htmlEscape(item.summary ?? "")
                out.append("<details>")
                out.append("<summary><b>\(htmlEscape(name))</b>\(summary)\(item.isError == true ? " (error)" : "")</summary>")
                out.append("")
                if let input = item.input, !input.isEmpty {
                    out.append(fence(input, lang: item.inputLang ?? "", more: item.inputMore == true))
                    out.append("")
                }
                if let result = item.result, !result.isEmpty {
                    out.append("Result:")
                    out.append("")
                    out.append(fence(result, lang: "", more: item.resultMore == true))
                    out.append("")
                }
                out.append("</details>")
                out.append("")
            case .summary:
                out.append("> **Summary of the earlier conversation** (written when it was compacted)")
                out.append("")
            case .compact:
                out.append("---")
                out.append("")
                out.append("_Conversation compacted_")
                out.append("")
            case .error:
                out.append("> _\(item.text ?? "Error")_")
                out.append("")
            case .thinking, .notice, .unsupported:
                continue
            }
        }
        out.append("---")
        out.append("")
        out.append("_Exported with Hindsight._")
        return out.joined(separator: "\n") + "\n"
    }

    private static func fence(_ text: String, lang: String, more: Bool) -> String {
        var longest = 2
        var run = 0
        for character in text {
            if character == "`" { run += 1; longest = max(longest, run) } else { run = 0 }
        }
        let ticks = String(repeating: "`", count: longest + 1)
        return "\(ticks)\(lang)\n\(text)\(more ? "\n… (cut short)" : "")\n\(ticks)"
    }

    private static func htmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeHeading(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
    }

    private static func timeSuffix(_ time: Double?) -> String {
        guard let time else { return "" }
        return " · " + iso(time)
    }

    private static func iso(_ time: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: time))
    }
}
