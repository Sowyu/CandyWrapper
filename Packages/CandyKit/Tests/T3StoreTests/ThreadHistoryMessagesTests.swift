import Foundation
import T3Protocol
import Testing
@testable import T3Store

// Pruned off-window messages (282678e9c4 #48472): threadHistoryMerge.ts:315-482 and threads.ts:1344 at 6316.

private let base = """
    {"thread":{"id":"thread-1","title":"T"},"runs":[],"attempts":[],"nodes":[],"subagents":[],
     "providerSessions":[],"providerThreads":[],"providerTurns":[],"runtimeRequests":[],"messages":[],"plans":[],
     "turnItems":[],"checkpointScopes":[],"checkpoints":[],"contextHandoffs":[],"contextTransfers":[],
     "visibleTurnItems":[],"updatedAt":"2026-01-01T00:00:00.000Z"}
    """

private func reply(_ id: String, ordinal: Int, run: String = "r1", text: String = "done", omitted: Bool = false) -> TurnItem {
    let omit = omitted ? #","textOmitted":true"# : ""
    return turnItem(#"{"id":"\#(id)","type":"assistant_message","runId":"\#(run)","ordinal":\#(ordinal),"text":"\#(text)","messageId":"m-\#(id)","streaming":false,"startedAt":"2026-01-01T00:00:0\#(ordinal)Z"\#(omit)}"#)
}

private func prompt(_ id: String, ordinal: Int, run: String = "r1") -> TurnItem {
    turnItem(#"{"id":"\#(id)","type":"user_message","runId":"\#(run)","ordinal":\#(ordinal),"text":"go","messageId":"m-\#(id)","createdBy":"user","creationSource":"composer","attachments":[],"startedAt":"2026-01-01T00:00:0\#(ordinal)Z"}"#)
}

private func message(_ item: TurnItem) -> ConversationMessage {
    ThreadReduction.messageFromHistoryTurnItem(item)!
}

private func projection(_ items: [TurnItem], messages: [ConversationMessage], runs: String = "[]") -> ThreadProjection {
    var p = decode(ThreadProjection.self, base.replacingOccurrences(of: #""runs":[]"#, with: #""runs":\#(runs)"#))
    p.turnItems = items
    p.visibleTurnItems = items.enumerated().map { ProjectedTurnItem(local: $1, position: $0) }
    p.messages = messages
    return p
}

@Suite struct ThreadHistoryMessagesTests {
    @Test func optsInOnTheSnapshotAndSubscription() async throws {
        #expect(ThreadHistoryRequest.boundedSnapshotPath("t").contains("pruneOffWindowMessages=1"))
        let input = await ThreadStore(threadId: "t", onChange: {}).subscribeInput()
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as? [String: Any]
        #expect(object?["acceptPrunedOffWindowMessages"] as? Bool == true)
    }

    @Test func aTurnItemBecomesItsMessage() {
        let m = message(prompt("u", ordinal: 1))
        #expect(m.id == "m-u" && m.role == "user" && m.text == "go" && m.createdBy == "user" && m.createdAt.raw == "2026-01-01T00:00:01Z")
        let a = message(reply("a", ordinal: 2))
        #expect(a.role == "assistant" && a.createdBy == "agent" && a.creationSource == "provider" && !a.streaming)
        #expect(ThreadReduction.messageFromHistoryTurnItem(reply("x", ordinal: 3, omitted: true)) == nil)
        #expect(ThreadReduction.messageFromHistoryTurnItem(turnItem(#"{"id":"c","type":"command_execution","ordinal":1}"#)) == nil)
    }

    /// A page whose items have no message records restores them in order; records already held stay as they are.
    @Test func aPageRestoresPrunedMessagesAndKeepsHeldOnes() {
        let held = { var m = message(reply("a3", ordinal: 3)); m.text = "newer"; return m }()
        let window = projection([reply("a3", ordinal: 3), reply("a4", ordinal: 4)], messages: [held, message(reply("a4", ordinal: 4))])
        let page = [prompt("u1", ordinal: 1), reply("a2", ordinal: 2), reply("a3", ordinal: 3, text: "older")].map { ProjectedTurnItem(local: $0) }
        let merged = ThreadReduction.mergeRestoredHistoryMessages(window, page)
        #expect(merged.messages.map(\.id.rawValue) == ["m-u1", "m-a2", "m-a3", "m-a4"])
        #expect(merged.messages.first { $0.id == "m-a3" }?.text == "newer")
    }

    @Test func rolledBackOmittedAndInheritedRowsStayOut() {
        let runs = #"[{"id":"r0","threadId":"thread-1","ordinal":0,"status":"rolled_back","requestedAt":"2026-01-01T00:00:00Z"}]"#
        let window = projection([], messages: [], runs: runs)
        var inherited = ProjectedTurnItem(local: reply("i", ordinal: 1))
        inherited.visibility = "inherited"
        inherited.sourceThreadId = "parent"
        let page = [ProjectedTurnItem(local: reply("rb", ordinal: 1, run: "r0")), ProjectedTurnItem(local: reply("o", ordinal: 2, omitted: true)), inherited]
        #expect(ThreadReduction.mergeRestoredHistoryMessages(window, page).messages.isEmpty)
    }

    /// The pruned snapshot plus its history page holds every message the full thread has.
    @Test func aPrunedSnapshotPagesBackToTheFullMessages() {
        let items = [prompt("u1", ordinal: 1), reply("a2", ordinal: 2), reply("a3", ordinal: 3), reply("a4", ordinal: 4)]
        let full = projection(items, messages: items.map(message))
        var reducer = ThreadReducer(threadId: "thread-1")
        // The window holds the last reply and the turn's prompt; the server pruned the two replies before it.
        reducer.applySnapshot(ThreadDetailSnapshot(snapshotSequence: 1, projection: projection([items[3]], messages: [message(items[0]), message(items[3])]),
                                                   historyCursor: .value("c1"), hasMoreHistory: true))
        reducer.applyHistoryPage(ThreadHistoryPage(snapshotSequence: 1, items: items[0...2].map { ProjectedTurnItem(local: $0) }, nextCursor: nil, hasMoreHistory: false),
                                 requestCursor: "c1")
        #expect(reducer.projection?.messages.map(\.id) == full.messages.map(\.id))
    }
}
