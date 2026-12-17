import Compression
import Foundation
import Testing
@testable import Features

/// The archive reader against archives built here byte by byte (binaryPreview.worker.ts at 6347).
struct ArchiveTests {
    private func deflate(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: data.count + 1024)
        let n = data.withUnsafeBytes { compression_encode_buffer(&out, out.count, $0.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB) }
        return Data(out.prefix(n))
    }

    private func le(_ v: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8((v >> (8 * $0)) & 0xFF) } }

    /// A ZIP of `files`, each deflated when `deflated` is set.
    private func zip(_ files: [(String, Data)], deflated: Bool = false) -> Data {
        var body = Data(), directory = Data()
        for (name, content) in files {
            let packed = deflated ? deflate(content) : content
            let n = Array(name.utf8)
            let common = le(20, 2) + le(0x800, 2) + le(deflated ? 8 : 0, 2) + le(0, 2) + le(0x5A21, 2) + le(0, 4)
                + le(packed.count, 4) + le(content.count, 4) + le(n.count, 2) + le(0, 2)
            let offset = body.count
            body += le(0x04034B50, 4) + common + n
            body += packed
            directory += le(0x02014B50, 4) + le(20, 2) + common + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4) + n
        }
        return body + directory + le(0x06054B50, 4) + le(0, 4) + le(files.count, 2) + le(files.count, 2)
            + le(directory.count, 4) + le(body.count, 4) + le(0, 2)
    }

    /// One ustar header and its padded content.
    private func tarMember(_ name: String, _ content: Data = Data(), type: Character = "0", size: [UInt8]? = nil) -> Data {
        var h = [UInt8](repeating: 0, count: 512)
        func put(_ s: String, _ at: Int) { for (i, b) in s.utf8.enumerated() { h[at + i] = b } }
        put(name, 0)
        put("0000644", 100)
        put(String(format: "%011o", content.count), 124)
        put(String(format: "%011o", 1_700_000_000), 136)
        put(String(type), 156)
        put("ustar", 257)
        put("00", 263)
        if let size { h.replaceSubrange(124..<136, with: size) }
        for i in 148..<156 { h[i] = 32 }
        put(String(format: "%06o\0 ", h.reduce(0) { $0 + Int($1) }), 148)
        return Data(h) + content + Data(count: (512 - content.count % 512) % 512)
    }

    @Test func zipListsAndOpensEntriesInside() throws {
        let readme = Data("hello\n".utf8)
        let big = Data(repeating: 0x61, count: 5000)
        for deflated in [false, true] {
            let archive = try Archive.open(zip([("docs/", Data()), ("docs/readme.md", readme), ("../escape.txt", readme), ("big.txt", big)], deflated: deflated), name: "a.zip")
            #expect(archive.entries.map(\.path) == ["docs", "docs/readme.md", "big.txt"])
            #expect(archive.entries.map(\.directory) == [true, false, false])
            #expect(try archive.entry("docs/readme.md") == readme)
            #expect(try archive.entry("big.txt") == big)
            #expect(throws: Archive.Failure.entryUnavailable) { try archive.entry("../escape.txt") }
        }
    }

    @Test func tarAndGzipList() throws {
        let tar = tarMember("src/", type: "5") + tarMember("src/main.swift", Data("print(1)\n".utf8)) + tarMember("/etc/passwd", Data("x".utf8))
            + Data(count: 1024)
        let archive = try Archive.open(tar, name: "a.tar")
        #expect(archive.entries.map(\.path) == ["src", "src/main.swift"])
        #expect(archive.entries[1].size == 9 && archive.entries[1].modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(try archive.entry("src/main.swift") == Data("print(1)\n".utf8))
        let gz = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3]) + deflate(tar) + Data(count: 8)
        #expect(try Archive.open(gz, name: "a.tgz").entries.map(\.path) == ["src", "src/main.swift"])
        // A plain .gz holds one file named after it.
        let note = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3]) + deflate(Data("note".utf8)) + Data(count: 8)
        let single = try Archive.open(note, name: "dir/notes.txt.gz")
        #expect(single.entries.map(\.path) == ["notes.txt"])
        #expect(try single.entry("notes.txt") == Data("note".utf8))
    }

    /// binaryPreview.worker.test.ts at 6347 (#46789): `cat a.gz b.gz` opens as one file.
    @Test func joinedGzipMembers() throws {
        func hex(_ s: String) -> Data { Data(stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }) }
        let first = hex("1f8b08000000000000034bcb2c2a2ee102002ab34ac706000000")
        let second = hex("1f8b08000000000000032b4e4dcecf4be102007ec00f0607000000")
        let joined = try Archive.open(first + second, name: "joined.gz")
        #expect(joined.entries.map(\.path) == ["joined"] && joined.entries.first?.size == 13)
        #expect(String(decoding: try joined.entry("joined"), as: UTF8.self) == "first\nsecond\n")
        // A stored block whose data is a gzip header run.
        let run = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3, 0x01, 5, 0, 0xFA, 0xFF, 0x1F, 0x8B, 8, 0, 0x0A]) + Data(count: 8)
        #expect(try Archive.open(run + second, name: "run.gz").entries.first?.size == 12)
        // Twenty members, and trailing zeros after the last.
        let many = Data((0..<20).flatMap { _ in first }) + Data(count: 16)
        #expect(try Archive.open(many, name: "many.gz").entries.first?.size == 120)
        // Truncated members fail without trapping.
        for cut in [3, 12, first.count - 4, first.count + 15] {
            #expect(throws: Archive.Failure.self) { try Archive.open((first + second).prefix(cut), name: "cut.gz") }
        }
    }

    @Test func limitsHold() throws {
        let zeros = deflate(Data(count: 1_000_000))
        #expect(throws: Archive.Failure.expandedTooLarge) { try Archive.inflate(zeros, limit: 1000) }
        #expect(throws: Archive.Failure.tooLarge) { try Archive.open(Data(count: Archive.maxBytes + 1), name: "a.zip") }
        #expect(throws: Archive.Failure.damaged) { try Archive.open(Data("not a zip".utf8), name: "a.zip") }
        // A 1 MB file declared inside a 2 KB ZIP passes the 200x ratio.
        #expect(throws: Archive.Failure.expandedTooLarge) { try Archive.open(zip([("z", Data(count: 1_000_000))], deflated: true), name: "z.zip") }
        for (path, safe) in [("a/b", "a/b"), ("./a//b/", "a/b"), ("../a", nil), ("/a", nil), ("a/../../b", nil), ("C:/x", nil), ("a\\b", "a/b")] as [(String, String?)] {
            #expect(Archive.safePath(path) == safe, "\(path)")
        }
    }

    /// Headers that name absurd sizes and dates fail or drop the date; they don't trap.
    @Test func hostileTarHeadersFail() throws {
        func pax(_ key: String, _ value: String) -> Data {
            let rest = " \(key)=\(value)\n"
            let length = (1...3).map { rest.utf8.count + $0 }.first { String($0).count + rest.utf8.count == $0 }!
            return tarMember("pax", Data("\(length)\(rest)".utf8), type: "x")
        }
        let huge: [UInt8] = [0x80, 0, 0, 0, 0x7F] + [UInt8](repeating: 0xFF, count: 7)
        #expect(throws: Archive.Failure.entryDamaged) { try Archive.open(tarMember("a", size: huge), name: "a.tar") }
        #expect(throws: Archive.Failure.entryDamaged) { try Archive.open(pax("size", "\(Int.max)") + tarMember("a"), name: "a.tar") }
        #expect(throws: Archive.Failure.metadataDamaged) { try Archive.open(pax("mtime", "inf") + tarMember("a"), name: "a.tar") }
        let late = try Archive.open(pax("mtime", "99999999999999999999") + tarMember("a") + Data(count: 1024), name: "a.tar")
        #expect(late.entries.map(\.path) == ["a"] && late.entries[0].modified == nil)
    }

    @MainActor @Test func folderRowsSumSizesAndSortFoldersFirst() {
        let entries = [Archive.Entry(path: "b.txt", size: 1, modified: nil, directory: false),
                       Archive.Entry(path: "a/x10.txt", size: 2, modified: nil, directory: false),
                       Archive.Entry(path: "a/x9.txt", size: 3, modified: nil, directory: false),
                       Archive.Entry(path: "a", size: 0, modified: nil, directory: true)]
        let root = ArchiveFileView.rows(entries, folder: "")
        #expect(root.map(\.name) == ["a", "b.txt"])
        #expect(root[0].size == 5 && root[0].directory)
        #expect(ArchiveFileView.rows(entries, folder: "a/").map(\.name) == ["x9.txt", "x10.txt"])
        #expect(ArchiveFileView.text(Data([0x61, 0, 0x62])) == nil)
        #expect(FilePreviewKind.of("x/y.TGZ") == .archive && FilePreviewKind.of("a.zip").isAsset)
    }
}
