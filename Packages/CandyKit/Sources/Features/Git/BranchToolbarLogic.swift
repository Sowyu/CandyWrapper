import Foundation
import T3Protocol

/// `EnvMode` (BranchToolbar.logic.ts:26-27): run in the project's checkout or in a new worktree.
/// Open, so a mode a newer client or server writes into a draft decodes.
public struct EnvMode: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let local: Self = "local"
    public static let worktree: Self = "worktree"
}

/// BranchToolbar.logic.ts and shared/git.ts helpers the branch toolbar uses.
public enum BranchToolbarLogic {
    /// Where a finished branch operation writes its branch and worktree.
    public enum ResultTarget: Equatable, Sendable { case thread(String), draft(String), none }

    /// A branch operation writes to the thread or draft it started on, never to whatever is open when it ends
    /// (T3 binds `setThreadBranch` to its render's thread, BranchToolbarBranchSelector.tsx:168-194, and git
    /// actions to their checkout, GitActionsControl.tsx:1205-1206). A server thread is updated by its id on its
    /// own environment, a draft by its draft id, open or not.
    public static func resultTarget(startedThreadId: String?, startedDraftId: String?) -> ResultTarget {
        if let startedThreadId { return .thread(startedThreadId) }
        return startedDraftId.map(ResultTarget.draft) ?? .none
    }

    /// The parts of a draft's workspace a checkout result may land on. A draft moved to another project,
    /// mode or worktree while the checkout ran keeps its new place, and the late result is dropped
    /// (`beginBranchPick`, BranchToolbarBranchSelector.tsx at 6316, c1cce2e8c6 #44916; `prepareDraftCheckout`'s
    /// `isCancelled`, usePullRequestActions.ts, da0c243658 #43865).
    public struct DraftWorkspace: Equatable, Sendable {
        public var projectId: String
        public var envMode: EnvMode?
        public var worktreePath: String?
        public init(_ d: DraftSession) { projectId = d.projectId; envMode = d.envMode; worktreePath = d.worktreePath }
    }

    /// `resolveLocalCheckoutBranchMismatch` (BranchToolbar.logic.ts:250-264): a Current checkout thread whose
    /// branch differs from the branch the checkout is on now.
    public static func localCheckoutBranchMismatch(envMode: EnvMode, worktreePath: String?, threadBranch: String?,
                                                    currentBranch: String?) -> (threadBranch: String, currentBranch: String)? {
        guard envMode == .local, worktreePath == nil else { return nil }
        guard let threadBranch, !threadBranch.isEmpty, let currentBranch, !currentBranch.isEmpty, threadBranch != currentBranch else { return nil }
        return (threadBranch, currentBranch)
    }

    /// `offersWorkspaceModes` (BranchToolbar.logic.ts:84-92 at 5258, #41269): No project never has git, even while its
    /// status loads and `isGitRepo` still assumes it does. A plain folder that tracks Git repositories offers New
    /// worktree too (6360, #48899).
    public static func offersWorkspaceModes(isScratchProject: Bool, isGitRepo: Bool, tracksGitRepositories: Bool = false) -> Bool {
        !isScratchProject && (isGitRepo || tracksGitRepositories)
    }

    /// `resolveEnvModeLabel`.
    public static func envModeLabel(_ mode: EnvMode) -> String { mode == .worktree ? "New worktree" : "Current checkout" }

    /// `resolveCurrentWorkspaceLabel`.
    public static func currentWorkspaceLabel(_ worktreePath: String?) -> String {
        worktreePath != nil ? "Current worktree" : envModeLabel(.local)
    }

    /// `resolveLockedWorkspaceLabel`: a locked worktree thread names its folder (#28459, BranchToolbar.logic.ts:118 at
    /// 4928); one without a path is still creating it.
    public static func lockedWorkspaceLabel(_ worktreePath: String?, mode: EnvMode) -> String {
        if let worktreePath { return worktreePath.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "Worktree" }
        return mode == .worktree ? envModeLabel(.worktree) : "Local checkout"
    }

    /// The run context's label (BranchToolbar.tsx:196-202).
    public static func workspaceLabel(mode: EnvMode, worktreePath: String?, modeLocked: Bool, forceNewWorktree: Bool = false) -> String {
        if forceNewWorktree { return envModeLabel(.worktree) }
        if modeLocked { return lockedWorkspaceLabel(worktreePath, mode: mode) }
        return mode == .worktree ? envModeLabel(.worktree) : currentWorkspaceLabel(worktreePath)
    }

    public struct PreviousWorktree: Equatable, Sendable {
        public var branch: String?
        public var worktreePath: String
        public init(branch: String?, worktreePath: String) { self.branch = branch; self.worktreePath = worktreePath }
    }

    public struct ThreadWorkspace: Sendable {
        public var branch: String?
        public var worktreePath: String?
        public var updatedAt: Date?
        public var archived: Bool
        public init(branch: String?, worktreePath: String?, updatedAt: Date?, archived: Bool = false) {
            self.branch = branch; self.worktreePath = worktreePath; self.updatedAt = updatedAt; self.archived = archived
        }
    }

    /// `resolvePreviousWorktreeSeed`: the project's most recently updated worktree other than the current one.
    public static func previousWorktree(_ threads: [ThreadWorkspace], currentWorktreePath: String?) -> PreviousWorktree? {
        var latest: (PreviousWorktree, Date)?
        for t in threads {
            guard let path = t.worktreePath, !path.isEmpty, path != currentWorktreePath, !t.archived, let at = t.updatedAt else { continue }
            if latest == nil || at > latest!.1 { latest = (PreviousWorktree(branch: t.branch, worktreePath: path), at) }
        }
        return latest?.0
    }

    /// `resolvePreviousWorktreeLabel`.
    public static func previousWorktreeLabel(_ seed: PreviousWorktree) -> String {
        seed.branch.map { "Previous worktree (\($0))" } ?? "Previous worktree"
    }

    /// `resolveLocalCheckoutBranchMismatch` (BranchToolbar.logic.ts:250-264): a thread in the project
    /// checkout whose recorded branch is not the checked-out one.
    public struct BranchMismatch: Equatable, Sendable {
        public var threadBranch: String
        public var currentBranch: String
        public init(threadBranch: String, currentBranch: String) { self.threadBranch = threadBranch; self.currentBranch = currentBranch }
        /// `branchMismatchKey` (ChatView.logic.ts:910-918).
        public func key(threadId: String) -> String { "\(threadId):\(threadBranch):\(currentBranch)" }
        /// The branch's tooltip (ChatView.tsx:7816-7819).
        public var tooltip: String { "This thread last ran on \(threadBranch). Sending will continue on \(currentBranch)." }
    }

    public static func localCheckoutBranchMismatch(mode: EnvMode, worktreePath: String?, threadBranch: String?,
                                                   currentGitBranch: String?) -> BranchMismatch? {
        guard mode == .local, worktreePath == nil, let threadBranch, !threadBranch.isEmpty,
              let currentGitBranch, !currentGitBranch.isEmpty, threadBranch != currentGitBranch else { return nil }
        return BranchMismatch(threadBranch: threadBranch, currentBranch: currentGitBranch)
    }

    /// `shouldShowBranchMismatchBanner` (ChatView.logic.ts:926-936): only once the user starts a message,
    /// then kept until the mismatch changes, unless dismissed for the session.
    public static func showsBranchMismatchBanner(hasMismatch: Bool, dismissed: Bool, composerHasContent: Bool, wasShown: Bool) -> Bool {
        guard hasMismatch, !dismissed else { return false }
        return composerHasContent || wasShown
    }

    /// `resolveBranchToolbarValue`: a new worktree shows its chosen base, otherwise the checkout's ref.
    /// `currentGitBranch` is `.some(nil)` for a detached HEAD, which shows no branch, and nil while the
    /// status is unknown (#47434, BranchToolbar.logic.ts at 6316).
    public static func toolbarValue(mode: EnvMode, worktreePath: String?, threadBranch: String?, currentGitBranch: String??) -> String? {
        if mode == .worktree && worktreePath == nil { return threadBranch ?? currentGitBranch ?? nil }
        guard let currentGitBranch else { return threadBranch }
        return currentGitBranch
    }

    /// `trimAsciiWhitespace` (contracts/src/baseSchemas.ts:59-69 at 6316): only space and tab to carriage
    /// return go, so a branch name with a no-break or ideographic space keeps it (#46205).
    public static func trimAsciiWhitespace(_ s: String) -> String {
        let ascii: (Unicode.Scalar) -> Bool = { $0 == " " || (0x09...0x0d).contains($0.value) }
        let scalars = s.unicodeScalars
        guard let start = scalars.firstIndex(where: { !ascii($0) }), let end = scalars.lastIndex(where: { !ascii($0) }) else { return "" }
        return String(scalars[start...end])
    }

    /// `resolveBranchTriggerLabel` (BranchToolbar.logic.ts:205-227): only the server knows a local branch's remote.
    public static func triggerLabel(worktreePath: String?, mode: EnvMode, branch: String?, branchIsRemote: Bool?, startFromOrigin: Bool) -> String {
        guard let branch else { return "Select ref" }
        if mode == .worktree && worktreePath == nil {
            return startFromOrigin && branchIsRemote == false ? "From \(branch) (remote)" : "From \(branch)"
        }
        return branch
    }

    /// `resolveEffectiveEnvMode` for a draft (no server thread).
    public static func draftEnvMode(worktreePath: String?, draftMode: EnvMode?) -> EnvMode {
        if worktreePath != nil { return .local }
        return draftMode == .worktree ? .worktree : .local
    }

    /// `resolveDraftEnvModeAfterBranchChange`.
    public static func envModeAfterBranchChange(nextWorktreePath: String?, currentWorktreePath: String?, mode: EnvMode) -> EnvMode {
        if nextWorktreePath != nil { return .worktree }
        if mode == .worktree && currentWorktreePath == nil { return .worktree }
        return .local
    }

    public struct SelectionTarget: Equatable, Sendable {
        public var checkoutCwd: String
        public var nextWorktreePath: String?
        public var reuseExistingWorktree: Bool
    }

    /// `resolveBranchSelectionTarget`: a ref checked out in another worktree is reused there.
    public static func selectionTarget(projectCwd: String, worktreePath: String?, ref: VcsRef) -> SelectionTarget {
        if let path = ref.worktreePath {
            return SelectionTarget(checkoutCwd: path, nextWorktreePath: path == projectCwd ? nil : path, reuseExistingWorktree: true)
        }
        let next = worktreePath != nil && ref.isDefault ? nil : worktreePath
        return SelectionTarget(checkoutCwd: next ?? projectCwd, nextWorktreePath: next, reuseExistingWorktree: false)
    }

    /// `sanitizeNewRefName` (shared/git.ts:313-315): trimmed, whitespace runs become one dash.
    public static func sanitizeNewRefName(_ raw: String) -> String {
        trimAsciiWhitespace(raw)
            .replacingOccurrences(of: "[ \\t\\n\\r\\f\\x{0B}]+", with: "-", options: .regularExpression)
    }

    /// `deriveLocalBranchNameFromRemoteRef`: `origin/feature/x` becomes `feature/x`. A known remote name wins
    /// over the first slash, since remote names can hold slashes (5258 shared/git.ts, 6c0621f78a #42301).
    public static func localBranchName(fromRemote name: String, remoteName: String? = nil) -> String {
        if let remoteName, !remoteName.isEmpty, name.hasPrefix(remoteName + "/") { return String(name.dropFirst(remoteName.count + 1)) }
        guard let i = name.firstIndex(of: "/"), i != name.startIndex, name.index(after: i) != name.endIndex else { return name }
        return String(name[name.index(after: i)...])
    }

    /// `isTemporaryWorktreeBranch` (shared/git.ts:14-26, 143-145).
    public static func isTemporaryWorktreeBranch(_ name: String) -> Bool {
        let hex = "[0-9a-f]{8}", uuid = "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
        let pattern = "^(?:t3[-/]\(hex)|t3code(?:[-/]\(hex)|/\(uuid)))$"
        return name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().range(of: pattern, options: .regularExpression) != nil
    }

    /// The picker's synthetic rows (BranchToolbarBranchSelector.tsx:303-317).
    public static let createRefPrefix = "__create_new_branch__:"

    /// `shouldIncludeBranchPickerItem`: substring match, also on the query's sanitized name; the create row stays.
    public static func includes(_ item: String, normalizedQuery q: String, createItem: String?) -> Bool {
        if q.isEmpty || item == createItem { return true }
        let lower = item.lowercased()
        if lower.contains(q) { return true }
        let sanitized = sanitizeNewRefName(q)
        return !sanitized.isEmpty && sanitized != q && lower.contains(sanitized)
    }

    /// The picker rows for `refs` and the typed query: every ref, then "Create new ref" when the query names
    /// a ref that doesn't exist and creating is allowed, filtered by `includes`.
    public static func pickerItems(refs: [VcsRef], query: String, canCreate: Bool) -> [String] {
        let trimmed = trimAsciiWhitespace(query)
        let createItem = canCreate && !trimmed.isEmpty ? createRefPrefix + trimmed : nil
        var items = refs.map(\.name)
        if let createItem, !refs.contains(where: { $0.name == sanitizeNewRefName(trimmed) }) { items.append(createItem) }
        let q = trimmed.lowercased()
        return q.isEmpty ? items : items.filter { includes($0, normalizedQuery: q, createItem: createItem) }
    }

    /// `BranchPickerRefItem`'s trailing word: current, worktree, remote or default.
    public static func refBadge(_ ref: VcsRef, projectCwd: String?) -> String? {
        if ref.current { return "current" }
        if let path = ref.worktreePath, let projectCwd, path != projectCwd { return "worktree" }
        if ref.isRemote == true { return "remote" }
        if ref.isDefault { return "default" }
        return nil
    }

    /// `branchStatusText`.
    public static func statusText(loading: Bool, loadingMore: Bool, hasNextPage: Bool, shown: Int, total: Int) -> String? {
        if loading { return "Loading refs..." }
        if loadingMore { return "Loading more refs..." }
        if hasNextPage { return "Showing \(shown) of \(total) refs" }
        return nil
    }

    /// `environment.capabilities.worktreeLaunchWithoutBaseRef` (contracts environment.ts at 6347, #54929).
    public static let worktreeLaunchWithoutBaseRef = "worktreeLaunchWithoutBaseRef"

    /// The `launchThread` workspace strategy for a draft's first send (client-runtime commands.ts:646-669,
    /// ChatView.tsx:9218-9230 and 9876-9903): a new worktree from the chosen base, an existing worktree, or
    /// the project root on the draft's branch.
    /// `withoutBaseRef`: a new worktree whose base the server picks after checking the project, for a send made while
    /// Git status loads. Only servers with `worktreeLaunchWithoutBaseRef` take a worktree launch without `baseRef`.
    public static func workspaceStrategy(mode: EnvMode, branch: String?, worktreePath: String?, startFromOrigin: Bool,
                                         withoutBaseRef: Bool = false) -> JSONValue {
        if mode == .worktree, worktreePath == nil, branch != nil || withoutBaseRef {
            var o: [String: JSONValue] = ["type": .string("worktree")]
            if let branch { o["baseRef"] = .string(branch) }
            if startFromOrigin { o["startFromOrigin"] = .bool(true) }
            return .object(o)
        }
        if let worktreePath {
            var o: [String: JSONValue] = ["type": .string("existing_worktree"), "worktreePath": .string(worktreePath)]
            if let branch { o["branch"] = .string(branch) }
            return .object(o)
        }
        var o: [String: JSONValue] = ["type": .string("root")]
        if let branch { o["branch"] = .string(branch) }
        return .object(o)
    }
}
