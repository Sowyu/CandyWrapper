import Foundation
import T3Protocol
import T3Store

/// A new thread that exists only in the composer until its first send (T3's `DraftSessionState`). Both ids
/// are scoped: the project's environment is where the thread will be created.
public struct DraftSession: Codable, Equatable, Sendable {
    public var draftId: String
    public var threadId: String
    public var projectId: String
    public var createdAt: Date
    /// The branch toolbar's picks (`DraftThreadState`: `envMode`, `branch`, `worktreePath`, `startFromOrigin`).
    public var envMode: EnvMode?
    public var branch: String?
    public var worktreePath: String?
    public var startFromOrigin: Bool?
    public var environmentSelection: String?
    public var loadBalancedEnvironmentId: String?
    /// The thread group the first send starts the thread in ("New thread in group", useHandleNewThread.ts:276-355).
    public var group: ThreadGroup?
    /// The user picked the workspace mode or start-from-origin, so it carries when the draft moves; otherwise a moved
    /// draft takes the destination's default (`workspaceExplicit`, composerDraftStore.ts at 6347, #43396). Drafts saved
    /// before it decode as nil, which counts as not picked.
    public var workspaceExplicit: Bool?
    /// The repositories picked for a new worktree (`DraftThreadState.worktreeRepositories`, 6360); nil until the user
    /// picks, so the project's last choice applies. Dropped when the draft moves to another project.
    public var worktreeRepositories: [String]?
    /// The pull request checked out into this draft and its branch (`DraftCheckoutPullRequest`, composerDraftStore.ts
    /// at 6360), linked to the thread on the first send.
    public var checkoutPullRequest: CheckoutPullRequest?
    public struct CheckoutPullRequest: Codable, Equatable, Sendable {
        public var url: String
        public var branch: String
        public init(url: String, branch: String) { self.url = url; self.branch = branch }
    }

    /// `checkoutPullRequestUrlToLink`: the checkout's URL while the draft is still on its branch. The branch is
    /// compared at send time because the live branch sync can briefly write the pre-checkout branch back.
    public var checkoutPullRequestUrlToLink: String? {
        checkoutPullRequest.flatMap { $0.branch == branch ? $0.url : nil }
    }

    public init(draftId: String, threadId: String, projectId: String, createdAt: Date, envMode: EnvMode? = nil,
                branch: String? = nil, worktreePath: String? = nil, startFromOrigin: Bool? = nil) {
        self.draftId = draftId
        self.threadId = threadId
        self.projectId = projectId
        self.createdAt = createdAt
        self.envMode = envMode
        self.branch = branch
        self.worktreePath = worktreePath
        self.startFromOrigin = startFromOrigin
    }

    /// An empty draft reopened from a new-thread surface drops its old workspace: the explicit options win, else
    /// all four go back to nil so the configured default applies again (useHandleNewThread.ts:200-262).
    public mutating func resetWorkspace(to explicit: DraftSession?) {
        envMode = explicit?.envMode
        branch = explicit?.branch
        worktreePath = explicit?.worktreePath
        startFromOrigin = explicit?.startFromOrigin
        workspaceExplicit = Self.explicit(explicit)
    }

    /// `pickExplicitWorkspaceOptions` (useHandleNewThread.ts at 6347): options that name a mode or start-from-origin
    /// were the caller's pick.
    public static func explicit(_ options: DraftSession?) -> Bool? {
        options?.envMode != nil || options?.startFromOrigin != nil ? true : nil
    }
}

/// The draft screen's project picker choosing another project (DraftHeroHeadline.tsx:211-247 in 2994, 38571328a).
public enum DraftProjectMove {
    /// `composerDraftHasUserContent` (composerDraftStore.ts:427-443): typed text or attachments. With none the picker
    /// opens the chosen project's own draft; with some the open draft moves there.
    public static func hasUserContent(prompt: String, attachmentCount: Int) -> Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachmentCount > 0
    }

    /// `setLogicalProjectDraftThreadId` (composerDraftStore.ts:2724-2818) with `createDraftThreadState` (:1601-1640):
    /// the draft maps to `key` alone; its branch, worktree and load-balanced machine are dropped. Its workspace mode
    /// and start-from-origin carry only when the user picked them or a worktree; else they clear so the destination's
    /// default loads (`retargetDraftWorkspace`, 6347 #43396, #43394). The draft `key` held before survives under its
    /// own id only if `keep` says it holds content.
    public static func move(_ draft: DraftSession, to projectId: ProjectId, key: String, in sessions: [String: DraftSession],
                            keep: (DraftSession) -> Bool) -> (sessions: [String: DraftSession], moved: DraftSession) {
        var sessions = sessions.filter { $0.value.draftId != draft.draftId }
        if let displaced = sessions.removeValue(forKey: key), keep(displaced) { sessions["draft:" + displaced.draftId] = displaced }
        var moved = draft
        moved.projectId = projectId.rawValue
        moved.threadId = ThreadId(EnvironmentScope.localId(of: draft.threadId)).scoped(to: projectId.environmentId ?? "").rawValue
        if draft.projectId != projectId.rawValue, draft.workspaceExplicit != true, draft.worktreePath == nil {
            moved.envMode = nil
            moved.startFromOrigin = nil
        }
        if draft.projectId != projectId.rawValue { moved.worktreeRepositories = nil }
        moved.branch = nil
        moved.worktreePath = nil
        moved.loadBalancedEnvironmentId = nil
        sessions[key] = moved
        return (sessions, moved)
    }
}

/// A draft's first send, `orchestration.launchThread`. T3's server creates the thread with `thread.create`, which
/// never checks for an existing thread: a launch with a used thread id rewrites that thread's shell (title,
/// project, lineage, created time) and appends the message to its history (Orchestrator.ts:2183-2232,
/// ThreadLaunchService.ts:684-800). So a launch never reuses a thread id:
///
/// - the launch mints its thread id, so a stored draft's id is never sent, even one another copy of the app
///   already launched and wrote back into the shared defaults;
/// - the session leaves the store while the launch flies, so New thread mints a fresh draft instead of
///   reopening it (T3 marks it `promotedTo` and skips it, useHandleNewThread.ts:171-183).
public enum NewThreadDraftLaunch {
    /// Takes `session` out of `sessions` and returns it with a new thread id in its environment, plus the
    /// key it was stored under for `restore`.
    public static func begin(_ session: DraftSession, in sessions: inout [String: DraftSession],
                             newId: () -> String = { UUID().uuidString.lowercased() }) -> (launch: DraftSession, key: String?) {
        let key = sessions.first { $0.value.draftId == session.draftId }?.key
        sessions = sessions.filter { $0.value.draftId != session.draftId }
        var launch = session
        let env = ProjectId(session.projectId).environmentId ?? ""
        launch.threadId = ThreadId(newId()).scoped(to: env).rawValue
        return (launch, key)
    }

    /// A failed launch: the draft goes back under `key` with yet another thread id, since the server may have
    /// created the failed one. Nil when the key holds another draft by now.
    public static func restore(_ launch: DraftSession, key: String?, in sessions: inout [String: DraftSession],
                               newId: () -> String = { UUID().uuidString.lowercased() }) -> DraftSession? {
        guard let key, sessions[key] == nil else { return nil }
        var session = launch
        let env = ProjectId(session.projectId).environmentId ?? ""
        session.threadId = ThreadId(newId()).scoped(to: env).rawValue
        sessions[key] = session
        return session
    }
}
