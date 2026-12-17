import Foundation
import zlib

/// `listDiskImage` (6360 apps/web/src/components/files/diskImage.ts): an Apple disk image (UDIF .dmg) holding an HFS+
/// volume, listed by reading only the trailer, the block map and the volume's catalog through range requests, so a
/// gigabyte image never downloads whole. Nothing mounts the image or calls hdiutil. Every offset and length read from
/// the file is checked before it indexes anything, and reads are capped at 128 MB.
enum DiskImage {
    enum Failure: Error, Equatable {
        case damaged, unsupported, apfs, encrypted, tooLarge, tooManyEntries, compressionUnsupported, entryCompressed
        case metadataTooLarge, empty, entryUnavailable, entryTooLarge, unavailable, loadFailed, cancelled
        case documentTooLarge(sizeBytes: Int?)

        /// previewFailureMessages.ts at 6360.
        var message: String {
            switch self {
            case .damaged: "This disk image is damaged."
            case .unsupported: "Previews support disk images with an HFS+ volume."
            case .apfs: "This disk image uses APFS, which cannot be previewed yet."
            case .encrypted: "This disk image is encrypted."
            case .tooLarge: "Listing this disk image needs more than 128 MB of data."
            case .tooManyEntries: "This disk image contains more than 100,000 entries."
            case .compressionUnsupported: "This disk image uses a compression format that cannot be previewed. Zlib and ADC images are supported."
            case .entryCompressed: "This file is stored compressed and cannot be previewed."
            case .metadataTooLarge: "Archive metadata is too large."
            case .empty: "This archive has no readable entries."
            case .entryUnavailable: "This archive entry is unavailable."
            case .entryTooLarge: "Entry previews are limited to 10 MB."
            case .unavailable: "This file is unavailable."
            case .loadFailed, .cancelled: "The file could not be loaded. Close it and try again."
            case .documentTooLarge: "This file is too large to preview."
            }
        }
    }

    static let sector = 512
    static let maxFetchBytes = 128 * 1024 * 1024
    static let maxChunkBytes = 64 * 1024 * 1024
    static let maxCatalogBytes = 128 * 1024 * 1024
    static let maxPlistBytes = 16 * 1024 * 1024
    static let maxRequestBytes = 16 * 1024 * 1024
    static let cacheBytes = 96 * 1024 * 1024
    static let maxOverflowExtents = 100_000
    static let maxPathLength = 4096
    static let maxEntries = 100_000

    static func handles(_ path: String) -> Bool { path.lowercased().hasSuffix(".dmg") }

    // MARK: Byte sources

    /// Where the image's bytes come from: ranges over HTTP, or bytes already in memory.
    protocol Source: Sendable {
        var size: Int { get }
        func read(_ offset: Int, _ length: Int) async throws(Failure) -> [UInt8]
    }

    struct Bytes: Source {
        let bytes: [UInt8]
        var size: Int { bytes.count }
        func read(_ offset: Int, _ length: Int) async throws(Failure) -> [UInt8] {
            guard offset >= 0, length >= 0, offset <= bytes.count - length else { throw .damaged }
            return Array(bytes[offset..<(offset + length)])
        }
    }

    /// `httpByteSource`: range reads, at most 128 MB in all; a server that ignores Range gets one full download
    /// within `fullDownloadLimit`.
    final class HTTP: Source, @unchecked Sendable {
        let url: URL
        let size: Int
        private let tail: [UInt8]
        private let lock = NSLock()
        private var fetched = 0

        private init(url: URL, size: Int, tail: [UInt8]) {
            self.url = url
            self.size = size
            self.tail = tail
        }

        static func open(_ url: URL, fullDownloadLimit: Int) async throws(Failure) -> any Source {
            // A server without ranges answers 200 with the whole body, which may hold at most `fullDownloadLimit`.
            let (probe, response) = try await get(url, range: "bytes=-512", limit: fullDownloadLimit)
            if response.statusCode == 206 {
                let total = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) }
                guard let total, total >= DiskImage.sector, probe.count <= DiskImage.sector else { throw .damaged }
                return HTTP(url: url, size: total, tail: probe)
            }
            return Bytes(bytes: probe)
        }

        /// The body, streamed so a size the server only claims reserves nothing and a longer body stops at `limit`.
        private static func get(_ url: URL, range: String, limit: Int) async throws(Failure) -> ([UInt8], HTTPURLResponse) {
            var request = URLRequest(url: url)
            request.setValue(range, forHTTPHeaderField: "Range")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let bytes: URLSession.AsyncBytes, response: URLResponse
            do { (bytes, response) = try await URLSession.shared.bytes(for: request) } catch {
                throw Task.isCancelled ? .cancelled : .unavailable
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let claimed = response.expectedContentLength > 0 && response.expectedContentLength <= Int64(Int.max) ? Int(response.expectedContentLength) : nil
            if status == 413 { throw .documentTooLarge(sizeBytes: nil) }
            guard (200..<300).contains(status) else { throw .unavailable }
            if let claimed, claimed > limit { throw .documentTooLarge(sizeBytes: claimed) }
            var body: [UInt8] = []
            body.reserveCapacity(min(claimed ?? 0, limit, DiskImage.maxRequestBytes))
            do {
                for try await byte in bytes {
                    body.append(byte)
                    if body.count > limit { throw Failure.documentTooLarge(sizeBytes: claimed) }
                }
            } catch let failure as Failure { throw failure } catch {
                throw Task.isCancelled ? .cancelled : .unavailable
            }
            // file: URLs have no HTTP response, and they always answer with the whole file.
            return (body, http ?? HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        func read(_ offset: Int, _ length: Int) async throws(Failure) -> [UInt8] {
            guard offset >= 0, length >= 0, offset <= size - length else { throw .damaged }
            if length == 0 { return [] }
            if offset == size - tail.count, length <= tail.count { return Array(tail.prefix(length)) }
            let allowed = lock.withLock { () -> Bool in
                guard fetched + length <= DiskImage.maxFetchBytes else { return false }
                fetched += length
                return true
            }
            guard allowed else { throw .tooLarge }
            do throws(Failure) {
                let (bytes, response) = try await Self.get(url, range: "bytes=\(offset)-\(offset + length - 1)", limit: length)
                guard response.statusCode == 206, bytes.count == length else { throw .loadFailed }
                return bytes
            } catch {
                lock.withLock { fetched -= length }
                throw error
            }
        }
    }

    // MARK: Big-endian reads

    static func u16(_ b: [UInt8], _ at: Int) throws(Failure) -> Int {
        guard at >= 0, at <= b.count - 2 else { throw .damaged }
        return Int(b[at]) << 8 | Int(b[at + 1])
    }
    static func u32(_ b: [UInt8], _ at: Int) throws(Failure) -> Int {
        guard at >= 0, at <= b.count - 4 else { throw .damaged }
        return Int(b[at]) << 24 | Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3])
    }
    /// A 64-bit value, refused past JavaScript's safe integers as T3 does.
    static func u64(_ b: [UInt8], _ at: Int) throws(Failure) -> Int {
        let high = try u32(b, at), low = try u32(b, at + 4)
        guard high < 1 << 21 else { throw .damaged }
        return high << 32 | low
    }
    static func ascii(_ b: [UInt8], _ at: Int, _ length: Int) -> String {
        guard at >= 0, length >= 0, at <= b.count - length else { return "" }
        return String(b[at..<(at + length)].map { Character(UnicodeScalar($0)) })
    }
    /// Checked `a * b` and `a + b` for values read from the file.
    static func mul(_ a: Int, _ b: Int) throws(Failure) -> Int {
        let r = a.multipliedReportingOverflow(by: b)
        guard !r.overflow else { throw .damaged }
        return r.partialValue
    }
    static func add(_ a: Int, _ b: Int) throws(Failure) -> Int {
        let r = a.addingReportingOverflow(b)
        guard !r.overflow else { throw .damaged }
        return r.partialValue
    }

    // MARK: UDIF

    struct Chunk: Hashable {
        static let zero = 0x0000_0000, raw = 0x0000_0001, ignore = 0x0000_0002, adc = 0x8000_0004, zlib = 0x8000_0005
        static let comment = 0x7fff_fffe, end = 0xffff_ffff
        let type: Int, start: Int, length: Int, compressedOffset: Int, compressedLength: Int
    }

    struct Partition {
        let name: String
        let chunks: [Chunk]
    }

    /// Apple Data Compression, the LZ77 variant of old UDCO images.
    static func decompressADC(_ input: ArraySlice<UInt8>, _ outputLength: Int) throws(Failure) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: outputLength)
        let input = Array(input)
        var read = 0, written = 0
        while read < input.count, written < outputLength {
            let byte = Int(input[read])
            if byte & 0x80 != 0 {
                let length = (byte & 0x7f) + 1
                guard read + 1 + length <= input.count, written + length <= outputLength else { throw .damaged }
                output.replaceSubrange(written..<(written + length), with: input[(read + 1)..<(read + 1 + length)])
                read += length + 1
                written += length
                continue
            }
            let length: Int, distance: Int
            if byte & 0x40 != 0 {
                guard read + 2 < input.count else { throw .damaged }
                length = (byte & 0x3f) + 4
                distance = (Int(input[read + 1]) << 8 | Int(input[read + 2])) + 1
                read += 3
            } else {
                guard read + 1 < input.count else { throw .damaged }
                length = ((byte & 0x3c) >> 2) + 3
                distance = ((byte & 0x03) << 8 | Int(input[read + 1])) + 1
                read += 2
            }
            guard distance <= written, written + length <= outputLength else { throw .damaged }
            // Matches may overlap their own output, so copy byte by byte.
            for index in 0..<length { output[written + index] = output[written - distance + index] }
            written += length
        }
        guard written == outputLength else { throw .damaged }
        return output
    }

    /// A zlib stream that must inflate to exactly `outputLength` bytes.
    static func inflate(_ input: ArraySlice<UInt8>, _ outputLength: Int) throws(Failure) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: outputLength)
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw .damaged }
        defer { inflateEnd(&stream) }
        let status: Int32 = input.withUnsafeBufferPointer { inBuffer in
            output.withUnsafeMutableBufferPointer { outBuffer in
                guard let source = inBuffer.baseAddress, let target = outBuffer.baseAddress else { return outputLength == 0 ? Z_STREAM_END : Z_DATA_ERROR }
                stream.next_in = UnsafeMutablePointer(mutating: source)
                stream.avail_in = uInt(inBuffer.count)
                stream.next_out = target
                stream.avail_out = uInt(outBuffer.count)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }
        // Z_BUF_ERROR with no room left means the stream holds more than the chunk's size.
        guard status == Z_STREAM_END, Int(stream.total_out) == outputLength else { throw .damaged }
        return output
    }

    static func parseBlockTable(_ name: String, _ table: [UInt8], dataForkOffset: Int) throws(Failure) -> Partition {
        guard table.count >= 204, ascii(table, 0, 4) == "mish" else { throw .damaged }
        let dataOffset = try u64(table, 24)
        let count = try u32(table, 200)
        guard count <= (table.count - 204) / 40 else { throw .damaged }
        var chunks: [Chunk] = []
        for index in 0..<count {
            let at = 204 + index * 40
            let type = try u32(table, at)
            if type == Chunk.comment { continue }
            if type == Chunk.end { break }
            let length = try mul(try u64(table, at + 16), sector)
            if length == 0 { continue }
            // Zero and free runs are never materialized, so only stored chunks need a size bound.
            if length > maxChunkBytes, type != Chunk.zero, type != Chunk.ignore { throw .damaged }
            chunks.append(Chunk(type: type, start: try mul(try u64(table, at + 8), sector), length: length,
                                compressedOffset: try add(try add(dataForkOffset, dataOffset), try u64(table, at + 24)),
                                compressedLength: try u64(table, at + 32)))
        }
        chunks.sort { $0.start < $1.start }
        // Overlapping chunks would let one small read decompress the same range many times over.
        for index in chunks.indices.dropFirst() where chunks[index].start < (try add(chunks[index - 1].start, chunks[index - 1].length)) {
            throw .damaged
        }
        return Partition(name: name, chunks: chunks)
    }

    static func unescapeXML(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let regex = try! NSRegularExpression(pattern: "&(amp|lt|gt|quot|apos|#\\d+|#x[\\da-f]+);", options: .caseInsensitive)
        var out = "", last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let entityRange = Range(match.range(at: 1), in: text) else { continue }
            out += text[last..<whole.lowerBound]
            let entity = text[entityRange].lowercased()
            if entity.hasPrefix("#") {
                let hex = entity.hasPrefix("#x")
                let value = UInt32(entity.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(UnicodeScalar.init)
                out += value.map { String($0) } ?? "\u{FFFD}"
            } else {
                out += ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"][entity] ?? ""
            }
            last = whole.upperBound
        }
        return out + text[last...]
    }

    /// The `blkx` partitions of the UDIF property list, in one forward scan.
    static func parsePartitions(_ plist: String, dataForkOffset: Int) throws(Failure) -> [Partition] {
        guard let key = plist.range(of: "<key>blkx</key>"),
              let start = plist.range(of: "<array>", range: key.upperBound..<plist.endIndex),
              let end = plist.range(of: "</array>", range: start.upperBound..<plist.endIndex) else { throw .damaged }
        var partitions: [Partition] = []
        var cursor = plist.range(of: "<dict>", range: start.lowerBound..<plist.endIndex)
        let dataPattern = try! NSRegularExpression(pattern: #"<key>Data</key>\s*<data>([^<]*)</data>"#)
        let namePattern = try! NSRegularExpression(pattern: #"<key>(?:CFName|Name)</key>\s*<string>([^<]*)</string>"#)
        while let open = cursor, open.lowerBound < end.lowerBound {
            guard let close = plist.range(of: "</dict>", range: open.upperBound..<plist.endIndex), close.lowerBound <= end.lowerBound else { throw .damaged }
            let dict = String(plist[open.upperBound..<close.lowerBound])
            cursor = plist.range(of: "<dict>", range: close.upperBound..<plist.endIndex)
            func group(_ pattern: NSRegularExpression) -> String? {
                pattern.firstMatch(in: dict, range: NSRange(dict.startIndex..., in: dict)).flatMap { Range($0.range(at: 1), in: dict) }.map { String(dict[$0]) }
            }
            guard let data = group(dataPattern) else { continue }
            guard let table = Data(base64Encoded: data.filter { !$0.isWhitespace }) else { throw .damaged }
            partitions.append(try parseBlockTable(unescapeXML(group(namePattern) ?? ""), [UInt8](table), dataForkOffset: dataForkOffset))
        }
        guard !partitions.isEmpty else { throw .damaged }
        return partitions
    }

    /// A partition's decompressed bytes, read chunk by chunk with batched range requests and a 96 MB cache. An actor,
    /// since a cancelled entry read can still be running when the next one starts.
    actor PartitionReader {
        let source: any Source
        let partition: Partition
        let size: Int
        private var cache: [Chunk: [UInt8]] = [:]
        private var order: [Chunk] = []
        private var cached = 0

        init(_ source: any Source, _ partition: Partition) {
            self.source = source
            self.partition = partition
            size = partition.chunks.last.map { $0.start + $0.length } ?? 0
        }

        func read(_ offset: Int, _ length: Int) async throws(Failure) -> [UInt8] {
            guard !Task.isCancelled else { throw .cancelled }
            guard offset >= 0, length >= 0, offset <= size - length else { throw .damaged }
            var output = [UInt8](repeating: 0, count: length)
            let end = offset + length
            // The chunks are sorted and never overlap, so the first one this read needs is a binary search away; a
            // linear filter per read would let 300,000 chunks times 100,000 extents spin for minutes.
            let all = partition.chunks
            var low = 0, high = all.count
            while low < high {
                let mid = (low + high) / 2
                if all[mid].start + all[mid].length <= offset { low = mid + 1 } else { high = mid }
            }
            var chunks: [Chunk] = []
            while low < all.count, all[low].start < end {
                chunks.append(all[low])
                low += 1
            }
            // Hold this read's chunks: loading the rest may evict cached ones before the copy.
            var held: [Chunk: [UInt8]] = [:]
            for chunk in chunks { if let bytes = cache[chunk] { held[chunk] = bytes } }
            try await load(chunks.filter { held[$0] == nil }, into: &held)
            for chunk in chunks {
                let from = max(offset, chunk.start), to = min(end, chunk.start + chunk.length)
                // Zero and free chunks stay as the zeroed output.
                if let bytes = held[chunk] {
                    output.replaceSubrange((from - offset)..<(to - offset), with: bytes[(from - chunk.start)..<(to - chunk.start)])
                }
            }
            return output
        }

        private func load(_ chunks: [Chunk], into: inout [Chunk: [UInt8]]) async throws(Failure) {
            let stored = chunks.filter { $0.type != Chunk.zero && $0.type != Chunk.ignore }
            for chunk in stored where ![Chunk.raw, Chunk.zlib, Chunk.adc].contains(chunk.type) { throw .compressionUnsupported }
            // Adjacent compressed chunks share one request.
            var groups: [[Chunk]] = []
            for chunk in stored.sorted(by: { $0.compressedOffset < $1.compressedOffset }) {
                if let group = groups.last, let last = group.last, last.compressedOffset + last.compressedLength == chunk.compressedOffset,
                   chunk.compressedOffset + chunk.compressedLength - group[0].compressedOffset <= DiskImage.maxRequestBytes {
                    groups[groups.count - 1].append(chunk)
                } else {
                    groups.append([chunk])
                }
            }
            for group in groups {
                guard !Task.isCancelled else { throw .cancelled }
                let base = group[0].compressedOffset
                let length = try DiskImage.add(group[group.count - 1].compressedOffset, group[group.count - 1].compressedLength) - base
                let bytes = try await source.read(base, length)
                // One chunk at a time, so only one decompressed buffer is allocated at once.
                for chunk in group {
                    guard !Task.isCancelled else { throw .cancelled }
                    let from = chunk.compressedOffset - base
                    guard from >= 0, chunk.compressedLength <= bytes.count - from else { throw .damaged }
                    let input = bytes[from..<(from + chunk.compressedLength)]
                    if chunk.type == Chunk.raw, input.count != chunk.length { throw .damaged }
                    let output = chunk.type == Chunk.raw ? Array(input)
                        : chunk.type == Chunk.adc ? try DiskImage.decompressADC(input, chunk.length)
                        : try DiskImage.inflate(input, chunk.length)
                    into[chunk] = output
                    remember(chunk, output)
                }
            }
        }

        private func remember(_ chunk: Chunk, _ bytes: [UInt8]) {
            if let old = cache[chunk] { cached -= old.count } else { order.append(chunk) }
            cache[chunk] = bytes
            cached += bytes.count
            var index = 0
            while cached > DiskImage.cacheBytes, index < order.count {
                let key = order[index]
                if key == chunk { index += 1; continue }
                order.remove(at: index)
                cached -= cache.removeValue(forKey: key)?.count ?? 0
            }
        }
    }

    // MARK: HFS+

    struct Extent { let start: Int, count: Int }
    struct Fork { let size: Int, blocks: Int, extents: [Extent] }

    static func parseFork(_ b: [UInt8], _ at: Int) throws(Failure) -> Fork {
        var extents: [Extent] = []
        for index in 0..<8 {
            let count = try u32(b, at + 20 + index * 8)
            if count == 0 { break }
            extents.append(Extent(start: try u32(b, at + 16 + index * 8), count: count))
        }
        return Fork(size: try u64(b, at), blocks: try u32(b, at + 12), extents: extents)
    }

    static func hfsDate(_ seconds: Int) -> Date? {
        seconds == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(seconds - 2_082_844_800))
    }

    static let privateFiles = "\0\0\0\0HFS+ Private Data"
    static let hiddenRootNames: Set<String> = [privateFiles, ".HFS+ Private Directory Data\r", ".journal", ".journal_info_block"]
    static let rootFolder = 2

    final class Volume: Sendable {
        let disk: PartitionReader
        let blockSize: Int
        let overflow: [String: [Extent]]

        init(disk: PartitionReader, blockSize: Int, overflow: [String: [Extent]] = [:]) {
            self.disk = disk
            self.blockSize = blockSize
            self.overflow = overflow
        }

        static func open(_ disk: PartitionReader) async throws(Failure) -> (Volume, catalog: Fork)? {
            let header = try await disk.read(1024, 512)
            let signature = ascii(header, 0, 2)
            guard signature == "H+" || signature == "HX" else { return nil }
            let blockSize = try u32(header, 40)
            guard blockSize >= 512, blockSize <= 1 << 20, blockSize & (blockSize - 1) == 0 else { throw .damaged }
            let extentsFork = try parseFork(header, 192)
            var overflow: [String: [Extent]] = [:]
            var overflowExtents = 0
            if extentsFork.size > 0 {
                // The extents file itself never overflows, so a volume without overflow extents can read it.
                try await Volume(disk: disk, blockSize: blockSize).walkLeaves(extentsFork) { node, offset throws(Failure) in
                    guard try u16(node, offset) == 10, offset + 76 <= node.count else { return }
                    let forkType = Int(node[offset + 2])
                    let key = "\(try u32(node, offset + 4)):\(forkType)"
                    var extents = overflow[key] ?? []
                    for index in 0..<8 {
                        let count = try u32(node, offset + 12 + index * 8 + 4)
                        if count == 0 { break }
                        overflowExtents += 1
                        guard overflowExtents <= DiskImage.maxOverflowExtents else { throw .damaged }
                        extents.append(Extent(start: try u32(node, offset + 12 + index * 8), count: count))
                    }
                    overflow[key] = extents
                }
            }
            return (Volume(disk: disk, blockSize: blockSize, overflow: overflow), try parseFork(header, 272))
        }

        func extents(_ fileId: Int, _ fork: Fork) -> [Extent] {
            var extents = fork.extents
            if extents.reduce(0, { $0 + $1.count }) < fork.blocks { extents += overflow["\(fileId):0"] ?? [] }
            return extents
        }

        func readFork(_ fileId: Int, _ fork: Fork, length: Int? = nil) async throws(Failure) -> [UInt8] {
            let length = length ?? fork.size
            var output: [UInt8] = []
            output.reserveCapacity(min(length, DiskImage.maxCatalogBytes))
            for extent in extents(fileId, fork) where output.count < length {
                let take = min(try mul(extent.count, blockSize), length - output.count)
                output += try await disk.read(try mul(extent.start, blockSize), take)
            }
            guard output.count >= length else { throw .damaged }
            return output
        }

        /// Visits every record in a B-tree's leaf chain.
        func walkLeaves(_ fork: Fork, fileId: Int = 3, _ visit: ([UInt8], Int) throws(Failure) -> Void) async throws(Failure) {
            guard fork.size <= DiskImage.maxCatalogBytes else { throw .tooLarge }
            let tree = try await readFork(fileId, fork)
            let nodeSize = try u16(tree, 32)
            guard nodeSize >= 512, nodeSize <= 32768, tree.count >= nodeSize else { throw .damaged }
            let totalNodes = min(try u32(tree, 36), tree.count / nodeSize)
            var next = try u32(tree, 24)
            var visited = Set<Int>()
            while next != 0 {
                // A leaf chain that loops back would visit its records again.
                guard next < totalNodes, visited.insert(next).inserted else { throw .damaged }
                let node = Array(tree[(next * nodeSize)..<((next + 1) * nodeSize)])
                guard Int8(bitPattern: node[8]) == -1 else { throw .damaged }
                let records = try u16(node, 10)
                for index in 0..<records {
                    let offset = try u16(node, nodeSize - 2 * (index + 1))
                    guard offset >= 14, offset < nodeSize - 2 * records else { throw .damaged }
                    try visit(node, offset)
                }
                next = try u32(node, 0)
            }
        }
    }

    struct CatalogFile {
        let parentId: Int, name: String, fileId: Int, fork: Fork, modified: Date?, type: String, creator: String, linkId: Int
        let compressed: Bool
    }

    typealias Entry = Archive.Entry

    struct Listing: Sendable {
        let volume: String
        let entries: [Entry]
        fileprivate let contents: [String: CatalogFile]
        fileprivate let reader: Volume

        /// A listed file's contents, at most `limit` bytes.
        func readFile(_ path: String, limit: Int) async throws(Failure) -> Data {
            guard let file = contents[path] else { throw .entryUnavailable }
            if file.compressed { throw .entryCompressed }
            guard file.fork.size <= limit else { throw .entryTooLarge }
            return Data(try await reader.readFork(file.fileId, file.fork))
        }
    }

    static func list(_ source: any Source) async throws(Failure) -> Listing {
        guard source.size >= sector else { throw .unsupported }
        let trailer = try await source.read(source.size - sector, sector)
        guard ascii(trailer, 0, 4) == "koly" else {
            let head = try await source.read(0, min(8, source.size))
            if ["encrcdsa", "cdsaencr"].contains(ascii(head, 0, 8)) { throw .encrypted }
            throw .unsupported
        }
        let plistOffset = try u64(trailer, 216), plistLength = try u64(trailer, 224)
        guard plistLength != 0 else { throw .unsupported }
        guard plistLength <= maxPlistBytes else { throw .metadataTooLarge }
        guard plistOffset <= source.size - plistLength else { throw .damaged }
        let plist = String(decoding: try await source.read(plistOffset, plistLength), as: UTF8.self)
        let partitions = try parsePartitions(plist, dataForkOffset: try u64(trailer, 24))
        let typePattern = try! NSRegularExpression(pattern: #"\(([^():]+):\s*-?\d+\)\s*$"#)
        let skipPattern = try! NSRegularExpression(pattern: #"\b(?:MBR|GPT|DDM)\b|Apple_Free|Apple_partition_map|Driver|Patches"#, options: .caseInsensitive)
        var apfs = false, empty = false
        var failure: Failure?, catalogFailure: Failure?
        for partition in partitions {
            // UDIF names end in "(<type> : <index>)". A name without one is only a volume label, so the partition is
            // probed instead of being skipped by a word in it.
            let name = partition.name
            let type = typePattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
                .flatMap { Range($0.range(at: 1), in: name) }.map { String(name[$0]) } ?? ""
            if type.range(of: "Apple_APFS", options: .caseInsensitive) != nil { apfs = true; continue }
            // Partition maps, free space and the GPT copies cannot hold a volume.
            if skipPattern.firstMatch(in: type, range: NSRange(type.startIndex..., in: type)) != nil { continue }
            let disk = PartitionReader(source, partition)
            if disk.size < 1536 { continue }
            let opened: (Volume, catalog: Fork)?
            do throws(Failure) {
                opened = try await Volume.open(disk)
                if opened == nil, ascii(try await disk.read(0, 64), 32, 4) == "NXSB" { apfs = true }
            } catch {
                if error == .cancelled { throw error }
                // One unreadable partition must not hide a later volume.
                failure = failure ?? error
                continue
            }
            guard let opened else { continue }
            let listing: Listing?
            do throws(Failure) { listing = try await readCatalog(opened.0, opened.catalog) } catch {
                if error == .cancelled { throw error }
                // An unreadable catalog must not hide a later volume, nor pass for an empty one.
                catalogFailure = catalogFailure ?? error
                continue
            }
            // An empty volume, such as a blank scratch partition, must not hide a later one.
            if let listing { return listing }
            empty = true
        }
        if let catalogFailure { throw catalogFailure }
        if empty { throw .empty }
        if apfs { throw .apfs }
        throw failure ?? .unsupported
    }

    /// A volume's catalog, or nil when it holds no entries.
    static func readCatalog(_ volume: Volume, _ catalog: Fork) async throws(Failure) -> Listing? {
        var folders: [Int: (parentId: Int, name: String, modified: Date?)] = [:]
        var files: [CatalogFile] = []
        var volumeName = ""
        var records = 0
        try await volume.walkLeaves(catalog, fileId: 4) { node, offset throws(Failure) in
            records += 1
            guard records <= maxEntries * 2 else { throw .tooManyEntries }
            let keyLength = try u16(node, offset), parentId = try u32(node, offset + 2)
            let nameLength = try u16(node, offset + 6)
            guard keyLength >= 6, 8 + nameLength * 2 <= keyLength + 2, offset + 8 + nameLength * 2 <= node.count else { throw .damaged }
            var units: [UInt16] = []
            units.reserveCapacity(nameLength)
            for index in 0..<nameLength { units.append(UInt16(try u16(node, offset + 8 + index * 2))) }
            let name = String(decoding: units, as: UTF16.self).precomposedStringWithCanonicalMapping
            let data = offset + 2 + keyLength
            guard data + 2 <= node.count else { throw .damaged }
            let type = Int16(bitPattern: UInt16(try u16(node, data)))
            if type == 1 {
                guard data + 88 <= node.count else { throw .damaged }
                let folderId = try u32(node, data + 8)
                if folderId == rootFolder { volumeName = name }
                folders[folderId] = (parentId, name, hfsDate(try u32(node, data + 16)))
            } else if type == 2 {
                guard data + 248 <= node.count else { throw .damaged }
                files.append(CatalogFile(parentId: parentId, name: name, fileId: try u32(node, data + 8), fork: try parseFork(node, data + 88),
                                         modified: hfsDate(try u32(node, data + 16)), type: ascii(node, data + 48, 4),
                                         creator: ascii(node, data + 52, 4), linkId: try u32(node, data + 44),
                                         compressed: node[data + 41] & 0x20 != 0))
            }
        }
        var hiddenFolders = Set<Int>()
        for (id, folder) in folders where folder.parentId == rootFolder && hiddenRootNames.contains(folder.name) { hiddenFolders.insert(id) }
        var paths: [Int: String] = [rootFolder: ""]
        var unreachable = Set<Int>()
        // Iterative where T3 recurses, so a deep or looping folder chain can't exhaust a background thread's stack:
        // walk up to a known folder, then fill in the paths on the way down.
        func folderPath(_ id: Int) -> String? {
            var chain: [Int] = []
            var seen = Set<Int>()
            var current = id
            var base: String?
            while true {
                if let known = paths[current] { base = known; break }
                guard !unreachable.contains(current), chain.count <= 512, !hiddenFolders.contains(current),
                      seen.insert(current).inserted, let folder = folders[current] else { break }
                chain.append(current)
                current = folder.parentId
            }
            guard var path = base else { unreachable.formUnion(chain); unreachable.insert(current); return nil }
            for (index, folderId) in chain.enumerated().reversed() {
                path = path.isEmpty ? folders[folderId]!.name : "\(path)/\(folders[folderId]!.name)"
                // Cached parents restart the depth count, so bound the path itself.
                guard path.utf16.count <= maxPathLength else { unreachable.formUnion(chain[...index]); return nil }
                paths[folderId] = path
            }
            return path
        }
        // Hard links point at an inode file kept in the hidden private folder.
        let privateFolder = folders.first { $0.value.parentId == rootFolder && $0.value.name == privateFiles }?.key
        var inodes: [String: CatalogFile] = [:]
        for file in files where file.parentId == privateFolder && file.name.hasPrefix("iNode") { inodes[file.name] = file }
        func resolve(_ file: CatalogFile) -> CatalogFile {
            file.type == "hlnk" && file.creator == "hfs+" ? inodes["iNode\(file.linkId)"] ?? file : file
        }
        var entries: [Entry] = []
        var contents: [String: CatalogFile] = [:]
        for (id, folder) in folders.sorted(by: { $0.key < $1.key }) where id != rootFolder {
            if let path = folderPath(id), !path.isEmpty { entries.append(Entry(path: path, size: 0, modified: folder.modified, directory: true)) }
        }
        for file in files {
            guard let parent = folderPath(file.parentId) else { continue }
            if file.parentId == rootFolder, hiddenRootNames.contains(file.name) { continue }
            let path = parent.isEmpty ? file.name : "\(parent)/\(file.name)"
            let target = resolve(file)
            contents[path] = target
            entries.append(Entry(path: path, size: target.fork.size, modified: file.modified, directory: false))
        }
        guard entries.count <= maxEntries else { throw .tooManyEntries }
        guard !entries.isEmpty else { return nil }
        for index in entries.indices {
            guard let file = contents[entries[index].path], !entries[index].path.contains("/"), file.type == "slnk", file.creator == "rhap",
                  file.fork.size > 0, file.fork.size <= 1024 else { continue }
            entries[index].link = String(decoding: try await volume.readFork(file.fileId, file.fork), as: UTF8.self)
        }
        return Listing(volume: volumeName, entries: entries, contents: contents, reader: volume)
    }
}
