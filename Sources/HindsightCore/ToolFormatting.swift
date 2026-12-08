import Foundation

/// Turns a tool call's input into a one-line summary and a readable body.
enum ToolFormatting {
    static let inputLimit = 6_000
    static let resultLimit = 4_000
    static let lineLimit = 120

    struct Formatted {
        var summary: String
        var summaryIsPath: Bool
        var body: String
        var lang: String
        var more: Bool
        var filePath: String?
        var command: String?
    }

    static func format(name: String, input: [String: Any], full: Bool = false) -> Formatted {
        let base = baseName(name)
        let inputLimit = full ? Int.max : Self.inputLimit
        func truncate(_ text: String, limit: Int) -> (String, Bool) {
            full ? (text, false) : Self.truncate(text, limit: limit)
        }
        let path = input["file_path"] as? String ?? input["notebook_path"] as? String
        switch base {
        case "Bash":
            let command = input["command"] as? String ?? ""
            let (body, more) = truncate(command, limit: inputLimit)
            return Formatted(
                summary: oneLine(command), summaryIsPath: false,
                body: body, lang: "bash", more: more, filePath: nil, command: command
            )
        case "Edit":
            let diff = diffText(old: input["old_string"] as? String ?? "", new: input["new_string"] as? String ?? "")
            let (body, more) = truncate(diff, limit: inputLimit)
            return Formatted(summary: path ?? "", summaryIsPath: path != nil, body: body, lang: "diff", more: more, filePath: path, command: nil)
        case "MultiEdit":
            var text = ""
            if let edits = input["edits"] as? [[String: Any]] {
                for (index, edit) in edits.enumerated() {
                    if index > 0 { text += "\n" }
                    text += diffText(old: edit["old_string"] as? String ?? "", new: edit["new_string"] as? String ?? "")
                }
            } else {
                text = prettyJSON(input)
            }
            let (body, more) = truncate(text, limit: inputLimit)
            return Formatted(summary: path ?? "", summaryIsPath: path != nil, body: body, lang: "diff", more: more, filePath: path, command: nil)
        case "Agent", "Task":
            let prompt = input["prompt"] as? String ?? prettyJSON(input)
            let (body, more) = truncate(prompt, limit: inputLimit)
            let summary = defaultSummary(base: base, input: input)
            return Formatted(summary: summary.text, summaryIsPath: false, body: body, lang: "", more: more, filePath: nil, command: nil)
        case "Write":
            let content = input["content"] as? String ?? ""
            let (body, more) = truncate(content, limit: inputLimit)
            return Formatted(summary: path ?? "", summaryIsPath: path != nil, body: body, lang: language(for: path), more: more, filePath: path, command: nil)
        default:
            let summary = defaultSummary(base: base, input: input)
            let (body, more) = truncate(prettyJSON(input), limit: inputLimit)
            let isFileTool = base == "NotebookEdit"
            return Formatted(
                summary: summary.text, summaryIsPath: summary.isPath,
                body: body, lang: "json", more: more,
                filePath: isFileTool ? path : nil, command: nil
            )
        }
    }

    /// `mcp__server__tool` becomes `tool`; others stay as they are.
    static func baseName(_ name: String) -> String {
        name
    }

    /// The name shown on the row: `server · tool` for MCP tools.
    static func displayName(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        let parts = name.dropFirst(5).components(separatedBy: "__")
        guard parts.count >= 2 else { return name }
        return parts[0] + " · " + parts.dropFirst().joined(separator: "__")
    }

    static func isFileChange(_ name: String) -> Bool {
        ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(name)
    }

    private static func defaultSummary(base: String, input: [String: Any]) -> (text: String, isPath: Bool) {
        switch base {
        case "Read", "NotebookEdit":
            if let path = input["file_path"] as? String ?? input["notebook_path"] as? String { return (path, true) }
        case "Grep":
            if let pattern = input["pattern"] as? String {
                if let path = input["path"] as? String { return ("\(pattern)  in \(path)", false) }
                return (pattern, false)
            }
        case "Glob":
            if let pattern = input["pattern"] as? String { return (pattern, false) }
        case "WebFetch":
            if let url = input["url"] as? String { return (url, false) }
        case "WebSearch":
            if let query = input["query"] as? String { return (query, false) }
        case "Agent", "Task":
            let description = input["description"] as? String
            let type = input["subagent_type"] as? String
            if let description { return (type.map { "\(description) (\($0))" } ?? description, false) }
        case "TodoWrite":
            if let todos = input["todos"] as? [Any] { return ("\(todos.count) to-dos", false) }
        default:
            break
        }
        for key in ["file_path", "path", "command", "pattern", "query", "url", "description", "prompt", "name", "title", "message"] {
            if let value = input[key] as? String, !value.isEmpty {
                return (oneLine(value), key == "file_path" || key == "path")
            }
        }
        for (_, value) in input.sorted(by: { $0.key < $1.key }) {
            if let string = value as? String, !string.isEmpty { return (oneLine(string), false) }
        }
        return ("", false)
    }

    static func diffText(old: String, new: String) -> String {
        var lines: [String] = []
        if !old.isEmpty {
            for line in old.split(separator: "\n", omittingEmptySubsequences: false) { lines.append("- " + line) }
        }
        if !new.isEmpty {
            for line in new.split(separator: "\n", omittingEmptySubsequences: false) { lines.append("+ " + line) }
        }
        return lines.joined(separator: "\n")
    }

    static func prettyJSON(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return string
    }

    /// Keeps the first `limit` characters and `lineLimit` lines.
    static func truncate(_ text: String, limit: Int) -> (String, Bool) {
        var lines = 0
        var index = text.startIndex
        var characters = 0
        while index < text.endIndex {
            if text[index] == "\n" {
                lines += 1
                if lines >= lineLimit {
                    return (String(text[..<index]), true)
                }
            }
            characters += 1
            if characters >= limit {
                return (String(text[..<index]), true)
            }
            index = text.index(after: index)
        }
        return (text, false)
    }

    static func oneLine(_ text: String, limit: Int = 200) -> String {
        var result = ""
        for character in text {
            if character == "\n" || character == "\r" {
                if !result.isEmpty { break } else { continue }
            }
            result.append(character)
            if result.count >= limit { result += "…"; break }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    static func language(for path: String?) -> String {
        guard let path else { return "" }
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "js", "mjs", "cjs", "jsx": return "javascript"
        case "ts", "tsx": return "typescript"
        case "py": return "python"
        case "rb": return "ruby"
        case "md", "markdown", "mdx": return "markdown"
        case "yml", "yaml": return "yaml"
        case "sh", "zsh", "bash": return "bash"
        case "kt", "kts": return "kotlin"
        case "rs": return "rust"
        case "h", "m", "mm": return "objectivec"
        case "cs": return "csharp"
        case "html", "htm", "xml", "plist", "svg": return "xml"
        case "": return ""
        default: return ext
        }
    }
}
