import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// An agent step's thread over its run (6316 components/workflows/WorkflowThreadPane.tsx): the whole chat with its
/// composer, so the agent can be read and steered without leaving the run. A thread on an environment this client is
/// not connected to reads through the run's environment, read only, as a linked thread does (:44-53,
/// useWorkflowThreadOpen.ts). Until the thread's shell is here it says "Loading the thread…", and "This thread is no
/// longer there." once the environment's shell has loaded without it (:72-77). A popped-out thread shows
/// `PoppedOutThreadState` (:68). `release()` ends the subscription and drops the views.
// ponytail: a thread on an environment this client has not saved is taken as linked without asking the run's server
// for its links (`useLinkedEnvironments`, peerLinks.list); ask when an unlinked one shows a confusing error.
@MainActor
final class WorkflowThreadPane {
    let view = DSView()
    let id: ThreadId
    private let via: String
    private let environments: Environments
    private let shell: (ThreadId) -> ThreadShell?
    private let makeChat: (ThreadId, ThreadPanelView) -> EmbeddedThreadChat?
    private weak var popouts: ThreadPopoutController?
    private weak var linkedThreads: LinkedThreadController?
    private var chat: EmbeddedThreadChat?
    private var linked = false
    private var shown: NSView?

    init(target: WorkflowThreadTarget, via: String, environments: Environments, shell: @escaping (ThreadId) -> ThreadShell?,
         makeChat: @escaping (ThreadId, ThreadPanelView) -> EmbeddedThreadChat?, popouts: ThreadPopoutController?, linkedThreads: LinkedThreadController?) {
        id = ThreadId(target.threadId).scoped(to: target.environmentId ?? via)
        self.via = via
        self.environments = environments
        self.shell = shell
        self.makeChat = makeChat
        self.popouts = popouts
        self.linkedThreads = linkedThreads
        view.setAccessibilityLabel("Agent thread")
        resolve()
    }

    /// `resolveLinkedThreadOpen` (client-runtime linkedThread.ts:60-72): the run's own environment or a connection of
    /// this client's opens directly; a saved one that is not connected still does, where it says so.
    static func readsLinked(environmentId env: String, via: String, connected: Bool, saved: Bool) -> Bool {
        env != via && !connected && !saved
    }

    /// Picks what shows after a shell, connection or pop-out change.
    func resolve() {
        guard let env = id.environmentId else { return }
        let connected = environments.session(env) != nil && environments.hasShell(env)
        let saved = environments.saved.contains { $0.environmentId == env }
        if Self.readsLinked(environmentId: env, via: via, connected: connected, saved: saved) {
            guard !linked, let linkedThreads else { return }
            endChat()
            linked = true
            let target = LinkedThreadSurfaceTarget(viaEnvironmentId: via, environmentId: env, threadId: id.localId.rawValue,
                                                   label: environments.label(env) ?? env)
            show(linkedThreads.embed(target))
            return
        }
        if linked { linked = false; linkedThreads?.releaseEmbedded() }
        if let popouts, popouts.isPoppedOut(id) {
            endChat()
            guard !(shown is PoppedOutThreadStateView) else { return }
            let state = PoppedOutThreadStateView()
            state.onBringBack = { [weak self] in
                guard let self else { return }
                self.popouts?.close(self.id)
                self.resolve()
            }
            state.onShowWindow = { [weak self] in self.map { $0.popouts?.raise($0.id) } }
            show(state)
            return
        }
        guard shell(id) != nil else {
            endChat()
            let text = environments.hasShell(env) ? "This thread is no longer there." : "Loading the thread…"
            if let status = shown as? WorkflowViewerStatusView { status.text = text } else { show(WorkflowViewerStatusView(text)) }
            return
        }
        if let chat { chat.attach(); return }
        // The chat is in the view before its composer is made, as a side chat's and a pop-out's are.
        let panel = ThreadPanelView()
        panel.isEmbedded = true
        panel.model.environmentId = env
        show(panel)
        guard let made = makeChat(id, panel) else { return }
        chat = made
        made.attach()
    }

    private func show(_ content: NSView) {
        shown?.removeFromSuperview()
        shown = content
        content.frame = view.bounds
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
    }

    private func endChat() {
        chat?.end()
        chat = nil
    }

    func release() {
        endChat()
        if linked { linkedThreads?.releaseEmbedded(); linked = false }
        shown?.removeFromSuperview()
        shown = nil
    }
}

/// The Workflows page (5258 apps/web/src/components/workflows/WorkflowsPage.tsx, routes/_chat.workflows.tsx). It
/// subscribes to `workflows.subscribe` with `changes: true` only while it shows (client-runtime state/server.ts:
/// 1473-1485) and drops the list on hide, so a hidden page holds nothing and costs nothing. T3's web sidebar has no
/// Workflows entry or badge at 5258, so nothing else keeps a subscription.
@MainActor
final class WorkflowsPageController {
    let page = WorkflowsPageView()
    private let environments: Environments
    private let config: (String) -> ServerProviderConfig?
    private let store = WorkflowRunsStore()
    private var subscription: Task<Void, Never>?
    private var subscribedEnvironment: String?
    private var visible = false
    private var detailTask: Task<Void, Never>?
    private var detailKey: (runId: String, key: String?)?
    var openSettingsLabs: () -> Void = {}
    /// The server's name and whether this app can update it; the unsupported state's button runs `updateServer`.
    var updateRoute: (String) -> ServerUpdateRoute = { ServerUpdateRoute(environment: $0, canUpdate: false) }
    var updateServer: (String) -> Void = { _ in }
    /// Opens a thread by its environment and its own id.
    var openThread: (_ environmentId: String, _ threadId: String) -> Void = { _, _ in }
    /// The servers' pull request and issue features, for the item opened beside a run.
    var capabilities: PullRequestCapabilities?
    /// A pull request over a run starts its tasks in a new thread, as on its own page.
    weak var checkouts: PullRequestCheckoutHandoffs?
    /// The threads and projects an item over a run can link to.
    var snapshot: () -> ShellSnapshot? = { nil }
    /// An item's linked threads count searches the palette for its link.
    var onSearchThreads: (String) -> Void = { _ in }
    /// The binding behind the issue or pull request open over the run, or the agent's thread, released when it closes.
    private var linked: AnyObject?
    /// Builds an agent's thread for the viewer: its chat and composer on the main composer's drafts.
    var makeThreadChat: (ThreadId, ThreadPanelView) -> EmbeddedThreadChat? = { _, _ in nil }
    weak var popouts: ThreadPopoutController?
    weak var linkedThreads: LinkedThreadController? {
        didSet { linkedThreads?.onEmbeddedConnected = { [weak self] in (self?.linked as? WorkflowThreadPane)?.resolve() } }
    }
    /// "Open on its own page": the Issues or Pull requests page with the item open in its panel.
    var openIssuePage: (IssueSurfaceTarget) -> Void = { _ in }
    var openPullRequestPage: (PullRequestSurfaceTarget) -> Void = { _ in }

    /// `workflowReferenceIssue` and `workflowReferencePullRequest` (client-runtime workflows.ts): the item's address
    /// on the run's environment, nil for another kind or an address missing a field.
    private func issueTarget(_ r: WorkflowRunSubject, env: String) -> IssueSurfaceTarget? {
        let a = r.address
        guard r.kind == "issue", let projectId = a["projectId"]?.stringValue, let tracker = a["tracker"]?.stringValue,
              let scope = a["scope"]?.stringValue, let key = a["key"]?.stringValue else { return nil }
        return IssueSurfaceTarget(environmentId: env, projectId: projectId, tracker: tracker, host: a["host"]?.stringValue,
                                  scope: scope, key: key, url: r.url)
    }

    private func pullRequestTarget(_ r: WorkflowRunSubject, env: String) -> PullRequestSurfaceTarget? {
        let a = r.address
        guard r.kind == "pullRequest", let projectId = a["projectId"]?.stringValue, let repository = a["repository"]?.stringValue,
              case .number(let n)? = a["number"] else { return nil }
        return PullRequestSurfaceTarget(environmentId: env, projectId: projectId, host: a["host"]?.stringValue,
                                        repository: repository, number: Int(n), url: r.url)
    }

    /// `WorkflowReferencePanel` (WorkflowReferences.tsx:150-176): the Issues or Pull requests page's own view of
    /// the item, read from the run's environment. Nil for a kind with no view here, which shows T3's card (:177-203).
    private func linkedView(_ r: WorkflowRunSubject) -> NSView? {
        guard let env = subscribedEnvironment, let capabilities else { return nil }
        if let target = issueTarget(r, env: env) {
            let surface = LazyView { IssueDetailView() }
            let binding = IssueDetailBinding(surface: surface, environments: environments, capabilities: capabilities)
            binding.toast = { [weak self] t, m, k in self?.page.toasts.show(ToastView(title: t, message: m, kind: k)) }
            binding.onSearchThreads = { [weak self] url in self?.onSearchThreads(url) }
            binding.pickerSnapshot = { [weak self] in self?.snapshot() }
            binding.cwd = { [weak self] env, projectId in
                self?.snapshot()?.projects.first { $0.id.environmentId == env && $0.id.localId.rawValue == projectId }?.workspaceRoot
            }
            binding.show(environmentId: env, target: target)
            linked = binding
            return surface.view
        }
        if let target = pullRequestTarget(r, env: env) {
            let surface = LazyView { PullRequestDetailView() }
            let binding = PullRequestDetailBinding(surface: surface, environments: environments, capabilities: capabilities)
            binding.toast = { [weak self] t, m, k in self?.page.toasts.show(ToastView(title: t, message: m, kind: k)) }
            binding.checkouts = checkouts
            binding.standAlone(snapshot: { [weak self] in self?.snapshot() }, onSearchThreads: { [weak self] url in self?.onSearchThreads(url) })
            binding.show(environmentId: env, target: target)
            linked = binding
            return surface.view
        }
        return nil
    }

    /// `useOpenReferencePage` (WorkflowReferences.tsx:101-151): the Issues or Pull requests page on the item.
    // ponytail: the page opens with the item in its panel but keeps its own list filters, where T3 also picks the
    // item's environment, project and scope in the list (:119-130, :136-146); add those when the list should follow.
    private func linkedPage(_ r: WorkflowRunSubject) -> (() -> Void)? {
        guard let env = subscribedEnvironment else { return nil }
        if let target = issueTarget(r, env: env) { return { [weak self] in self?.openIssuePage(target) } }
        if let target = pullRequestTarget(r, env: env) { return { [weak self] in self?.openPullRequestPage(target) } }
        return nil
    }

    /// WorkflowThreadPane.tsx: the agent's thread over the run.
    private func threadView(_ t: WorkflowThreadTarget) -> NSView? {
        guard let via = subscribedEnvironment else { return nil }
        let pane = WorkflowThreadPane(target: t, via: via, environments: environments, shell: { [weak self] in self?.threadShell($0) },
                                      makeChat: { [weak self] in self?.makeThreadChat($0, $1) }, popouts: popouts, linkedThreads: linkedThreads)
        linked = pane
        return pane.view
    }

    private func releaseLinked() {
        (linked as? PullRequestDetailBinding)?.stopLinkedRefreshes()
        (linked as? WorkflowThreadPane)?.release()
        linked = nil
    }

    /// A shell merged: the thread over the run may have arrived or gone.
    func shellChanged() { (linked as? WorkflowThreadPane)?.resolve() }

    init(environments: Environments, config: @escaping (String) -> ServerProviderConfig?) {
        self.environments = environments
        self.config = config
        store.onChange = { [weak self] in self?.storeChanged() }
        page.onSelect = { [weak self] id in self?.page.selectedRunId = id }
        page.onShownRunChange = { [weak self] _ in self?.readDetail(force: true) }
        page.onOpenSettings = { [weak self] in self?.openSettingsLabs() }
        page.onUpdateServer = { [weak self] in
            guard let self else { return }
            let connected = self.environments.environmentIds.filter { self.environments.session($0) != nil }
            if let env = self.environments.primaryId.flatMap({ connected.contains($0) ? $0 : nil }) ?? connected.first { self.updateServer(env) }
        }
        page.onOpenURL = { url in if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
        page.onAnswer = { [weak self] runId, name, choice, reason, done in self?.answer(runId, name, choice, reason, done) }
        page.onCancelRun = { [weak self] runId in self?.confirmCancel(runId) }
        page.onResume = { [weak self] runId, done in self?.resume(runId, done) }
        // Without a thread view (no environment yet) a thread opens in the thread view.
        page.onOpenThread = { [weak self] t in
            guard let self, let env = t.environmentId ?? self.subscribedEnvironment else { return }
            self.openThread(env, t.threadId)
        }
        page.linkedView = { [weak self] r in self?.linkedView(r) }
        page.threadView = { [weak self] t in self?.threadView(t) }
        page.linkedPage = { [weak self] r in self?.linkedPage(r) }
        page.onCloseLinked = { [weak self] in self?.releaseLinked() }
        environments.observeShell { [weak self] in self?.shellChanged() }
        page.onOpenDefinitions = { [weak self] in self?.page.go(.definitions(file: nil)) }
        page.onFileMenu = { [weak self] file, view, event in self?.showFileMenu(file, from: view, event: event) }
        page.agentModel = { [weak self] t in self?.agentModel(t) }
        page.onModeChange = { [weak self] mode in
            guard let self else { return }
            if case .definitions = mode {
                // Opening the files pins the environment they are on, so a later pick never means another.
                self.definitionsEnvironment = self.subscribedEnvironment ?? self.definitionsEnvironment
                self.readDefinitions()
            } else {
                self.definitionsTask?.cancel()
                self.definitionsEnvironment = nil
                self.page.definitionsView.files = nil
                self.page.definitionsView.readError = nil
                self.page.definitionsView.away = nil
            }
            self.sync()
        }
        page.onPickEnvironment = { [weak self] id in
            guard let self else { return }
            self.asked = id
            // `select({ env: value })` (WorkflowsPage.tsx:268-270) keeps only the environment: the runs show. The page
            // asked about any draft before this.
            self.page.go(.runs, confirmed: true)
            self.page.selectedRunId = nil
            self.sync()
        }
        page.definitionsView.onSave = { [weak self] name, source, done in self?.change(WorkflowsRPC.saveDefinition, WorkflowsRPC.saveDefinitionInput(name: name, source: source), done) }
        page.definitionsView.onDelete = { [weak self] name, done in self?.change(WorkflowsRPC.deleteDefinition, WorkflowsRPC.deleteDefinitionInput(name: name), done) }
        _ = environments.observe { [weak self] in self?.sync(); self?.shellChanged() }
    }

    /// Shows one run of one environment, as a link with `env` and `run` does.
    func open(runId: String, environmentId: String) {
        page.leave { [weak self] in
            guard let self else { return }
            self.page.go(.runs, confirmed: true)
            self.asked = environmentId
            self.sync()
            self.page.selectedRunId = runId
        }
    }

    /// The shells the sidebar holds, workflow steps' threads included, which lists leave out.
    var threadShell: (ThreadId) -> ThreadShell? = { _ in nil }
    /// A server's providers, for an agent's provider mark.
    var providers: (String) -> [ServerProvider] = { _ in [] }

    /// The agent's provider and model from its thread's shell (WorkflowRunFeed.tsx:1298-1310, 1325).
    private func agentModel(_ t: WorkflowThreadTarget) -> WorkflowAgentModel? {
        guard let env = t.environmentId ?? subscribedEnvironment, let shell = threadShell(ThreadId(t.threadId).scoped(to: env)) else { return nil }
        let selection = shell.modelSelection
        guard let provider = providers(env).first(where: { $0.instanceId == selection.instanceId }) else { return nil }
        return WorkflowAgentModel(driver: provider.driver, displayName: provider.displayName ?? selection.instanceId.rawValue,
                                  model: ThreadRelationships.modelSlugName(selection.model))
    }

    // MARK: Definitions

    /// The environment the definition files were opened on; kept while it is away so a draft in an open file stays.
    private var definitionsEnvironment: String?
    private var definitionsTask: Task<Void, Never>?
    /// `snapshot.definition.revision` when the files were last read (server.ts:2256-2265 reads again on a change).
    private var definitionsRevision: Double?

    /// `showFileMenu` (6360 WorkflowsPage.tsx:155-187, #51940): Copy path, then the host's Open, Reveal and Open with
    /// (fileContextMenu.ts), on the file in the definitions directory of the machine the files were read from.
    private func showFileMenu(_ file: String, from view: NSView, event: NSEvent) {
        guard let env = definitionsEnvironment, let directory = page.definitionsView.files?.directory else { return }
        let path = (directory as NSString).appendingPathComponent(file)
        let available = config(env)?.availableEditors ?? []
        var items = [ThreadMenuItem("copy-path", "Copy path")]
        if available.contains("file-manager") {
            items.append(ThreadMenuItem("open", "Open"))
            if let config = config(env), let reveal = OpenInEditors.revealLabel(config) { items.append(ThreadMenuItem("reveal", reveal)) }
        }
        let editors = OpenInEditors.options(available: available).filter { $0.id != "file-manager" }
        if !editors.isEmpty { items.append(ThreadMenuItem("editors", "Open with", children: editors.map { ThreadMenuItem($0.id, $0.label) })) }
        let menu = SidebarCommands.nativeMenu(items) { [weak self] action in
            guard let self else { return }
            if action == "copy-path" {
                NSPasteboard.general.clearContents()
                if !NSPasteboard.general.setString(path, forType: .string) {
                    page.toasts.show(ToastView(title: "Failed to copy path", message: "An error occurred.", kind: .error))
                }
                return
            }
            let editor = action == "open" || action == "reveal" ? "file-manager" : action
            Task { [weak self] in
                do { _ = try await self?.environments.request(env, "shell.openInEditor", OpenInEditors.launchInput(cwd: path, editor: editor, reveal: action == "reveal")) }
                catch { self?.page.toasts.show(ToastView(title: action == "reveal" ? "Unable to reveal file" : "Could not open file", message: path, kind: .error)) }
            }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    /// `workflows.getDefinition`. A failed read keeps what was read before on screen.
    private func readDefinitions() {
        guard let env = definitionsEnvironment, let supervisor = environments.session(env)?.supervisor else { return }
        definitionsRevision = store.snapshot?.definition?.revision
        definitionsTask?.cancel()
        definitionsTask = Task { [weak self] in
            do {
                let json = try await supervisor.request(WorkflowsRPC.getDefinition, payload: .object([:]))
                let files = try JSONDecoder().decode(WorkflowDefinitionFiles.self, from: JSONEncoder().encode(json))
                guard !Task.isCancelled, let self else { return }
                self.page.definitionsView.files = files
                self.page.definitionsView.readError = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.page.definitionsView.readError = Self.message(error)
            }
        }
    }

    /// `saveDefinition` or `deleteDefinition`, then the files again: the server's answer says whether it wrote.
    private func change(_ method: String, _ payload: JSONValue, _ done: @escaping @MainActor (Result<WorkflowDefinitionChangeResult, WorkflowDefinitionFailure>) -> Void) {
        guard let env = definitionsEnvironment, let supervisor = environments.session(env)?.supervisor else {
            return done(.failure(.init(message: "Not connected.")))
        }
        Task { [weak self] in
            do {
                let json = try await supervisor.request(method, payload: payload)
                let result = try JSONDecoder().decode(WorkflowDefinitionChangeResult.self, from: JSONEncoder().encode(json))
                done(.success(result))
                if result.changed { self?.readDefinitions() }
            } catch is CancellationError {
                done(.failure(.init(message: "Interrupted", interrupted: true)))
            } catch {
                done(.failure(.init(message: Self.message(error))))
            }
        }
    }

    /// `useWorkflowEnvironmentIds`: connected environments whose server has workflows on in Labs.
    var workflowEnvironmentIds: [String] { Self.workflowEnvironmentIds(environments, config: config) }
    static func workflowEnvironmentIds(_ environments: Environments, config: (String) -> ServerProviderConfig?) -> [String] {
        environments.environmentIds.filter { environments.session($0) != nil && config($0)?.settings.raw["workflowsEnabled"]?.boolValue == true }
    }

    /// The environment picked in the select (`search.env`), nil for the page's own choice.
    private var asked: String?

    /// WorkflowsPage.tsx:72-90: the asked environment while it has workflows on, else none; with none asked, the
    /// primary environment when it has workflows on, else the first that does.
    private var environmentId: String? {
        let ids = workflowEnvironmentIds
        if let asked { return ids.contains(asked) ? asked : nil }
        if let primary = environments.primaryId, ids.contains(primary) { return primary }
        return ids.first
    }

    private var connectedIds: [String] { environments.environmentIds.filter { environments.session($0) != nil } }

    /// `turnedOff` (:74-78): the asked server, or every connected one, has workflows off in Labs.
    private var turnedOff: Bool {
        guard !workflowsStarting else { return false }
        let ids = workflowEnvironmentIds
        guard let asked else { return ids.isEmpty && !connectedIds.isEmpty }
        return connectedIds.contains(asked) && !ids.contains(asked)
    }

    /// `away` (:100-103): the asked environment's name while it is not connected.
    private var away: String? {
        guard let asked, environmentId == nil, !turnedOff, !workflowsStarting else { return nil }
        return environments.label(asked) ?? asked
    }

    /// `environmentStarting` (workflowsStartup.logic.ts at 6347, #47997): coming up for the first time since the app
    /// started, so nothing can be said yet about its workflows. A reconnect is no start.
    private func starting(_ id: String) -> Bool {
        guard let state = environments.state(id) else { return false }
        switch state.phase {
        case .connected: return config(id) == nil
        case .connecting: return state.generation == 0
        default: return false
        }
    }

    /// `useWorkflowsStarting`: the asked environment is starting, or with none asked, no environment has workflows
    /// on yet and one that could is starting. The page says "Loading workflow runs…" until then.
    private var workflowsStarting: Bool {
        if let asked { return starting(asked) }
        return workflowEnvironmentIds.isEmpty && environments.environmentIds.contains(where: starting)
    }

    /// The select's state (:265-297).
    private func syncEnvironmentSelect() {
        let ids = workflowEnvironmentIds
        page.environmentChoices = ids.map { ($0, environments.label($0) ?? $0) }
        let env = environmentId
        page.environmentLabel = away ?? (turnedOff ? asked.flatMap { environments.label($0) } : nil) ?? env.flatMap { environments.label($0) } ?? env
        page.showsEnvironment = (ids.count > 1 && env != nil) || ((away != nil || turnedOff) && !ids.isEmpty)
    }

    func didShow() {
        visible = true
        sync()
    }

    func didHide() {
        visible = false
        // A hidden page holds nothing: the item over the run closes with it.
        page.closeLinked()
        sync()
    }

    /// The server config changed: workflows may have turned on or off.
    func configChanged() { if visible { sync() } }

    private func sync() {
        let env = visible ? environmentId : nil
        if env != subscribedEnvironment {
            subscription?.cancel()
            subscription = nil
            detailTask?.cancel()
            detailTask = nil
            detailKey = nil
            store.reset()
            page.detail = nil
            subscribedEnvironment = env
            if let env, let supervisor = environments.session(env)?.supervisor { subscribe(supervisor) }
        }
        guard visible else { return }
        page.canOperate = environments.canOperate(subscribedEnvironment)
        syncEnvironmentSelect()
        syncDefinitions()
        if subscribedEnvironment == nil {
            let connected = connectedIds
            // A server that stores no `workflowsEnabled` has no Labs switch to turn: it predates workflows.
            let primary = asked.flatMap { connected.contains($0) ? $0 : nil } ?? environments.primaryId.flatMap { connected.contains($0) ? $0 : nil } ?? connected.first
            if workflowsStarting {
                page.content = .loading
            } else if let away {
                page.content = .away(away)
            } else if let primary, let settings = config(primary)?.settings, settings.raw.objectValue?.isEmpty == false, settings.raw["workflowsEnabled"] == nil {
                page.content = .unsupported(updateRoute(primary))
            } else {
                page.content = connected.isEmpty ? .noEnvironment : .off
            }
        } else {
            render()
        }
    }

    /// The files' environment: away while it is not connected (the draft stays, nothing is sent), read again when
    /// it comes back.
    private func syncDefinitions() {
        guard case .definitions = page.mode else { return }
        if definitionsEnvironment == nil, let env = subscribedEnvironment { definitionsEnvironment = env; readDefinitions() }
        guard let env = definitionsEnvironment else { return }
        let reachable = workflowEnvironmentIds.contains(env)
        let wasAway = page.definitionsView.away != nil
        page.definitionsView.away = reachable ? nil : environments.label(env) ?? env
        page.definitionsView.canChange = environments.canOperateTerminal(env)
        if reachable && wasAway { readDefinitions() }
    }

    private func subscribe(_ supervisor: ConnectionSupervisor) {
        let store = self.store
        subscription = supervisor.subscribe(WorkflowsRPC.subscribe, payload: { WorkflowsRPC.subscribeInput() }, handler: { event in
            switch event {
            case .subscribed:
                await MainActor.run { store.subscribed() }
            case .value(let json):
                let update = try JSONDecoder().decode(WorkflowRunsUpdate.self, from: JSONEncoder().encode(json))
                await MainActor.run { store.apply(update) }
            case .interrupted(let error):
                await MainActor.run { store.fail(String(describing: error)) }
            default: break
            }
        })
    }

    private func storeChanged() {
        render()
        readDetail(force: false)
        if case .definitions = page.mode, definitionsEnvironment == subscribedEnvironment,
           let revision = store.snapshot?.definition?.revision, revision != definitionsRevision {
            readDefinitions()
        }
    }

    private func render() {
        page.ownSessionId = subscribedEnvironment.flatMap { environments.authSession($0)?.sessionId }
        if let error = store.error, store.snapshot == nil { page.content = .failed(error); return }
        page.content = store.snapshot.map { .runs($0) } ?? .loading
    }

    /// `workflowRunRefreshKey` (client-runtime workflows.ts:93-99): an ended run's steps are read again only when the
    /// run changes; a run under way on any change of the list.
    private func readDetail(force: Bool) {
        guard let runId = page.shownRunId, let env = subscribedEnvironment, let supervisor = environments.session(env)?.supervisor else {
            detailTask?.cancel(); detailTask = nil; detailKey = nil; page.detail = nil; page.detailError = nil
            return
        }
        let key = WorkflowRuns.refreshKey(store.snapshot, runId: runId)
        if !force, let last = detailKey, last.runId == runId, let key, last.key == key { return }
        if detailKey?.runId != runId { page.detail = nil }
        detailKey = (runId, key)
        detailTask?.cancel()
        detailTask = Task { [weak self] in
            do {
                let json = try await supervisor.request(WorkflowsRPC.get, payload: WorkflowsRPC.runInput(runId))
                let detail = try JSONDecoder().decode(WorkflowRunDetail.self, from: JSONEncoder().encode(json))
                guard !Task.isCancelled, let self, self.page.shownRunId == runId else { return }
                self.page.detail = detail
                self.page.detailError = nil
                self.readUnlistedParent(of: detail.run, env: env)
            } catch {
                guard !Task.isCancelled, let self, self.page.shownRunId == runId else { return }
                self.page.detailError = Self.message(error)
            }
        }
    }

    /// "Part of" for a run whose parent the listing no longer holds: that run is read on its own
    /// (6360 WorkflowRunFeed.tsx `parentDetail`, #49903). Nothing shows while it loads or if it fails.
    private func readUnlistedParent(of run: WorkflowRun, env: String) {
        guard let parentId = run.parentRunId, store.snapshot?.runs.contains(where: { $0.runId == parentId }) != true else {
            page.unlistedParent = nil
            return
        }
        guard page.unlistedParent?.runId != parentId, let supervisor = environments.session(env)?.supervisor else { return }
        Task { [weak self] in
            guard let json = try? await supervisor.request(WorkflowsRPC.get, payload: WorkflowsRPC.runInput(parentId)),
                  let parent = try? JSONDecoder().decode(WorkflowRunDetail.self, from: JSONEncoder().encode(json)),
                  let self, self.page.shownRunId == run.runId else { return }
            self.page.unlistedParent = parent.run
        }
    }

    private func answer(_ runId: String, _ name: String, _ choice: String, _ reason: String?, _ done: @escaping @MainActor (String?) -> Void) {
        guard let env = subscribedEnvironment, let supervisor = environments.session(env)?.supervisor else { return done("Not connected.") }
        Task {
            do {
                _ = try await supervisor.request(WorkflowsRPC.answer, payload: WorkflowsRPC.answerInput(runId: runId, name: name, choice: choice, reason: reason))
                done(nil)
            } catch {
                done(Self.message(error))
            }
        }
    }

    /// `resumeRun` (WorkflowRunFeed.tsx:259-265): `workflows.resume`, and a toast when it fails.
    private func resume(_ runId: String, _ done: @escaping @MainActor (String?) -> Void) {
        guard let env = subscribedEnvironment, let supervisor = environments.session(env)?.supervisor else { return done("Not connected.") }
        Task { [weak self] in
            do {
                _ = try await supervisor.request(WorkflowsRPC.resume, payload: WorkflowsRPC.runInput(runId))
                done(nil)
            } catch {
                self?.page.toasts.show(ToastView(title: "Could not resume the run", message: Self.message(error), kind: .error))
                done(Self.message(error))
            }
        }
    }

    /// `cancelRun` (WorkflowRunFeed.tsx:268-280): a destructive confirm, then `workflows.cancel`.
    private func confirmCancel(_ runId: String) {
        guard let window = page.window, let run = store.snapshot?.runs.first(where: { $0.runId == runId }) else { return }
        let copy = ConfirmCopy.resolve("Cancel \(run.title)? Its agents stop and the run cannot be resumed.")
        let dialog = DialogView(kind: .alertDialog, title: copy.title, message: copy.description ?? "")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Confirm", variant: .destructive)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak host, weak self] in
            host?.close()
            guard let self, let env = self.subscribedEnvironment, let supervisor = self.environments.session(env)?.supervisor else { return }
            Task { [weak self] in
                do { _ = try await supervisor.request(WorkflowsRPC.cancel, payload: WorkflowsRPC.cancelInput(runId: runId)) }
                catch { self?.page.toasts.show(ToastView(title: "Could not cancel the run", message: Self.message(error), kind: .error)) }
            }
        }
    }

    private static func message(_ error: Error) -> String {
        if let e = error as? RPCClientError { return e.description }
        return error.localizedDescription
    }
}
