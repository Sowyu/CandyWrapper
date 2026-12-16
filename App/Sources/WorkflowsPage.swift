import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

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
    /// The binding behind the issue or pull request open over the run, released when it closes.
    private var linked: AnyObject?

    /// `WorkflowReferencePanel` (WorkflowReferences.tsx:150-176): the Issues or Pull requests page's own view of
    /// the item, read from the run's environment. Nil for a kind with no view here, which opens its address instead.
    // ponytail: T3's unknown-kind card (:177-203) is left out, as only issues, pull requests and threads open in the app.
    private func linkedView(_ r: WorkflowRunSubject) -> NSView? {
        guard let env = subscribedEnvironment, let capabilities else { return nil }
        let a = r.address
        if r.kind == "issue", let projectId = a["projectId"]?.stringValue, let tracker = a["tracker"]?.stringValue,
           let scope = a["scope"]?.stringValue, let key = a["key"]?.stringValue {
            let surface = LazyView { IssueDetailView() }
            let binding = IssueDetailBinding(surface: surface, environments: environments, capabilities: capabilities)
            binding.show(environmentId: env, target: IssueSurfaceTarget(environmentId: env, projectId: projectId, tracker: tracker,
                                                                        host: a["host"]?.stringValue, scope: scope, key: key, url: r.url))
            linked = binding
            return surface.view
        }
        if r.kind == "pullRequest", let projectId = a["projectId"]?.stringValue, let repository = a["repository"]?.stringValue,
           case .number(let n)? = a["number"] {
            let surface = LazyView { PullRequestDetailView() }
            let binding = PullRequestDetailBinding(surface: surface, environments: environments, capabilities: capabilities)
            binding.show(environmentId: env, target: PullRequestSurfaceTarget(environmentId: env, projectId: projectId, host: a["host"]?.stringValue,
                                                                              repository: repository, number: Int(n), url: r.url))
            linked = binding
            return surface.view
        }
        return nil
    }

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
        // ponytail: an agent's thread opens in the thread view, not in T3's pane beside the run (WorkflowPane.tsx);
        // port the pane when reading a transcript beside its run matters.
        page.onOpenThread = { [weak self] t in
            guard let self, let env = t.environmentId ?? self.subscribedEnvironment else { return }
            self.openThread(env, t.threadId)
        }
        page.linkedView = { [weak self] r in self?.linkedView(r) }
        page.onCloseLinked = { [weak self] in
            (self?.linked as? PullRequestDetailBinding)?.stopLinkedRefreshes()
            self?.linked = nil
        }
        page.onOpenDefinitions = { [weak self] in self?.page.go(.definitions(file: nil)) }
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
        _ = environments.observe { [weak self] in self?.sync() }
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
        let ids = workflowEnvironmentIds
        guard let asked else { return ids.isEmpty && !connectedIds.isEmpty }
        return connectedIds.contains(asked) && !ids.contains(asked)
    }

    /// `away` (:100-103): the asked environment's name while it is not connected.
    private var away: String? {
        guard let asked, environmentId == nil, !turnedOff else { return nil }
        return environments.label(asked) ?? asked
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
            if let away {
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
            } catch {
                guard !Task.isCancelled, let self, self.page.shownRunId == runId else { return }
                self.page.detailError = Self.message(error)
            }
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
