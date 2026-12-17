import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// The Pull Requests page (routes/_chat.pull-requests.tsx): `pullRequests.list` on every connected
/// environment that can list them, merged and grouped; the filters and sort; the selected pull
/// requests in the page's own right panel. Ports the route's reads at one page per question
/// (`PAGE_SIZE` 99, "Load more" grows it), without the cross-reload snapshot.
// ponytail: no per-scope answer cache; a refresh or filter change reads the page again. Add the
// stored snapshot when reopening the page feels slow
@MainActor
final class PullRequestsPageController {
    let container = PullRequestsPageContainer()
    private var page: PullRequestsPageView { container.page }
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private let capabilities: PullRequestCapabilities
    private let detail: PullRequestDetailBinding
    /// Check out and the tasks, each in a new thread.
    weak var checkouts: PullRequestCheckoutHandoffs? { didSet { detail.checkouts = checkouts } }
    /// "Add project" in the empty state.
    var onAddProject: (() -> Void)?
    /// The linked threads count searches the palette for the pull request's link.
    var onSearchThreads: ((String) -> Void)?

    // The route's search params.
    private var query = ""
    private var sentQuery = ""
    private var sort: String
    private var state: String
    private var involvement: String
    private var host: String?
    private var projectKey: String?
    /// The Server filter: one environment, its projects all read (6360 PullRequestsPage.tsx:1536).
    private var server: String?
    private var menuFilters = PullRequestListFilters()
    private var pageSize = PullRequestListLogic.pageSize
    /// Where each environment's listing carries on (`nextCursors` per environment) and the ones
    /// truncated without a cursor (routes/_chat.pull-requests.tsx:690-760, 1175-1197).
    private var envCursors: [String: [String: String]] = [:]
    private var truncatedEnvs: [String] = []

    // Answers.
    private struct Answer {
        var result = PullRequestListResult()
        var authored: [PullRequestListEntry]?
        var reviewing: [PullRequestListEntry]?
    }
    private var answer: Answer?
    /// Each environment's last good read and the ones that failed, so Retry reads only the failed
    /// ones (`retry`, 5258 state/pullRequests.ts:704-712, #39536).
    private struct EnvRead { var result: PullRequestListResult; var authored: [PullRequestListEntry]?; var reviewing: [PullRequestListEntry]? }
    private var envReads: [String: EnvRead] = [:]
    private var failedEnvs: Set<String> = []
    private var readInput = ""
    private var error: String?
    private var loading = false
    private var refreshing = false
    private var hosts: [PullRequestProviderSummary] = []
    /// `hosts` came from an unfiltered answer from every environment, so it lists every host there is.
    private var hostsComplete = false
    private var readConnections: [String: Int] = [:]
    private var stats: [String: (Int, Int)] = [:]
    private var overrides: [String: PullRequestListLogic.Override] = [:]
    private var overrideToken = 0
    private var generation = 0
    private var searchTask: Task<Void, Never>?
    private var liveTimer: Timer?
    private var monitors: [Any] = []
    private var activeObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private var speedMode = false
    private var closingKeys: Set<String> = []
    private var visible = false

    static let prefsKey = "pullRequests.listPreferences.v1"

    init(sidebar: SidebarContentView, environments: Environments, capabilities: PullRequestCapabilities) {
        self.sidebar = sidebar
        self.environments = environments
        self.capabilities = capabilities
        // `pullRequestListPreferences`: the last list scope the reader chose.
        let prefs = UserDefaults.standard.dictionary(forKey: Self.prefsKey) as? [String: String] ?? [:]
        sort = prefs["sort"] ?? "ready"
        state = prefs["state"] ?? "open"
        involvement = prefs["involvement"] ?? "all"
        detail = PullRequestDetailBinding(surface: container.lazyDetail, environments: environments, capabilities: capabilities)
        readConnections = environments.connectedGenerations
        _ = environments.observe { [weak self] in
            guard let self else { return }
            let connected = self.environments.connectedGenerations
            let reconnected = connected.contains { self.readConnections[$0.key] != $0.value }
            self.readConnections = connected
            if reconnected, self.visible { self.reload(keepRows: true) }
        }
        detail.toast = { [weak self] title, message, kind in self?.toast(title, message, kind) }
        detail.standAlone(snapshot: { [weak self] in self?.sidebar?.snapshot }, onSearchThreads: { [weak self] url in self?.onSearchThreads?(url) })
        detail.onStatus = { [weak self] id, tone in self?.container.pullRequestStatus[id] = tone }
        detail.onActed = { [weak self] action in
            guard let self, let target = self.detail.target, let entry = self.entry(for: target) else { self?.reload(); return }
            if action != "merge", let o = PullRequestListLogic.override(after: action, entry: entry, now: Date(), token: self.nextToken()) {
                self.overrides[PullRequestListLogic.key(entry)] = o
            }
            self.reload()
        }
        detail.onDetail = { [weak self] env, d in
            guard let self, var answer = self.answer else { return }
            let patch = { (entries: [PullRequestListEntry]?) in
                entries.flatMap { PullRequestListLogic.withObservedMergeability($0, environmentId: env, detail: d) }
            }
            guard let next = patch(answer.result.entries) else { return }
            answer.result.entries = next
            if let a = patch(answer.authored) { answer.authored = a }
            if let r = patch(answer.reviewing) { answer.reviewing = r }
            self.answer = answer
            self.render()
        }
        container.onPanelChange = { [weak self] _ in self?.syncDetail() }
        wirePage()
    }

    private func nextToken() -> Int { overrideToken += 1; return overrideToken }

    private func wirePage() {
        page.onQuery = { [weak self] text in self?.typed(text) }
        page.onQuerySubmit = { [weak self] text in self?.submitSearch(text) }
        page.onSort = { [weak self] v in self?.sort = v; self?.savePrefs(); self?.render() }
        page.onState = { [weak self] v in self?.state = v; self?.savePrefs(); self?.reload() }
        page.onInvolvement = { [weak self] v in self?.involvement = v; self?.savePrefs(); self?.reload() }
        page.onHost = { [weak self] v in self?.host = v; self?.reload() }
        page.onProject = { [weak self] v in self?.projectKey = v; self?.reload() }
        page.onServer = { [weak self] v in self?.server = v; self?.projectKey = nil; self?.reload() }
        page.onFilters = { [weak self] f in self?.changeFilters(f) }
        page.filterOptionSearch = { [weak self] kind, query in try await self?.filterOptions(kind, query) ?? PullRequestFilterOptions() }
        page.onRefresh = { [weak self] in self?.refreshFromHost() }
        page.onRetry = { [weak self] in self?.retry() }
        page.onLoadMore = { [weak self] in self?.loadMore() }
        page.onShowChecks = { [weak self] entry, anchor in self?.showChecks(entry, from: anchor) }
        page.onShowStack = { [weak self] entry, anchor in self?.showStack(entry, from: anchor) }
        page.onAddProject = { [weak self] in self?.onAddProject?() }
        page.onSelect = { [weak self] entry in self?.select(entry) }
        page.onTogglePanel = { [weak self] in self?.togglePanel() }
        page.onSpeedAction = { [weak self] entry, action in self?.speedAction(entry, action) }
        page.onCloseBatch = { [weak self] entries in self?.closeBatch(entries) }
        page.onCopyLink = { [weak self] url in
            NSPasteboard.general.clearContents()
            // 4928 dropped routine success toasts (PullRequestsPage.tsx, #36527).
            if !NSPasteboard.general.setString(url, forType: .string) { self?.toast("Failed to copy link", nil, .error) }
        }
        page.onOpenURL = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
        page.views.onApply = { [weak self] p in self?.applyView(p) }
    }

    /// A saved view replaces the list scope, its absent controls cleared (`pullRequestSavedViewPatch`).
    private func applyView(_ p: [String: JSONValue]) {
        involvement = p["involvement"]?.stringValue ?? "all"
        state = p["state"]?.stringValue ?? "open"
        projectKey = p["project"]?.stringValue
        host = p["host"]?.stringValue
        query = p["q"]?.stringValue ?? ""
        sentQuery = query
        page.search.input.text = query
        var f = PullRequestListFilters()
        f.draft = p["draft"]?.stringValue
        f.review = p["review"]?.stringValue
        f.checks = p["checks"]?.stringValue
        f.author = p["author"]?.stringValue
        if case .array(let names)? = p["labels"] { let l = names.compactMap(\.stringValue); f.labels = l.isEmpty ? nil : l.map { [$0] } }
        menuFilters = f
        sort = p["sort"]?.stringValue ?? "ready"
        savePrefs()
        reload()
    }

    private func savePrefs() {
        UserDefaults.standard.set(["sort": sort, "state": state, "involvement": involvement], forKey: Self.prefsKey)
    }

    // MARK: Visibility

    func didShow() {
        // Opening the page while it is already in front calls this again; drop the old monitors first.
        if visible { didHide() }
        visible = true
        reload()
        syncLiveTimer()
        let flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let m = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            self?.setSpeedMode(m.contains(.shift) && !m.contains(.command) && !m.contains(.control) && !m.contains(.option))
            return event
        }
        // Mod+F belongs to the page's search (`PullRequestsColumn`); `rightPanel.toggle` toggles the page's
        // panel, once per press (6347 PullRequestsPage.tsx:1655-1660).
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.visible, self.page.window?.isKeyWindow == true,
                  // Not over an open menu or dialog (PullRequestsColumn.tsx and PullRequestsPage.tsx at 6347, #46691, #47079).
                  !PopupHost.hasOpenLayer(in: self.page.window), !ModalHost.isPresented(in: self.page.window) else { return event }
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "f" {
                // A maximized panel squeezes the list away and its search with it (PullRequestsColumn.tsx:148 at 6360).
                if self.container.maximizedAway { return event }
                self.page.focusSearch()
                return nil
            }
            switch ActiveKeymap.resolve(event, context: KeybindingContext()) {
            case "rightPanel.toggle":
                if !event.isARepeat { self.togglePanel() }
            case "rightPanel.toggleMaximized":
                // 6360 PullRequestsPage.tsx:1660-1665: nothing to open or maximize leaves the key alone.
                guard self.container.panelState.isOpen || self.container.panelState.active?.pullRequest != nil else { return event }
                if !event.isARepeat { self.container.toggleMaximized() }
            default:
                return event
            }
            return nil
        }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.windowVisible == true { self?.reload(keepRows: true, periodic: true) } }
        }
        // `useLiveRefresh` `visibilitychange` (useLiveRefresh.ts:118-140): a hidden, minimized or covered window
        // stops the timer, and coming back refreshes once and restarts it.
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, self.visible, let window = self.page.window, source == ObjectIdentifier(window) else { return }
                let wasLive = self.liveTimer != nil
                self.syncLiveTimer()
                if !wasLive, self.liveTimer != nil { self.reload(keepRows: true, periodic: true) }
            }
        }
        monitors = [flags, keys].compactMap { $0 }
    }

    func didHide() {
        visible = false
        detail.stopLinkedRefreshes()
        liveTimer?.invalidate()
        liveTimer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        setSpeedMode(false)
    }

    private var windowVisible: Bool { visible && page.window?.occlusionState.contains(.visible) == true }

    /// `useLiveRefresh`: once a minute while the page is in front of a visible window, nothing otherwise.
    private func syncLiveTimer() {
        guard windowVisible else { liveTimer?.invalidate(); liveTimer = nil; return }
        guard liveTimer == nil else { return }
        liveTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(keepRows: true, periodic: true) }
        }
        liveTimer?.tolerance = 6
    }

    private func setSpeedMode(_ on: Bool) {
        guard on != speedMode else { return }
        speedMode = on
        page.model.speedMode = on
    }

    // MARK: Environments and projects

    /// Connected environments that can list pull requests, sorted.
    private var capableEnvironments: [String] {
        let ids = Set((sidebar?.snapshot?.projects ?? []).compactMap { $0.id.environmentId }).union([environments.primaryId].compactMap { $0 })
        return ids.filter { environments.session($0) != nil && capabilities.has($0, "pullRequests") }.sorted()
    }

    private var capabilityKnown: Bool {
        let ids = Set((sidebar?.snapshot?.projects ?? []).compactMap { $0.id.environmentId })
        return ids.isEmpty ? environments.primaryId.map(capabilities.known) ?? false : ids.contains(where: capabilities.known)
    }

    private var projects: [ProjectShell] {
        let envs = Set(capableEnvironments)
        let groups = SidebarListBuilder.projectScopeGroups(snapshot: sidebar?.snapshot, primaryEnvironmentId: environments.primaryId,
            order: SidebarProjectOrder.sortOrder, preferred: SidebarProjectOrder.stored)
        return groups.flatMap(\.members).filter { project in
            guard let env = project.id.environmentId, envs.contains(env) else { return false }
            let scratch = sidebar?.state.scratchRoots[env]
            return scratch == nil || SidebarModel.normalizeProjectPath(project.workspaceRoot) != scratch
        }
    }

    /// The list's scope: the chosen project and its environment, else the Server filter's environment
    /// while it still lists pull requests.
    private func scopedProject() -> (env: String, projectId: String?)? {
        if let key = projectKey, let env = EnvironmentScope.environmentId(of: key) { return (env, EnvironmentScope.localId(of: key)) }
        guard let server, capableEnvironments.contains(server) else { return nil }
        return (server, nil)
    }

    // MARK: Loading

    /// A menu pick. Another Draft value takes a typed `draft:` out of the search, which then applies at
    /// once (_chat.pull-requests.tsx:1471-1484).
    private func changeFilters(_ value: PullRequestListFilters) {
        let change = PullRequestListLogic.applyFilterChange(query: query, menu: menuFilters, next: value)
        menuFilters = change.filters
        if change.query != query {
            page.search.input.text = change.query
            searchTask?.cancel()
            sentQuery = change.query.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        reload()
    }

    private func typed(_ text: String) {
        query = text
        render()
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: PullRequestListLogic.searchDebounce)
            guard !Task.isCancelled, let self else { return }
            self.submitSearch(text)
        }
    }

    private func submitSearch(_ text: String) {
        if openPastedReference(text) { return }
        searchTask?.cancel(); searchTask = nil
        query = text
        sentQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pageSize = PullRequestListLogic.pageSize
        reload(keepRows: true)
    }

    /// A pasted pull request URL opens it in the panel, as a click on that link would, and the search empties
    /// (`openPullRequestReference`, PullRequestsPage.tsx at 6316, #53159). False leaves the text to search.
    private func openPastedReference(_ text: String) -> Bool {
        guard let reference = ChangeRequestURL.reference(text), let parsed = ChangeRequestURL.parse(reference) else { return false }
        for env in capableEnvironments where capabilities.has(env, "pullRequests") {
            let projects = (sidebar?.snapshot?.projects ?? []).filter { $0.id.environmentId == env }
            // The host's project lends itself when no project here owns the repository (`lendHostProject`).
            guard let project = projects.first(where: { $0.repositoryIdentity?.owns(parsed) == true })
                    ?? projects.first(where: { $0.repositoryIdentity?.pullRequestHost == parsed.host }) else { continue }
            let owns = project.repositoryIdentity?.owns(parsed) == true
            let host = capabilities.has(env, "threadPullRequests") ? parsed.authority ?? parsed.host : nil
            container.mutate {
                $0.openPullRequest(PullRequestSurfaceTarget(environmentId: env, projectId: project.id.localId.rawValue, host: host,
                                                            repository: owns ? project.repositoryIdentity?.pullRequestRepository ?? parsed.repository : parsed.repository,
                                                            number: parsed.number, url: reference))
            }
            page.search.input.text = ""
            submitSearch("")
            return true
        }
        return false
    }

    /// `refreshFromHost`: `pullRequests.invalidate` on every environment read, then the list.
    private func refreshFromHost() {
        refreshing = true
        render()
        let envs = capableEnvironments
        Task { [weak self] in
            guard let self else { return }
            for env in envs { _ = try? await self.environments.request(env, "pullRequests.invalidate", .object([:])) }
            self.refreshing = false
            self.reload(keepRows: true)
            self.detail.reload(invalidate: false)
        }
    }

    /// Reads again only the environments whose last read failed, keeping the others' rows.
    private func retry() {
        guard !failedEnvs.isEmpty, readInput == currentReadInput() else { reload(); return }
        reload(keepRows: true, only: failedEnvs)
    }

    private func currentReadInput() -> String {
        let scoped = scopedProject()
        return [state, involvement, host ?? "", "\(pageSize)", sentQuery, scoped?.env ?? "", scoped?.projectId ?? "",
                "\(menuFilters)"].joined(separator: "\u{1}")
    }

    /// `useHostedFilterOptions` (6360 PullRequestListFilters.tsx:302): the Author and Labels searches ask every
    /// environment the list reads, scoped like it, and fail when one fails.
    func filterOptions(_ kind: String, _ query: String) async throws -> PullRequestFilterOptions {
        let scoped = scopedProject()
        var input: [String: JSONValue] = ["kind": .string(kind)]
        if let p = scoped?.projectId { input["projectId"] = .string(p) }
        if let host { input["host"] = .string(host) }
        if !query.isEmpty { input["query"] = .string(query) }
        var merged = PullRequestFilterOptions()
        for env in capableEnvironments where scoped == nil || scoped?.env == env {
            let r = try await environments.request(env, "pullRequests.filterOptions", .object(input)).decode(as: PullRequestFilterOptions.self)
            merged.labels += r.labels
            merged.authors += r.authors
        }
        return merged
    }

    func reload(keepRows: Bool = false, periodic: Bool = false, only: Set<String>? = nil) {
        // Final rows stay cached on timed refreshes. An explicit refresh still reads the host.
        if periodic, PullRequestListLogic.periodicRefreshState(state) == nil { return }
        guard visible else { return }
        generation += 1
        let gen = generation
        if !keepRows { answer = nil; error = nil }
        let envs = capableEnvironments
        for env in Set((sidebar?.snapshot?.projects ?? []).compactMap { $0.id.environmentId }) where !capabilities.known(env) { capabilities.load(env) }
        guard !envs.isEmpty else { loading = false; render(); return }
        loading = true
        render()
        let parsed = PullRequestListLogic.parseQuery(sentQuery)
        let filters = menuFilters.merging(parsed.filters)
        let scoped = scopedProject()
        let wantsPartitions = involvement == "all" && sentQuery.isEmpty
        let previousOpen = periodic && self.state == "all" ? (answer?.result.entries ?? []).filter { $0.state == "open" } : []
        let cachedFinal = periodic ? (answer?.result.entries ?? []).filter { $0.state == "closed" || $0.state == "merged" } : []
        let (state, involvement, host, pageSize) = (periodic ? (PullRequestListLogic.periodicRefreshState(self.state) ?? self.state) : self.state, self.involvement, self.host, self.pageSize)
        let targets = envs.filter { scoped == nil || scoped?.env == $0 }
        Task { [weak self] in
            guard let self else { return }
            var merged = PullRequestListResult()
            var authored: [PullRequestListEntry]? = wantsPartitions ? [] : nil
            var reviewing: [PullRequestListEntry]? = wantsPartitions ? [] : nil
            var failure: String?
            var cursors: [String: [String: String]] = [:]
            var truncated: [String] = []
            let input = self.currentReadInput()
            var reads = only == nil ? [:] : self.envReads
            var failed: Set<String> = []
            for env in targets {
                if let only, !only.contains(env), let kept = reads[env] {
                    let held = Set(merged.entries.map(\.url))
                    merged.entries += kept.result.entries.filter { !held.contains($0.url) }
                    merged.errors += kept.result.errors
                    merged.providers += kept.result.providers.filter { p in !merged.providers.contains { $0.host == p.host } }
                    merged.truncated = merged.truncated || kept.result.truncated
                    for (h, v) in kept.result.viewers { merged.viewers["\(env) \(h)"] = v; if targets.count == 1 { merged.viewers[h] = v } }
                    cursors[env] = kept.result.nextCursors.isEmpty ? nil : kept.result.nextCursors
                    if kept.result.truncated { truncated.append(env) }
                    if wantsPartitions, !kept.result.entries.isEmpty {
                        if let a = kept.authored { authored? += a } else { authored = nil }
                        if let b = kept.reviewing { reviewing? += b } else { reviewing = nil }
                    }
                    continue
                }
                func read(_ inv: String, _ filters: PullRequestListFilters, _ text: String?) async throws -> PullRequestListResult {
                    let input = PullRequestPayloads.list(state: state, involvement: inv, limit: pageSize, projectId: scoped?.projectId, host: host,
                                                         filters: filters, query: text)
                    var r = try await self.environments.request(env, "pullRequests.list", input).decode(as: PullRequestListResult.self)
                    for i in r.entries.indices { r.entries[i].environmentId = env }
                    return r
                }
                do {
                    let r = try await read(involvement, filters, parsed.text.isEmpty ? nil : parsed.text)
                    PullRequestSummaryStore.shared.observe(r.entries)
                    cursors[env] = r.nextCursors.isEmpty ? nil : r.nextCursors
                    if r.truncated { truncated.append(env) }
                    // The first environment to answer keeps a pull request several of them read (pullRequestList.logic.ts, #37704).
                    let held = Set(merged.entries.map(\.url))
                    merged.entries += r.entries.filter { !held.contains($0.url) }
                    merged.errors += r.errors
                    merged.providers += r.providers.filter { p in !merged.providers.contains { $0.host == p.host } }
                    merged.truncated = merged.truncated || r.truncated
                    for (h, v) in r.viewers { merged.viewers["\(env) \(h)"] = v; if targets.count == 1 { merged.viewers[h] = v } }
                    // The priority groups' own reads, only once the feed has rows (`partitionTargets`).
                    var a: PullRequestListResult?, b: PullRequestListResult?
                    if wantsPartitions, !r.entries.isEmpty {
                        a = try? await read("authored", self.menuFilters, nil)
                        b = try? await read("reviewing", self.menuFilters, nil)
                        if let a { authored? += a.entries } else { authored = nil }
                        if let b { reviewing? += b.entries } else { reviewing = nil }
                    }
                    reads[env] = EnvRead(result: r, authored: a?.entries, reviewing: b?.entries)
                } catch {
                    failed.insert(env)
                    reads[env] = nil
                    // The failure names its environment (#27882, PullRequestsPage.tsx at 4928).
                    let name = self.environments.label(env).flatMap { $0.isEmpty ? nil : $0 } ?? "Environment"
                    failure = "\(name): \(PullRequestDetailBinding.failure(error, number: 0).1)"
                    merged.entries += (self.answer?.result.entries ?? []).filter { $0.environmentId == env }
                }
            }
            guard self.generation == gen else { return }
            self.envReads = reads
            self.failedEnvs = failed
            self.readInput = input
            // An open PR that left the live page may just have closed. Read that transition once,
            // then cache the final result along with the other closed and merged rows.
            for var entry in previousOpen where !merged.entries.contains(where: { PullRequestListLogic.key($0) == PullRequestListLogic.key(entry) }) {
                guard failure == nil, let env = entry.environmentId else { merged.entries.append(entry); continue }
                let ref = PullRequestRef(projectId: entry.projectId, host: entry.host, repository: entry.repository, number: entry.number)
                guard let value = try? await self.environments.request(env, "pullRequests.detail", ref.payload),
                      let detail = try? value.decode(as: PullRequestDetail.self) else { merged.entries.append(entry); continue }
                if detail.state != "open" {
                    entry.state = detail.state; entry.isDraft = detail.isDraft; entry.title = detail.title
                    entry.additions = detail.additions; entry.deletions = detail.deletions
                    merged.entries.append(entry)
                }
            }
            guard self.generation == gen else { return }
            for entry in cachedFinal where !merged.entries.contains(where: { PullRequestListLogic.key($0) == PullRequestListLogic.key(entry) }) { merged.entries.append(entry) }
            self.loading = false
            if failure != nil && merged.entries.isEmpty && targets.count > 0 {
                self.error = failure
            } else {
                self.error = failure
                self.answer = Answer(result: merged, authored: authored, reviewing: reviewing)
                self.envCursors = cursors
                self.truncatedEnvs = truncated
                if host == nil || self.hosts.isEmpty {
                    self.hosts = merged.providers
                    self.hostsComplete = host == nil && failure == nil
                }
                self.overrides = PullRequestListLogic.settle(self.overrides, answered: merged.entries, now: Date().timeIntervalSince1970 * 1000)
                self.loadStats(merged.entries.filter { !periodic || $0.state == "open" }, gen: gen)
            }
            self.render()
            self.syncDetail()
        }
    }

    /// `pullRequests.listStats` for rows the listing left without line counts (`usePullRequestListStats`).
    private func loadStats(_ entries: [PullRequestListEntry], gen: Int) {
        let missing = entries.filter { $0.additions == 0 && $0.deletions == 0 && stats[PullRequestListLogic.key($0)] == nil }
        let byEnv = Dictionary(grouping: missing, by: { $0.environmentId ?? "" })
        for (env, rows) in byEnv where !env.isEmpty {
            let refs = rows.prefix(500).map { PullRequestRef(projectId: $0.projectId, host: $0.host, repository: $0.repository, number: $0.number).payload }
            Task { [weak self] in
                guard let self, let reply = try? await self.environments.request(env, "pullRequests.listStats", .object(["refs": .array(Array(refs))])),
                      let result = try? reply.decode(as: PullRequestListStatsResult.self), self.generation == gen else { return }
                for s in result.stats {
                    guard let row = rows.first(where: { $0.number == s.number && $0.repository == s.repository }) else { continue }
                    self.stats[PullRequestListLogic.key(row)] = (s.additions, s.deletions)
                }
                self.render()
            }
        }
    }

    // MARK: Rendering

    private func entry(for target: PullRequestSurfaceTarget) -> PullRequestListEntry? {
        answer?.result.entries.first { $0.environmentId == target.environmentId && $0.repository.lowercased() == target.repository.lowercased() && $0.number == target.number }
    }

    private func render() {
        var m = PullRequestsPageView.Model()
        m.sort = sort; m.state = state; m.involvement = involvement; m.host = host
        m.menuFilters = PullRequestListLogic.shownMenuFilters(query: query, menu: menuFilters)
        m.projectKey = projectKey
        m.server = scopedProject()?.env
        m.serverOptions = [PullRequestsPageView.HostOption(value: "", label: "All servers", kind: nil)]
            + capableEnvironments.map { PullRequestsPageView.HostOption(value: $0, label: environments.label($0) ?? $0, kind: environments.machine($0)) }
        m.searchText = PullRequestListLogic.parseQuery(query).text
        m.refreshing = refreshing || loading
        m.searchBusy = !query.trimmingCharacters(in: .whitespaces).isEmpty && (query.trimmingCharacters(in: .whitespacesAndNewlines) != sentQuery || loading)
        m.speedMode = speedMode
        m.closingKeys = closingKeys
        m.nowMs = TimestampFormat.nowMs()
        let projects = self.projects
        let errors = Dictionary((answer?.result.errors ?? []).map { ($0.projectId, $0.message) }, uniquingKeysWith: { a, _ in a })
        m.projects = projects.map { p in
            PullRequestsPageView.ProjectOption(key: p.id.rawValue, title: p.title, unavailable: errors[p.id.localId.rawValue],
                                               icon: ProjectIconSource(p))
        }
        // Hosts: the workspace's own, then what the server answered for each (`hostMenuOptions`).
        var expected: [(host: String, kind: String)] = []
        for p in projects {
            if let id = p.repositoryIdentity, let kind = id.provider, let h = id.pullRequestHost, !expected.contains(where: { $0.host == h }) { expected.append((h, kind)) }
        }
        // Opened with a saved host filter, the answer names only that host: the workspace's others stay listed
        // until an unfiltered answer arrives (`mergePullRequestHosts`, fc171536e4).
        let answered = hosts.map { (host: $0.host, kind: $0.kind) }
        let hostEntries: [(host: String, kind: String)] = hostsComplete ? answered
            : expected.map { e in answered.first { $0.host.lowercased() == e.host.lowercased() } ?? e }
                + answered.filter { a in !expected.contains { $0.host.lowercased() == a.host.lowercased() } }
        m.hostOptions = [PullRequestsPageView.HostOption(value: "", label: "All", kind: nil)] + hostEntries.map { e in
            let summary = hosts.first { $0.host == e.host }
            return PullRequestsPageView.HostOption(value: e.host, label: PullRequestListLogic.hostLabel(hostEntries, e), kind: e.kind,
                                                   unavailable: summary.map { $0.configured ? nil : ($0.detail ?? "This host could not be read.") } ?? nil)
        }
        m.showProvider = hostEntries.count > 1
        m.hostActions = PullRequestListLogic.hostActions(hosts)
        let viewers = answer?.result.viewers ?? [:]
        // The rows: involvement, local narrowing, search, then grouping and the sort.
        let typed = PullRequestListLogic.parseQuery(query)
        let localFilters = menuFilters.merging(typed.filters)
        func narrowed(_ rows: [PullRequestListEntry]) -> [PullRequestListEntry] {
            localFilters.isEmpty ? rows : rows.filter { PullRequestListLogic.matchesFilters($0, localFilters, viewer: PullRequestListLogic.viewer($0, viewers)) }
        }
        var rows = PullRequestListLogic.filterByInvolvement(answer?.result.entries ?? [], viewers: viewers, involvement: involvement)
        rows = narrowed(rows)
        let searchingHosts = Set((answer?.result.providers ?? []).filter(\.searchesOnHost).map(\.host))
        if typed.text.isEmpty {
            rows = rows.stableSortedByUpdated()
        } else {
            let settled = query.trimmingCharacters(in: .whitespacesAndNewlines) == sentQuery
            rows = PullRequestListLogic.rank(rows, typed.text).filter { (settled && searchingHosts.contains($0.host)) || PullRequestListLogic.matchesQuery($0, typed.text) }
        }
        var groups: [PullRequestListLogic.Group]
        if involvement != "all" {
            groups = [PullRequestListLogic.Group(key: .others, label: "", entries: rows)]
        } else if let a = answer?.authored, let r = answer?.reviewing, typed.text.isEmpty {
            groups = PullRequestListLogic.partition(rows, authored: narrowed(a), reviewRequested: narrowed(r))
        } else {
            groups = PullRequestListLogic.groupByInvolvement(rows, viewers: viewers)
        }
        groups = groups.map { g in
            var g = g
            g.entries = PullRequestListLogic.apply(overrides, to: g.entries.map { e in
                guard e.additions == 0, e.deletions == 0, let s = stats[PullRequestListLogic.key(e)] else { return e }
                var e = e; e.additions = s.0; e.deletions = s.1; return e
            }, state: state)
            return g
        }
        groups = PullRequestListLogic.sortGroups(groups, sort: sort, searchText: typed.text, involvement: involvement).filter { !$0.entries.isEmpty || $0.label.isEmpty }
        m.groups = groups
        let shown = groups.reduce(0) { $0 + $1.entries.count }
        let facetsSource = answer?.result.entries ?? []
        let facets = PullRequestListLogic.facets(facetsSource, state: state)
        m.authors = facets.authors
        m.labels = facets.labels
        m.truncated = answer?.result.truncated ?? false
        m.canLoadMore = pageSize < PullRequestListLogic.maxPageSize
        m.loadingMore = loading && answer != nil
        if let target = container.panelState.active?.pullRequest, container.panelState.isOpen,
           let e = answer?.result.entries.first(where: { $0.environmentId == target.environmentId && $0.number == target.number && $0.repository.lowercased() == target.repository.lowercased() }) {
            m.selectedKey = PullRequestListLogic.key(e)
        }
        // `listBody`.
        let filtered = !menuFilters.isEmpty || state != "open" || involvement != "all" || projectKey != nil || host != nil
        if !capabilityKnown {
            m.body = .ghost(caption: nil)
        } else if capableEnvironments.isEmpty {
            m.body = .unavailable(title: "Pull requests unavailable", message: "Update your T3 Code servers to browse pull requests.", retry: false)
        } else if answer == nil && loading {
            m.body = .ghost(caption: nil)
        } else if let error, shown == 0 {
            m.body = .unavailable(title: "Could not load pull requests", message: error, retry: true)
        } else if shown == 0 {
            let typedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if (sidebar?.snapshot?.projects ?? []).isEmpty {
                m.body = .noProjects
            } else if !typedQuery.isEmpty && (typedQuery != sentQuery || loading) {
                let shownQuery = typedQuery.count > 48 ? String(typedQuery.prefix(48)) + "…" : typedQuery
                m.body = .ghost(caption: "Searching every host for “\(shownQuery)”")
            } else if !typedQuery.isEmpty {
                m.body = .searchEmpty(query: typedQuery)
            } else if typedQuery != sentQuery {
                // `carriedToNothing` (_chat.pull-requests.tsx:1306-1309): a cleared search keeps the ghost until it settles.
                m.body = .ghost(caption: nil)
            } else {
                m.body = .empty(filtered: filtered, canLoadMore: (answer?.result.truncated ?? false) && pageSize < PullRequestListLogic.maxPageSize)
            }
        } else {
            m.body = .list
            m.errorBanner = error
        }
        m.panelAvailable = capableEnvironments.isEmpty ? nil : container.panelState.active?.pullRequest != nil
        m.panelOpen = container.panelState.isOpen
        page.model = m
    }

    /// `toggleRightPanel` (6347 PullRequestsPage.tsx:1237-1247): closing keeps the tabs; opening needs a pull request.
    private func togglePanel() {
        if container.panelState.isOpen { container.mutate { $0.isOpen = false } }
        else if container.panelState.active?.pullRequest != nil { container.mutate { $0.isOpen = true } }
    }

    // MARK: Paging

    /// "Load more pull requests": continue where each environment's listing stopped, raising the page
    /// only for the ones truncated without a cursor; with no cursors at all, read a bigger page.
    private func loadMore() {
        let next = PullRequestWriteLogic.loadMore(pageSize: pageSize, nextCursors: envCursors, truncatedEnvironments: truncatedEnvs)
        pageSize = next.pageSize
        guard let cursors = next.cursors, var answer else { reload(keepRows: true); return }
        let parsed = PullRequestListLogic.parseQuery(sentQuery)
        let filters = menuFilters.merging(parsed.filters)
        let scoped = scopedProject()
        let (state, involvement, host, pageSize, regrown) = (self.state, self.involvement, self.host, self.pageSize, next.regrown)
        let targets = capableEnvironments.filter { (scoped == nil || scoped?.env == $0) && PullRequestWriteLogic.continues($0, cursors: cursors, regrown: regrown) }
        let gen = generation
        loading = true
        render()
        Task { [weak self] in
            guard let self else { return }
            var newCursors = self.envCursors
            var truncated: [String] = []
            var failed: Set<String> = [], failure: String?
            for env in targets {
                let input = PullRequestPayloads.list(state: state, involvement: involvement, limit: pageSize, projectId: scoped?.projectId, host: host,
                                                     filters: filters, query: parsed.text.isEmpty ? nil : parsed.text, cursors: regrown.contains(env) ? nil : cursors[env])
                let r0: PullRequestListResult
                do {
                    r0 = try await self.environments.request(env, "pullRequests.list", input).decode(as: PullRequestListResult.self)
                } catch {
                    // A failed page keeps its environment retryable instead of dropping it (3fbbc675fc).
                    failed.insert(env)
                    let name = self.environments.label(env).flatMap { $0.isEmpty ? nil : $0 } ?? "Environment"
                    failure = "\(name): \(PullRequestDetailBinding.failure(error, number: 0).1)"
                    continue
                }
                var r = r0
                for i in r.entries.indices { r.entries[i].environmentId = env }
                // A regrown environment answers from the top again: its rows replace the ones it gave before.
                if regrown.contains(env) { answer.result.entries.removeAll { $0.environmentId == env } }
                let have = Set(answer.result.entries.map(PullRequestListLogic.key))
                answer.result.entries += r.entries.filter { !have.contains(PullRequestListLogic.key($0)) }
                newCursors[env] = r.nextCursors.isEmpty ? nil : r.nextCursors
                if r.truncated { truncated.append(env) }
            }
            guard self.generation == gen else { return }
            answer.result.truncated = !truncated.isEmpty
            self.answer = answer
            self.envCursors = newCursors
            self.truncatedEnvs = truncated
            if !failed.isEmpty { self.failedEnvs.formUnion(failed); self.error = failure }
            self.loading = false
            self.loadStats(answer.result.entries, gen: gen)
            self.render()
        }
    }

    // MARK: Row popovers

    /// A row's checks popover: the rollup now, the checks once `pullRequests.detail` answers (`LazyChecksBody`).
    private func showChecks(_ entry: PullRequestListEntry, from anchor: NSView) {
        guard let state = entry.checksState, let env = entry.environmentId else { return }
        let view = PullRequestChecksPopoverView(checksState: state, summary: nil, body: .loading)
        view.onOpenURL = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
        view.present(from: anchor)
        let ref = PullRequestRef(projectId: entry.projectId, host: capabilities.has(env, "threadPullRequests") ? entry.host : nil,
                                 repository: entry.repository, number: entry.number)
        Task { [weak view] in
            do {
                let d = try await self.environments.request(env, "pullRequests.detail", ref.payload).decode(as: PullRequestDetail.self)
                view?.body = .checks(d.checks)
            } catch {
                view?.body = .message(PullRequestDetailBinding.failure(error, number: entry.number).1)
            }
        }
    }

    /// A row's stack menu (`PullRequestStackPopover`): "Loading stack…", or the saved stack from linked threads
    /// while the read runs or after it fails (`usePullRequestStack`), then the layers; a pick opens it.
    private func showStack(_ entry: PullRequestListEntry, from anchor: NSView) {
        guard let membership = entry.stack, let env = entry.environmentId else { return }
        let ref = PullRequestRef(projectId: entry.projectId, host: entry.host, repository: entry.repository, number: entry.number)
        let saved = PullRequestWriteLogic.savedStack(PullRequestDetailBinding.savedLinks?(env) ?? [], reference: ref)
        let menu = MenuPopupView(items: PullRequestStackMenu.placeholder(number: membership.number, text: "Loading stack…"))
        guard let host = anchor.popupHost else { return }
        let popup = host.open(menu, trigger: anchor, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .none),
                              swallowsOutsideClick: true)
        menu.hostPopup = popup
        let show = { [weak self, weak menu] (stack: PullRequestStackDetail, notice: String?, stale: Bool) in
            guard let menu else { return }
            let items = PullRequestStackMenu.header(number: stack.number, notice: notice, stale: stale, onRetry: nil)
                + PullRequestStackMenu.layers(stack, current: entry.number, pending: false) { [weak self] number in
                    host.close(popup)
                    var e = entry
                    e.number = number
                    e.url = ChangeRequestURL.url(kind: e.provider, host: e.host, repository: e.repository, number: number) ?? e.url
                    self?.select(e)
                }
            menu.setItems(items)
            host.reposition(popup)
        }
        if let saved {
            show(saved, PullRequestWriteLogic.stackNotice(hasData: true, isSuccess: false, isPending: true, error: false), false)
        }
        Task { [weak self, weak menu] in
            guard let self, let menu else { return }
            do {
                let value = try await self.environments.request(env, "pullRequests.stack", ref.payload)
                guard value != .null, let stack = try? value.decode(as: PullRequestStackDetail.self) else {
                    menu.setItems(PullRequestStackMenu.placeholder(number: membership.number, text: "This pull request is no longer in a stack."))
                    host.reposition(popup)
                    return
                }
                show(stack, nil, false)
            } catch {
                if let saved {
                    show(saved, PullRequestWriteLogic.stackNotice(hasData: true, isSuccess: false, isPending: false, error: true), true)
                    return
                }
                menu.setItems(PullRequestStackMenu.placeholder(number: membership.number, text: PullRequestDetailBinding.failure(error, number: entry.number).1))
                host.reposition(popup)
            }
        }
    }

    // MARK: Selection and actions

    private func select(_ entry: PullRequestListEntry) {
        container.mutate {
            $0.openPullRequest(PullRequestSurfaceTarget(environmentId: entry.environmentId, projectId: entry.projectId, host: entry.host,
                                                        repository: entry.repository, number: entry.number, url: entry.url))
        }
        container.pullRequestStatus[PullRequestSurfaceTarget(environmentId: entry.environmentId, projectId: entry.projectId, host: entry.host,
                                                             repository: entry.repository, number: entry.number).surfaceId] = PullRequestStateTone(state: entry.state, isDraft: entry.isDraft)
        render()
    }

    private func syncDetail() {
        guard container.panelState.isOpen, let target = container.panelState.active?.pullRequest, let env = target.environmentId else {
            render()
            return
        }
        container.lazyDetail.set(\.linkItemTitle, capabilities.has(env, "threadPullRequests") ? "Link to thread" : nil)
        detail.show(environmentId: env, target: target)
        render()
    }

    /// Shift's quick actions (PullRequestSpeedActions.tsx): close, merge, ready, reopen.
    private func speedAction(_ entry: PullRequestListEntry, _ action: String) {
        guard let env = entry.environmentId else { return }
        let ref = PullRequestRef(projectId: entry.projectId, host: entry.host, repository: entry.repository, number: entry.number)
        Task { [weak self] in
            guard let self else { return }
            var method: String?
            if action == "merge" {
                // The merge method needs the detail (`resolveMergeMethod`).
                guard let d = try? await self.environments.request(env, "pullRequests.detail", ref.payload).decode(as: PullRequestDetail.self) else { return }
                let allowed = PullRequestDetailLogic.allowedMergeMethods(d)
                guard !allowed.isEmpty else { self.toast("No merge method is available for this repository.", nil, .error); return }
                method = PullRequestDetailLogic.selectedMergeMethod(allowed, preferred: UserDefaults.standard.string(forKey: PullRequestDetailBinding.mergeMethodKey) ?? "merge")
            }
            do {
                _ = try await self.environments.request(env, "pullRequests.runAction", PullRequestPayloads.action(ref, action: action, mergeMethod: method))
                if action != "merge", let o = PullRequestListLogic.override(after: action, entry: entry, now: Date(), token: self.nextToken()) {
                    self.overrides[PullRequestListLogic.key(entry)] = o
                }
                self.toast(PullRequestDetailLogic.actionSuccess(action, provider: entry.provider), nil, .success)
                self.reload(keepRows: true)
            } catch {
                self.toast(PullRequestDetailLogic.actionFailure(action, provider: entry.provider), PullRequestDetailBinding.failure(error, number: entry.number).1, .error)
            }
        }
    }

    /// `usePullRequestCloseBatch` (6360 usePullRequestActions.ts:311-379): closes a sweep's rows at once, then one
    /// toast with the count and the first three failures.
    private func closeBatch(_ entries: [PullRequestListEntry]) {
        let batch = entries.filter { $0.state == "open" && $0.environmentId != nil && !closingKeys.contains(PullRequestListLogic.key($0)) }
        guard !batch.isEmpty else { return }
        batch.forEach { closingKeys.insert(PullRequestListLogic.key($0)) }
        render()
        // All at once, each row settling as its own reply lands.
        let closes = batch.map { entry in
            Task { @MainActor [weak self] () -> String? in
                guard let self else { return nil }
                let ref = PullRequestRef(projectId: entry.projectId, host: entry.host, repository: entry.repository, number: entry.number)
                let key = PullRequestListLogic.key(entry)
                defer { self.closingKeys.remove(key); self.render() }
                do {
                    _ = try await self.environments.request(entry.environmentId!, "pullRequests.runAction", PullRequestPayloads.action(ref, action: "close", mergeMethod: nil))
                    if let o = PullRequestListLogic.override(after: "close", entry: entry, now: Date(), token: self.nextToken()) { self.overrides[key] = o }
                    return nil
                } catch {
                    return "#\(entry.number): \(PullRequestDetailBinding.failure(error, number: entry.number).1)"
                }
            }
        }
        Task { [weak self] in
            var failures: [String] = []
            for close in closes { if let failure = await close.value { failures.append(failure) } }
            guard let self else { return }
            let closed = batch.count - failures.count
            self.toast(PullRequestListLogic.batchCloseTitle(closed: closed, total: batch.count, failed: !failures.isEmpty),
                       failures.isEmpty ? nil : failures.prefix(3).joined(separator: "\n"), failures.isEmpty ? .success : .error)
            self.reload(keepRows: true)
        }
    }

    private func toast(_ title: String, _ message: String?, _ kind: ToastQueue.Kind) {
        _ = container.toasts.show(ToastView(title: title, message: message, kind: kind))
    }
}

private extension Array where Element == PullRequestListEntry {
    /// Newest update first once nothing is typed (`toSorted` by `updatedAt`, stable).
    func stableSortedByUpdated() -> [PullRequestListEntry] {
        enumerated().sorted { a, b in a.element.updatedAt != b.element.updatedAt ? a.element.updatedAt > b.element.updatedAt : a.offset < b.offset }.map(\.element)
    }
}
