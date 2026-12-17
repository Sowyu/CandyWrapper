import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol

/// Updates version-skewed servers the way T3 does (ServerUpdateAction.tsx, versionSkew.ts, client-runtime
/// state/server.ts:684-912): one update per environment at a time, its stage for every surface (the
/// composer notice, the Connections rows), and T3's toasts when it ends. A server is behind when it runs
/// an older T3 than the newest release on its track (`UpdateEverythingLogic.newestTarget`), read from its lifecycle `welcome`.
/// Nothing runs while no update does.
@MainActor
final class ServerUpdates {
    private let environments: Environments
    private var states: [String: ServerUpdateState] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var lifecycle: [String: (shell: ShellSession, observer: UUID)] = [:]
    private var observers: [UUID: () -> Void] = [:]
    /// The failed update the user dismissed per environment (`dismissServerUpdateFailure`): only that attempt.
    private var dismissedFailures: [String: ServerUpdateState] = [:]
    private var updatingAll = false
    /// Why the last quiet update of an environment failed ("Update everything" reads it).
    private var quietFailures: [String: String] = [:]

    /// The toast stack in view: Settings while it shows, else the thread panel.
    var toasts: () -> ToastViewport? = { nil }
    var window: () -> NSWindow? = { nil }
    /// The environment's `continueThreadsAfterServerUpdate` server setting.
    var continueThreads: (String) -> Bool = { _ in false }
    /// The server is one CandyWrapper started on this Mac (`ServerController`), not T3's.
    var isOwnServer: (String) -> Bool = { _ in false }
    var runtimeUpdater: RuntimeUpdateController?

    func ownRuntimeState(_ id: String) -> DesktopUpdateState? {
        guard runtimeUpdater?.environmentId == id, runtimeUpdater?.state.enabled == true else { return nil }
        return runtimeUpdater?.state
    }


    /// Hosts that refused this client's protocol, by environment id: their HTTP descriptor, read once per refusal.
    private var outdated: [String: EnvironmentDescriptor] = [:]
    private var outdatedReads: Set<String> = []
    private var checkedDescriptors: [String: EnvironmentDescriptor] = [:]

    init(environments: Environments) {
        self.environments = environments
        environments.observe { [weak self] in self?.readOutdatedHosts() }
    }

    isolated deinit {
        releaseStartup?.cancel()
        if let activation { NotificationCenter.default.removeObserver(activation) }
    }

    // MARK: The newest releases

    private var published: PublishedReleases?
    private var releaseSchedule = ReleaseCheckSchedule(launchedAt: Date())
    private var releaseCheck: Task<Bool, Never>?
    private var releaseStartup: Task<Void, Never>?
    private var activation: (any NSObjectProtocol)?

    /// Looks up the newest T3 releases 15 seconds after launch, then at most hourly when the app comes forward or
    /// something changes on a connected machine.
    func startReleaseChecks() {
        guard releaseStartup == nil, activation == nil else { return }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkReleasesIfDue() }
        }
        environments.observe { [weak self] in self?.checkReleasesIfDue() }
        environments.observeShell { [weak self] in self?.checkReleasesIfDue() }
        releaseStartup = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15.1))
            if !Task.isCancelled { self?.checkReleasesIfDue() }
        }
    }

    private func checkReleasesIfDue() {
        guard releaseCheck == nil, releaseSchedule.isDue(Date()) else { return }
        Task { await checkReleases() }
    }

    /// Asks npm now, or joins the lookup under way. False when it failed. CandyWrapper's own server has its own
    /// release feed, so nothing is asked while no other server is here.
    @discardableResult
    func checkReleases() async -> Bool {
        if let releaseCheck { return await releaseCheck.value }
        guard environments.environmentIds.contains(where: { ownRuntimeState($0) == nil && !isOwnServer($0) }) else { return true }
        let check = Task { [weak self] in
            let found = try? await PublishedReleases.fetch()
            guard let self else { return false }
            releaseCheck = nil
            releaseSchedule.finished(Date(), succeeded: found != nil)
            if let found, found != published { published = found; changed() }
            return found != nil
        }
        releaseCheck = check
        return await check.value
    }

    /// The version this server should run. A server CandyWrapper starts over SSH runs the T3 version this app was built
    /// for, as in T3 (`archiveVersion`, desktop main.ts:117), and can't update itself, so npm's newest doesn't count there.
    func target(_ environmentId: String, serverVersion: String) -> String {
        if capabilities(environmentId).selfUpdate == nil, environments.saved.contains(where: { $0.environmentId == environmentId && $0.sshTarget != nil }) {
            return ServerVersionSkewLogic.clientVersion
        }
        return UpdateEverythingLogic.newestTarget(for: serverVersion, published: published)
    }

    @discardableResult
    func observe(_ change: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = change
        return id
    }

    func unobserve(_ id: UUID) { observers[id] = nil }

    func changed() { for o in observers.values { o() } }

    /// The database upgrade step of each server restarting into an update, while it answers 503 with one.
    private var migrations: [String: DatabaseMigrationProgress] = [:]
    /// "Finishing update": only while the update waits for the restarted server.
    func migration(_ environmentId: String) -> DatabaseMigrationProgress? {
        guard case .running(.resuming, _, _) = state(environmentId) else { return nil }
        return migrations[environmentId]
    }

    /// The launcher's id of each accepted update that still runs, kept for a pass this app relaunches in.
    private var updateIds: [String: String] = [:]
    func updateId(_ environmentId: String) -> String? { updateIds[environmentId] }

    /// `followHandedOffServers` sets the update state of a server that a relaunch left restarting (updateEverythingRun.tsx:331-341),
    /// so nothing offers its update again until it is back; `followed: nil` ends that.
    func setFollowed(_ environmentId: String, targetVersion: String?) {
        guard tasks[environmentId] == nil else { return }
        if let targetVersion {
            states[environmentId] = .running(stage: .resuming, fromVersion: descriptor(environmentId)?.serverVersion ?? targetVersion,
                                             targetVersion: targetVersion)
        } else if states[environmentId]?.isRunning == true {
            states[environmentId] = .idle
        }
        changed()
    }

    /// A new session for the environment: follow its lifecycle so a restarted server's version shows.
    func sessionChanged(_ environmentId: String) {
        checkedDescriptors[environmentId] = nil
        if let old = lifecycle.removeValue(forKey: environmentId) { old.shell.lifecycleObservers[old.observer] = nil }
        if let shell = environments.session(environmentId) {
            let id = UUID()
            shell.lifecycleObservers[id] = { [weak self] json in
                if json["type"]?.stringValue == "welcome" { self?.checkedDescriptors[environmentId] = nil; self?.changed() }
                // A ready can carry the outcome of an update a relaunched pass still follows.
                else if json["type"]?.stringValue == "ready" { self?.changed() }
            }
            lifecycle[environmentId] = (shell, id)
        }
        changed()
    }

    // MARK: Reading

    /// The environment the server describes in its last `welcome`.
    func descriptor(_ environmentId: String) -> EnvironmentDescriptor? {
        checkedDescriptors[environmentId] ?? (try? environments.session(environmentId)?.welcome?["environment"]?.decode(as: EnvironmentDescriptor.self))
    }

    /// Re-read connected servers without reconnecting their sockets or interrupting turns. Returns the ids that failed.
    func check() async -> [String] {
        await withTaskGroup(of: String?.self) { group in
            for id in environments.environmentIds where environments.state(id)?.status == .connected {
                group.addTask { [weak self] in await self?.checkDescriptor(id) ?? false ? nil : id }
            }
            var failed: [String] = []
            for await id in group { if let id { failed.append(id) } }
            return failed
        }
    }

    private func checkDescriptor(_ id: String) async -> Bool {
        guard let shell = environments.session(id) else { return false }
        let welcome = shell.welcome
        do {
            let descriptor = try await shell.http.descriptor()
            guard environments.session(id) === shell, shell.welcome == welcome,
                  descriptor.environmentId == id else { return false }
            checkedDescriptors[id] = descriptor
            changed()
            return true
        } catch { return false }
    }

    func capabilities(_ environmentId: String) -> ServerUpdateCapabilities {
        ServerUpdateCapabilities(descriptor(environmentId)?.capabilities ?? [:])
    }

    /// `serverUpdateStateForServerVersion`: a failure clears once the server runs another version.
    func state(_ environmentId: String) -> ServerUpdateState {
        if let runtime = ownRuntimeState(environmentId) {
            let target = runtime.downloadedVersion ?? runtime.availableVersion ?? runtime.currentVersion
            if runtime.isRestarting { return .running(stage: .resuming, fromVersion: runtime.currentVersion, targetVersion: target) }
            if runtime.status == .downloading { return .running(stage: .downloading, fromVersion: runtime.currentVersion, targetVersion: target) }
            if let message = runtime.message, runtime.errorContext == .install {
                return .failed(stage: .resuming, fromVersion: runtime.currentVersion, targetVersion: target, message: message)
            }
            return .idle
        }
        return (states[environmentId] ?? .idle).forServerVersion(descriptor(environmentId)?.serverVersion)
    }

    /// `resolveVersionMismatch`: the server's version and the one it should run, when it is behind that.
    func mismatch(_ environmentId: String) -> (server: String, client: String)? {
        if let runtime = ownRuntimeState(environmentId) {
            guard let target = runtime.availableVersion ?? runtime.downloadedVersion else { return nil }
            return (runtime.currentVersion, target)
        }
        if isOwnServer(environmentId) { return nil }
        guard let server = descriptor(environmentId)?.serverVersion else { return nil }
        let target = target(environmentId, serverVersion: server)
        return ServerVersionSkewLogic.serverIsBehind(server, client: target) ? (server, target) : nil
    }

    /// The environment's managed policy, from its server config.
    var policy: (String) -> ManagedPolicy? = { _ in nil }
    /// "{organization} manages T3 Code updates." when the policy turns updates off (ServerUpdateAction.tsx:62-68, 361-370).
    func updatesDenial(_ environmentId: String) -> String? { policy(environmentId).updatesDenial }

    /// `canUpdateServer`: an authenticated session granted `environment:maintain`, and a policy that allows updates.
    func canUpdate(_ environmentId: String) -> Bool {
        updatesDenial(environmentId) == nil
            && environments.authSession(environmentId)?.grants(AuthScopes.environmentMaintain) == true
            && (ownRuntimeState(environmentId) == nil || runtimeUpdater?.busy == false)
    }

    /// What the update control offers for a server behind this client.
    func offer(_ environmentId: String, serverLabel: String) -> ServerUpdateOffer? {
        guard let mismatch = mismatch(environmentId) else { return nil }
        let caps = capabilities(environmentId)
        // Our runtime has its own release feed and separate Download and Restart clicks.
        if ownRuntimeState(environmentId) != nil { return .update(confirm: nil) }
        return ServerUpdateOffer(caps, targetVersion: mismatch.client, serverLabel: serverLabel)
    }

    // MARK: Updating

    /// The button: the desktop app's confirmation first, then the update.
    func request(_ environmentId: String, serverLabel: String) {
        if ownRuntimeState(environmentId) != nil {
            if canUpdate(environmentId) { runtimeUpdater?.request() }
            return
        }
        guard canUpdate(environmentId), tasks[environmentId] == nil else { return }
        guard case .update(let question)? = offer(environmentId, serverLabel: serverLabel) else { return }
        guard let question, let window = window() else { return start(environmentId, serverLabel: serverLabel) }
        ConfirmCopy.present(question, destructive: false, in: window) { [weak self] yes in
            if yes { self?.start(environmentId, serverLabel: serverLabel) }
        }
    }

    /// Saved machines "Update all" reaches: switched on, connected, behind, remotely updatable, not mid-update
    /// (ConnectionsSettings.tsx:2075-2120).
    func updateAllTargets() -> [String] {
        environments.saved.compactMap { r in
            let id = r.environmentId
            guard r.enabled, environments.state(id)?.status == .connected, mismatch(id) != nil, !state(id).isRunning,
                  capabilities(id).canUpdateRemotely, updatesDenial(id) == nil else { return nil }
            return id
        }
    }

    /// `ServerUpdatesAction`: one confirmation for the desktop apps among them, then each update on its own.
    func updateAll() {
        guard !updatingAll else { return }
        let targets = updateAllTargets().filter { tasks[$0] == nil }
        guard !targets.isEmpty else { return }
        let label: (String) -> String = { [environments] in environments.label($0) ?? $0 }
        let run = { [weak self] in
            for id in targets { self?.start(id, serverLabel: label(id), failureTitle: "\(label(id)) update failed") }
        }
        let desktops = targets.filter { capabilities($0).selfUpdate == .desktopManaged }
        guard !desktops.isEmpty, let window = window() else { return run() }
        updatingAll = true
        ConfirmCopy.present(ServerUpdateCopy.desktopConfirmAll(labels: desktops.map(label)), destructive: false, in: window) { [weak self] yes in
            self?.updatingAll = false
            if yes { run() }
        }
    }

    enum QuietOutcome: Equatable { case updated, skipped, failed(String) }

    /// `updateServer(server, { quiet: true })` for "Update everything": no toasts. A server that can't update now,
    /// or already is, is skipped rather than joined (ServerUpdateAction.tsx:84-87).
    /// Downloads and preflights a server's update without restarting it, while provider installs run
    /// (useUpdateEverything.ts `stageServers`, #35346). Only a server that advertises `serverUpdateStaging`
    /// gets `stageOnly`; a failed stage only means the update downloads later.
    func stage(_ environmentId: String) -> Task<Void, Never>? {
        let caps = capabilities(environmentId)
        guard caps.staging, tasks[environmentId] == nil, canUpdate(environmentId), let shell = environments.session(environmentId),
              let target = mismatch(environmentId)?.client else { return nil }
        let input = ServerUpdateLogic.input(targetVersion: target, continueRunningThreads: false, stageOnly: true)
        return Task { _ = try? await shell.supervisor.request("server.updateServer", payload: input) }
    }

    /// A Stable/Nightly switch's request for one server: its version, the desktop app's track and the checked migration.
    struct SwitchTarget { var version: String; var channel: String?; var databaseMigration: Int? }

    func updateQuietly(_ environmentId: String, serverLabel: String, switchTarget: SwitchTarget? = nil) async -> QuietOutcome {
        guard tasks[environmentId] == nil else { return .skipped }
        quietFailures[environmentId] = nil
        start(environmentId, serverLabel: serverLabel, quiet: true, switchTarget: switchTarget)
        guard let task = tasks[environmentId] else { return .skipped }
        await task.value
        return quietFailures.removeValue(forKey: environmentId).map { .failed($0) } ?? .updated
    }

    private func start(_ environmentId: String, serverLabel: String, failureTitle: String = ServerUpdateCopy.failureTitle, quiet: Bool = false,
                       switchTarget: SwitchTarget? = nil) {
        guard ownRuntimeState(environmentId) == nil, !isOwnServer(environmentId),
              tasks[environmentId] == nil, canUpdate(environmentId), let shell = environments.session(environmentId) else { return }
        // A track switch names its own target, which may be older than this client or than the server.
        let found = switchTarget.flatMap { t in descriptor(environmentId).map { (server: $0.serverVersion, client: t.version) } }
        guard let mismatch = found ?? mismatch(environmentId) else { return }
        let caps = capabilities(environmentId)
        let from = mismatch.server
        let continueThreads = caps.threadContinuation && continueThreads(environmentId)
        states[environmentId] = .running(stage: .downloading, fromVersion: from, targetVersion: mismatch.client)
        changed()
        let http = shell.http
        // A step left from an earlier run is cleared here: `migration(_:)` shows one only while resuming.
        migrations[environmentId] = nil
        tasks[environmentId] = Task { [weak self] in
            do {
                let result = try await ServerUpdater.run(supervisor: shell.supervisor, targetVersion: mismatch.client,
                                                         continueRunningThreads: continueThreads, capabilities: caps,
                                                         channel: switchTarget?.channel, targetDatabaseMigration: switchTarget?.databaseMigration,
                                                         startupMigration: { await http.startupMigration() },
                                                         onMigration: { progress in
                    await MainActor.run {
                        guard self?.migrations[environmentId] != progress else { return }
                        self?.migrations[environmentId] = progress
                        self?.changed()
                    }
                },
                                                         onAccepted: { accepted in
                    await MainActor.run { self?.updateIds[environmentId] = accepted.updateId }
                }) { stage, target in
                    await MainActor.run {
                        self?.states[environmentId] = .running(stage: stage, fromVersion: from, targetVersion: target)
                        self?.changed()
                    }
                }
                guard let self else { return }
                states[environmentId] = .idle
                if !quiet {
                    toast(ToastView(title: ServerUpdateCopy.successTitle(serverLabel: serverLabel),
                                    message: ServerUpdateCopy.successDescription(caps.selfUpdate, targetVersion: result.targetVersion), kind: .success))
                }
            } catch is CancellationError {
                self?.states[environmentId] = .idle
                if quiet { self?.quietFailures[environmentId] = "Server update was interrupted." }
            } catch {
                guard let self else { return }
                let message = (error as? ServerUpdater.Failure)?.message ?? "Server update failed."
                var stage = ServerUpdateStage.downloading, target = mismatch.client
                if case .running(let s, _, let t)? = states[environmentId] { stage = s; target = t }
                states[environmentId] = .failed(stage: stage, fromVersion: from, targetVersion: target, message: message)
                if quiet { quietFailures[environmentId] = message } else { toast(ToastView(title: failureTitle, message: message, kind: .error)) }
            }
            self?.tasks[environmentId] = nil
            self?.updateIds[environmentId] = nil
            self?.changed()
        }
    }

    private func toast(_ view: ToastView) { _ = toasts()?.show(view) }

    // MARK: Hosts too old to connect

    /// A saved host on an older orchestration protocol: "Client not supported". Its descriptor tells whether
    /// this client can update it (compatibility.ts `serverUpdateRequired`).
    private func readOutdatedHosts() {
        for id in environments.environmentIds {
            guard environments.state(id)?.status == .unsupported else {
                if outdated.removeValue(forKey: id) != nil { changed() }
                continue
            }
            guard outdated[id] == nil, !outdatedReads.contains(id), let shell = environments.session(id) else { continue }
            outdatedReads.insert(id)
            let http = shell.http
            Task { [weak self] in
                let d = try? await http.descriptor()
                guard let self else { return }
                outdatedReads.remove(id)
                if let d, environments.state(id)?.status == .unsupported { outdated[id] = d; changed() }
            }
        }
    }

    /// The host needs an update before this client can connect, and this client can run it.
    func outdatedHost(_ environmentId: String) -> EnvironmentDescriptor? {
        outdated[environmentId].flatMap { Pairing.serverUpdateRequired($0) ? $0 : nil }
    }

    /// `OutdatedServerUpdateAction`: the update over a bare socket, then the normal connection again.
    // ponytail: direct routes only; a T3 Connect-only host shows no button until relay sockets can skip the protocol check
    func updateOutdated(_ environmentId: String, serverLabel: String) {
        guard tasks[environmentId] == nil, let d = outdatedHost(environmentId), let shell = environments.session(environmentId),
              !shell.token.isEmpty else { return }
        let http = shell.http, token = shell.token, from = d.serverVersion
        // This host can't connect at all, so it moves even when its own track has nothing newer.
        let newest = UpdateEverythingLogic.newestTarget(for: from, published: published)
        let target = ServerVersionSkewLogic.serverIsBehind(from, client: newest) ? newest : ServerVersionSkewLogic.clientVersion
        let identity = ClientIdentity(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
        states[environmentId] = .running(stage: .downloading, fromVersion: from, targetVersion: target)
        changed()
        tasks[environmentId] = Task { [weak self] in
            do {
                let version = try await ServerUpdater.runOutdated(
                    connect: { try await ServerUpdater.bareConnection(http: http, identity: identity, token: token) },
                    descriptor: { try await http.descriptor() },
                    environmentId: environmentId, label: d.label, targetVersion: target,
                    capabilities: ServerUpdateCapabilities(d.capabilities)) { stage, t in
                    await MainActor.run {
                        self?.states[environmentId] = .running(stage: stage, fromVersion: from, targetVersion: t)
                        self?.changed()
                    }
                }
                guard let self else { return }
                states[environmentId] = .idle
                outdated[environmentId] = nil
                environments.reconnect(environmentId)
                toast(ToastView(title: ServerUpdateCopy.successTitle(serverLabel: serverLabel),
                                message: ServerUpdateCopy.successDescription(nil, targetVersion: version), kind: .success))
            } catch is CancellationError {
                self?.states[environmentId] = .idle
            } catch {
                guard let self else { return }
                let message = (error as? ServerUpdater.Failure)?.message ?? "Server update failed."
                var stage = ServerUpdateStage.downloading
                if case .running(let s, _, _)? = states[environmentId] { stage = s }
                states[environmentId] = .failed(stage: stage, fromVersion: from, targetVersion: target, message: message)
                toast(ToastView(title: ServerUpdateCopy.failureTitle, message: message, kind: .error))
            }
            self?.tasks[environmentId] = nil
            self?.changed()
        }
    }

    // MARK: Dismissals

    /// `buildVersionMismatchDismissalKey`. It names this app's T3 version, so a dismissed notice stays away when T3
    /// publishes another release.
    func dismissalKey(_ environmentId: String) -> String? {
        mismatch(environmentId).map { "\(environmentId):\(ServerVersionSkewLogic.clientVersion):\($0.server)" }
    }

    private static let dismissalsKey = "t3code:version-mismatch-dismissals:v1"

    func isDismissed(_ environmentId: String) -> Bool {
        guard let key = dismissalKey(environmentId) else { return false }
        return UserDefaults.standard.stringArray(forKey: Self.dismissalsKey)?.contains(key) == true
    }

    func isFailureDismissed(_ environmentId: String) -> Bool {
        let s = state(environmentId)
        return s.isFailed && dismissedFailures[environmentId] == s
    }

    /// The notice's X: the failed attempt, and the version pair, stay dismissed.
    func dismiss(_ environmentId: String) {
        let s = state(environmentId)
        if s.isFailed { dismissedFailures[environmentId] = s }
        if let key = dismissalKey(environmentId) {
            var keys = UserDefaults.standard.stringArray(forKey: Self.dismissalsKey) ?? []
            if !keys.contains(key) { keys.append(key); UserDefaults.standard.set(keys, forKey: Self.dismissalsKey) }
        }
        changed()
    }
}
