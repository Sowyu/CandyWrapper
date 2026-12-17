import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// "Add to another machine" from the composer's Run on menu (T3 #22180 and #22254): clones the draft's project
/// onto another connected machine, copies the ignored files the user ticked, and takes the user there.
/// The client relays the files because the two servers never talk to each other (addProjectToMachine.ts:136-141).
/// Nothing here runs until the user opens the dialog, and nothing polls while it is closed.
@MainActor
final class AddProjectToMachineController {
    private let panel: ThreadPanelView
    private weak var sidebar: SidebarContentView?
    private let environments: Environments
    private let composer: ComposerController
    private let clones: ProjectCloneController
    /// Opens a new thread in a project, when no draft on the source project is open to move.
    var openProject: ((ProjectShell) -> Void)?
    private var modal: ModalHost?

    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, composer: ComposerController, clones: ProjectCloneController) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        self.composer = composer
        self.clones = clones
        composer.addProjectTargets = { [weak self] project, projectEnvironmentIds in
            self?.targets(project, projectEnvironmentIds: projectEnvironmentIds) ?? []
        }
        composer.configObservers.append { [weak composer] _ in composer?.addTargetsMayHaveChanged() }
        panel.contextStrip.runOn.onAddToMachine = { [weak self] targetId in self?.open(targetEnvironmentId: targetId) }
    }

    private var sidebarEnvironments: SidebarEnvironments { sidebar?.state.environments ?? SidebarEnvironments() }

    /// `useAddProjectTargets` over every registered environment.
    func targets(_ project: ProjectShell, projectEnvironmentIds: [String]) -> [AddProjectToMachine.Target] {
        let envs = sidebarEnvironments
        let candidates = environments.environmentIds.map { env in
            AddProjectToMachine.Candidate(
                target: .init(environmentId: env, label: environments.label(env) ?? env, machine: envs.machine(env)),
                connected: environments.state(env)?.status == .connected,
                // ponytail: a session not read yet counts as granted, as `canOperate` does; block until it reads if
                // scoped pairings show the entry where T3 hides it
                canClone: environments.authSession(env).map { $0.grants(AuthScopes.sourceControlWrite) } ?? true,
                tracksClones: composer.config(env)?.capabilities.contains("projectCloneTracking") == true)
        }
        return AddProjectToMachine.targets(remoteUrl: AddProjectToMachine.remoteUrl(project), sourceEnvironmentId: project.id.environmentId,
                                           projectEnvironmentIds: projectEnvironmentIds, candidates: candidates)
    }

    /// `openAddProjectToMachine` for the open draft's project.
    func open(targetEnvironmentId: String?) {
        guard modal == nil, let draft = composer.currentDraft,
              let project = sidebar?.snapshot?.projects.first(where: { $0.id.rawValue == draft.projectId }) else { return }
        present(project, targets: panel.contextStrip.runOn.addTargets, initialTargetId: targetEnvironmentId, onReady: nil)
    }

    /// The machines `project` can be added to, given every machine it is on already (`useLogicalProjectEnvironments`:
    /// the projects from the same repository).
    func targets(for project: ProjectShell) -> [AddProjectToMachine.Target] {
        let key = project.repositoryIdentity?.canonicalKey
        let on = (sidebar?.snapshot?.projects ?? []).filter { $0.id == project.id || (key != nil && $0.repositoryIdentity?.canonicalKey == key) }
        return targets(project, projectEnvironmentIds: on.compactMap(\.id.environmentId))
    }

    /// `openAddProjectToMachine` with `onReady` (AddProjectToMachineDialog.tsx:113-114, 258-263 at 6316): the dialog
    /// offers only `targetEnvironmentId`, waits for the clone, and hands its server project id to `onReady` instead
    /// of opening it. A moving thread uses it for "Add project and move".
    func openForHandoff(_ project: ProjectShell, targetEnvironmentId: String, onReady: @escaping @MainActor (ProjectId) -> Void) {
        guard modal == nil else { return }
        let targets = targets(for: project).filter { $0.environmentId == targetEnvironmentId }
        present(project, targets: targets, initialTargetId: targetEnvironmentId, onReady: onReady)
    }

    private func present(_ project: ProjectShell, targets: [AddProjectToMachine.Target], initialTargetId targetEnvironmentId: String?,
                         onReady: (@MainActor (ProjectId) -> Void)?) {
        guard let window = panel.window, let sourceEnv = project.id.environmentId, let remote = AddProjectToMachine.remoteUrl(project),
              !targets.isEmpty else { return }
        let source = AddProjectToMachineDialog.Source(
            label: environments.label(sourceEnv) ?? "This machine", machine: sidebarEnvironments.machine(sourceEnv),
            workspaceRoot: project.workspaceRoot, displayName: project.repositoryIdentity?.displayName ?? project.title, remoteUrl: remote)
        let canList = composer.config(sourceEnv)?.capabilities.contains("ignoredFileListing") == true
        let environments = environments
        let canSearch = composer.config(sourceEnv)?.capabilities.contains("ignoredFileSearch") == true
        let list: @MainActor (String?) async throws -> (files: [AddProjectToMachine.IgnoredFile], truncated: Bool) = { query in
            do {
                let reply = try await environments.request(sourceEnv, "projects.listIgnoredFiles",
                                                           AddProjectToMachine.listIgnoredFilesPayload(cwd: project.workspaceRoot, query: query))
                return AddProjectToMachine.ignoredFiles(reply)
            } catch {
                throw AddProjectToMachineDialog.Failure(PaletteAddProjectFlow.message(error))
            }
        }
        // `useRequest.getState().request === request` (#43412): a clone whose dialog was dismissed before it started
        // neither opens nor stays silent.
        @MainActor final class Attempt: Sendable { var dismissed = false }
        let attempt = Attempt()
        let host = AddProjectToMachineDialog.present(
            in: window, source: source, targets: targets, initialTargetId: targetEnvironmentId,
            defaultDestination: { [weak self] target in
                AddProjectToMachine.defaultDestination(
                    baseDirectory: self?.composer.config(target.environmentId)?.settings.raw["addProjectBaseDirectory"]?.stringValue, remoteUrl: remote)
            },
            listFiles: canList ? list : nil,
            searchesFiles: canSearch,
            submit: { [weak self] submission in
                guard let self else { return }
                let (projectId, earlierStart) = try await self.add(project, submission: submission)
                if attempt.dismissed {
                    self.clones.releaseToasts(EnvironmentScope.key(submission.target.environmentId, projectId))
                    return
                }
                if let onReady {
                    // `waitUntilReady`: the move needs the clone on disk (addProjectToMachine.ts:140).
                    guard await self.clones.waitForClone(environmentId: submission.target.environmentId, projectId: projectId,
                                                         earlierStart: earlierStart) != nil else {
                        throw AddProjectToMachineDialog.Failure("Could not start the clone.")
                    }
                    onReady(ProjectId(projectId))
                    return
                }
                // The dialog closes as this returns, then the user lands on the new machine (AddProjectToMachineDialog.tsx:184-185).
                let id = ProjectId(EnvironmentScope.key(submission.target.environmentId, projectId))
                Task { [weak self] in await self?.openWhenLoaded(id, source: project.id) }
            })
        let previous = host.onDismiss
        host.onDismiss = { [weak self] in attempt.dismissed = true; previous?(); self?.modal = nil }
        modal = host
    }

    /// `addProjectToMachine` (addProjectToMachine.ts:142-227): reads the files first, so the copy reflects them as they
    /// were when the user asked, starts the clone, and copies once it finishes. Returns once the clone starts, with
    /// the new project's id.
    private func add(_ project: ProjectShell, submission: AddProjectToMachineDialog.Submission) async throws -> (String, String?) {
        guard let sourceEnv = project.id.environmentId else { throw AddProjectToMachineDialog.Failure("An error occurred.") }
        let environments = environments
        // ponytail: one read after another, where T3 reads them all at once; overlap them if many files make it slow
        var reads: [(String, Result<String, AddProjectToMachineDialog.Failure>)] = []
        for path in submission.files {
            do {
                let reply = try await environments.request(sourceEnv, "projects.readFile",
                                                           AddProjectToMachine.readFilePayload(cwd: project.workspaceRoot, relativePath: path))
                reads.append((path, reply["truncated"]?.boolValue == true ? .failure(.init("Too large to copy."))
                    : .success(AddProjectToMachine.withDecodedBom(reply["contents"]?.stringValue ?? "", byteLength: reply["byteLength"]))))
            } catch {
                reads.append((path, .failure(.init(PaletteAddProjectFlow.message(error)))))
            }
        }

        let targetEnv = submission.target.environmentId
        let requestedId = UUID().uuidString.lowercased()
        let requestedKey = EnvironmentScope.key(targetEnv, requestedId)
        // Marked before the start request, since the clone list can arrive before its reply.
        clones.silenceToasts(requestedKey)
        if !reads.isEmpty { clones.setFileCopy(requestedKey, .copying) }
        // A reused project's earlier clone can still be listed when the start reply arrives (cb5a818c45).
        let earlierStarts = clones.listedCloneStarts(targetEnv)
        let started: JSONValue
        do {
            started = try await environments.request(targetEnv, "projectClone.start", AddProjectToMachine.cloneStartPayload(
                projectId: requestedId, title: project.title, createdAt: T3Timestamp(Date()).raw,
                remoteUrl: submission.remoteUrl, destinationPath: submission.destinationPath))
        } catch {
            clones.setFileCopy(requestedKey, nil)
            throw AddProjectToMachineDialog.Failure(PaletteAddProjectFlow.message(error))
        }
        // The server clones for the existing project when one already owns the empty destination.
        let projectId = started["projectId"]?.stringValue ?? requestedId
        let earlierStart = earlierStarts[projectId]
        let scoped = EnvironmentScope.key(targetEnv, projectId)
        if projectId != requestedId {
            clones.setFileCopy(requestedKey, nil)
            clones.silenceToasts(scoped)
            if !reads.isEmpty { clones.setFileCopy(scoped, .copying) }
        }
        guard !reads.isEmpty else { return (projectId, earlierStart) }
        let cwd = started["cwd"]?.stringValue ?? submission.destinationPath
        let subdirectory = AddProjectToMachine.projectSubdirectory(repositoryRoot: project.repositoryIdentity?.rootPath, workspaceRoot: project.workspaceRoot)
        let label = submission.target.label
        Task { [weak self] in
            guard let self else { return }
            guard await self.clones.waitForClone(environmentId: targetEnv, projectId: projectId, earlierStart: earlierStart) != nil else {
                self.clones.setFileCopy(scoped, nil)
                return
            }
            var failed: [String] = []
            for (path, read) in reads {
                switch read {
                case .failure(let failure):
                    failed.append("\(path): \(failure.message)")
                case .success(let contents):
                    do {
                        _ = try await environments.request(targetEnv, "projects.writeFile", AddProjectToMachine.writeFilePayload(
                            cwd: cwd, subdirectory: subdirectory, relativePath: path, contents: contents))
                    } catch {
                        failed.append("\(path): \(PaletteAddProjectFlow.message(error))")
                    }
                }
            }
            self.clones.setFileCopy(scoped, failed.isEmpty ? nil : .failed(title: AddProjectToMachine.copyFailureTitle(count: failed.count, machine: label),
                                                                        failures: failed))
        }
        return (projectId, earlierStart)
    }

    /// `openClonedProject` (AddProjectToMachineDialog.tsx:137-159): a draft open on the source project moves over,
    /// else a new thread opens in the clone. CandyWrapper needs the project in its shell first.
    private func openWhenLoaded(_ id: ProjectId, source: ProjectId) async {
        // ponytail: polls the shell for up to 3 seconds after the clone starts, as the palette's clone does; wait on
        // the shell's own update if that ever feels slow
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let project = sidebar?.snapshot?.projects.first(where: { $0.id == id }) {
                if !composer.moveOpenDraft(from: source, to: project) { openProject?(project) }
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
