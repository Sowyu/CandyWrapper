import Compression
import Foundation
import zlib

/// ZIP, TAR and gzip listings and entries for the archive viewer (binaryPreview.worker.ts at 6347). The bytes stay in
/// memory: nothing is written to disk, and an entry inflates only when it is opened, within T3's limits.
public struct Archive: Sendable {
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var size: Int
        /// ZIP times have no zone, so they show as stored; TAR times are UTC.
        public var modified: Date?
        public var directory: Bool
        /// Where a symbolic link points, when the format records it.
        public var link: String?
    }

    /// `previewFailureMessages.ts` and `ZIP_ERROR_MESSAGES` at 6347.
    public enum Failure: Error, Equatable {
        case tooLarge, damaged, encrypted, tooManyEntries, expandedTooLarge, numericFormat, headerDamaged, entryDamaged
        case metadataTooLarge, metadataDamaged, empty, entryUnavailable, entryTooLarge, unsupported
        public var message: String {
            switch self {
            case .tooLarge: "This file is too large to preview."
            case .damaged: "The archive is damaged or not a ZIP file."
            case .encrypted: "Password-protected archives cannot be previewed."
            case .tooManyEntries: "The archive has too many entries to preview."
            case .expandedTooLarge: "The expanded archive exceeds the preview size or compression ratio limit."
            case .numericFormat: "This TAR uses an unsupported numeric format."
            case .headerDamaged: "The TAR header is damaged."
            case .entryDamaged: "An archive entry is too large or damaged."
            case .metadataTooLarge: "Archive metadata is too large."
            case .metadataDamaged: "The TAR metadata is damaged."
            case .empty: "This archive has no readable entries."
            case .entryUnavailable: "This archive entry is unavailable."
            case .entryTooLarge: "Entry previews are limited to 10 MB."
            case .unsupported: "Could not preview this file."
            }
        }
    }

    /// `ARCHIVE_MAX_BYTES`, `ARCHIVE_ENTRY_MAX_BYTES`, `ARCHIVE_MAX_ENTRIES` and `ARCHIVE_MAX_RATIO` (boundedZip.ts).
    public static let maxBytes = 50 * 1024 * 1024
    public static let entryMaxBytes = 10 * 1024 * 1024
    static let maxEntries = 2048
    static let maxRatio = 200

    public let entries: [Entry]
    private enum Stored: Sendable {
        case zip(offset: Int, compressed: Int, size: Int, method: UInt16)
        case bytes(Data)
        case tooLarge
    }
    private let data: Data
    private let stored: [String: Stored]

    /// Whether `path` names an archive T3 lists (`binaryPreviewKind` "archive" in packages/shared/src/filePreview.ts).
    // ponytail: no DMG; T3 reads HFS+ volumes from UDIF images. Port diskImage.ts if users open disk images.
    public static func handles(_ path: String) -> Bool {
        let lower = path.lowercased()
        return [".zip", ".jar", ".tar", ".gz", ".tgz"].contains { lower.hasSuffix($0) }
    }

    /// `allowLarge` is Load anyway: the file limit goes; the expanded-size and entry limits stay.
    public static func open(_ data: Data, name: String, allowLarge: Bool = false) throws(Failure) -> Archive {
        guard allowLarge || data.count <= maxBytes else { throw .tooLarge }
        let lower = name.lowercased()
        let bytes = [UInt8](data.prefix(4))
        if lower.hasSuffix(".zip") || lower.hasSuffix(".jar") || bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) || bytes.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
            return try zip(data)
        }
        if lower.hasSuffix(".gz") || lower.hasSuffix(".tgz") || bytes.starts(with: [0x1F, 0x8B, 0x08]) {
            let limit = min(max(maxBytes, data.count), data.count * maxRatio)
            let inflated = try gunzip(data, limit: limit)
            if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return try tar(inflated) }
            var path = (name as NSString).lastPathComponent
            if path.lowercased().hasSuffix(".gz") { path = String(path.dropLast(3)) }
            if path.isEmpty { path = "contents" }
            if path.lowercased().hasSuffix(".tar") || startsWithTarHeader(inflated) { return try tar(inflated) }
            let entry = Entry(path: path, size: inflated.count, modified: nil, directory: false)
            return Archive(entries: [entry], data: Data(), stored: [path: inflated.count > entryMaxBytes ? .tooLarge : .bytes(inflated)])
        }
        return try tar(data)
    }

    /// The bytes of the file at `path`, at most 10 MB.
    public func entry(_ path: String) throws(Failure) -> Data {
        switch stored[path] {
        case nil: throw .entryUnavailable
        case .tooLarge: throw .entryTooLarge
        case .bytes(let bytes): return bytes
        case .zip(let offset, let compressed, let size, let method):
            guard size <= Self.entryMaxBytes else { throw .entryTooLarge }
            guard offset >= 0, offset + 30 <= data.count, Self.u32(data, offset) == 0x04034B50 else { throw .entryDamaged }
            let start = offset + 30 + Int(Self.u16(data, offset + 26)) + Int(Self.u16(data, offset + 28))
            guard start + compressed <= data.count else { throw .entryDamaged }
            let raw = data.subdata(in: data.startIndex + start ..< data.startIndex + start + compressed)
            switch method {
            case 0:
                guard raw.count == size else { throw .entryDamaged }
                return raw
            case 8:
                // The declared size bounds the output, and the archive's 200x ratio bounds what it may declare.
                let out = try Self.inflate(raw, limit: min(size, max(1, data.count) * Self.maxRatio))
                guard out.count == size else { throw .entryDamaged }
                return out
            default: throw .unsupported
            }
        }
    }

    // MARK: ZIP

    private static func zip(_ data: Data) throws(Failure) -> Archive {
        // The end-of-central-directory record sits in the last 22 + 65,535 bytes.
        var eocd = -1
        var at = data.count - 22
        while at >= max(0, data.count - 22 - 65_535) {
            if u32(data, at) == 0x06054B50 { eocd = at; break }
            at -= 1
        }
        guard eocd >= 0 else { throw .damaged }
        let count = Int(u16(data, eocd + 10))
        let directory = Int(u32(data, eocd + 16))
        guard count != 0xFFFF, directory != 0xFFFF_FFFF else { throw .unsupported } // ZIP64
        guard count <= maxEntries else { throw .tooManyEntries }
        var entries: [Entry] = []
        var stored: [String: Stored] = [:]
        var total = 0
        var cursor = directory
        for _ in 0..<count {
            guard cursor + 46 <= data.count, u32(data, cursor) == 0x02014B50 else { throw .damaged }
            let flags = u16(data, cursor + 8)
            let method = u16(data, cursor + 10)
            let time = u16(data, cursor + 12), date = u16(data, cursor + 14)
            let compressed = Int(u32(data, cursor + 20)), size = Int(u32(data, cursor + 24))
            let nameLength = Int(u16(data, cursor + 28)), extra = Int(u16(data, cursor + 30)), comment = Int(u16(data, cursor + 32))
            let offset = Int(u32(data, cursor + 42))
            guard cursor + 46 + nameLength <= data.count else { throw .damaged }
            if flags & 1 != 0 { throw .encrypted }
            let raw = data.subdata(in: data.startIndex + cursor + 46 ..< data.startIndex + cursor + 46 + nameLength)
            // UTF-8 when flagged or valid, else CP437, which Latin-1 approximates above 0x7F.
            // ponytail: Latin-1 for CP437 names; port T3's CP437 table if box-drawing names show wrong.
            let name = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            guard name.utf16.count <= 1024 else { throw .entryDamaged }
            cursor += 46 + nameLength + extra + comment
            total += size
            guard total <= max(maxBytes, data.count), total <= max(1, data.count) * maxRatio else { throw .expandedTooLarge }
            guard let path = safePath(name) else { continue }
            let isDirectory = name.hasSuffix("/")
            entries.append(Entry(path: path, size: size, modified: dosDate(date: date, time: time), directory: isDirectory))
            if !isDirectory { stored[path] = .zip(offset: offset, compressed: compressed, size: size, method: method) }
        }
        return Archive(entries: entries, data: data, stored: stored)
    }

    /// A DOS date and time; an unset date (before 1980) has none.
    private static func dosDate(date: UInt16, time: UInt16) -> Date? {
        let year = 1980 + Int(date >> 9), month = Int((date >> 5) & 0xF), day = Int(date & 0x1F)
        guard date != 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
        var parts = DateComponents(year: year, month: month, day: day, hour: Int(time >> 11), minute: Int((time >> 5) & 0x3F), second: Int(time & 0x1F) * 2)
        parts.timeZone = .current
        return Calendar(identifier: .gregorian).date(from: parts)
    }

    // MARK: TAR

    private static func startsWithTarHeader(_ data: Data) -> Bool {
        guard data.count >= 512, let stored = Int(text(data, 148, 8).trimmingCharacters(in: .whitespaces), radix: 8) else { return false }
        return checksumMatches(data, 0, stored)
    }

    /// Historic SunOS/BSD tar summed header bytes as signed chars, so either sum counts.
    private static func checksumMatches(_ data: Data, _ offset: Int, _ stored: Int) -> Bool {
        var sum = 0, signed = 0
        for i in 0..<512 {
            let byte = (148..<156).contains(i) ? 32 : Int(data[data.startIndex + offset + i])
            sum += byte
            signed += byte < 128 ? byte : byte - 256
        }
        return stored == sum || (stored != 0 && stored == signed)
    }

    private static func tar(_ data: Data) throws(Failure) -> Archive {
        func number(_ offset: Int, _ length: Int) throws(Failure) -> Int {
            let first = data[data.startIndex + offset]
            if first & 0x80 != 0 {
                // GNU base-256.
                var value = Int(first & 0x40 != 0 ? Int8(bitPattern: first) : Int8(first & 0x7F))
                for i in 1..<length {
                    let (shifted, overflow) = value.multipliedReportingOverflow(by: 256)
                    guard !overflow else { throw .entryDamaged }
                    value = shifted | Int(data[data.startIndex + offset + i])
                }
                return value
            }
            let value = text(data, offset, length).trimmingCharacters(in: .whitespaces)
            guard value.allSatisfy({ ("0"..."7").contains($0) }) else { throw .numericFormat }
            return Int(value.isEmpty ? "0" : value, radix: 8) ?? 0
        }
        var entries: [Entry] = []
        var files: [String: Stored] = [:]
        var sizes: [String: Int] = [:]
        var longPath: String?, longLink: String?
        var globalPax: [String: String] = [:], localPax: [String: String] = [:]
        var offset = 0
        while offset + 512 <= data.count {
            let header = data[data.startIndex + offset ..< data.startIndex + offset + 512]
            if header.allSatisfy({ $0 == 0 }) { break }
            guard entries.count < maxEntries else { throw .tooManyEntries }
            guard checksumMatches(data, offset, try number(offset + 148, 8)) else { throw .headerDamaged }
            let type = text(data, offset + 156, 1)
            let metadata = ["L", "K", "x", "g"].contains(type)
            let attributes = metadata ? [:] : globalPax.merging(localPax) { $1 }
            if let s = attributes["size"], !s.allSatisfy(\.isNumber) { throw .entryDamaged }
            let size: Int
            if let paxSize = attributes["size"].flatMap({ Int($0) }) { size = paxSize } else { size = try number(offset + 124, 12) }
            let prefix = text(data, offset + 257, 6) == "ustar" && text(data, offset + 263, 2) == "00" ? text(data, offset + 345, 155) : ""
            let path = attributes["path"] ?? longPath ?? [prefix, text(data, offset, 100)].filter { !$0.isEmpty }.joined(separator: "/")
            let link = attributes["linkpath"] ?? longLink ?? text(data, offset + 157, 100)
            if !metadata { longLink = nil; longPath = nil; localPax = [:] }
            guard path.utf16.count <= 1024, size >= 0, size <= data.count - offset - 512 else { throw .entryDamaged }
            let content = data.subdata(in: data.startIndex + offset + 512 ..< data.startIndex + offset + 512 + size)
            switch type {
            case "L": longPath = String(decoding: content, as: UTF8.self).components(separatedBy: "\0")[0]
            case "K": longLink = String(decoding: content, as: UTF8.self).components(separatedBy: "\0")[0]
            case "x", "g":
                guard size <= 65_536 else { throw .metadataTooLarge }
                for (key, value) in try pax(content) where ["path", "linkpath", "size", "mtime"].contains(key) {
                    if type == "x" { localPax[key] = value } else if !value.isEmpty || key == "linkpath" { globalPax[key] = value } else { globalPax[key] = nil }
                }
            case "", "0", "7", "5", "1":
                // A hard link shares an earlier member's bytes; one without that member is skipped.
                if type == "1", files[link] == nil { break }
                if let mtime = attributes["mtime"], mtime.wholeMatch(of: /[+-]?[0-9]+(?:\.[0-9]+)?/) == nil { throw .metadataDamaged }
                let seconds: Double
                if let pax = attributes["mtime"].flatMap(Double.init) { seconds = pax } else { seconds = Double(try number(offset + 136, 12)) }
                let directory = type == "5" || (type != "1" && path.hasSuffix("/"))
                let trimmed = directory ? String(path.reversed().drop { $0 == "/" }.reversed()) : path
                let linked = type == "1" ? files[link] : nil
                let entrySize = type == "1" ? sizes[link] ?? 0 : size
                entries.append(Entry(path: trimmed, size: entrySize, modified: abs(seconds) <= 8.64e12 ? Date(timeIntervalSince1970: seconds) : nil, // JS's last valid Date
                                     directory: directory))
                if directory { files[trimmed] = nil } else {
                    files[trimmed] = linked ?? (size > entryMaxBytes ? .tooLarge : .bytes(content))
                    sizes[trimmed] = entrySize
                }
            default: files[path] = nil
            }
            offset += 512 + (size + 511) / 512 * 512
        }
        // Appended members (`tar -r`) replace earlier ones with the same path, as extraction does.
        var last: [String: Int] = [:]
        for (i, e) in entries.enumerated() { last[e.path] = i }
        let listed = entries.enumerated().filter { i, e in last[e.path] == i && safePath(e.path) != nil && (e.directory || files[e.path] != nil) }
            .map { _, e in var e = e; e.path = safePath(e.path)!; return e }
        guard !listed.isEmpty else { throw .empty }
        var safeFiles: [String: Stored] = [:]
        for (path, value) in files { if let safe = safePath(path) { safeFiles[safe] = value } }
        return Archive(entries: listed, data: Data(), stored: safeFiles)
    }

    private static func pax(_ content: Data) throws(Failure) -> [(String, String)] {
        var records: [(String, String)] = []
        let bytes = [UInt8](content)
        var cursor = 0
        while cursor < bytes.count {
            guard let space = bytes[cursor...].firstIndex(of: 32), space - cursor <= 10,
                  let length = Int(String(decoding: bytes[cursor..<space], as: UTF8.self)), length > 0,
                  cursor + length <= bytes.count, cursor + length > space + 1, bytes[cursor + length - 1] == 10 else { throw .metadataDamaged }
            let record = String(decoding: bytes[(space + 1)..<(cursor + length - 1)], as: UTF8.self)
            guard let equals = record.firstIndex(of: "="), equals != record.startIndex else { throw .metadataDamaged }
            records.append((String(record[..<equals]), String(record[record.index(after: equals)...])))
            cursor += length
        }
        return records
    }

    // MARK: Helpers

    /// The entry's path inside the archive, or nil when it would leave it (absolute, `..`, or a drive).
    static func safePath(_ path: String) -> String? {
        let parts = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        guard !path.hasPrefix("/"), !parts.isEmpty, !parts.contains(".."), !(parts.first?.contains(":") ?? false) else { return nil }
        return parts.joined(separator: "/")
    }

    private static func text(_ data: Data, _ offset: Int, _ length: Int) -> String {
        let slice = data[data.startIndex + offset ..< data.startIndex + offset + length]
        return String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func u16(_ data: Data, _ at: Int) -> UInt16 {
        guard at >= 0, at + 2 <= data.count else { return 0 }
        return UInt16(data[data.startIndex + at]) | UInt16(data[data.startIndex + at + 1]) << 8
    }

    private static func u32(_ data: Data, _ at: Int) -> UInt32 {
        guard at >= 0, at + 4 <= data.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[data.startIndex + at + $1]) << (8 * $1) }
    }

    /// The members of a gzip file, joined as `cat a.gz b.gz > c.gz` writes them (#46789), at most `limit` bytes.
    /// The inflater reports where each member's data ends, so a header byte run inside the data is never taken for
    /// the next member. Bytes after the last member that start no member are ignored, as `gzip -d` does.
    static func gunzip(_ data: Data, limit: Int) throws(Failure) -> Data {
        var output = Data()
        var start = 0
        repeat {
            let b = [UInt8](data.dropFirst(start).prefix(10))
            guard b.count == 10, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { throw .damaged }
            let flags = b[3]
            var at = start + 10
            if flags & 4 != 0 { at += 2 + Int(u16(data, at)) }
            if flags & 8 != 0 { while at < data.count, data[data.startIndex + at] != 0 { at += 1 }; at += 1 }
            if flags & 16 != 0 { while at < data.count, data[data.startIndex + at] != 0 { at += 1 }; at += 1 }
            if flags & 2 != 0 { at += 2 }
            guard at < data.count else { throw .damaged }
            let (member, used) = try inflateMember(data[(data.startIndex + at)...], limit: limit - output.count)
            output.append(member)
            // The CRC and size trailer.
            start = at + used + 8
            guard start <= data.count else { throw .damaged }
        } while data.count - start >= 10 && data[data.startIndex + start] == 0x1F && data[data.startIndex + start + 1] == 0x8B
        return output
    }

    /// Raw DEFLATE, stopping with `expandedTooLarge` past `limit` bytes.
    static func inflate(_ input: Data, limit: Int) throws(Failure) -> Data {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw .damaged }
        defer { compression_stream_destroy(stream) }
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var output = Data()
        let status: compression_status = input.withUnsafeBytes { raw in
            stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(buffer)
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                output.append(buffer, count: chunk - stream.pointee.dst_size)
                if output.count > limit { return COMPRESSION_STATUS_ERROR }
                if status != COMPRESSION_STATUS_OK { return status }
                if stream.pointee.src_size == 0, stream.pointee.dst_size == chunk { return COMPRESSION_STATUS_END }
            }
        }
        if output.count > limit { throw .expandedTooLarge }
        guard status == COMPRESSION_STATUS_END else { throw .entryDamaged }
        return output
    }

    /// One gzip member's raw DEFLATE data and how many input bytes it used. `input` is a slice, since copying the rest
    /// of the file for each member makes a file of many tiny ones take minutes. Compression's decoder reads past the
    /// stream's end, so this uses zlib, which stops there.
    private static func inflateMember(_ input: Data, limit: Int) throws(Failure) -> (Data, Int) {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw .damaged }
        defer { inflateEnd(&stream) }
        let chunk = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        var output = Data()
        let status: Int32 = input.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(raw.count)
            while true {
                stream.next_out = buffer
                stream.avail_out = uInt(chunk)
                let status = zlib.inflate(&stream, Z_NO_FLUSH)
                output.append(buffer, count: chunk - Int(stream.avail_out))
                if output.count > limit { return Z_MEM_ERROR }
                // Z_OK with input left over or a full buffer goes on; anything else ends the member.
                guard status == Z_OK, stream.avail_in > 0 || stream.avail_out == 0 else { return status }
            }
        }
        if output.count > limit { throw .expandedTooLarge }
        guard status == Z_STREAM_END else { throw .entryDamaged }
        return (output, input.count - Int(stream.avail_in))
    }
}
