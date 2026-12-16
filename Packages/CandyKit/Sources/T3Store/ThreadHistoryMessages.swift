import Foundation
import T3Protocol

/// Message records a history page brings back. A bounded snapshot asked with `pruneOffWindowMessages=1` leaves out
/// completed assistant messages of running turns outside its window (threadHistoryPaging.ts:1180-1260 at 6316,
/// 282678e9c4 #48472), so each page rebuilds them from its turn items.
extension ThreadReduction {
    /// Port of `messageFromHistoryTurnItem` (client-runtime state/threadHistoryMerge.ts:315-360 at 6316).
    static func messageFromHistoryTurnItem(_ item: TurnItem) -> ConversationMessage? {
        guard item.type == .userMessage || item.type == .assistantMessage, item.raw["textOmitted"]?.boolValue != true,
              let messageId = item.messageId else { return nil }
        let user = item.type == .userMessage
        var o: [String: JSONValue] = [
            "id": .string(messageId.rawValue),
            "threadId": .string(item.threadId.rawValue),
            "runId": item.runId.map { .string($0.rawValue) } ?? .null,
            "nodeId": item.nodeId.map { .string($0.rawValue) } ?? .null,
            "role": .string(user ? "user" : "assistant"),
            "text": item.raw["text"] ?? .string(""),
            "attachments": item.raw["attachments"] ?? .array([]),
            "streaming": user ? .bool(false) : (item.raw["streaming"] ?? .bool(false)),
            "createdBy": user ? (item.raw["createdBy"] ?? .null) : .string("agent"),
            "creationSource": user ? (item.raw["creationSource"] ?? .null) : .string("provider"),
            "createdAt": .string((item.startedAt ?? item.updatedAt).raw),
            "updatedAt": .string(item.updatedAt.raw),
        ]
        let optional = user
            ? ["context", "scheduledTaskId", "senderThreadId", "linkedSender", "idleCompaction", "workflowScript"]
            : ["mediaSizes"]
        for key in optional { if let value = item.raw[key] { o[key] = value } }
        return try? JSONValue.object(o).decode(as: ConversationMessage.self)
    }

    /// Port of `mergeRestoredHistoryMessagesIntoProjection` (threadHistoryMerge.ts:362-482 at 6316): adds the
    /// messages of local page rows the projection lacks, in turn-item order. A record already held stays.
    static func mergeRestoredHistoryMessages(_ projection: ThreadProjection, _ olderItems: [ProjectedTurnItem]) -> ThreadProjection {
        if olderItems.isEmpty { return projection }
        let threadId = projection.thread.id
        let rolledBack = Set(projection.runs.filter { $0.status == .rolledBack }.map(\.id))
        func isLocal(_ row: ProjectedTurnItem) -> Bool { row.visibility == "local" || row.sourceThreadId == threadId }
        var existing = Set(projection.messages.map(\.id))
        var restored: [(message: ConversationMessage, ordinal: Int)] = []
        for row in olderItems where isLocal(row) {
            if let run = row.item.runId, rolledBack.contains(run) { continue }
            guard let message = messageFromHistoryTurnItem(row.item), !existing.contains(message.id) else { continue }
            existing.insert(message.id)
            restored.append((message, row.item.ordinal))
        }
        if restored.isEmpty { return projection }
        func ms(_ t: T3Timestamp) -> Int64 { t.epochMs ?? 0 }
        restored.sort { l, r in
            if l.ordinal != r.ordinal { return l.ordinal < r.ordinal }
            if ms(l.message.createdAt) != ms(r.message.createdAt) { return ms(l.message.createdAt) < ms(r.message.createdAt) }
            return l.message.id.rawValue < r.message.id.rawValue
        }

        var ordinalByMessage: [MessageId: Int] = [:]
        func record(_ item: TurnItem) {
            guard item.type == .userMessage || item.type == .assistantMessage, let id = item.messageId else { return }
            if let run = item.runId, rolledBack.contains(run) { return }
            if let previous = ordinalByMessage[id], previous <= item.ordinal { return }
            ordinalByMessage[id] = item.ordinal
        }
        for row in projection.visibleTurnItems where isLocal(row) { record(row.item) }
        for item in projection.turnItems { record(item) }
        for row in olderItems where isLocal(row) { record(row.item) }

        var runOrdinal: [RunId: Int] = [:]
        var unstartedRuns = Set<RunId>()
        var unstartedUserMessages = Set<MessageId>()
        for run in projection.runs {
            runOrdinal[run.id] = run.ordinal
            if run.status == .queued || (run.startedAt == nil && run.status != .rolledBack) {
                unstartedRuns.insert(run.id)
                if let id = run.userMessageId { unstartedUserMessages.insert(id) }
            }
        }
        func isUnstarted(_ m: ConversationMessage) -> Bool {
            unstartedUserMessages.contains(m.id) || (m.runId.map { unstartedRuns.contains($0) } ?? false)
        }
        func flushBefore(_ candidate: (message: ConversationMessage, ordinal: Int), _ held: ConversationMessage) -> Bool {
            let c = candidate.message
            if let heldOrdinal = ordinalByMessage[held.id] {
                if candidate.ordinal != heldOrdinal { return candidate.ordinal < heldOrdinal }
                if ms(c.createdAt) != ms(held.createdAt) { return ms(c.createdAt) < ms(held.createdAt) }
                return c.id.rawValue < held.id.rawValue
            }
            if isUnstarted(held), !isUnstarted(c) { return true }
            if let heldRun = held.runId.flatMap({ runOrdinal[$0] }), let candidateRun = c.runId.flatMap({ runOrdinal[$0] }),
               heldRun != candidateRun {
                return candidateRun < heldRun
            }
            if ms(c.createdAt) != ms(held.createdAt) { return ms(c.createdAt) < ms(held.createdAt) }
            if held.workflowScript == true { return false }
            if let run = held.runId, run == c.runId {
                if held.role == "user", c.role == "assistant" { return false }
                if held.role == "assistant", c.role == "user" { return true }
            }
            return true
        }

        var merged: [ConversationMessage] = []
        merged.reserveCapacity(projection.messages.count + restored.count)
        var next = 0
        for held in projection.messages {
            while next < restored.count, flushBefore(restored[next], held) {
                merged.append(restored[next].message)
                next += 1
            }
            merged.append(held)
        }
        while next < restored.count {
            merged.append(restored[next].message)
            next += 1
        }
        var result = projection
        result.messages = merged
        return result
    }
}
