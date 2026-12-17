import Foundation

/// `OrchestrationV2ThreadShell` (packages/contracts/src/orchestrationV2.ts:1836-1928): one sidebar
/// row. Optional fields accept a missing key and `null`. The three `Tristate` fields keep the
/// difference because the official client reads it.
public struct ThreadShell: Codable, Hashable, Sendable, Identifiable {
    public var createdBy: String
    public var creationSource: String
    public var id: ThreadId
    public var projectId: ProjectId
    public var title: String
    public var providerInstanceId: ProviderInstanceId
    public var modelSelection: ModelSelection
    public var runtimeMode: String
    public var interactionMode: InteractionMode
    public var branch: String?
    public var worktreePath: String?
    public var linkedPullRequest: ThreadLinkedPullRequest?
    public var pullRequests: [ThreadPullRequestLink]?
    public var branchPullRequest: ThreadLinkedPullRequest?
    public var lineage: ThreadLineage
    public var forkedFrom: ForkedFrom?
    public var activeProviderThreadId: String?
    public var historyOrigin: String?
    public var latestRunId: RunId?
    public var latestRunRequestedAt: T3Timestamp?
    public var latestRunStartedAt: T3Timestamp?
    /// Absent on servers that predate it; `presentThreadShell` then falls back to `updatedAt`.
    public var latestRunCompletedAt: Tristate<T3Timestamp>
    /// Stop reached the latest run (orchestrationV2.ts:1829). Absent on servers before 3473.
    public var latestRunStopRequested: Bool?
    /// The latest run is a completed scheduled task run with no reply (6316 orchestrationV2.ts:2726, 013b4b8d2f): no
    /// notification and no Done mark. Absent before 6316. It replaces `latestRunSilent`, which T3 dropped before 5258.
    public var latestRunQuiet: Bool?
    /// The latest run answers a background-work progress wake, like a Monitor line (4928 orchestrationV2.ts:2234-2235).
    /// Absent from older servers.
    public var latestRunBackgroundWake: Bool?
    public var activeRunId: RunId?
    /// Absent on older servers; `resolveThreadWorkingStartedAt` then uses the latest run.
    public var activityRunStartedAt: Tristate<T3Timestamp>
    public var activityRunStatus: ThreadStatus?
    /// The running turn waits on another thread (orchestrationV2.ts:1835), so it reads as Waiting.
    public var blockedOnThreadWait: Bool?
    public var status: ThreadStatus
    public var lastError: String?
    public var lastErrorClass: ProviderFailureClass?
    /// The provider's own code for the current failure (orchestrationV2.ts:1841), such as ChatGPT's usage limit codes. Absent before 3669.
    public var lastErrorCode: String?
    public var usageLimitResetAt: T3Timestamp?
    public var pendingRuntimeRequest: PendingRuntimeRequestSummary?
    /// Always `null` in this server build. Don't build previews on it.
    public var latestVisibleMessage: JSONValue?
    public var latestUserMessageAt: T3Timestamp?
    public var latestUserAuthoredMessageAt: T3Timestamp?
    public var hasActionableProposedPlan: Bool
    /// Decodes to nil when absent; read `backgroundTasks` for T3's default of `[]`.
    public var pendingBackgroundTasks: [PendingBackgroundTask]?
    public var providerInstanceHistory: [ProviderInstanceId]?
    public var goal: ProviderGoal?
    public var itemCount: Int
    public var visibleItemCount: Int
    public var createdAt: T3Timestamp
    public var updatedAt: T3Timestamp
    public var archivedAt: T3Timestamp?
    public var settledOverride: SettledOverride?
    public var settledAt: T3Timestamp?
    public var unsettledAt: T3Timestamp?
    public var snoozedUntil: T3Timestamp?
    public var snoozedAt: T3Timestamp?
    public var limitRecovery: LimitRecovery?
    public var pinnedAt: T3Timestamp?
    public var autoSettleDisabledAt: T3Timestamp?
    public var pinOrderKey: String?
    public var activeOrderKey: String?
    /// When the Active order key was set (6316 orchestrationV2.ts:2770, 40a363ad7c). Absent before 6316.
    public var activeOrderAt: T3Timestamp?
    /// Subagents running on this thread, during an active run too (6316 orchestrationV2.ts:2749-2750, cdfc3a783e).
    /// Absent means 0.
    public var runningSubagentCount: Int?
    /// Absent on servers without visited tracking; the client then uses its own watermark.
    public var lastVisitedAt: Tristate<T3Timestamp>
    /// Open history the palette ranks by (orchestrationV2.ts:386-399, 451). Absent before Nightly 3669.
    public var opens: Tristate<ThreadOpens>
    public var titleRegeneration: TitleRegeneration?
    /// 4928 thread tags (orchestrationV2.ts:2278), lenient like `StoredThreadTags` (threadTags.ts:15-19).
    public var tags: LenientArray<String>?
    /// 4928 linked issues (orchestrationV2.ts:2222).
    public var issues: LenientArray<ThreadIssueLink>?
    /// The thread in a linked environment that delegated this task here (4928 orchestrationV2.ts:138-142, 2228).
    /// Absent before 4928; MCP-launched threads send `null`.
    public var delegatedFrom: DelegatedFrom?
    /// The workflow run this thread is an agent step of (5258 orchestrationV2.ts:2436). Absent before 5258.
    public var workflowRun: WorkflowOrigin?
    /// The outcome of the last title regeneration (4928 orchestrationV2.ts:2289).
    public var lastTitleRegeneration: LastTitleRegeneration?
    public var deletedAt: T3Timestamp?
    /// The thread group it belongs to (6316 orchestrationV2.ts:654, 2773). Absent before 6316, and only meaningful
    /// while its environment has `threadGroupsEnabled` on (cr/state/threadShell.ts:522 drops it otherwise).
    public var group: ThreadGroup?
    /// Guest messages waiting for the owner to send or dismiss (orchestrationV2.ts:1930-1931). Absent before Nightly 3655.
    public var pendingGuestMessageCount: Int?
    /// The linked environment whose agent started this work here (6316 orchestrationV2.ts:2714). Absent before 6316.
    public var linkOrigin: ThreadLinkOrigin?
    /// A move to a linked environment (6316 orchestrationV2.ts:2717). Absent before 6316.
    public var handoff: ThreadHandoff?
    /// Whether this shell's server marks the background work the agent waits on (`awaited`), as servers do
    /// from Nightly 3655 (91ea0e18eb). Those servers always send `pendingGuestMessageCount`, which arrived in
    /// the same build (fb76594d7b), so its presence tells them apart from 3473.
    // ponytail: a field standing in for a version check; use a capability if T3 adds one
    public var marksAwaitedWork: Bool { pendingGuestMessageCount != nil }

    public var backgroundTasks: [PendingBackgroundTask] { pendingBackgroundTasks ?? [] }
}

// MARK: - Open enums

/// `OrchestrationV2ShellThreadStatus`: `idle` or any run status (orchestrationV2.ts:1813-1816).
public struct ThreadStatus: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let idle: Self = "idle"
    public static let preparing: Self = "preparing"
    public static let queued: Self = "queued"
    public static let starting: Self = "starting"
    public static let running: Self = "running"
    public static let waiting: Self = "waiting"
    public static let completed: Self = "completed"
    public static let interrupted: Self = "interrupted"
    public static let failed: Self = "failed"
    public static let cancelled: Self = "cancelled"
    public static let rolledBack: Self = "rolled_back"
}

/// `OrchestrationV2RuntimeRequest.fields.kind` (orchestrationV2.ts:1030-1033).
public struct RuntimeRequestKind: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let command: Self = "command"
    public static let fileRead: Self = "file-read"
    public static let fileChange: Self = "file-change"
    public static let mcpElicitation: Self = "mcp-elicitation"
    public static let permission: Self = "permission"
    public static let dynamicToolCall: Self = "dynamic_tool_call"
    public static let userInput: Self = "user_input"
    public static let authRefresh: Self = "auth_refresh"
}

/// `OrchestrationV2ProviderFailureClass` (orchestrationV2.ts:1261-1268).
public struct ProviderFailureClass: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let usageLimit: Self = "usage_limit"
    public static let providerError: Self = "provider_error"
    public static let transportError: Self = "transport_error"
    public static let permissionError: Self = "permission_error"
    public static let validationError: Self = "validation_error"
    public static let unknown: Self = "unknown"
}

/// `ProviderInteractionMode` (packages/contracts/src/providerPolicy.ts:34-36).
public struct InteractionMode: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let `default`: Self = "default"
    public static let plan: Self = "plan"
}

public struct SettledOverride: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let settled: Self = "settled"
    public static let active: Self = "active"
}

public struct LineageRelationship: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let fork: Self = "fork"
    public static let subagent: Self = "subagent"
}

/// `OrchestrationV2PendingBackgroundTask` kinds (orchestrationV2.ts:810-828).
public struct BackgroundTaskKind: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let subagent: Self = "subagent"
    public static let command: Self = "command"
    public static let monitor: Self = "monitor"
    public static let backgroundTask: Self = "background_task"
}

public struct GoalStatus: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let active: Self = "active"
    public static let paused: Self = "paused"
    public static let blocked: Self = "blocked"
    public static let usageLimited: Self = "usage_limited"
    public static let budgetLimited: Self = "budget_limited"
    public static let complete: Self = "complete"
}

public struct PullRequestState: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let open: Self = "open"
    public static let closed: Self = "closed"
    public static let merged: Self = "merged"
}

/// `ThreadPullRequestLinkSource` (packages/contracts/src/threadPullRequest.ts). Clients hide
/// `stack-dismissed` links.
public struct PullRequestLinkSource: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let manual: Self = "manual"
    public static let created: Self = "created"
    public static let agent: Self = "agent"
    public static let stack: Self = "stack"
    public static let stackDismissed: Self = "stack-dismissed"
}

// MARK: - Nested shapes

/// An array that drops elements it can't decode and reads a malformed value as empty, like
/// T3's `catchDecoding` and `ForwardCompatibleArray` fields.
public struct LenientArray<Element: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var values: [Element]
    public init(_ values: [Element]) { self.values = values }

    private struct Slot: Decodable {
        var value: Element?
        init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        values = ((try? [Slot](from: decoder)) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws { try values.encode(to: encoder) }
}

/// `ThreadIssueLink` (4928 packages/contracts/src/issue.ts:502-524): an issue linked to a thread.
public struct ThreadIssueLink: Codable, Hashable, Sendable {
    /// The tracker kind, such as `github` or `linear`.
    public var tracker: String
    public var host: String
    public var scope: String
    public var key: String
    public var projectId: ProjectId
    public var url: String
    /// `manual` or `agent`.
    public var source: String
    public var linkedAt: T3Timestamp
    public var displayKey: String
    public var title: String
}

/// `OrchestrationV2LastTitleRegeneration` (4928 orchestrationV2.ts:464-468, threadTitle.ts:11-18).
public struct LastTitleRegeneration: Codable, Hashable, Sendable {
    /// `renamed`, `unchanged` or `failed`.
    public var status: String
    public var message: String?
    public var requestId: String
    public var completedAt: T3Timestamp
}

/// `OrchestrationV2AppThreadLineage` (5258 orchestrationV2.ts:189-196).
public struct ThreadLineage: Codable, Hashable, Sendable {
    public var parentThreadId: ThreadId?
    public var relationshipToParent: LineageRelationship?
    public var rootThreadId: ThreadId
    /// A side chat: a hidden fork that lives in its parent's view (4928 orchestrationV2.ts:173).
    public var sideChat: Bool?
    /// An agent step of a workflow run, which the thread's `workflowRun` names (5258 orchestrationV2.ts:195).
    public var workflowStep: Bool?
    /// Client side, never on the wire: a task delegated from a thread the client lists, which shows under that
    /// parent (`delegatedUnderParent`, client-runtime state/threadShell.ts:731-753). Set when shells merge.
    public var delegatedUnderParent = false
    /// Client side, never on the wire: the copy a move left behind, while the client lists the thread it continues
    /// as (`movedThreadCopyKeys`, 6316 client-runtime state/threadShell.ts:86-119). Set when shells merge.
    public var movedCopyOfListed = false

    private enum CodingKeys: String, CodingKey { case parentThreadId, relationshipToParent, rootThreadId, sideChat, workflowStep }

    public init(parentThreadId: ThreadId?, relationshipToParent: LineageRelationship?, rootThreadId: ThreadId, sideChat: Bool? = nil, workflowStep: Bool? = nil) {
        self.parentThreadId = parentThreadId
        self.relationshipToParent = relationshipToParent
        self.rootThreadId = rootThreadId
        self.sideChat = sideChat
        self.workflowStep = workflowStep
    }

    /// `isListedThreadLineage` (5258 orchestrationV2.ts:203-207): subagents and side chats show inside their
    /// parent, and a workflow run's agent steps inside the run, never in thread lists, search or settled counts.
    public var isListedLineage: Bool { relationshipToParent != .subagent && sideChat != true && workflowStep != true }

    /// `isShownUnderParent` negated (4928 client-runtime state/threadShell.ts:60-72): subagents, side chats and
    /// tasks delegated from a listed parent stay out of thread lists.
    public var isListed: Bool { isListedLineage && !delegatedUnderParent && !movedCopyOfListed }
}

/// `forkedFrom`: a union on `type` (`run`, `node`, `provider_thread`). Kept flat so a new type
/// still decodes.
public struct ForkedFrom: Codable, Hashable, Sendable {
    public var type: String
    public var threadId: ThreadId?
    public var runId: RunId?
    public var nodeId: String?
    public var providerThreadId: String?
    public var providerTurnId: String?

    public init(type: String, threadId: ThreadId? = nil, runId: RunId? = nil) {
        self.type = type
        self.threadId = threadId
        self.runId = runId
    }
}

/// `OrchestrationV2PendingRuntimeRequestSummary` (orchestrationV2.ts:1819-1825).
public struct PendingRuntimeRequestSummary: Codable, Hashable, Sendable {
    public var id: RuntimeRequestId
    public var kind: RuntimeRequestKind
    public var createdAt: T3Timestamp
    /// False for an async question the run keeps working past (orchestrationV2.ts:1792). Absent
    /// from servers before 3473, which counts as blocking.
    public var blocking: Bool?
    /// Only the user can answer it, like a link card, so it still asks after the run that posted it ends.
    public var userOnly: Bool?

    public init(id: RuntimeRequestId, kind: RuntimeRequestKind, createdAt: T3Timestamp, blocking: Bool? = nil, userOnly: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.blocking = blocking
        self.userOnly = userOnly
    }
}

/// `OrchestrationV2PendingBackgroundTask`. A task without `kind` decodes as `background_task`,
/// like T3's `kindUnionWithFallback`.
public struct PendingBackgroundTask: Codable, Hashable, Sendable {
    public var taskId: String
    public var description: String?
    public var kind: BackgroundTaskKind
    public var childThreadId: ThreadId?
    /// The agent resumes when this work ends (orchestrationV2.ts:556-562). Servers before 3669
    /// don't send it.
    public var awaited: Bool
    /// Awaited work that ends only after a person acts outside the thread, like a sign-in link: the thread asks
    /// for input instead of showing Working (6316 orchestrationV2.ts:1333-1340, 29426f3f6a). Absent before 6316.
    public var needsUserAction: Bool
    /// When `needsUserAction` was last turned on, ISO text stamped by the projection.
    public var needsUserActionAt: String?
    /// The shell command, the turn item that started the work, the thread it runs in and the native item id when it
    /// is not `taskId` (6316 orchestrationV2.ts:1317-1326), for the Background work dialog. Optional on the wire.
    public var command: String?
    public var itemId: String?
    public var sourceThreadId: ThreadId?
    public var nativeItemId: String?

    public init(taskId: String, description: String? = nil, kind: BackgroundTaskKind, childThreadId: ThreadId? = nil, awaited: Bool = false,
                needsUserAction: Bool = false, needsUserActionAt: String? = nil, command: String? = nil, itemId: String? = nil,
                sourceThreadId: ThreadId? = nil, nativeItemId: String? = nil) {
        self.command = command; self.itemId = itemId; self.sourceThreadId = sourceThreadId; self.nativeItemId = nativeItemId
        self.taskId = taskId
        self.description = description
        self.kind = kind
        self.childThreadId = childThreadId
        self.awaited = awaited
        self.needsUserAction = needsUserAction
        self.needsUserActionAt = needsUserActionAt
    }

    private enum CodingKeys: String, CodingKey {
        case taskId, description, kind, childThreadId, awaited, needsUserAction, needsUserActionAt, command, itemId, sourceThreadId, nativeItemId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        taskId = try c.decode(String.self, forKey: .taskId)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        kind = try c.decodeIfPresent(BackgroundTaskKind.self, forKey: .kind) ?? .backgroundTask
        childThreadId = try c.decodeIfPresent(ThreadId.self, forKey: .childThreadId)
        awaited = try c.decodeIfPresent(Bool.self, forKey: .awaited) ?? false
        needsUserAction = try c.decodeIfPresent(Bool.self, forKey: .needsUserAction) ?? false
        needsUserActionAt = try c.decodeIfPresent(String.self, forKey: .needsUserActionAt)
        command = try? c.decodeIfPresent(String.self, forKey: .command)
        itemId = try? c.decodeIfPresent(String.self, forKey: .itemId)
        sourceThreadId = try? c.decodeIfPresent(ThreadId.self, forKey: .sourceThreadId)
        nativeItemId = try? c.decodeIfPresent(String.self, forKey: .nativeItemId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(taskId, forKey: .taskId)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(childThreadId, forKey: .childThreadId)
        if awaited { try c.encode(true, forKey: .awaited) }
        if needsUserAction { try c.encode(true, forKey: .needsUserAction) }
        try c.encodeIfPresent(needsUserActionAt, forKey: .needsUserActionAt)
        try c.encodeIfPresent(command, forKey: .command)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(sourceThreadId, forKey: .sourceThreadId)
        try c.encodeIfPresent(nativeItemId, forKey: .nativeItemId)
    }
}

/// `ThreadGroup` (6316 contracts/orchestrationV2.ts:575-588): an id of 1-64 `[a-zA-Z0-9_-]`, a name of 1-80 characters
/// without control characters, and an optional icon in the project icon union (`ProjectIconOverride`), kept as JSON
/// so the sidebar reads it with the project icon reader.
public struct ThreadGroup: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var icon: JSONValue?

    public init(id: String, name: String, icon: JSONValue? = nil) {
        self.id = id; self.name = name; self.icon = icon
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let icon = try c.decodeIfPresent(JSONValue.self, forKey: .icon)
        self.icon = icon == .null ? nil : icon
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(icon, forKey: .icon)
    }

    /// The wire value: the group, or `null` to leave one.
    public static func json(_ group: ThreadGroup?) -> JSONValue {
        guard let group else { return .null }
        var o: [String: JSONValue] = ["id": .string(group.id), "name": .string(group.name)]
        if let icon = group.icon { o["icon"] = icon }
        return .object(o)
    }

    /// `threadGroupName` (cr/state/threadGroups.ts:282-289): control characters become spaces, then trim, cap at 80
    /// and trim again. Nil when nothing is left.
    public static func name(_ raw: String) -> String? {
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        let name = String(cleaned.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// A new group's id: a UUID, as ThreadGroupDialog.tsx makes one.
    public static func newId() -> String { UUID().uuidString.lowercased() }
}

/// `OrchestrationV2ProviderGoal` (orchestrationV2.ts:858-868).
public struct ProviderGoal: Codable, Hashable, Sendable {
    public var objective: String
    public var status: GoalStatus
    public var tokensUsed: Int?
    public var tokenBudget: Int?
    public var timeUsedSeconds: Int?
    public var checks: Int?
    public var lastCheck: String?
}

/// `OrchestrationV2LimitRecovery` (orchestrationV2.ts:339-346).
public struct LimitRecovery: Codable, Hashable, Sendable {
    public var requestId: String?
    public var runId: RunId
    public var resetAt: T3Timestamp
    public var autoResume: Bool
    public var snooze: Bool?
}

public struct TitleRegeneration: Codable, Hashable, Sendable {
    public var requestId: String
    public var startedAt: T3Timestamp
}

/// `ThreadLinkedPullRequest` (packages/contracts/src/threadPullRequest.ts:24-30), the legacy
/// single link.
public struct ThreadLinkedPullRequest: Codable, Hashable, Sendable {
    public var projectId: ProjectId
    public var repository: String
    public var number: Int
    public var url: String
}

/// `ThreadPullRequestLink` (threadPullRequest.ts:127-136).
public struct ThreadPullRequestLink: Codable, Hashable, Sendable {
    public var host: String
    public var repository: String
    public var number: Int
    public var url: String
    public var source: PullRequestLinkSource
    public var linkedAt: T3Timestamp
    /// Host state from the sync reactor; nil until first sync. Unsynced links count as open.
    public var snapshot: PullRequestSnapshot?
    public var stack: PullRequestStack?
    public var watch: JSONValue?
}

/// `ThreadPullRequestSnapshot` (threadPullRequest.ts:50-69).
public struct PullRequestSnapshot: Codable, Hashable, Sendable {
    public var state: PullRequestState
    public var title: String
    public var headBranch: String
    public var baseBranch: String
    public var isDraft: Bool
    public var updatedAt: T3Timestamp?
    public var syncedAt: T3Timestamp
    public var closedAt: String?
    public var mergedAt: String?
    public var author: JSONValue?
    public var additions: Int?
    public var deletions: Int?
    public var changedFiles: Int?
    public var reviewDecision: String?
    public var checksState: String?
    public var mergeability: String?
}

/// `ThreadPullRequestStack` (threadPullRequest.ts:79-87). Layers run bottom to top.
public struct PullRequestStack: Codable, Hashable, Sendable {
    public struct Layer: Codable, Hashable, Sendable {
        public var number: Int
        public var headBranch: String
        public var state: PullRequestState
    }

    public var kind: String
    public var id: String
    public var number: Int
    public var url: String
    public var base: String
    public var layers: [Layer]
}

extension ThreadShell {
    /// `isProviderNativeSubagentThread` (orchestrationV2.ts:442-451).
    public var isProviderNativeSubagent: Bool { lineage.relationshipToParent == .subagent && creationSource == "provider" }
}

/// `OrchestrationV2WorkflowOrigin` (5258 orchestrationV2.ts:165-174): the workflow run a thread is an agent step
/// of, and the step's name. `environmentId` is where the run lives, another environment for a step run through a link.
public struct WorkflowOrigin: Codable, Hashable, Sendable {
    public var environmentId: String
    public var runId: String
    public var workflow: String
    public var step: String

    public init(environmentId: String, runId: String, workflow: String, step: String) {
        self.environmentId = environmentId; self.runId = runId; self.workflow = workflow; self.step = step
    }
}

/// `OrchestrationV2DelegatedFrom` (4928 orchestrationV2.ts:138-142): the delegating thread and its title then.
public struct DelegatedFrom: Codable, Hashable, Sendable {
    public var environmentId: String
    public var threadId: ThreadId
    public var title: String

    public init(environmentId: String, threadId: ThreadId, title: String) {
        self.environmentId = environmentId
        self.threadId = threadId
        self.title = title
    }
}

extension Array where Element == ThreadShell {
    /// The index of the thread with `id`. It reads only each element's id: `first(where:)` copies every shell it
    /// passes (1.8 KB with dozens of references), 0.47 ms over 1,580 threads against 0.004 ms here.
    public func index(of id: ThreadId) -> Int? {
        for i in indices where self[i].id == id { return i }
        return nil
    }

    /// The thread with `id`, copying only that one.
    public func thread(_ id: ThreadId) -> ThreadShell? { index(of: id).map { self[$0] } }
}

extension ShellSnapshot {
    /// The listed or archived thread with `id`, without copying the others (`[ThreadShell].index(of:)`).
    public func thread(_ id: ThreadId) -> ThreadShell? { threads.thread(id) ?? archivedThreads.thread(id) }
}
