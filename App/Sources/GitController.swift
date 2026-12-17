import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// The branch toolbar and git actions for the open thread or draft (BranchToolbar.tsx,
/// BranchToolbarBranchSelector.tsx, GitActionsControl.tsx, ThreadDetailsPanel.tsx).
///
/// It follows `subscribeVcsStatus` for the workspace the thread runs in (its worktree, else the project root)
/// on the thread's own environment, and asks `vcs.refreshStatus` when the window comes forward (debounced
/// 250 ms) and when the git menu opens. It drives the draft composer's context strip (run context and
/// branch) and the thread details card (run context, branch, the git actions split button, Changes or
/// Initialize Git), opens the branch picker (`vcs.listRefs` pages, `vcs.switchRef`, `vcs.createRef`), runs
/// `git.runStackedAction` (commit, push, create PR and the stacked forms) with its progress events, `vcs.pull`,
/// `vcs.init` and the publish wizard (`server.discoverSourceControl`, `sourceControl.publishRepository`).
/// A draft's picks (workspace mode, branch, worktree, start from origin) live in its `DraftSession`.
@MainActor
final class GitController {
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private let composer: ComposerController
    private var modal: ModalHost?
    private var keyObserver: NSObjectProtocol?
    private var detailsItemsObserver = 0
    isolated deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        ClientSettingsStore.shared.removeObserver(detailsItemsObserver)
        // A pop-out window's controller goes with its window: its status stream ends with it.
        statusTask?.cancel()
        resolveTask?.cancel()
        tick?.invalidate()
    }
    /// Settings > Source Control, set by the app.
    var openSourceControlSettings: (() -> Void)?

    /// What the toolbar works on.
    struct Target: Equatable {
        var environmentId: String
        /// The server thread, nil for a draft.
        var threadId: ThreadId?
        /// The draft, nil for a server thread.
        var draftId: String?
        var projectId: ProjectId
        var projectRoot: String
        var branch: String?
        var worktreePath: String?
        var envMode: EnvMode
        var startFromOrigin: Bool
        /// The workspace the thread runs in (`branchCwd`, `gitCwd`).
        var cwd: String { worktreePath ?? projectRoot }
        var isDraft: Bool { threadId == nil }
    }

    private(set) var target: Target?
    private(set) var status: VcsStatus?
    private var statusKey: String?
    private var statusTask: Task<Void, Never>?
    /// The first page of refs for the target's workspace (no query): the worktree base default and the
    /// remote check on the trigger label.
    private var refs: [VcsRef] = []
    private var refsLoaded = false
    private var refsKey: String?
    /// Refs per workspace, kept for `VCS_REFS_IDLE_TTL_MS` (client-runtime state/vcs.ts:37) so switching
    /// between threads of a few workspaces doesn't run `git for-each-ref` on every switch.
    private var refsCache: [String: (at: ContinuousClock.Instant, refs: [VcsRef])] = [:]
    private static let refsReuse: Duration = .seconds(30)
    /// The `refsDigest` of each workspace's last status refresh (5258 vcsRefInvalidation.ts:83-110).
    private var refsDigests: [String: String] = [:]
    private var optimisticBranch: String?
    private var branchActionPending = false

    /// A running `git.runStackedAction` or `vcs.pull` (`vcsActionManager` state).
    private struct Running {
        var isPull: Bool
        var label: String?
        var phaseLabel: String?
        var output: String?
        var startedAt = Date()
        var hookStartedAt: Date?
    }
    private var running: Running?
    private var success: (title: String, description: String?, key: String)?
    private var successWork: DispatchWorkItem?
    private var tick: Timer?
    private var focusWork: DispatchWorkItem?

    private var picker: (view: BranchPickerView, popup: OpenPopup, query: String, pages: [VcsListRefsResult], inPanel: Bool)?
    /// The open "Checkout pull request" dialog and its resolve debounce.
    private var checkoutDialog: PullRequestThreadDialog?
    /// The open commit dialog. Its buttons hold it weakly, so this keeps it until the host dismisses.
    private var commitDialog: CommitDialog?
    /// Files excluded in the last submitted commit dialog, kept until a commit is created.
    private var keptExclusions: (branch: String?, paths: Set<String>)?
    private var commitSubmitted = false
    private var resolveTask: Task<Void, Never>?
    static let checkoutPrefix = "__checkout_pull_request__:"
    private var pickerSeq = 0

    /// The details card is per thread in T3 (`threadPanelVisibilityByThreadKey`); kept app-wide here.
    // ponytail: one open state for every thread, closed by default; T3 opens the inline card by default when it fits
    private static let detailsOpenKey = "thread.detailsCardOpen"

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, composer: ComposerController) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        self.composer = composer
        panel.onDetailsToggle = { [weak self] in self?.toggleDetails() }
        let strip = panel.contextStrip
        strip.runContext.action = { [weak self] in self?.openRunContextMenu(inPanel: false) }
        strip.onWideChange = { [weak self] in self?.render() }
        strip.branch.action = { [weak self] in self?.openBranchPicker(inPanel: false) }
        strip.repositories.action = { [weak self] in self?.openRepositoriesMenu() }
        // The chips open what the sidebar row's badges open.
        strip.onPullRequest = { [weak self] in if let id = self?.target?.threadId { self?.sidebar?.actions.openPullRequest(id) } }
        strip.onPullRequestURL = { [weak self] url in if let id = self?.target?.threadId { self?.sidebar?.actions.openPullRequestURL(id, url) } }
        strip.onIssues = { [weak self] in if let id = self?.target?.threadId { self?.sidebar?.actions.openLinkedItems(id) } }
        let branchMenu: (NSEvent, NSView) -> Void = { [weak self] event, view in
            guard let name = self?.resolvedBranch, !name.isEmpty else { return }
            let menu = SidebarCommands.nativeMenu([ThreadMenuItem("copy", "Copy branch name")]) { _ in
                NSPasteboard.general.clearContents()
                let copied = NSPasteboard.general.setString(name, forType: .string)
                if !copied { AnchoredCopyToast.show(from: view, success: false) } // 4928 #36527: only failures toast
            }
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
        strip.branch.onContextMenu = branchMenu
        panel.deviceRow.action = { [weak self] in self?.openDeviceMenu() }
        composer.onRunOnUpdate = { [weak self] in self?.renderDeviceRow() }
        panel.lazyDetailsCard.configure { [weak self] card in
            card.runContext.action = { [weak self] in self?.openRunContextMenu(inPanel: true) }
            card.workspace.action = { [weak self] in self?.openRunContextMenu(inPanel: true, workspaceRow: true) }
            card.branch.onContextMenu = branchMenu
            card.branch.action = { [weak self] in self?.openBranchPicker(inPanel: true) }
            card.gitActions.primary.action = { [weak self] in self?.runQuickAction() }
            card.gitActions.secondary.action = { [weak self, weak card] in if let card { self?.openGitMenu(from: card.gitActions) } }
            card.initGit.action = { [weak self] in self?.initializeGit() }
            card.changes.action = { [weak self] in self?.panel.toggleDiff() }
            self?.renderCard()
        }
        // Redesign's header band carries the totals and its actions menu the git actions; the branch is in the machine
        // row's menu.
        let pill = panel.header.pill
        pill.changes.action = { [weak self] in self?.panel.toggleDiff() }
        pill.menuSections[.git] = { [weak self] in self?.actionsMenuItems() ?? [] }
        detailsItemsObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("persistComposerContextStrip") { self?.renderDeviceRow() }
            guard keys.contains("threadDetailsItems") || keys.contains("threadDetailsUsageEnabled") else { return }
            self?.renderPill()
        }
        composer.onRefresh = { [weak self] in self?.syncBranchMismatch() }
        // The inline card starts open (`DEFAULT_THREAD_PANEL_VISIBILITY`, rightPanelStore.ts:335-338 at 6316).
        // ponytail: one remembered state for every thread, T3 keeps one per thread; add if someone misses that
        panel.setDetailsInlineOpen(UserDefaults.standard.object(forKey: Self.detailsOpenKey) as? Bool ?? true)
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let window = ObjectIdentifier(note.object as AnyObject)
            MainActor.assumeIsolated {
                guard let self, let own = self.panel.window, ObjectIdentifier(own) == window else { return }
                self.scheduleFocusRefresh()
            }
        }
    }

    // MARK: Target

    /// The open thread or draft changed, or the shell did (a thread's branch or worktree moved).
    func refresh() {
        let next = resolveTarget()
        if next != target {
            // T3 keeps the popover's visibility per thread and starts it closed (rightPanelStore.ts:200-203).
            if next?.threadId != target?.threadId || next?.projectId != target?.projectId { panel.closeDetailsPopover() }
            if next?.cwd != target?.cwd || next?.environmentId != target?.environmentId {
                optimisticBranch = nil
                success = nil
            }
            target = next
        }
        syncFolders()
        let key = target.map { "\($0.environmentId)\u{0}\($0.cwd)" }
        if key != statusKey {
            statusKey = key
            status = nil
            refs = []
            refsLoaded = false
            refsKey = nil
            subscribeStatus()
            loadRefs(reuseWithin: Self.refsReuse)
        }
        render()
    }

    func sessionChanged(_ environmentId: String) {
        // A new connection refetches refs (vcs.ts:183-189 refreshes on each connection generation).
        refsCache.removeAll()
        refsDigests.removeAll()
        guard target?.environmentId == environmentId else { return }
        statusKey = nil
        refresh()
    }

    private func resolveTarget() -> Target? {
        guard let snapshot = sidebar?.snapshot else { return nil }
        if let draft = composer.currentDraft {
            let projectId = ProjectId(draft.projectId)
            guard let project = snapshot.projects.first(where: { $0.id == projectId }), let env = projectId.environmentId else { return nil }
            let mode = draft.envMode ?? (project.defaultThreadEnvMode == "worktree" ? .worktree : .local)
            return Target(environmentId: env, threadId: nil, draftId: draft.draftId, projectId: projectId, projectRoot: project.workspaceRoot,
                          branch: draft.branch, worktreePath: forceNewWorktree ? nil : draft.worktreePath,
                          envMode: forceNewWorktree ? .worktree : BranchToolbarLogic.draftEnvMode(worktreePath: draft.worktreePath, draftMode: mode),
                          startFromOrigin: draft.startFromOrigin ?? false)
        }
        guard let id = panel.isDraft ? nil : composer.openThreadId,
              let thread = snapshot.threads.first(where: { $0.id == id }) ?? snapshot.archivedThreads.first(where: { $0.id == id }),
              let project = snapshot.projects.first(where: { $0.id == thread.projectId }), let env = id.environmentId else { return nil }
        let worktree = thread.worktreePath.flatMap { $0.isEmpty ? nil : $0 }
        return Target(environmentId: env, threadId: id, draftId: nil, projectId: thread.projectId, projectRoot: project.workspaceRoot,
                      branch: thread.branch, worktreePath: worktree, envMode: worktree != nil ? .worktree : .local, startFromOrigin: false)
    }

    private var shell: ShellSession? { environments.session(target?.environmentId) }

    // MARK: Status

    private func subscribeStatus() {
        statusTask?.cancel()
        statusTask = nil
        guard let target, let shell else { return }
        let cwd = target.cwd, key = statusKey
        statusTask = shell.supervisor.subscribe(VcsRPC.subscribeStatus, payload: { VcsRPC.cwd(cwd) }, handler: { [weak self] event in
            guard case .value(let json) = event else { return }
            await MainActor.run {
                guard let self, self.statusKey == key else { return }
                self.status = VcsStatus.apply(json, to: self.status)
                self.statusChanged()
            }
        })
    }

    /// `vcs.refreshStatus`: the server re-reads the workspace and pushes the change on the stream.
    private func refreshStatus(onRefreshed: (@MainActor () -> Void)? = nil) {
        // Every git action here ends with this, and T3 drops cached refs when any of them settles (vcs.ts:296-356),
        // so a switch back within `refsReuse` never shows refs from before a pull, init or branch change. A 5258 server
        // answers with `refsDigest` (git.ts:274-279), and the cache stays when the refs did not move
        // (`invalidateCachedVcsRefsIfChanged`, vcs.ts:344-349). Without a digest, or on a failure, it drops as before.
        guard let target, let shell else { refsCache.removeAll(); return }
        let key = statusKey
        Task { [weak self] in
            let value = try? await shell.supervisor.request(VcsRPC.refreshStatus, payload: VcsRPC.cwd(target.cwd))
            guard let self else { return }
            self.settleRefs(key, digest: value?["refsDigest"]?.stringValue)
            guard let value, let fresh = try? value.decode(as: VcsStatus.self) else { return }
            guard self.statusKey == key else { return }
            self.status = fresh
            self.statusChanged()
            onRefreshed?()
        }
    }

    private func settleRefs(_ key: String?, digest: String?) {
        if let key, let digest, refsDigests[key] == digest { return }
        refsCache.removeAll()
        if let key { refsDigests[key] = digest }
    }

    /// `GIT_STATUS_WINDOW_REFRESH_DEBOUNCE_MS`.
    private func scheduleFocusRefresh() {
        focusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshStatus()
                // `revalidateOnReturn`: a draft whose project offers no repository yet reads its folders again.
                if self.target?.isDraft == true, self.repositoryChoices?.isEmpty ?? true { self.reloadFolders() }
            }
        }
        focusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Git's HEAD commit, or its branch from an older server: Files reloads when it moves.
    var onHeadChange: ((String?) -> Void)?

    private func statusChanged() {
        onHeadChange?(status?.headSha ?? status?.refName)
        syncLiveBranch()
        panel.lazyDiffPanel.loaded?.gitStatusChanged(revision: GitActionsLogic.statusRevision(status))
        render()
    }

    /// `resolveLiveThreadBranchUpdate` (logic.ts:483-512): a draft in the project checkout follows the
    /// checkout's ref when it changes outside the app.
    private func syncLiveBranch() {
        guard let target, target.isDraft, running == nil, let status,
              !(target.envMode == .worktree && target.worktreePath == nil) else { return }
        if status.refName == nil && target.branch != nil { return }
        if target.branch == status.refName { return }
        if let threadBranch = target.branch, let ref = status.refName,
           !BranchToolbarLogic.isTemporaryWorktreeBranch(threadBranch), BranchToolbarLogic.isTemporaryWorktreeBranch(ref) { return }
        composer.updateDraft { $0.branch = status.refName }
    }

    // MARK: Refs

    /// With `reuseWithin`, refs fetched that recently for the same workspace stand in for a request.
    private func loadRefs(reuseWithin: Duration? = nil) {
        guard let target, let shell else { return }
        let key = statusKey
        refsKey = key
        let now = ContinuousClock.now
        refsCache = refsCache.filter { now - $0.value.at < Self.refsReuse }
        if let reuseWithin, let key, let hit = refsCache[key], now - hit.at < reuseWithin {
            refs = hit.refs
            refsLoaded = true
            seedWorktreeBase()
            return
        }
        Task { [weak self] in
            let value = try? await shell.supervisor.request(VcsRPC.listRefs, payload: VcsRPC.listRefsInput(cwd: target.cwd))
            guard let self, self.refsKey == key else { return }
            let result = try? value?.decode(as: VcsListRefsResult.self)
            if let result, let key { self.refsCache[key] = (ContinuousClock.now, result.refs) }
            self.refs = result?.refs ?? []
            self.refsLoaded = true
            self.seedWorktreeBase()
            self.render()
        }
    }

    /// The worktree base defaults to the repository's default branch, else the checked-out one
    /// (BranchToolbarBranchSelector.tsx:529-554).
    private func seedWorktreeBase() {
        guard let target, target.isDraft, target.envMode == .worktree, target.worktreePath == nil, target.branch == nil, refsLoaded,
              let base = refs.first(where: \.isDefault)?.name ?? currentGitBranch else { return }
        composer.updateDraft { $0.branch = base }
    }

    private var currentGitBranch: String? { status?.refName ?? refs.first(where: \.current)?.name }
    /// A known repository's ref, nil inside when HEAD is detached; the refs list only while status is unknown
    /// (BranchToolbarBranchSelector.tsx at 6316, #47434).
    private var shownGitBranch: String?? {
        if let status, status.isRepo { return .some(status.refName) }
        return refs.first(where: \.current).map { .some($0.name) } ?? nil
    }

    /// `resolveBranchToolbarValue`, with a pending switch shown at once (`useOptimistic`).
    private var resolvedBranch: String? {
        guard let target else { return nil }
        return optimisticBranch ?? BranchToolbarLogic.toolbarValue(mode: target.envMode, worktreePath: target.worktreePath,
                                                                    threadBranch: target.branch, currentGitBranch: shownGitBranch)
    }

    private var forceNewWorktree: Bool { composer.currentDraft != nil && composer.pickers.currentMultiple != nil }

    private var isSelectingWorktreeBase: Bool {
        guard let target else { return false }
        return target.envMode == .worktree && target.worktreePath == nil && target.isDraft
    }

    private var branchLabel: String {
        guard let target else { return "Select ref" }
        let branch = resolvedBranch
        let remote = branch.flatMap { b in refs.first { $0.name == b } }.map { $0.isRemote == true }
        return BranchToolbarLogic.triggerLabel(worktreePath: target.worktreePath, mode: target.envMode, branch: branch,
                                               branchIsRemote: remote, startFromOrigin: target.startFromOrigin)
    }

    // MARK: Drawing

    private var isRepo: Bool { status?.isRepo ?? true } // assumed while loading, so no init flash
    private var offersModes: Bool {
        BranchToolbarLogic.offersWorkspaceModes(isScratchProject: isScratchTarget, isGitRepo: isRepo, tracksGitRepositories: tracksGitRepositories)
    }

    // MARK: Worktree repositories

    /// The open project's tracked Git folders with commits (`useWorktreeRepositoryChoices`); nil while they load,
    /// can't be read, or the project tracks none.
    private var repositoryChoices: [WorktreeRepositories.Choice]?
    /// A worktree has a repository to work in besides the project folder; true while the folders load.
    private var tracksGitRepositories = false
    private var foldersKey: String?
    private var foldersTask: Task<Void, Never>?
    private var repositoriesMenu: MenuPopupView?

    private var targetProject: ProjectShell? {
        guard let target else { return nil }
        return sidebar?.snapshot?.projects.first { $0.id == target.projectId }
    }

    /// A project that tracks no folders asks the server nothing, so a server without `workspace.listFolders` and
    /// a single-repository project launch as before.
    private func syncFolders() {
        let project = targetProject.flatMap { ($0.trackedFolders ?? []).isEmpty ? nil : $0 }
        let key = project.map { "\($0.id.rawValue)\u{0}\($0.workspaceRoot)" }
        guard key != foldersKey else { return }
        foldersKey = key
        foldersTask?.cancel()
        repositoryChoices = nil
        tracksGitRepositories = project != nil
        reloadFolders()
    }

    /// Reads the folders again: on open, on a return to the window while none offers a worktree, since a repository
    /// can get its first commit outside the app (#47805, #48899).
    private func reloadFolders() {
        guard let key = foldersKey, let project = targetProject, let shell else { return }
        foldersTask?.cancel()
        let input = WorkspaceRPC.project(ProjectId(EnvironmentScope.localId(of: project.id.rawValue)))
        let root = project.workspaceRoot
        foldersTask = Task { [weak self] in
            let folders = try? await shell.supervisor.request(WorkspaceRPC.listFolders, payload: input).decode(as: WorkspaceListFoldersResult.self).folders
            guard !Task.isCancelled, let self, self.foldersKey == key else { return }
            // A server answer is untrusted: the contract caps tracked folders at 64.
            let capped = folders.map { Array($0.prefix(64)) }
            let choices = capped.map { WorktreeRepositories.choices(folders: $0, projectRoot: root) }
            let tracks = capped.map { $0.contains { $0.state == "git" } } ?? true
            guard choices != self.repositoryChoices || tracks != self.tracksGitRepositories else { return }
            self.repositoryChoices = choices
            self.tracksGitRepositories = tracks
            self.render()
            self.refreshRepositoriesMenu()
        }
    }

    /// The draft's choice, else the project's last one.
    private func chosenRepositories(_ target: Target) -> [String]? {
        composer.currentDraft?.worktreeRepositories ?? WorktreeRepositoryChoiceStore.shared.remembered(target.projectId)
    }

    /// `offersRepositoryChoice` (BranchToolbar.tsx:832-837): a draft starting a new worktree in a project that tracks folders.
    private func offersRepositoryChoice(_ target: Target) -> Bool {
        target.isDraft && offersModes && target.envMode == .worktree && target.worktreePath == nil
            && !(targetProject?.trackedFolders ?? []).isEmpty && !(repositoryChoices?.isEmpty ?? true)
    }

    /// What the draft's launch adds: the chosen repositories, and for a plain project folder the base it starts from.
    private var draftRepositoryLaunch: ComposerController.WorktreeRepositoryLaunch {
        guard let target, target.isDraft, foldersKey != nil else { return .init() }
        let selection = WorktreeRepositories.selection(choices: repositoryChoices, chosen: chosenRepositories(target))
        let plain = status?.isRepo == false && tracksGitRepositories
        return .init(repositories: selection.strategyRepositories,
                     plainBaseRef: plain ? WorktreeRepositories.plainProjectBaseRef(WorktreeRepositoryChoiceStore.shared.baseBranch(target.projectId)) : nil)
    }

    private func renderRepositories(_ target: Target) {
        let strip = panel.contextStrip
        let offers = offersRepositoryChoice(target)
        strip.showsRepositories = offers
        if offers {
            let selection = WorktreeRepositories.selection(choices: repositoryChoices, chosen: chosenRepositories(target))
            strip.repositories.text = selection.label
            strip.repositories.tooltipText = "Repositories in the new worktree: \(selection.label)"
        }
        // A plain project folder has no branch of its own: the toolbar names where its repositories start.
        if status?.isRepo == false && offersModes {
            strip.branch.glyphs = []
            strip.branch.text = target.envMode == .worktree && target.worktreePath == nil
                ? WorktreeRepositories.plainProjectBaseLabel(WorktreeRepositoryChoiceStore.shared.baseBranch(target.projectId)) : ""
            strip.branch.interactive = false
        } else {
            strip.branch.glyphs = [IconName.gitBranch.definition]
            strip.branch.interactive = true
            strip.branch.text = branchLabel
            strip.branch.isEnabled = refsLoaded && !branchActionPending
        }
    }

    /// The thread's pull requests and linked issues before the branch (BranchToolbarBranchSelector.tsx:968-992 at 6360, #51899).
    private func renderLinks(_ target: Target) {
        guard let id = target.threadId, let sidebar, let thread = sidebar.snapshot?.threads.first(where: { $0.id == id }) else {
            panel.contextStrip.setLinks(pullRequest: nil, issues: nil)
            return
        }
        let issues = thread.issues?.values ?? []
        let state = SidebarIssueBadge.aggregateState(issues.map { sidebar.state.issueStates[SidebarIssueBadge.stateKey(environmentId: id.environmentId, $0)] })
        panel.contextStrip.setLinks(pullRequest: SidebarPullRequestBadge(thread), issues: SidebarIssueBadge(issues, state: state))
    }

    private func openRepositoriesMenu(from row: ControlView? = nil) {
        guard let target, offersRepositoryChoice(target) else { return }
        reloadFolders()
        let anchor = row ?? panel.contextStrip.repositories
        let placement = PopupPlacement(side: row != nil && panel.deviceRow.opensDown ? .bottom : .top, align: .start, sideOffset: 4, fallbackAxisSide: .none)
        guard let menu = MenuPopupView.show(repositoryItems(filter: ""), from: anchor, placement: placement) else { return }
        if (repositoryChoices?.count ?? 0) > WorktreeRepositories.filterAboveChoices {
            menu.search = MenuSearch(placeholder: "Filter repositories") { [weak self] text in self?.repositoryItems(filter: text) ?? [] }
        }
        repositoriesMenu = menu
        returnFocusToComposer(menu.hostPopup, from: anchor)
    }

    /// Rebuilds the open menu's rows after a choice, keeping the filter.
    private func refreshRepositoriesMenu() {
        guard let menu = repositoriesMenu, menu.window != nil else { repositoriesMenu = nil; return }
        if let search = menu.search { menu.setItems(search.filter(menu.searchText)) } else { menu.setItems(repositoryItems(filter: "")) }
        menu.reposition()
    }

    private func chooseRepositories(_ paths: [String]) {
        guard let target else { return }
        composer.updateDraft { $0.worktreeRepositories = paths }
        WorktreeRepositoryChoiceStore.shared.remember(paths, for: target.projectId)
        render()
        refreshRepositoriesMenu()
    }

    private func repositoryItems(filter: String) -> [MenuItem] {
        guard let target, let choices = repositoryChoices else { return [] }
        let chosen = chosenRepositories(target)
        let selection = WorktreeRepositories.selection(choices: choices, chosen: chosen)
        let selected = Set(selection.selected)
        var items: [MenuItem] = [.label(selection.needsChoice ? "Choose the repositories this thread works on" : "Each gets its own worktree on the thread's branch")]
        let visible = choices.filter { WorktreeRepositories.matches($0, filter: filter) }
        if visible.isEmpty { var none = MenuItem("No repositories match"); none.isDisabled = true; items.append(none) }
        for choice in visible {
            var item = MenuItem.checkbox(choice.name, checked: selected.contains(choice.repositoryPath)) { [weak self] on in
                guard let self, let target = self.target else { return }
                let now = WorktreeRepositories.selection(choices: self.repositoryChoices, chosen: self.chosenRepositories(target)).selected
                self.chooseRepositories(WorktreeRepositories.toggled(choice.repositoryPath, on: on, selected: now, choices: self.repositoryChoices ?? []))
            }
            if let relative = choice.relativePath, relative != choice.name { item.detail = relative }
            items.append(item)
        }
        if status?.isRepo == false {
            items += [.separator, .label("Start from this branch where a repository has it")]
            var field = MenuItem("")
            field.kind = .note
            field.accessoryWidth = 240
            let projectId = target.projectId
            field.accessory = { [weak self] in
                let input = InputView(placeholder: "Each repository's default branch", text: WorktreeRepositoryChoiceStore.shared.baseBranch(projectId), size: .sm)
                input.setAccessibilityLabel("Base branch")
                input.onChange = { text in
                    WorktreeRepositoryChoiceStore.shared.setBaseBranch(text.trimmingCharacters(in: .whitespaces), for: projectId)
                    self?.render()
                }
                return input
            }
            items.append(field)
        }
        var all = MenuItem("Select all")
        all.runsInPlace = true
        all.isDisabled = selected.count == choices.count
        all.action = { [weak self] in self?.chooseRepositories(choices.map(\.repositoryPath)) }
        var none = MenuItem("Select none")
        none.runsInPlace = true
        none.isDisabled = chosen != nil && selected.isEmpty
        none.action = { [weak self] in self?.chooseRepositories([]) }
        return items + [.separator, all, none]
    }
    private var isBusy: Bool { running != nil }

    private var environmentOption: (label: String, machine: String)? {
        guard let target else { return nil }
        let envs = sidebar?.state.environments ?? SidebarEnvironments()
        return (envs.labels[target.environmentId] ?? target.environmentId, envs.machine(target.environmentId))
    }

    private var previousWorktree: BranchToolbarLogic.PreviousWorktree? {
        guard let target, target.isDraft, let snapshot = sidebar?.snapshot else { return nil }
        let threads = snapshot.threads.filter { $0.projectId == target.projectId }.map {
            BranchToolbarLogic.ThreadWorkspace(branch: $0.branch, worktreePath: $0.worktreePath,
                                               updatedAt: $0.updatedAt.epochMs.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                                               archived: $0.archivedAt != nil)
        }
        return BranchToolbarLogic.previousWorktree(threads, currentWorktreePath: target.worktreePath)
    }

    /// The environment row's trailing workspace icon, rebuilt only when the icon changes.
    private var trailingFolder: (IconDefinition, IconView)?

    private func folderIcon(_ target: Target) -> IconDefinition {
        if target.envMode == .worktree { return IconName.folderGit2.definition }
        return (target.worktreePath != nil ? IconName.folderGit : IconName.folder).definition
    }

    private var runOnChoices: Bool { panel.contextStrip.runOn.options.count > 1 || panel.contextStrip.runOn.offersAddToMachine }

    /// After each render (the card's Open in row follows the target).
    var onRender: (() -> Void)?

    private func render() {
        syncBranchMismatch()
        syncDefaultBranchDialog()
        panel.proactiveRepositoryIsGit = status?.isRepo
        panel.projectTracksFolders = projectTracksFolders
        defer { onRender?() }
        composer.draftIsGitRepo = target?.isDraft == true && offersModes
        composer.draftGitStatusPending = composer.draftIsGitRepo && status == nil
        composer.draftWorktreeRepositories = draftRepositoryLaunch
        guard let target else { renderCard(); renderDeviceRow(); return }
        if !target.isDraft {
            panel.contextStrip.showsGitControls = offersModes
            panel.showsContextStrip = offersModes || target.environmentId != sidebar?.state.environments.primaryId
            let runOn = panel.contextStrip.runOn
            runOn.options = [RunOnOption(environmentId: target.environmentId, label: environmentOption?.label ?? target.environmentId, machine: environmentOption?.machine ?? "")]
            runOn.selectedId = target.environmentId
            runOn.locked = true
            runOn.addTargets = []
            runOn.autoBalanceLabel = nil
            runOn.offersAutoBalance = false
        }
        let modeLocked = !target.isDraft
        let label = BranchToolbarLogic.workspaceLabel(mode: target.envMode, worktreePath: target.worktreePath, modeLocked: modeLocked)
        let env = environmentOption

        // The composer strip (drafts only): the machine shows when it can be picked or isn't this one.
        let strip = panel.contextStrip
        // Dither names the draft's machine in its chip over the composer, so the strip keeps to the checkout.
        let indicator = !(target.isDraft && ThemeRuntime.isDither(dark: panel.effectiveAppearance.isDark))
            && (runOnChoices || (env != nil && target.environmentId != environments.primaryId))
        let modern = !ThemeRuntime.isDither(dark: strip.effectiveAppearance.isDark)
        strip.showsEnvironment = indicator
        // From a 576pt composer the machine has its own control, so this one is the workspace alone (#27114).
        let split = strip.wideGit
        strip.runContext.glyphs = indicator && !split ? (modern ? [EnvironmentMachineIcon.definition(env?.machine ?? "server")] : [EnvironmentMachineIcon.definition(env?.machine ?? "server"), folderIcon(target)]) : [folderIcon(target)]
        strip.runContext.text = split ? label : strip.runOn.autoBalanceLabel ?? (indicator ? env?.label ?? "Run on" : label)
        strip.runContext.tooltipText = label
        strip.runContext.interactive = target.isDraft && composer.currentDraft != nil
        renderRepositories(target)
        renderLinks(target)
        renderCard()
        renderDeviceRow()
        panel.needsLayout = true
    }

    /// Redesign's machine row under the composer: the machine (the draft's pick or auto balance), Capy's short
    /// workspace mode in a repository, and whether the machine is connected.
    private func renderDeviceRow() {
        guard let target else { panel.showsDeviceRow = false; return }
        let runOn = panel.contextStrip.runOn, env = environmentOption
        let picked = target.isDraft ? runOn.selected : nil
        let workspace = !offersModes ? nil : target.envMode == .worktree || target.worktreePath != nil ? "Worktree" : "Local"
        // Composer context (T3's "Keep composer context visible in active threads") keeps the branch in a thread's row
        // too, as T3's kept strip shows its branch control (round-1 review X6, 2026-11-26).
        let branch = !target.isDraft && ClientSettingsStore.shared.current.bool("persistComposerContextStrip") ? resolvedBranch : nil
        let detail = [workspace, branch].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        panel.deviceRow.configure(machine: (target.isDraft ? runOn.autoBalanceLabel : nil) ?? picked?.label ?? env?.label ?? "Run on",
                                  kind: picked?.machine ?? env?.machine ?? "laptop", workspace: detail.isEmpty ? nil : detail,
                                  online: environments.state(target.environmentId)?.status == .connected)
        panel.showsDeviceRow = true
    }

    /// Redesign's header pill: whether it shows the git controls, and the totals.
    private func renderPill() {
        let pill = panel.header.pill
        // Thread details' Changes item shows and hides the totals, as it did the card's Changes row.
        pill.showsVersionControl = target != nil && !isScratchTarget
            && ThreadDetailsItems.visibility(ClientSettingsStore.shared.current)["changes"] != false
        pill.isRepo = isRepo
        let totals = GitActionsLogic.changesTotals(status).map { ($0.insertions, $0.deletions) } ?? (0, 0)
        if pill.totals.insertions != totals.0 || pill.totals.deletions != totals.1 {
            pill.totals.insertions = totals.0
            pill.totals.deletions = totals.1
            pill.changes.invalidateIntrinsicContentSize()
            pill.resized()
        }
    }

    /// A No project thread's folder is the shared scratch root: never offer git there (4928 ThreadDetailsPanel.tsx:104-112, #34788).
    private var isScratchTarget: Bool {
        guard let target, let sidebar, let project = sidebar.snapshot?.projects.first(where: { $0.id == target.projectId }) else { return false }
        return SidebarListBuilder.isScratch(project, state: sidebar.state)
    }

    /// The details card, while it is built.
    private func renderCard() {
        renderPill()
        renderGitActions()
        guard let card = panel.lazyDetailsCard.loaded else { return }
        guard let target else { card.showsVersionControl = false; return }
        card.offersGit = !isScratchTarget
        let label = BranchToolbarLogic.workspaceLabel(mode: target.envMode, worktreePath: target.worktreePath, modeLocked: !target.isDraft)
        let env = environmentOption
        let path = (target.envMode == .worktree && target.worktreePath == nil) ? label : target.cwd
        // 6316 splits the run context into a machine row and a workspace row (BranchToolbar.tsx:285-357, 857-880).
        // The machine row keeps the folder at its end only where the folder offers no workspace modes, and opens
        // only "Run on"; the workspace row opens the workspace choices.
        card.showsMachineRow = env != nil
        card.showsWorkspaceRow = offersModes
        card.runContext.icons = env.map { [EnvironmentMachineIcon.definition($0.machine)] } ?? []
        if env == nil || offersModes {
            card.runContext.trailing = nil
        } else if trailingFolder?.0 != folderIcon(target) || card.runContext.trailing !== trailingFolder?.1 {
            let view = IconView(definition: folderIcon(target), size: 16, color: Themed.color(\.contrastMutedForeground))
            trailingFolder = (folderIcon(target), view)
            card.runContext.trailing = view
        }
        card.runContext.text = env?.label ?? "Run on"
        card.runContext.kind = target.isDraft && !runOnItems().isEmpty ? .select : .locked
        card.runContext.tooltipText = env?.label
        card.workspace.icons = [folderIcon(target)]
        card.workspace.text = label
        card.workspace.kind = target.isDraft && offersModes ? .select : .locked
        card.workspace.tooltipText = path
        card.branch.text = branchLabel
        card.branch.isEnabled = refsLoaded && !branchActionPending
        card.showsVersionControl = true
        card.isRepo = isRepo
        let totals = GitActionsLogic.changesTotals(status).map { ($0.insertions, $0.deletions) } ?? (0, 0)
        card.totals.insertions = totals.0
        card.totals.deletions = totals.1
        card.changesBase = GitActionsLogic.changesBaseLabel(status)
    }

    private var quickAction: GitActionsLogic.QuickAction {
        GitActionsLogic.quickAction(status, busy: isBusy, isDefaultRef: status?.isDefaultRef ?? false, hasPrimaryRemote: status?.hasPrimaryRemote ?? false)
    }

    private var terminology: ChangeRequestTerminology { ChangeRequestTerminology.of(status?.sourceControlProvider) }

    /// `SourceControlIcon`: the host's glyph, GitHub's by default.
    private var providerIcon: IconName {
        switch status?.sourceControlProvider?.kind {
        case nil, "github": .brandGitHub
        case "gitlab": .brandGitLab
        case "forgejo": .brandForgejo
        default: .gitPullRequestArrow
        }
    }

    /// A host whose mark is artwork rather than an `IconName` (GitCafe's violet square), drawn in place of
    /// `providerIcon` (`sourceControlIcon`, sourceControlPresentation.tsx:18-28 at 6360).
    private var providerMark: IconDefinition? {
        status?.sourceControlProvider?.kind == "gitcafe" ? SourceControlMarks.mark("gitcafe") : nil
    }

    /// A menu row whose icon is the host's: GitCafe's mark goes in as a leading view, keeping the 16 pt slot.
    private func withProviderMark(_ item: MenuItem) -> MenuItem {
        guard item.icon == providerIcon, let mark = providerMark else { return item }
        var item = item
        item.icon = nil
        item.leading = { IconView(definition: mark, size: 16) }
        return item
    }

    /// `GitQuickActionIcon`.
    private func quickIcon(_ q: GitActionsLogic.QuickAction) -> IconName {
        switch q.kind {
        case .openPublish: return .cloudUpload
        case .runPull: return .cloudDownload
        case .runAction:
            if q.action == .commit { return .gitCommitHorizontal }
            if q.action == .push || q.action == .commitPush { return .cloudUpload }
            return providerIcon
        case .showHint:
            if q.label == "Commit" { return .gitCommitHorizontal }
            if q.label == "Push" { return .cloudUpload }
            return .info
        }
    }

    private func renderGitActions() {
        if let split = panel.lazyDetailsCard.loaded?.gitActions { renderGitActions(split) }
    }

    private func renderGitActions(_ split: DetailsSplitControl) {
        let key = statusKey ?? ""
        if let running {
            let status = GitActionsLogic.progressStatus(isPull: running.isPull, currentLabel: running.label)
            let output = running.isPull ? nil : running.output?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            split.primary.mode = .running(status: status, output: output)
            let started = running.isPull ? running.startedAt : running.hookStartedAt ?? running.startedAt
            split.elapsedText = GitActionsLogic.elapsed(Date().timeIntervalSince(started))
            split.primary.looksDisabled = false
            split.primary.isEnabled = false
            return
        }
        split.elapsedText = nil
        if let success, success.key == key {
            split.primary.mode = .success(title: success.title, description: success.description)
            split.primary.isEnabled = false
            split.primary.looksDisabled = false
            return
        }
        let q = quickAction
        split.primary.mode = .idle
        split.primary.icon = (quickIcon(q) == providerIcon ? providerMark : nil) ?? quickIcon(q).definition
        split.primary.text = q.label
        split.primary.isEnabled = true
        split.primary.looksDisabled = q.disabled
        split.primary.setTooltip(q.disabled ? q.hint ?? "This action is currently unavailable." : nil)
        // #31972 (GitActionsControl.tsx:1517-1536, 1652-1653, 1764 at 4928): an empty menu stays shut, and the
        // pointer coming onto the group asks for fresh status, since terminal edits and commits publish none.
        let status = self.status
        let hasRemote = status?.hasPrimaryRemote ?? false
        // ponytail: canWrite is true; CW reads no `source-control:write` scope yet. Pass the scope when read-only pairings land
        let usable = GitActionsLogic.hasUsableMenuContent(GitActionsLogic.menuItems(status, busy: isBusy, hasPrimaryRemote: hasRemote), canWrite: true,
                                                          canPublish: isRepo && status != nil && !hasRemote,
                                                          hasNotice: !GitActionsLogic.menuNotes(status).isEmpty)
        split.secondary.isEnabled = usable
        split.onPointerEnter = usable ? nil : { [weak self] in self?.refreshStatus() }
    }

    // MARK: Details card

    private func toggleDetails() {
        let open = !panel.detailsOpen
        panel.setDetailsOpen(open)
        // Only the inline card remembers its state; the popover always starts closed (rightPanelStore.ts:571-585).
        if panel.detailsInline { UserDefaults.standard.set(open, forKey: Self.detailsOpenKey) }
        if open { refreshStatus() }
    }

    // MARK: Run context menu

    /// `RunContextSelector`'s menu: "Run on" (with a choice of machines) and "Workspace": the checkout, a new
    /// worktree, and the previous worktree when there is one.
    /// In thread details the machine row lists the machines and the workspace row the workspaces (6316).
    private func openRunContextMenu(inPanel: Bool, workspaceRow: Bool = false) {
        guard let target, target.isDraft, composer.currentDraft != nil else { return }
        let anchor: NSView = !inPanel ? panel.contextStrip.runContext
            : workspaceRow ? panel.detailsCard.workspace : panel.detailsCard.runContext
        // The wide strip's workspace control lists the workspaces only (`BranchToolbarEnvModeSelector`).
        var items = (!inPanel && panel.contextStrip.wideGit) || workspaceRow ? [] : runOnItems()
        if !inPanel || workspaceRow {
            if !items.isEmpty { items.append(.separator) }
            items += workspaceItems(target)
        }
        let width: CGFloat = inPanel ? anchor.bounds.width : previousWorktree != nil ? 336 : 0
        let placement = inPanel ? PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .none)
            : PopupPlacement(side: .top, align: .start, sideOffset: 4, fallbackAxisSide: .none)
        let menu = MenuPopupView.show(items, from: anchor, placement: placement, minimumWidth: width)
        if !inPanel { returnFocusToComposer(menu?.hostPopup, from: anchor) }
    }

    /// "Run on" with a choice of machines; empty without one.
    private func runOnItems() -> [MenuItem] {
        let runOn = panel.contextStrip.runOn
        guard runOn.options.count > 1 || runOn.offersAddToMachine else { return [] }
        var items: [MenuItem] = [.label("Run on")]
        if let item = runOn.autoBalanceMenuItem() { items.append(item) }
        for option in runOn.options {
            var item = MenuItem.radio(option.label, checked: runOn.autoBalanceLabel == nil && option.environmentId == runOn.selectedId)
            item.glyph = EnvironmentMachineIcon.definition(option.machine)
            item.closesOnClick = true
            item.action = { [weak runOn] in if option.environmentId != runOn?.selectedId || runOn?.autoBalanceLabel != nil { runOn?.onChange?(option.environmentId) } }
            items.append(item)
        }
        if let add = runOn.addToMachineMenuItem() { items.append(add) }
        return items
    }

    /// The draft's "Workspace" choices: the checkout, a new worktree, and the previous worktree when there is one.
    private func workspaceItems(_ target: Target) -> [MenuItem] {
        var items: [MenuItem] = [.label("Workspace")]
        var local = MenuItem.radio(BranchToolbarLogic.currentWorkspaceLabel(target.worktreePath), checked: target.envMode == .local)
        local.glyph = (target.worktreePath != nil ? IconName.folderGit : IconName.folder).definition
        local.isDisabled = forceNewWorktree
        local.closesOnClick = true
        local.action = { [weak self] in self?.setEnvMode(.local) }
        items.append(local)
        var worktree = MenuItem.radio(BranchToolbarLogic.envModeLabel(.worktree), checked: target.envMode == .worktree)
        worktree.glyph = IconName.folderGit2.definition
        worktree.closesOnClick = true
        worktree.action = { [weak self] in self?.setEnvMode(.worktree) }
        items.append(worktree)
        if !forceNewWorktree, let previous = previousWorktree {
            var item = MenuItem.radio("Previous worktree", checked: false)
            item.glyph = IconName.history.definition
            item.subtitle = previous.branch
            item.closesOnClick = true
            item.action = { [weak self] in self?.usePreviousWorktree() }
            items.append(item)
        }
        return items
    }

    /// Redesign's machine row menu: everything the checkout and ref pills offered. The machine (a choice on an
    /// unlocked draft, else the one it runs on), the workspace (a choice on a draft, else where the thread runs) and
    /// the ref, which opens the branch picker from the row.
    private func openDeviceMenu() {
        guard let target else { return }
        let anchor = panel.deviceRow
        let draft = target.isDraft && composer.currentDraft != nil
        var items = draft ? runOnItems() : []
        if items.isEmpty, let env = environmentOption {
            var item = MenuItem.radio(panel.contextStrip.runOn.autoBalanceLabel ?? env.label, checked: true)
            item.glyph = EnvironmentMachineIcon.definition(env.machine)
            item.isDisabled = true
            items = [.label("Run on"), item]
        }
        if offersModes {
            items.append(.separator)
            if draft {
                items += workspaceItems(target)
            } else {
                var item = MenuItem.radio(BranchToolbarLogic.workspaceLabel(mode: target.envMode, worktreePath: target.worktreePath, modeLocked: true), checked: true)
                item.glyph = folderIcon(target)
                item.isDisabled = true
                items += [.label("Workspace"), item]
            }
        }
        if draft, offersRepositoryChoice(target) {
            let selection = WorktreeRepositories.selection(choices: repositoryChoices, chosen: chosenRepositories(target))
            var item = MenuItem(selection.label)
            item.glyph = IconName.folderGit.definition
            item.action = { [weak self] in DispatchQueue.main.async { self?.openRepositoriesMenu(from: anchor) } }
            items += [.separator, .label("Repositories"), item]
        }
        if isRepo {
            var ref = MenuItem(branchLabel, disabled: !refsLoaded || branchActionPending)
            ref.glyph = IconName.gitBranch.definition
            // The picker opens once the menu has closed, from the row.
            ref.action = { [weak self] in DispatchQueue.main.async { self?.openBranchPicker(inPanel: false, from: anchor) } }
            items += [.separator, .label("Branch"), ref]
            // The details card's branch row copied the name on a right click; Redesign has no card.
            if let name = resolvedBranch, !name.isEmpty {
                var copy = MenuItem("Copy branch name")
                copy.glyph = IconName.copy.definition
                copy.action = { [weak anchor] in
                    NSPasteboard.general.clearContents()
                    let copied = NSPasteboard.general.setString(name, forType: .string)
                    if let anchor, !copied { AnchoredCopyToast.show(from: anchor, success: false) } // 4928 #36527
                }
                items.append(copy)
            }
        }
        let menu = MenuPopupView.show(items, from: anchor, placement: PopupPlacement(side: anchor.opensDown ? .bottom : .top, align: .start, sideOffset: 4, fallbackAxisSide: .none),
                                      minimumWidth: previousWorktree != nil ? 336 : 240)
        anchor.isPopupOpen = menu != nil
        let previous = menu?.hostPopup?.onClose
        menu?.hostPopup?.onClose = { [weak anchor] in previous?(); anchor?.isPopupOpen = false }
        returnFocusToComposer(menu?.hostPopup, from: anchor)
    }

    /// The composer's strip menus hand focus back to the prompt when they close, as the composer's own
    /// controls do in T3 (`openControl`, ChatComposer.tsx:6449-6470); the trigger keeps none.
    private func returnFocusToComposer(_ popup: OpenPopup?, from anchor: NSView) {
        guard let popup else { return }
        let previous = popup.onClose
        popup.onClose = { [weak self, weak anchor] in
            previous?()
            if let anchor, anchor.window?.firstResponder === anchor { self?.composer.focusComposer() }
        }
    }

    /// `onEnvModeChange` for a draft (ChatView.tsx:10791-10822): a new worktree leaves any picked worktree.
    /// Start from origin follows the project's `newWorktreesStartFromOrigin` (`resolveNewDraftStartFromOrigin`).
    private func setEnvMode(_ mode: EnvMode) {
        guard !forceNewWorktree else { return }
        let fromOrigin = mode == .worktree && composer.newWorktreesStartFromOrigin
        composer.updateDraft { d in
            d.envMode = mode
            d.startFromOrigin = fromOrigin
            d.workspaceExplicit = true
            if mode == .worktree, d.worktreePath != nil { d.worktreePath = nil }
        }
        refresh()
        seedWorktreeBase()
        composer.focusComposer()
    }

    /// `onUsePreviousWorktree`: the draft points at the newest other worktree of the project.
    func usePreviousWorktree() {
        guard !forceNewWorktree else { return }
        guard let previous = previousWorktree else { return }
        composer.updateDraft { d in
            d.branch = previous.branch
            d.worktreePath = previous.worktreePath
            d.envMode = .worktree
        }
        refresh()
    }

    // MARK: Branch picker

    func openBranchPicker(inPanel: Bool, from row: NSView? = nil) {
        guard let target, refsLoaded, !branchActionPending, picker == nil else { return }
        let row = row ?? (inPanel || panel.deviceRow.isHidden ? nil : panel.deviceRow)
        let anchor: NSView = row ?? (inPanel ? panel.detailsCard.branch : panel.contextStrip.branch)
        let view = BranchPickerView()
        view.width = inPanel ? anchor.bounds.width : 320
        view.selectedValue = resolvedBranch
        view.startFromOrigin = isSelectingWorktreeBase ? target.startFromOrigin : nil
        view.onQuery = { [weak self] q in self?.pickerQuery(q) }
        view.onLoadMore = { [weak self] in self?.pickerLoadMore() }
        view.onStartFromOrigin = { [weak self] on in
            self?.composer.updateDraft { $0.startFromOrigin = on; $0.workspaceExplicit = true }
            self?.refresh()
        }
        view.onPick = { [weak self] value in self?.pick(value) }
        let placement = inPanel ? PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .none)
            : PopupPlacement(side: panel.deviceRow.opensDown && row != nil ? .bottom : .top, align: row != nil ? .start : .end, sideOffset: 4, fallbackAxisSide: .none)
        guard let popup = view.present(from: anchor, placement: placement) else { return }
        popup.onClose = { [weak self] in self?.picker = nil }
        if !inPanel { returnFocusToComposer(popup, from: anchor) }
        picker = (view, popup, "", [], inPanel)
        pickerQuery("")
        // T3 3814 BranchToolbarBranchSelector.tsx:511-513 rechecks the checkout on open.
        // No advertised localOnly capability: the existing full refresh also serves older servers.
        refreshStatus { [weak self, weak view] in
            guard let self, let view, let current = self.picker, current.view === view else { return }
            view.selectedValue = self.resolvedBranch
            self.pickerQuery(current.query)
        }
    }

    private func pickerQuery(_ query: String) {
        guard picker != nil else { return }
        picker?.query = query
        picker?.pages = []
        fetchPickerPage(cursor: nil)
    }

    private func pickerLoadMore() {
        guard let p = picker, let cursor = p.pages.last?.nextCursor else { return }
        fetchPickerPage(cursor: cursor)
    }

    /// One `vcs.listRefs` page. The server filters by substring, so it gets the sanitized query
    /// (BranchToolbarBranchSelector.tsx:255-265).
    private func fetchPickerPage(cursor: Int?) {
        guard let target, let shell, let p = picker else { return }
        pickerSeq += 1
        let seq = pickerSeq
        let query = BranchToolbarLogic.sanitizeNewRefName(p.query)
        p.view.statusText = cursor == nil ? (p.pages.isEmpty ? "Loading refs..." : nil) : "Loading more refs..."
        p.view.isLoadingRefs = cursor == nil && p.pages.isEmpty
        Task { [weak self] in
            let value = try? await shell.supervisor.request(VcsRPC.listRefs, payload: VcsRPC.listRefsInput(cwd: target.cwd, query: query, cursor: cursor))
            guard let self, self.pickerSeq == seq, self.picker != nil else { return }
            if let page = try? value?.decode(as: VcsListRefsResult.self) { self.picker?.pages.append(page) }
            self.renderPicker()
        }
    }

    private func renderPicker() {
        guard let p = picker, let target else { return }
        let refs = VcsListRefsResult.mergedRefs(p.pages.map(\.refs))
        let canCreate = !isSelectingWorktreeBase
        let items = BranchToolbarLogic.pickerItems(refs: refs, query: p.query, canCreate: canCreate)
        let byName = Dictionary(refs.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // "Checkout pull request" first, on a local draft (BranchToolbarBranchSelector.tsx:286-312, 638-656).
        // ponytail: the row is one line with the reference as its badge; T3 draws the provider icon and a second line
        var checkout: [BranchPickerView.Row] = []
        if target.isDraft, let reference = ChangeRequestURL.reference(p.query.trimmingCharacters(in: .whitespacesAndNewlines)) {
            checkout = [BranchPickerView.Row(value: Self.checkoutPrefix + reference, title: "Checkout pull request", badge: reference, middleTruncates: false)]
        }
        p.view.rows = checkout + items.map { value in
            if value.hasPrefix(BranchToolbarLogic.createRefPrefix) {
                let name = BranchToolbarLogic.sanitizeNewRefName(String(value.dropFirst(BranchToolbarLogic.createRefPrefix.count)))
                return BranchPickerView.Row(value: value, title: "Create new ref \"\(name)\"", middleTruncates: false)
            }
            return BranchPickerView.Row(value: value, title: value, badge: byName[value].flatMap { BranchToolbarLogic.refBadge($0, projectCwd: target.projectRoot) })
        }
        let last = p.pages.last
        p.view.isLoadingRefs = false
        p.view.hasNextPage = last?.nextCursor != nil
        p.view.statusText = BranchToolbarLogic.statusText(loading: false, loadingMore: false, hasNextPage: last?.nextCursor != nil,
                                                          shown: refs.count, total: last?.totalCount ?? 0)
    }

    private func pick(_ value: String) {
        guard let p = picker else { return }
        let refs = VcsListRefsResult.mergedRefs(p.pages.map(\.refs))
        let query = p.query.trimmingCharacters(in: .whitespacesAndNewlines)
        closePicker()
        // The checkout dialog keeps focus: the composer is not asked for it first (defcc4d77a).
        if value.hasPrefix(Self.checkoutPrefix) {
            openPullRequestDialog(String(value.dropFirst(Self.checkoutPrefix.count)))
            return
        }
        composer.focusComposer()
        if value.hasPrefix(BranchToolbarLogic.createRefPrefix) {
            createRef(query)
        } else if let ref = refs.first(where: { $0.name == value }) {
            selectBranch(ref)
        }
    }

    private func closePicker() {
        guard let p = picker, let window = panel.window else { picker = nil; return }
        PopupHost.host(for: window).close(p.popup, returnFocus: false)
        picker = nil
    }

    /// `selectBranch` (BranchToolbarBranchSelector.tsx:433-492).
    private func selectBranch(_ ref: VcsRef) {
        guard let target else { return }
        if isSelectingWorktreeBase {
            setThreadBranch(ref.name, worktreePath: nil, on: target, remoteBase: ref.isRemote == true)
            return
        }
        let selection = BranchToolbarLogic.selectionTarget(projectCwd: target.projectRoot, worktreePath: target.worktreePath, ref: ref)
        if selection.reuseExistingWorktree {
            setThreadBranch(ref.name, worktreePath: selection.nextWorktreePath, on: target)
            return
        }
        let name = ref.isRemote == true ? BranchToolbarLogic.localBranchName(fromRemote: ref.name, remoteName: ref.remoteName) : ref.name
        runBranchAction(optimistic: name) { shell in
            let value = try await shell.supervisor.request(VcsRPC.switchRef, payload: VcsRPC.switchRefInput(cwd: selection.checkoutCwd, refName: ref.name))
            let switched = ref.isRemote == true ? value.objectValue?["refName"]?.stringValue ?? name : name
            return (switched, selection.nextWorktreePath)
        } failure: { "Failed to switch ref." }
    }

    /// `createRef` (BranchToolbarBranchSelector.tsx:494-525): creates the ref and checks it out.
    private func createRef(_ raw: String) {
        guard let target else { return }
        let name = BranchToolbarLogic.sanitizeNewRefName(raw)
        guard !name.isEmpty else { return }
        runBranchAction(optimistic: name) { shell in
            let value = try await shell.supervisor.request(VcsRPC.createRef, payload: VcsRPC.createRefInput(cwd: target.cwd, refName: name))
            return (value.objectValue?["refName"]?.stringValue ?? name, target.worktreePath)
        } failure: { "Failed to create and switch ref." }
    }

    private func runBranchAction(optimistic name: String, _ body: @escaping (ShellSession) async throws -> (String, String?),
                                 failure title: @escaping () -> String) {
        guard let origin = target, let shell else { return }
        let workspace = composer.currentDraft.map(BranchToolbarLogic.DraftWorkspace.init)
        optimisticBranch = name
        branchActionPending = true
        render()
        Task { [weak self] in
            do {
                let (branch, worktree) = try await body(shell)
                guard let self else { return }
                self.optimisticBranch = nil
                self.branchActionPending = false
                self.setThreadBranch(branch, worktreePath: worktree, on: origin, draftWorkspace: workspace)
            } catch {
                guard let self else { return }
                self.optimisticBranch = nil
                self.branchActionPending = false
                let typed = (error as? RPCClientError)?.typedError
                self.toast(title(), typed.map(GitErrorText.branchAction) ?? Self.message(error), kind: .error)
            }
            self?.refreshStatus()
            self?.loadRefs()
            self?.render()
        }
    }

    /// `setThreadBranch`: a server thread gets `thread.metadata.update`; a draft stores the pick. `origin` is the
    /// target the operation started on, captured before any await, so a late result never lands on the thread
    /// or environment open now.
    // ponytail: T3 also stops a running session when the worktree changes; server threads with a worktree are locked here
    private func setThreadBranch(_ branch: String, worktreePath: String?, on origin: Target,
                                 draftWorkspace: BranchToolbarLogic.DraftWorkspace? = nil, remoteBase: Bool = false) {
        let draftId: String
        switch BranchToolbarLogic.resultTarget(startedThreadId: origin.threadId?.localId.rawValue, startedDraftId: origin.draftId) {
        case .thread(let threadId):
            guard let shell = environments.session(origin.environmentId), origin.branch != branch || origin.worktreePath != worktreePath else { return }
            var command: [String: JSONValue] = ["type": .string("thread.metadata.update"), "commandId": .string(ThreadCommands.newCommandId()),
                                                "threadId": .string(threadId), "branch": .string(branch)]
            command["worktreePath"] = worktreePath.map(JSONValue.string) ?? .null
            Task { _ = try? await shell.supervisor.request("orchestration.dispatchCommand", payload: .object(command)) }
            return
        case .none:
            return
        case .draft(let id):
            draftId = id
        }
        composer.updateDraft(id: draftId) { d in
            // A draft moved elsewhere while the checkout ran keeps its new workspace.
            if let draftWorkspace, BranchToolbarLogic.DraftWorkspace(d) != draftWorkspace { return }
            d.envMode = BranchToolbarLogic.envModeAfterBranchChange(nextWorktreePath: worktreePath, currentWorktreePath: origin.worktreePath, mode: origin.envMode)
            d.branch = branch
            d.worktreePath = worktreePath
            // `resolveEnvironmentSelectionAfterBranchChange` (6347 BranchToolbar.logic.ts, #52424): a remote base
            // resolves on any machine and keeps Auto balance; any other branch exists only here and pins the machine.
            d.environmentSelection = remoteBase ? d.environmentSelection ?? "auto" : "manual"
        }
        refresh()
    }

    // MARK: Git actions

    /// "Initialize Git" in flight, for Redesign's menu row.
    private var initializing = false
    /// The open thread's project tracks folders (`project.trackedFolders`).
    private var projectTracksFolders: Bool {
        guard let id = target?.threadId, let snapshot = sidebar?.snapshot, let thread = snapshot.threads.first(where: { $0.id == id }) else { return false }
        return !(snapshot.projects.first { $0.id == thread.projectId }?.trackedFolders ?? []).isEmpty
    }

    /// Redesign's section: the quick action first (or its progress), then the split button's menu without it; outside a
    /// repository, "Initialize Git".
    private func actionsMenuItems() -> [MenuItem] {
        guard target != nil else { return [] }
        guard isRepo else {
            // A plain folder that tracks repositories is not asked to become one (ThreadDetailsPanel.tsx:195-199).
            if panel.lazyDetailsCard.loaded?.tracksFolders == true || projectTracksFolders { return [] }
            return [.label("Git"), MenuItem(initializing ? "Initializing..." : "Initialize Git", icon: .gitBranchPlus, disabled: initializing) { [weak self] in self?.initializeGit() }]
        }
        refreshStatus()
        var first: MenuItem
        if let running {
            first = MenuItem(GitActionsLogic.progressStatus(isPull: running.isPull, currentLabel: running.label), icon: .loaderCircle, disabled: true)
        } else {
            let q = quickAction
            first = withProviderMark(MenuItem(q.label, icon: quickIcon(q)) { [weak self] in self?.runQuickAction() })
            first.tooltip = q.disabled ? q.hint ?? "This action is currently unavailable." : nil
        }
        let rest = gitMenuItems().filter { $0.title != first.title }
        return [.label("Git"), first] + rest
    }

    private func openGitMenu(from split: DetailsSplitControl) {
        refreshStatus()
        let items = gitMenuItems()
        guard !items.isEmpty else { return }
        // `anchor: panelAnchorRef`, `w-(--anchor-width)`: the whole split group.
        MenuPopupView.show(items, from: split.secondary, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none),
                           minimumWidth: split.bounds.width, anchorRect: split.convert(split.bounds, to: split.secondary))
    }

    private func gitMenuItems() -> [MenuItem] {
        let status = self.status
        let hasRemote = status?.hasPrimaryRemote ?? false
        var items: [MenuItem] = GitActionsLogic.menuItems(status, busy: isBusy, hasPrimaryRemote: hasRemote).map { m in
            let icon: IconName = m.id == .commit ? .gitCommitHorizontal : m.id == .push ? .cloudUpload : providerIcon
            var item = MenuItem(m.label, icon: icon, disabled: m.disabled)
            item.tooltip = GitActionsLogic.disabledReason(m, status: status, busy: isBusy, hasPrimaryRemote: hasRemote)
            item.action = { [weak self] in self?.menuAction(m) }
            return self.withProviderMark(item)
        }
        if isRepo, status != nil, !hasRemote {
            var publish = MenuItem("Publish repository...", icon: .cloudUpload, disabled: isBusy)
            publish.action = { [weak self] in self?.openPublish() }
            items.append(publish)
        }
        items += GitActionsLogic.menuNotes(status).map { MenuItem.note($0) }
        return items
    }

    /// `openDialogForMenuItem`: commit opens the dialog, push and create PR run at once.
    private func menuAction(_ item: GitActionsLogic.MenuItem) {
        guard !item.disabled else { return }
        if item.id == .commit { openCommitDialog() } else { runAction(item.action) }
    }

    /// `runQuickAction` (GitActionsControl.tsx:1514-1588).
    private func runQuickAction() {
        let q = quickAction
        if q.disabled {
            toast(q.label, q.hint, kind: .info)
            return
        }
        switch q.kind {
        case .openPublish: openPublish()
        case .runPull: pull()
        case .showHint: toast(q.label, q.hint, kind: .info)
        case .runAction: if let action = q.action { runAction(action) }
        }
    }

    private func openCommitDialog() {
        guard let window = panel.window, modal == nil else { return }
        let commit = CommitDialog(branch: status?.refName, isDefaultRef: status?.isDefaultRef ?? false,
                                  files: status?.workingTree.files, canChangeBranch: true, canWrite: true)
        // T3 keeps the exclusions across a submit until a commit is created, and drops them on cancel or a
        // branch change (GitActionsControl.tsx:1152-1164, 1353-1356, 1860-1866).
        if let kept = keptExclusions, kept.branch == status?.refName {
            commit.restoreExcluded(kept.paths)
        } else {
            keptExclusions = nil
        }
        commitSubmitted = false
        let host = present(commit.dialog, in: window)
        commitDialog = commit
        host.onDismiss = { [weak self] in
            guard let self else { return }
            self.modal = nil
            self.commitDialog = nil
            if !self.commitSubmitted { self.keptExclusions = nil }
        }
        commit.bind(to: host) { [weak self, weak commit] message, filePaths, featureBranch in
            guard let self else { return }
            self.commitSubmitted = true
            self.keptExclusions = (self.status?.refName, commit?.selection.excluded ?? [])
            self.runAction(.commit, commitMessage: message, featureBranch: featureBranch, filePaths: filePaths, skipDefaultPrompt: featureBranch)
        }
        // `openChangedFileInEditor` (GitActionsControl.tsx:1492-1516, 771fd93fc5): paths are relative to the
        // repository root, which differs from the project folder when the project is a subfolder. The file opens
        // in the preferred editor on the repository's machine, never through this Mac's default opener, which
        // would open a same-named local path and could launch an app.
        // ponytail: older servers send no root and get the project folder as before; T3 refuses then, match it when pre-3473 servers drop out
        let root = status?.workingTree.rootPath
        commit.onOpenFile = { [weak self] path in
            guard let self else { return }
            guard let env = self.target?.environmentId, let base = root ?? self.target?.cwd else {
                self.toast("Editor opening is unavailable.", nil, kind: .error)
                return
            }
            let file = FileLinks.resolveAgainst(path, cwd: base)
            let defaults = UserDefaults.standard
            guard let editor = OpenInEditors.preferred(available: self.composer.config(env)?.availableEditors ?? [],
                                                       last: defaults.string(forKey: OpenInEditors.lastEditorKey)) else {
                self.toast("Unable to open file", "No available editor can open \(file) in environment \(env).", kind: .error)
                return
            }
            defaults.set(editor, forKey: OpenInEditors.lastEditorKey)
            Task { [weak self] in
                do {
                    _ = try await self?.environments.request(env, "shell.openInEditor", OpenInEditors.launchInput(cwd: file, editor: editor))
                } catch {
                    self?.toast("Unable to open file", (error as? RPCClientError)?.typedError?.fields["message"]?.stringValue ?? "An error occurred.", kind: .error)
                }
            }
        }
        window.makeFirstResponder(commit.message)
    }

    /// `runGitActionWithToast` (GitActionsControl.tsx:1322-1460): confirms on the default ref first, then streams
    /// `git.runStackedAction` and shows its progress in the split button.
    private func runAction(_ action: GitStackedAction, commitMessage: String? = nil, featureBranch: Bool = false,
                           filePaths: [String]? = nil, skipDefaultPrompt: Bool = false, expectedBranch: String? = nil) {
        guard let target, let shell, running == nil else { return }
        let isDefault = featureBranch ? false : status?.isDefaultRef ?? false
        if !skipDefaultPrompt, GitActionsLogic.requiresDefaultBranchConfirmation(action, isDefaultRef: isDefault), let branch = status?.refName {
            confirmDefaultBranch(action, branch: branch, commitMessage: commitMessage, filePaths: filePaths)
            return
        }
        success = nil
        running = Running(isPull: false)
        startTicking()
        render()
        let payload = VcsRPC.runStackedActionInput(
            actionId: UUID().uuidString.lowercased(), cwd: target.cwd, action: action, commitMessage: commitMessage,
            featureBranch: featureBranch, expectedBranch: expectedBranch, filePaths: filePaths, threadId: target.threadId?.localId.rawValue,
            projectId: target.isDraft ? EnvironmentScope.localId(of: target.projectId.rawValue) : nil)
        let key = statusKey
        Task { [weak self] in
            var outcome: Result<GitRunStackedActionResult, Error> = .failure(GitActionError("The action ended without a result."))
            do {
                guard let (connection, _) = await shell.supervisor.waitForConnection(after: 0) else { throw CancellationError() }
                for try await value in await connection.stream(VcsRPC.runStackedAction, payload: payload) {
                    guard let event = GitActionProgressEvent(json: value) else { continue }
                    await MainActor.run { self?.progress(event) }
                    if case .finished(let result) = event { outcome = .success(result) }
                    if case .failed(let message) = event { outcome = .failure(GitActionError(message)) }
                }
            } catch {
                // A finished action's result stands even if the connection drops before the closing reply (3c2bd92901).
                if case .failure = outcome { outcome = .failure(error) }
            }
            guard let self else { return }
            self.running = nil
            self.stopTicking()
            switch outcome {
            case .success(let result):
                if result.commit?.status == "created" {
                    self.keptExclusions = nil
                } else if let branch = GitActionsLogic.createdBranch(result), self.keptExclusions != nil {
                    // A new feature branch with no commit keeps the selection (GitActionsControl.tsx:1161).
                    self.keptExclusions?.branch = branch
                }
                if let branch = GitActionsLogic.createdBranch(result) { self.setThreadBranch(branch, worktreePath: target.worktreePath, on: target) }
                let success = GitActionsLogic.inlineSuccess(result, terminology: self.terminology)
                self.showSuccess(success.title, success.description, key: key)
            case .failure(let error):
                self.toast("Action failed", Self.reason(error), kind: .error)
            }
            self.refreshStatus()
            self.render()
        }
    }

    private func progress(_ event: GitActionProgressEvent) {
        guard var r = running else { return }
        switch event {
        case .started: r.startedAt = Date(); r.hookStartedAt = nil; r.output = nil
        case .phaseStarted(let label): r.label = label; r.phaseLabel = label; r.startedAt = Date(); r.hookStartedAt = nil; r.output = nil
        case .hookStarted(let name): r.label = "Running \(name)..."; r.hookStartedAt = Date(); r.output = nil
        case .hookOutput(let text): r.output = text
        case .hookFinished: r.label = r.phaseLabel; r.hookStartedAt = nil; r.output = nil
        case .finished, .failed: break
        }
        running = r
        render()
    }

    private var defaultBranchDialog: (dialog: DefaultBranchDialog, branch: String, action: GitStackedAction)?

    /// The feature branch option follows the live status while the dialog is open. Until the
    /// status loads it stays on, and the server rejects a stale request (GitActionsControl.tsx:1159-1167).
    private func syncDefaultBranchDialog() {
        guard let pending = defaultBranchDialog else { return }
        guard modal?.panel === pending.dialog.dialog else { defaultBranchDialog = nil; return }
        pending.dialog.setFeatureBranchUnavailable(GitActionsLogic.featureBranchUnavailableReason(
            branchName: pending.branch, hasWorkingTreeChanges: status?.hasWorkingTreeChanges ?? true, action: pending.action))
    }

    /// The default-branch dialog: continue here, or run it on a new feature branch.
    private func confirmDefaultBranch(_ action: GitStackedAction, branch: String, commitMessage: String?, filePaths: [String]?) {
        guard let window = panel.window, modal == nil else { return }
        let copy = GitActionsLogic.defaultBranchDialogCopy(action: action, branchName: branch,
                                                           includesCommit: GitActionsLogic.includesCommit(action, status: status, featureBranch: false),
                                                           terminology: terminology)
        let d = DefaultBranchDialog(copy: copy, canWrite: true, canChangeBranch: true)
        let host = present(d.dialog, in: window)
        defaultBranchDialog = (d, branch, action)
        syncDefaultBranchDialog()
        d.abort.action = { [weak host] in host?.close() }
        d.proceed.action = { [weak self, weak host] in
            host?.close()
            self?.runAction(action, commitMessage: commitMessage, filePaths: filePaths, skipDefaultPrompt: true, expectedBranch: branch)
        }
        d.featureBranch.action = { [weak self, weak host] in
            host?.close()
            self?.runAction(action, commitMessage: commitMessage, featureBranch: true, filePaths: filePaths, skipDefaultPrompt: true)
        }
    }

    /// `vcs.pull` (fast-forward only).
    private func pull() {
        guard let target, let shell, running == nil else { return }
        success = nil
        running = Running(isPull: true)
        startTicking()
        render()
        let key = statusKey
        Task { [weak self] in
            do {
                let value = try await shell.supervisor.request(VcsRPC.pull, payload: VcsRPC.cwd(target.cwd))
                let result = try value.decode(as: VcsPullResult.self)
                let copy = GitActionsLogic.pullSuccess(result)
                self?.running = nil
                self?.showSuccess(copy.title, copy.description, key: key)
            } catch {
                self?.running = nil
                self?.toast("Pull failed", Self.reason(error), kind: .error)
            }
            self?.stopTicking()
            self?.refreshStatus()
            self?.render()
        }
    }

    /// "Initialize Git" (`vcs.init`).
    private func initializeGit() {
        guard let target, let shell else { return }
        panel.lazyDetailsCard.loaded?.initGit.text = "Initializing..."
        panel.lazyDetailsCard.loaded?.initGit.isEnabled = false
        initializing = true
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request(VcsRPC.initRepo, payload: VcsRPC.cwd(target.cwd))
            } catch {
                self?.toast("Git initialization failed", Self.message(error), kind: .error)
            }
            self?.panel.lazyDetailsCard.loaded?.initGit.text = "Initialize Git"
            self?.panel.lazyDetailsCard.loaded?.initGit.isEnabled = true
            self?.initializing = false
            self?.refreshStatus()
        }
    }

    /// The inline result in the split button for 10 s (`GIT_ACTION_SUCCESS_VISIBLE_MS`).
    private func showSuccess(_ title: String, _ description: String?, key: String?) {
        successWork?.cancel()
        success = (title, description, key ?? "")
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.success = nil; self?.render() } }
        successWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + GitActionsLogic.successVisibleSeconds, execute: work)
        render()
    }

    private func startTicking() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.renderGitActions() } }
        tick?.tolerance = 0.2
    }

    private func stopTicking() {
        tick?.invalidate()
        tick = nil
    }

    // MARK: Publish

    private func openPublish() {
        guard let window = panel.window, modal == nil, let target, let shell else { return }
        Task { [weak self] in
            let value = try? await shell.supervisor.request(VcsRPC.discoverSourceControl)
            guard let self, self.modal == nil else { return }
            let wizard = PublishRepositoryDialog(discovered: value.map(SourceControlProviderDiscovery.list) ?? [], canWrite: true)
            let host = self.present(wizard.dialog, in: window)
            wizard.onClose = { [weak host] in host?.close() }
            // "Setup Required" closes the wizard and opens Settings > Source Control (`openSourceControlSettings`,
            // GitActionsControl.tsx:712-715).
            wizard.onOpenSettings = { [weak host, weak self] in host?.close(); self?.openSourceControlSettings?() }
            wizard.onOpenURL = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
            wizard.onPublish = { [weak self, weak wizard] provider, repository, visibility, remote, proto in
                let payload = VcsRPC.publishInput(cwd: target.cwd, provider: provider, repository: repository, visibility: visibility,
                                                  remoteName: remote, protocol: proto)
                Task {
                    do {
                        let result = try await shell.supervisor.request(VcsRPC.publishRepository, payload: payload)
                        wizard?.finish(try result.decode(as: SourceControlPublishResult.self))
                    } catch {
                        wizard?.fail(Self.message(error))
                    }
                    self?.refreshStatus()
                }
            }
        }
    }

    // MARK: Shortcuts

    /// `composer.branch`, `composer.workspace` and `composer.previousWorktree` act on the draft's strip
    /// (ChatView.tsx:8180-8222).
    func registerShortcuts(_ shortcuts: Shortcuts) {
        shortcuts.on("composer.branch") { [weak self] call in
            guard let self, self.stripShowsGit else { return false }
            if !call.isRepeat { self.openBranchPicker(inPanel: false) }
            return true
        }
        shortcuts.on("composer.workspace") { [weak self] call in
            guard let self, self.stripShowsGit else { return false }
            if !call.isRepeat { if self.panel.deviceRow.isHidden { self.openRunContextMenu(inPanel: false) } else { self.openDeviceMenu() } }
            return true
        }
        // `threadPanel.toggle` (ChatView.tsx:8144-8149 in 2994): the header's details toggle.
        shortcuts.on("threadPanel.toggle") { [weak self] _ in
            guard let self, self.panel.window != nil, !self.panel.header.toggles[0].isHidden else { return false }
            // Redesign: the actions menu in the tab band.
            if ThemeRuntime.isDither(dark: self.panel.effectiveAppearance.isDark) { self.panel.showDitherActions() } else { self.toggleDetails() }
            return true
        }
        shortcuts.on("composer.previousWorktree") { [weak self] call in
            guard let self, self.stripShowsGit, self.previousWorktree != nil else { return false }
            if !call.isRepeat { self.usePreviousWorktree(); self.composer.focusComposer() }
            return true
        }
    }

    private var stripShowsGit: Bool {
        panel.window != nil && (!panel.contextStrip.isHidden || !panel.deviceRow.isHidden) && panel.contextStrip.showsGitControls
    }

    // MARK: Checkout pull request (PullRequestThreadDialog.tsx)

    /// `openPullRequestDialog`: only on a local draft (`canCheckoutPullRequestIntoThread`, ChatView.tsx:2209).
    // ponytail: the source-control write and orchestration operate scopes are assumed granted; read them
    // from the session's scopes once the client tracks them
    func openPullRequestDialog(_ reference: String?) {
        guard modal == nil, let target, target.isDraft, let window = panel.window else { return }
        let dialog = PullRequestThreadDialog(initialReference: reference, provider: status?.sourceControlProvider)
        let host = present(dialog.dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil; self?.checkoutDialog = nil; self?.resolveTask?.cancel() }
        checkoutDialog = dialog
        dialog.cancel.action = { [weak host] in host?.close() }
        dialog.onReference = { [weak self] ref in self?.resolveCheckout(ref, debounce: true) }
        dialog.onConfirm = { [weak self, weak dialog, weak host] mode, ref in
            guard let self, let dialog else { return }
            self.prepareCheckout(dialog, mode: mode, reference: ref) { host?.close() }
        }
        resolveCheckout(dialog.reference, debounce: false)
        DispatchQueue.main.async { window.makeFirstResponder(dialog.input) }
    }

    /// `usePullRequestResolution`: `git.resolvePullRequest` 450 ms after typing stops.
    private func resolveCheckout(_ reference: String?, debounce: Bool) {
        resolveTask?.cancel()
        guard let reference, let target, let shell, let dialog = checkoutDialog else { checkoutDialog?.resolving = false; return }
        dialog.resolving = true
        resolveTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(450)) }
            guard !Task.isCancelled else { return }
            do {
                let value = try await shell.supervisor.request("git.resolvePullRequest", payload: PullRequestPayloads.resolvePullRequest(cwd: target.projectRoot, reference: reference))
                let result = try value.decode(as: GitResolvePullRequestResult.self)
                guard !Task.isCancelled, let dialog = self?.checkoutDialog, dialog.reference == reference else { return }
                dialog.resolving = false
                dialog.resolved = result.pullRequest
            } catch {
                guard !Task.isCancelled, let dialog = self?.checkoutDialog, dialog.reference == reference else { return }
                dialog.resolving = false
                dialog.resolveError = Self.message(error)
            }
        }
    }

    /// `git.preparePullRequestThread`, then the draft takes the branch and worktree (`handlePreparedPullRequestThread`).
    private func prepareCheckout(_ dialog: PullRequestThreadDialog, mode: String, reference: String, done: @escaping () -> Void) {
        guard let target, let shell, let draft = composer.currentDraft,
              let payload = PullRequestPayloads.preparePullRequestThread(cwd: target.projectRoot, reference: reference, mode: mode,
                                                                          threadId: EnvironmentScope.localId(of: draft.threadId)) else { return }
        dialog.preparing = mode
        let term = terminology.singular
        let workspace = BranchToolbarLogic.DraftWorkspace(draft)
        Task { [weak self] in
            do {
                let value = try await shell.supervisor.request("git.preparePullRequestThread", payload: payload)
                let result = try value.decode(as: GitPreparePullRequestThreadResult.self)
                guard let self else { return }
                dialog.preparing = nil
                // The dialog can close mid-request and another draft open; this result belongs to `draft` only.
                self.composer.updateDraft(id: draft.draftId) { d in
                    guard BranchToolbarLogic.DraftWorkspace(d) == workspace else { return }
                    d.branch = result.branch
                    d.worktreePath = result.worktreePath
                    d.envMode = result.worktreePath == nil ? .local : .worktree
                    // The first send links it (usePullRequestDraftThread.ts at 6360, `checkoutPullRequest`).
                    d.checkoutPullRequest = .init(url: result.pullRequest.url, branch: result.branch)
                }
                self.refresh()
                done()
                // A checkout the server couldn't confirm at the head warns (PullRequestThreadDialog.tsx:176-178,
                // pullRequestCheckoutToast.ts:1-6).
                if !result.isOnPullRequestHead {
                    self.toast("Checked out, but not confirmed on the latest commit",
                               "This checkout could not be confirmed at the \(term)'s latest commit, so its code may differ. Local commits or uncommitted work keep a checkout where it is.",
                               kind: .warning)
                }
            } catch {
                dialog.preparing = nil
                dialog.failPrepare(Self.message(error), reference: reference)
            }
        }
    }

    // MARK: Branch change notice

    /// Dismissed mismatch keys, for the app session (`sessionDismissedBranchMismatchKeys`, ChatView.logic.ts:954-964).
    private static var dismissedMismatchKeys: Set<String> = []
    /// `revealedBranchMismatchKey` (ChatView.tsx:7274-7303): once shown, the notice stays while the mismatch does.
    private var revealedMismatchKey: String?
    private var restoringBranch = false

    /// `localCheckoutBranchMismatch` (ChatView.tsx:6960-6971): server threads only.
    private var branchMismatch: BranchToolbarLogic.BranchMismatch? {
        guard let target, target.threadId != nil else { return nil }
        return BranchToolbarLogic.localCheckoutBranchMismatch(mode: target.envMode, worktreePath: target.worktreePath,
                                                              threadBranch: target.branch, currentGitBranch: status?.refName)
    }

    /// The notice (ChatView.tsx:7784-7837): shown once the composer holds a message, until the
    /// mismatch changes, resolves or is dismissed. Runs on every git render and composer refresh.
    func syncBranchMismatch() {
        let mismatch = branchMismatch
        let key = mismatch.flatMap { m in target?.threadId.map { m.key(threadId: $0.rawValue) } }
        let show = BranchToolbarLogic.showsBranchMismatchBanner(
            hasMismatch: key != nil, dismissed: key.map { Self.dismissedMismatchKeys.contains($0) } ?? false,
            composerHasContent: composer.hasUserContent, wasShown: revealedMismatchKey != nil && revealedMismatchKey == key)
        if show { revealedMismatchKey = key } else if revealedMismatchKey != key { revealedMismatchKey = nil }
        guard show, let mismatch, let key else {
            panel.branchMismatchKey = nil
            return
        }
        // ponytail: no `source-control:write` scope check (T3 disables Restore without it); add it with read-only pairings
        panel.branchBanner.apply(.init(variant: .neutral, icon: .gitBranch, title: mismatch.threadBranch,
                                       actions: [restoringBranch ? "Restoring..." : "Restore branch"],
                                       dismissLabel: "Dismiss branch change notice",
                                       titlePrefix: "Branch changed from", titleCode: true, titleTooltip: mismatch.tooltip))
        panel.branchBanner.disabledActions = restoringBranch ? [0] : []
        panel.branchBanner.onAction = { [weak self] index in
            guard let self else { return }
            if index == nil {
                Self.dismissedMismatchKeys.insert(key)
                syncBranchMismatch()
            } else {
                restoreThreadBranch()
            }
        }
        panel.branchMismatchKey = key
    }

    /// `handleRestoreThreadBranch` (ChatView.tsx:7727-7741): uncommitted changes ask first.
    private func restoreThreadBranch() {
        guard !restoringBranch, let mismatch = branchMismatch else { return }
        guard status?.hasWorkingTreeChanges == true else { switchCheckoutToThread(); return }
        guard let window = panel.window else { return }
        // ponytail: the branch in the title is plain text; T3 sets it in `<code>`. Add an attributed dialog title if it shows
        let dialog = DialogView(kind: .alertDialog, title: "Switch to \(mismatch.threadBranch)?",
                                message: "You have uncommitted changes. They'll carry over to the other branch, or block the switch if they conflict.")
        let cancel = ButtonView("Cancel", variant: .outline)
        let confirm = ButtonView("Switch branch")
        dialog.footerButtons = [cancel, confirm]
        let host = present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        confirm.action = { [weak self, weak host] in
            host?.close()
            self?.switchCheckoutToThread()
        }
    }

    /// `handleSwitchCheckoutToThread` (ChatView.tsx:7304-7376): `vcs.switchRef` in the project checkout to the
    /// thread's branch, then `thread.metadata.update` only when git landed on another name.
    private func switchCheckoutToThread() {
        guard !restoringBranch, let target, let threadId = target.threadId, let mismatch = branchMismatch, let shell else { return }
        restoringBranch = true
        syncBranchMismatch()
        Task { [weak self] in
            let next: String
            do {
                let value = try await shell.supervisor.request(VcsRPC.switchRef, payload: VcsRPC.switchRefInput(cwd: target.projectRoot, refName: mismatch.threadBranch))
                next = value.objectValue?["refName"]?.stringValue ?? mismatch.threadBranch
            } catch {
                guard let self else { return }
                restoringBranch = false
                toast("Failed to switch checkout", Self.message(error), kind: .error)
                syncBranchMismatch()
                return
            }
            if next != target.branch {
                do {
                    _ = try await shell.supervisor.request("orchestration.dispatchCommand", payload: .object([
                        "type": .string("thread.metadata.update"), "commandId": .string(ThreadCommands.newCommandId()),
                        "threadId": .string(threadId.localId.rawValue), "branch": .string(next), "worktreePath": .null]))
                } catch {
                    guard let self else { return }
                    restoringBranch = false
                    toast("Checkout switched, but the thread could not be updated", Self.message(error), kind: .error)
                    refreshStatus()
                    syncBranchMismatch()
                    return
                }
            }
            guard let self else { return }
            refreshStatus()
            restoringBranch = false
            syncBranchMismatch()
            composer.focusComposer()
        }
    }

    // MARK: Helpers

    private func present(_ dialog: DialogView, in window: NSWindow) -> ModalHost {
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in self?.modal = nil }
        modal = host
        return host
    }

    private func toast(_ title: String, _ message: String?, kind: ToastQueue.Kind) {
        panel.toasts.show(ToastView(title: title, message: message, kind: kind))
    }

    nonisolated static func message(_ error: Error) -> String {
        if let e = error as? GitActionError { return e.message }
        if let e = error as? RPCClientError, let typed = e.typedError { return GitErrorText.message(typed) }
        if let e = error as? RPCClientError { return e.description }
        return "An error occurred."
    }

    /// A git action's toast: a `GitCommandError` reads as its detail and reason, without the internal
    /// operation and folder (`gitCommandErrorDetail`, client-runtime/src/errors/git.ts at 6316, #56148).
    nonisolated static func reason(_ error: Error) -> String {
        if let typed = (error as? RPCClientError)?.typedError { return GitErrorText.branchAction(typed) }
        return message(error)
    }

    struct GitActionError: Error { let message: String; init(_ m: String) { message = m } }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
