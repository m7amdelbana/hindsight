import Foundation

public struct SearchHit: Sendable, Hashable, Identifiable {
    public var url: URL
    public var lineOffset: Int64
    public var role: String
    public var snippet: String
    public var id: String { "\(url.path)#\(lineOffset)" }
}

/// Searches the text of prompts and replies across many transcripts, reading
/// the raw bytes and parsing only the lines that match.
public enum FullTextSearch {
    public final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        public init() {}
        public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    private static let toolResultPattern = Array("\"tool_use_id\"".utf8)
    private static let userPattern = Array("\"type\":\"user\"".utf8)
    private static let assistantPattern = Array("\"type\":\"assistant\"".utf8)
    private static let codexMessagePattern = Array("\"type\":\"message\"".utf8)

    /// Hits per file, at most `perFile` each.
    public static func search(
        _ query: String,
        in sessions: [SessionSummary],
        perFile: Int = 4,
        cancellation: Cancellation
    ) -> [URL: [SearchHit]] {
        let needle = Array(query.lowercased().utf8)
        guard !needle.isEmpty else { return [:] }
        var results = [[SearchHit]](repeating: [], count: sessions.count)
        results.withUnsafeMutableBufferPointer { output in
            DispatchQueue.concurrentPerform(iterations: sessions.count) { index in
                guard !cancellation.isCancelled else { return }
                output[index] = searchFile(sessions[index], needle: needle, query: query, limit: perFile, cancellation: cancellation)
            }
        }
        var byFile: [URL: [SearchHit]] = [:]
        for (index, hits) in results.enumerated() where !hits.isEmpty {
            byFile[sessions[index].url] = hits
        }
        return byFile
    }

    private static let fold: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for byte in 0..<256 {
            let isUpper = byte >= 65 && byte <= 90
            table[byte] = UInt8(isUpper ? byte + 32 : byte)
        }
        return table
    }()

    static func searchFile(
        _ session: SessionSummary, needle: [UInt8], query: String, limit: Int, cancellation: Cancellation
    ) -> [SearchHit] {
        guard let data = try? JSONLines.readAll(session.url) else { return [] }
        var hits: [SearchHit] = []
        let first = needle[0]
        let firstUpper: UInt8 = (first >= 97 && first <= 122) ? first - 32 : first
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = raw.count
            var position = 0
            var checks = 0
            var nextLower = -1
            var nextUpper = firstUpper == first ? Int.max : -1
            func next(_ byte: UInt8, from start: Int) -> Int {
                guard start < count, let found = memchr(base + start, Int32(byte), count - start) else { return Int.max }
                return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
            }
            while position + needle.count <= count, hits.count < limit {
                checks += 1
                if checks % 64 == 0, cancellation.isCancelled { return }
                // Next place the first byte occurs, in either case.
                if nextLower < position { nextLower = next(first, from: position) }
                if nextUpper < position { nextUpper = next(firstUpper, from: position) }
                let candidate = min(nextLower, nextUpper)
                guard candidate != Int.max, candidate + needle.count <= count else { return }
                var matches = true
                for offset in 1..<max(needle.count, 1) where fold[Int(base[candidate + offset])] != needle[offset] {
                    matches = false
                    break
                }
                if !matches {
                    position = candidate + 1
                    continue
                }
                // Find the line around the match.
                var lineStart = candidate
                while lineStart > 0, base[lineStart - 1] != 0x0A { lineStart -= 1 }
                var lineEnd = candidate
                if let newline = memchr(base + candidate, 0x0A, count - candidate) {
                    lineEnd = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(newline))
                } else {
                    lineEnd = count
                }
                position = lineEnd + 1
                let line = UnsafeRawBufferPointer(start: base + lineStart, count: lineEnd - lineStart)
                if let hit = check(line, offset: lineStart, session: session, query: query) {
                    hits.append(hit)
                }
            }
        }
        return hits
    }

    private static func check(_ line: UnsafeRawBufferPointer, offset: Int, session: SessionSummary, query: String) -> SearchHit? {
        if session.format == .codex {
            guard JSONLines.contains(line, codexMessagePattern) else { return nil }
        } else {
            let isUser = JSONLines.contains(line, userPattern)
            guard isUser || JSONLines.contains(line, assistantPattern) else { return nil }
            if isUser, JSONLines.contains(line, toolResultPattern) { return nil }
        }
        guard let object = JSONLines.parse(JSONLines.data(line)) else { return nil }
        let parsed = session.format == .codex ? LineParser.parseCodex(object) : LineParser.parseClaude(object)
        guard parsed.kind == .user || parsed.kind == .assistant, !parsed.isSidechain else { return nil }
        for block in parsed.blocks {
            guard case .text(let text) = block,
                  let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            return SearchHit(
                url: session.url,
                lineOffset: Int64(offset),
                role: parsed.kind == .user ? "user" : "assistant",
                snippet: snippet(text, around: range)
            )
        }
        return nil
    }

    static func snippet(_ text: String, around range: Range<String.Index>) -> String {
        let before = text[..<range.lowerBound].suffix(60)
        let after = text[range.upperBound...].prefix(110)
        var result = String(before) + String(text[range]) + String(after)
        result = result.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        let lead = before.count == 60 ? "…" : ""
        let trail = after.count == 110 ? "…" : ""
        return lead + result.trimmingCharacters(in: .whitespaces) + trail
    }
}
