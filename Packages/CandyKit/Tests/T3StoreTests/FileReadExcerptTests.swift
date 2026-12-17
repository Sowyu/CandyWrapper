import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// `fileReadExcerpt` (6316 packages/client-runtime/src/work-log/itemDetail.ts:399-500): the two provider shapes.
@Suite struct FileReadExcerptTests {
    @Test func claudeReadOfARange() throws {
        let item = turnItem(#"{"id":"i","type":"dynamic_tool","status":"completed","toolName":"Read","input":{"file_path":"/repo/src/a.ts","offset":10,"limit":3},"output":{"type":"text","file":{"filePath":"/repo/src/a.ts","content":"one\ntwo\nthree\n","numLines":3,"startLine":10,"totalLines":40}}}"#)
        let excerpt = try #require(FileReadExcerpt.of(item))
        #expect(excerpt == FileReadExcerpt(path: "/repo/src/a.ts", startLine: 10, lines: ["one", "two", "three"]))
        #expect(TurnItemDetail.resolve(GetTurnItemResult(item: item), wireType: .dynamicTool) == .fileRead(excerpt, text: TurnItemDetail.outputText(item)))
    }

    @Test func claudeReadOfAWholeFileHasNoLineNumbers() throws {
        let item = turnItem(#"{"id":"i","type":"dynamic_tool","status":"completed","toolName":"Read","input":{"file_path":"/repo/a.md"},"output":{"type":"text","file":{"filePath":"/repo/a.md","content":"A\nbody","numLines":2,"startLine":1,"totalLines":2}}}"#)
        #expect(try #require(FileReadExcerpt.of(item)).startLine == nil)
    }

    @Test func grokReadFile() throws {
        let item = turnItem(#"{"id":"i","type":"dynamic_tool","status":"completed","toolName":"read_file","input":{"path":"src/b.rs"},"output":{"type":"ReadFile","FileContent":{"absolute_path":"/repo/src/b.rs","raw_output":"fn main() {}\n","offset":5,"total_lines":20}}}"#)
        #expect(FileReadExcerpt.of(item) == FileReadExcerpt(path: "/repo/src/b.rs", startLine: 5, lines: ["fn main() {}"]))
        let whole = turnItem(#"{"id":"i","type":"dynamic_tool","status":"completed","toolName":"read_file","input":{"path":"b.rs"},"output":{"type":"ReadFile","FileContent":{"absolute_path":"/repo/b.rs","raw_output":"a\nb\n","total_lines":3}}}"#)
        #expect(FileReadExcerpt.of(whole)?.startLine == nil)
    }

    @Test func runningOrOmittedReadsAreNotExcerpts() {
        let running = turnItem(#"{"id":"i","type":"dynamic_tool","status":"running","toolName":"Read","input":{},"output":{"type":"text","file":{"filePath":"/a","content":"x","numLines":1,"startLine":1}}}"#)
        #expect(FileReadExcerpt.of(running) == nil)
        let mismatch = turnItem(#"{"id":"i","type":"dynamic_tool","status":"completed","toolName":"Read","input":{},"output":{"type":"text","file":{"filePath":"/a","content":"x\ny","numLines":5,"startLine":1}}}"#)
        #expect(FileReadExcerpt.of(mismatch) == nil)
    }

    // The text shapes, from 6316 itemDetail.test.ts:84-262.
    private static let path = "/repo/src/main.ts"
    private static let body = "  const rows = [\n\n\t];"
    private static let lines = ["  const rows = [", "", "\t];"]

    private func read(_ output: Any, toolName: String = "Read", input: [String: Any] = ["path": path], driver: String? = nil) -> FileReadExcerpt? {
        var fields: [String: Any] = ["id": "i", "type": "dynamic_tool", "status": "completed", "toolName": toolName, "input": input, "output": output]
        if let driver { fields["nativeItemRef"] = ["driver": driver, "nativeId": "read", "strength": "strong"] }
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        return FileReadExcerpt.of(turnItem(json))
    }

    @Test func numberedTextKeepsIndentationAndOffset() {
        let expected = FileReadExcerpt(path: Self.path, startLine: 21, lines: Self.lines)
        #expect(read("   21\t  const rows = [\n   22\t\n   23\t\t];", input: ["file_path": Self.path]) == expected)
        #expect(read([["type": "text", "text": "Read file \(Self.path), lines 21-23\r\n21:   const rows = [\r\n22:\r\n23: \t];"]],
                     input: ["file_path": Self.path]) == expected)
    }

    /// #58051 (6360 itemDetail.test.ts:234-261): an EOF marker inside the body stays a line; a reminder after the
    /// footer is the note.
    @Test func eofMarkerInTheBodyStaysAndAReminderAfterTheFooterIsTheNote() {
        #expect(read("intro\n\n(End of file - total 50 lines)\n\nmore markdown text after example", toolName: "read", input: ["path": "/repo/docs.md"])
                == FileReadExcerpt(path: "/repo/docs.md", startLine: nil,
                                   lines: ["intro", "", "(End of file - total 50 lines)", "", "more markdown text after example"]))
        let note = "<system-reminder>\nProject instructions\n</system-reminder>"
        #expect(read("1:   const rows = [\n2:\n3: \t];\n\n(End of file - total 3 lines)\n\n" + note, toolName: "read", input: ["filePath": Self.path])
                == FileReadExcerpt(path: Self.path, startLine: nil, lines: Self.lines, note: note))
    }

    @Test func wholeTextReadsHaveNoLineNumbers() {
        let whole = FileReadExcerpt(path: Self.path, startLine: nil, lines: Self.lines)
        #expect(read("1:   const rows = [\n2:\n3: \t];", input: ["Path": Self.path, "path": Self.path]) == whole)
        #expect(read(Self.body) == whole)
        #expect(read(["message": "<file name=\"\(Self.path)\" language=\"typescript\" >\n<content>\n\(Self.body)\n</content>\n</file>"]) == whole)
        #expect(read([["type": "content", "content": ["type": "text", "text": "<path>\(Self.path)</path>\n<content>\n1\t  const rows = [\n2\t\n3\t\t];\n</content>"]]]) == whole)
        #expect(read(["content": Self.body]) == whole)
        #expect(read([["type": "text", "text": "Read file \(Self.path), lines 1-3\n1:   const rows = [\n2:\n3: \t];"]]) == whole)
    }

    @Test func continuationNotesStaySeparate() {
        let codex = "[Showing lines 21-23 of 100. Use offset=24 to continue.]"
        #expect(read(Self.body + "\n\n" + codex, toolName: "read", input: ["path": Self.path, "offset": 21])
                == FileReadExcerpt(path: Self.path, startLine: 21, lines: Self.lines, note: codex))
        let capped = "(Output capped at 50 KB. Showing lines 1-3. Use offset=4 to continue.)"
        #expect(read("1:   const rows = [\n2:\n3: \t];\n\n" + capped, toolName: "read", input: ["filePath": Self.path])
                == FileReadExcerpt(path: Self.path, startLine: 1, lines: Self.lines, note: capped))
        let openCode = "(Showing lines 21-23 of 100. Use offset=24 to continue.)\n\n<system-reminder>\nProject instructions\n</system-reminder>"
        #expect(read("21:   const rows = [\n22:\n23: \t];\n\n" + openCode, toolName: "read", input: ["filePath": Self.path, "offset": 21], driver: "opencode")
                == FileReadExcerpt(path: Self.path, startLine: 21, lines: Self.lines, note: openCode))
    }

    @Test func clippedPathEnvelopeShowsWhatArrived() {
        #expect(read("<path>\(Self.path)</path>\n<content>\n21\t  const rows = [\n22\t", input: ["path": Self.path, "start_line": 21, "line_count": 3])
                == FileReadExcerpt(path: Self.path, startLine: 21, lines: Array(Self.lines.prefix(2))))
    }

    @Test func prefixesStripOnlyWhereTheProviderAddsThem() {
        #expect(read("1\tred\n2\tblue\n", input: ["path": "colors.tsv"]) == FileReadExcerpt(path: "colors.tsv", startLine: nil, lines: ["1\tred", "2\tblue"]))
        let text = "1: hello\n2: </content> literal\n3: world"
        #expect(read(text, toolName: "read", input: ["filePath": Self.path], driver: "opencode")?.lines == ["hello", "</content> literal", "world"])
        #expect(read(text, toolName: "read", input: ["filePath": Self.path])?.lines == ["1: hello", "2: </content> literal", "3: world"])
    }

    @Test func unrecognizedTextStaysText() {
        for text in ["Read file \(Self.path), lines 21-23\n21: first\n23: third",
                     "Read file \(Self.path), lines 21-22\n21: first\n22: second\nOutput truncated",
                     "The file could not be read."] {
            #expect(read(text, toolName: "screenshots", input: [:]) == nil)
        }
    }
}
