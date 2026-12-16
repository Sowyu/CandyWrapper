import Foundation

/// `OrchestrationV2ThreadHandoff` (6316 orchestrationV2.ts:195-231): a thread moving to a linked
/// environment. `pending` waits for the thread's turn to end, `departing` takes no new runs, and
/// `departed` continues on `environmentId` as `threadId` and only reads here. Kept flat so a state
/// a later server adds still decodes; such a state closes nothing. Absent before Nightly 6316.
public struct ThreadHandoff: Codable, Hashable, Sendable {
    public var state: State
    public var handoffId: String
    public var environmentId: String
    public var label: String
    public var projectId: ProjectId?
    public var continuationPrompt: String?
    /// `pending`: when the user accepted, as ISO text. A message after it keeps the thread here.
    public var acceptedAt: String?
    /// `departing`: the import was sent and waits for the destination to confirm it.
    public var confirmingImport: Bool?
    /// `departed`: the thread it continues as, in `environmentId`.
    public var threadId: ThreadId?
    /// `failed`.
    public var lastError: String?

    public struct State: OpenStringEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let pending: Self = "pending"
        public static let departing: Self = "departing"
        public static let departed: Self = "departed"
        public static let failed: Self = "failed"
    }

    private enum CodingKeys: String, CodingKey {
        case state, handoffId, environmentId, label, projectId, continuationPrompt, acceptedAt, confirmingImport, threadId, lastError
    }

    public init(state: State, handoffId: String, environmentId: String, label: String, projectId: ProjectId? = nil,
                continuationPrompt: String? = nil, acceptedAt: String? = nil, confirmingImport: Bool? = nil,
                threadId: ThreadId? = nil, lastError: String? = nil) {
        self.state = state
        self.handoffId = handoffId
        self.environmentId = environmentId
        self.label = label
        self.projectId = projectId
        self.continuationPrompt = continuationPrompt
        self.acceptedAt = acceptedAt
        self.confirmingImport = confirmingImport
        self.threadId = threadId
        self.lastError = lastError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(State.self, forKey: .state)
        handoffId = try c.decodeIfPresent(String.self, forKey: .handoffId) ?? ""
        environmentId = try c.decodeIfPresent(String.self, forKey: .environmentId) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        projectId = try c.decodeIfPresent(ProjectId.self, forKey: .projectId)
        continuationPrompt = try c.decodeIfPresent(String.self, forKey: .continuationPrompt)
        acceptedAt = try c.decodeIfPresent(String.self, forKey: .acceptedAt)
        confirmingImport = try c.decodeIfPresent(Bool.self, forKey: .confirmingImport)
        threadId = try c.decodeIfPresent(ThreadId.self, forKey: .threadId)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    }

    /// `threadHandoffClosesComposer` (client-runtime state/peerLinks.ts:272-274): the copy left behind
    /// takes no messages once the move is under way.
    public var closesComposer: Bool { state == .departing || state == .departed }

    /// The thread this copy continues as, once it departed.
    public var continuation: (environmentId: String, threadId: ThreadId)? {
        guard state == .departed, let threadId, !environmentId.isEmpty else { return nil }
        return (environmentId, threadId)
    }
}

extension ThreadHandoff {
    /// `threadCanStartHandoff` (client-runtime state/peerLinks.ts:267-268): no move waits, runs or is done.
    public static func canStart(_ handoff: ThreadHandoff?) -> Bool { handoff == nil || handoff?.state == .failed }
}

/// `OrchestrationV2LinkOrigin` (6316 orchestrationV2.ts:129-134): the linked environment whose agent
/// started this work here.
public struct ThreadLinkOrigin: Codable, Hashable, Sendable {
    public var sessionId: String
    public var label: String
    public var access: String?
    public var adopted: Bool?

    public init(sessionId: String, label: String, access: String? = nil, adopted: Bool? = nil) {
        self.sessionId = sessionId
        self.label = label
        self.access = access
        self.adopted = adopted
    }

    /// `linkOriginIsFenced` (orchestrationV2.ts:142-143).
    public var isFenced: Bool { access != "full-access" && adopted != true }
}

/// `isMovedThreadId` (orchestrationV2.ts:146).
public func isMovedThreadId(_ id: String) -> Bool { id.hasPrefix("thread:import:") }
