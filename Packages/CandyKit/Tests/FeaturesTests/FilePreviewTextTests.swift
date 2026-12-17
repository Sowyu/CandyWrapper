import Foundation
import Testing
@testable import Features

/// filePreview.test.ts, largeText.worker.test.ts and fullFileText.test.ts at 6347.
struct FilePreviewTextTests {
    func text(_ bytes: [UInt8], truncated: Bool = false) -> String? {
        try? FilePreviewText.decode(Data(bytes), truncated: truncated).get().text
    }

    @Test func rejectsBinaryAndBytesNoEncodingReads() {
        #expect(throws: FilePreviewText.Failure.binary) { try FilePreviewText.decode(Data([65, 0, 66])).get() }
        #expect(throws: FilePreviewText.Failure.notUTF8) { try FilePreviewText.decode(Data([255])).get() }
        // Excel on Western Windows saves "Café" as 43 61 66 E9, which is neither UTF-8 nor GB18030 (#47370).
        #expect(throws: FilePreviewText.Failure.notUTF8) { try FilePreviewText.decode(Data("Name,Place\nAnna,Caf".utf8) + [0xE9, 0x0A]).get() }
        // UTF-16 holds NUL bytes.
        #expect(throws: FilePreviewText.Failure.binary) { try FilePreviewText.decode("hi".data(using: .utf16LittleEndian)!).get() }
    }

    @Test func decodesGBKInsteadOfRejectingIt() {
        let gbk: [UInt8] = [0x2F, 0x2F, 0x20, 0xD6, 0xD0, 0xCE, 0xC4, 0xD7, 0xA2, 0xCA, 0xCD, 0x0A, 0x69, 0x6E, 0x74,
                            0x20, 0x61, 0x20, 0x3D, 0x20, 0x31, 0x3B, 0x0A]
        #expect(text(gbk) == "// 中文注释\nint a = 1;\n")
        // Every byte pair here is also a Hangul syllable in CP949.
        let hello: [UInt8] = [0xC4, 0xE3, 0xBA, 0xC3]
        #expect(text(hello) == "你好")
        #expect(text(hello + hello + hello + hello) == "你好你好你好你好")
    }

    /// #50555.
    @Test func cp949IsNotReadAsChinese() {
        let cp949: [UInt8] = [0xB9, 0xE8, 0xC1, 0xA4, 0xB9, 0xF8, 0xC8, 0xA3, 0x2C, 0xB0, 0xC7, 0xC1, 0xB6, 0x20, 0x31,
                              0xC1, 0xB8, 0x20, 0x4F, 0x50, 0x0A, 0x31, 0x30, 0x32, 0x34, 0x31, 0x30, 0x2C, 0x37, 0x35,
                              0x2E, 0x36, 0x36, 0x34, 0x38, 0x0A]
        #expect(text(cp949) == "배정번호,건조 1존 OP\n102410,75.6648\n")
        #expect(text(Array(cp949[4..<21])) == "번호,건조 1존 OP\n")
        #expect(text(Array(cp949[0..<8])) == "배정번호")
        let words: [(String, [UInt8])] = [
            ("안녕하세요", [0xBE, 0xC8, 0xB3, 0xE7, 0xC7, 0xCF, 0xBC, 0xBC, 0xBF, 0xE4]),
            ("괜찮습니다", [0xB1, 0xA6, 0xC2, 0xFA, 0xBD, 0xC0, 0xB4, 0xCF, 0xB4, 0xD9]),
            ("쉽습니다", [0xBD, 0xB1, 0xBD, 0xC0, 0xB4, 0xCF, 0xB4, 0xD9]),
        ]
        for (word, bytes) in words { #expect(text(bytes) == word) }
    }

    @Test func prefersUTF8AndDropsItsBOM() {
        #expect(text(Array("// 中文注释\n".utf8)) == "// 中文注释\n")
        #expect(text([0xEF, 0xBB, 0xBF] + Array("a".utf8)) == "a")
    }

    /// A cut file drops the character the cut split, in either encoding, but never bytes that are invalid anyway.
    @Test func truncatedFilesDropASplitCharacter() {
        #expect(text(Array(Array("a中".utf8).dropLast()), truncated: true) == "a")
        #expect(text([0x61, 0xD6, 0xD0, 0xCE], truncated: true) == "a中")
        // A whole file with a split UTF-8 character is not UTF-8; T3 then reads it as GB18030.
        #expect(text(Array(Array("a中".utf8).dropLast())) == "a涓")
        #expect(text([0x61, 0xFF], truncated: true) == nil)
        // Past the 1 MB cap the read is cut even when the caller did not say so.
        let long = Data(repeating: 0x61, count: FilePreviewText.maxBytes - 1) + Data("中".utf8)
        let decoded = try? FilePreviewText.decode(long).get()
        #expect(decoded?.truncated == true && decoded?.text.count == FilePreviewText.maxBytes - 1)
    }

    /// #52236, #47298: a file read in pieces counts every piece, and a character split between reads stays whole.
    @Test func detectorReadsInPieces() {
        let korean = "배정번호,건조 1존 OP 안녕하세요\n".data(using: FilePreviewText.cp949)!
        var detector = FilePreviewText.LegacyDetector()
        for i in stride(from: 0, to: korean.count, by: 3) { detector.push(korean[i..<min(korean.count, i + 3)]) }
        #expect(detector.encoding == FilePreviewText.cp949)
        let chinese = "// 中文注释，你好世界\n".data(using: FilePreviewText.gb18030)!
        var other = FilePreviewText.LegacyDetector()
        for i in stride(from: 0, to: chinese.count, by: 5) { other.push(chinese[i..<min(chinese.count, i + 5)]) }
        #expect(other.encoding == FilePreviewText.gb18030)
    }

    @Test func largeTextIndexReadsGBKLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gbk-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = (0..<40000).map { "第\($0)行 中文注释" }
        try lines.joined(separator: "\n").data(using: FilePreviewText.gb18030)!.write(to: url)
        let index = try LargeTextIndex.build(url)
        #expect(index.encoding == FilePreviewText.gb18030)
        let data = try Data(contentsOf: url)
        #expect(LargeTextIndex.line(data.subdata(in: index.range(of: 39999)), encoding: index.encoding) == lines[39999])
        // A Windows-1252 file reads as neither and its lines fail.
        let latin = Data("Caf".utf8) + [0xE9, 0x0A]
        #expect(LargeTextIndex.line(latin, encoding: FilePreviewText.gb18030) == nil)
    }
}
