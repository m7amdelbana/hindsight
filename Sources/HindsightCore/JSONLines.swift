import Foundation

/// Where one line sits in a transcript file, so its full content can be read
/// again later (a long tool result, an image) without keeping it in memory.
public struct LineRef: Sendable, Hashable {
    public var offset: Int64
    public var length: Int

    public init(offset: Int64, length: Int) {
        self.offset = offset
        self.length = length
    }
}

/// Reading JSON Lines files. Everything here only reads.
public enum JSONLines {
    /// Opens a file for reading: memory-mapped when it's large, read at once otherwise.
    public static func readAll(_ url: URL) throws -> Data {
        let size = Int(size(of: url))
        return try Data(contentsOf: url, options: size > 8_000_000 ? [.alwaysMapped] : [])
    }

    /// The file's current size. Unlike `URL.resourceValues`, never a cached value.
    public static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// The file's current modification date, never a cached value.
    public static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Reads `length` bytes from `offset` (or to the end of the file when nil).
    public static func read(_ url: URL, from offset: Int64, length: Int? = nil) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        if let length {
            return try handle.read(upToCount: length) ?? Data()
        }
        return try handle.readToEnd() ?? Data()
    }

    /// Reads one line again and parses it.
    public static func object(at ref: LineRef, in url: URL) -> [String: Any]? {
        guard let data = try? read(url, from: ref.offset, length: ref.length) else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    /// Calls `body` with each complete line (ending in a newline) of `data`.
    /// Returns the number of bytes consumed: everything up to and including the
    /// last newline, so a half-written last line is left for later.
    @discardableResult
    public static func forEachLine(
        in data: Data,
        baseOffset: Int64 = 0,
        includeUnterminatedTail: Bool = false,
        _ body: (UnsafeRawBufferPointer, LineRef) -> Void
    ) -> Int {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            guard let base = raw.baseAddress, raw.count > 0 else { return 0 }
            var start = 0
            let count = raw.count
            while start < count {
                let remaining = count - start
                guard let found = memchr(base + start, 0x0A, remaining) else {
                    if includeUnterminatedTail {
                        let line = UnsafeRawBufferPointer(start: base + start, count: remaining)
                        if !isBlank(line) {
                            body(line, LineRef(offset: baseOffset + Int64(start), length: remaining))
                        }
                        return count
                    }
                    return start
                }
                let end = base.distance(to: UnsafeRawPointer(found))
                let length = end - start
                if length > 0 {
                    let line = UnsafeRawBufferPointer(start: base + start, count: length)
                    if !isBlank(line) {
                        body(line, LineRef(offset: baseOffset + Int64(start), length: length))
                    }
                }
                start = end + 1
            }
            return start
        }
    }

    /// Splits `data` into roughly `parts` ranges that each end at a newline.
    public static func chunkRanges(of data: Data, parts: Int) -> [Range<Int>] {
        let count = data.count
        guard parts > 1, count > 0 else { return count > 0 ? [0..<count] : [] }
        let size = max(count / parts, 1)
        var ranges: [Range<Int>] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var start = 0
            while start < count {
                var end = min(start + size, count)
                if end < count {
                    if let found = memchr(base + end, 0x0A, count - end) {
                        end = base.distance(to: UnsafeRawPointer(found)) + 1
                    } else {
                        end = count
                    }
                }
                ranges.append(start..<end)
                start = end
            }
        }
        return ranges
    }

    private static func isBlank(_ line: UnsafeRawBufferPointer) -> Bool {
        for byte in line where byte != 0x20 && byte != 0x0D && byte != 0x09 {
            return false
        }
        return true
    }

    /// True when `pattern` occurs in `line`.
    public static func contains(_ line: UnsafeRawBufferPointer, _ pattern: [UInt8]) -> Bool {
        guard let base = line.baseAddress, line.count >= pattern.count else { return false }
        return pattern.withUnsafeBytes { p in
            memmem(base, line.count, p.baseAddress!, pattern.count) != nil
        }
    }

    /// True when `pattern` occurs in the first `limit` bytes of `line`.
    public static func hasPrefixWithin(_ line: UnsafeRawBufferPointer, _ pattern: [UInt8], limit: Int) -> Bool {
        guard let base = line.baseAddress else { return false }
        let length = min(line.count, limit)
        guard length >= pattern.count else { return false }
        return pattern.withUnsafeBytes { p in
            memmem(base, length, p.baseAddress!, pattern.count) != nil
        }
    }

    public static func data(_ line: UnsafeRawBufferPointer) -> Data {
        Data(bytes: line.baseAddress!, count: line.count)
    }
}

/// Fast parsing of the ISO 8601 timestamps transcripts use, such as
/// `2026-11-30T09:41:07.512Z`. Returns seconds since 1970.
public enum Timestamp {
    public static func parse(_ string: String?) -> Double? {
        guard let string else { return nil }
        var utf8 = Array(string.utf8)
        guard utf8.count >= 19 else { return nil }
        func number(_ from: Int, _ length: Int) -> Int? {
            var value = 0
            for index in from..<(from + length) {
                let byte = utf8[index]
                guard byte >= 48 && byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2) else {
            return nil
        }
        var fraction = 0.0
        var index = 19
        if index < utf8.count, utf8[index] == 46 { // "."
            index += 1
            var scale = 0.1
            while index < utf8.count, utf8[index] >= 48, utf8[index] <= 57 {
                fraction += Double(utf8[index] - 48) * scale
                scale /= 10
                index += 1
            }
        }
        var offsetSeconds = 0
        if index < utf8.count {
            let sign = utf8[index]
            if (sign == 43 || sign == 45), utf8.count >= index + 6 {
                if let h = number(index + 1, 2) {
                    let mStart = utf8[index + 3] == 58 ? index + 4 : index + 3
                    let m = mStart + 2 <= utf8.count ? (number(mStart, 2) ?? 0) : 0
                    offsetSeconds = (h * 3600 + m * 60) * (sign == 43 ? 1 : -1)
                }
            }
        }
        utf8.removeAll()
        let days = daysFromCivil(year, month, day)
        return Double(days * 86_400 + hour * 3600 + minute * 60 + second - offsetSeconds) + fraction
    }

    /// Howard Hinnant's days_from_civil.
    private static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
