import Foundation
import T3Protocol
import Testing
@testable import T3Store

// `text-delta` items (d7cdf038b0 #48441, orchestrationV2Projection.ts:533-720 at 6316) against the full events they
// replace: each scenario feeds a store the full stream and another the delta stream, through `applyWire` as the
// socket does, and the two projections must match exactly.

private func json(_ object: [String: Any]) -> JSONValue {
    // swiftlint:disable:next force_try
    try! JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: object))
}

private func at(_ second: Int) -> String { String(format: "2026-01-01T00:01:%02d.000Z", second) }
private let start = "2026-01-01T00:00:00.000Z"

private func answerItem(text: String?, done: Bool, updatedAt: String) -> [String: Any] {
    var o: [String: Any] = ["id": "ti1", "threadId": "thread-1", "type": "assistant_message", "ordinal": 2, "runId": "run-1",
                            "messageId": "m1", "status": done ? "completed" : "running", "streaming": !done,
                            "startedAt": start, "completedAt": done ? updatedAt : NSNull(), "updatedAt": updatedAt]
    if let text { o["text"] = text } else { o["textOmitted"] = true; o["text"] = "" }
    return o
}

private func message(text: String, done: Bool, updatedAt: String) -> [String: Any] {
    ["id": "m1", "threadId": "thread-1", "runId": "run-1", "role": "assistant", "text": text, "streaming": !done,
     "createdAt": start, "updatedAt": updatedAt]
}

private func reasoningItem(text: String, done: Bool, updatedAt: String) -> [String: Any] {
    ["id": "r1", "threadId": "thread-1", "type": "reasoning", "ordinal": 1, "runId": "run-1", "text": text,
     "status": done ? "completed" : "running", "streaming": !done, "startedAt": start,
     "completedAt": done ? updatedAt : NSNull(), "updatedAt": updatedAt]
}

private func plan(markdown: String) -> [String: Any] {
    ["id": "p1", "threadId": "thread-1", "runId": "run-1", "kind": "proposed_plan", "status": "draft", "markdown": markdown]
}

private func planItem(markdown: String, updatedAt: String) -> [String: Any] {
    ["id": "pi1", "threadId": "thread-1", "type": "proposed_plan", "ordinal": 3, "runId": "run-1", "planId": "p1",
     "markdown": markdown, "status": "running", "streaming": true, "startedAt": start, "completedAt": NSNull(), "updatedAt": updatedAt]
}

private func snapshot(sequence: Int, answer: String = "", reasoning: String = "", planText: String = "", updatedAt: String = start) -> JSONValue {
    json(["kind": "snapshot", "snapshotSequence": sequence, "projection": [
        "thread": ["id": "thread-1", "title": "T"], "runs": [], "attempts": [], "nodes": [], "subagents": [],
        "providerSessions": [], "providerThreads": [], "providerTurns": [], "runtimeRequests": [],
        "messages": [message(text: answer, done: false, updatedAt: updatedAt)], "plans": [plan(markdown: planText)],
        "turnItems": [reasoningItem(text: reasoning, done: false, updatedAt: updatedAt),
                      answerItem(text: answer, done: false, updatedAt: updatedAt),
                      planItem(markdown: planText, updatedAt: updatedAt)],
        "checkpointScopes": [], "checkpoints": [], "contextHandoffs": [], "contextTransfers": [],
        "visibleTurnItems": [], "updatedAt": updatedAt]])
}

private func event(_ sequence: Int, _ type: String, _ payload: [String: Any], at time: String) -> JSONValue {
    json(["kind": "event", "sequence": sequence,
          "event": ["id": "e\(sequence)", "type": type, "threadId": "thread-1", "runId": "run-1", "occurredAt": time, "payload": payload]])
}

private func delta(_ sequence: Int, _ target: String, _ id: String, mirror: String? = nil, offset: Int, _ chunk: String,
                   at time: String, done: Bool = false) -> JSONValue {
    var o: [String: Any] = ["kind": "text-delta", "sequence": sequence, "target": target, "id": id, "offset": offset,
                            "chunk": chunk, "occurredAt": time]
    if let mirror { o["mirrorItemId"] = mirror }
    if target != "plan" { o["updatedAt"] = time }
    if done { o["done"] = true }
    return json(o)
}

/// Emoji with a skin tone (four UTF-16 units, one `Character`) and CJK, so a `Character` count would drift.
private let chunks = ["Hello ", "wörld 👋🏽", " 漢字かな", "、終わり。"]

/// The full events a server sends for `chunks[range]` of the answer: `message.updated`, then the deduped mirror.
private func fullAnswer(_ range: Range<Int>, from sequence: Int, deduped: Bool = true) -> [JSONValue] {
    var out: [JSONValue] = []
    var s = sequence
    for k in range {
        let text = chunks[0...k].joined()
        let done = k == chunks.count - 1
        out.append(event(s, "message.updated", message(text: text, done: done, updatedAt: at(k)), at: at(k)))
        out.append(event(s + 1, "turn-item.updated", answerItem(text: deduped ? nil : text, done: done, updatedAt: at(k)), at: at(k)))
        s += 2
    }
    return out
}

private func deltaAnswer(_ range: Range<Int>, from sequence: Int) -> [JSONValue] {
    range.enumerated().map { n, k in
        delta(sequence + n, "message", "m1", mirror: "ti1", offset: chunks[0..<k].joined().utf16.count, chunks[k], at: at(k),
              done: k == chunks.count - 1)
    }
}

private func store() -> ThreadStore { ThreadStore(threadId: "thread-1", onChange: {}) }

private func feed(_ store: ThreadStore, _ values: [JSONValue], subscription: UUID) async throws {
    for value in values { try await store.applyWire(value, subscription: subscription) }
}

@Suite struct ThreadTextDeltaTests {
    @Test func theInputAsksForDeltas() async {
        let input = await store().subscribeInput()
        #expect(input.acceptTextDeltas == true)
        let encoded = try? JSONEncoder().encode(input)
        #expect(encoded.map { String(decoding: $0, as: UTF8.self).contains("\"acceptTextDeltas\":true") } == true)
    }

    @Test func anAnswerStreamedAsDeltasEndsWhereTheFullEventsDo() async throws {
        let full = store(), deltas = store()
        let a = UUID(), b = UUID()
        _ = await full.subscribeInput(subscription: a)
        _ = await deltas.subscribeInput(subscription: b)
        try await feed(full, [snapshot(sequence: 10)] + fullAnswer(0..<chunks.count, from: 11), subscription: a)
        try await feed(deltas, [snapshot(sequence: 10)] + deltaAnswer(0..<chunks.count, from: 11), subscription: b)
        let expected = try #require(await full.projection)
        #expect(await deltas.projection == expected)
        #expect(expected.messages[0].text == chunks.joined() && !expected.messages[0].streaming)
        let item = try #require(expected.turnItems.first { $0.id == "ti1" })
        #expect(item.text == chunks.joined() && item.status == .completed && item.completedAt?.raw == at(chunks.count - 1))
        #expect(expected.visibleTurnItems.contains { $0.item.id == "ti1" })
    }

    @Test func reasoningAndPlanDeltasEndWhereTheFullEventsDo() async throws {
        let full = store(), deltas = store()
        let a = UUID(), b = UUID()
        _ = await full.subscribeInput(subscription: a)
        _ = await deltas.subscribeInput(subscription: b)
        var fullStream = [snapshot(sequence: 10)], deltaStream = [snapshot(sequence: 10)]
        var s = 11
        for (k, chunk) in chunks.enumerated() {
            let text = chunks[0...k].joined(), offset = chunks[0..<k].joined().utf16.count
            fullStream.append(event(s, "turn-item.updated", reasoningItem(text: text, done: false, updatedAt: at(k)), at: at(k)))
            fullStream.append(event(s + 1, "plan.updated", plan(markdown: text), at: at(k)))
            fullStream.append(event(s + 2, "turn-item.updated", planItem(markdown: text, updatedAt: at(k)), at: at(k)))
            deltaStream.append(delta(s, "turn-item", "r1", offset: offset, chunk, at: at(k)))
            deltaStream.append(delta(s + 1, "plan", "p1", mirror: "pi1", offset: offset, chunk, at: at(k)))
            s += 3
        }
        // The reasoning ends with an empty done chunk.
        let total = chunks.joined()
        fullStream.append(event(s, "turn-item.updated", reasoningItem(text: total, done: true, updatedAt: at(9)), at: at(9)))
        deltaStream.append(delta(s, "turn-item", "r1", offset: total.utf16.count, "", at: at(9), done: true))
        try await feed(full, fullStream, subscription: a)
        try await feed(deltas, deltaStream, subscription: b)
        let expected = try #require(await full.projection)
        #expect(await deltas.projection == expected)
        #expect(expected.plans[0].markdown == total)
        #expect(expected.turnItems.first { $0.id == "r1" }?.status == .completed)
    }

    /// A reconnect resumes after the cursor: the server replays what it already sent, then goes on. Another
    /// reconnect gets a snapshot that already holds part of the answer, and the deltas go on from it.
    @Test func reconnectsInTheMiddleEndWhereTheFullEventsDo() async throws {
        let full = store()
        let a = UUID()
        _ = await full.subscribeInput(subscription: a)
        try await feed(full, [snapshot(sequence: 10)] + fullAnswer(0..<chunks.count, from: 11), subscription: a)
        let expected = try #require(await full.projection)

        let resumed = store()
        let first = UUID(), second = UUID()
        _ = await resumed.subscribeInput(subscription: first)
        try await feed(resumed, [snapshot(sequence: 10)] + deltaAnswer(0..<2, from: 11), subscription: first)
        let input = await resumed.subscribeInput(subscription: second)
        #expect(input.afterSequence == 12 && input.acceptTextDeltas == true)
        // The replayed delta is skipped, not taken for a mismatch.
        try await feed(resumed, deltaAnswer(1..<chunks.count, from: 12), subscription: second)
        #expect(await resumed.projection == expected)

        let snapshotted = store()
        let third = UUID(), fourth = UUID()
        _ = await snapshotted.subscribeInput(subscription: third)
        try await feed(snapshotted, [snapshot(sequence: 10)] + deltaAnswer(0..<1, from: 11), subscription: third)
        await snapshotted.resetForResynchronization(subscription: third)
        _ = await snapshotted.subscribeInput(subscription: fourth)
        let partial = chunks[0...1].joined()
        try await feed(snapshotted, [snapshot(sequence: 30, answer: partial, updatedAt: at(1))] + deltaAnswer(2..<chunks.count, from: 31),
                       subscription: fourth)
        #expect(await snapshotted.projection?.messages == expected.messages)
        #expect(await snapshotted.projection?.turnItems.first { $0.id == "ti1" } == expected.turnItems.first { $0.id == "ti1" })
    }

    /// A deduped mirror after deltas restores the text the deltas grew, not the text before them.
    @Test func aDedupedItemAfterDeltasRestoresTheGrownText() async throws {
        let deltas = store()
        let a = UUID()
        _ = await deltas.subscribeInput(subscription: a)
        try await feed(deltas, [snapshot(sequence: 10)] + deltaAnswer(0..<2, from: 11), subscription: a)
        try await feed(deltas, [event(13, "turn-item.updated", answerItem(text: nil, done: false, updatedAt: at(5)), at: at(5))], subscription: a)
        #expect(await deltas.projection?.turnItems.first { $0.id == "ti1" }?.text == chunks[0...1].joined())
    }

    /// A server that ignores the flag (5258) sends full events, which a store that asked for deltas applies as before.
    @Test func aServerThatIgnoresTheFlagStillStreams() async throws {
        let full = store(), asked = store()
        let a = UUID(), b = UUID()
        _ = await full.subscribeInput(subscription: a)
        #expect(await asked.subscribeInput(subscription: b).acceptTextDeltas == true)
        try await feed(full, [snapshot(sequence: 10)] + fullAnswer(0..<chunks.count, from: 11, deduped: false), subscription: a)
        try await feed(asked, [snapshot(sequence: 10)] + fullAnswer(0..<chunks.count, from: 11, deduped: false), subscription: b)
        #expect(await asked.projection == full.projection)
    }

    /// threads.ts:760-790, 853-875: a delta whose offset doesn't match stops before it, keeps the cursor and asks for a
    /// snapshot; after two the subscription takes full events again.
    @Test func aMismatchAsksForASnapshotAndTwoTurnDeltasOff() async throws {
        let deltas = store()
        let a = UUID()
        _ = await deltas.subscribeInput(subscription: a)
        try await feed(deltas, [snapshot(sequence: 10)] + deltaAnswer(0..<1, from: 11), subscription: a)
        let before = await deltas.projection
        // A Character count (8 for "Hello wörld 👋🏽") where UTF-16 counts 15.
        let wrong = delta(12, "message", "m1", mirror: "ti1", offset: chunks[0...1].joined().count, "x", at: at(5))
        await #expect(throws: ThreadStore.TextDeltaMismatch.self) { try await deltas.applyWire(wrong, subscription: a) }
        let cursor = await deltas.lastSequence, after = await deltas.projection
        #expect(cursor == 11 && after == before)
        // A delta for an item that isn't streaming any more mismatches too.
        let unknown = delta(12, "turn-item", "missing", offset: 0, "x", at: at(5))
        await #expect(throws: ThreadStore.TextDeltaMismatch.self) { try await deltas.applyWire(unknown, subscription: a) }
        #expect(await deltas.textDeltaResyncs == 2)
        #expect(await deltas.subscribeInput(subscription: UUID()).acceptTextDeltas == nil)
    }

    @Test func anUnknownTargetOnlyMovesTheCursor() throws {
        let item = try json(["kind": "text-delta", "sequence": 7, "target": "canvas", "id": "x", "offset": 0, "chunk": "a",
                             "occurredAt": start]).decode(as: ThreadStreamItem.self)
        #expect(item == .unknown(kind: "text-delta", sequence: 7))
    }
}
