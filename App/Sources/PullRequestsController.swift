import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// What each environment says it can do with pull requests (`ExecutionEnvironmentCapabilities`):
/// `pullRequests`, `pullRequestChecks`, `threadPullRequests`, `threadPullRequestLinking`,
/// `threadPullRequestWatch`. Read once per session from the descriptor.
@MainActor
final class PullRequestCapabilities {
    private var descriptors: [String: EnvironmentDescriptor] = [:]
    private var pending: Set<String> = []
    private let environments: Environments
    var onChange: (() -> Void)?

    init(environments: Environments) { self.environments = environments }

    func has(_ environmentId: String?, _ name: String) -> Bool {
        guard let environmentId else { return false }
        guard let d = descriptors[environmentId] else { load(environmentId); return false }
        return d.capability(name)
    }

    func known(_ environmentId: String) -> Bool { descriptors[environmentId] != nil }

    func load(_ environmentId: String) {
        guard !pending.contains(environmentId), let http = environments.session(environmentId)?.http else { return }
        pending.insert(environmentId)
        Task { [weak self] in
            let d = try? await http.descriptor()
            guard let self else { return }
            self.pending.remove(environmentId)
            if let d { self.descriptors[environmentId] = d; self.onChange?() }
        }
    }

    func forget(_ environmentId: String) { descriptors[environmentId] = nil }
}

/// One pull request surface's reads and writes (PullRequestDetailPanel.tsx): `pullRequests.detail`,
/// then `pullRequests.activity`; the Code tab's `POST /api/pull-requests/diff` and
/// `pullRequests.filesViewed`; the actions, comments and reviews. Drives a `PullRequestDetailView`.
@MainActor
final class PullRequestDetailBinding {
    let surface: LazyView<PullRequestDetailView>
    var view: PullRequestDetailView { surface.view }
    let environments: Environments
    private let capabilities: PullRequestCapabilities
    var toast: (String, String?, ToastQueue.Kind) -> Void = { _, _, _ in }
    /// Check out and the tasks that need a new thread.
    weak var checkouts: PullRequestCheckoutHandoffs? {
        didSet {
            checkouts?.observe(self) { [weak self] in
                guard let self, let view = self.surface.loaded else { return }
                view.handoffRunning = self.checkouts?.running
            }
        }
    }
    /// The thread picker while it shows (`standAlone`).
    var pickerHost: ModalHost?
    /// Where the pull request's links go. A thread's panel follows "Open links in" (#39856, #39926, #42914).
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The state the surface's tab glyph wears, by surface id.
    var onStatus: ((String, PullRequestStateTone) -> Void)?
    /// A write landed; the list or the thread's status behind it may have moved.
    var onActed: ((String) -> Void)?
    /// A detail read arrived, with its environment: the page's rows take its merge verdict.
    var onDetail: ((String, PullRequestDetail) -> Void)?
    private(set) var environmentId: String?
    private(set) var target: PullRequestSurfaceTarget?
    private(set) var detail: PullRequestDetail?
    private var generation = 0
    /// Counts each pull request the surface shows, for `stillShows`.
    private var showing = 0
    private var commit: String?
    private var patchKey: String?
    private var viewedStates: [String: String]?
    private var overlay: [String: Bool] = [:]
    private var pendingViewed: Set<String> = []
    /// The Code tab's slices (`sliceState`): patches in order and the cursor of the next one.
    private var slices: [String] = []
    // Withheld files (#37007, 4928 PullRequestCodeTab.tsx): the host's stats, whether it reads one file with `path`,
    // and each file read so far.
    private var omittedStats: [String: (additions: Int, deletions: Int)] = [:]
    private var withheldReadable = false
    private var withheldLoaded: [String: String] = [:]
    private var withheldStatus: [String: PullRequestWithheldFileNotice.Status] = [:]
    private var sliceCursor: String?
    private var sliceLoading = false
    private var sliceError: String?
    /// The native stack read (`usePullRequestStack`).
    private var stackGeneration = 0
    /// The last stack read for this pull request succeeded (`pullRequestStackView` `isFresh`).
    private var stackFresh = false
    /// `pullRequests.subscribeLinkedThreadRefreshes` while the page shows a pull request (4928 rpc.ts:1293-1301).
    private var linkedRefreshes: (environmentId: String, task: Task<Void, Never>)?
    private var linkedGeneration = 0
    private let guideLoader = PullRequestGuideLoader()

    init(surface: LazyView<PullRequestDetailView>, environments: Environments, capabilities: PullRequestCapabilities) {
        self.surface = surface
        self.environments = environments
        self.capabilities = capabilities
        // The panel builds the view the first time a pull request tab shows.
        surface.configure { [weak self] view in
            // A rebuilt view (the panel released the last one) starts empty: show the target again.
            self?.environmentId = nil
            self?.target = nil
            view.preferredMergeMethod = UserDefaults.standard.string(forKey: Self.mergeMethodKey) ?? "merge"
            view.onTab = { [weak self] tab in
                if let key = self?.tabKey { self?.tabByPullRequest[key] = tab }
                if tab == .code { self?.loadCode() }
                if tab == .guide { self?.loadGuide() }
            }
            view.onRetry = { [weak self] in self?.reload(invalidate: false) }
            view.guide.onWrite = { [weak self] in
                guard let self, let shell = self.shell, let ref = self.reference else { return }
                self.guideLoader.write(self.view.guide, shell: shell, ref: ref, toast: self.toast)
            }
            view.onRefresh = { [weak self] in self?.reload(invalidate: true) }
            view.onOpenWorkflowRun = { env, runId in WorkflowRunsAboutReader.open(env, runId) }
            view.onToast = { [weak self] text in self?.toast(text, nil, .info) }
            view.onLoadNewCommits = { [weak self] sha in self?.loadNewCommits(sha) }
            view.onOpenURL = { [weak self] url in if let u = SafeExternalURL.parse(url) { self?.openURL(u) } }
            view.onCopy = { [weak self] text, label in
                NSPasteboard.general.clearContents()
                // 4928 dropped routine success toasts; only a failure speaks (#36527).
                if !NSPasteboard.general.setString(text, forType: .string) { self?.toast("Failed to copy \(label.lowercased())", nil, .error) }
            }
            view.onMergeMethod = { m in UserDefaults.standard.set(m, forKey: Self.mergeMethodKey) }
            view.onAction = { [weak self] action, method in self?.perform(action, mergeMethod: method) }
            view.onComment = { [weak self] body in self?.comment(body) }
            view.onReview = { [weak self] verdict, body, comments in self?.review(verdict, body: body, comments: comments) }
            // The header's two-click Approve: an empty approving review (PullRequestDetailActions.tsx:594-622 at 6316).
            view.onApprove = { [weak self] done in self?.review("approve", body: "", comments: [], done: done) }
            view.onCommit = { [weak self] oid in self?.commit = oid; self?.patchKey = nil; self?.loadCode() }
            view.onSetViewed = { [weak self] paths, viewed in self?.setViewed(paths, viewed) }
            // Check out always opens a new thread on the checkout (`startHandoff("checkout:<mode>", null, mode)`,
            // PullRequestDetailPanel.tsx:1478-1481 at 6316).
            view.onCheckout = { [weak self] worktree in
                guard let self, let env = self.environmentId, let d = self.detail else { return }
                self.checkouts?.startHandoff("checkout:\(worktree ? "worktree" : "local")", .init(environmentId: env, detail: d), task: nil, worktree: worktree)
            }
            view.onCommentAction = { [weak self] body, action in self?.commentAction(body, action) }
            view.onSaveTitle = { [weak self] title in self?.update(title: title) }
            view.onSaveBody = { [weak self] body in self?.update(body: body) }
            // `PullRequestHostMedia`: the server reads host media with the repository's credential (6360 assets.ts:70-80).
            view.signMedia = { [weak self] fetchURL in
                guard let self, let shell = self.shell, let d = self.detail, !d.workspaceRoot.isEmpty else { return nil }
                var resource: [String: JSONValue] = ["_tag": .string("github-media"), "cwd": .string(d.workspaceRoot), "url": .string(fetchURL)]
                if !d.repository.isEmpty { resource["repository"] = .string(d.repository) }
                guard let reply = try? await shell.supervisor.request("assets.createUrl", payload: .object(["resource": .object(resource)])),
                      let relative = reply["relativeUrl"]?.stringValue else { return nil }
                return URL(string: relative, relativeTo: shell.http.baseURL)?.absoluteURL
            }
            view.onMaintainerEdits = { [weak self] value in self?.update(maintainerCanModify: value) }
            view.onSaveComment = { [weak self] comment, body in self?.updateComment(comment, body) }
            view.onReact = { [weak self] subject, content, reacted, bar in self?.react(subject, content, reacted, bar) }
            view.onPickLabels = { [weak self] anchor in self?.openPicker(.labels, from: anchor) }
            // @ and # completion in the composers (4928 PullRequestMarkdownTextarea.tsx:72-88).
            view.completionSearch = { [weak self] input in
                guard let shell = self?.shell else { throw CancellationError() }
                var o: [String: JSONValue] = ["kind": .string(input.kind)]
                if let p = input.projectId { o["projectId"] = .string(p) }
                if let q = input.query { o["query"] = .string(q) }
                if let s = input.sigil { o["sigil"] = .string(s) }
                return try await shell.supervisor.request("pullRequests.filterOptions", payload: .object(o)).decode(as: PullRequestFilterOptions.self)
            }
            view.onPickReviewers = { [weak self] anchor in self?.openPicker(.reviewers, from: anchor) }
            view.onLoadMoreDiff = { [weak self] in self?.loadNextSlice() }
            view.onLoadWithheldFile = { [weak self] path in self?.loadWithheld(path) }
            view.onRetryDiff = { [weak self] in self?.patchKey = nil; self?.loadCode() }
            view.onStackAction = { [weak self] action in self?.runStackAction(action) }
            view.onStackCancelAutoMerge = { [weak self] in self?.cancelStackAutoMerge() }
            view.onStackRetry = { [weak self] in self?.loadStack() }
            view.reviewActions = PullRequestReviewThreadActions(
                reply: { [weak self] id, body, done in self?.write("pullRequests.replyToThread", { PullRequestPayloads.replyToThread($0, threadId: id, body: body) },
                                                                   failure: "Reply could not be posted", done: done) },
                setResolved: { [weak self] id, resolved in self?.write("pullRequests.setThreadResolution", { PullRequestPayloads.setThreadResolution($0, threadId: id, resolved: resolved) },
                                                                        failure: "The conversation could not be updated", done: { _ in }) },
                loadMore: { [weak self] id, cursor, done in self?.loadThreadComments(id, cursor, done) },
                editComment: { [weak self] id, body, done in self?.write("pullRequests.updateComment", { PullRequestPayloads.updateComment($0, commentId: id, kind: "review-comment", body: body) },
                                                                         failure: "The comment could not be saved", done: done) },
                react: { [weak self] id, content, reacted, bar in self?.react(id, content, reacted, bar) })
        }
    }

    /// `pullRequestMergeMethod` in T3's UI state store.
    static let mergeMethodKey = "pullRequests.mergeMethod"
    /// An environment's server settings, for the project's default merge method.
    nonisolated(unsafe) static var serverSettings: ((String) -> ServerSettingsValues?)?
    /// Every thread's pull request links on an environment, for the saved stack (`usePullRequestStack`).
    nonisolated(unsafe) static var savedLinks: ((String) -> [ThreadPullRequestLink])?

    private var shell: ShellSession? { environments.session(environmentId) }

    /// A tab restored at launch shows before its environment has a session; the next `sync` reads it.
    private var missedConnection = false

    var reference: PullRequestRef? {
        target.map { PullRequestRef(projectId: $0.projectId, host: capabilities.has(environmentId, "threadPullRequests") ? $0.host : nil,
                                    repository: $0.repository, number: $0.number) }
    }

    /// Shows a pull request; the same one again keeps what is loaded.
    func show(environmentId: String, target: PullRequestSurfaceTarget) {
        if self.environmentId == environmentId, self.target?.surfaceId == target.surfaceId {
            // Another link to the shown pull request jumps to what it names (#33989).
            if let url = target.url, url != self.target?.url {
                self.target = target
                if detail != nil { follow(url) } else { pendingReveal = url }
            }
            if missedConnection, shell != nil { reload(invalidate: false) }
            return
        }
        pendingReveal = target.url.flatMap { PullRequestAnchor.parse($0) == nil ? nil : $0 }
        showing += 1
        self.environmentId = environmentId
        self.target = target
        detail = nil
        commit = nil
        patchKey = nil
        viewedStates = nil
        overlay = [:]
        slices = []; sliceCursor = nil; sliceError = nil; sliceLoading = false
        omittedStats = [:]; withheldReadable = false; withheldLoaded = [:]; withheldStatus = [:]
        stackFresh = false
        // A write still running belongs to its own pull request: coming back to it shows it pending (#29005).
        let running = actionKey.flatMap { runningActions[$0] }
        view.pendingAction = running
        view.actionPending = running != nil
        view.stackPending = false
        view.titleSaving = false
        view.bodySaving = false
        view.commentSaving = false
        // Each pull request keeps the tab it was left on (#46121).
        view.tab = tabKey.flatMap { tabByPullRequest[$0] } ?? .summary
        // `reviewGuidesEnabled` (client settings at 6360): off hides the Guide tab.
        view.guideEnabled = Self.serverSettings?(environmentId)?.bool("reviewGuidesEnabled") ?? false
        guideLoader.reset(view.guide, key: "\(environmentId)\n\(target.surfaceId)", enabled: true)
        view.currentMergeMethod = nil
        view.linkedThreadCount = nil
        view.linkedThreadsFailed = false
        view.maintainerEditsChoice = nil
        view.maintainerEditsSaving = false
        view.workflowRuns = []
        // `usePullRequestDefaultMergeMethodResolver`: the project's override over the environment's setting.
        view.projectDefaultMergeMethod = Self.serverSettings?(environmentId).flatMap {
            ProjectSettings.resolve($0, projectId: target.projectId).settings["pullRequestMergeMethod"].stringValue
        }
        let provider = environments.snapshot(environmentId)?.projects.first { $0.id.localId.rawValue == target.projectId }?.repositoryIdentity?.provider
        view.showLoading(number: target.number, provider: provider)
        // An old server has no pull request reads (ChatView.tsx:11005-11011).
        if capabilities.known(environmentId), !capabilities.has(environmentId, "pullRequests") {
            view.showFailure(title: "Pull requests unavailable", message: "Update this environment's T3 Code server to browse pull requests.", retry: false)
            return
        }
        reload(invalidate: false)
    }

    /// Whether the surface still shows the pull request a write went to, counted per showing, so leaving and
    /// coming back makes a new one. A reply that lands after the user moved on finishes there and leaves the
    /// shown composer, editors and pending state alone, as T3's `performCommentAction` keeps its render's
    /// `reference` (PullRequestDetailPanel.tsx:616-685).
    private func stillShows(_ shown: Int) -> Bool { showing == shown }

    /// A link waiting for the detail before it jumps.
    private var pendingReveal: String?
    /// The detail tab per shown pull request, for this session (`pageDetailTabs`, guideRunStore.ts).
    // ponytail: grows by one small entry per pull request opened, cap it if sessions open thousands
    private var tabByPullRequest: [String: PullRequestDetailView.Tab] = [:]
    private var tabKey: String? { environmentId.flatMap { env in target.map { "\(env)\n\($0.surfaceId)" } } }

    /// `followLink` (4928 PullRequestDetailPanel.tsx:501-512): the tab and place a link names, and a
    /// diff permalink's commit scope.
    private func follow(_ url: String) {
        let commit = view.reveal(url: url)
        if PullRequestDetailView.linkedTab(PullRequestAnchor.parse(url)) == .code, commit != self.commit {
            self.commit = commit; patchKey = nil; loadCode()
        }
    }

    func clear() {
        showing += 1
        generation += 1
        environmentId = nil
        target = nil
        detail = nil
    }

    /// PullRequestSummaryTab.tsx:1101-1114: the item is the detail's URL and the reference, its host from the URL
    /// when the reference has none.
    private func readWorkflowRuns(_ d: PullRequestDetail, gen: Int) {
        guard let target else { return }
        var pr = PullRequestRef(projectId: target.projectId, host: target.host ?? URL(string: d.url)?.host,
                                repository: target.repository, number: target.number).json
        if pr["host"] == nil { pr.removeValue(forKey: "host") }
        let input = WorkflowsRPC.aboutInput(subject: d.url, pullRequest: .object(pr))
        let environments = environments
        Task { [weak self] in
            let rows = await WorkflowRunsAboutReader.read(environments, input: input)
            guard let self, self.generation == gen else { return }
            self.view.workflowRuns = rows
        }
    }

    /// `refreshDetail`, or the header's Refresh (`refreshFromHost`, which invalidates the server's
    /// cache first with `pullRequests.invalidate`).
    func reload(invalidate: Bool) {
        missedConnection = shell == nil
        guard let shell, let ref = reference, let target else { return }
        generation += 1
        let gen = generation
        let provider = detail?.provider ?? environments.snapshot(environmentId ?? "")?.projects.first { $0.id.localId.rawValue == target.projectId }?.repositoryIdentity?.provider
        view.refreshing = true
        Task { [weak self] in
            if invalidate { _ = try? await shell.supervisor.request("pullRequests.invalidate", payload: .object(["reference": ref.payload])) }
            do {
                var input = ref.json
                input["allowStale"] = .bool(false)
                let reply = try await shell.supervisor.request("pullRequests.detail", payload: .object(input))
                let d = try reply.decode(as: PullRequestDetail.self)
                guard let self, self.generation == gen else { return }
                self.detail = d
                PullRequestSummaryStore.shared.observe(d, host: target.host ?? URL(string: d.url)?.host ?? "")
                if !self.view.maintainerEditsSaving { self.view.maintainerEditsChoice = nil }
                self.view.activityPending = true
                self.view.activityError = nil
                if let ref = self.reference { self.view.reviewKey = PullRequestReviewStore.key(ref) }
                self.view.show(d)
                if let url = self.pendingReveal { self.pendingReveal = nil; self.follow(url) }
                self.loadStack()
                self.onStatus?(target.surfaceId, PullRequestStateTone(state: d.state, isDraft: d.isDraft))
                if let env = self.environmentId { self.onDetail?(env, d) }
                self.loadActivity(gen: gen)
                self.loadChangeBreakdown(gen: gen)
                self.readLinkedThreads()
                self.readWorkflowRuns(d, gen: gen)
                if self.view.tab == .code { self.patchKey = nil; self.loadCode() }
                if self.view.tab == .guide { self.loadGuide() }
            } catch {
                guard let self, self.generation == gen else { return }
                self.view.refreshing = false
                let (title, message) = Self.failure(error, number: target.number, provider: provider)
                self.view.showFailure(title: title, message: message)
            }
        }
    }

    // MARK: Linked threads on the page

    /// `PullRequestThreadLinks display="count"` (4928 PullRequestThreadLinks.tsx:76-90, 137-181): only on the
    /// page and where threads link many pull requests (`threadPullRequests`). A 4928 server signals link
    /// changes on its own stream (`linkedThreadRefreshes`, client-runtime state/pullRequests.ts:833-850);
    /// an older one is read again on each detail read, with no timer, where T3 polls every 10 s.
    func readLinkedThreads() {
        guard view.context == .page, let env = environmentId, let shell, var ref = reference, let target,
              capabilities.has(env, "threadPullRequests") else { stopLinkedRefreshes(); return }
        ref.host = target.host
        linkedGeneration += 1
        let gen = linkedGeneration
        Task { [weak self] in
            do {
                let r = try await shell.supervisor.request("pullRequests.linkedThreads", payload: ref.payload).decode(as: PullRequestLinkedThreadsResult.self)
                guard let self, self.linkedGeneration == gen else { return }
                // ponytail: archived threads drop out; T3 also hides threads the sidebar hides (`visibleLinkedThreads`), add that if counts disagree
                self.view.linkedThreadCount = r.threads.filter { $0.archivedAt == nil }.count
                self.view.linkedThreadsFailed = false
            } catch {
                guard let self, self.linkedGeneration == gen else { return }
                // "Retain the last count while refresh temporarily clears query data": a failure keeps it.
                self.view.linkedThreadsFailed = self.view.linkedThreadCount == nil
            }
        }
        guard capabilities.has(env, "linkedThreadRefreshes"), linkedRefreshes?.environmentId != env else { return }
        stopLinkedRefreshes()
        // The stream's first value is its baseline; each later one means a link changed.
        let first = FirstValue()
        let task = shell.supervisor.subscribe("pullRequests.subscribeLinkedThreadRefreshes", payload: { .object([:]) }, handler: { [weak self] event in
            guard case .value = event else { return }
            await MainActor.run {
                guard !first.take(), self?.linkedRefreshes?.environmentId == env else { return }
                self?.readLinkedThreads()
            }
        })
        linkedRefreshes = (env, task)
    }

    /// The page hid or moved to another environment: the stream closes, as an unmounted atom's does.
    func stopLinkedRefreshes() {
        linkedRefreshes?.task.cancel()
        linkedRefreshes = nil
    }

    /// The diff stats' code, tests, mocks, generated and docs split, read as soon as the detail shows
    /// (`PullRequestChangeBreakdownStat eager`, 3473 PullRequestDetailPanel.tsx:1453-1460, 1540-1547).
    /// A server before 3473 has no such method, and its stats keep no hover.
    private func loadChangeBreakdown(gen: Int) {
        guard let shell, let ref = reference, let d = detail, d.additions > 0 || d.deletions > 0 else { view.changeBreakdown = .none; return }
        if case .none = view.changeBreakdown { view.changeBreakdown = .loading }
        Task { [weak self] in
            let reply = try? await shell.supervisor.request("pullRequests.changeBreakdown", payload: ref.payload)
            guard let self, self.generation == gen else { return }
            if let reply, reply != .null, let b = try? reply.decode(as: PullRequestChangeBreakdown.self) {
                self.view.changeBreakdown = .loaded(b)
            } else {
                self.view.changeBreakdown = .none
            }
        }
    }

    private func loadActivity(gen: Int) {
        guard let shell, let ref = reference else { return }
        Task { [weak self] in
            do {
                let reply = try await shell.supervisor.request("pullRequests.activity", payload: ref.payload)
                let activity = try reply.decode(as: PullRequestActivity.self)
                guard let self, self.generation == gen, var d = self.detail else { return }
                d.apply(activity)
                self.detail = d
                self.view.activityPending = false
                self.view.show(d)
            } catch {
                guard let self, self.generation == gen else { return }
                self.view.activityPending = false
                self.view.activityError = Self.failure(error, number: ref.number).1
            }
            self?.view.refreshing = false
        }
    }

    /// The Code tab: the first slice of the patch over HTTP (large payloads skip the socket) and the
    /// viewed marks; later slices follow `nextCursor` (PullRequestCodeTab.tsx:254-340, 620-640).
    /// The Guide tab reads the guide and the Code tab's diff, which its excerpts come from.
    private func loadGuide() {
        guard view.guideEnabled, let shell, let ref = reference else { return }
        guideLoader.read(view.guide, shell: shell, ref: ref, toast: toast)
        loadCode()
    }

    private func loadCode() {
        guard let ref = reference, let d = detail, d.capabilities.diff else { return }
        // A commit opened from the timeline or left selected across a force-push may no longer be part of the
        // pull request: read it as All commits instead of requesting its diff (PullRequestCodeTab.tsx:316-322 at 3814).
        // ponytail: commits arrive with the activity, so an empty list keeps the selection until it loads
        if let c = commit, !d.commits.isEmpty, !d.commits.contains(where: { $0.oid == c }) { commit = nil }
        let key = "\(ref.projectId):\(ref.repository):\(ref.number):\(commit ?? "all"):\(d.updatedAt)"
        guard patchKey != key else { return }
        patchKey = key
        slices = []; sliceCursor = nil; sliceError = nil
        // ponytail: a new head forgets the files read on their own, T3 reads them again; keep them if reviewers ask
        omittedStats = [:]; withheldReadable = false; withheldLoaded = [:]; withheldStatus = [:]
        showWithheld()
        view.setDiff(patches: [], loading: true, error: nil, commit: commit)
        if let supervisor = shell?.supervisor {
            let scope = commit
            view.loadDiffFileContents = { file in
                do {
                    return try await supervisor.request(PullRequestPayloads.diffFileContentsMethod,
                        payload: PullRequestPayloads.diffFileContents(ref, commit: scope, changeType: file.change.rawValue,
                                                                      oldPath: file.oldPath ?? file.path, newPath: file.path))
                        .decode(as: ReviewDiffFileContents.self)
                } catch let error as RPCClientError {
                    throw ThreadSession.DiffLoadError(error)
                }
            }
        }
        fetchSlice(cursor: nil, key: key)
        loadViewed()
    }

    private func loadNextSlice() {
        guard let cursor = sliceCursor, !sliceLoading, let key = patchKey else { return }
        sliceError = nil
        fetchSlice(cursor: cursor, key: key)
    }

    private func fetchSlice(cursor: String?, key: String) {
        guard let shell, let ref = reference else { return }
        let commit = self.commit
        let gen = generation
        sliceLoading = true
        if cursor != nil { showSlices(loading: false, error: nil) }
        Task { [weak self] in
            do {
                let result = try await shell.http.post("api/pull-requests/diff", PullRequestPayloads.diff(ref, cursor: cursor, commit: commit), token: shell.token,
                                                       as: PullRequestDiffResult.self)
                guard let self, self.generation == gen, self.patchKey == key else { return }
                self.sliceLoading = false
                self.slices.append(result.patch)
                self.sliceCursor = result.nextCursor
                for stat in result.omittedFileStats ?? [] { self.omittedStats[stat.path] = (Int(stat.additions), Int(stat.deletions)) }
                if cursor == nil { self.withheldReadable = result.withheldFilesReadable == true }
                if !(result.omittedFileStats ?? []).isEmpty { self.showWithheld() }
                self.showSlices(loading: false, error: nil)
            } catch {
                guard let self, self.generation == gen, self.patchKey == key else { return }
                self.sliceLoading = false
                let message = Self.failure(error, number: ref.number).1
                if cursor == nil { self.showSlices(loading: false, error: message) } else { self.sliceError = message; self.showSlices(loading: false, error: nil) }
            }
        }
    }

    private func showWithheld() {
        view.setWithheld(omitted: omittedStats, readable: withheldReadable, loaded: withheldLoaded, status: withheldStatus)
    }

    /// One read per withheld file, so only that file's diff crosses the wire (`withheldFileDiffsAtom`).
    private func loadWithheld(_ path: String) {
        guard let shell, let ref = reference, let key = patchKey, withheldStatus[path] != .loading else { return }
        let commit = self.commit
        let gen = generation
        withheldStatus[path] = .loading
        showWithheld()
        Task { [weak self] in
            let result = try? await shell.http.post("api/pull-requests/diff", PullRequestPayloads.diff(ref, commit: commit, path: path),
                                                    token: shell.token, as: PullRequestDiffResult.self)
            guard let self, self.generation == gen, self.patchKey == key else { return }
            if let result {
                if UnifiedDiff(result.patch).files.first?.hunks.isEmpty ?? true {
                    self.withheldStatus[path] = .empty
                } else {
                    self.withheldStatus[path] = nil
                    self.withheldLoaded[path] = result.patch
                }
            } else {
                self.withheldStatus[path] = .error
            }
            self.showWithheld()
        }
    }

    private func showSlices(loading: Bool, error: String?) {
        view.setDiff(patches: slices, loading: loading, error: error, nextCursor: sliceCursor, moreLoading: sliceLoading && !slices.isEmpty,
                     moreError: sliceError, commit: commit)
    }

    /// `answered`: presses whose write landed before this read began; they yield to it even when it
    /// disagrees (#24151, 4928 filesViewedStore.ts viewedOverlay: the next completed read wins).
    private func loadViewed(answered: Set<String> = []) {
        guard let shell, let ref = reference, let store = detail?.capabilities.viewedFiles else {
            view.setViewed(states: nil, overlay: [:], store: nil)
            return
        }
        Task { [weak self] in
            let reply = try? await shell.supervisor.request("pullRequests.filesViewed", payload: ref.payload)
            let result = try? reply?.decode(as: PullRequestFilesViewedResult.self)
            guard let self else { return }
            if let result { self.viewedStates = Dictionary(result.files.map { ($0.path, $0.state) }, uniquingKeysWith: { _, b in b }) }
            self.overlay = PullRequestDetailLogic.settleOverlay(self.overlay, states: self.viewedStates, pending: self.pendingViewed,
                                                                answered: result == nil ? [] : answered)
            self.view.setViewed(states: self.viewedStates, overlay: self.overlay, store: store)
        }
    }

    /// `pullRequests.setFilesViewed`: the press shows at once and is taken back if the host refuses.
    /// One `pullRequests.setFilesViewed` for every file a press marked, as T3 batches them (filesViewedStore.ts:107-130).
    private func setViewed(_ paths: [String], _ viewed: Bool) {
        guard let shell, let ref = reference, let store = detail?.capabilities.viewedFiles, !paths.isEmpty else { return }
        let batch = paths.map { (path: $0, viewed: viewed) }
        for path in paths { overlay[path] = viewed }
        pendingViewed.formUnion(paths)
        view.setViewed(states: viewedStates, overlay: overlay, store: store)
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request("pullRequests.setFilesViewed", payload: PullRequestPayloads.setFilesViewed(ref, files: batch))
                self?.pendingViewed.subtract(paths)
                self?.loadViewed(answered: Set(paths))
            } catch {
                guard let self else { return }
                self.pendingViewed.subtract(paths)
                self.overlay = PullRequestDetailLogic.revertOverlay(self.overlay, batch: batch, owned: Set(paths))
                self.view.setViewed(states: self.viewedStates, overlay: self.overlay, store: store)
                self.toast("Could not save the viewed mark", Self.failure(error, number: ref.number).1, .error)
            }
        }
    }

    /// `pullRequests.runAction`, then a fresh read.
    func perform(_ action: String, mergeMethod: String?) {
        guard let shell, let ref = reference else { return }
        run(action, mergeMethod: mergeMethod, shell: shell, ref: ref, shown: showing, provider: view.detail?.provider)
    }

    /// Actions in flight by pull request (`pendingKeys`, 4928 usePullRequestActions.ts, #29005).
    private var runningActions: [String: String] = [:]
    private var actionKey: String? { environmentId.flatMap { e in target.map { "\(e) \($0.surfaceId)" } } }

    /// `finishAction`: the action goes to the pull request it was chosen on, even once another one shows.
    /// "Load new commits" (5258 PullRequestDetailPanel.tsx:1976-1986, #41773): the host read that
    /// reloads the diff is asked for first, then the pin moves to the new head.
    private func loadNewCommits(_ sha: String) {
        guard let shell, let ref = reference else { return }
        let shown = showing
        view.loadingNewCommits = true
        Task { [weak self] in
            _ = try? await shell.supervisor.request("pullRequests.invalidate", payload: .object(["reference": ref.payload]))
            guard let self, self.stillShows(shown) else { return }
            self.view.loadingNewCommits = false
            self.view.acceptHead(sha)
            self.patchKey = nil
            self.reload(invalidate: false)
        }
    }

    private func run(_ action: String, mergeMethod: String?, shell: ShellSession, ref: PullRequestRef, shown: Int, provider: String?) {
        guard let key = actionKey, runningActions[key] == nil else { return }
        let pin = PullRequestDetailLogic.mergeHeadPin(action, view.shownHeadSha)
        runningActions[key] = action
        if stillShows(shown) {
            view.pendingAction = action
            view.actionPending = true
        }
        Task { [weak self] in
            do {
                // 4928 asks for the host's summary and shows it without a re-read (client-runtime
                // state/pullRequests.ts:1134-1137, 895-931, #25761). A 3824 server answers nothing.
                // "update-branch" carries the base freshness popover's method (6360 PullRequestDetailPanel.tsx:2012).
                let updating = action == "update-branch"
                let reply = try await shell.supervisor.request("pullRequests.runAction", payload: PullRequestPayloads.action(ref, action: action,
                    mergeMethod: updating ? nil : mergeMethod, updateMethod: updating ? mergeMethod : nil, expectedHeadSha: pin, replyWithSummary: true))
                guard let self else { return }
                self.runningActions[key] = nil
                // 2994 shows the new state in the panel and toasts only a revert, which opens another
                // pull request (PullRequestDetailPanel.tsx:1027-1030).
                if action == "revert" || action == "delete-branch" { self.toast(PullRequestDetailLogic.actionSuccess(action, provider: provider), nil, .success) }
                guard self.stillShows(shown) else { return }
                self.view.actionPending = false
                self.onActed?(action)
                let summary = reply == .null ? nil : try? reply.decode(as: PullRequestSummary.self)
                let rereadsAnyway = ["update-branch", "approve-workflows", "revert", "delete-branch"].contains(action)
                if let summary, !rereadsAnyway, var d = self.detail, !d.needsReread(after: summary) {
                    d.apply(summary)
                    self.detail = d
                    self.view.show(d)
                    if let t = self.target { self.onStatus?(t.surfaceId, PullRequestStateTone(state: d.state, isDraft: d.isDraft)) }
                } else {
                    // Only update-branch asks the host to refresh; approved workflows reread from the
                    // server's own state (5258 pullRequestDetail.logic.ts:1618-1630, 2514a5ce5e #42523).
                    self.reload(invalidate: action == "update-branch")
                }
            } catch {
                guard let self else { return }
                self.runningActions[key] = nil
                if self.stillShows(shown) { self.view.actionPending = false }
                self.toast(PullRequestDetailLogic.actionFailure(action, provider: provider, inPanel: true), Self.failure(error, number: ref.number, provider: provider).1, .error)
                // A refused merge usually means new commits, so show what the host has now (PullRequestDetailPanel.tsx:932).
                if pin != nil, self.stillShows(shown) { self.reload(invalidate: false) }
            }
        }
    }

    /// The composer that sent a comment or review hears the reply; another pull request's composer keeps its draft.
    private func comment(_ body: String) {
        guard let shell, let ref = reference, let payload = PullRequestPayloads.comment(ref, body: body) else { return }
        let shown = showing, composer = view.composer
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request("pullRequests.comment", payload: payload)
                composer?.commentPosted()
                guard let self else { return }
                if let composer, self.view.composer === composer { self.view.closeComposer() }
                if self.stillShows(shown) { self.reload(invalidate: false) }
            } catch {
                composer?.commentSubmitting = nil
                self?.toast("Could not post the comment", nil, .error)
            }
        }
    }

    /// `PullRequestReviewForm.submit`: the verdict, the summary and the pending line comments in one request.
    private func review(_ verdict: String, body: String, comments: [PullRequestReviewCommentDraft],
                        done: (@MainActor (Bool) -> Void)? = nil) {
        guard let shell, let ref = reference else { done?(false); return }
        let shown = showing, composer = view.composer, head = view.shownHeadSha
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request("pullRequests.submitReview", payload: PullRequestPayloads.submitReview(ref, verdict: verdict, body: body, comments: comments,
                                                                                                                         expectedHeadSha: head))
                composer?.reviewSubmitted(body: body, comments: comments)
                done?(true)
                guard let self else { return }
                if let composer, self.view.composer === composer { self.view.closeComposer() }
                self.toast(PullRequestWriteLogic.reviewSent(verdict), nil, .success)
                if self.stillShows(shown) { self.reload(invalidate: false) }
            } catch {
                // The draft is kept.
                composer?.reviewPending = false
                done?(false)
                // A refusal usually means new commits, so show what the host has now (PullRequestComposer.tsx:200).
                if let self, self.stillShows(shown) { self.reload(invalidate: false) }
                // PullRequestReviewForm.tsx (#22382): the host's reason, or the hint when it gave none.
                self?.toast("The review could not be submitted", PullRequestDetailLogic.readableFailure(Self.failure(error, number: ref.number).1,
                    hint: "The host refused the review. Your draft is still here to try again."), .error)
            }
        }
    }

    // MARK: WP7.5c writes

    /// One write RPC with its payload built from the reference; `done` says whether the host took it,
    /// then the detail reads again.
    private func write(_ method: String, _ build: (PullRequestRef) -> JSONValue?, failure: String, refresh: Bool = true,
                       done: @escaping @MainActor (Bool) -> Void) {
        guard let shell, let ref = reference, let payload = build(ref) else { done(false); return }
        let shown = showing
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request(method, payload: payload)
                // `done` edits the shown pull request's editors, so another one's never closes.
                guard let self, self.stillShows(shown) else { return }
                done(true)
                if refresh { self.reload(invalidate: false) }
            } catch {
                self?.toast(failure, Self.failure(error, number: ref.number).1, .error)
                if self?.stillShows(shown) == true { done(false) }
            }
        }
    }

    private func update(title: String) {
        view.titleSaving = true
        write("pullRequests.update", { PullRequestPayloads.update($0, title: title) }, failure: "The title could not be saved") { [weak self] ok in
            self?.view.titleSaving = false
            if ok { self?.view.cancelTitleEdit() }
        }
    }

    /// `saveMaintainerEdits` (4928 PullRequestActionsMenu.tsx:187-208): the choice shows at once and
    /// holds until the read after the save; a refusal takes it back.
    private func update(maintainerCanModify value: Bool) {
        guard !view.maintainerEditsSaving else { return }
        let previous = view.maintainerEditsChoice
        view.maintainerEditsChoice = value
        view.maintainerEditsSaving = true
        write("pullRequests.update", { PullRequestPayloads.update($0, maintainerCanModify: value) }, failure: "Could not save maintainer access") { [weak self] ok in
            self?.view.maintainerEditsSaving = false
            if !ok { self?.view.maintainerEditsChoice = previous }
        }
    }

    private func update(body: String) {
        view.bodySaving = true
        write("pullRequests.update", { PullRequestPayloads.update($0, body: body) }, failure: "Could not save the description") { [weak self] ok in
            self?.view.bodySaving = false
            if ok { self?.view.finishBodyEdit() }
        }
    }

    private func updateComment(_ comment: PullRequestComment, _ body: String) {
        guard comment.kind != "review" else { return }
        view.commentSaving = true
        write("pullRequests.updateComment", { PullRequestPayloads.updateComment($0, commentId: comment.id, kind: comment.kind, body: body) },
              failure: "Could not save the comment") { [weak self] ok in
            self?.view.commentSaving = false
            if ok { self?.view.finishCommentEdit() }
        }
    }

    /// `PullRequestReactionBar.toggle`: the pill already moved; a refusal takes it back.
    private func react(_ subject: String?, _ content: String, _ reacted: Bool, _ bar: PullRequestReactionBarView) {
        write("pullRequests.setReaction", { PullRequestPayloads.setReaction($0, subjectId: subject, content: content, reacted: reacted) },
              failure: "The reaction could not be saved") { [weak bar] ok in if ok { bar?.pressSaved(content) } else { bar?.pressFailed(content) } }
    }

    private func loadThreadComments(_ threadId: String, _ cursor: String, _ done: @escaping @MainActor (PullRequestThreadCommentsResult?) -> Void) {
        guard let shell, let ref = reference else { done(nil); return }
        Task { [weak self] in
            do {
                let value = try await shell.supervisor.request("pullRequests.threadComments", payload: PullRequestPayloads.threadComments(ref, threadId: threadId, cursor: cursor))
                done(try value.decode(as: PullRequestThreadCommentsResult.self))
            } catch {
                self?.toast("More comments could not be loaded", nil, .error)
                done(nil)
            }
        }
    }

    /// `performCommentAction`: post the comment, then close or reopen.
    private func commentAction(_ body: String, _ action: String) {
        guard let shell, let ref = reference, let payload = PullRequestPayloads.comment(ref, body: body) else { return }
        let shown = showing, composer = view.composer, provider = view.detail?.provider
        view.actionPending = true
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request("pullRequests.comment", payload: payload)
            } catch {
                if self?.stillShows(shown) == true { self?.view.actionPending = false }
                composer?.commentSubmitting = nil
                self?.toast("Could not post the comment", nil, .error)
                return
            }
            composer?.commentPosted()
            guard let self else { return }
            if let composer, self.view.composer === composer { self.view.closeComposer() }
            self.run(action, mergeMethod: nil, shell: shell, ref: ref, shown: shown, provider: provider)
        }
    }

    /// The label and reviewer pickers (PullRequestLabelPicker.tsx, PullRequestReviewerPicker.tsx): the
    /// candidates are read once it opens; each pick toggles one and the list is read again.
    private func openPicker(_ kind: PullRequestCandidatePickerView.Kind, from anchor: NSView) {
        guard let shell, let ref = reference else { return }
        let picker = PullRequestCandidatePickerView(kind: kind)
        var labels: [PullRequestLabelCandidate] = []
        var people: [PullRequestReviewerCandidate] = []
        var query = ""
        // The host search past the first page (4928 PullRequestReviewerPicker.tsx:80-99).
        let searchable = detail?.capabilities.reviewers.searchCandidates == true
        var loadedTruncated = false
        var searched: (query: String, list: PullRequestReviewerCandidateList?, error: String?)?
        var searchTask: Task<Void, Never>?
        func render() {
            if kind == .labels {
                picker.rows = PullRequestWriteLogic.filterLabels(labels, query: query).map {
                    .init(key: $0.name, title: $0.name, detail: $0.description, dot: PullRequestListLogic.labelColor($0.color).flatMap(PullRequestStyle.hex),
                          checked: $0.isApplied)
                }
            } else {
                let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let hit = searched.flatMap { $0.query == q && PullRequestWriteLogic.hostReviewerQuery(loadedTruncated: loadedTruncated, searchable: searchable, debouncedQuery: q) != nil ? $0 : nil }
                let note = PullRequestWriteLogic.reviewerTruncationNote(loadedTruncated: loadedTruncated, searchable: searchable, query: q, searched: hit != nil,
                                                                        searchError: hit?.error, searchTruncated: hit?.list?.truncated == true)
                picker.truncatedText = note
                picker.truncated = note != nil
                picker.rows = PullRequestWriteLogic.mergeReviewers(people, searched: hit?.list?.candidates ?? [], query: q).map {
                    .init(key: "\($0.kind):\($0.id)", title: $0.login, actor: PullRequestActor(login: $0.login, name: $0.name, avatarUrl: $0.avatarUrl, isBot: $0.isBot),
                          trailing: $0.kind == "team" ? "team" : nil, checked: $0.isRequested)
                }
            }
        }
        func read() {
            Task {
                do {
                    if kind == .labels {
                        let list = try await shell.supervisor.request("pullRequests.labelCandidates", payload: ref.payload).decode(as: PullRequestLabelCandidateList.self)
                        labels = list.candidates; picker.truncated = list.truncated
                    } else {
                        let list = try await shell.supervisor.request("pullRequests.reviewerCandidates", payload: ref.payload).decode(as: PullRequestReviewerCandidateList.self)
                        people = list.candidates; loadedTruncated = list.truncated
                    }
                    picker.state = .loaded
                    render()
                } catch {
                    picker.state = .failed(Self.failure(error, number: ref.number).1)
                }
            }
        }
        picker.onQuery = { q in
            query = q
            render()
            guard kind == .reviewers else { return }
            searchTask?.cancel()
            // `useDebouncedValue(query.trim(), 250)`: one wait per keystroke, then one host read.
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let hostQuery = PullRequestWriteLogic.hostReviewerQuery(loadedTruncated: loadedTruncated, searchable: searchable, debouncedQuery: q),
                      searched?.query != hostQuery || searched?.error != nil else { return }
                do {
                    let list = try await shell.supervisor.request("pullRequests.reviewerCandidates", payload: PullRequestPayloads.reviewerCandidates(ref, query: hostQuery))
                        .decode(as: PullRequestReviewerCandidateList.self)
                    searched = (hostQuery, list, nil)
                } catch {
                    searched = (hostQuery, nil, Self.failure(error, number: ref.number).1)
                }
                render()
            }
        }
        picker.onPick = { [weak self] key in
            guard let self else { return }
            picker.disabled = true
            if kind == .labels, let c = labels.first(where: { $0.name == key }) {
                self.write("pullRequests.setLabels", { PullRequestPayloads.setLabels($0, labels: [c.name], applied: !c.isApplied) },
                           failure: c.isApplied ? "Could not take \(c.name) off" : "Could not put \(c.name) on") { _ in picker.disabled = false; read() }
            } else if let c = (people + (searched?.list?.candidates ?? [])).first(where: { "\($0.kind):\($0.id)" == key }) {
                self.write("pullRequests.requestReviewers", { PullRequestPayloads.requestReviewers($0, reviewers: [(c.id, c.kind)], requested: !c.isRequested) },
                           failure: c.isRequested ? "Could not take back the review request to \(c.login)" : "Could not ask \(c.login) for a review") { [weak self] ok in
                    picker.disabled = false
                    if ok { self?.toast(c.isRequested ? "Review request to \(c.login) taken back" : "Review requested from \(c.login)", nil, .success) }
                    read()
                }
            }
        }
        picker.present(from: anchor)
        read()
    }

    // MARK: Stack

    /// `pullRequests.stack` once the detail says the host keeps stacks.
    private func loadStack() {
        guard let shell, let ref = reference, let d = detail, d.capabilities.stacks == true, capabilities.has(environmentId, "threadPullRequests") else {
            view.stack = nil
            view.allowsSingleMerge = true
            stackFresh = false
            return
        }
        let supportsActions = d.capabilities.stackActions == true && capabilities.has(environmentId, "pullRequestStackActions")
        stackGeneration += 1
        let gen = stackGeneration
        // 2994 pullRequestStackView (pullRequestStackSnapshot.ts:50-67): a background refresh keeps the last
        // successful read fresh, so the merge and stack actions don't blink out while it runs.
        if stackFresh {
            Task { [weak self] in await self?.readStack(shell: shell, ref: ref, detail: d, supportsActions: supportsActions, gen: gen) }
            return
        }
        view.stackFailed = false
        // `pullRequestStackView`: saved membership stands in while the read is pending or fails; it has no head
        // SHAs, so the stack actions wait for the live read (usePullRequestStack.ts:12-33).
        if view.stack == nil, let saved = PullRequestWriteLogic.savedStack(environmentId.flatMap { Self.savedLinks?($0) } ?? [], reference: ref) {
            view.stackCanMerge = false
            view.stackCanRebase = false
            view.stack = saved
        }
        view.stackNotice = view.stack == nil ? nil : PullRequestWriteLogic.stackNotice(hasData: true, isSuccess: false, isPending: true, error: false)
        view.allowsSingleMerge = PullRequestWriteLogic.allowsSingleMerge(supportsStackActions: supportsActions, hasStack: view.stack != nil, stackPending: true, stackError: false)
        Task { [weak self] in await self?.readStack(shell: shell, ref: ref, detail: d, supportsActions: supportsActions, gen: gen) }
    }

    private func readStack(shell: ShellSession, ref: PullRequestRef, detail d: PullRequestDetail, supportsActions: Bool, gen: Int) async {
        do {
            let value = try await shell.supervisor.request("pullRequests.stack", payload: ref.payload)
            let stack = value == .null ? nil : try value.decode(as: PullRequestStackDetail.self)
            guard stackGeneration == gen else { return }
            stackFresh = true
            view.stackFailed = false
            view.stack = stack
            view.stackNotice = nil
            view.stackCanMerge = supportsActions && PullRequestDetailLogic.can(d, "merge") && !PullRequestDetailLogic.allowedMergeMethods(d).isEmpty
            view.stackCanRebase = supportsActions && d.viewerPermissions.stackRebase == true
            // 5258 PullRequestDetailPanel.tsx:723, 1438, 1457-1461 and 1634-1639 (69d8f4217f #41809).
            let stackAutoMerge = supportsActions && d.capabilities.stackAutoMerge == true
            let checks = PullRequestDetailLogic.effectiveChecksState(d)
            view.stackCanAutoMerge = stackAutoMerge && PullRequestDetailLogic.can(d, "enable-auto-merge") && !PullRequestDetailLogic.allowedMergeMethods(d).isEmpty
            view.stackPrefersAutoMerge = checks != nil && checks != "passing"
            view.stackAutoMergeArmed = stackAutoMerge && d.state == "open" && d.autoMergeEnabled == true
            view.stackCanCancelAutoMerge = stackAutoMerge && PullRequestDetailLogic.can(d, "disable-auto-merge")
            view.allowsSingleMerge = PullRequestWriteLogic.allowsSingleMerge(supportsStackActions: supportsActions, hasStack: stack != nil, stackPending: false, stackError: false)
        } catch {
            guard stackGeneration == gen else { return }
            // A failed refresh is no longer fresh: the stack actions wait for a good read (PullRequestDetailPanel.tsx:1954-1963).
            stackFresh = false
            view.stackFailed = true
            view.stackCanMerge = false
            view.stackCanRebase = false
            view.stackNotice = PullRequestWriteLogic.stackNotice(hasData: view.stack != nil, isSuccess: false, isPending: false, error: true)
            view.allowsSingleMerge = PullRequestWriteLogic.allowsSingleMerge(supportsStackActions: supportsActions, hasStack: view.stack != nil, stackPending: false, stackError: true)
        }
    }

    /// "Merge stack" or "Rebase stack" (PullRequestStackMenu.tsx:76-124).
    private func runStackAction(_ action: String) {
        guard let shell, let ref = reference, let stack = view.stack, let d = detail else { return }
        let method = PullRequestDetailLogic.selectedMergeMethod(PullRequestDetailLogic.allowedMergeMethods(d), preferred: view.preferredMergeMethod)
        guard let payload = PullRequestWriteLogic.stackActionPayload(stack, ref: ref, action: action, mergeMethod: method,
                                                                                shownHeadSha: view.shownHeadSha) else { return }
        view.stackPending = true
        // 5258 PullRequestStackMenu.tsx:128-197 (auto-merge from 69d8f4217f #41809).
        let auto = action == "enable-auto-merge"
        toast(action == "merge" ? "Merging stack..." : auto ? "Enabling stack auto-merge..." : "Rebasing stack...", nil, .info)
        let shown = showing
        Task { [weak self] in
            do {
                _ = try await shell.supervisor.request("pullRequests.runAction", payload: payload)
                self?.toast(action == "merge" ? "Stack merge request completed" : auto ? "Stack auto-merge enabled" : "Stack rebased",
                            action == "merge" ? "GitHub merged the stack or added it to its merge queue."
                                : auto ? "GitHub merges the stack through #\(ref.number) once its requirements are met." : nil, .success)
            } catch {
                // PullRequestStackMenu.tsx (#24118): the host's reason, or what usually stops each action.
                let hint = action != "update-branch"
                    ? "The host refused the merge. Check that you have write access, that the checks it requires have passed, and that the branch is not conflicting."
                    : "The host refused the rebase. A rebase stops at the first commit that does not apply cleanly."
                self?.toast(action == "merge" ? "Could not merge the stack" : auto ? "Could not enable stack auto-merge" : "Could not rebase the stack",
                            PullRequestDetailLogic.readableFailure(Self.failure(error, number: ref.number).1, hint: hint), .error)
            }
            guard let self, self.stillShows(shown) else { return }
            self.view.stackPending = false
            self.onActed?(action)
            self.reload(invalidate: false)
        }
    }

    /// "Cancel stack auto-merge" (5258 PullRequestStackMenu.tsx:199-217): no confirmation and no
    /// loading toast, only a toast when the host refuses.
    private func cancelStackAutoMerge() {
        guard let shell, let ref = reference, let stack = view.stack, !view.stackPending else { return }
        view.stackPending = true
        let payload = PullRequestPayloads.action(ref, action: "disable-auto-merge", stackNumber: stack.number)
        let shown = showing
        Task { [weak self] in
            var failure: Error?
            do { _ = try await shell.supervisor.request("pullRequests.runAction", payload: payload) } catch { failure = error }
            guard let self else { return }
            if self.stillShows(shown) { self.view.stackPending = false }
            self.onActed?("disable-auto-merge")
            if self.stillShows(shown) { self.reload(invalidate: false) }
            if let failure {
                self.toast("Could not cancel stack auto-merge",
                           PullRequestDetailLogic.readableFailure(Self.failure(failure, number: ref.number).1,
                                                                  hint: "The host refused to cancel auto-merge. Refresh and try again."), .error)
            }
        }
    }

    /// A failed read as the unavailable state's title and message (`PullRequestsUnavailableState`).
    nonisolated static func failure(_ error: Error, number: Int, provider: String? = nil) -> (String, String) {
        if let e = error as? RPCClientError, let typed = e.typedError {
            if PullRequestErrors.isNotFound(tag: typed.tag, fields: typed.fields) {
                let term = ChangeRequestTerminology.of(kind: provider)
                return ("\(term.title) #\(number) not found", "It may be an issue rather than a \(term.singular), or this account can't see it.")
            }
            return ("Could not load pull requests", PullRequestErrors.message(tag: typed.tag, fields: typed.fields) ?? typed.message ?? typed.tag)
        }
        if case .status(_, let body?)? = error as? EnvironmentHTTPError {
            var fields: [String: JSONValue] = [:]
            if let r = body.reason { fields["reason"] = .string(r) }
            if let m = body.message { fields["detail"] = .string(m) }
            return ("Could not load pull requests", PullRequestErrors.message(tag: body.tag, fields: fields) ?? body.message ?? body.tag)
        }
        return ("Could not load pull requests", (error as? RPCClientError)?.description ?? "\(error)")
    }
}

/// The thread's pull requests: the right panel's `pull-request` and `pull-requests` tabs, the
/// "Link pull request" dialog, unlinking and watching, the copy shortcuts.
@MainActor
final class ThreadPullRequestsController {
    var openBrowserLink: ((URL) -> Bool)?
    var openIntegratedBrowser: ((URL) -> Void)?
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    let capabilities: PullRequestCapabilities
    private let detail: PullRequestDetailBinding
    /// The open thread (nil on a draft).
    var openThreadId: () -> ThreadId? = { nil }
    /// Add to chat: the review-comment records for the composer beside the panel (#30579).
    var addToChat: (([JSONValue]) -> Void)?
    /// A pull request task for the composer beside the panel (`writeHandoffToComposer`); false when it can't take one.
    var handoff: ((PullRequestHandoff.Task) -> Bool)?
    /// Check out, and Fix or Resolve with no composer beside the panel, in a new thread.
    weak var checkouts: PullRequestCheckoutHandoffs? {
        didSet {
            detail.checkouts = checkouts
            checkouts?.observe(self) { [weak self] in self?.cardKey = nil; self?.sync() }
        }
    }
    private var modal: ModalHost?
    /// The open Link dialog; its fields talk to it weakly, so it is held here while it shows.
    private var linkDialog: LinkPullRequestDialog?
    // ponytail: preview details are cached for the session with no eviction; bound it if long sessions grow
    fileprivate var previewCache: [String: PullRequestDetail] = [:]
    fileprivate var issuePreviewCache: [String: IssueDetail] = [:]
    /// Each environment's `issueTrackers.list`, read the first time a Linear link shows up there.
    // ponytail: kept for the session; read it again when someone connects Linear and a link still won't open
    fileprivate var issueTrackerLists: [String: IssueTrackerConnectionList] = [:]
    fileprivate var trackerListLoads: Set<String> = []
    /// The comment or commit a link names, when it names one (nil inside: the activity doesn't hold it).
    fileprivate var previewSubjectCache: [String: PullRequestLinkSubject?] = [:]
    fileprivate weak var previewAnchor: NSView?
    fileprivate var previewPopup: OpenPopup?

    /// The thread's `issue` tabs (4928 IssueDetailPanel beside a thread).
    private let issueDetail: IssueDetailBinding
    /// Linked issues' states once a detail was read, for the Linked items rows.
    private var issueStates: [String: IssueState] = [:]

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, capabilities: PullRequestCapabilities) {
        self.panel = panel
        issueDetail = IssueDetailBinding(surface: panel.lazyIssueView, environments: environments, capabilities: capabilities)
        self.sidebar = sidebar
        self.environments = environments
        self.capabilities = capabilities
        detail = PullRequestDetailBinding(surface: panel.lazyPullRequestView, environments: environments, capabilities: capabilities)
        detail.toast = { [weak panel] title, message, kind in panel?.toasts.show(ToastView(title: title, message: message, kind: kind)) }
        detail.onStatus = { [weak self] id, tone in self?.panel.pullRequestStatus[id] = tone }
        // `useOpenLink(threadRef)` (PullRequestDetailCrumbs.tsx, PullRequestTimelineTab.tsx, IssueDetailPanel.tsx at 5258):
        // beside a thread, links follow "Open links in"; Cmd or Ctrl still leaves the app.
        let follow: (URL) -> Void = { [weak self] url in if self?.openBrowserLink?(url) != true { NSWorkspace.shared.open(url) } }
        detail.openURL = follow
        issueDetail.openURL = follow
        panel.lazyPullRequestView.set(\.context, .thread)
        // The inner closure's `weak panel` needs the outer one to capture `panel` weakly too, or the panel's own
        // LazyView holds the panel.
        panel.lazyPullRequestView.configure { [weak self, weak panel] view in
            view.onLinkThread = { [weak self] in self?.toggleLinkFromPanel() }
            // `addCommentToChat` (4928 PullRequestDetailPanel.tsx): only beside a thread's composer.
            view.onAddToChat = { [weak self, weak panel] records in
                guard let self, self.addToChat != nil else { return }
                self.addToChat?(records)
                panel?.toasts.show(ToastView(title: "Added to the composer", message: nil, kind: .success))
            }
            // Ask, Explain, Fix findings and Resolve conflicts (4928 PullRequestDetailPanel.tsx:1048-1370) join the composer.
            view.onHandoff = { [weak self] kind in
                guard let self, let d = self.detail.detail else { return }
                let term = ChangeRequestTerminology.of(kind: d.provider).singular
                switch kind {
                case "ask": self.handOff(PullRequestHandoff.ask(d), ask: true, term: term)
                case "explain": self.handOff(PullRequestHandoff.explain(d), ask: true, term: term)
                case "findings": self.handOff(PullRequestHandoff.fixFindings(d, checks: d.checks, inThisThread: true))
                default: self.handOff(PullRequestHandoff.resolveConflicts(d, inThisThread: true))
                }
            }
        }
        panel.onAddPullRequest = { [weak self] in self?.openCurrentPullRequest() }
        panel.lazyLinkedPullRequestsView.configure { [weak self] list in
            list.onOpen = { [weak self] link in self?.open(link) }
            list.onLink = { [weak self] in self?.openLinkDialog() }
            list.onUnlink = { [weak self] link in self?.unlink(link) }
            list.onCopy = { [weak self] url in self?.copy(url, title: "Link copied") }
            list.onOpenExternal = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
            list.onWatch = { [weak self] link, watching in self?.watch(link, watching) }
        }
        MarkdownView.linkHandler = self
        issueDetail.toast = { [weak panel] title, message, kind in panel?.toasts.show(ToastView(title: title, message: message, kind: kind)) }
        issueDetail.onStatus = { [weak self] id, state in
            guard let self else { return }
            self.panel.issueStatus[id] = state
            if let t = self.panel.panelState.surfaces.first(where: { $0.id == id })?.issue {
                self.issueStates[ThreadIssueKey(tracker: t.tracker, host: t.host ?? "", scope: t.scope, key: t.key).normalized] = state
            }
        }
        issueDetail.onOpenPullRequest = { [weak self] target in self?.panel.mutatePanel { $0.openPullRequest(target); return [] } }
        issueDetail.cwd = { [weak self] env, projectId in
            self?.sidebar?.snapshot?.projects.first { $0.id.environmentId == env && $0.id.localId.rawValue == projectId }?.workspaceRoot
        }
        panel.lazyLinkedPullRequestsView.configure { [weak self] list in
            list.onOpenIssue = { [weak self] link in self?.openIssue(link) }
        }
    }

    /// A linked issue opens in the thread's panel (`openIssue(threadRef, link)`, ThreadDetailsIssueRows.tsx:53-56),
    /// only where the server reads issues.
    func openIssue(_ link: ThreadIssueLink) {
        guard let env = thread?.id.environmentId, capabilities.has(env, "issues") else {
            if let u = SafeExternalURL.parse(link.url) { NSWorkspace.shared.open(u) }
            return
        }
        let target = IssueSurfaceTarget(projectId: link.projectId.rawValue, tracker: link.tracker, host: link.host, scope: link.scope,
                                        key: link.key, url: link.url)
        panel.mutatePanel { $0.openIssue(target); return [] }
    }

    fileprivate var thread: ThreadShell? {
        guard let id = openThreadId() else { return nil }
        return sidebar?.snapshot?.threads.first { $0.id == id }
    }

    private var project: ProjectShell? {
        guard let thread else { return nil }
        return sidebar?.snapshot?.projects.first { $0.id == thread.projectId }
    }

    /// The panel changed, the thread changed or its shell moved: availability, tab glyphs and the
    /// active surface's content.
    func sync() {
        guard let thread, let env = thread.id.environmentId else {
            panel.pullRequestAvailable = false
            panel.pullRequestsAvailable = false
            if cardKey != nil { cardKey = nil; panel.lazyDetailsCard.set(\.pullRequestRows, []) }
            detail.clear()
            return
        }
        let links = thread.pullRequests ?? []
        let issues = thread.issues?.values ?? []
        panel.pullRequestsAvailable = capabilities.has(env, "threadPullRequests") && (!ThreadPullRequests.visible(links).isEmpty || !issues.isEmpty)
        panel.pullRequestAvailable = capabilities.has(env, "pullRequests") && panelTarget(thread) != nil
        // Linked snapshots seed the tab glyphs (`resolvePullRequestTabLink`).
        var status = panel.pullRequestStatus
        for surface in panel.panelState.surfaces {
            guard let t = surface.pullRequest else { continue }
            let link = links.first(where: { $0.number == t.number && $0.repository.lowercased() == t.repository.lowercased() })
            // The newest read of it anywhere wins over the link's snapshot (#46815 at 6360).
            let live = t.host.flatMap { PullRequestSummaryStore.shared.summary(host: $0, repository: t.repository, number: t.number) }
                ?? link.flatMap { PullRequestSummaryStore.shared.summary($0) }
            if let live {
                status[surface.id] = PullRequestStateTone(state: live.state, isDraft: live.isDraft)
            } else if let s = link?.snapshot {
                status[surface.id] = PullRequestStateTone(state: s.state.rawValue, isDraft: s.isDraft)
            }
        }
        panel.pullRequestStatus = status
        updateCardRows(thread)
        guard panel.panelState.isOpen, let active = panel.panelState.active else { return }
        switch active {
        case .pullRequest(let target):
            let linked = links.contains { $0.number == target.number && $0.repository.lowercased() == target.repository.lowercased() }
            panel.pullRequestView.linkItemTitle = capabilities.has(env, "threadPullRequests") ? (linked ? "Unlink from this thread" : "Link to this thread") : nil
            detail.show(environmentId: target.environmentId ?? env, target: target)
        case .pullRequests:
            panel.linkedPullRequestsView.onWatch = capabilities.has(env, "threadPullRequestWatch") ? { [weak self] link, w in self?.watch(link, w) } : nil
            // The server refuses new watches on settled, archived and subagent threads (4928 threadPullRequestCompatibility.ts, #29867).
            panel.linkedPullRequestsView.canStartWatch = thread.archivedAt == nil && thread.settledAt == nil
                && thread.settledOverride != .settled && thread.lineage.relationshipToParent != .subagent
            panel.linkedPullRequestsView.set(links, nowMs: TimestampFormat.nowMs())
            panel.linkedPullRequestsView.setIssues(issues, states: issueStates)
        case .issue(let target):
            issueDetail.threadId = thread.id
            issueDetail.threadIssues = { [weak self] in self?.thread?.issues?.values ?? [] }
            issueDetail.show(environmentId: target.environmentId ?? env, target: target)
        default:
            break
        }
    }

    /// Threads whose details card lists every link (`Show N more`).
    private var expandedCards: Set<ThreadId> = []
    private var expandedIssueCards: Set<ThreadId> = []
    /// Linked issues' `issues.detail` for the card rows, per normalized issue key, for the current thread.
    private var cardIssues: [String: IssueDetail] = [:]
    private var cardIssuesTried: Set<String> = []
    private var cardKey: String?

    /// The details card's pull request rows (ThreadDetailsPrRows.tsx, ThreadDetailsPrRow.tsx): the
    /// current link as "#n: title" in its state's glyph and tone, then the rest of the thread's links
    /// while expanded. Each opens its pull request in the right panel.
    /// A watched link's eye stops the watch (ThreadDetailsPrRows.tsx:77-93); the server ends a watch
    /// when the pull request closes, so only an open one shows it.
    /// Once the host answers, a row reads the pull request's detail and checks (ThreadDetailsPrRow.tsx:119-150)
    /// and shows the second line (`cardRow`).
    // ponytail: read once per thread visit; T3 refreshes an open pull request every 10 minutes and its
    // checks while they run (useLiveRefresh, usePullRequestChecksRefresh). Add a refresh when stale rows show up
    private var cardDetails: [String: PullRequestDetail] = [:]
    private var cardDetailsTried: Set<String> = []
    private var cardDetailsThread: ThreadId?
    /// The action each row is running, so a detail that moves mid-request keeps its pending label (#38517).
    private var cardActionPending: [String: String] = [:]

    /// `ThreadDetailsPrRow`'s reference: the project on the link's host that reads it (`findProjectOnChangeRequestHost`).
    private func cardReference(_ link: ThreadPullRequestLink, env: String) -> PullRequestRef? {
        guard capabilities.has(env, "pullRequests"), let parsed = ChangeRequestURL.parse(link.url) else { return nil }
        let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }
        guard let project = projects.first(where: { $0.repositoryIdentity?.owns(parsed) == true })
                ?? projects.first(where: { $0.repositoryIdentity?.pullRequestHost == parsed.host }) else { return nil }
        return PullRequestRef(projectId: project.id.localId.rawValue, host: link.host, repository: link.repository, number: link.number)
    }

    private func loadCardDetail(_ link: ThreadPullRequestLink, env: String) {
        let key = link.key.id
        guard cardDetails[key] == nil, !cardDetailsTried.contains(key), let ref = cardReference(link, env: env) else { return }
        cardDetailsTried.insert(key)
        let checks = capabilities.has(env, "pullRequestChecks")
        let thread = cardDetailsThread
        Task { [weak self] in
            guard let self else { return }
            var payload = ref.json
            payload["allowStale"] = .bool(false)
            guard var d = try? await self.environments.request(env, "pullRequests.detail", .object(payload)).decode(as: PullRequestDetail.self) else { return }
            if checks, let c = try? await self.environments.request(env, "pullRequests.checks", ref.payload).decode(as: PullRequestChecks.self) { d.apply(c) }
            // A reply that lands after a thread switch belongs to the old thread's map, which is gone.
            guard self.cardDetailsThread == thread else { return }
            self.cardDetails[key] = d
            PullRequestSummaryStore.shared.observe(d, host: link.host)
            self.cardKey = nil
            self.sync()
        }
    }

    /// `usePullRequestActionRunner` for the row's Ready and Merge: `pullRequests.runAction`, then a fresh read.
    private func runCardAction(_ link: ThreadPullRequestLink, env: String, action: String, mergeMethod: String?) {
        guard let ref = cardReference(link, env: env), cardActionPending[link.key.id] == nil else { return }
        cardActionPending[link.key.id] = action
        cardKey = nil
        sync()
        let thread = cardDetailsThread
        let provider = cardDetails[link.key.id]?.provider
        // The row shows no diff, so a merge lands the head it had (ThreadDetailsPrRow.tsx at 5258, #41761).
        let pin = PullRequestDetailLogic.mergeHeadPin(action, cardDetails[link.key.id]?.headSha)
        Task { [weak self] in
            guard let self else { return }
            let ok = (try? await self.environments.request(env, "pullRequests.runAction",
                                                            PullRequestPayloads.action(ref, action: action, mergeMethod: mergeMethod, expectedHeadSha: pin))) != nil
            self.cardActionPending[link.key.id] = nil
            self.panel.toasts.show(ToastView(title: ok ? PullRequestDetailLogic.actionSuccess(action, provider: provider) : PullRequestDetailLogic.actionFailure(action, provider: provider), kind: ok ? .success : .error))
            guard self.cardDetailsThread == thread else { return }
            self.cardDetails[link.key.id] = nil
            self.cardDetailsTried.remove(link.key.id)
            self.cardKey = nil
            self.sync()
        }
    }

    /// `handOff` (ThreadDetailsPrRow.tsx:205-215, PullRequestDetailPanel.tsx:1048-1059): the task joins
    /// the composer beside the panel, with the toast T3 shows.
    func handOff(_ task: PullRequestHandoff.Task, ask: Bool = false, term: String = "pull request") {
        guard handoff?(task) == true else {
            panel.toasts.show(ToastView(title: "Unable to add to the composer", message: "The composer is busy; try again once it is ready.", kind: .error))
            return
        }
        let message = !ask ? "The task is in the composer. Read it over, then send."
            : task.prompt.isEmpty ? "The \(term) is in the composer. Type your question, then send." : "The question is in the composer. Read it over, then send."
        panel.toasts.show(ToastView(title: "Added to the composer", message: message, kind: .success))
    }

    /// The two-line row (ThreadDetailsPrRow.tsx:434-476): the title, then `#n`, the checks, the watch eye
    /// and the one action that unblocks the merge next. Nil when the host has not answered or the second
    /// line would be empty, so the row stays the one-line link.
    private func cardRow(_ link: ThreadPullRequestLink, env: String, watching: Bool, open: @escaping @MainActor @Sendable () -> Void) -> NSView? {
        guard let d = cardDetails[link.key.id] else { return nil }
        let conflicting = d.mergeability == "conflicting"
        let rollup = PullRequestDetailLogic.checksState(d.checks)
        let showChecks = rollup != nil && !conflicting && !d.isDraft
        // A running Ready or Merge keeps its row action until the request finishes (ThreadDetailsPrRow.tsx:186-189 at 4928).
        let running = cardActionPending[link.key.id]
        let action = running == "ready" || running == "merge" ? running : PullRequestDetailLogic.threadPanelAction(d)
        let watching = watching && d.state == "open"
        guard showChecks || action != nil || watching else { return nil }
        let r = ThreadDetailsPrRowView()
        let tone = PullRequestStateTone(state: d.state, isDraft: d.isDraft)
        r.open.icons = [PullRequestStyle.icon(tone).definition]
        r.open.iconColor = PullRequestStyle.color(tone)
        r.title = d.title
        r.open.setAccessibilityLabel(link.url)
        r.open.action = open
        r.numberText = "#\(link.number)"
        r.checks.isHidden = !showChecks
        if showChecks, let rollup {
            let (icon, color) = PullRequestStyle.checksState(rollup)
            r.checks.icon = icon.definition
            r.checks.iconColor = color
            // The `summary` variant at 6360 (PullRequestChecksPopover.tsx, #53571): the summary, and a spinner while
            // checks run with none awaiting action. Redesign keeps the count.
            if r.checks.isChecksPart {
                r.checks.text = PullRequestDetailLogic.summarizeChecks(d.checks)
                let spins = rollup == "pending" && !d.checks.contains { $0.status == "action-required" }
                r.checks.spinnerColor = spins ? PullRequestStyle.checkStatus("pending").color : nil
            } else {
                r.checks.text = PullRequestDetailLogic.checksCountLabel(d.checks)
            }
            r.checks.setAccessibilityLabel("Open checks: \(PullRequestDetailLogic.summarizeChecks(d.checks))")
            r.checks.action = { [weak r] in
                guard let anchor = r?.checks else { return }
                let view = PullRequestChecksPopoverView(checksState: rollup, summary: PullRequestDetailLogic.summarizeChecks(d.checks), body: .checks(d.checks))
                view.onOpenURL = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
                _ = view.present(from: anchor)
            }
        }
        r.watch.isHidden = !watching
        r.watch.setAccessibilityLabel("Stop watching #\(link.number)")
        r.watch.action = { [weak self] in self?.watch(link, false) }
        let pending = running != nil
        let method = PullRequestDetailLogic.selectedMergeMethod(PullRequestDetailLogic.allowedMergeMethods(d), preferred: "merge")
        r.action.isHidden = action == nil
        switch action {
        case "resolve", "fix":
            // Beside the thread's composer the task joins it (ThreadDetailsPrRow.tsx:205-249, 393-436).
            let resolve = action == "resolve"
            r.action.text = resolve ? "Resolve" : "Fix"
            r.action.tone = .destructive
            let here = handoff != nil
            r.action.suffix = here ? nil : IconName.arrowUpRight.definition
            r.action.tooltipText = resolve
                ? (here ? "Resolve the conflicts in this thread" : "Check the branch out and resolve the conflicts in a new thread")
                : (here ? "Fix the failing checks in this thread" : "Fix the failing checks in a new thread")
            // Off a composer the task goes to a new thread on the checkout (`handOff`, ThreadDetailsPrRow.tsx:212-223 at 6316).
            r.action.isEnabled = here || (checkouts != nil && checkouts?.running == nil)
            r.action.action = { [weak self] in
                guard let self else { return }
                let task = resolve ? PullRequestHandoff.resolveConflicts(d, inThisThread: here) : PullRequestHandoff.fixChecks(d, inThisThread: here)
                if here { self.handOff(task) } else { self.checkouts?.startHandoff(resolve ? "conflicts" : "findings", .init(environmentId: env, detail: d), task: task) }
            }
        case "ready":
            r.action.text = pending ? "Marking..." : "Ready"
            r.action.tone = .primary
            r.action.tooltipText = "Mark this \(ChangeRequestTerminology.of(kind: d.provider).singular) as ready for review"
            r.action.isEnabled = !pending
            r.action.action = { [weak self] in self?.runCardAction(link, env: env, action: "ready", mergeMethod: nil) }
        case "merge":
            r.action.text = pending ? "Merging..." : "Merge"
            r.action.tone = .primary
            r.action.tooltipText = "Merge this \(ChangeRequestTerminology.of(kind: d.provider).singular) (\(method))"
            r.action.isEnabled = !pending
            r.action.action = { [weak self] in
                guard let self, let window = self.panel.window else { return }
                let dialog = DialogView(kind: .alertDialog, title: "Merge \(ChangeRequestTerminology.of(kind: d.provider).singular)?", message: "This merges #\(link.number) using \(method).")
                let cancel = ButtonView("Cancel", variant: .outline, size: .sm)
                let go = ButtonView("Merge", variant: .default, size: .sm)
                dialog.footerButtons = [cancel, go]
                let host = ModalHost.present(dialog, in: window)
                cancel.action = { host.close() }
                go.action = { [weak self] in host.close(); self?.runCardAction(link, env: env, action: "merge", mergeMethod: method) }
            }
        default:
            break
        }
        return r
    }

    private func updateCardRows(_ thread: ThreadShell) {
        let links = ThreadPullRequests.visible(thread.pullRequests ?? [])
        let current = ThreadPullRequests.current(links)
        let expanded = expandedCards.contains(thread.id)
        if cardDetailsThread != thread.id {
            cardDetailsThread = thread.id
            cardDetails = [:]
            cardDetailsTried = []
            cardIssues = [:]
            cardIssuesTried = []
        }
        let env = thread.id.environmentId ?? ""
        let shown = current.map { current in [current] + (expanded ? ThreadPullRequests.lines(links).map(\.link).filter { $0.key.id != current.key.id } : []) } ?? []
        for link in shown { loadCardDetail(link, env: env) }
        // The capability can arrive after the first rows.
        let canWatch = thread.id.environmentId.map { capabilities.has($0, "threadPullRequestWatch") } ?? false
        let key = "\(thread.id.rawValue)|\(expanded)|" + links.map { "\($0.key.id):\($0.snapshot?.state.rawValue ?? "-"):\($0.snapshot?.isDraft == true):\($0.snapshot?.title ?? ""):\($0.watch != nil)" }.joined(separator: ",")
            + "|\(thread.linkedPullRequest?.url ?? "")|\(canWatch)|\(expandedIssueCards.contains(thread.id))|"
            + (thread.issues?.values ?? []).map { "\($0.issueKey.normalized):\($0.title)" }.joined(separator: ",")
        guard key != cardKey else { return }
        cardKey = key
        func row(number: Int, title: String?, state: PullRequestState?, isDraft: Bool, link: ThreadPullRequestLink? = nil,
                 open: @escaping @MainActor @Sendable () -> Void) -> NSView {
            if let link, let detailed = cardRow(link, env: env, watching: canWatch && link.watch != nil, open: open) { return detailed }
            let r = DetailsRowControl(kind: .row)
            if let link, canWatch, link.watch != nil, (state ?? .open) == .open {
                let eye = PullRequestWatchToggle(number: number)
                eye.action = { [weak self] in self?.watch(link, false) }
                r.secondary = eye
            }
            let tone = state.map { PullRequestStateTone(state: $0.rawValue, isDraft: isDraft) }
            r.icons = [(tone.map(PullRequestStyle.icon) ?? .gitPullRequestArrow).definition]
            r.iconColor = tone.map(PullRequestStyle.color)
            r.text = "#\(number)" + (title.map { ": \($0)" } ?? "")
            r.setAccessibilityLabel(r.text)
            r.action = open
            return r
        }
        // `useLinkedPullRequestStatus` (#46815 at 6360): the newest read over the saved snapshot.
        func linkRow(_ link: ThreadPullRequestLink, open: @escaping @MainActor @Sendable () -> Void) -> NSView {
            let s = PullRequestSummaryStore.merged(link, summary: PullRequestSummaryStore.shared.summary(link))
            return row(number: link.number, title: s?.title, state: s.flatMap { PullRequestState(rawValue: $0.state) },
                       isDraft: s?.isDraft ?? false, link: link, open: open)
        }
        var rows: [NSView] = []
        if let current {
            rows.append(linkRow(current) { [weak self] in self?.open(current) })
            let rest = ThreadPullRequests.lines(links).map(\.link).filter { $0.key.id != current.key.id }
            if !rest.isEmpty {
                // The toggle stays above the rows it reveals, so it folds them without a scroll (f0378d9fbf).
                rows.append(moreToggle(expanded: expanded, remaining: rest.count) { [weak self] in
                    guard let self else { return }
                    if self.expandedCards.contains(thread.id) { self.expandedCards.remove(thread.id) } else { self.expandedCards.insert(thread.id) }
                    self.sync()
                })
                if expanded {
                    for link in rest {
                        rows.append(linkRow(link) { [weak self] in self?.open(link) })
                    }
                }
            }
        } else if let legacy = thread.linkedPullRequest {
            rows.append(row(number: legacy.number, title: nil, state: nil, isDraft: false) { [weak self] in self?.openCurrentPullRequest() })
        }
        rows += issueCardRows(thread, env: env)
        panel.lazyDetailsCard.set(\.pullRequestRows, rows)
    }

    /// `ThreadDetailsMoreButton` (ThreadDetailsControl.tsx:112-141 at 5258): a muted ghost row with
    /// `ChevronDownIcon` or `ChevronUpIcon`, "Show N more" or "Show less".
    private func moreToggle(expanded: Bool, remaining: Int, toggle: @escaping @MainActor @Sendable () -> Void) -> NSView {
        let r = DetailsRowControl(kind: .row)
        r.icons = [(expanded ? IconName.chevronUp : .chevronDown).definition]
        r.text = expanded ? "Show less" : "Show \(remaining) more"
        r.setAccessibilityExpanded(expanded)
        r.action = toggle
        return r
    }

    /// `ThreadDetailsIssueRows` compact (ThreadDetailsIssueRows.tsx:147-190 at 5258, #39232, #42771): the
    /// first linked issue, the rest only while expanded, then the toggle. Each shown row reads its
    /// `issues.detail` for the state glyph, the live title and the comment count, on servers with issues.
    private func issueCardRows(_ thread: ThreadShell, env: String) -> [NSView] {
        let links = thread.issues?.values ?? []
        guard let first = links.first else { return [] }
        let expanded = expandedIssueCards.contains(thread.id)
        let shown = expanded ? links : [first]
        let reads = capabilities.has(env, "issues")
        func row(_ link: ThreadIssueLink) -> NSView {
            let key = link.issueKey.normalized
            if reads { loadCardIssue(link, env: env) }
            let d = cardIssues[key]
            let state = d?.state
            let r = ThreadDetailsIssueRowView()
            r.set(displayKey: link.displayKey, title: d?.title ?? link.title,
                  trackerIcon: IssueListLogic.trackerIcon(link.tracker), trackerName: IssueListLogic.providerName(link.tracker),
                  stateIcon: state.map(IssueListLogic.icon), stateColor: state.map(IssueListLogic.color), stateName: state?.name,
                  commentCount: d?.commentCount ?? 0, assignees: d?.assignees ?? [])
            r.open.action = { [weak self] in self?.openIssue(link) }
            return r
        }
        var rows = shown.map(row)
        if links.count > 1 {
            rows.append(moreToggle(expanded: expanded, remaining: links.count - 1) { [weak self] in
                guard let self else { return }
                if self.expandedIssueCards.contains(thread.id) { self.expandedIssueCards.remove(thread.id) } else { self.expandedIssueCards.insert(thread.id) }
                self.cardKey = nil
                self.sync()
            })
        }
        return rows
    }

    private func loadCardIssue(_ link: ThreadIssueLink, env: String) {
        let key = link.issueKey.normalized
        guard cardIssues[key] == nil, !cardIssuesTried.contains(key) else { return }
        cardIssuesTried.insert(key)
        let thread = cardDetailsThread
        Task { [weak self] in
            guard let self, let d = try? await self.environments.request(env, "issues.detail", .object(link.ref.json)).decode(as: IssueDetail.self) else { return }
            guard self.cardDetailsThread == thread else { return }
            self.cardIssues[key] = d
            self.cardKey = nil
            self.sync()
        }
    }

    /// `threadPullRequestPanelTarget`: the current link, else the legacy link or the branch's PR.
    private func panelTarget(_ thread: ThreadShell) -> PullRequestSurfaceTarget? {
        let projectId = thread.projectId.localId.rawValue
        if let current = ThreadPullRequests.current(thread.pullRequests ?? []) {
            let projectForLink = ChangeRequestURL.parse(current.url).flatMap { link in
                sidebar?.snapshot?.projects.first { $0.id.environmentId == thread.id.environmentId && $0.repositoryIdentity?.owns(link) == true }
            }
            return PullRequestSurfaceTarget(projectId: projectForLink?.id.localId.rawValue ?? projectId, host: current.host,
                                            repository: current.repository, number: current.number, url: current.url)
        }
        if let legacy = thread.linkedPullRequest ?? thread.shownBranchPullRequest {
            return PullRequestSurfaceTarget(projectId: legacy.projectId.rawValue, repository: legacy.repository, number: legacy.number, url: legacy.url)
        }
        return nil
    }

    /// "Pull request" from the + menu: the thread's current pull request.
    func openCurrentPullRequest() {
        guard let thread, let target = panelTarget(thread) else { return }
        panel.mutatePanel { $0.openPullRequest(target); return [] }
    }

    /// Proactive panels' pull request side (ChatView.tsx:5707-5800): the key is every visible link while the
    /// thread's pull requests surface is available, else the current link, and nil until the environment's
    /// capabilities are known (`shouldDeferLink`). Several links, no persisted link, or no pull request
    /// support open the list; one link opens itself.
    func proactiveKey(_ thread: ThreadShell) -> String? {
        guard let env = thread.id.environmentId else { return nil }
        guard capabilities.known(env) else { capabilities.load(env); return nil }
        let visible = ThreadPullRequests.visible(thread.pullRequests ?? [])
        if capabilities.has(env, "threadPullRequests"), !visible.isEmpty {
            return visible.map { "\($0.host)|\($0.repository.lowercased())|\($0.number)" }.sorted().joined(separator: ",")
        }
        return (thread.linkedPullRequest ?? thread.shownBranchPullRequest).map { "\($0.projectId):\($0.repository):\($0.number)" }
    }

    func openProactive() {
        guard let thread, let env = thread.id.environmentId else { return }
        let visible = ThreadPullRequests.visible(thread.pullRequests ?? [])
        let listAvailable = capabilities.has(env, "threadPullRequests") && !visible.isEmpty
        let supports = capabilities.has(env, "pullRequests")
        if listAvailable, visible.count > 1 || thread.linkedPullRequest == nil || !supports {
            panel.mutatePanel { $0.open(.pullRequests); return [] }
        } else if supports {
            openCurrentPullRequest()
        }
    }

    /// `shouldRetargetThreadPullRequestPanel` (ChatView.logic.ts:150-166): the panel follows a changed link
    /// only while it still shows the previous one. This runs with proactive panels off too.
    func followLink(from previous: ThreadLinkedPullRequest?, to current: ThreadLinkedPullRequest?) {
        guard let previous, let current, case .pullRequest(let shown)? = panel.panelState.active, panel.panelState.isOpen,
              previous.projectId != current.projectId || previous.repository.lowercased() != current.repository.lowercased()
                || previous.number != current.number,
              shown.projectId == previous.projectId.rawValue, shown.repository.lowercased() == previous.repository.lowercased(),
              shown.number == previous.number else { return }
        openCurrentPullRequest()
    }

    /// A linked pull request clicked: the panel when a project here reads its repository
    /// (`useOpenChangeRequestLink`), the browser otherwise.
    func open(_ link: ThreadPullRequestLink) {
        if !ClientSettingsStore.shared.current.bool("pullRequestLinksOpenInApp")
            || NSApp.currentEvent?.buttonNumber == 2 {
            if let url = SafeExternalURL.parse(link.url) { NSWorkspace.shared.open(url) }
            return
        }
        guard let thread, let env = thread.id.environmentId, capabilities.has(env, "pullRequests"),
              let parsed = ChangeRequestURL.parse(link.url) else {
            if let u = SafeExternalURL.parse(link.url) { NSWorkspace.shared.open(u) }
            return
        }
        let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }
        let project = projects.first { $0.repositoryIdentity?.owns(parsed) == true }
            ?? projects.first { $0.repositoryIdentity?.pullRequestHost == parsed.host }
            ?? self.project
        guard let project else { if let u = SafeExternalURL.parse(link.url) { NSWorkspace.shared.open(u) }; return }
        panel.mutatePanel {
            $0.openPullRequest(PullRequestSurfaceTarget(projectId: project.id.localId.rawValue, host: link.host, repository: link.repository,
                                                        number: link.number, url: link.url))
            return []
        }
    }

    /// The URL of the pull request the panel shows, for `thread.copyReference`.
    var openPanelPullRequestURL: String? {
        guard panel.panelState.isOpen, let target = panel.panelState.active?.pullRequest else { return nil }
        return detail.detail?.url ?? target.url
    }

    private func terminology(for url: String) -> ChangeRequestTerminology {
        if let loaded = detail.detail, loaded.url == url { return .of(kind: loaded.provider) }
        let identity = ChangeRequestURL.parse(url).flatMap { parsed in
            sidebar?.snapshot?.projects.first { $0.repositoryIdentity?.owns(parsed) == true }?.repositoryIdentity
        }
        return .of(kind: identity?.provider)
    }

    /// `resolveThreadReferenceCopyTarget` (shared/threadReference.ts:13-40).
    func copyReferenceTarget(threadId: String) -> (value: String, title: String) {
        let url = openPanelPullRequestURL ?? ThreadPullRequests.current(thread?.pullRequests ?? [])?.url ?? thread?.linkedPullRequest?.url
        return url.map { ($0, "\(terminology(for: $0).shortLabel) link copied") } ?? (threadId, "Thread ID copied")
    }

    /// `pullRequest.copyNumber` while a pull request tab is active (PullRequestDetailPanel.tsx:745-760).
    func copyNumber() -> Bool {
        guard panel.window != nil, panel.panelState.isOpen, let target = panel.panelState.active?.pullRequest else { return false }
        copy("#\(target.number)", title: "\(terminology(for: detail.detail?.url ?? target.url ?? "").shortLabel) number copied")
        return true
    }

    // MARK: Linking

    /// The detail's ⋯ "Link to this thread" / "Unlink from this thread".
    private func toggleLinkFromPanel() {
        guard let thread, let target = panel.panelState.active?.pullRequest, let d = detail.detail else { return }
        if let link = (thread.pullRequests ?? []).first(where: { $0.number == target.number && $0.repository.lowercased() == target.repository.lowercased() }) {
            unlink(link)
        } else if let parsed = ChangeRequestURL.parse(d.url) {
            change(thread: thread, resolved: LinkPullRequestLogic.Resolved(host: parsed.host, repository: parsed.repository, number: parsed.number, url: d.url), link: true) { _ in }
        }
    }

    /// "Link pull request to thread" (LinkPullRequestDialog.tsx).
    func openLinkDialog() {
        guard modal == nil, let thread, let env = thread.id.environmentId, let window = panel.window else { return }
        let multiple = capabilities.has(env, "threadPullRequests")
        guard multiple || capabilities.has(env, "threadPullRequestLinking") else {
            panel.toasts.show(ToastView(title: "Linking pull requests is not available on this server", kind: .error))
            return
        }
        var own: LinkPullRequestLogic.Project?
        if let identity = project?.repositoryIdentity, let host = identity.pullRequestHost,
           let repository = identity.displayName ?? identity.owner.flatMap({ o in identity.name.map { "\(o)/\($0)" } }) {
            own = LinkPullRequestLogic.Project(host: host, repository: repository, kind: identity.provider)
        }
        let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }
        // `canLinkChangeRequest`: any link in `multiple` mode, a matching project in `single`.
        let canLink: (ChangeRequestURL.Link) -> Bool = { link in multiple || projects.contains { $0.repositoryIdentity?.owns(link) == true } }
        let dialog = LinkPullRequestDialog(project: own, canLink: canLink)
        let host = ModalHost.present(dialog.dialog, in: window)
        host.thread = thread.id
        host.onDismiss = { [weak self] in self?.modal = nil; self?.linkDialog = nil }
        linkDialog = dialog
        modal = host
        dialog.cancel.action = { host.close() }
        dialog.onSubmit = { [weak self, weak dialog] resolved in
            guard let self, let dialog else { return }
            dialog.pending = true
            self.change(thread: thread, resolved: resolved, link: true) { error in
                dialog.pending = false
                if let error { dialog.submitError = error } else { host.close() }
            }
        }
        // T3 3814 PullRequestThreadDialog.tsx:194-203 focuses and selects each opened form.
        DispatchQueue.main.async { window.makeFirstResponder(dialog.input); (window.firstResponder as? NSTextView)?.selectAll(nil) }
    }

    /// `linkCheckoutPullRequest` (ChatView.tsx:1559-1563 at 6360): a draft's checked-out pull request links to the
    /// thread its first send started. A failure only logs, as T3's does.
    func linkCheckout(_ url: String, to threadId: ThreadId) {
        guard let parsed = ChangeRequestURL.parse(url) else { return }
        change(threadId: threadId, resolved: LinkPullRequestLogic.Resolved(host: parsed.host, repository: parsed.repository, number: parsed.number, url: url),
               link: true) { error in if let error { NSLog("Failed to link the checked-out pull request: %@", error) } }
    }

    fileprivate func change(thread: ThreadShell, resolved: LinkPullRequestLogic.Resolved, link: Bool, done: @escaping (String?) -> Void) {
        change(threadId: thread.id, resolved: resolved, link: link, done: done)
    }

    /// `changeLink` (usePullRequestLinking.ts:84-111) through the command the server advertises.
    private func change(threadId scoped: ThreadId, resolved: LinkPullRequestLogic.Resolved, link: Bool, done: @escaping (String?) -> Void) {
        guard let env = scoped.environmentId else { return }
        let key = ThreadPullRequestKey(host: resolved.host, repository: resolved.repository, number: resolved.number).normalized
        let threadId = scoped.localId.rawValue
        let payload: JSONValue
        if capabilities.has(env, "threadPullRequests") {
            payload = link ? PullRequestPayloads.link(threadId: threadId, key: key, url: resolved.url) : PullRequestPayloads.unlink(threadId: threadId, key: key)
        } else {
            let parsed = ChangeRequestURL.parse(resolved.url)
            let legacy = parsed.flatMap { p in (sidebar?.snapshot?.projects ?? []).first { $0.id.environmentId == env && $0.repositoryIdentity?.owns(p) == true } }
            guard !link || legacy != nil else { done("The pull request is not available in this environment."); return }
            payload = PullRequestPayloads.legacyLink(threadId: threadId, projectId: link ? legacy?.id.localId.rawValue : nil,
                                                     repository: legacy?.repositoryIdentity?.pullRequestRepository ?? resolved.repository,
                                                     number: resolved.number, url: resolved.url)
        }
        let term = terminology(for: resolved.url).singular
        Task { [weak self] in
            do {
                _ = try await self?.environments.dispatch(scoped, payload)
                done(nil)
            } catch {
                done((error as? RPCClientError)?.description ?? "Could not link the \(term).")
            }
        }
    }

    func unlink(_ link: ThreadPullRequestLink) {
        guard let thread else { return }
        let term = terminology(for: link.url).singular
        change(thread: thread, resolved: LinkPullRequestLogic.Resolved(host: link.host, repository: link.repository, number: link.number, url: link.url),
               link: false) { [weak self] error in
            if let error { self?.panel.toasts.show(ToastView(title: "Could not unlink the \(term)", message: error, kind: .error)) }
        }
    }

    /// `thread.pull-request.watch`.
    private func watch(_ link: ThreadPullRequestLink, _ watching: Bool) {
        guard let thread else { return }
        let payload = JSONValue.object(["type": .string("thread.pull-request.watch"), "commandId": .string(ThreadCommands.newCommandId()),
                                        "threadId": .string(thread.id.localId.rawValue), "host": .string(link.host),
                                        "repository": .string(link.repository), "number": .number(Double(link.number)),
                                        "watching": .bool(watching)])
        Task { [weak self] in
            do { _ = try await self?.environments.dispatch(thread.id, payload) } catch {
                self?.panel.toasts.show(ToastView(title: watching ? "Could not watch the pull request" : "Could not stop watching", kind: .error))
            }
        }
    }

    private func copy(_ text: String, title: String) {
        NSPasteboard.general.clearContents()
        // 4928 dropped routine success toasts (#36527); `title` stays for the failure.
        if !NSPasteboard.general.setString(text, forType: .string) {
            panel.toasts.show(ToastView(title: "Failed to copy", message: title.replacingOccurrences(of: " copied", with: ""), kind: .error))
        }
    }

    func registerShortcuts(_ shortcuts: Shortcuts) {
        shortcuts.on("pullRequest.copyNumber") { [weak self] call in
            guard let self else { return false }
            if call.isRepeat { return self.panel.panelState.active?.pullRequest != nil }
            return self.copyNumber()
        }
    }
}

// MARK: - Links in Markdown (ChatMarkdown.tsx:2486-2530, 2955-3125; PullRequestLinkPreview.tsx)

extension ThreadPullRequestsController: MarkdownLinkHandler {
    /// `resolvePullRequestPreviewTarget` for the open thread's environment.
    private func previewTarget(_ url: URL) -> (env: String, ref: PullRequestRef)? {
        guard let thread, let env = thread.id.environmentId else { return nil }
        let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }.map { (id: $0.id.localId.rawValue, identity: $0.repositoryIdentity) }
        guard var ref = PullRequestWriteLogic.previewTarget(url: url.absoluteString, pullRequestsEnabled: capabilities.has(env, "pullRequests"), projects: projects) else { return nil }
        if !capabilities.has(env, "threadPullRequests") { ref.host = nil }
        return (env, ref)
    }

    func openLink(_ url: URL, from markdown: MarkdownView) {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        openChatLink(url, modified: modifiers.contains(.command) || modifiers.contains(.control))
    }

    /// A chat link (and an HTML render's link, BrowserDocumentFrame.tsx in 3105): Cmd or Ctrl goes to the system
    /// browser, a pull request or an issue opens in the panel, anything else follows "Open links in".
    func openChatLink(_ url: URL, modified: Bool) {
        let env = thread?.id.environmentId
        if modified { SystemBrowser.open(url, env); return }
        if ClientSettingsStore.shared.current.bool("pullRequestLinksOpenInApp"), openCommitLink(url) { return }
        // A pull request a project here reads opens in the panel (`useOpenChangeRequestLink`).
        if ClientSettingsStore.shared.current.bool("pullRequestLinksOpenInApp"), let target = previewTarget(url) {
            panel.mutatePanel {
                $0.openPullRequest(PullRequestSurfaceTarget(environmentId: target.env, projectId: target.ref.projectId, host: target.ref.host,
                                                            repository: target.ref.repository, number: target.ref.number, url: url.absoluteString))
                return []
            }
            return
        }
        // A Linear link waits for the environment's tracker bindings once, then opens as below.
        if let env, needsTrackerList(url, env: env) {
            loadTrackerList(env) { [weak self] in self?.openChatLink(url, modified: false) }
            return
        }
        // `useOpenIssueLink` (lib/openIssueLink.ts:21-91 at 5258, #41945): an issue a project here reads opens beside the
        // thread, from the chat and from an HTML render alike.
        if let target = issuePreviewTarget(url) {
            let ref = target.ref
            panel.mutatePanel {
                $0.openIssue(IssueSurfaceTarget(projectId: ref.projectId, tracker: ref.tracker, host: ref.host, scope: ref.scope,
                                                key: ref.key, url: url.absoluteString))
                return []
            }
            return
        }
        if openBrowserLink?(url) != true { SystemBrowser.open(url, env) }
    }

    /// Only the newest commit link waiting on its lookup may open (`takeLatestDeferredLinkOpen`).
    private static var commitLinkOpen = 0

    /// A commit of the thread's repository opens in the Diff tab when the workspace has it (openPullRequestLink.ts
    /// at 6360, #47806, #48573). A side chat's links land here on its host's panel. True when the link was taken.
    private func openCommitLink(_ url: URL) -> Bool {
        guard let thread, let env = thread.id.environmentId, let project, let identity = project.repositoryIdentity,
              let provider = identity.provider, let commit = ChangeRequestURL.parseCommit(url.absoluteString, provider: provider),
              identity.owns(commit.repositoryLink) else { return false }
        let cwd = thread.worktreePath ?? project.workspaceRoot
        let baseRef = (UserDefaults.standard.dictionary(forKey: "t3code.diffBranchBaseRefs") as? [String: String])?[thread.id.rawValue]
        let whitespace = ClientSettingsStore.shared.current.bool("diffIgnoreWhitespace")
        Self.commitLinkOpen += 1
        let open = Self.commitLinkOpen, threadId = thread.id
        Task { [weak self] in
            let preview = try? await self?.environments.request(env, ReviewDiffPreview.method,
                ReviewDiffPreview.input(cwd: cwd, commitSha: commit.sha, baseRef: baseRef, ignoreWhitespace: whitespace)).decode(as: ReviewDiffPreview.self)
            // Leaving the thread, or a newer link, cancels this one for good.
            guard let self, Self.commitLinkOpen == open, self.thread?.id == threadId else { return }
            if preview?.sources.contains(where: { $0.kind == "commit" && $0.headRef?.lowercased() == commit.sha }) == true {
                self.panel.mutatePanel { $0.open(.diff); return [] }
                self.panel.lazyDiffPanel.view.selectGitScope(.commit(commit.sha))
                return
            }
            // ponytail: no "This commit is not in the thread's workspace" toast; the link follows "Open links in" instead
            if let target = self.previewTarget(url) {
                self.panel.mutatePanel {
                    $0.openPullRequest(PullRequestSurfaceTarget(environmentId: target.env, projectId: target.ref.projectId, host: target.ref.host,
                                                                repository: target.ref.repository, number: target.ref.number, url: url.absoluteString))
                    return []
                }
            } else if self.openBrowserLink?(url) != true { SystemBrowser.open(url, env) }
        }
        return true
    }

    /// `showExternalLinkContextMenu` with Link to thread or Unlink from thread for a pull request URL.
    func showLinkMenu(_ url: URL, event: NSEvent, in view: NSView, from markdown: MarkdownView) {
        let href = url.absoluteString
        var action: String?
        if let thread, let env = thread.id.environmentId, let parsed = ChangeRequestURL.parse(href) {
            let multiple = capabilities.has(env, "threadPullRequests")
            let linked = (thread.pullRequests ?? []).contains { $0.key.normalized == parsed.key.normalized }
                || thread.linkedPullRequest.map { $0.number == parsed.number && $0.repository.lowercased() == parsed.repository.lowercased() } == true
            let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }
            let canLink = (multiple || capabilities.has(env, "threadPullRequestLinking")) && (multiple || projects.contains { $0.repositoryIdentity?.owns(parsed) == true })
            action = linked ? "unlink-from-thread" : canLink ? "link-to-thread" : nil
        }
        let items: [MenuItem] = PullRequestWriteLogic.linkMenuItems(canOpenInPreview: panel.browserAvailable && openIntegratedBrowser != nil, threadLinkAction: action).map { entry in
            var item = MenuItem(entry.label)
            item.action = { [weak self] in self?.runLinkAction(entry.id, href: href) }
            return item
        }
        MenuPopupView.showContextMenu(items, in: view, at: view.convert(event.locationInWindow, from: nil))
    }

    private func runLinkAction(_ id: String, href: String) {
        switch id {
        case "open-in-preview": if let url = SafeExternalURL.parse(href) { openIntegratedBrowser?(url) }
        case "open-external": if let u = SafeExternalURL.parse(href) { SystemBrowser.open(u, thread?.id.environmentId) }
        case "copy-link":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(href, forType: .string)
        case "link-to-thread", "unlink-from-thread":
            guard let thread, let parsed = ChangeRequestURL.parse(href) else { return }
            let link = id == "link-to-thread"
            change(thread: thread, resolved: LinkPullRequestLogic.Resolved(host: parsed.host, repository: parsed.repository, number: parsed.number, url: href), link: link) { [weak self] error in
                if let error { self?.panel.toasts.show(ToastView(title: link ? "Unable to link pull request" : "Unable to unlink pull request", message: error, kind: .error)) }
            }
        default: break
        }
    }

    func previewsLink(_ url: URL, from markdown: MarkdownView) -> Bool {
        // A hover over a Linear link reads the bindings, so the next hover can show the issue.
        if let env = thread?.id.environmentId, needsTrackerList(url, env: env) { loadTrackerList(env) {} }
        return previewTarget(url) != nil || issuePreviewTarget(url) != nil
    }

    /// An issue link a project here reads (ChatMarkdown.tsx, `resolveIssueLinkTarget`, #38294), on servers with issues.
    private func issuePreviewTarget(_ url: URL) -> (env: String, ref: IssueRef)? {
        guard let thread, let env = thread.id.environmentId, capabilities.has(env, "issues") else { return nil }
        let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }.map { (id: $0.id.localId.rawValue, identity: $0.repositoryIdentity) }
        return IssueLinkLogic.target(url: url.absoluteString, projects: projects, trackers: issueTrackerLists[env],
                                     preferred: thread.projectId.localId.rawValue).map { (env, $0) }
    }

    /// `mayContainStandaloneIssueLink` before any read: only a Linear link on a server with issues asks for the list.
    private func needsTrackerList(_ url: URL, env: String) -> Bool {
        issueTrackerLists[env] == nil && capabilities.has(env, "issues") && IssueLinkLogic.mayContainStandaloneIssueLink(url.absoluteString)
    }

    /// Reads `issueTrackers.list` (issue.ts at 6360). A failed read counts as no trackers, so the link opens as a link.
    private func loadTrackerList(_ env: String, then: @escaping @MainActor () -> Void) {
        guard trackerListLoads.insert(env).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            let list = try? await self.environments.request(env, "issueTrackers.list", .object([:])).decode(as: IssueTrackerConnectionList.self)
            self.trackerListLoads.remove(env)
            self.issueTrackerLists[env] = list ?? IssueTrackerConnectionList(trackers: [], bindings: [:])
            then()
        }
    }

    /// `IssueLinkPreview`: reads `issues.detail` once the card opens; a failed read shows nothing.
    private func showIssuePreview(_ url: URL, anchor: NSView) {
        guard let target = issuePreviewTarget(url) else { return }
        let key = "\(target.env) \(url.absoluteString)"
        previewAnchor = anchor
        if let d = issuePreviewCache[key] { previewPopup = IssueLinkPreviewView(detail: d, nowMs: TimestampFormat.nowMs()).present(over: anchor); return }
        Task { [weak self, weak anchor] in
            guard let self, let d = try? await self.environments.request(target.env, "issues.detail", .object(target.ref.json)).decode(as: IssueDetail.self) else { return }
            self.issuePreviewCache[key] = d
            guard let anchor, self.previewAnchor === anchor, anchor.window != nil else { return }
            self.previewPopup = IssueLinkPreviewView(detail: d, nowMs: TimestampFormat.nowMs()).present(over: anchor)
        }
    }

    /// The card reads `pullRequests.detail` once it opens; a failed read shows nothing (the URL tooltip is T3's fallback).
    func showLinkPreview(_ url: URL, anchor: NSView, from markdown: MarkdownView) {
        guard let target = previewTarget(url) else { showIssuePreview(url, anchor: anchor); return }
        let key = "\(target.env) \(url.absoluteString)"
        previewAnchor = anchor
        // A link to a comment or commit shows that, read from `pullRequests.activity` (6360 PullRequestLinkPreview.tsx:43-56).
        let wantsSubject: Bool = {
            if PullRequestAnchor.linkCommit(url.absoluteString) != nil { return true }
            if case .timeline = PullRequestAnchor.parse(url.absoluteString) { return true }
            return false
        }()
        if let d = previewCache[key], !wantsSubject || previewSubjectCache[key] != nil {
            previewPopup = PullRequestLinkPreviewView(detail: d, subject: previewSubjectCache[key] ?? nil, nowMs: TimestampFormat.nowMs()).present(over: anchor)
            return
        }
        Task { [weak self, weak anchor] in
            guard let self else { return }
            async let detail = try? await self.environments.request(target.env, "pullRequests.detail", target.ref.payload).decode(as: PullRequestDetail.self)
            // A failed activity read keeps the plain card.
            async let activity = wantsSubject ? try? await self.environments.request(target.env, "pullRequests.activity", target.ref.payload).decode(as: PullRequestActivity.self) : nil
            let fetched = await detail
            guard let d = self.previewCache[key] ?? fetched else { return }
            self.previewCache[key] = d
            let read = await activity
            let subject = read.flatMap { PullRequestLinkSubject.resolve(url.absoluteString, activity: $0) }
            if read != nil { self.previewSubjectCache[key] = .some(subject) }
            guard let anchor, self.previewAnchor === anchor, anchor.window != nil else { return }
            self.previewPopup = PullRequestLinkPreviewView(detail: d, subject: subject, nowMs: TimestampFormat.nowMs()).present(over: anchor)
        }
    }

    func hideLinkPreview(anchor: NSView) {
        guard previewAnchor === anchor else { return }
        previewAnchor = nil
        if let previewPopup, let window = anchor.window { PopupHost.host(for: window).close(previewPopup, returnFocus: false) }
        previewPopup = nil
    }
}

/// Whether a stream's first value has arrived yet, read on the main actor.
@MainActor
private final class FirstValue: @unchecked Sendable {
    private var seen = false
    /// True the first time only.
    func take() -> Bool { defer { seen = true }; return !seen }
}


/// The Guide tab: reads the pull request's review guide, starts a new one, and polls a running one every 5 s until
/// it lands (useReviewGuideWriter.ts and PullRequestGuideRunCoordinator.tsx at 6360).
@MainActor
final class PullRequestGuideLoader {
    private var reading = false
    private var poll: Task<Void, Never>?
    private var key = ""
    private var previousGuideAt: String?
    private var previousFailedAt: String?
    private var watching = false

    /// A new pull request: forget the old one's guide and stop its poll.
    func reset(_ view: PullRequestGuideView, key: String, enabled: Bool) {
        self.key = key
        poll?.cancel(); poll = nil
        reading = false; watching = false
        view.result = nil
        view.readError = nil
        view.starting = false
        view.progressKey = key
        // ponytail: T3 asks the server's permission atom; any client that can read the guide may write it here,
        // and the server refuses a write it doesn't allow, which toasts
        view.canWrite = enabled
    }

    func read(_ view: PullRequestGuideView, shell: ShellSession, ref: PullRequestRef, toast: @escaping (String, String?, ToastQueue.Kind) -> Void) {
        guard !reading else { return }
        reading = true
        let key = self.key
        Task { [weak self, weak view] in
            let outcome: Result<PullRequestReviewGuideResult, Error>
            do {
                outcome = .success(try await shell.supervisor.request(PullRequestReviewGuide.readMethod, payload: ref.payload)
                    .decode(as: PullRequestReviewGuideResult.self))
            } catch { outcome = .failure(error) }
            guard let self, let view, self.key == key else { return }
            self.reading = false
            switch outcome {
            case .success(let r):
                view.readError = nil
                view.result = r
                self.settle(r, view: view, toast: toast)
                if r.running { self.startPolling(view, shell: shell, ref: ref, toast: toast) }
            case .failure(let error):
                // A failed read keeps the last good answer, whose running run can no longer be confirmed.
                view.readError = PullRequestDetailBinding.failure(error, number: ref.number).1
            }
        }
    }

    func write(_ view: PullRequestGuideView, shell: ShellSession, ref: PullRequestRef, toast: @escaping (String, String?, ToastQueue.Kind) -> Void) {
        guard !view.starting, view.result?.running != true else { return }
        view.starting = true
        previousGuideAt = view.result?.guide?.generatedAt
        if case .failed(_, let at, _) = view.result?.run { previousFailedAt = at } else { previousFailedAt = nil }
        watching = true
        let key = self.key
        Task { [weak self, weak view] in
            var failure: Error?
            do { _ = try await shell.supervisor.request(PullRequestReviewGuide.generateMethod, payload: ref.payload) }
            catch { failure = error }
            guard let self, let view, self.key == key else { return }
            view.starting = false
            if let failure {
                self.watching = false
                toast("Could not start a review guide",
                      PullRequestDetailBinding.failure(failure, number: ref.number).1, .error)
                return
            }
            self.read(view, shell: shell, ref: ref, toast: toast)
            self.startPolling(view, shell: shell, ref: ref, toast: toast)
        }
    }

    /// Every 5 s while a run is going. A read still in flight skips the tick, since restarting it would starve a
    /// read slower than the interval (5667e59b3e).
    private func startPolling(_ view: PullRequestGuideView, shell: ShellSession, ref: PullRequestRef,
                              toast: @escaping (String, String?, ToastQueue.Kind) -> Void) {
        guard poll == nil else { return }
        poll = Task { [weak self, weak view] in
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollDelay(afterFailures: failures))
                guard let self, let view, !Task.isCancelled else { return }
                if !view.starting, view.result?.running == false, view.readError == nil { self.poll = nil; return }
                // Only the Guide tab on screen reads again; showing it reads at once and polls anew (loadGuide).
                guard view.active, view.window != nil else { self.poll = nil; return }
                failures = view.readError == nil ? 0 : failures + 1
                // Reads that keep failing stop after a few backed-off tries; the error stays shown until the tab reads again.
                if failures > Self.pollFailureLimit { self.poll = nil; return }
                if !self.reading { self.read(view, shell: shell, ref: ref, toast: toast) }
            }
        }
    }

    static let pollFailureLimit = 4

    /// 5 s while reads succeed, doubling with each failed read up to a minute.
    nonisolated static func pollDelay(afterFailures failures: Int) -> Duration {
        .seconds(min(60, 5 << min(failures, 4)))
    }

    /// A run this client started ends: a toast when the user isn't looking at the guide.
    private func settle(_ r: PullRequestReviewGuideResult, view: PullRequestGuideView,
                        toast: (String, String?, ToastQueue.Kind) -> Void) {
        guard watching, !r.running else { return }
        var failure: String?
        if case .failed(_, let at, let detail) = r.run, at != previousFailedAt { failure = detail }
        let written = failure == nil && r.guide != nil && r.guide?.generatedAt != previousGuideAt
        guard failure != nil || written else { return }
        watching = false
        poll?.cancel(); poll = nil
        let looking = view.active && NSApp.isActive && view.window?.isKeyWindow == true
        if looking { return }
        if let failure { toast("Review guide failed", failure, .error) } else { toast("Review guide ready", nil, .success) }
    }
}
