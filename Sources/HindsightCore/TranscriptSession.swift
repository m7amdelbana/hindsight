import Foundation

/// An open transcript: loads it in waves off the main thread, then follows it
/// as it grows. Reads only; never writes to the file or its folder.
public final class TranscriptSession: @unchecked Sendable {
    public struct Batch: Sendable {
        /// JSON array of new items.
        public var appended: String?
        public var appendedCount = 0
        /// JSON array of items that changed (a tool call got its result).
        public var updated: String?
        public var stats: SessionStats
        public var title: String?
        public var loadedBytes: Int64
        public var totalBytes: Int64
        /// The initial load is complete.
        public var done: Bool
        /// The file shrank or was replaced: the view must start over.
        public var reset: Bool
    }

    public struct Timings: Sendable {
        public var fileBytes: Int64 = 0
        public var firstBatch: Double?
        public var parsed: Double?
        public var items = 0
        public var lines = 0
    }

    public let url: URL
    public let format: TranscriptFormat
    public let prefix: String
    public var onBatch: (@Sendable (Batch) -> Void)?

    private let queue: DispatchQueue
    private var builder: TranscriptBuilder
    private var offset: Int64 = 0
    private var agentFiles: [String: URL] = [:]
    private var agentFolderDate: Date?
    private let lock = NSLock()
    private var isCancelled = false
    private var isLoaded = false
    public private(set) var timings = Timings()

    private static let batchSize = 1_500
    private static let firstWaveBytes = 600_000
    private static let waveBytes = 32_000_000
    private static let chunkBytes = 1_000_000

    public init(url: URL, format: TranscriptFormat? = nil, prefix: String = "m") {
        self.url = url
        self.format = format ?? TranscriptFormat.detect(url)
        self.prefix = prefix
        self.queue = DispatchQueue(label: "hindsight.session.\(prefix)", qos: .userInitiated)
        self.builder = TranscriptBuilder(prefix: prefix, format: self.format)
        configureBuilder()
    }

    private func configureBuilder() {
        builder.isSubagentTranscript = url.deletingLastPathComponent().lastPathComponent == "subagents"
        builder.agentLookup = { [unowned self] id in self.agentFile(for: id) != nil }
    }

    public func cancel() {
        lock.lock()
        isCancelled = true
        lock.unlock()
    }

    private var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }

    // MARK: Loading

    public func start() {
        queue.async { self.loadAll() }
    }

    private func loadAll() {
        let started = DispatchTime.now()
        refreshAgentFiles(force: true)
        guard let data = try? JSONLines.readAll(url) else {
            emit(done: true)
            isLoaded = true
            return
        }
        timings = Timings()
        timings.fileBytes = Int64(data.count)
        var position = 0
        var firstWave = true
        while position < data.count {
            if cancelled { return }
            let target = position + (firstWave ? Self.firstWaveBytes : Self.waveBytes)
            let end = target >= data.count ? data.count : nextLineEnd(in: data, from: target)
            let isLast = end >= data.count
            let consumed = process(data, range: position..<end, parallel: !firstWave, includeTail: isLast)
            // Only the last wave can stop short (at a line that's still being written).
            position = isLast ? position + consumed : end
            offset = Int64(position)
            emit(done: isLast)
            if firstWave {
                timings.firstBatch = seconds(since: started)
                firstWave = false
            }
            if isLast { break }
        }
        if data.isEmpty { emit(done: true) }
        timings.parsed = seconds(since: started)
        timings.items = builder.items.count
        isLoaded = true
    }

    /// Follows the file: reads what was appended since the last read.
    public func poll() {
        queue.async {
            guard self.isLoaded, !self.cancelled else { return }
            let size = JSONLines.size(of: self.url)
            if size < self.offset {
                self.restart()
                return
            }
            guard size > self.offset, let data = try? JSONLines.read(self.url, from: self.offset) else { return }
            self.refreshAgentFiles(force: false)
            let consumed = self.process(data, range: 0..<data.count, parallel: false, includeTail: true, baseOffset: self.offset)
            guard consumed > 0 else { return }
            self.offset += Int64(consumed)
            self.emit(done: true)
        }
    }

    private func restart() {
        builder = TranscriptBuilder(prefix: prefix, format: format)
        configureBuilder()
        offset = 0
        isLoaded = false
        onBatch?(Batch(stats: SessionStats(), loadedBytes: 0, totalBytes: 0, done: false, reset: true))
        loadAll()
    }

    /// Parses the lines in `range` and feeds them to the builder. Returns the bytes consumed.
    private func process(_ data: Data, range: Range<Int>, parallel: Bool, includeTail: Bool, baseOffset: Int64 = 0) -> Int {
        let slice = data.subdata(in: range)
        let base = baseOffset + Int64(range.lowerBound)
        let format = self.format
        var lines: [[ParsedLine]] = []
        var consumed = 0
        if parallel && slice.count > Self.chunkBytes * 2 {
            let ranges = JSONLines.chunkRanges(of: slice, parts: max(slice.count / Self.chunkBytes, 1))
            var results = [[ParsedLine]](repeating: [], count: ranges.count)
            var consumedParts = [Int](repeating: 0, count: ranges.count)
            results.withUnsafeMutableBufferPointer { output in
                consumedParts.withUnsafeMutableBufferPointer { counts in
                    DispatchQueue.concurrentPerform(iterations: ranges.count) { index in
                        let part = slice.subdata(in: ranges[index])
                        var parsed: [ParsedLine] = []
                        let isLastPart = index == ranges.count - 1
                        counts[index] = JSONLines.forEachLine(
                            in: part,
                            baseOffset: base + Int64(ranges[index].lowerBound),
                            includeUnterminatedTail: isLastPart && includeTail
                        ) { line, ref in
                            parsed.append(LineParser.parse(line, ref: ref, format: format))
                        }
                        output[index] = parsed
                    }
                }
            }
            lines = results
            // Every part but the last ends in a newline, so it's consumed whole.
            consumed = ranges.dropLast().reduce(0) { $0 + $1.count } + (consumedParts.last ?? 0)
        } else {
            var parsed: [ParsedLine] = []
            consumed = JSONLines.forEachLine(in: slice, baseOffset: base, includeUnterminatedTail: includeTail) { line, ref in
                parsed.append(LineParser.parse(line, ref: ref, format: format))
            }
            lines = [parsed]
        }
        // An unterminated last line that isn't valid JSON yet is being written: leave it.
        if includeTail, var last = lines.last, let tail = last.last,
           tail.kind == .unknown, tail.text == "unreadable line",
           tail.ref.offset + Int64(tail.ref.length) == base + Int64(slice.count),
           slice.last != 0x0A {
            last.removeLast()
            lines[lines.count - 1] = last
            consumed = Int(tail.ref.offset - base)
        }
        for part in lines {
            for line in part {
                builder.consume(line)
                timings.lines += 1
            }
        }
        return consumed
    }

    private func nextLineEnd(in data: Data, from position: Int) -> Int {
        data.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress, position < raw.count else { return raw.count }
            guard let found = memchr(base + position, 0x0A, raw.count - position) else { return raw.count }
            return base.distance(to: UnsafeRawPointer(found)) + 1
        }
    }

    private func emit(done: Bool) {
        let (appended, updated) = builder.drain()
        let stats = builder.stats
        let title = builder.title
        let total = max(JSONLines.size(of: url), offset)
        let encoder = JSONEncoder()
        var start = appended.startIndex
        var first = true
        repeat {
            let end = min(start + Self.batchSize, appended.endIndex)
            let piece = appended[start..<end]
            let isLastPiece = end >= appended.endIndex
            var batch = Batch(
                stats: stats, title: title, loadedBytes: offset, totalBytes: total,
                done: done && isLastPiece, reset: false
            )
            if !piece.isEmpty, let data = try? encoder.encode(Array(piece)) {
                batch.appended = String(decoding: data, as: UTF8.self)
                batch.appendedCount = piece.count
            }
            if first, !updated.isEmpty, let data = try? encoder.encode(updated) {
                batch.updated = String(decoding: data, as: UTF8.self)
            }
            if batch.appended != nil || batch.updated != nil || isLastPiece {
                onBatch?(batch)
            }
            first = false
            start = end
        } while start < appended.endIndex
    }

    private func seconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }

    // MARK: Subagents

    /// Where a session's subagent transcripts live: `<session>/subagents/`,
    /// or the folder a subagent transcript itself sits in.
    private var agentFolder: URL? {
        guard format == .claudeCode else { return nil }
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent == "subagents" { return parent }
        return url.deletingPathExtension().appendingPathComponent("subagents")
    }

    private func refreshAgentFiles(force: Bool) {
        guard let folder = agentFolder else { return }
        let date = JSONLines.modificationDate(of: folder)
        guard force || date != agentFolderDate else { return }
        agentFolderDate = date
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".meta.json") {
            let metaURL = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: metaURL), data.count < 1_000_000,
                  let meta = JSONLines.parse(data),
                  let toolUseId = meta["toolUseId"] as? String else { continue }
            let transcript = folder.appendingPathComponent(String(name.dropLast(".meta.json".count)) + ".jsonl")
            if FileManager.default.fileExists(atPath: transcript.path) {
                agentFiles[toolUseId] = transcript
            }
        }
    }

    private func agentFile(for toolUseId: String) -> URL? {
        agentFiles[toolUseId]
    }

    /// The transcript of the subagent a tool call started, if it has one.
    public func agentTranscript(forItem id: String) async -> URL? {
        await onQueue {
            guard let index = self.builder.index(ofItem: id), let ref = self.builder.refs[index].line,
                  let object = JSONLines.object(at: ref, in: self.url),
                  let toolUseId = Self.block(in: object, at: self.builder.refs[index].block)?["id"] as? String else {
                return nil
            }
            self.refreshAgentFiles(force: false)
            return self.agentFile(for: toolUseId)
        }
    }

    /// All subagent transcripts of this session.
    public func allAgentTranscripts() async -> [URL] {
        await onQueue {
            self.refreshAgentFiles(force: true)
            return Array(Set(self.agentFiles.values)).sorted { $0.path < $1.path }
        }
    }

    // MARK: Full content on demand

    /// The full text of a field that was cut short: "input" or "result".
    public func fullText(forItem id: String, field: String) async -> String? {
        await onQueue {
            guard let index = self.builder.index(ofItem: id) else { return nil }
            let refs = self.builder.refs[index]
            switch field {
            case "input":
                guard let ref = refs.line, let object = JSONLines.object(at: ref, in: self.url),
                      let block = Self.block(in: object, at: refs.block) else { return nil }
                let name = block["name"] as? String ?? ""
                let input = block["input"] as? [String: Any] ?? [:]
                return ToolFormatting.format(name: name, input: input, full: true).body
            case "result":
                guard let ref = refs.resultLine, let object = JSONLines.object(at: ref, in: self.url),
                      let block = Self.block(in: object, at: refs.resultBlock) else { return nil }
                if let string = block["content"] as? String { return string }
                let parts = (block["content"] as? [Any] ?? []).compactMap { element -> String? in
                    guard let item = element as? [String: Any] else { return nil }
                    if item["type"] as? String == "text" { return item["text"] as? String }
                    return nil
                }
                return parts.joined(separator: "\n")
            default:
                return nil
            }
        }
    }

    private static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// An image as a data URL. `field` is "images" or "resultImages".
    public func imageData(forItem id: String, field: String, index imageIndex: Int) async -> String? {
        await onQueue {
            guard let index = self.builder.index(ofItem: id) else { return nil }
            let item = self.builder.items[index]
            let refs = self.builder.refs[index]
            let list = field == "resultImages" ? item.resultImages : item.images
            guard let images = list, images.indices.contains(imageIndex) else { return nil }
            let image = images[imageIndex]
            guard Self.imageTypes.contains(image.mediaType) else { return nil }
            let ref = field == "resultImages" ? refs.resultLine : refs.line
            guard let ref, let object = JSONLines.object(at: ref, in: self.url),
                  var block = Self.block(in: object, at: image.block) else { return nil }
            if image.sub >= 0 {
                guard let content = block["content"] as? [Any], content.indices.contains(image.sub),
                      let inner = content[image.sub] as? [String: Any] else { return nil }
                block = inner
            }
            guard let source = block["source"] as? [String: Any], let data = source["data"] as? String,
                  Data(base64Encoded: data, options: .ignoreUnknownCharacters) != nil else { return nil }
            return "data:\(image.mediaType);base64,\(data)"
        }
    }

    /// The raw text of a message, for Copy.
    public func messageText(forItem id: String) async -> String? {
        await onQueue {
            guard let index = self.builder.index(ofItem: id) else { return nil }
            return self.builder.items[index].text
        }
    }

    /// The item made from the line at `offset` (or the one just before it).
    public func itemId(forLineOffset offset: Int64) async -> String? {
        await onQueue {
            var best: Int?
            for (index, refs) in self.builder.refs.enumerated() {
                guard let line = refs.line else { continue }
                if line.offset == offset { return self.builder.items[index].id }
                if line.offset < offset { best = index } else { break }
            }
            return best.map { self.builder.items[$0].id }
        }
    }

    /// Everything loaded so far, for export.
    public func snapshot() async -> (items: [Item], stats: SessionStats, title: String?) {
        await onQueue { (self.builder.items, self.builder.stats, self.builder.title) }
    }

    private static func block(in object: [String: Any], at index: Int) -> [String: Any]? {
        guard index >= 0, let message = object["message"] as? [String: Any],
              let content = message["content"] as? [Any], content.indices.contains(index) else { return nil }
        return content[index] as? [String: Any]
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
