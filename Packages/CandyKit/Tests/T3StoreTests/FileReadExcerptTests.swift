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
}
