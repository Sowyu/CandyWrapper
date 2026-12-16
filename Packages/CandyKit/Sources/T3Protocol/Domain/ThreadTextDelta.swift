import Foundation

/// A `text-delta` stream item (`OrchestrationV2ThreadTextDelta`, orchestrationV2.ts:4840-4877 at 6316, d7cdf038b0 #48441).
/// Sent only to a subscription with `acceptTextDeltas`: each streamed chunk of a message, turn item or plan, in place of
/// a full `message.updated` or `turn-item.updated` carrying the whole text so far.
///
/// `offset` counts UTF-16 code units, as JavaScript's `String.length` does, so compare it with `text.utf16.count`.
public struct ThreadTextDelta: Decodable, Hashable, Sendable {
    public enum Target: String, Decodable, Sendable {
        case message
        case turnItem = "turn-item"
        case plan
    }

    public var sequence: Int
    public var target: Target
    /// A message, turn item or plan id, by `target`.
    public var id: String
    /// The turn item that mirrors a message or plan.
    public var mirrorItemId: TurnItemId?
    public var offset: Int
    public var chunk: String
    public var occurredAt: T3Timestamp
    public var updatedAt: T3Timestamp?
    public var mirrorUpdatedAt: T3Timestamp?
    /// The text is complete: the record stops streaming. Plans never send it.
    public var done: Bool?

    public init(sequence: Int, target: Target, id: String, mirrorItemId: TurnItemId? = nil, offset: Int, chunk: String,
                occurredAt: T3Timestamp, updatedAt: T3Timestamp? = nil, mirrorUpdatedAt: T3Timestamp? = nil, done: Bool? = nil) {
        self.sequence = sequence
        self.target = target
        self.id = id
        self.mirrorItemId = mirrorItemId
        self.offset = offset
        self.chunk = chunk
        self.occurredAt = occurredAt
        self.updatedAt = updatedAt
        self.mirrorUpdatedAt = mirrorUpdatedAt
        self.done = done
    }
}
