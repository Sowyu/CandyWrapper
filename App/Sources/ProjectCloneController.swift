import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// Clones in flight on every environment (ProjectCloneToastCoordinator.tsx, ChatView.tsx:2535-2596).
/// The palette that starts a clone closes at once, so progress lives here: one toast per clone,
/// updated in place as git reports stages, then a success toast with "Open project" or a failure
/// toast with Retry. While the user looks at the cloning project, the composer's notice banner
/// shows the same progress and actions and the toast steps aside.
///
/// Each environment with `projectCloneTracking` streams `subscribeProjectClones`: the server sends
/// an empty list and stays quiet until a clone starts, so this costs nothing at idle.
@MainActor
final class ProjectCloneController {
    private let panel: ThreadPanelView
    private let environments: Environments
    private weak var composer: ComposerController?
    private var streams: [String: (session: ShellSession, task: Task<Void, Never>)] = [:]
    private var clones: [String: [ProjectCloneSnapshot]] = [:]
    /// One toast per clone: its id, the snapshot drawn and the phase.
    private var toasts: [String: (id: Int, key: String, phase: ProjectCloneSnapshot.Phase)] = [:]
    /// The clone attempt each toast drew (`startedAt`).
    private var startedAt: [String: String?] = [:]
    /// The banner's clone, by scoped project id.
    private var bannerProject: ProjectId?
    /// Opens a project's draft ("Open project").
    var openProject: ((ProjectId) -> Void)?
    /// Clones whose progress stays out of toasts, by scoped project id: the user is looking at the project, whose
    /// composer shows the same progress (`silenceProjectCloneToasts`, state/projectClones.ts:45-58). Failures still toast.
    private var silenced: Set<String> = []
    /// Ignored files Add to another machine still owes a clone, by scoped project id (`useFileCopies`,
    /// addProjectToMachine.ts:111-134). The composer holds sends while they copy and shows a failed copy until dismissed.
    private var fileCopies: [String: FileCopy] = [:]
    enum FileCopy: Equatable {
        case copying
        case failed(title: String, failures: [String])
    }
    /// `waitForClone` callers, by scoped project id, with whether the clone has been seen yet.
    private typealias Waiter = (seen: Bool, earlierStart: String?, resume: (ProjectCloneSnapshot?) -> Void)
    private var cloneWaiters: [String: [Waiter]] = [:]

    init(panel: ThreadPanelView, environments: Environments, composer: ComposerController) {
        self.panel = panel
        self.environments = environments
        self.composer = composer
        panel.lazyNoticeBanner.configure { [weak self] banner in banner.onAction = { [weak self] index in self?.bannerAction(index) } }
        composer.configObservers.append { [weak self] env in self?.sessionChanged(env) }
    }

    // MARK: Streams

    /// An environment's session or config changed: follow its clone list when the server tracks clones.
    func sessionChanged(_ environmentId: String) {
        let session = environments.session(environmentId)
        let tracked = composer?.config(environmentId)?.capabilities.contains("projectCloneTracking") == true
        if let current = streams[environmentId], current.session === session, tracked { return }
        streams[environmentId]?.task.cancel()
        streams[environmentId] = nil
        guard let session, tracked else {
            if clones[environmentId] != nil { apply([], environmentId: environmentId) }
            return
        }
        let task = session.supervisor.subscribe("subscribeProjectClones", payload: { .object([:]) }, handler: { [weak self] event in
            guard case .value(let json) = event else { return }
            let list = ProjectCloneSnapshot.list(json)
            await MainActor.run {
                guard let self, self.streams[environmentId]?.session === session else { return }
                self.apply(list, environmentId: environmentId)
            }
        })
        streams[environmentId] = (session, task)
    }

    func environmentRemoved(_ environmentId: String) {
        streams[environmentId]?.task.cancel()
        streams[environmentId] = nil
        apply([], environmentId: environmentId)
    }

    private func apply(_ list: [ProjectCloneSnapshot], environmentId: String) {
        let previous = clones[environmentId] ?? []
        clones[environmentId] = list.isEmpty ? nil : list
        // A finished clone fills a folder whose icon the server reported missing (#22254).
        for clone in list where clone.phase == .done && previous.first(where: { $0.projectId == clone.projectId })?.phase != .done {
            ProjectIconStore.shared.forget(environmentId: environmentId, cwd: clone.destinationPath)
        }
        resolveWaiters(environmentId)
        syncToasts(environmentId)
        syncBanner()
    }

    // MARK: Add to another machine

    func silenceToasts(_ scopedProjectId: String) { silenced.insert(scopedProjectId) }
    /// A clone whose dialog was dismissed before it started toasts like any other (#43412).
    func releaseToasts(_ scopedProjectId: String) { silenced.remove(scopedProjectId) }

    func setFileCopy(_ scopedProjectId: String, _ copy: FileCopy?) {
        fileCopies[scopedProjectId] = copy
        syncBanner()
    }

    /// `waitForClone` (addProjectToMachine.ts:86-109): the clone once it finishes, or nil once the server stops
    /// tracking it. A failed or cancelled clone keeps waiting, since the composer offers Retry.
    /// `earlierStart` is the start time of the project's clone listed before this one began: the server can reuse a
    /// project, and its earlier attempt is not taken for the new one (cb5a818c45).
    func waitForClone(environmentId: String, projectId: String, earlierStart: String? = nil) async -> ProjectCloneSnapshot? {
        await withCheckedContinuation { continuation in
            let key = EnvironmentScope.key(environmentId, projectId)
            cloneWaiters[key, default: []].append((false, earlierStart, { continuation.resume(returning: $0) }))
            resolveWaiters(environmentId)
        }
    }

    /// The start time of each clone the environment lists now, by project id.
    func listedCloneStarts(_ env: String) -> [String: String] {
        Dictionary((clones[env] ?? []).compactMap { c in c.startedAt.map { (c.projectId, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private func resolveWaiters(_ env: String) {
        for (key, waiters) in cloneWaiters where key.hasPrefix(env + ":") {
            let listed = clones[env]?.first { EnvironmentScope.key(env, $0.projectId) == key }
            var kept: [Waiter] = []
            for var waiter in waiters {
                let clone = listed.flatMap { waiter.earlierStart != nil && $0.startedAt == waiter.earlierStart ? nil : $0 }
                if clone != nil { waiter.seen = true }
                if let clone, clone.phase == .done { waiter.resume(clone) }
                else if clone == nil, waiter.seen { waiter.resume(nil) }
                else { kept.append(waiter) }
            }
            cloneWaiters[key] = kept.isEmpty ? nil : kept
        }
    }

    // MARK: Toasts (ProjectCloneToastCoordinator.tsx:98-221)

    private func syncToasts(_ env: String) {
        let list = clones[env] ?? []
        var seen = Set<String>()
        for clone in list {
            let key = EnvironmentScope.key(env, clone.projectId)
            seen.insert(key)
            if composer?.activeDraftProjectId?.rawValue == key {
                // The draft's banner shows it, and once seen there its progress stays out of toasts.
                silenced.insert(key)
                if let t = toasts.removeValue(forKey: key) { panel.toasts.dismiss(t.id) }
                continue
            }
            if toasts[key]?.key == clone.renderKey { continue }
            if silenced.contains(key), clone.phase == .running || clone.phase == .done {
                if let t = toasts.removeValue(forKey: key) { panel.toasts.dismiss(t.id) }
                continue
            }
            show(clone, env: env, scopedKey: key)
        }
        // A clone the server stopped tracking takes its toast, unless it settled into a timed success.
        for (key, t) in toasts where key.hasPrefix(env + ":") && !seen.contains(key) {
            // A Cloned toast can outlive its snapshot, and Open project still needs its entry (8de115dbd4).
            if t.phase == .done, panel.toasts.toast(t.id) != nil { continue }
            if t.phase != .done { panel.toasts.dismiss(t.id) }
            toasts[key] = nil
        }
    }

    private func show(_ clone: ProjectCloneSnapshot, env: String, scopedKey key: String) {
        let name = clone.displayName
        let projectId = clone.projectId
        let (title, message): (String, String) = switch clone.phase {
        case .running: ("Cloning \(name)", clone.progressSummary)
        case .done: ("Cloned \(name)", clone.destinationPath)
        case .cancelled: ("Cancelled cloning \(name)", clone.destinationPath)
        case .failed: ("Failed to clone \(name)", clone.error ?? "The clone failed.")
        }
        // A running toast whose phase holds changes its text in place.
        if let t = toasts[key], t.phase == clone.phase, panel.toasts.update(t.id, title: title, message: message) {
            toasts[key] = (t.id, clone.renderKey, clone.phase)
            return
        }
        // The toast is gone, so the user closed it: it stays closed for this attempt, except that a failure
        // after closed progress still shows (5258 ProjectCloneToastCoordinator.tsx:103-151, 6972026121 #40951).
        if let t = toasts[key], startedAt[key] == clone.startedAt, panel.toasts.toast(t.id) == nil,
           t.phase != .running || clone.phase != .failed {
            toasts[key] = (t.id, clone.renderKey, t.phase)
            return
        }
        if let t = toasts[key] { panel.toasts.dismiss(t.id) }
        let toast: ToastView
        var timeout: TimeInterval = 0
        switch clone.phase {
        case .running:
            toast = ToastView(title: title, message: message, kind: .loading, actionTitle: "Cancel",
                              action: { [weak self] in self?.run("Failed to cancel clone", env, "projectClone.cancel", projectId) })
        case .done:
            timeout = 8
            toast = ToastView(title: title, message: message, kind: .success, actionTitle: "Open project", action: { [weak self] in
                guard let self else { return }
                self.silenced.insert(key)
                if let t = self.toasts.removeValue(forKey: key) { self.panel.toasts.dismiss(t.id) }
                self.openProject?(ProjectId(key))
            })
        case .failed, .cancelled:
            // ponytail: one action per toast, so "Remove project" lives on the composer banner only; add a
            // secondary toast action if people miss it there
            toast = ToastView(title: title, message: message, kind: clone.phase == .cancelled ? .info : .error, actionTitle: "Retry",
                              action: { [weak self] in
                                  // A retry from the toast shows its progress and result there again (450925de8a).
                                  self?.silenced.remove(key)
                                  self?.run("Failed to retry clone", env, "projectClone.retry", projectId)
                              })
        }
        let id = panel.toasts.show(toast, timeout: timeout)
        toasts[key] = (id, clone.renderKey, clone.phase)
        startedAt[key] = clone.startedAt
    }

    /// Cancel and Retry report a request that never reached the server (`runCloneAction`).
    private func run(_ failure: String, _ env: String, _ method: String, _ projectId: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.environments.request(env, method, .object(["projectId": .string(projectId)]))
            } catch {
                self.panel.toasts.show(ToastView(title: failure, message: PaletteAddProjectFlow.message(error), kind: .error))
            }
        }
    }

    // MARK: Composer banner (ChatView.tsx:2535-2596)

    /// The open thread or draft changed: the banner follows its project.
    func syncBanner() {
        let project = composer?.activeProjectId
        let clone = project.flatMap { id -> ProjectCloneSnapshot? in
            guard let env = id.environmentId else { return nil }
            return clones[env]?.first { $0.projectId == id.localId.rawValue }
        }
        let copy = project.flatMap { fileCopies[$0.rawValue] }
        composer?.projectCloneSendBlock = ComposerLogic.projectCloneSendBlockReason(running: clone.map { $0.phase == .running }, done: clone?.phase == .done,
                                                                                    copyingFiles: copy == .copying)
        // A failed copy comes before the clone (ChatView.tsx:1348-1357).
        if let project, case .failed(let title, let failures)? = copy {
            bannerProject = project
            panel.noticeBanner.apply(.init(variant: .error, icon: .download, title: title, description: failures.joined(separator: "\n"),
                                           dismissible: true, compact: true))
            panel.showsNoticeBanner = true
            if let env = project.environmentId { syncToasts(env) }
            return
        }
        guard let clone, let project, clone.phase != .done else {
            bannerProject = nil
            panel.showsNoticeBanner = false
            // Leaving a cloning draft brings its toast back.
            if let env = project?.environmentId { syncToasts(env) }
            return
        }
        bannerProject = project
        let name = clone.displayName
        let content: ComposerNoticeBannerView.Content = clone.phase == .running
            ? .init(variant: .neutral, icon: .download, title: "Cloning \(name)", description: clone.progressSummary, actions: ["Cancel"], compact: true, priority: .activity)
            : .init(variant: clone.phase == .cancelled ? .warning : .error, icon: .download,
                    title: clone.phase == .cancelled ? "Cancelled cloning \(name)" : "Failed to clone \(name)",
                    description: clone.phase == .cancelled ? "Retry to bring in the repository." : clone.error,
                    actions: ["Remove project", "Retry"], compact: true)
        panel.noticeBanner.apply(content)
        panel.showsNoticeBanner = true
        if let env = project.environmentId { syncToasts(env) }
    }

    private func bannerAction(_ index: Int?) {
        if let project = bannerProject, case .failed? = fileCopies[project.rawValue] {
            if index == nil { setFileCopy(project.rawValue, nil) }
            return
        }
        guard let project = bannerProject, let env = project.environmentId, let index,
              let clone = clones[env]?.first(where: { $0.projectId == project.localId.rawValue }) else { return }
        let local = project.localId.rawValue
        if clone.phase == .running {
            run("Failed to cancel clone", env, "projectClone.cancel", local)
        } else if index == 0 {
            removeProject(env, local)
        } else {
            run("Failed to retry clone", env, "projectClone.retry", local)
        }
    }

    /// `useRemoveClonedProject`: `project.delete` without force (a project that gained threads stays).
    private func removeProject(_ env: String, _ projectId: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.environments.request(env, "projects.mutate", .object([
                    "type": .string("project.delete"), "commandId": .string(ThreadCommands.newCommandId()), "projectId": .string(projectId),
                ]))
            } catch {
                self.panel.toasts.show(ToastView(title: "Failed to remove project", message: PaletteAddProjectFlow.message(error), kind: .error))
            }
        }
    }
}
