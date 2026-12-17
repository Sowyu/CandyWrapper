import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// The built-in browser (PreviewView.tsx, ServerBrowserSurface.tsx, ThreadPreviewMiniPlayer.tsx).
/// Every tab is a server tab: the T3 server runs it in its own headless Chrome and this app views
/// and steers it over `/api/preview-stream` (previewRuntime.ts:20-29 picks `server` for every client
/// without a desktop browser runtime). The open thread's tabs come from `preview.list` plus
/// `subscribePreviewEvents`; a tab streams only while its panel tab or the floating player shows.
@MainActor
final class BrowserController {
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private weak var files: FilesController?
    private var view: BrowserPanelView { panel.browserPanel }

    /// `capabilities.serverBrowser` per environment, from its descriptor.
    private var serverBrowser: [String: Bool] = [:]
    private var localServerStop: [String: Bool] = [:]
    private var stoppingServer: String?
    private var profileObserver: Int?
    private var occlusionObserver: NSObjectProtocol?
    isolated deinit {
        if let profileObserver { ClientSettingsStore.shared.removeObserver(profileObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        // A pop-out window's controller goes with its window: its preview streams end with it.
        for stream in eventStreams.values { stream.task.cancel() }
        for task in profileReports.values { task.cancel() }
        listTask?.cancel()
        discovery?.task.cancel()
        panelStream?.client.stop()
        miniStream?.client.stop()
    }
    private var profileReports: [String: Task<Void, Never>] = [:]
    private var capabilityTasks: Set<String> = []
    /// One `subscribePreviewEvents` per environment with an open thread.
    private var eventStreams: [String: (session: ShellSession, task: Task<Void, Never>)] = [:]
    /// Tab state per scoped thread key.
    private var states: [String: ThreadPreviewState] = [:]
    private var threadId: ThreadId?
    private var listTask: Task<Void, Never>?
    /// Tabs each thread had at the last reveal check, with their reveal request ids.
    private var revealBaseline: [String: [String: String]] = [:]

    private final class Stream {
        let key: String
        let tabId: String
        let client: PreviewStreamClient
        /// The session whose route and token the client's tickets use.
        weak var owner: ShellSession?
        var refusals = 0
        var chooser: String?
        var cap: CGSize
        init(key: String, tabId: String, client: PreviewStreamClient, owner: ShellSession, cap: CGSize) {
            self.key = key; self.tabId = tabId; self.client = client; self.owner = owner; self.cap = cap
        }
    }
    /// The panel's viewer and the floating player's.
    private var panelStream: Stream?
    private var miniStream: Stream?
    /// The panel viewer has control of its tab (the chrome row is live).
    private var panelControl = false
    private var panelFramed = false

    /// The floating player's tab per thread key, and where it was dragged.
    private var miniTab: [String: String] = [:] {
        didSet { miniThread = miniThread.filter { miniTab[$0.key] != nil } }
    }
    /// A floating tab that belongs to a side chat, by host key (`PreviewMiniPlayerSource.threadId`, 6360 #55300).
    private var miniThread: [String: ThreadId] = [:]
    /// The side chat this thread's panel shows (`rightPanelHostRef`): its agent's revealed tabs float over this chat.
    var hostedSideChat: () -> ThreadId? = { nil }
    private var sideThread: ThreadId?
    private var sideListTask: Task<Void, Never>?

    private var discovery: (environmentId: String, configured: [String], task: Task<Void, Never>)?
    private var discovered: [String: DiscoveredLocalServerList] = [:]
    weak var ports: PortForwardController? {
        didSet { ports?.onServersChange = { [weak self] in self?.renderThreadServers() } }
    }
    private var forwardingPort: Int?
    private var history = BrowserHistory()
    private static let historyKey = "browser.history.v1"
    private var favicons: [String: NSImage] = [:]
    private var faviconRequests: Set<String> = []

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, files: FilesController) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        self.files = files
        if let data = UserDefaults.standard.data(forKey: Self.historyKey), let h = try? JSONDecoder().decode(BrowserHistory.self, from: data) { history = h }
        files.browserURL = { [weak self] tabId in self?.currentState?.sessions[tabId]?.navStatus.url }
        files.onBrowserTabsClosed = { [weak self] tabs in self?.closeTabs(tabs) }
        files.onReopenBrowser = { [weak self] thread, url in self?.reopen(thread: thread, url: url) }
        panel.onAddBrowser = { [weak self] in self?.createTab() }
        panel.onAddBrowserInProfile = { [weak self] id in self?.openTab(url: nil, profileId: id) }
        Self.showProfiles(in: panel)
        profileObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            guard let self, !keys.isDisjoint(with: ["browserProfiles", "browserDefaultProfileId"]) else { return }
            Self.showProfiles(in: self.panel)
            for (env, supported) in self.serverBrowser where supported { self.reportProfiles(env) }
        }
        panel.onDetailsServersVisibilityChange = { [weak self] in self?.render() }
        panel.lazyDetailsCard.configure { [weak self] card in
            card.servers.onOpen = { [weak self] server, external in self?.openThreadServer(server, external: external) }
            card.servers.onStop = { [weak self] server in self?.stopThreadServer(server) }
            card.servers.onToggleForward = { [weak self] server in self?.toggleForward(server) }
        }
        wireChrome()
        wireViewer(view.viewer, mini: false)
        wireViewer(panel.miniPlayer.viewer, mini: true)
        panel.miniPlayer.onOpenInPanel = { [weak self] in
            guard let self, let key = self.threadKey, let tab = self.miniTab[key], self.miniThread[key] == nil else { return }
            self.miniTab[key] = nil
            self.panel.mutatePanel { $0.openBrowser(tab); return [] }
            self.render()
        }
        panel.miniPlayer.onClose = { [weak self] in
            guard let self, let key = self.threadKey else { return }
            self.miniTab[key] = nil
            self.render()
        }
        panel.onDuplicateBrowser = { [weak self] tabId in self?.duplicateTab(tabId) }
        panel.miniPlayer.onResize = { [weak self] size in self?.panel.miniPlayerSize = size }
        panel.miniPlayer.onMove = { [weak self] origin in self?.panel.miniPlayerOrigin = origin }
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
    }

    private var threadKey: String? { threadId?.rawValue }
    private var currentState: ThreadPreviewState? { threadKey.flatMap { states[$0] } }

    // MARK: Thread

    /// The panel's thread or state changed (`FilesController.onSync`).
    func sync() {
        let id = files?.currentThreadId
        if id != threadId { switchThread(id) }
        syncSideChat()
        render()
    }

    /// `PreviewSessionSync` runs for a side chat too since 14bd0d33e4 (ChatView.tsx at 6360): its tab list follows
    /// the same environment event stream as the host's.
    private func syncSideChat() {
        let side = hostedSideChat().flatMap { $0 != threadId && $0.environmentId != nil && $0.environmentId == threadId?.environmentId ? $0 : nil }
        guard side != sideThread else { return }
        if let old = sideThread {
            for (host, thread) in miniThread where thread == old { miniTab[host] = nil }
            states[old.rawValue] = nil
            revealBaseline[old.rawValue] = nil
        }
        sideThread = side
        sideListTask?.cancel()
        sideListTask = nil
        if let side, let env = side.environmentId, serverBrowser[env] == true { fetchList(side) }
    }

    private func switchThread(_ id: ThreadId?) {
        threadId = id
        listTask?.cancel()
        stopStream(mini: false)
        stopStream(mini: true)
        panel.miniPlayerOrigin = nil
        panel.miniPlayerSize = nil
        guard let id, let env = id.environmentId else {
            panel.browserAvailable = false
            return
        }
        panel.browserAvailable = serverBrowser[env] ?? false
        ensureCapability(env)
        for (e, s) in eventStreams where e != env { s.task.cancel(); eventStreams[e] = nil }
        if serverBrowser[env] == true { startSync(env, thread: id) }
    }

    private func ensureCapability(_ env: String) {
        guard serverBrowser[env] == nil, !capabilityTasks.contains(env), let shell = environments.session(env) else { return }
        capabilityTasks.insert(env)
        Task { [weak self] in
            let descriptor = try? await shell.http.descriptor()
            let supported = descriptor?.capability("serverBrowser")
            guard let self else { return }
            self.capabilityTasks.remove(env)
            guard let supported else { return }
            self.serverBrowser[env] = supported
            self.localServerStop[env] = descriptor?.capability("localServerStop") ?? false
            if supported { self.reportProfiles(env) }
            if let id = self.threadId, id.environmentId == env {
                self.panel.browserAvailable = supported
                if supported { self.startSync(env, thread: id) }
                if supported, let side = self.sideThread, side.environmentId == env { self.fetchList(side) }
                self.render()
            }
        }
    }

    /// `usePreviewSession`: the authoritative list, then the environment's event stream.
    private func startSync(_ env: String, thread: ThreadId) {
        guard let shell = environments.session(env) else { return }
        if eventStreams[env]?.session !== shell {
            eventStreams[env]?.task.cancel()
            let task = shell.supervisor.subscribe(PreviewRPC.events, payload: { .object([:]) }, handler: { [weak self] event in
                guard case .value(let json) = event, let e = try? JSONValueDecoder().decode(PreviewEvent.self, from: json) else { return }
                await MainActor.run { self?.apply(e, environmentId: env) }
            })
            eventStreams[env] = (shell, task)
        }
        fetchList(thread)
    }

    private func fetchList(_ thread: ThreadId) {
        guard let env = thread.environmentId, let shell = environments.session(env) else { return }
        let side = thread == sideThread && thread != threadId
        (side ? sideListTask : listTask)?.cancel()
        let task = Task { [weak self] in
            guard let reply = try? await shell.supervisor.request(PreviewRPC.list, payload: .object(["threadId": .string(thread.localId.rawValue)])),
                  let list = try? JSONValueDecoder().decode(PreviewListResult.self, from: reply), !Task.isCancelled, let self else { return }
            self.mutateState(thread) { $0.reconcile(list) }
        }
        if side { sideListTask = task } else { listTask = task }
    }

    private func apply(_ event: PreviewEvent, environmentId: String) {
        let key = EnvironmentScope.key(environmentId, event.threadId)
        guard states[key] != nil || key == threadKey || key == sideThread?.rawValue else { return }
        let thread = ThreadId(key)
        var refetch = false
        mutateState(thread) { refetch = !$0.apply(event) }
        if refetch, thread == threadId || thread == sideThread { fetchList(thread) }
    }

    /// Applies a change to a thread's tabs and lets the panel follow (`reconcileBrowserSurfaces`
    /// runs only when the tab set changed, as ChatView's effect does).
    private func mutateState(_ thread: ThreadId, _ change: (inout ThreadPreviewState) -> Void) {
        let key = thread.rawValue
        var state = states[key] ?? ThreadPreviewState()
        let before = state
        change(&state)
        guard state != before else { return }
        states[key] = state
        if thread == sideThread, thread != threadId, let host = threadKey {
            followSideChat(thread, before: before, state: state, host: host)
            render()
            return
        }
        guard thread == threadId else { return }
        let surfacesBefore = panel.panelState.surfaces
        let panelTabBefore = panel.panelState.active?.browserTabId
        // A closed popup returns to the tab that opened it, while that tab is still open (agentOpenedPreviews.ts at 6347, #50431).
        var openers: [String: String] = [:]
        for closed in before.sessions.values {
            if let opener = closed.openerTabId, state.sessions[closed.tabId] == nil, state.sessions[opener] != nil { openers[closed.tabId] = opener }
        }
        if Set(state.sessions.keys) != Set(before.sessions.keys) || state.panelTabIds.hidden != before.panelTabIds.hidden {
            let tabs = state.panelTabIds
            if state.listLoaded { panel.mutatePanel { $0.reconcileBrowser(tabIds: tabs.all, hidden: tabs.hidden, openers: openers); return [] } }
        }
        // The panel's tab closed: the active tab follows the panel's next surface, not the newest session, so the
        // browser shortcut reopens what the panel shows (`followPreviewSessions`, agentOpenedPreviews.ts at 6316, #53149).
        if let gone = panelTabBefore, state.sessions[gone] == nil,
           let next = panel.panelState.active?.browserTabId, state.sessions[next] != nil, state.activeTabId != next {
            state.setActive(next)
            states[key] = state
        }
        checkReveals(state, key: key, surfaces: surfacesBefore)
        if let tab = miniTab[key], miniThread[key] == nil, state.listLoaded, state.sessions[tab] == nil { miniTab[key] = openers[tab] }
        recordTitles(state, since: before)
        render()
    }

    /// An agent's new revealed tab floats over the chat unless the panel already lists it
    /// (ChatView.tsx:5529-5568, `browserAutoShowFloatingPreview` default on).
    private func checkReveals(_ state: ThreadPreviewState, key: String, surfaces: [RightPanelSurface]) {
        guard state.listLoaded else { return }
        let server = state.sessions.values.filter(\.isServerTab)
        let next = Dictionary(server.map { ($0.tabId, $0.revealRequest?.id ?? "") }, uniquingKeysWith: { a, _ in a })
        let previous = revealBaseline[key]
        revealBaseline[key] = next
        guard let previous else { return }
        for session in server {
            let requested = session.revealRequest
            let fresh = requested.map { previous[session.tabId] != $0.id } ?? (previous[session.tabId] == nil)
            guard fresh, session.reveal == true else { continue }
            let surface = surfaces.first { $0.browserTabId == session.tabId }
            if let surface, requested?.force == true {
                panel.mutatePanel { $0.activate(surface.id); return [] }
                // `revealServerTabs` makes the revealed tab the active one too (agentOpenedPreviews.ts at 6316, #53149).
                states[key]?.setActive(session.tabId)
            } else if surface == nil || !panel.panelState.isOpen, ClientSettingsStore.shared.current.bool("browserAutoShowFloatingPreview") {
                miniTab[key] = session.tabId
                miniThread[key] = nil
            }
        }
    }

    /// `revealServerTabs` and `followPreviewSessions` for the side chat in this thread's panel (agentOpenedPreviews.ts
    /// at 6360, 14bd0d33e4): the host's panel can't hold another thread's browser, so a revealed tab floats over this
    /// chat, and a closed one hands the float to its opener or closes it.
    private func followSideChat(_ thread: ThreadId, before: ThreadPreviewState, state: ThreadPreviewState, host: String) {
        guard state.listLoaded else { return }
        let key = thread.rawValue
        let server = state.sessions.values.filter(\.isServerTab)
        let next = Dictionary(server.map { ($0.tabId, $0.revealRequest?.id ?? "") }, uniquingKeysWith: { a, _ in a })
        let previous = revealBaseline[key]
        revealBaseline[key] = next
        if let previous {
            let autoShow = ClientSettingsStore.shared.current.bool("browserAutoShowFloatingPreview")
            for session in server {
                let requested = session.revealRequest
                let fresh = requested.map { previous[session.tabId] != $0.id } ?? (previous[session.tabId] == nil)
                guard fresh, session.reveal == true, autoShow || requested?.force == true else { continue }
                miniTab[host] = session.tabId
                miniThread[host] = thread
            }
        }
        guard miniThread[host] == thread, let tab = miniTab[host], state.sessions[tab] == nil else { return }
        let opener = before.sessions[tab]?.openerTabId.flatMap { state.sessions[$0] != nil ? $0 : nil }
        miniTab[host] = opener
        if opener != nil { miniThread[host] = thread }
    }

    // MARK: Rendering

    /// The page the panel's browser tab shows, for `thread.copyReference`; nil while it is idle.
    var panelURL: String? {
        guard let tab = panelTab?.tabId, let url = currentState?.sessions[tab]?.navStatus.url, !url.isEmpty else { return nil }
        return url
    }

    /// The browser is the right panel's open tab (`activeThreadPreviewOpen`, CommandPalette.tsx:932 at 6316).
    var isPanelOpen: Bool { panel.panelState.isOpen && panelTab != nil }

    /// `preview.find`. T3 finds only in its desktop app's own tabs (`canFindInPage` needs `!isServerTab`,
    /// PreviewView.tsx:410-423 at 6316); every tab here is a server tab, so this is T3's answer for one.
    // ponytail: no find bar, since server tabs have no find; add one (Chromium's find over the stream) once T3's server offers it
    func findOnPage() {
        panel.toasts.show(ToastView(title: "Find on page isn't available for this page", kind: .info))
    }

    /// The tab the panel's browser surface shows: its own, or the thread's active one for the placeholder.
    private var panelTab: (surface: RightPanelSurface, tabId: String?)? {
        guard let active = panel.panelState.active, active.kind == .browser else { return nil }
        return (active, active.browserTabId ?? currentState?.activeTabId)
    }

    private var windowVisible: Bool {
        guard let window = panel.window else { return false }
        return window.occlusionState.contains(.visible) && !window.isMiniaturized
    }

    /// Settings, Usage and Pull requests take the thread panel out of the window: its streams and
    /// discovery stop at once, and come back when the panel returns.
    func threadRouteChanged() { render() }

    private func render() {
        let state = currentState ?? ThreadPreviewState()
        // Tab titles and favicons.
        var titles: [String: String] = [:], icons: [String: NSImage] = [:]
        for surface in panel.panelState.surfaces where surface.kind == .browser {
            guard let tab = surface.browserTabId, let snapshot = state.sessions[tab] else { continue }
            titles[surface.id] = snapshot.tabTitle
            if let url = PreviewURL.faviconURL(for: snapshot.navStatus.url) {
                if let image = favicons[url.absoluteString] { icons[surface.id] = image } else { fetchFavicon(url) }
            }
        }
        panel.browserTitles = titles
        panel.browserFavicons = icons

        let visible = panel.panelState.isOpen && windowVisible && panel.window != nil
        if let (_, tabId) = panelTab, visible {
            renderPanel(tabId: tabId, state: state)
        } else {
            stopStream(mini: false)
            if !detailsServersVisible { stopDiscovery() }
        }
        renderThreadServers()

        // The floating player: its tab unless the panel shows that tab right now.
        let key = threadKey
        // `dockFloatingPreviewInPanel` (agentOpenedPreviews.ts:347-358 at 6316): the float ends once the panel shows its tab.
        // A side chat's float shows that chat's tab, which the host's panel never holds.
        let source = key.flatMap { miniThread[$0] }
        if source == nil, let key, let floating = miniTab[key], panel.panelState.isOpen, panelTab?.tabId == floating { miniTab[key] = nil }
        let tab = key.flatMap { miniTab[$0] }
        let floatState = source.flatMap { states[$0.rawValue] } ?? state
        let shownInPanel = source == nil && panel.panelState.isOpen && panelTab?.tabId == tab
        panel.miniPlayer.opensInPanel = source == nil
        if let tab, let snapshot = floatState.sessions[tab], snapshot.isServerTab, !shownInPanel, windowVisible {
            panel.miniPlayerShown = true
            ensureStream(mini: true, tabId: tab, thread: source)
        } else {
            panel.miniPlayerShown = false
            stopStream(mini: true)
        }
        view.chrome.pictureInPictureActive = tab != nil && tab == panelTab?.tabId
    }

    private func renderPanel(tabId: String?, state: ThreadPreviewState) {
        let snapshot = tabId.flatMap { state.sessions[$0] }
        let isServer = snapshot?.isServerTab ?? false
        let nav = snapshot?.navStatus ?? .idle
        let inputDisabled = isServer && !panelControl
        let chrome = view.chrome
        chrome.url = nav.url ?? ""
        chrome.loading = nav.isLoading || (isServer && !nav.isIdle && !nav.isFailed && !panelFramed)
        chrome.canGoBack = (snapshot?.canGoBack ?? false) && !inputDisabled
        chrome.canGoForward = (snapshot?.canGoForward ?? false) && !inputDisabled
        chrome.refreshDisabled = nav.isIdle || inputDisabled
        chrome.inputDisabled = inputDisabled
        if tabId == nil { chrome.onOpenExternal = nil } else { chrome.onOpenExternal = { [weak self] in self?.openExternal() } }
        if tabId == nil || !isServer {
            chrome.onPictureInPicture = nil
        } else {
            chrome.onPictureInPicture = { [weak self] in self?.togglePictureInPicture() }
        }
        chrome.pictureInPictureDisabled = nav.isFailed
        if snapshot == nil { chrome.onMore = nil } else { chrome.onMore = { [weak self] anchor in self?.showMoreMenu(anchor) } }

        view.hasServerTab = isServer
        view.fixedViewport = isServer && snapshot?.hasFixedViewport == true ? snapshot?.viewport : nil
        if let tabId {
            view.deviceToolbar.onChange = { [weak self] setting in try await self?.resize(tabId, setting) }
        }
        switch nav {
        case .idle: view.body = .empty
        case .loadFailed(let url, _, let code, let description, let download):
            view.body = .unreachable
            if let download {
                view.unreachable.onDownload = { [weak self] in self?.saveDownload(id: download.id, fileName: download.fileName) }
                view.unreachable.content = .fileNotShown(url: url, fileName: download.fileName)
            } else {
                view.unreachable.content = .failed(url: url, code: code, description: description)
            }
        default: view.body = .page
        }
        if isServer, let tabId { ensureStream(mini: false, tabId: tabId) } else { stopStream(mini: false) }
        if view.body == .empty { renderEmptyState() } else if !detailsServersVisible { stopDiscovery() }
    }

    private var detailsServersVisible: Bool { panel.detailsOpen && windowVisible && panel.window != nil }

    private func renderThreadServers() {
        guard let id = threadId, let env = id.environmentId else { return }
        if detailsServersVisible, serverBrowser[env] == true {
            startDiscovery(env, configured: LocalServerDiscovery.boundConfiguredUrls(configuredUrls()))
        }
        guard let card = panel.lazyDetailsCard.loaded else { return }
        let servers = detailsServersVisible ? ThreadServerPresentation.servers(discovered[env]?.servers ?? [], threadId: id.localId.rawValue) : []
        let auth = environments.authSession(env)
        card.servers.configure(servers: servers, supportsStop: localServerStop[env] == true,
                               canOpen: auth?.grants(AuthScopes.previewOperate) == true,
                               canStop: auth?.grants(AuthScopes.terminalOperate) == true, stopping: stoppingServer,
                               forwarding: forwarding(env, servers: servers))
    }

    /// A shown server on a machine that may forward asks once per connection whether that machine is this Mac.
    private func forwarding(_ env: String, servers: [DiscoveredLocalServer]) -> ThreadServersView.Forwarding {
        guard !servers.isEmpty, let ports, ports.canForward(env) else { return .init() }
        ports.probeOnce(env)
        let local = ports.forwards.filter { $0.environmentId == env }.map { ($0.remotePort, $0.localPort) }
        return .init(allowed: ports.locality(env) == .remote, localPorts: Dictionary(local, uniquingKeysWith: { a, _ in a }), busyPort: forwardingPort)
    }

    private func toggleForward(_ server: DiscoveredLocalServer) {
        guard let env = threadId?.environmentId, let ports, forwardingPort == nil else { return }
        if let forward = ports.find(env, port: server.port) { return ports.stop(forward) }
        forwardingPort = server.port
        renderThreadServers()
        Task { [weak self] in
            do { _ = try await ports.forward(env, port: server.port) }
            catch { self?.showForwardFailure(server.port, error) }
            self?.forwardingPort = nil
            self?.renderThreadServers()
        }
    }

    private func showForwardFailure(_ port: Int, _ error: Error) {
        panel.toasts.show(ToastView(title: "Could not forward port \(port)", message: PortForwardController.message(error), kind: .error))
    }

    /// The open thread's servers as discovery last reported them, for "Forwarded ports". Nothing new is subscribed.
    func threadServers(_ id: ThreadId) -> [DiscoveredLocalServer] {
        guard let env = id.environmentId else { return [] }
        return ThreadServerPresentation.servers(discovered[env]?.servers ?? [], threadId: id.localId.rawValue)
    }

    private func openThreadServer(_ server: DiscoveredLocalServer, external: Bool) {
        guard let env = threadId?.environmentId, environments.authSession(env)?.grants(AuthScopes.previewOperate) == true else { return }
        guard external else { return openTab(url: server.url) }
        // Another machine's loopback opens here through a forward; only a confirmed local environment opens
        // directly (ThreadServersPanel.tsx:107-147 at 6316).
        if let ports, ports.canForward(env), ports.locality(env) != .local {
            Task { [weak self] in
                do {
                    let forward = try await ports.forward(env, port: server.port)
                    if let url = forward.url(for: server.url) { NSWorkspace.shared.open(url) }
                } catch LoopbackTunnelError.sameMachine {
                    if let url = URL(string: server.url) { NSWorkspace.shared.open(url) }
                } catch {
                    self?.showForwardFailure(server.port, error)
                }
            }
            return
        }
        // T3 3814 browserTargetResolver.ts resolves loopback to the selected environment's host, and
        // 6347 does the same for the wildcard [::] (#51763).
        guard var url = URLComponents(string: server.url) else { return }
        if let host = url.host, PreviewURL.isLoopbackHost(host) || PreviewURL.isWildcardHost(host),
           let route = environments.routeInUse(env), EnvironmentRoute.kind(route) != .public,
           let target = route.host, !PreviewURL.isLoopbackHost(target) { url.host = target }
        guard let resolved = url.url else { return }
        // Without a forward, a remote environment's localhost would open this machine's instead.
        if let ports, ports.tunnelsLoopback(env), ports.locality(env) != .local, PortForward.loopbackWebPort(resolved) != nil {
            panel.toasts.show(ToastView(title: "Unable to open in browser",
                                        message: "localhost:\(server.port) runs on another machine, and port forwarding isn't available for it right now.", kind: .error))
            return
        }
        NSWorkspace.shared.open(resolved)
    }

    private func stopThreadServer(_ server: DiscoveredLocalServer) {
        guard let env = threadId?.environmentId, let shell = environments.session(env), stoppingServer == nil,
              let input = ThreadServerPresentation.stopInput(server, supported: localServerStop[env] == true,
                permitted: environments.authSession(env)?.grants(AuthScopes.terminalOperate) == true) else { return }
        guard let thread = threadId,
              ThreadServerPresentation.servers(discovered[env]?.servers ?? [], threadId: thread.localId.rawValue).contains(server) else { return }
        let key = ThreadServersView.key(server)
        stoppingServer = key
        renderThreadServers()
        Task { [weak self] in
            do { _ = try await shell.supervisor.request(PreviewRPC.stopLocalServer, payload: input) }
            catch {
                self?.panel.toasts.show(ToastView(title: "Could not stop server", message: String(describing: error), kind: .error))
            }
            guard let self, self.stoppingServer == key else { return }
            self.stoppingServer = nil
            self.renderThreadServers()
        }
    }

    // MARK: Empty state

    private var projectKey: String? {
        guard let id = threadId, let env = id.environmentId,
              let thread = sidebar?.snapshot?.threads.first(where: { $0.id == id }) else { return nil }
        return env + ":" + thread.projectId.rawValue
    }

    private func renderEmptyState() {
        guard let id = threadId, let env = id.environmentId else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let recents = (projectKey.map { history.entries($0) } ?? []).filter { URL(string: $0.url) != nil }.prefix(BrowserHistory.shown).map { e in
            BrowserEmptyStateView.Recent(url: e.url, title: e.title,
                                         visited: TimestampFormat.formatRelativeTimeLabel(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: e.lastVisitedAt / 1000)), nowMs: now))
        }
        let configured = LocalServerDiscovery.boundConfiguredUrls(configuredUrls())
        let list = discovered[env]
        let servers = LocalServerDiscovery.merge(scanner: list?.servers ?? [], configuredUrls: configured, configuredUrlProbing: list?.configuredUrlProbing)
        view.empty.apply(recents: Array(recents), servers: servers)
        startDiscovery(env, configured: configured)
    }

    /// `getConfiguredPreviewUrls`: the project's scripts' `previewUrl`s.
    private func configuredUrls() -> [String] {
        guard let id = threadId, let thread = sidebar?.snapshot?.threads.first(where: { $0.id == id }),
              let project = sidebar?.snapshot?.projects.first(where: { $0.id == thread.projectId }) else { return [] }
        return project.scripts.compactMap { $0["previewUrl"]?.stringValue }
    }

    /// `subscribeDiscoveredLocalServers` while the empty state shows.
    private func startDiscovery(_ env: String, configured: [String]) {
        if let d = discovery, d.environmentId == env, d.configured == configured { return }
        stopDiscovery()
        guard let shell = environments.session(env) else { return }
        let payload: JSONValue = configured.isEmpty ? .object([:]) : .object(["configuredUrls": .array(configured.map { .string($0) })])
        let task = shell.supervisor.subscribe(PreviewRPC.discoveredServers, payload: { payload }, handler: { [weak self] event in
            guard case .value(let json) = event, let list = try? JSONValueDecoder().decode(DiscoveredLocalServerList.self, from: json) else { return }
            await MainActor.run {
                guard let self, self.discovered[env] != list else { return }
                self.discovered[env] = list
                self.render()
            }
        })
        discovery = (env, configured, task)
    }

    private func stopDiscovery() {
        discovery?.task.cancel()
        discovery = nil
    }

    // MARK: Streams

    private func ensureStream(mini: Bool, tabId: String, thread: ThreadId? = nil) {
        guard let id = thread ?? threadId, let env = id.environmentId, let shell = environments.session(env) else { return stopStream(mini: mini) }
        let key = "\(id.rawValue)\u{0}\(tabId)"
        // A replaced session (re-pairing) gets a new client on its own route and token.
        if let s = mini ? miniStream : panelStream, s.key == key, s.owner === shell { return }
        stopStream(mini: mini)
        let viewer = mini ? panel.miniPlayer.viewer : view.viewer
        viewer.reset()
        viewer.accessDenied = false
        viewer.hostSetup = nil
        viewer.unavailable = nil
        let scale = panel.window?.backingScaleFactor ?? 2
        // The frame cap in device px grows with the surface and never shrinks (`cap`).
        let size = mini ? CGSize(width: 1280, height: 800) : view.bounds.size
        let cap = CGSize(width: max(1, size.width * scale).rounded(), height: max(1, size.height * scale).rounded())
        startClient(key: key, tabId: tabId, mini: mini, shell: shell, threadLocal: id.localId.rawValue, cap: cap)
    }

    private func startClient(key: String, tabId: String, mini: Bool, shell: ShellSession, threadLocal: String, cap: CGSize, refusals: Int = 0) {
        let viewer = mini ? panel.miniPlayer.viewer : view.viewer
        let http = shell.http, token = shell.token
        var events = PreviewStreamClient.Events()
        // Weak: the stream owns the client, which owns these closures.
        weak var streamRef: Stream?
        events.onFrame = { [weak self] image in
            viewer.setFrame(image)
            if !mini, self?.panelFramed == false { self?.panelFramed = true; self?.render() }
        }
        events.onMessage = { [weak self] message in self?.handle(message, viewer: viewer, mini: mini, stream: streamRef) }
        events.onConnectedChange = { [weak self] connected in
            guard !connected else { return }
            viewer.control = nil
            viewer.fileChooser = nil
            // A menu's answer only reaches the server session that offered it.
            viewer.selectMenu = nil
            if !mini, self?.panelControl == true { self?.panelControl = false; self?.render() }
        }
        events.onUnauthorized = { [weak self] in
            // Fresh tickets reconnect; three refusals in a row need an explicit retry.
            guard let self, let s = streamRef else { return }
            let count = s.refusals + 1
            if count >= 3 { viewer.accessDenied = true; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (count == 1 ? 0 : pow(2, Double(count - 1)))) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, (mini ? self.miniStream : self.panelStream) === s else { return }
                    // A replaced session's retry belongs to the new session's client.
                    guard self.threadId?.environmentId.flatMap({ self.environments.session($0) }) === shell else { return self.render() }
                    self.startClient(key: key, tabId: tabId, mini: mini, shell: shell, threadLocal: threadLocal, cap: s.cap, refusals: count)
                }
            }
        }
        events.onGone = { [weak self] in self?.stopStream(mini: mini) }
        events.onHostSetup = { setup in viewer.hostSetup = setup }
        events.onUnavailable = { reason in viewer.unavailable = reason }
        let client = PreviewStreamClient(maxWidth: Int(cap.width), maxHeight: Int(cap.height), url: { maxWidth, maxHeight in
            let ticket = try await http.webSocketTicket(token: token)
            guard let url = PreviewStream.socketURL(base: http.baseURL, threadId: threadLocal, tabId: tabId,
                                                    maxWidth: maxWidth, maxHeight: maxHeight, ticket: ticket.ticket) else {
                throw URLError(.badURL)
            }
            return url
        }, events: events)
        let stream = Stream(key: key, tabId: tabId, client: client, owner: shell, cap: cap)
        stream.refusals = refusals
        streamRef = stream
        (mini ? miniStream : panelStream)?.client.stop()
        if mini { miniStream = stream } else { panelStream = stream; panelControl = false; panelFramed = false }
        client.start()
    }

    private func stopStream(mini: Bool) {
        guard let s = mini ? miniStream : panelStream else { return }
        s.client.stop()
        if mini { miniStream = nil } else { panelStream = nil; panelControl = false; panelFramed = false }
        let viewer = mini ? panel.miniPlayer.viewer : view.viewer
        viewer.reset()
    }

    private func handle(_ message: PreviewStream.Message, viewer: ServerBrowserView, mini: Bool, stream: Stream?) {
        switch message {
        case .viewport(let w, let h):
            viewer.viewport = CGSize(width: w, height: h)
            if mini { panel.miniPlayerSource = CGSize(width: w, height: h) }
        case .control(let control):
            let had = viewer.control?.controller == .you
            viewer.control = control
            if control.controller == .you, !had, !mini, let size = viewer.frameSize {
                stream?.client.send(.resize(width: Int(size.width), height: Int(size.height)))
            }
            if !mini, panelControl != (control.controller == .you) { panelControl = control.controller == .you; render() }
        case .clipboard(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .download(let id, let fileName, let sizeBytes):
            panel.toasts.show(ToastView(title: "Downloaded \(fileName)", kind: .info, actionTitle: "Save", action: { [weak self] in
                self?.saveDownload(id: id, fileName: fileName, sizeBytes: Int(exactly: sizeBytes))
            }))
        case .fileChooser(let id, let multiple, let accept):
            stream?.chooser = id
            viewer.fileChooser = (multiple, accept)
        case .fileChooserClosed(let id):
            if stream?.chooser == id { stream?.chooser = nil; viewer.fileChooser = nil }
        case .selectMenu(let menu):
            viewer.selectMenu = menu
        case .selectMenuClosed(let id):
            if viewer.selectMenu?.id == id { viewer.selectMenu = nil }
        case .popup(let tabId):
            // `showPreviewPopup`: a floating opener floats the popup, else the panel switches to it.
            let source = mini ? threadKey.flatMap { miniThread[$0] } : nil
            whenKnown(tabId, in: source) { [weak self] in
                guard let self, let key = self.threadKey else { return }
                if mini { self.miniTab[key] = tabId; self.miniThread[key] = source } else { self.panel.mutatePanel { $0.openBrowser(tabId); return [] } }
                self.render()
            }
        case .pointer(let phase, let x, let y, let sequence):
            viewer.showPointer(phase: phase, x: x, y: y, sequence: sequence)
        case .probe, .frameCapSupported, .unavailable:
            break
        }
    }

    /// `whenPreviewTabKnown`: runs once the tab is in the thread's list.
    private func whenKnown(_ tabId: String, in thread: ThreadId? = nil, attempts: Int = 20, _ body: @escaping () -> Void) {
        if (thread ?? threadId).flatMap({ states[$0.rawValue] })?.sessions[tabId] != nil { body(); return }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated { self?.whenKnown(tabId, in: thread, attempts: attempts - 1, body) }
        }
    }

    /// The thread a viewer's tab belongs to: a side chat's for its float, else the panel's thread.
    private func streamThread(mini: Bool) -> ThreadId? {
        (mini ? threadKey.flatMap { miniThread[$0] } : nil) ?? threadId
    }

    private func wireViewer(_ viewer: ServerBrowserView, mini: Bool) {
        viewer.onInput = { [weak self] input in
            guard let s = mini ? self?.miniStream : self?.panelStream else { return }
            s.client.send(input)
        }
        viewer.onThumbNavigate = { [weak self] delta in (mini ? self?.miniStream : self?.panelStream)?.client.send(.history(delta: delta)) }
        viewer.onSizeChange = { [weak self] size in
            guard let self, let s = mini ? self.miniStream : self.panelStream else { return }
            // The floating player scales the page instead of resizing it (`followSize={false}`).
            if !mini { s.client.send(.resize(width: Int(size.width), height: Int(size.height))) }
            let scale = self.panel.window?.backingScaleFactor ?? 2
            let need = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            if need.width > s.cap.width || need.height > s.cap.height, let id = self.streamThread(mini: mini), let env = id.environmentId,
               let shell = self.environments.session(env) {
                // Outgrowing the cap raises it in place; a server without `frameCap` needs a reconnect, which drops
                // control (#52822).
                let cap = CGSize(width: max(need.width, s.cap.width), height: max(need.height, s.cap.height))
                if s.client.setFrameCap(maxWidth: Int(cap.width), maxHeight: Int(cap.height)) { s.cap = cap; return }
                self.startClient(key: s.key, tabId: s.tabId, mini: mini, shell: shell, threadLocal: id.localId.rawValue, cap: cap)
            }
        }
        viewer.onChooseFiles = { [weak self] urls in self?.upload(urls, mini: mini) }
        viewer.onRetryHostSetup = { [weak self] in self?.restart(mini: mini) }
        viewer.onReconnect = { [weak self] in self?.restart(mini: mini) }
    }

    private func restart(mini: Bool) {
        guard let s = mini ? miniStream : panelStream, let id = streamThread(mini: mini), let env = id.environmentId,
              let shell = environments.session(env) else { return }
        startClient(key: s.key, tabId: s.tabId, mini: mini, shell: shell, threadLocal: id.localId.rawValue, cap: s.cap)
    }

    // MARK: Files

    /// `uploadPreviewStreamFiles`: multipart `file` parts to the page's open picker; none cancels it.
    private func upload(_ urls: [URL], mini: Bool) {
        guard let s = mini ? miniStream : panelStream, let chooser = s.chooser, let id = streamThread(mini: mini), let env = id.environmentId,
              let shell = environments.session(env) else { return }
        let http = shell.http, token = shell.token, tab = s.tabId, thread = id.localId.rawValue
        let viewer = mini ? panel.miniPlayer.viewer : view.viewer
        viewer.fileChooserBusy = true
        Task { [weak self] in
            defer { viewer.fileChooserBusy = false }
            do {
                let ticket = try await http.webSocketTicket(token: token)
                guard let url = PreviewStream.httpURL(base: http.baseURL, route: "upload", query: [("threadId", thread), ("tabId", tab), ("chooser", chooser)],
                                                      ticket: ticket.ticket) else { return }
                let boundary = "candywrapper-\(UUID().uuidString)"
                // The reader's files can be any size: read them off the main thread.
                let body = try await Task.detached(priority: .userInitiated) {
                    var body = Data()
                    for file in urls {
                        let data = try Data(contentsOf: file)
                        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(file.lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
                        body.append(data)
                        body.append(Data("\r\n".utf8))
                    }
                    body.append(Data("--\(boundary)--\r\n".utf8))
                    return body
                }.value
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                let (reply, response) = try await URLSession.shared.upload(for: request, from: body)
                if ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 != 2 {
                    let text = String(decoding: reply, as: UTF8.self)
                    throw NSError(domain: "preview", code: 0, userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "The upload was refused." : text])
                }
                // Only an accepted answer closes the picker; a rejected one leaves the page's chooser open.
                if s.chooser == chooser { s.chooser = nil; viewer.fileChooser = nil }
            } catch {
                self?.panel.toasts.show(ToastView(title: "Could not send the files to the page", message: error.localizedDescription, kind: .error))
            }
        }
    }

    /// The download happened on the environment; this saves the finished file on this Mac. An error page or a
    /// body of the wrong size is refused and leaves an existing file at the destination as it was.
    private func saveDownload(id downloadId: String, fileName: String, sizeBytes: Int? = nil) {
        guard let tab = panelTab?.tabId ?? panelStream?.tabId, let id = threadId, let env = id.environmentId,
              let shell = environments.session(env), let window = panel.window else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = fileName
        let http = shell.http, token = shell.token, thread = id.localId.rawValue
        save.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let target = save.url else { return }
            Task { @MainActor in
                do {
                    let ticket = try await http.webSocketTicket(token: token)
                    guard let url = PreviewStream.httpURL(base: http.baseURL, route: "download", query: [("threadId", thread), ("tabId", tab), ("id", downloadId)],
                                                          ticket: ticket.ticket) else { return }
                    let (file, response) = try await URLSession.shared.download(from: url)
                    try DownloadedFile.save(file, response: response, expectedBytes: sizeBytes, to: target)
                } catch {
                    self?.panel.toasts.show(ToastView(title: "Could not save \(fileName)", message: error.localizedDescription, kind: .error))
                }
            }
        }
    }

    // MARK: Actions

    private func wireChrome() {
        let chrome = view.chrome
        chrome.onBack = { [weak self] in self?.panelStream?.client.send(.history(delta: -1)) }
        chrome.onForward = { [weak self] in self?.panelStream?.client.send(.history(delta: 1)) }
        chrome.onRefresh = { [weak self] in self?.panelStream?.client.send(.reload(ignoreCache: false)) }
        chrome.onStopLoading = { [weak self] in self?.panelStream?.client.send(.stopLoading) }
        chrome.onSubmit = { [weak self] text in
            // Only empty input or an unsupported scheme fails; the bar keeps the text.
            // The search engine setting picks the template (PreviewView.tsx, preview.ts:136-145).
            let settings = ClientSettingsStore.shared.current
            let template = PreviewURL.searchTemplate(engine: settings.string("browserSearchEngine"), customURL: settings.string("browserCustomSearchUrl"))
            guard let self, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard let url = PreviewURL.resolveAddressBarInput(text, searchTemplate: template) else { return self.invalidAddress() }
            // Incognito visits stay out of the project's history (PreviewView.tsx, #34859).
            let profile = self.panelTab?.tabId.flatMap { self.currentState?.sessions[$0] }?.profileId
            if self.navigate(to: url), profile != "incognito" { self.recordVisit(url) }
        }
        view.empty.onOpen = { [weak self] raw in
            // A server tab's browser runs on the environment, where loopback is already right.
            guard let self, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard let url = PreviewURL.normalize(raw) else { return self.invalidAddress() }
            if self.navigate(to: url) { self.recordVisit(raw) }
        }
        view.empty.onRemoveRecent = { [weak self] url in
            guard let self, let key = self.projectKey else { return }
            self.history.remove(key, url: url)
            self.saveHistory()
            self.render()
        }
        view.unreachable.onReload = { [weak self] in self?.panelStream?.client.send(.reload(ignoreCache: false)) }
        view.unreachable.onOpenExternal = { [weak self] in self?.openExternal() }
    }

    /// `navigateToResolvedUrl`: the server tab's viewer navigates (it needs control); without a
    /// tab, `preview.open` makes one at the URL.
    /// PreviewView.tsx (#23577): an address the preview can't open says so instead of doing nothing.
    private func invalidAddress() {
        panel.toasts.show(ToastView(title: "Could not open this address", message: "Enter an http or https URL.", kind: .error))
    }

    private func navigate(to url: String) -> Bool {
        let snapshot = panelTab?.tabId.flatMap { currentState?.sessions[$0] }
        if snapshot?.isServerTab == true, let stream = panelStream {
            guard panelControl else { return false }
            return stream.client.send(.navigate(url: url))
        }
        openTab(url: url)
        return true
    }

    /// `createBrowserSurface`: a new server tab, then the panel shows it.
    /// browserLinkTarget.ts:32-48. Modified clicks always leave the app.
    @discardableResult
    func openLink(_ url: URL) -> Bool {
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        guard !modifiers.contains(.command), !modifiers.contains(.control),
              ClientSettingsStore.shared.current.string("browserLinkTarget") == "app",
              panel.browserAvailable, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        openTab(url: url.absoluteString)
        return true
    }

    private func createTab() { openTab(url: nil) }

    /// The launcher's profile chooser lists `resolveBrowserProfiles` (browserDefaults.ts:41-50).
    private static func showProfiles(in panel: ThreadPanelView) {
        panel.browserProfiles = BrowserProfiles.resolved(ClientSettingsStore.shared.current).compactMap { p in
            p["id"]?.stringValue.flatMap { id in p["name"]?.stringValue.map { (id, $0) } }
        }
    }

    /// A new server tab at `url` (an HTML render's "Open in panel").
    func openURL(_ url: String) { openTab(url: url) }

    private func openTab(url: String?, profileId: String? = nil, failureTitle: String = "Unable to open browser") {
        guard let id = threadId, let env = id.environmentId, let shell = environments.session(env) else { return }
        Task { [weak self] in
            do {
                let reply = try await shell.supervisor.request(PreviewRPC.open, payload: PreviewRPC.openPayload(threadId: id.localId.rawValue, url: url, profileId: profileId ?? BrowserProfiles.defaultId(ClientSettingsStore.shared.current), viewport: ClientSettingsStore.shared.current["browserDefaultViewport"], zoomFactor: ClientSettingsStore.shared.current["browserDefaultZoomFactor"], colorScheme: ClientSettingsStore.shared.current.string("browserDefaultAppearance")))
                let snapshot = try JSONValueDecoder().decode(PreviewSessionSnapshot.self, from: reply)
                guard let self else { return }
                self.mutateState(id) { $0.applyOpened(snapshot) }
                if self.threadId == id { self.panel.mutatePanel { $0.openBrowser(snapshot.tabId); return [] } }
                self.render()
            } catch {
                self?.panel.toasts.show(ToastView(title: failureTitle, message: "\(error)", kind: .error))
            }
        }
    }

    /// A tab's Duplicate (`duplicateBrowserSurface`, useRightPanelActions.ts:163-167, addBrowserSurface.ts:36-48 at
    /// 6360): a new tab like it, placed right after it.
    private func duplicateTab(_ tabId: String) {
        guard let id = threadId, let key = threadKey, let source = states[key]?.sessions[tabId],
              let shell = environments.session(id.environmentId ?? "") else { return }
        Task { [weak self] in
            do {
                let reply = try await shell.supervisor.request(PreviewRPC.open, payload: PreviewRPC.duplicatePayload(threadId: id.localId.rawValue, source: source))
                let snapshot = try JSONValueDecoder().decode(PreviewSessionSnapshot.self, from: reply)
                guard let self else { return }
                self.mutateState(id) { $0.applyOpened(snapshot) }
                if self.threadId == id {
                    self.panel.mutatePanel { panel in
                        panel.openBrowser(snapshot.tabId)
                        if let from = panel.surfaces.firstIndex(where: { $0.browserTabId == tabId }) {
                            panel.move(RightPanelSurface.browser(tabId: snapshot.tabId).id, to: from + 1)
                        }
                        return []
                    }
                }
                self.render()
            } catch {
                self?.panel.toasts.show(ToastView(title: "Unable to open browser", message: "\(error)", kind: .error))
            }
        }
    }

    /// `reopenClosedView` for a server tab: a new tab at the closed one's page. The thread opens before the tab does,
    /// and a tab that lands after you moved on stays in its thread's panel, so newer navigation wins
    /// (ReopenClosedViewShortcut.tsx at 5258, #40516). A failure says "Could not reopen view" (:215).
    private func reopen(thread: ThreadId, url: String?) {
        guard thread == threadId else {
            // The thread opens first; its sync runs before this retry.
            DispatchQueue.main.async { [weak self] in if self?.threadId == thread { self?.openTab(url: url, failureTitle: "Could not reopen view") } }
            return
        }
        openTab(url: url, failureTitle: "Could not reopen view")
    }

    /// The panel closed browser tabs: `preview.close` each (`closePreviewSession`), optimistically.
    private func closeTabs(_ tabs: [String]) {
        guard let id = threadId, let env = id.environmentId, let shell = environments.session(env) else { return }
        for tab in tabs {
            let snapshot = currentState?.sessions[tab]
            var fallback: String?
            mutateState(id) { fallback = $0.beginClose(tab) }
            let selected = fallback
            Task { [weak self] in
                do {
                    _ = try await shell.supervisor.request(PreviewRPC.close, payload: .object(["threadId": .string(id.localId.rawValue), "tabId": .string(tab)]))
                } catch {
                    self?.mutateState(id) { $0.cancelClose(snapshot, tabId: tab, fallback: selected) }
                }
            }
        }
    }

    private func openExternal() {
        guard let tab = panelTab?.tabId, let url = currentState?.sessions[tab]?.navStatus.url, let u = URL(string: url) else { return }
        NSWorkspace.shared.open(u)
    }

    /// `floatBrowserSurface` (agentOpenedPreviews.ts:326-334 at 6316): hiding the panel floats the tab it showed, unless
    /// the tab never navigated or Auto-show floating preview is off.
    func floatOnPanelHide(_ surface: RightPanelSurface) {
        guard ClientSettingsStore.shared.current.bool("browserAutoShowFloatingPreview"), let key = threadKey,
              let tab = surface.browserTabId, let snapshot = currentState?.sessions[tab],
              snapshot.isServerTab, !snapshot.navStatus.isIdle else { return }
        miniTab[key] = tab
    }

    /// `handlePictureInPicture`: floats the tab over the chat and closes the panel, or closes the float.
    private func togglePictureInPicture() {
        guard let key = threadKey, let tab = panelTab?.tabId else { return }
        if miniTab[key] == tab {
            miniTab[key] = nil
        } else {
            miniTab[key] = tab
            panel.mutatePanel { $0.isOpen = false; return [] }
        }
        render()
    }

    /// `PreviewMoreMenu` for a server tab: every action goes through `preview.adjust`.
    private func showMoreMenu(_ anchor: NSView) {
        guard let tab = panelTab?.tabId, let snapshot = currentState?.sessions[tab] else { return }
        let zoom = snapshot.zoomFactor ?? 1
        let cluster = BrowserMoreMenu.ZoomCluster()
        let actions = BrowserMoreMenu.Actions(
            hardReload: { [weak self] in self?.adjust(tab, ["hardReload": .bool(true)]) },
            setColorScheme: { [weak self] scheme in self?.adjust(tab, ["colorScheme": .string(scheme)]) },
            zoom: { [weak self, weak cluster] direction in
                guard let self, let current = self.currentState?.sessions[tab]?.zoomFactor ?? Optional(1.0),
                      let next = PreviewRPC.steppedZoom(from: current, direction: direction) else { return }
                cluster?.zoomFactor = next
                self.adjust(tab, ["zoomFactor": .number(next)])
            },
            clearCookies: { [weak self] in self?.adjust(tab, ["clear": .string("cookies")]) },
            clearCache: { [weak self] in self?.adjust(tab, ["clear": .string("cache")]) },
            toggleDeviceToolbar: { [weak self] in self?.toggleDeviceToolbar(tab) })
        var items = BrowserMoreMenu.items(enabled: true, zoomFactor: zoom, colorScheme: snapshot.colorScheme ?? "system",
                                          deviceToolbarVisible: snapshot.hasFixedViewport, profileName: BrowserProfiles.resolved(ClientSettingsStore.shared.current).first { $0["id"]?.stringValue == (snapshot.profileId ?? "default") }?["name"]?.stringValue ?? "Default", actions: actions, zoomLabel: cluster)
        items.append(.submenu("Open in profile", BrowserProfiles.resolved(ClientSettingsStore.shared.current).map { profile in
            var item = MenuItem(profile["name"]?.stringValue ?? "Profile")
            item.action = { [weak self] in self?.openTab(url: snapshot.navStatus.url, profileId: profile["id"]?.stringValue) }
            return item
        }))
        MenuPopupView.show(items, from: anchor, placement: .dropdown)
    }

    /// `handleToggleDeviceToolbar` (PreviewView.tsx:414-430): back to fill, or the Settings default, else the
    /// panel's device area at the tab's zoom.
    private func toggleDeviceToolbar(_ tab: String) {
        guard let snapshot = currentState?.sessions[tab] else { return }
        let next = snapshot.hasFixedViewport ? BrowserViewport.fill
            : BrowserViewport.toggleOn(defaultViewport: ClientSettingsStore.shared.current["browserDefaultViewport"],
                                       panel: view.bounds.height > 0 ? NSSize(width: view.bounds.width, height: view.bounds.height - BrowserChromeRowView.height - 12) : nil,
                                       zoom: snapshot.zoomFactor ?? 1)
        Task { [weak self] in try? await self?.resize(tab, next) }
    }

    /// `handleViewportChange`: `preview.resize`, the snapshot it returns, or T3's error toast.
    private func resize(_ tab: String, _ viewport: JSONValue) async throws {
        guard let id = threadId, let env = id.environmentId, let shell = environments.session(env) else { return }
        do {
            let reply = try await shell.supervisor.request(PreviewRPC.resize, payload: .object([
                "threadId": .string(id.localId.rawValue), "tabId": .string(tab), "viewport": viewport]))
            let snapshot = try JSONValueDecoder().decode(PreviewSessionSnapshot.self, from: reply)
            mutateState(id) { $0.update(snapshot) }
        } catch {
            panel.toasts.show(ToastView(title: "Unable to resize browser viewport", message: "\(error)", kind: .error))
            throw error
        }
    }

    private func adjust(_ tab: String, _ change: [String: JSONValue]) {
        guard let id = threadId, let env = id.environmentId, let shell = environments.session(env) else { return }
        var payload = change
        payload["threadId"] = .string(id.localId.rawValue)
        payload["tabId"] = .string(tab)
        Task { [weak self] in
            do {
                let reply = try await shell.supervisor.request(PreviewRPC.adjust, payload: .object(payload))
                let snapshot = try JSONValueDecoder().decode(PreviewSessionSnapshot.self, from: reply)
                self?.mutateState(id) { $0.update(snapshot) }
            } catch {
                self?.panel.toasts.show(ToastView(title: "Unable to change the browser tab", message: "\(error)", kind: .error))
            }
        }
    }

    // MARK: History and favicons

    private func recordVisit(_ url: String) {
        guard let key = projectKey else { return }
        history.recordVisit(key, url: url, at: Date().timeIntervalSince1970 * 1000, environmentHost: environmentHost)
        saveHistory()
    }

    /// Agent-driven pages only enrich a URL already in the history.
    private func recordTitles(_ state: ThreadPreviewState, since previous: ThreadPreviewState) {
        guard let key = projectKey, !history.entries(key).isEmpty else { return }
        let before = history
        history.recordChangedTitles(key, state: state, since: previous, environmentHost: environmentHost)
        if history != before { saveHistory() }
    }

    private var environmentHost: String? {
        threadId?.environmentId.flatMap { environments.session($0)?.http.baseURL.host }
    }

    private func saveHistory() {
        UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: Self.historyKey)
    }

    /// `PreviewFavicon`: Google's favicon service for public hosts, cached for the session.
    private func fetchFavicon(_ url: URL) {
        let key = url.absoluteString
        guard !faviconRequests.contains(key) else { return }
        faviconRequests.insert(key)
        Task { [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2, let image = NSImage(data: data), let self else { return }
            self.favicons[key] = image
            self.render()
        }
    }

    // MARK: Shortcuts

    /// Keyboard focus is inside the browser panel (`isPreviewFocused`).
    var isFocused: Bool {
        guard let responder = panel.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    func registerShortcuts(_ shortcuts: Shortcuts) {
        // `preview.toggle` (ChatView.tsx:5875-5893): closes an open browser panel, else opens the
        // thread's active tab or a new one.
        shortcuts.on("preview.toggle") { [weak self] call in
            guard let self, !call.isRepeat, self.threadId != nil else { return false }
            guard self.panel.browserAvailable else {
                // T3's wording; Redesign says why: the environment's server has no `serverBrowser`.
                let toast = ThemeRuntime.isDither(dark: self.panel.effectiveAppearance.isDark)
                    ? ToastView(title: "Preview isn't available here", message: "This environment's server doesn't offer the in-app preview.", kind: .info)
                    : ToastView(title: "Preview is desktop-only", message: "Open T3 Code in the desktop app to use the in-app preview.", kind: .info)
                self.panel.toasts.show(toast)
                return true
            }
            if self.panel.panelState.isOpen, self.panel.panelState.active?.kind == .browser {
                self.panel.hideRightPanel()
            } else if let tab = self.currentState?.panelBrowserTabId(panelTabId: self.panel.panelState.active?.browserTabId) {
                self.panel.mutatePanel { $0.openBrowser(tab); return [] }
            } else {
                self.createTab()
            }
            return true
        }
        shortcuts.on(["preview.refresh", "preview.focusUrl", "preview.zoomIn", "preview.zoomOut", "preview.resetZoom", "preview.find"]) { [weak self] call in
            guard let self, self.panelTab != nil else { return false }
            switch call.command {
            case "preview.find": if !call.isRepeat { self.findOnPage() }
            case "preview.refresh": self.panelStream?.client.send(.reload(ignoreCache: false))
            case "preview.focusUrl": self.view.chrome.focusAddress()
            default:
                guard let tab = self.panelTab?.tabId, let current = self.currentState?.sessions[tab] else { return true }
                let direction = call.command == "preview.zoomIn" ? 1 : call.command == "preview.zoomOut" ? -1 : 0
                if let next = PreviewRPC.steppedZoom(from: current.zoomFactor ?? 1, direction: direction) { self.adjust(tab, ["zoomFactor": .number(next)]) }
            }
            return true
        }
    }

    /// A removed environment's tab state goes with it.
    func environmentRemoved(_ environmentId: String) {
        let prefix = environmentId + ":"
        states = states.filter { !$0.key.hasPrefix(prefix) }
        miniTab = miniTab.filter { !$0.key.hasPrefix(prefix) }
        eventStreams[environmentId]?.task.cancel()
        eventStreams[environmentId] = nil
        serverBrowser[environmentId] = nil
        localServerStop[environmentId] = nil
    }

    /// The environment's session changed (reconnect): the list is fetched again.
    private func reportProfiles(_ env: String) {
        guard serverBrowser[env] == true, let shell = environments.session(env) else { return }
        profileReports[env]?.cancel()
        let payload = BrowserProfiles.reportPayload(ClientSettingsStore.shared.current)
        profileReports[env] = Task {
            // Match the official best-effort reporter. The server enforces preview:operate.
            _ = try? await shell.supervisor.request("preview.reportProfiles", payload: payload)
        }
    }
    func sessionChanged(_ environmentId: String) {
        if serverBrowser[environmentId] == true { reportProfiles(environmentId) }
        else { ensureCapability(environmentId) }
        eventStreams[environmentId]?.task.cancel()
        eventStreams[environmentId] = nil
        guard let id = threadId, id.environmentId == environmentId else { return }
        if serverBrowser[environmentId] == true { startSync(environmentId, thread: id) }
        // Streams on the old session restart on the new one, or stop.
        render()
    }
}
