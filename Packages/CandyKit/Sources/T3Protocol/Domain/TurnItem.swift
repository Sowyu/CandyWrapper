import Foundation

public enum TurnItemIdTag {}
public enum NodeIdTag {}
public enum RunAttemptIdTag {}
public enum MessageIdTag {}
public enum PlanIdTag {}
public enum CheckpointIdTag {}
public enum CheckpointScopeIdTag {}

public typealias TurnItemId = TaggedID<TurnItemIdTag>
public typealias NodeId = TaggedID<NodeIdTag>
public typealias RunAttemptId = TaggedID<RunAttemptIdTag>
public typealias MessageId = TaggedID<MessageIdTag>
public typealias PlanId = TaggedID<PlanIdTag>
public typealias CheckpointId = TaggedID<CheckpointIdTag>
public typealias CheckpointScopeId = TaggedID<CheckpointScopeIdTag>

/// `OrchestrationV2TurnItem.type` (orchestrationV2.ts:1372-1577).
public struct TurnItemType: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let userMessage: Self = "user_message"
    public static let assistantMessage: Self = "assistant_message"
    public static let reasoning: Self = "reasoning"
    public static let proposedPlan: Self = "proposed_plan"
    public static let todoList: Self = "todo_list"
    public static let userInputRequest: Self = "user_input_request"
    public static let fileChange: Self = "file_change"
    public static let commandExecution: Self = "command_execution"
    public static let fileSearch: Self = "file_search"
    public static let webSearch: Self = "web_search"
    public static let approvalRequest: Self = "approval_request"
    public static let checkpoint: Self = "checkpoint"
    public static let runInterruptRequest: Self = "run_interrupt_request"
    public static let runInterruptResult: Self = "run_interrupt_result"
    public static let systemNotice: Self = "system_notice"
    public static let error: Self = "error"
    public static let compaction: Self = "compaction"
    public static let handoff: Self = "handoff"
    public static let fork: Self = "fork"
    public static let threadCreated: Self = "thread_created"
    public static let secretRequest: Self = "secret_request"
    /// An agent asked the user to link another environment (orchestrationV2.ts:1514-1540 at 3814).
    public static let linkRequest: Self = "link_request"
    /// An agent asks to send a problem report to the T3 team (orchestrationV2.ts:1897-1907 at 5258).
    public static let feedbackRequest: Self = "feedback_request"
    /// An agent asks to move its thread to another machine (6316 orchestrationV2.ts:2121-2150).
    public static let handoffRequest: Self = "handoff_request"
    public static let subagent: Self = "subagent"
    public static let dynamicTool: Self = "dynamic_tool"
    public static let notification: Self = "notification"

    static let known: Set<String> = [
        "user_message", "assistant_message", "reasoning", "proposed_plan", "todo_list",
        "user_input_request", "file_change", "command_execution", "file_search", "web_search",
        "approval_request", "checkpoint", "run_interrupt_request", "run_interrupt_result",
        "system_notice", "error", "compaction", "handoff", "fork", "thread_created",
        "secret_request", "subagent", "dynamic_tool", "notification", "link_request", "feedback_request",
        "handoff_request",
    ]

    /// Unknown types are dropped from projections and turn `turn-item.updated` into an
    /// unknown event (docs/protocol.md 1.4).
    public var isKnown: Bool { Self.known.contains(rawValue) }
}

/// `OrchestrationV2TurnItemStatus` (orchestrationV2.ts:1238-1247).
public struct TurnItemStatus: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let idle: Self = "idle"
    public static let pending: Self = "pending"
    public static let running: Self = "running"
    public static let waiting: Self = "waiting"
    public static let completed: Self = "completed"
    public static let failed: Self = "failed"
    public static let cancelled: Self = "cancelled"
    public static let interrupted: Self = "interrupted"
}

/// `UserMessageInputIntent` (orchestrationV2.ts:1307-1312).
public struct InputIntent: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let turnStart: Self = "turn_start"
    public static let queuedTurn: Self = "queued_turn"
    public static let steer: Self = "steer"
    public static let promotedQueuedToSteer: Self = "promoted_queued_to_steer"
}

/// One `OrchestrationV2TurnItem`. The base fields (orchestrationV2.ts:1316-1335) are typed;
/// everything type-specific stays in `raw`, the whole wire object, and is read through the
/// accessors below. The work log reads tool inputs and outputs as untyped JSON anyway, and a
/// newer server's extra fields survive a round trip.
public struct TurnItem: Codable, Hashable, Sendable, Identifiable {
    public let id: TurnItemId
    public let threadId: ThreadId
    public let type: TurnItemType
    public let runId: RunId?
    public let nodeId: NodeId?
    public let providerTurnId: String?
    public let parentItemId: TurnItemId?
    public let ordinal: Int
    public let status: TurnItemStatus
    public let title: String?
    public let startedAt: T3Timestamp?
    public let completedAt: T3Timestamp?
    public let updatedAt: T3Timestamp
    public let raw: JSONValue

    private enum CodingKeys: String, CodingKey {
        case id, threadId, type, runId, nodeId, providerTurnId, parentItemId, ordinal, status
        case title, startedAt, completedAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(TurnItemId.self, forKey: .id)
        threadId = try c.decode(ThreadId.self, forKey: .threadId)
        type = try c.decode(TurnItemType.self, forKey: .type)
        runId = try c.decodeIfPresent(RunId.self, forKey: .runId)
        nodeId = try c.decodeIfPresent(NodeId.self, forKey: .nodeId)
        providerTurnId = try c.decodeIfPresent(String.self, forKey: .providerTurnId)
        parentItemId = try c.decodeIfPresent(TurnItemId.self, forKey: .parentItemId)
        ordinal = try c.decode(Int.self, forKey: .ordinal)
        status = try c.decode(TurnItemStatus.self, forKey: .status)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        startedAt = try c.decodeIfPresent(T3Timestamp.self, forKey: .startedAt)
        completedAt = try c.decodeIfPresent(T3Timestamp.self, forKey: .completedAt)
        updatedAt = try c.decode(T3Timestamp.self, forKey: .updatedAt)
        raw = try JSONValue(from: decoder)
    }

    public func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

    /// `raw` holds every other field, so it decides equality.
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.raw == rhs.raw }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(updatedAt)
    }

    /// Builds an item from its wire object, for tests and synthesized rows.
    public init(json: JSONValue) throws {
        self = try json.decode(as: TurnItem.self)
    }

    // MARK: Type-specific fields (orchestrationV2.ts:1373-1576)

    public subscript(key: String) -> JSONValue? {
        guard let value = raw[key], value != .null else { return nil }
        return value
    }

    public func string(_ key: String) -> String? { self[key]?.stringValue }

    public var text: String { string("text") ?? "" }
    public var messageId: MessageId? { string("messageId").map { MessageId($0) } }
    public var inputIntent: InputIntent? { string("inputIntent").map { InputIntent(rawValue: $0) } }
    public var streaming: Bool { self["streaming"]?.boolValue ?? false }
    public var requestId: String? { string("requestId") }
    public var toolName: String? { string("toolName") }
    /// `command_execution.input` is a string, `dynamic_tool.input` any JSON.
    public var input: JSONValue? { self["input"] }
    public var output: JSONValue? { self["output"] }
    public var outputOmitted: Bool { self["outputOmitted"]?.boolValue ?? false }
    public var exitCode: Int? { self["exitCode"]?.intValue }
    public var questionAnswer: JSONValue? { self["questionAnswer"] }
    public var subagentId: String? { string("subagentId") }
    // 4928 fields (orchestrationV2.ts:1729-1853), decoded only. The timeline draws them separately.

    /// `assistant_message.phase`: `commentary`, `partial_answer` or `final_answer` (:1612, :1744).
    public var assistantPhase: String? { type == .assistantMessage ? string("phase") : nil }
    /// `user_message.modelSwitch`: a same-harness model or effort change that took effect with this message (:1606-1610, :1739).
    public var modelSwitch: ModelSwitch? { try? self["modelSwitch"]?.decode(as: ModelSwitch.self) }
    /// `user_message.linkedSender`: the thread on a linked environment that sent this message (:150-154, :1729).
    public var linkedSender: LinkedSender? { try? self["linkedSender"]?.decode(as: LinkedSender.self) }
    /// `user_message.freshContext`: the run started a fresh provider session (:768, :1732).
    public var freshContext: Bool { self["freshContext"]?.boolValue ?? false }
    /// `system_notice.level`: `info`, `warning` or `error` (:1603, :1853).
    public var noticeLevel: String? { type == .systemNotice ? string("level") : nil }
    /// `secret_request.url`: where the user can get the secret (:1673).
    public var secretRequestURL: String? { type == .secretRequest ? string("url") : nil }
    /// `secret_request.fields`: the named inputs of a multi-value card (5258 orchestrationV2.ts:1841-1856). Nil on a
    /// single-secret card and on every 4928 server.
    public var secretRequestFields: [SecretRequestField]? {
        type == .secretRequest ? try? self["fields"]?.decode(as: [SecretRequestField].self) : nil
    }
    /// `assistant_message.delivery`: `async` when the provider sent it mid-turn, apart from the answer (5258 :1940).
    public var assistantDelivery: String? { type == .assistantMessage ? string("delivery") : nil }
    /// `system_notice.mcpSignIn.server`: the MCP server this notice offers a sign-in for (5258 :1774, :2051). Start it
    /// with `McpSignInRPC.start`.
    public var mcpSignInServer: String? { type == .systemNotice ? self["mcpSignIn"]?["server"]?.stringValue : nil }
    /// `mcpSignIn.requested` (6316, #47948): an agent added the server for the user, so the notice draws as a card.
    public var mcpSignInRequested: Bool { type == .systemNotice && self["mcpSignIn"]?["requested"]?.boolValue == true }
    /// `error.failure.verificationUrl`: the Google account check a failed Antigravity turn links to (5258 :1750).
    public var failureVerificationURL: String? { type == .error ? self["failure"]?["verificationUrl"]?.stringValue : nil }
    /// `approval_request.pushHooks`: the repository hooks a push would run, on agents below Full access (5258 :2021).
    public var approvalPushHooks: JSONValue? { type == .approvalRequest ? self["pushHooks"] : nil }
    /// `command_execution.completionWake`: the provider wakes the agent when the command finishes (:1802).
    public var completionWake: String? { string("completionWake") }
    /// `assistant_message.mediaSizes`: the pixel sizes of local images the finished message embeds, keyed by the
    /// normalized markdown destination, so placeholders take their size before the asset URL arrives (6316
    /// orchestrationV2.ts:1693-1698, b5d79cfb35). Absent before 6316; entries below 1 pixel are dropped.
    public var mediaSizes: [String: CGSize] {
        guard type == .assistantMessage, let sizes = self["mediaSizes"]?.objectValue else { return [:] }
        return sizes.compactMapValues { size in
            guard let w = size["width"]?.doubleValue, let h = size["height"]?.doubleValue, w >= 1, h >= 1 else { return nil }
            return CGSize(width: w, height: h)
        }
    }

    /// `OrchestrationV2SecretRequestField` (5258 orchestrationV2.ts:1841-1846). `secret: false` shows what the user
    /// types, such as an email.
    public struct SecretRequestField: Decodable, Hashable, Sendable {
        public var name: String
        public var label: String
        public var placeholder: String?
        public var secret: Bool?
        /// May be left empty; the answer then omits it (6316 orchestrationV2.ts:2060-2071, 272152df31). Absent before 6316.
        public var optional: Bool?
        public init(name: String, label: String, placeholder: String? = nil, secret: Bool? = nil, optional: Bool? = nil) {
            self.name = name; self.label = label; self.placeholder = placeholder; self.secret = secret; self.optional = optional
        }
    }

    /// `OrchestrationV2ModelSwitch`.
    public struct ModelSwitch: Decodable, Hashable, Sendable {
        public var from: ModelSelection
        public var to: ModelSelection
    }

    /// `OrchestrationV2LinkedSender`.
    public struct LinkedSender: Decodable, Hashable, Sendable {
        public var environmentId: String
        public var threadId: ThreadId
        public var title: String
    }

    /// `run_interrupt_request.unresponsiveAt` (4928 orchestrationV2.ts:1842): the provider did not confirm
    /// the stop in time, so clients offer Force stop.
    public var unresponsiveAt: T3Timestamp? { string("unresponsiveAt").map { T3Timestamp($0) } }
    /// `checkpoint.filesTotal` (4928 orchestrationV2.ts:1833): set when `files` holds only the first 200.
    public var filesTotal: CheckpointFileTotals? { try? self["filesTotal"]?.decode(as: CheckpointFileTotals.self) }

    /// `deferredWork` (orchestrationV2.ts:1615-1622, #26240): the first row of a folded work group a server sent as a
    /// cursor instead of its rows, when the client asked with `acceptDeferredWork` or `deferWork=1`.
    public var deferredWork: DeferredWork? { try? self["deferredWork"]?.decode(as: DeferredWork.self) }
    /// A dictionary lookup, for passes over every row.
    public var hasDeferredWork: Bool { self["deferredWork"] != nil }

    public struct DeferredWork: Codable, Hashable, Sendable {
        public var cursor: String
        /// Rows in the group, this one included.
        public var itemCount: Int
        /// The group's last ordinal: rows after it are not part of the fold.
        public var lastOrdinal: Int
        /// The range leaves out replies or subagents (`deferTurns=1`, orchestrationV2.ts:2009-2016 at 6316).
        public var deferredTurn: Bool?
        public init(cursor: String, itemCount: Int, lastOrdinal: Int, deferredTurn: Bool? = nil) {
            self.cursor = cursor
            self.itemCount = itemCount
            self.lastOrdinal = lastOrdinal
            self.deferredTurn = deferredTurn
        }

        /// Port of `deferredWorkRequiresDeferredTurnPage` (threadHistoryMerge.ts:138-156 at 6316): a checkpoint-only
        /// fold sets `dt` in its base64url JSON cursor without setting `deferredTurn`.
        public var requiresDeferredTurnPage: Bool {
            if deferredTurn == true { return true }
            var base64 = cursor.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
            guard let data = Data(base64Encoded: base64),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return object["dt"] as? Bool == true
        }
    }

    /// This item with `deferredWork` replaced, or removed when nil (threadHistoryMerge.ts:166-168).
    public func settingDeferredWork(_ work: DeferredWork?) -> TurnItem {
        guard case .object(var object) = raw else { return self }
        if let work, let value = try? JSONValueEncoder().encode(work) { object["deferredWork"] = value } else { object["deferredWork"] = nil }
        return (try? TurnItem(json: .object(object))) ?? self
    }
}

/// `OrchestrationV2ProjectedTurnItem` (orchestrationV2.ts:1610-1616): a row of
/// `visibleTurnItems` or a history page.
public struct ProjectedTurnItem: Codable, Hashable, Sendable {
    public var position: Int
    /// `local`, `inherited` or `synthetic`.
    public var visibility: String
    public var sourceThreadId: ThreadId
    public var sourceItemId: TurnItemId
    public var item: TurnItem

    public init(position: Int, visibility: String, sourceThreadId: ThreadId, sourceItemId: TurnItemId, item: TurnItem) {
        self.position = position
        self.visibility = visibility
        self.sourceThreadId = sourceThreadId
        self.sourceItemId = sourceItemId
        self.item = item
    }

    /// A local row for an item of this thread.
    public init(local item: TurnItem, position: Int = 0) {
        self.init(position: position, visibility: "local", sourceThreadId: item.threadId, sourceItemId: item.id, item: item)
    }

    public var isLocal: Bool { visibility == "local" }
}

/// Keeps unfamiliar item types when their common fields decode, for the generic timeline fallback.
/// Malformed unfamiliar rows are skipped; a malformed known type still fails (docs/protocol.md 1.4).
struct CompatibleTurnItems<Element: Decodable>: Decodable {
    var values: [Element] = []

    private struct Peek: Decodable {
        var type: TurnItemType?
        var item: Item?
        struct Item: Decodable { var type: TurnItemType }
    }

    /// Reads the type with the element's own decoder, then decodes the element or skips it.
    private struct Lossy: Decodable {
        var value: Element?
        init(from decoder: Decoder) throws {
            let peek = try Peek(from: decoder)
            if let type = peek.type ?? peek.item?.type, !type.isKnown {
                value = try? Element(from: decoder)
                return
            }
            value = try Element(from: decoder)
        }
    }

    init(from decoder: Decoder) throws {
        values = try [Lossy](from: decoder).compactMap(\.value)
    }
}

extension JSONValue {
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var doubleValue: Double? { if case .number(let n) = self { return n }; return nil }
    public var intValue: Int? {
        guard case .number(let n) = self, n.rounded() == n, abs(n) < 9e15 else { return nil }
        return Int(n)
    }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public subscript(index: Int) -> JSONValue? {
        guard case .array(let a) = self, a.indices.contains(index) else { return nil }
        return a[index]
    }
}

/// `OrchestrationV2NotificationSource` (contracts/src/orchestrationV2.ts:1047-1098) as T3's clients decode it.
/// Servers send a subagent as `background_task` with `work: "subagent"` and a command as
/// `background_command`, the shape clients from before those kinds read. A kind T3 doesn't know, or
/// none, decodes as `background_task` (`kindUnionWithFallback`, :770-797).
public enum NotificationSource {
    /// `system` is T3 Code itself, such as a restart continuing a turn (a7223f396, orchestrationV2.ts:1186).
    static let known: Set<String> = ["delegated_task", "subagent", "command", "monitor", "background_task", "system"]

    /// The decoded kind: `delegated_task`, `subagent`, `command`, `monitor`, `background_task` or `system`.
    public static func kind(_ source: JSONValue?) -> String {
        let raw = source?["kind"]?.stringValue ?? ""
        if raw == "background_task", source?["work"]?.stringValue == "subagent" { return "subagent" }
        if raw == "background_command" { return "command" }
        return known.contains(raw) ? raw : "background_task"
    }
}
