import T3Protocol

extension ThreadReduction {
    /// `MAX_TEXT_DELTA_RESYNCS` (packages/client-runtime/src/state/threadStream.ts:34 at 6316): after this many
    /// mismatches a thread's subscription stops asking for deltas and takes full events again.
    public static let maxTextDeltaResyncs = 2

    /// Port of `applyOrchestrationV2ThreadTextDelta` (orchestrationV2Projection.ts:533-720 at 6316) as the full
    /// events it stands for: the record with the chunk appended becomes a `message.updated`, `plan.updated` or
    /// `turn-item.updated`, so the projection ends exactly where the full stream would. Nil when the delta's base
    /// record or offset doesn't match; the caller then asks for a snapshot.
    public static func textDeltaEvents(_ projection: ThreadProjection, _ delta: ThreadTextDelta) -> [ThreadEvent]? {
        let threadId = projection.thread.id
        func event(_ type: ThreadEventType, runId: RunId?, _ payload: ThreadEventPayload) -> ThreadEvent {
            ThreadEvent(id: "", type: type, threadId: threadId, runId: runId, occurredAt: delta.occurredAt, payload: payload)
        }
        switch delta.target {
        case .message:
            guard let existing = projection.messages.last(where: { $0.id.rawValue == delta.id }),
                  existing.streaming, existing.text.utf16.count == delta.offset else { return nil }
            var message = existing
            message.text += delta.chunk
            message.updatedAt = delta.updatedAt ?? delta.occurredAt
            if delta.done == true { message.streaming = false }
            var events = [event(.messageUpdated, runId: message.runId, .message(message))]
            guard let mirror = delta.mirrorItemId else { return events }
            guard let item = mirrorItem(projection, id: mirror, expected: .assistantMessage, recordId: delta.id, delta: delta,
                                        updatedAt: delta.mirrorUpdatedAt ?? message.updatedAt, done: delta.done == true)
            else { return nil }
            events.append(event(.turnItemUpdated, runId: item.runId, .turnItem(item)))
            return events
        case .turnItem:
            guard let item = mirrorItem(projection, id: TurnItemId(delta.id), expected: nil, recordId: nil, delta: delta,
                                        updatedAt: delta.updatedAt ?? delta.occurredAt, done: delta.done == true)
            else { return nil }
            return [event(.turnItemUpdated, runId: item.runId, .turnItem(item))]
        case .plan:
            guard let existing = projection.plans.last(where: { $0.id.rawValue == delta.id }),
                  existing.kind == "proposed_plan", existing.status == "draft" || existing.status == "active",
                  (existing.markdown ?? "").utf16.count == delta.offset else { return nil }
            var plan = existing
            plan.markdown = (existing.markdown ?? "") + delta.chunk
            var events = [event(.planUpdated, runId: plan.runId, .plan(plan))]
            guard let mirror = delta.mirrorItemId else { return events }
            // A plan's mirror never takes `done` (orchestrationV2Projection.ts:703-716).
            guard let item = mirrorItem(projection, id: mirror, expected: .proposedPlan, recordId: delta.id, delta: delta,
                                        updatedAt: delta.mirrorUpdatedAt ?? delta.occurredAt, done: false)
            else { return nil }
            events.append(event(.turnItemUpdated, runId: item.runId, .turnItem(item)))
            return events
        }
    }

    /// `applyTurnItemTextDelta` (orchestrationV2Projection.ts:533-616): the item with the chunk appended. The base must
    /// be a running, streaming answer, reasoning or plan item whose text is `offset` long, and a mirror must name the
    /// record it mirrors.
    private static func mirrorItem(_ projection: ThreadProjection, id: TurnItemId, expected: TurnItemType?, recordId: String?,
                                   delta: ThreadTextDelta, updatedAt: T3Timestamp, done: Bool) -> TurnItem? {
        guard let existing = projection.turnItems.last(where: { $0.id == id }),
              [.assistantMessage, .reasoning, .proposedPlan].contains(existing.type),
              expected.map({ existing.type == $0 }) ?? true,
              case .object(var raw) = existing.raw
        else { return nil }
        if expected == .assistantMessage, existing.string("messageId") != recordId { return nil }
        if expected == .proposedPlan, existing.string("planId") != recordId { return nil }
        guard existing.streaming, existing.status == .running else { return nil }
        let key = existing.type == .proposedPlan ? "markdown" : "text"
        let previous = existing.string(key) ?? ""
        guard previous.utf16.count == delta.offset else { return nil }
        raw[key] = .string(previous + delta.chunk)
        raw["updatedAt"] = .string(updatedAt.raw)
        if done {
            raw["status"] = .string("completed")
            raw["streaming"] = .bool(false)
            raw["completedAt"] = .string(updatedAt.raw)
        }
        return try? JSONValue.object(raw).decode(as: TurnItem.self)
    }
}
