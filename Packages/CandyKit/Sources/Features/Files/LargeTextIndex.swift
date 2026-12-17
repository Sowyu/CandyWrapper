import Foundation

/// The line starts of a text file on disk, for the paged plain viewer (5258 components/files/largeText.worker.ts and
/// largeTextProtocol.ts). A line ends at `\n`, `\r` or `\r\n`; a last line without one still counts.
public struct LargeTextIndex: Sendable, Equatable {
    /// `LARGE_TEXT_MAX_BYTES`, `LARGE_TEXT_MAX_ROWS` and the 1 MB line limit.
    public static let maxBytes = 256 * 1024 * 1024
    public static let maxRows = 5_000_000
    public static let maxLineBytes = 1024 * 1024

    /// `previewFailureMessages.ts:30-34`.
    public enum Failure: Error, Equatable {
        case tooLarge, binary, lineTooLong, tooManyRows, unreadable
        public var message: String {
            switch self {
            case .tooLarge: "Text previews support files up to 256 MB."
            case .binary: "This file contains binary data."
            case .lineTooLong: "A line or record exceeds the 1 MB preview limit."
            case .tooManyRows: "Text previews support up to 5 million rows."
            case .unreadable: "The file download was incomplete. Close it and try again."
            }
        }
    }

    /// Byte offsets: line `i` runs from `starts[i]` to `starts[i + 1]`, its line ending included. 32 bits hold
    /// every offset under the 256 MB limit.
    public private(set) var starts: [UInt32] = [0]
    public private(set) var size = 0
    private var limit = maxBytes
    public var count: Int { starts.count - 1 }
    /// UTF-8, or the legacy encoding the bytes read as once they stop being UTF-8 (`checkEncoding`, largeText.worker.ts
    /// at 6347). Lines that are not that encoding either fail as not UTF-8 when shown.
    public private(set) var encoding: String.Encoding = .utf8

    public init() {}

    /// Indexes `url` in 1 MB reads, off the main thread.
    /// Load anyway's ceiling: line starts are 32-bit offsets.
    public static let loadAnywayBytes = Int(UInt32.max)

    public static func build(_ url: URL, limit: Int = maxBytes) throws -> LargeTextIndex {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.unreadable }
        defer { try? handle.close() }
        var index = LargeTextIndex()
        index.limit = min(limit, loadAnywayBytes)
        var cr = false
        var pending = Data()
        var legacy: FilePreviewText.LegacyDetector?
        while true {
            try Task.checkCancellation()
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            if legacy == nil, FilePreviewText.stream(chunk, .utf8, pending: &pending) == nil {
                // The bytes so far read again, for the detector's count.
                var detector = FilePreviewText.LegacyDetector()
                if let again = try? FileHandle(forReadingFrom: url) {
                    defer { try? again.close() }
                    while let read = try? again.read(upToCount: min(1 << 20, index.size - Int(again.offsetInFile))), !read.isEmpty { detector.push(read) }
                }
                legacy = detector
            }
            legacy?.push(chunk)
            try index.append(chunk, cr: &cr)
        }
        try index.finish()
        if let legacy { index.encoding = legacy.encoding }
        return index
    }

    mutating func append(_ chunk: Data, cr: inout Bool) throws {
        guard size + chunk.count <= limit else { throw Failure.tooLarge }
        try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for (i, byte) in raw.enumerated() {
                let pos = size + i
                if byte == 0 { throw Failure.binary }
                if pos - Int(starts[starts.count - 1]) > Self.maxLineBytes { throw Failure.lineTooLong }
                if cr {
                    cr = false
                    // `\r\n` is one ending: the line starts after the `\n`.
                    if byte == 10 { starts[starts.count - 1] = UInt32(pos + 1); continue }
                }
                if byte == 10 || byte == 13 {
                    if starts.count > Self.maxRows { throw Failure.tooManyRows }
                    starts.append(UInt32(pos + 1))
                    cr = byte == 13
                }
            }
        }
        size += chunk.count
    }

    mutating func finish() throws {
        if size > Int(starts[starts.count - 1]) {
            if starts.count > Self.maxRows { throw Failure.tooManyRows }
            starts.append(UInt32(size))
        }
    }

    /// The bytes of line `i`, its line ending included; the viewer drops the ending.
    public func range(of i: Int) -> Range<Int> { Int(starts[i])..<Int(starts[i + 1]) }

    /// Line `i`'s text from those bytes, without its ending.
    /// Nil when the bytes are not `encoding`, which T3 reports as not UTF-8 (#47370).
    public static func line(_ bytes: Data, encoding: String.Encoding = .utf8) -> String? {
        guard var text = String(data: bytes, encoding: encoding) else { return nil }
        while let last = text.unicodeScalars.last, last == "\n" || last == "\r" { text.unicodeScalars.removeLast() }
        return text
    }
}
