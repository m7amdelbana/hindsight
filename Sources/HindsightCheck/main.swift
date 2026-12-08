import Foundation
import HindsightCore

// hindsight-check: checks the parser on the sample transcripts and measures it
// on any file. It prints numbers and sample names only, never transcript text.
//
//   swift run hindsight-check selftest samples
//   swift run -c release hindsight-check bench <file.jsonl>
//   swift run -c release hindsight-check scan <folder>
//   swift run -c release hindsight-check search <folder> <text>

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
}

/// Loads a transcript to the end and returns the session with all its items.
func load(_ url: URL) -> (session: TranscriptSession, items: [[String: Any]], firstBatch: Double, total: Double) {
    final class Collector: @unchecked Sendable {
        var items: [[String: Any]] = []
        var index: [String: Int] = [:]
        var firstBatch: Double?
    }
    let session = TranscriptSession(url: url)
    let done = DispatchSemaphore(value: 0)
    let collector = Collector()
    let start = now()
    // Batches arrive one at a time on the session's own queue.
    session.onBatch = { batch in
        if collector.firstBatch == nil { collector.firstBatch = now() - start }
        if let json = batch.appended, let array = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] {
            for item in array {
                collector.index[item["id"] as? String ?? ""] = collector.items.count
                collector.items.append(item)
            }
        }
        if let json = batch.updated, let array = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] {
            for update in array {
                if let index = collector.index[update["id"] as? String ?? ""] { collector.items[index] = update }
            }
        }
        if batch.done { done.signal() }
    }
    session.start()
    done.wait()
    let total = now() - start
    return (session, collector.items, collector.firstBatch ?? total, total)
}

func selftest(_ root: URL) {
    let files = Library.transcriptFiles(in: root)
    guard !files.isEmpty else { fail("no transcripts under \(root.path)") }
    let summaries = Library.summaries(for: files, cache: [:])
    print("sessions: \(summaries.count) in \(Set(summaries.map(\.projectKey)).count) projects")
    for summary in summaries.sorted(by: { $0.url.path < $1.url.path }) {
        print("  \(summary.format.displayName) · \(summary.projectName) · \(summary.title) · \(summary.messageCount) messages · \(summary.model ?? "-")")
        guard summary.messageCount > 0 else { fail("\(summary.url.lastPathComponent) has no messages") }
    }

    var sawSubagent = false
    var sawCodex = false
    for summary in summaries {
        let (session, items, _, _) = load(summary.url)
        guard !items.isEmpty else { fail("\(summary.url.lastPathComponent) produced no items") }
        let kinds = Dictionary(grouping: items, by: { $0["kind"] as? String ?? "?" }).mapValues(\.count)
        print("  \(summary.url.lastPathComponent): \(items.count) items \(kinds.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
        let pending = items.filter { $0["kind"] as? String == "tool" && $0["pending"] as? Bool == true }
        if !pending.isEmpty && summary.title != "Still running" {
            fail("\(summary.url.lastPathComponent): \(pending.count) tool calls without results")
        }
        if items.contains(where: { ($0["agent"] as? [String: Any])?["hasTranscript"] as? Bool == true }) {
            sawSubagent = true
            let agentItem = items.first { ($0["agent"] as? [String: Any])?["hasTranscript"] as? Bool == true }!
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                let url = await session.agentTranscript(forItem: agentItem["id"] as! String)
                guard let url else { fail("subagent transcript not found") }
                let (_, agentItems, _, _) = load(url)
                guard !agentItems.isEmpty else { fail("subagent transcript is empty") }
                print("    subagent: \(agentItems.count) items")
                semaphore.signal()
            }
            semaphore.wait()
        }
        if summary.format == .codex { sawCodex = true }
        // Every long field can be read back in full.
        for item in items where item["inputMore"] as? Bool == true || item["resultMore"] as? Bool == true {
            let semaphore = DispatchSemaphore(value: 0)
            let id = item["id"] as! String
            let field = item["inputMore"] as? Bool == true ? "input" : "result"
            Task {
                let text = await session.fullText(forItem: id, field: field)
                guard let text, text.count > ((item[field] as? String)?.count ?? 0) else { fail("show all failed for \(id)") }
                semaphore.signal()
            }
            semaphore.wait()
        }
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let snapshot = await session.snapshot()
            let markdown = MarkdownExport.render(items: snapshot.items, stats: snapshot.stats, title: snapshot.title)
            guard markdown.contains("## User") || markdown.contains("## Assistant") else { fail("export is empty") }
            semaphore.signal()
        }
        semaphore.wait()
    }
    if !sawSubagent { fail("no sample session has a subagent transcript") }
    if !sawCodex { fail("no Codex sample") }

    let cancellation = FullTextSearch.Cancellation()
    let hits = FullTextSearch.search("dark mode", in: summaries, cancellation: cancellation)
    print("search dark mode: \(hits.values.map(\.count).reduce(0, +)) hits in \(hits.count) sessions")
    guard !hits.isEmpty else { fail("search found nothing") }
    print("OK")
}

func bench(_ url: URL) {
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    print(String(format: "file: %.1f MB", Double(size) / 1e6))
    var start = now()
    let summary = Library.summarize(url)
    print(String(format: "cheap scan: %.3f s (%d messages)", now() - start, summary?.messageCount ?? 0))
    start = now()
    let (session, items, firstBatch, total) = load(url)
    print(String(format: "full parse: first batch %.3f s, all %.3f s, %d items, %d lines", firstBatch, total, items.count, session.timings.lines))
    let rss = residentMemory()
    print(String(format: "memory after load: %.0f MB resident", Double(rss) / 1e6))
}

func residentMemory() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.resident_size : 0
}

func scan(_ root: URL) {
    var start = now()
    let files = Library.transcriptFiles(in: root)
    let listed = now() - start
    start = now()
    let summaries = Library.summaries(for: files, cache: [:])
    let total = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    print(String(format: "files: %d (%.0f MB), listed in %.3f s, summarized in %.3f s, %d sessions",
                 files.count, Double(total) / 1e6, listed, now() - start, summaries.count))
}

func search(_ root: URL, _ query: String) {
    let summaries = Library.summaries(for: Library.transcriptFiles(in: root), cache: [:])
    let start = now()
    let hits = FullTextSearch.search(query, in: summaries, cancellation: FullTextSearch.Cancellation())
    print(String(format: "search: %.3f s, %d hits in %d sessions", now() - start, hits.values.map(\.count).reduce(0, +), hits.count))
}

let arguments = Array(CommandLine.arguments.dropFirst())
func path(_ index: Int) -> URL {
    guard arguments.count > index else { fail("missing path") }
    return URL(fileURLWithPath: (arguments[index] as NSString).expandingTildeInPath)
}

switch arguments.first {
case "selftest": selftest(path(1))
case "bench": bench(path(1))
case "scan": scan(path(1))
case "search":
    guard arguments.count > 2 else { fail("usage: search <folder> <text>") }
    search(path(1), arguments[2])
default:
    print("usage: hindsight-check selftest|bench|scan|search …")
    exit(2)
}
