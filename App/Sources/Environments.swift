import AppKit
import Features
import T3Client
import T3Protocol
import T3Store

/// Every environment the window shows (docs/research/L-multi-environment.md): the local one, which
/// `ServerController` manages like T3's platform-managed primary, plus saved remote environments from
/// `EnvironmentCatalog` and development `--server` pairs. Each enabled environment has one
/// `ShellSession` (one socket). Their shells merge, scoped, into the one sidebar.
///
/// Commands never fall back to a current environment: callers pass the environment of the thread or
/// project they act on, from its scoped id, and get that environment's session.
@MainActor
final class Environments {
    struct Entry {
        var label: String
        var machine: String?
        /// The `environmentIcon` server setting, which overrides the detected machine.
        var iconOverride: String?
        var session: ShellSession?
        /// The newest shell, unscoped.
        var snapshot: ShellSnapshot?
        /// The session's supervisor state, nil while no session runs.
        var state: ConnectionState?
        var watch: Task<Void, Never>?
        /// The saved route this session uses, for the route checks.
        var route: URL?
    }

    private weak var sidebar: SidebarContentView?
    /// Desktop-managed SSH environments; the host runs the T3 release this app speaks (desktop main.ts:117).
    /// The launcher id lives beside this app's other state, like T3's `ssh-launcher-id` in its state dir (desktop main.ts:123-127).
    /// `CANDY_DEBUG_SSH` names a stand-in for ssh, so a test app can reach a throwaway host without the user's ~/.ssh.
    let ssh = SshEnvironmentLauncher(version: ServerVersionSkewLogic.clientVersion,
                                     ssh: URL(fileURLWithPath: ProcessInfo.processInfo.environment["CANDY_DEBUG_SSH"] ?? "/usr/bin/ssh"),
                                     launcherId: SshEnvironmentLauncher.readOrCreateLauncherId(
        at: URL.applicationSupportDirectory.appending(path: (Bundle.main.bundleIdentifier ?? "CandyWrapper") + "/ssh-launcher-id")))
    /// A toast for an SSH environment that could not connect or lost its tunnel: title and detail.
    var onSshFailure: ((String, String) -> Void)?
    let catalog: EnvironmentCatalog
    let cache: ShellCache
    /// Settled thread snapshots on disk (nil with `CANDY_THREAD_CACHE=off`).
    let threadCache = ThreadCache.forApp()
    private(set) var primaryId: String?
    private var entries: [String: Entry] = [:]
    private var shells = MergedShell()
    /// Sidebar commands not yet reflected in their environment's shell (settle, snooze, pin).
    private var optimistic = OptimisticThreadOverlay()
    /// Settles and snoozes made while their environment was offline, sent when its shell is live again (#24917).
    private var triage = ThreadTriageOutbox.load()
    private var drainingTriage: Set<String> = []
    /// Registration order, the primary first. The merge follows it; sorting doesn't depend on it.
    private var order: [String] = []
    private let iconRoutes = IconRoutes()
    private let identity = ClientIdentity(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")

    /// An environment's session started, was replaced or went away.
    var onSessionChange: ((String) -> Void)?
    /// After each merge that changed more than activity fields.
    var onShell: ((ShellSnapshot) -> Void)?
    /// After a merge that moved only activity fields (`ShellTick`) of these scoped threads, in place of `onShell`
    /// and the shell observers. A working thread does this on every streamed batch.
    var onShellActivity: ((ShellSnapshot, Set<ThreadId>) -> Void)?
    /// An environment was removed: drop everything kept for it.
    var onRemove: ((String) -> Void)?
    /// A connection state, the saved list or a label changed (Settings > Connections, the composer banner).
    private var observers: [UUID: () -> Void] = [:]
    /// Every saved environment, enabled or not, in catalog order. Loaded by `restoreSaved`.
    private(set) var catalogReady = false
    private(set) var saved: [EnvironmentRegistration] = []
    /// Ids being removed (the row menu reads "Removing…").
    private(set) var removing: Set<String> = []
    /// Ids whose `connectSaved` is reading its route and token.
    private var connecting: Set<String> = []
    /// Route checks: one at a time per environment, silent routes backed off, and the route a switch went to until
    /// its session connects.
    private var routeChecking: Set<String> = []
    private var routeBackoff: [String: RouteBackoff] = [:]
    private var switchedRoute: [String: URL] = [:]
    /// When each environment's session last connected, and whether that was a route switch, for the flap cooldown.
    private var routeConnectedAt: [String: (at: Date, wasSwitch: Bool)] = [:]
    /// Environments whose cold start went to the remembered route first.
    private var startedOnRememberedRoute: Set<String> = []
    private var shellSearchGeneration = 0
    /// Each T3 Connect machine's relay address by environment id, from the account's last discovery. Link dialogs offer it.
    var connectEndpoints: [String: String] = [:]
    /// Connects T3 Connect routes. Nil until the account loads; relay machines wait for it.
    var t3Connect: T3ConnectAuthorizer? {
        didSet {
            guard t3Connect != nil, oldValue == nil else { return }
            for r in saved where r.enabled && r.relay != nil && entries[r.environmentId]?.session == nil { connectSaved(r) }
        }
    }

    init(sidebar: SidebarContentView, catalog: EnvironmentCatalog = EnvironmentCatalog(), cache: ShellCache = ShellCache()) {
        self.sidebar = sidebar
        self.catalog = catalog
        self.cache = cache
        // Changes that waited through a relaunch read "Pending" until their environment syncs.
        defer { publishTriagePending() }
        ssh.onTunnelExit = { [weak self] target in
            guard let self, let saved = self.saved.first(where: { $0.sshTarget.map { target.isResolution(of: $0) } ?? false }) else { return }
            self.drop(saved.environmentId)
            // ponytail: T3's supervisor prepares the SSH route again on its retry ladder; this drops the session and the
            // row's switch reconnects. Re-run `connectSaved` on the retry ladder if tunnels drop often.
            self.onSshFailure?("SSH connection closed", "The tunnel to \(target.display) closed. Turn the environment off and on in Settings → \(RedesignCopy.environments) to reconnect.")
        }
        // T3 looks for a better route every 60 s while on a fallback (supervisor.ts:800-822). These signals do it
        // without an idle timer: coming back to the app, another network, and input after a quiet socket.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRoutes() }
        }
        // A tunnel's ssh may hold a dead connection after sleep (desktop DesktopSshEnvironment.ts:191).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ssh.markTunnelsUnverified() }
        }
        InputQuietGate.shared.observeQuietInput { [weak self] in self?.checkRoutes() }
        InputQuietGate.shared.observePathChanges { [weak self] in
            guard let self else { return }
            for id in routeBackoff.keys { routeBackoff[id]?.networkChanged() }
            checkRoutes()
        }
        let routes = iconRoutes
        if ProjectIconStore.shared.disk == nil {
            ProjectIconStore.shared.disk = ProjectIconDisk(root: URL.cachesDirectory
                .appending(path: (Bundle.main.bundleIdentifier ?? "CandyWrapper") + "/project-icons"))
        }
        ProjectIconStore.shared.loader = { env, cwd, path in
            guard let route = routes.get(env) else { throw CancellationError() }
            return try await ShellSession.projectIconLoader(route.supervisor, http: route.http, token: route.token)(env, cwd, path)
        }
    }

    // MARK: Lookup

    func session(_ environmentId: String?) -> ShellSession? { environmentId.flatMap { entries[$0]?.session } }
    var environmentIds: [String] { order }
    /// Whether the environment's shell has arrived (from the disk cache or the server).
    func hasShell(_ environmentId: String) -> Bool { entries[environmentId]?.snapshot != nil }
    func snapshot(_ environmentId: String) -> ShellSnapshot? { entries[environmentId]?.snapshot }
    func hasPartialShell(_ id: String) -> Bool {
        entries[id]?.session?.isPartial == true || entries[id]?.snapshot?.omissions?.isPartial == true || entries[id]?.snapshot?.olderSettled != nil
    }

    /// A partial sidebar cannot establish whether a worktree is orphaned.
    func worktreeThreadIds(_ environmentId: String, path: String) async throws -> Set<ThreadId>? {
        guard hasPartialShell(environmentId) else { return nil }
        guard let session = session(environmentId), session.omissions.omitIdleSubagents else { throw CommandError.notConnected }
        let json = try await session.supervisor.request("orchestration.getWorktreeThreadIds", payload: .object(["worktreePath": .string(path)]))
        guard case .array(let ids)? = json["threadIds"], ids.allSatisfy({ $0.stringValue != nil }) else { throw CommandError.notConnected }
        return Set(ids.compactMap(\.stringValue).map { ThreadId($0).scoped(to: environmentId) })
    }

    /// `orchestration.getThreadFamily` (4928 orchestrationV2.ts:3994-4008), on servers whose shell can leave
    /// rows out (`shellThreadFamilies`); nil elsewhere, where the shell already holds every thread.
    func threadFamily(_ environmentId: String, threadId: ThreadId) async -> [ThreadShell]? {
        guard hasPartialShell(environmentId), let session = session(environmentId), session.omissions.omitIdleSubagents else { return nil }
        let json = try? await session.supervisor.request("orchestration.getThreadFamily",
                                                         payload: .object(ShellWireFlags.payload.merging(["threadId": .string(threadId.localId.rawValue)]) { $1 }))
        return (try? json?.decode(as: ShellThreadRead.self))?.threads
    }

    func demandOlderSettled(minimum: Int, projectIds: Set<ProjectId>?) {
        for id in order {
            let local = projectIds.map { $0.filter { $0.environmentId == id }.map(\.localId) }
            let count = local?.isEmpty == true ? 0 : minimum
            entries[id]?.session?.demandOlderSettled(minimum: count, projectIds: local)
        }
    }
    func isRegistered(_ environmentId: String) -> Bool { entries[environmentId] != nil }
    /// `environmentTurnedOff` (6360 connections.ts): the user switched it off; one the catalog lacks is not off.
    func turnedOff(_ environmentId: String) -> Bool { saved.first { $0.environmentId == environmentId }?.enabled == false }
    func label(_ environmentId: String) -> String? { entries[environmentId]?.label ?? saved.first { $0.environmentId == environmentId }?.label }
    /// `resolveEnvironmentMachineKind`: the `environmentIcon` setting, else the detected machine.
    func machine(_ environmentId: String) -> String? { entries[environmentId].flatMap { $0.iconOverride ?? $0.machine } }
    func detectedMachine(_ environmentId: String) -> String? { entries[environmentId]?.machine }

    /// The environment's `environmentIcon` setting from its server config.
    func setIconOverride(_ environmentId: String, _ kind: String?) {
        guard entries[environmentId] != nil, entries[environmentId]?.iconOverride != kind else { return }
        entries[environmentId]?.iconOverride = kind
        publishEnvironments()
        changed()
    }

    /// The primary's label and machine from its descriptor: T3 labels the local environment with the
    /// server's label, the host name (environments/primary/context.ts:30, Sidebar.tsx:2503-2509), not "This device".
    func setPrimaryDescriptor(_ descriptor: EnvironmentDescriptor) {
        let id = descriptor.environmentId
        guard entries[id] != nil else { return }
        entries[id]?.label = descriptor.label
        entries[id]?.machine = descriptor.platform?.machine
        publishEnvironments()
        changed()
    }

    /// The primary's detected machine, from its descriptor.
    func setDetectedMachine(_ environmentId: String, _ machine: String?) {
        guard entries[environmentId] != nil, entries[environmentId]?.machine != machine else { return }
        entries[environmentId]?.machine = machine
        publishEnvironments()
        changed()
    }
    /// The session's connection state; nil when no session runs.
    func state(_ environmentId: String) -> ConnectionState? { entries[environmentId]?.state }
    var connectedGenerations: [String: Int] {
        Dictionary(uniqueKeysWithValues: entries.compactMap { id, entry in
            guard let state = entry.state, state.status == .connected else { return nil }
            return (id, state.generation)
        })
    }

    /// This client's session per environment (`GET /api/auth/session`), read once per connected session.
    private var authSessions: [String: AuthSessionState] = [:]
    func setAuthSession(_ session: AuthSessionState?, for environmentId: String) {
        guard authSessions[environmentId] != session else { return }
        authSessions[environmentId] = session
        onAuthSession?(environmentId)
    }
    /// A session's grants changed; the guest share dialog follows them while it shows.
    var onAuthSession: ((String) -> Void)?
    func authSession(_ environmentId: String) -> AuthSessionState? { authSessions[environmentId] }

    /// `readEnvironmentScope(id, orchestration:operate)`: whether this connection may change threads.
    // ponytail: a session not read yet (or a failed read) counts as allowed, where T3 blocks until it reads
    // one; block as T3 does if scoped pairings ever send before the read lands
    func canOperate(_ environmentId: String?) -> Bool {
        guard let environmentId, let session = authSessions[environmentId] else { return true }
        return session.grants(AuthScopes.orchestrationOperate)
    }
    /// `guestShare.create`'s grant, `access:write` (clientRpcPermissions.ts:53-54 at 3669): a guest link hands thread
    /// access to someone outside, like a pairing link. A session not read yet, or a failed read, denies it, as T3's
    /// `permissionAtom` does (commandPermissions.ts:27-33).
    /// The same grant answers link requests and creates links (`peerLinks.*`, clientRpcPermissions.ts:64-67 at 3814).
    func canCreateGuestShare(_ environmentId: String) -> Bool {
        authSessions[environmentId]?.grants(AuthScopes.accessWrite) ?? false
    }
    /// `terminal:operate`, which saving and deleting a workflow file need (6316 clientRpcPermissions.ts:100-101). Not read
    /// yet denies it, as `permissionAtom` does.
    func canOperateTerminal(_ environmentId: String) -> Bool {
        authSessions[environmentId]?.grants(AuthScopes.terminalOperate) ?? false
    }
    /// The route the session uses.
    func routeInUse(_ environmentId: String) -> URL? { entries[environmentId]?.session?.http.baseURL }

    @discardableResult
    func observe(_ change: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = change
        return id
    }

    private func changed() { for o in observers.values { o() } }

    /// After each merge, for views besides the thread view (Settings follows projects and their scripts).
    private var shellObservers: [() -> Void] = []
    /// Each environment's live shell from its server, and nil when the environment leaves or gets a new
    /// session (T3's shell `status` leaving "live"). Cached shells never come through here.
    var onLiveShell: ((String, ShellSnapshot?) -> Void)?
    func observeShell(_ change: @escaping () -> Void) { shellObservers.append(change) }

    // MARK: The local environment

    /// The local server's shell from the disk cache, before it answers.
    func showCachedPrimary(_ environmentId: String, _ snapshot: ShellSnapshot?) {
        setPrimaryId(environmentId)
        if let snapshot { shellChanged(environmentId, snapshot) }
    }

    /// The local session, or nil when it ended (idle stop). The sidebar keeps the last shell.
    func setPrimary(_ session: ShellSession?, environmentId: String?) {
        if let environmentId { setPrimaryId(environmentId) }
        guard let id = environmentId ?? primaryId else { return }
        attach(session, to: id)
    }

    private func setPrimaryId(_ id: String) {
        guard id != primaryId else { return }
        // Another home answers now: the old local environment leaves the view, its data stays.
        if let old = primaryId { drop(old) }
        primaryId = id
        if entries[id] == nil { entries[id] = Entry(label: "This device") }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        publishEnvironments()
    }

    // MARK: Remote environments

    /// Connects every enabled saved environment, each from its cached shell. Keychain reads run off
    /// the main thread, since one can wait on an access prompt.
    func restoreSaved() {
        let catalog = self.catalog
        Task {
            saved = await Task.detached { catalog.load() }.value
            catalogReady = true
            changed()
            for registration in saved where registration.enabled { connectSaved(registration) }
        }
    }

    /// Connects a saved environment over its first route that answers as that environment (routes.ts:
    /// "the first route in preference order that answers as the expected environment"), else its first.
    /// A saved environment without a token in the Keychain stays listed and "Not connected".
    private func connectSaved(_ registration: EnvironmentRegistration) {
        let id = registration.environmentId
        // One connect per environment at a time (restoreSaved and the t3Connect didSet both call this
        // while the session is nil), and none while the environment is being removed.
        guard id != primaryId, !connecting.contains(id), !removing.contains(id) else { return }
        connecting.insert(id)
        if let target = registration.sshTarget {
            Task {
                defer { connecting.remove(id) }
                do {
                    let bootstrap = try await ssh.ensure(target)
                    guard saved.contains(where: { $0.environmentId == id && $0.enabled }), !removing.contains(id) else { ssh.disconnect(target); return }
                    _ = try await pairSSH(bootstrap, routeTarget: id)
                } catch is CancellationError {
                } catch { onSshFailure?("Could not prepare the SSH environment", String(describing: error)) }
            }
            return
        }
        let catalog = self.catalog, cache = self.cache
        // The route that connected last time goes first, unless it is cooling down (supervisor.ts `startupRouteId` at 6347).
        let remembered = LastConnectedRoute.recall(registration).flatMap { routeBackoff[id]?.skips($0) == true ? nil : $0 }
        Task {
            let (route, token, cached) = await Task.detached { () -> (URL, String?, ShellSnapshot?) in
                let route = await Self.pickRoute(registration, remembered: remembered)
                let token = registration.isRelayRoute(route) ? nil : try? catalog.token(environmentId: id, route: route)
                return (route, token, cache.load(environmentId: id)?.snapshot)
            }.value
            connecting.remove(id)
            // Switched off, removed or connected another way while the Keychain read ran.
            guard let current = saved.first(where: { $0.environmentId == id }), current.enabled, !removing.contains(id),
                  entries[id]?.session == nil else { return }
            // Its routes changed meanwhile (a call skipped above carried the new list): start over.
            guard current.routes == registration.routes else { connectSaved(current); return }
            if let remembered, route == remembered, remembered != registration.routes.first { startedOnRememberedRoute.insert(id) }
            if registration.isRelayRoute(route) {
                guard let authorizer = t3Connect else { return }
                addRemote(environmentId: id, label: registration.label, machine: registration.machine, cached: cached) {
                    ShellSession(environmentId: id, relayBaseURL: route, authorizer: authorizer, cached: $0)
                }
                entries[id]?.route = route
                return
            }
            guard let token else {
                NSLog("environment %@ has no token in the Keychain for its route", id)
                return
            }
            addRemote(environmentId: id, label: registration.label, machine: registration.machine, baseURL: route, token: token, cached: cached)
        }
    }

    /// The first route whose descriptor answers within T3's 2.5 s route check with the saved id, all checked at once
    /// (driver.ts:83-130). The tunnel isn't checked: T3 has no descriptor to read there and tries it in its turn.
    /// `remembered` goes first with a head start of its own; routes of one kind (two LAN addresses) then race instead
    /// of waiting on each other (driver.ts `connectOverRoutes` at 6347, #57086).
    nonisolated static func pickRoute(_ registration: EnvironmentRegistration, remembered: URL? = nil) async -> URL {
        guard registration.routes.count > 1 else { return registration.httpBaseURL }
        var routes = registration.routes
        if let remembered, let i = routes.firstIndex(of: remembered) { routes.insert(routes.remove(at: i), at: 0) }
        return await RouteCheck.check(routes, kind: routeKind(registration), prioritized: remembered,
                                      check: routeAnswers(registration)).first ?? registration.httpBaseURL
    }

    nonisolated static func routeKind(_ registration: EnvironmentRegistration) -> @Sendable (URL) -> Int {
        { registration.isRelayRoute($0) ? -1 : EnvironmentRoute.kind($0).rawValue }
    }

    nonisolated static func routeAnswers(_ registration: EnvironmentRegistration) -> @Sendable (URL) async -> Bool {
        { route in
            if registration.isRelayRoute(route) { return true }
            // Its own session: a pooled connection on the network the device just left would wait out the timeout.
            let session = URLSession(configuration: EnvironmentHTTP.defaultSession.configuration)
            defer { session.finishTasksAndInvalidate() }
            var http = EnvironmentHTTP(baseURL: route, session: session)
            http.timeout = 2.5
            guard let d = try? await http.descriptor() else { return false }
            return d.environmentId == registration.environmentId
        }
    }

    /// Route checks for every connected machine with more than one route.
    func checkRoutes() {
        for id in entries.keys { checkRoutes(id, lost: false) }
    }

    /// `lost`: the session's route just failed an attempt, so every route is a candidate, as T3 walks them all on each
    /// attempt (driver.ts:83-130). Otherwise, only a connected session on a fallback looks for a better route
    /// (supervisor.ts:414-475). A route that answers replaces the session with one on that route.
    private func checkRoutes(_ id: String, lost: Bool) {
        guard let registration = saved.first(where: { $0.environmentId == id }), registration.enabled,
              registration.sshTarget == nil, registration.routes.count > 1,
              let session = entries[id]?.session, let current = entries[id]?.route,
              lost || entries[id]?.state?.phase == .connected,
              !routeChecking.contains(id), !connecting.contains(id), !removing.contains(id) else { return }
        let backoff = routeBackoff[id] ?? RouteBackoff()
        // A cooled-down route, the lost one included, is tried only when nothing else is left (`cooledDownRouteIds`,
        // driver.ts at 6347).
        let fresh = registration.routes.filter { !backoff.skips($0) }
        let candidates = lost ? (fresh.isEmpty ? registration.routes : fresh)
            : RouteCheck.better(than: current, in: registration.routes, skipping: { backoff.skips($0) })
        guard !candidates.isEmpty, candidates != [current] else { return }
        routeChecking.insert(id)
        Task {
            let outcome = await RouteCheck.check(candidates, kind: Self.routeKind(registration), check: Self.routeAnswers(registration))
            routeChecking.remove(id)
            for route in outcome.silent { routeBackoff[id, default: RouteBackoff()].silent(route) }
            if let first = outcome.first { routeBackoff[id]?.answered(first) }
            guard let route = outcome.first, EnvironmentRoute.origin(route) != EnvironmentRoute.origin(current),
                  entries[id]?.session === session, entries[id]?.route == current,
                  let latest = saved.first(where: { $0.environmentId == id }), latest.enabled, latest.routes == registration.routes
            else { return }
            await switchRoute(id, latest, to: route)
        }
    }

    /// Replaces the session with one on `route`, keeping the shell on screen, as re-pairing the route in use does.
    private func switchRoute(_ id: String, _ registration: EnvironmentRegistration, to route: URL) async {
        let catalog = self.catalog
        let relay = registration.isRelayRoute(route)
        let token = relay ? nil : await Task.detached { try? catalog.token(environmentId: id, route: route) }.value
        guard entries[id] != nil, !removing.contains(id) else { return }
        if relay {
            guard let authorizer = t3Connect else { return }
            addRemote(environmentId: id, label: registration.label, machine: registration.machine, cached: nil) {
                ShellSession(environmentId: id, relayBaseURL: route, authorizer: authorizer, cached: $0)
            }
        } else {
            guard let token else { return }
            addRemote(environmentId: id, label: registration.label, machine: registration.machine, baseURL: route, token: token, cached: nil)
        }
        entries[id]?.route = route
        switchedRoute[id] = route
    }

    /// Follows a session's phases for the route checks: a failed attempt looks at every route, and a route switched to
    /// that fails before it connects is skipped for 5 minutes (supervisor.ts:1050-1060). A blocked attempt counts: a
    /// saved LAN address that now answers as another machine blocks on the mismatch, where T3 moves on to the next route.
    ///
    /// A route that connects and drops before it is stable (`Backoff.resetAfter`) is cooled down
    /// too when it was a switch target or the drop came on a retry, so a flapping route yields to a healthy fallback
    /// (supervisor.ts at 6347, #57086). The route that connected is remembered for the next cold start.
    private func routePhaseChanged(_ id: String, from old: ConnectionState.Phase?, to new: ConnectionState.Phase, attempt: Int) {
        if new == .connected {
            routeConnectedAt[id] = (Date(), switchedRoute.removeValue(forKey: id) != nil)
            if let route = entries[id]?.route, let registration = saved.first(where: { $0.environmentId == id }) {
                LastConnectedRoute.remember(route, registration)
                // A start on the remembered route still looks for a better one once, as T3 does after `usedStartupHint`.
                if startedOnRememberedRoute.remove(id) != nil { checkRoutes(id, lost: false) }
            }
            return
        }
        let failed: Bool = switch new { case .backoff, .blocked: true; default: false }
        guard failed, old != new else { return }
        if let route = switchedRoute.removeValue(forKey: id) { routeBackoff[id, default: RouteBackoff()].switchFailed(route) }
        if let (at, wasSwitch) = routeConnectedAt.removeValue(forKey: id), let route = entries[id]?.route,
           (saved.first { $0.environmentId == id }?.routes.count ?? 0) > 1,
           Date().timeIntervalSince(at) < TimeInterval(Backoff.resetAfter.components.seconds),
           wasSwitch || attempt >= 2 {
            routeBackoff[id, default: RouteBackoff()].switchFailed(route)
        }
        checkRoutes(id, lost: true)
    }

    /// Add Environment: pairs over host and code, saves the route and its token, and connects
    /// (onboarding.ts `registerPairingConnection`). Pairing the local environment saves nothing, as
    /// T3's registry ignores platform environments. Returns the environment's label.
    func pair(host: String, code: String, routeTarget: String?, expected: String? = nil) async throws -> String {
        let result = try await Pairing.pair(host: host, code: code, expectedEnvironmentId: routeTarget ?? expected, identity: identity, knownEnvironments: saved)
        let d = result.descriptor
        guard d.environmentId != primaryId else { return d.label }
        let registration = EnvironmentRegistration(environmentId: d.environmentId, label: d.label, httpBaseURL: result.baseURL,
                                                   machine: d.platform?.machine)
        let catalog = self.catalog, token = result.token
        let stored = try await Task.detached { try catalog.add(registration, token: token, knownAddressOnly: routeTarget == nil) }.value
        upsertSaved(stored)
        // A new credential can make a refused route ready again (`credentials-changed`, supervisor.ts at 6347).
        routeBackoff[d.environmentId]?.networkChanged()
        // A new route to a machine that is already connected leaves its session on the route it uses. A
        // session keeps its token for life, so re-pairing the route it uses, or a session in error (a
        // revoked token), replaces it with one on the new token.
        let id = stored.environmentId
        let pairedInUse = routeInUse(id).map { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(result.baseURL) } ?? false
        if stored.enabled, entries[id]?.session == nil || pairedInUse || entries[id]?.state?.status == .error {
            addRemote(environmentId: stored.environmentId, label: stored.label, machine: stored.machine,
                      baseURL: result.baseURL, token: token, cached: cache.load(environmentId: stored.environmentId)?.snapshot)
        }
        changed()
        return d.label
    }

    /// `provisionDesktopSshEnvironment` (platform.ts:184-223): pairs over the tunnel with the credential the host
    /// issued, then saves the target and the route like a pairing link. Connection method `ssh` (resolver.ts:250).
    func pairSSH(_ bootstrap: SshEnvironmentLauncher.Bootstrap, routeTarget: String?) async throws -> String {
        let result = try await Pairing.pair(host: bootstrap.baseURL.absoluteString, code: bootstrap.credential, expectedEnvironmentId: routeTarget, identity: ClientIdentity(appVersion: identity.appVersion, connectionMethod: "ssh"))
        let d = result.descriptor
        guard d.environmentId != primaryId else { ssh.disconnect(bootstrap.target); return d.label }
        var registration = EnvironmentRegistration(environmentId: d.environmentId, label: d.label, httpBaseURL: result.baseURL, machine: d.platform?.machine)
        registration.sshTarget = bootstrap.target; registration.sshAlias = bootstrap.target.alias
        let catalog = self.catalog, token = result.token, toSave = registration
        var stored = try await Task.detached { try catalog.add(toSave, token: token) }.value
        // Connecting a switched-off SSH environment turns it back on (6347 onboarding.ts, #46020).
        if !stored.enabled {
            let id = stored.environmentId
            try await Task.detached { try catalog.setEnabled(true, environmentId: id) }.value
            stored.enabled = true
        }
        upsertSaved(stored)
        addRemote(environmentId: d.environmentId, label: d.label, machine: d.platform?.machine, cached: cache.load(environmentId: d.environmentId)?.snapshot) {
            ShellSession(environmentId: d.environmentId, baseURL: result.baseURL, token: token, cached: $0, connectionMethod: "ssh")
        }
        return d.label
    }

    private func upsertSaved(_ registration: EnvironmentRegistration) {
        if let i = saved.firstIndex(where: { $0.environmentId == registration.environmentId }) { saved[i] = registration } else { saved.append(registration) }
    }

    /// The row switch (`setEnabled`): off keeps the registration, token and cache and closes the socket;
    /// its projects and threads leave the sidebar. On connects again.
    func setEnabled(_ environmentId: String, _ enabled: Bool) async throws {
        let catalog = self.catalog
        try await Task.detached { try catalog.setEnabled(enabled, environmentId: environmentId) }.value
        guard let i = saved.firstIndex(where: { $0.environmentId == environmentId }) else { return }
        saved[i].enabled = enabled
        if enabled {
            connectSaved(saved[i])
        } else if entries[environmentId] != nil {
            drop(environmentId)
        }
        changed()
    }

    /// Pin or Unpin on a saved environment's row: a device-local flag (ConnectionsSettings.tsx:294, 1355).
    func setPinned(_ environmentId: String, _ pinned: Bool) async throws {
        let catalog = self.catalog
        try await Task.detached { try catalog.setPinned(pinned, environmentId: environmentId) }.value
        guard let i = saved.firstIndex(where: { $0.environmentId == environmentId }) else { return }
        saved[i].pinned = pinned
        changed()
    }

    /// The label a rename left on the server's descriptor, for the sidebar, the saved row and the catalog.
    func setLabel(_ environmentId: String, _ label: String) async {
        if entries[environmentId] != nil, entries[environmentId]?.label != label {
            entries[environmentId]?.label = label
            publishEnvironments()
        }
        if let i = saved.firstIndex(where: { $0.environmentId == environmentId }), saved[i].label != label {
            saved[i].label = label
            let catalog = self.catalog
            try? await Task.detached { try catalog.setLabel(label, environmentId: environmentId) }.value
        }
        changed()
    }

    /// The route list's remove button. Reconnects when the session used that route.
    func removeRoute(_ route: URL, environmentId: String) async throws {
        let catalog = self.catalog
        let updated = try await Task.detached { try catalog.removeRoute(route, environmentId: environmentId) }.value
        guard let updated else { return }
        // The T3 Connect route went: its environment tokens go with it (storageDocument.ts:76-90).
        if updated.relay == nil, saved.first(where: { $0.environmentId == environmentId })?.relay != nil {
            await t3Connect?.forget(environmentId: environmentId)
        }
        let wasInUse = routeInUse(environmentId).map { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(route) } ?? false
        upsertSaved(updated)
        if wasInUse, updated.enabled {
            drop(environmentId)
            connectSaved(updated)
        }
        changed()
    }

    /// A dropped route order from the route list. The session stays on the route it uses.
    func reorderRoutes(_ routes: [URL], environmentId: String) async throws {
        let catalog = self.catalog
        let updated = try await Task.detached { try catalog.reorderRoutes(routes, environmentId: environmentId) }.value
        guard let updated else { return }
        upsertSaved(updated)
        changed()
    }

    /// The thread banner's "Reconnect" (`retryEnvironment`).
    func reconnect(_ environmentId: String) {
        guard let supervisor = entries[environmentId]?.session?.supervisor else { return }
        // A retry walks every route, as T3's attempt does (driver.ts:83-130).
        checkRoutes(environmentId, lost: entries[environmentId]?.state?.phase != .connected)
        Task { await supervisor.retryNow() }
    }

    /// Development: a server and token from the command line. Not saved. The descriptor gives the
    /// environment's id, label and machine; while the server doesn't answer it retries on T3's ladder.
    func addDevelopment(baseURL: URL, token: String, primary: Bool) {
        let http = EnvironmentHTTP(baseURL: baseURL)
        Task {
            var failures = 0
            while true {
                do {
                    let descriptor = try await http.descriptor()
                    let id = descriptor.environmentId
                    if primary {
                        setPrimaryId(id)
                        if let cached = cache.load(environmentId: id)?.snapshot {
                            shellChanged(id, cached)
                            LaunchTiming.mark("cached sidebar")
                        }
                        setPrimaryDescriptor(descriptor)
                        attach(ShellSession(environmentId: id, baseURL: baseURL, token: token, cached: entries[id]?.snapshot), to: id)
                    } else {
                        addRemote(environmentId: id, label: descriptor.label, machine: descriptor.platform?.machine,
                                  baseURL: baseURL, token: token, cached: cache.load(environmentId: id)?.snapshot)
                    }
                    return
                } catch {
                    let delay = Backoff.delayMilliseconds(failureCount: failures, random: Double.random(in: 0..<1))
                    failures += 1
                    NSLog("environment at %@ not answering (%@), retrying in %d ms", baseURL.absoluteString,
                          String(describing: error), delay)
                    try? await Task.sleep(for: .milliseconds(delay))
                }
            }
        }
    }

    private func addRemote(environmentId id: String, label: String, machine: String?, baseURL: URL, token: String, cached: ShellSnapshot?) {
        addRemote(environmentId: id, label: label, machine: machine, cached: cached) {
            ShellSession(environmentId: id, baseURL: baseURL, token: token, cached: $0)
        }
        entries[id]?.route = baseURL
    }

    private func addRemote(environmentId id: String, label: String, machine: String?, cached: ShellSnapshot?,
                           session: (ShellSnapshot?) -> ShellSession) {
        guard id != primaryId else { return }
        if entries[id] == nil { order.append(id) }
        var entry = entries[id] ?? Entry(label: label)
        entry.label = label
        entry.machine = machine
        entries[id] = entry
        publishEnvironments()
        changed()
        if let cached, entry.snapshot == nil { shellChanged(id, cached) }
        attach(session(entries[id]?.snapshot), to: id)
    }

    // MARK: T3 Connect

    /// A machine just saved from the T3 Connect account: list it and connect it through the relay.
    func addedRelay(_ registration: EnvironmentRegistration) {
        upsertSaved(registration)
        if registration.enabled, entries[registration.environmentId]?.session == nil { connectSaved(registration) }
        changed()
    }

    /// After sign-out: the catalog already forgot `removed` and dropped the relay route of `updated`.
    /// Their sessions close; cached threads and per-environment state of removed machines go too.
    func appliedRelayRemoval(removed: [String], updated: [EnvironmentRegistration]) async {
        for id in removed {
            if entries[id] != nil {
                drop(id)
                ProjectIconStore.shared.remove(environmentId: id)
                onRemove?(id)
            }
            saved.removeAll { $0.environmentId == id }
            await cache.remove(environmentId: id)
            await threadCache?.removeEnvironment(id)
        }
        for registration in updated {
            let usedRelay = routeInUse(registration.environmentId).map { inUse in
                !registration.routes.contains { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(inUse) } } ?? false
            upsertSaved(registration)
            if usedRelay {
                drop(registration.environmentId)
                if registration.enabled { connectSaved(registration) }
            }
        }
        changed()
    }

    /// A sign-out whose catalog write failed: the relay token is gone, so close every session that uses
    /// a T3 Connect route. Registrations stay as saved.
    func detachRelaySessions() {
        for r in saved where entries[r.environmentId]?.session?.isRelay == true { drop(r.environmentId) }
    }

    /// Removes a saved or development environment: closes its socket, forgets its registration, token,
    /// cached shell and icons, and has every per-environment store drop its entries (`onRemove`).
    /// T3 clears only composer drafts here (L 3.5); this clears the rest too. The local environment
    /// is platform-managed and can't be removed.
    func remove(_ environmentId: String) {
        Task { try? await removeSaved(environmentId) }
    }

    /// "Remove from this device": forgets the registration, every route token and the cache.
    func removeSaved(_ environmentId: String) async throws {
        guard environmentId != primaryId else { return }
        removing.insert(environmentId)
        changed()
        defer { removing.remove(environmentId); changed() }
        if entries[environmentId] != nil {
            drop(environmentId)
            ProjectIconStore.shared.remove(environmentId: environmentId)
            onRemove?(environmentId)
        }
        await t3Connect?.forget(environmentId: environmentId)
        let catalog = self.catalog, cache = self.cache, threadCache = self.threadCache
        try await Task.detached {
            try catalog.remove(environmentId: environmentId)
            await cache.remove(environmentId: environmentId)
            await threadCache?.removeEnvironment(environmentId)
        }.value
        saved.removeAll { $0.environmentId == environmentId }
    }

    /// Stops the session and takes the environment out of the merged shell.
    private func drop(_ id: String) {
        if let target = saved.first(where: { $0.environmentId == id })?.sshTarget { ssh.disconnect(target) }
        entries[id]?.session?.stop()
        entries[id]?.watch?.cancel()
        entries[id] = nil
        onLiveShell?(id, nil)
        optimistic.remove(environmentId: id)
        shells.remove(id)
        if removing.contains(id), !triage.pending(environmentId: id).isEmpty { triage.remove(environmentId: id); triage.save(); publishTriagePending() }
        iconRoutes.set(id, nil)
        order.removeAll { $0 == id }
        publishEnvironments()
        merge()
        onSessionChange?(id)
        changed()
    }

    // MARK: Sessions and shells

    private func attach(_ session: ShellSession?, to id: String) {
        guard entries[id] != nil else { return }
        if let old = entries[id]?.session, old !== session { old.stop() }
        entries[id]?.session = session
        entries[id]?.watch?.cancel()
        entries[id]?.state = nil
        entries[id]?.watch = session.map { session in
            Task { [weak self, weak session] in
                guard let stream = await session?.supervisor.states() else { return }
                for await state in stream {
                    guard let self, let session, self.entries[id]?.session === session else { return }
                    let old = self.entries[id]?.state?.phase
                    self.entries[id]?.state = state
                    if old != state.phase { self.routePhaseChanged(id, from: old, to: state.phase, attempt: state.attempt) }
                    self.changed()
                }
            }
        }
        changed()
        onLiveShell?(id, nil)
        if let session {
            // ServerController may have set `onSnapshot` (cache, activity); chain after it.
            let previous = session.onSnapshot
            session.onSnapshot = { [weak self, weak session] snapshot in
                previous?(snapshot)
                guard let self, let session, self.entries[id]?.session === session else { return }
                self.onLiveShell?(id, snapshot)
                self.drainTriage(id, snapshot)
                if id == self.primaryId { LaunchTiming.mark("live sidebar") }
                if id != self.primaryId { Task { await self.cache.noteChanged(snapshot, environmentId: id) } }
            }
            session.onDisplaySnapshot = { [weak self, weak session] snapshot, activity in
                guard let self, let session, self.entries[id]?.session === session else { return }
                self.shellChanged(id, snapshot, activity: activity)
            }
            iconRoutes.set(id, IconRoutes.Route(supervisor: session.supervisor, http: session.http, token: session.token))
            ProjectIconStore.shared.forget(environmentId: id)
            session.start()
        }
        onSessionChange?(id)
    }

    /// `activity`: threads the store says moved only activity fields since its last update (6316 patches). It holds only
    /// while no optimistic or waiting change sits on this environment, since those rewrite rows here.
    private func shellChanged(_ id: String, _ snapshot: ShellSnapshot, activity: Set<ThreadId> = []) {
        guard entries[id] != nil else { return }
        entries[id]?.snapshot = snapshot
        let overlaid = optimistic.holds(environmentId: id) || !triage.pending(environmentId: id).isEmpty
        optimistic.reconcile(environmentId: id, snapshotSequence: snapshot.snapshotSequence)
        // The waiting changes go under the optimistic ones, as T3 wraps the outbox's snapshot (threadCommands.ts at 5258).
        shells.set(optimistic.apply(triage.apply(snapshot, environmentId: id), environmentId: id), environmentId: id,
                   activityOnly: overlaid ? [] : activity)
        merge(activity: shells.lastActivityOnly ? shells.lastChangedThreadIds : nil)
    }

    /// Re-merges an environment's last shell after its optimistic updates changed.
    private func reapplyOptimistic(_ id: String) {
        guard let snapshot = entries[id]?.snapshot else { return }
        shellChanged(id, snapshot)
    }

    // MARK: Commands

    enum CommandError: LocalizedError {
        case notConnected
        var errorDescription: String? { "This environment is not connected." }
    }

    /// Provider maintenance replies also carry authoritative statuses if the push was missed.
    var onProviderUpdateReply: ((String, [ServerProvider]) -> Void)?

    private func acceptProviderUpdateReply(_ reply: JSONValue, method: String, environmentId: String, session: ShellSession) {
        guard ["server.updateProvider", "server.refreshProviders"].contains(method), self.session(environmentId) === session,
              let providers = try? reply["providers"]?.decode(as: [ServerProvider].self) else { return }
        onProviderUpdateReply?(environmentId, providers)
    }

    /// One unary call on the environment's own socket.
    func request(_ environmentId: String, _ method: String, _ payload: JSONValue) async throws -> JSONValue {
        guard let session = session(environmentId) else { throw CommandError.notConnected }
        let input = method == "server.refreshProviders" ? ProviderWorkspaceSnapshots.refreshInput(payload, capabilities: await session.supervisor.serverCapabilities) : payload
        let reply = try await session.supervisor.request(method, payload: input)
        acceptProviderUpdateReply(reply, method: method, environmentId: environmentId, session: session)
        return reply
    }

    /// One unary call that gives up after `timeout`, for calls queued behind each other.
    func request(_ environmentId: String, _ method: String, _ payload: JSONValue, timeout: Duration) async throws -> JSONValue {
        guard let session = session(environmentId) else { throw CommandError.notConnected }
        let input = method == "server.refreshProviders" ? ProviderWorkspaceSnapshots.refreshInput(payload, capabilities: await session.supervisor.serverCapabilities) : payload
        let reply = try await session.supervisor.request(method, payload: input, timeout: timeout)
        acceptProviderUpdateReply(reply, method: method, environmentId: environmentId, session: session)
        return reply
    }

    /// `orchestration.dispatchCommand` on the environment of `threadId` (a scoped id). With `update`, the
    /// sidebar shows the change at once; a failure takes it back, a success keeps it until the shell
    /// reaches the command's sequence (`createOptimisticThreadLifecycle`).
    @discardableResult
    func dispatch(_ threadId: ThreadId, _ payload: JSONValue, optimistic update: OptimisticThreadUpdate? = nil) async throws -> JSONValue {
        try await dispatch(threadId, payload, begun: update.flatMap { beginOptimistic($0, threadId: threadId) })
    }

    /// Shows `update` now for a command sent later with `dispatch(_:_:begun:)`, as T3's drop shows a thread's new
    /// group while the order keys go out first (Sidebar.tsx:2713-2723 at 6316).
    func beginOptimistic(_ update: OptimisticThreadUpdate, threadId: ThreadId) -> Int? {
        guard let env = threadId.environmentId else { return nil }
        let token = optimistic.begin(update, threadId: threadId.localId, environmentId: env)
        reapplyOptimistic(env)
        return token
    }

    /// Takes back an update begun with `beginOptimistic` whose command was never sent.
    func cancelOptimistic(_ token: Int, threadId: ThreadId) {
        optimistic.cancel(token)
        if let env = threadId.environmentId { reapplyOptimistic(env) }
    }

    /// `orchestration.dispatchCommand` sent again with the same command id on each new socket after a lost one, so a
    /// command the server accepted is neither lost nor doubled (`resendAfterSocketLoss`, commands.ts at 6347).
    @discardableResult
    func dispatchResending(_ threadId: ThreadId, _ payload: JSONValue, maxResends: Int = 2) async throws -> JSONValue {
        guard let env = threadId.environmentId, let supervisor = session(env)?.supervisor else { throw CommandError.notConnected }
        return try await supervisor.resendAfterSocketLoss(maxResends: maxResends) {
            try await supervisor.request("orchestration.dispatchCommand", payload: payload)
        }
    }

    @discardableResult
    func dispatch(_ threadId: ThreadId, _ payload: JSONValue, begun token: Int?) async throws -> JSONValue {
        guard let env = threadId.environmentId else {
            if let token { optimistic.cancel(token) }
            throw CommandError.notConnected
        }
        do {
            let result = try await request(env, "orchestration.dispatchCommand", payload)
            if let token {
                if let sequence = ThreadCommands.sequence(result) { optimistic.confirm(token, sequence: sequence) } else { optimistic.cancel(token) }
                reapplyOptimistic(env)
            }
            return result
        } catch {
            if let token { optimistic.cancel(token); reapplyOptimistic(env) }
            throw error
        }
    }

    // MARK: Offline settle and snooze

    /// Settle or snooze. When the environment is not connected, the change waits on this device, shows at once and
    /// reads "Pending" (`queueWhenOffline`, threadTriageOutbox.ts:230-246 at 5258). A send that goes through replaces
    /// any waiting change, since the server now has the newer decision.
    func dispatchTriage(_ threadId: ThreadId, _ action: ThreadTriageOutbox.Action) async throws {
        guard let env = threadId.environmentId else { throw CommandError.notConnected }
        let local = threadId.localId
        // Judged against the thread as the user saw it when acting.
        let seen = entries[env]?.snapshot?.threads.first { $0.id == local }
        let commandId = ThreadCommands.newCommandId()
        let token = optimistic.begin(action.update, threadId: local, environmentId: env)
        reapplyOptimistic(env)
        do {
            let result = try await request(env, "orchestration.dispatchCommand", Self.triageCommand(local, action, commandId: commandId))
            if let sequence = ThreadCommands.sequence(result) { optimistic.confirm(token, sequence: sequence) } else { optimistic.cancel(token) }
            forgetTriage(env, local)
            reapplyOptimistic(env)
        } catch {
            optimistic.cancel(token)
            if isUnavailable(error, env), let seen, triage.queue(action, thread: seen, environmentId: env, commandId: commandId) {
                triageChanged(env)
                return
            }
            reapplyOptimistic(env)
            throw error
        }
    }

    /// Un-settle or Wake. A waiting change of that kind is removed first; while the shell is not live that is the whole
    /// undo, and true means nothing needs sending (`cancelQueued`, threadTriageOutbox.ts:262-302 at 5258). A socket that
    /// reconnected but whose shell has not caught up counts as not live, as in T3.
    func cancelWaitingTriage(_ threadId: ThreadId, type: String) -> Bool {
        guard let env = threadId.environmentId,
              triage.cancel(environmentId: env, threadId: threadId.localId.rawValue, type: type) else { return false }
        triageChanged(env)
        return !shellIsLive(env)
    }

    /// `shellStatusAtom(environmentId) === "live"`: connected, and the shell caught up on this connection.
    private func shellIsLive(_ env: String) -> Bool {
        guard let state = entries[env]?.state, state.phase == .connected, let session = entries[env]?.session else { return false }
        return session.liveness.isLive(connectedGeneration: state.generation)
    }

    /// The thread's waiting change, if any, is out of date once a newer decision reached the server.
    func forgetTriage(_ env: String, _ local: ThreadId) {
        guard triage.pendingThreads(environmentId: env).contains(local.rawValue) else { return }
        triage.forget(environmentId: env, threadId: local.rawValue)
        triageChanged(env)
    }

    /// Not connected, so the server never saw the command (`EnvironmentRpcUnavailableError`).
    private func isUnavailable(_ error: Error, _ env: String) -> Bool {
        if error is CommandError { return true }
        guard let rpc = error as? RPCClientError, rpc.isTransport else { return false }
        return entries[env]?.state?.phase != .connected
    }

    private static func triageCommand(_ local: ThreadId, _ action: ThreadTriageOutbox.Action, commandId: String) -> JSONValue {
        switch action {
        case .settle: ThreadCommands.settle(local, commandId: commandId)
        case .snooze(let until): ThreadCommands.snooze(local, until: until, commandId: commandId)
        }
    }

    private func triageChanged(_ env: String) {
        triage.save()
        publishTriagePending()
        reapplyOptimistic(env)
    }

    /// The threads whose change waits, scoped, for the sidebar's "Pending".
    private func publishTriagePending() {
        let pending = Set(triage.entries.map { ThreadId($0.threadId).scoped(to: $0.environmentId) })
        if sidebar?.state.pendingSync != pending { sidebar?.state.pendingSync = pending }
    }

    /// Sends the waiting changes once the environment's shell is live (`replay`, threadTriageOutbox.ts:128-150 at
    /// 5258), from the live shell's own event, never a timer. The live shell wins: a change whose thread moved
    /// meanwhile is dropped. A send that fails for the connection stays for the next live shell, any other failure
    /// drops it. Each goes under its stored command id, which the server answers only once.
    private func drainTriage(_ env: String, _ snapshot: ShellSnapshot) {
        guard !drainingTriage.contains(env), !triage.pending(environmentId: env).isEmpty,
              entries[env]?.state?.phase == .connected else { return }
        drainingTriage.insert(env)
        Task { [weak self] in
            guard let self else { return }
            // A shell that trims older settled threads may have left the row out; the host may still have it
            // (threadTriageOutbox.ts at 6347, #45594). A failed read keeps the change for the next sync.
            // ponytail: no re-read when the shell moves past the family's sequence; add it if a stale replay shows up
            var snapshot = snapshot, unread: Set<String> = []
            if snapshot.olderSettled != nil, let session = self.session(env) {
                for entry in self.triage.pending(environmentId: env) where !snapshot.threads.contains(where: { $0.id.rawValue == entry.threadId }) {
                    let json = try? await session.supervisor.request("orchestration.getThreadFamily",
                                                                     payload: .object(ShellWireFlags.payload.merging(["threadId": .string(entry.threadId)]) { $1 }))
                    if let threads = (try? json?.decode(as: ShellThreadRead.self))?.threads { snapshot.threads += threads }
                    else { unread.insert(entry.commandId) }
                }
            }
            let plan = self.triage.replay(snapshot, environmentId: env)
            let drop = plan.drop.filter { !unread.contains($0.commandId) }
            for entry in drop { self.triage.forget(commandId: entry.commandId) }
            if !drop.isEmpty { self.triageChanged(env) }
            for entry in plan.send {
                // Undone on this device while an earlier change went out.
                guard self.triage.entries.contains(where: { $0.commandId == entry.commandId }) else { continue }
                let local = ThreadId(entry.threadId)
                do {
                    _ = try await self.dispatch(local.scoped(to: env), Self.triageCommand(local, entry.action, commandId: entry.commandId),
                                                optimistic: entry.action.update)
                } catch {
                    if error is CommandError || (error as? RPCClientError)?.isTransport == true { continue }
                }
                self.triage.forget(commandId: entry.commandId)
                self.triageChanged(env)
            }
            self.drainingTriage.remove(env)
        }
    }

    /// `activity` names the threads of a tick that moved only activity fields: the sidebar redraws those rows and
    /// the thread view checks its visit, and the consumers that read structure sleep through it (perf doc P1).
    private func merge(activity: Set<ThreadId>? = nil) {
        let started = Self.measuresShellTicks ? ContinuousClock.now : nil
        let shown = shells.merged(order: order)
        sidebar?.setSnapshot(shown, animated: sidebar?.snapshot != nil, changedThreadIds: shells.lastChangedThreadIds)
        if let activity, let shown {
            onShellActivity?(shown, activity)
        } else {
            if let shown { onShell?(shown) }
            for o in shellObservers { o() }
        }
        if let started {
            let took = (ContinuousClock.now - started).components
            let us = took.seconds * 1_000_000 + took.attoseconds / 1_000_000_000_000
            FileHandle.standardError.write(Data("shell tick \(activity == nil ? "structural" : "activity") \(us) us\n".utf8))
        }
    }

    /// `--measure-shell-ticks`: log each merge's main-thread time to stderr, to compare app CPU with agents working.
    private static let measuresShellTicks = CommandLine.arguments.contains("--measure-shell-ticks")

    private func publishEnvironments() {
        guard let sidebar else { return }
        var envs = SidebarEnvironments(primaryId: primaryId)
        for (id, entry) in entries {
            envs.labels[id] = entry.label
            if let machine = entry.iconOverride ?? entry.machine { envs.machines[id] = machine }
        }
        sidebar.state.environments = envs
    }

    /// Ends every session (quit).
    func stopAll() {
        for id in order { entries[id]?.session?.stop() }
        // Waits until each SSH host has stopped its server. The windows go first, so the wait doesn't show.
        if ssh.hasTunnels { NSApp.windows.forEach { $0.orderOut(nil) }; CATransaction.flush() }
        ssh.shutdown()
    }

    /// Searches every connected environment at once and scopes the matches (`orchestration.searchThreads`).
    func searchThreads(_ query: String) async -> [ThreadSearchMatch]? {
        let revision = shellSearchGeneration
        let projectIds = sidebar?.resolvedProjectIds
        let sessions = order.compactMap { id in entries[id]?.session.map { (id, $0, entries[id]?.label ?? "") } }
        guard !sessions.isEmpty else { return nil }
        return await withTaskGroup(of: [ThreadSearchMatch]?.self) { group in
            for (id, session, label) in sessions {
                group.addTask {
                    await self.searchThreadMatches(query, id: id, session: session, label: label,
                                                   projectIds: projectIds, revision: revision)
                }
            }
            var all: [ThreadSearchMatch]?
            for await part in group { if let part { all = (all ?? []) + part } }
            return all
        }
    }

    private func searchThreadMatches(_ query: String, id: String, session: ShellSession, label: String,
                                     projectIds: Set<ProjectId>?, revision: Int) async -> [ThreadSearchMatch]? {
        let generation = await session.store.generation
        var payload: [String: JSONValue] = ["query": .string(query)]
        // The server needs a word of three or more letters to match messages; a shorter query still finds the
        // titles of older settled threads the shell leaves out (threadSearch.ts:126-151).
        let searchMessages = !PaletteScoring.messageSearchTokens(query).long.isEmpty
        let cut = session.omissions.omitOlderSettled ? await session.store.snapshot?.olderSettled : nil
        guard searchMessages || cut != nil else { return [] }
        if let cut {
            payload["olderSettledBefore"] = .string(cut.before)
            payload["environmentLabel"] = .string(label)
            if let projectIds {
                payload["projectIds"] = .array(projectIds.filter { $0.environmentId == id }.map { .string($0.localId.rawValue) })
            }
            if !searchMessages { payload["titlesOnly"] = .bool(true) }
        }
        guard let json = try? await session.supervisor.request("orchestration.searchThreads", payload: .object(payload)),
              !Task.isCancelled, self.shellSearchGeneration == revision, generation == (await session.store.generation),
              let result = try? json.decode(as: ThreadSearchResult.self) else { return nil }
        let matches = result.matches
        if let sequence = result.snapshotSequence, let rows = result.threads {
            await session.mountSearch(.init(snapshotSequence: sequence, threads: rows), generation: generation)
        }
        return matches.map { EnvironmentScope.scope($0, id) }
    }

    /// One project's older settled threads whose titles match `query`, which the shell leaves out
    /// (`titlesOnly` with `projectIds`, threadSearch.ts:126-151). Empty when the shell omits none; nil on failure.
    func searchOlderTitles(_ query: String, environmentId id: String, projectId: String) async -> [ThreadShell]? {
        guard let session = session(id) else { return nil }
        guard session.omissions.omitOlderSettled, let cut = await session.store.snapshot?.olderSettled else { return [] }
        let payload: [String: JSONValue] = [
            "query": .string(query), "titlesOnly": .bool(true), "olderSettledBefore": .string(cut.before),
            "environmentLabel": .string(entries[id]?.label ?? ""), "projectIds": .array([.string(projectId)]),
        ]
        guard let json = try? await session.supervisor.request("orchestration.searchThreads", payload: .object(payload)),
              let result = try? json.decode(as: ThreadSearchResult.self) else { return nil }
        return result.threads ?? []
    }

    func clearShellSearch() {
        shellSearchGeneration += 1
        for entry in entries.values {
            guard let session = entry.session else { continue }
            Task { await session.mountSearch(nil, generation: await session.store.generation) }
        }
    }

    /// Project icon routes, read from the icon store's detached loads.
    final class IconRoutes: @unchecked Sendable {
        struct Route { let supervisor: ConnectionSupervisor; let http: EnvironmentHTTP; let token: String }
        private let lock = NSLock()
        private var routes: [String: Route] = [:]
        func set(_ id: String, _ route: Route?) { lock.withLock { routes[id] = route } }
        func get(_ id: String) -> Route? { lock.withLock { routes[id] } }
    }
}
