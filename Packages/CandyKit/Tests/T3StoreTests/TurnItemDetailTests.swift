import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// The omitted-output marker and the `orchestration.getTurnItem` request and result.
@Suite struct TurnItemDetailTests {
    /// The recorded `ls -la && git status --short` call (03-turn2): settled, `outputOmitted`, no output.
    private func recordedCommand() throws -> ProjectedTurnItem {
        let projections = try recordedThreadStreams("03-turn2.jsonl").compactMap { replay($0).projection }
        let rows = projections.flatMap(\.visibleTurnItems)
        return try #require(rows.last { $0.item.type == .commandExecution && $0.item.outputOmitted })
    }

    @Test func theReducerKeepsTheOmittedMarker() throws {
        let row = try recordedCommand()
        #expect(row.item.output == nil)
        #expect(row.item.input?.stringValue == "ls -la && git status --short")
        #expect(TurnItemDetail.needsFetch(row.item))
        #expect(row.item.status == .completed)
        #expect(TurnItemDetail.revision(row.item) == row.item.updatedAt.raw)
    }

    @Test func theRequestNamesTheSourceItemAndRevision() throws {
        let row = try recordedCommand()
        let request = TurnItemDetail.request(row)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        #expect(json == [
            "threadId": row.sourceThreadId.rawValue,
            "itemId": row.sourceItemId.rawValue,
            "revision": row.item.updatedAt.raw,
        ])
    }

    @Test func aRunningItemKeepsOneRevision() {
        let item = turnItem(#"{"id":"i","type":"command_execution","input":"seq 1 9","outputOmitted":true,"status":"running","updatedAt":"2026-01-01T00:00:05Z"}"#)
        #expect(TurnItemDetail.revision(item) == "live")
    }

    @Test func whichItemsFetch() {
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"command_execution","input":"ls","output":"a"}"#)))
        #expect(TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"Read","input":{},"outputOmitted":true}"#)))
        #expect(TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"x","input":{"summary":"{…","truncated":true}}"#)))
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"x","input":{"a":1}}"#)))
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"reasoning","text":"t","streaming":false,"outputOmitted":true}"#)))
        // 6316 previews (itemDetail.ts:318-340). A 5258 server sends the whole thought unmarked, which never fetches.
        #expect(TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"reasoning","text":"Pre","streaming":false,"textOmitted":true}"#)))
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"reasoning","text":"Whole thought","streaming":false}"#)))
        // Subagent and checkpoint cards draw from the previews and `filesTotal`.
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"subagent","prompt":"","promptOmitted":true,"result":null}"#)))
        #expect(!TurnItemDetail.needsFetch(turnItem(#"{"id":"i","type":"checkpoint","files":[],"filesOmitted":true,"filesTotal":{"count":3,"additions":1,"deletions":0}}"#)))
    }

    @Test func aPreviewedThoughtResolvesToItsWholeText() {
        let full = GetTurnItemResult(item: turnItem(#"{"id":"i","type":"reasoning","text":"**Plan**\nthe whole thought","streaming":false}"#))
        #expect(TurnItemDetail.resolve(full, wireType: .reasoning) == .text("**Plan**\nthe whole thought"))
        #expect(TurnItemDetail.resolve(full, wireType: .commandExecution) == .mismatch)
        #expect(TurnItemDetail.resolve(GetTurnItemResult(item: nil), wireType: .reasoning) == .gone)
    }

    @Test func resultsResolveToWhatTheRowShows() throws {
        let gone = decode(GetTurnItemResult.self, #"{"item":null}"#)
        #expect(TurnItemDetail.resolve(gone, wireType: .commandExecution) == .gone)

        let command = GetTurnItemResult(item: turnItem(#"{"id":"i","type":"command_execution","input":"ls","output":"a\nb\n"}"#))
        #expect(TurnItemDetail.resolve(command, wireType: .commandExecution) == .output("a\nb\n"))
        #expect(TurnItemDetail.resolve(command, wireType: .dynamicTool) == .mismatch)

        let blank = GetTurnItemResult(item: turnItem(#"{"id":"i","type":"command_execution","input":"true","output":"  "}"#))
        #expect(TurnItemDetail.resolve(blank, wireType: .commandExecution) == .output(nil))

        let claudeBash = GetTurnItemResult(item: turnItem(#"{"id":"i","type":"command_execution","input":"x","output":"{\"stdout\":\"out\",\"stderr\":\"err\",\"interrupted\":false}"}"#))
        #expect(TurnItemDetail.resolve(claudeBash, wireType: .commandExecution) == .output("out\nerr"))

        let mcp = GetTurnItemResult(item: turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"t","input":{},"output":{"content":[{"type":"text","text":"one"},{"type":"text","text":"two"}],"isError":false}}"#))
        #expect(TurnItemDetail.resolve(mcp, wireType: .dynamicTool) == .output("one\ntwo"))
    }

    /// itemDetail.ts:24-29, 207-221 and toolOutput.ts:236-293: readable images leave the text and load as assets.
    @Test func outputImagesLoadAsAssets() {
        let claude = turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"Read","input":{},"output":[{"type":"image","source":{"type":"base64","media_type":"image/PNG"}},{"type":"text","text":"done"},{"type":"image","mimeType":"image/svg+xml"},{"type":"image","mimeType":"image/webp","data":"AA=="}]}"#)
        #expect(TurnItemDetail.resolve(GetTurnItemResult(item: claude), wireType: .dynamicTool) == .output("done\n[image]", images: 2))
        let only = turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"t","input":{},"output":{"content":[{"type":"image","mimeType":"image/png"}]}}"#)
        #expect(TurnItemDetail.resolve(GetTurnItemResult(item: only), wireType: .dynamicTool) == .output(nil, images: 1))
        let url = turnItem(#"{"id":"i","type":"dynamic_tool","toolName":"t","input":{},"output":[{"type":"image","source":{"type":"url","url":"x"},"mimeType":"image/png"}]}"#)
        #expect(TurnItemDetail.resolve(GetTurnItemResult(item: url), wireType: .dynamicTool) == .output("[image]", images: 0))
        let image = ToolOutputImage(threadId: ThreadId("t"), itemId: TurnItemId("i"), index: 1)
        #expect(image.resource == .object(["_tag": .string("tool-output-image"), "threadId": .string("t"), "itemId": .string("i"), "index": .number(1)]))
        #expect(String(data: try! JSONEncoder().encode(image.resource["index"]), encoding: .utf8) == "1")
    }

    @Test func longOutputKeepsOnlyWhatTheBoxCanShow() {
        let long = (1...20000).map(String.init).joined(separator: "\n") + "\n… output truncated for transport"
        let item = turnItem(#"{"id":"i","type":"command_execution","input":"seq 1 20000","output":\#(String(data: try! JSONEncoder().encode(long), encoding: .utf8)!)}"#)
        guard case .output(let text?, _) = TurnItemDetail.resolve(GetTurnItemResult(item: item), wireType: .commandExecution) else {
            Issue.record("no output"); return
        }
        #expect(text.hasPrefix("1\n2\n3\n"))
        #expect(text.split(separator: "\n").count == TurnItemDetail.keptLines)
        #expect(text.utf8.count <= TurnItemDetail.keptBytes)
    }

    /// Images past the 8-image preview limit read "[image]" (itemDetail.ts:29, f05599504a).
    @Test func imagesPastThePreviewLimitReadAsImage() {
        let image: JSONValue = .object(["type": .string("image"), "data": .string("AA=="), "mimeType": .string("image/png")])
        let content: JSONValue = .object(["content": .array(Array(repeating: image, count: 9) + [.object(["type": .string("text"), "text": .string("done")])])])
        #expect(TurnItemDetail.formatToolValue(content) == "[image]\ndone")
        // Nested images are not output blocks, so they never preview.
        #expect(TurnItemDetail.formatToolValue(.array([.array([image])])) == "[image]")
    }

    /// #30389 (itemDetail.ts:52-61 at 4928): an MCP result with images shows its structured content, and the
    /// previewed images leave no marker; one with text and no images keeps its text.
    @Test func mcpResultsWithImagesShowStructuredContent() {
        let image: JSONValue = .object(["type": .string("image"), "data": .string("AA=="), "mimeType": .string("image/png")])
        let structured: JSONValue = .object(["width": .number(800)])
        let withImage: JSONValue = .object(["content": .array([.object(["type": .string("text"), "text": .string("shot")]), image]),
                                            "structuredContent": structured])
        #expect(TurnItemDetail.formatToolValue(withImage) == "{\n  \"width\" : 800\n}")
        let textOnly: JSONValue = .object(["content": .array([.object(["type": .string("text"), "text": .string("ok")])]),
                                           "structuredContent": structured])
        #expect(TurnItemDetail.formatToolValue(textOnly) == "ok")
        let empty: JSONValue = .object(["content": .array([]), "structuredContent": structured])
        #expect(TurnItemDetail.formatToolValue(empty) == "{\n  \"width\" : 800\n}")
    }
}
