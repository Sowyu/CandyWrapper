import Foundation

/// Moving a thread to a linked machine, `threadHandoff.*` (6316 rpc.ts:1040-1104). All four need
/// `orchestration:operate` (clientRpcPermissions.ts). A 5258 server serves none of them.
public enum ThreadHandoffRPC {
    public static let options = "threadHandoff.options"
    public static let start = "threadHandoff.start"
    public static let cancel = "threadHandoff.cancel"
    public static let adopt = "threadHandoff.adopt"
    /// The capability a server that takes moved threads advertises (environment.ts).
    public static let importCapability = "threadImport"

    public static func optionsInput(threadId: ThreadId) -> JSONValue { .object(["threadId": .string(threadId.rawValue)]) }

    /// `turnItemId` accepts the agent's request with that id.
    public static func startInput(threadId: ThreadId, environmentId: String, projectId: ProjectId? = nil, turnItemId: TurnItemId? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["threadId": .string(threadId.rawValue), "environmentId": .string(environmentId)]
        if let projectId { o["projectId"] = .string(projectId.rawValue) }
        if let turnItemId { o["turnItemId"] = .string(turnItemId.rawValue) }
        return .object(o)
    }

    /// With `turnItemId` it declines that request; without, it cancels a move waiting on its turn or clears a failed
    /// one. `handoffId` limits it to that move, so a stale dismiss can't end a newer one (rpc.ts:1084-1097).
    public static func cancelInput(threadId: ThreadId, turnItemId: TurnItemId? = nil, handoffId: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["threadId": .string(threadId.rawValue)]
        if let turnItemId { o["turnItemId"] = .string(turnItemId.rawValue) }
        if let handoffId { o["handoffId"] = .string(handoffId) }
        return .object(o)
    }

    public static func adoptInput(threadId: ThreadId) -> JSONValue { .object(["threadId": .string(threadId.rawValue)]) }
}

/// `ThreadHandoffProjectChoice` (rpc.ts:1040-1045).
public struct ThreadHandoffProjectChoice: Decodable, Hashable, Sendable {
    public var id: ProjectId
    public var title: String
    public var workspaceRoot: String
    public init(id: ProjectId, title: String, workspaceRoot: String) { self.id = id; self.title = title; self.workspaceRoot = workspaceRoot }
}

/// `ThreadHandoffOption` (rpc.ts:1047-1055): a linked machine the thread could move to. `reason` nil means it can
/// take the thread; with `projectSelectionRequired` it can once the user picks a project.
public struct ThreadHandoffOption: Decodable, Hashable, Sendable {
    public var environmentId: String
    public var label: String
    public var projectId: ProjectId?
    public var reason: String?
    public var projectSelectionRequired: Bool?
    public var projectChoices: [ThreadHandoffProjectChoice]?

    public init(environmentId: String, label: String, projectId: ProjectId? = nil, reason: String? = nil,
                projectSelectionRequired: Bool? = nil, projectChoices: [ThreadHandoffProjectChoice]? = nil) {
        self.environmentId = environmentId; self.label = label; self.projectId = projectId; self.reason = reason
        self.projectSelectionRequired = projectSelectionRequired; self.projectChoices = projectChoices
    }

    /// Whether it can be picked: it takes the thread, or will once a project is picked.
    public var isMovable: Bool { reason == nil || projectSelectionRequired == true }

    public static func list(_ reply: JSONValue) -> [ThreadHandoffOption] {
        (reply["options"]?.arrayValue ?? []).compactMap { try? $0.decode(as: ThreadHandoffOption.self) }
    }

    /// `defaultHandoffTarget` (client-runtime state/peerLinks.ts:276-293): `preferred` while it can take the thread,
    /// else the only one that can. Several with no preference leave the choice blank.
    public static func defaultTarget(_ options: [ThreadHandoffOption], preferred: String?) -> ThreadHandoffOption? {
        let movable = options.filter(\.isMovable)
        return movable.first { $0.environmentId == preferred } ?? (movable.count == 1 ? movable[0] : nil)
    }

    /// `handoffRequestTarget` (client-runtime handoffRequest.ts:66-81): the user's pick, else the agent's suggestion,
    /// while it can take the thread. With neither the choice starts blank.
    public static func requestTarget(_ options: [ThreadHandoffOption], wanted: String?) -> ThreadHandoffOption? {
        options.first { $0.environmentId == wanted && $0.isMovable }
    }
}

/// `useHandoffProject` (useHandoffProject.tsx:15-89 at 6316) without its views: which projects a machine that wants one
/// offers, which one is picked, and whether "Add project and move" clones the thread's project there instead.
public struct HandoffProjectPick: Equatable, Sendable {
    /// A project already on the target machine, with its repository's `canonicalKey`.
    public struct Synced: Equatable, Sendable {
        public var choice: ThreadHandoffProjectChoice
        public var canonicalKey: String?
        public init(_ choice: ThreadHandoffProjectChoice, canonicalKey: String?) { self.choice = choice; self.canonicalKey = canonicalKey }
    }

    public var candidates: [ThreadHandoffProjectChoice] = []
    public var projectId: ProjectId?
    /// No project picked or matched, and the thread's project can be cloned onto the target.
    public var offersClone = false

    public init() {}

    /// The server's choices, then the target's synced projects it left out. Without server choices, the one synced
    /// project from the same repository is picked for the user (:30-48).
    public static func resolve(needsProject: Bool, projectChoices: [ThreadHandoffProjectChoice]?, synced: [Synced],
                               sourceKey: String?, picked: ProjectId?, canClone: Bool) -> HandoffProjectPick {
        var pick = HandoffProjectPick()
        guard needsProject else { return pick }
        if let projectChoices {
            pick.candidates = projectChoices + synced.map(\.choice).filter { s in !projectChoices.contains { $0.id == s.id } }
        } else {
            pick.candidates = synced.map(\.choice)
        }
        let matches = sourceKey != nil && projectChoices == nil ? synced.filter { $0.canonicalKey == sourceKey } : []
        pick.projectId = pick.candidates.first { $0.id == picked }?.id ?? (matches.count == 1 ? matches[0].choice.id : nil)
        pick.offersClone = pick.projectId == nil && canClone
        return pick
    }
}

/// The `handoff_request` turn item (6316 orchestrationV2.ts:2121-2150): an agent asks to move its thread.
public struct HandoffRequest: Hashable, Sendable {
    public var environmentId: String?
    public var label: String?
    public var projectId: ProjectId?
    public var continuationPrompt: String?
    public var status: String
    public var acceptedEnvironmentId: String?
    public var acceptedLabel: String?
    public var acceptedHandoffId: String?
    /// A failed accepted move keeps `accepted` and sets this.
    public var failure: String?

    public init?(_ item: TurnItem) {
        guard item.type == .handoffRequest else { return nil }
        environmentId = item.string("environmentId")
        label = item.string("label")
        projectId = item.string("projectId").map { ProjectId($0) }
        continuationPrompt = item.string("continuationPrompt")
        status = item.string("handoffStatus") ?? "pending"
        acceptedEnvironmentId = item.string("acceptedEnvironmentId")
        acceptedLabel = item.string("acceptedLabel")
        acceptedHandoffId = item.string("acceptedHandoffId")
        failure = item.string("failure")
    }

    /// `handoffRequestDisplay` (client-runtime handoffRequest.ts:22-46).
    public enum Display: Equatable, Sendable {
        case pending
        /// Inherited by a fork: only the thread that asked can move.
        case pendingElsewhere(label: String)
        case answered(accepted: Bool, label: String)
    }

    /// The card's target: the user's pick, else the agent's machine, while it can take the thread. The agent's
    /// project goes with its own machine; any other machine that wants a project needs the user's pick
    /// (HandoffRequestCard.tsx:106-114).
    public struct Choice: Equatable, Sendable {
        public var target: ThreadHandoffOption?
        /// A machine the thread's machine isn't linked to yet: Move links them first.
        public var toLink: LinkTarget?
        public var suggestedProject: ProjectId?
        public var needsProject: Bool
        public init(target: ThreadHandoffOption?, toLink: LinkTarget? = nil, suggestedProject: ProjectId?, needsProject: Bool) {
            self.target = target; self.toLink = toLink; self.suggestedProject = suggestedProject; self.needsProject = needsProject
        }
        public var targetEnvironmentId: String? { toLink?.environmentId ?? target?.environmentId }
        public var targetLabel: String? { toLink?.label ?? target?.label }
    }

    /// A machine this client is connected to and knows an address for, which the thread's machine has no link to
    /// (`handoffLinkCandidates`, handoffRequest.ts:51-59). Whether the session may link it is the app's check.
    public struct LinkTarget: Hashable, Sendable {
        public var environmentId: String
        public var label: String
        public init(environmentId: String, label: String) { self.environmentId = environmentId; self.label = label }
    }

    /// `HANDOFF_LINK_DEFAULT_ACCESS` (handoffRequest.ts:49).
    public static let linkDefaultAccess = "approval-required"

    /// `linkable` leaves out machines `options` already lists (HandoffRequestCard.tsx:98-114). A machine to link always
    /// needs a project, unless it is the agent's own pick and the agent named one.
    public func choice(_ options: [ThreadHandoffOption], picked: String?, linkable: [LinkTarget] = []) -> Choice {
        let wanted = picked ?? environmentId
        let toLink = linkable.first { l in l.environmentId == wanted && !options.contains { $0.environmentId == l.environmentId } }
        let target = toLink == nil ? ThreadHandoffOption.requestTarget(options, wanted: wanted) : nil
        let env = toLink?.environmentId ?? target?.environmentId
        let suggested = env != nil && env == environmentId ? projectId : nil
        return Choice(target: target, toLink: toLink, suggestedProject: suggested,
                      needsProject: suggested == nil && (toLink != nil || target?.projectSelectionRequired == true))
    }

    /// `local`: the item is the thread's own, not one a fork inherited.
    public func display(local: Bool) -> Display {
        switch status {
        case "pending": return local ? .pending : .pendingElsewhere(label: "Waiting in the original thread")
        case "accepted": return .answered(accepted: true, label: acceptedLabel.map { "Accepted for \($0)" } ?? "Accepted")
        case "declined": return .answered(accepted: false, label: "Declined")
        default: return .answered(accepted: false, label: "Closed")
        }
    }
}
