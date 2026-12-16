import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// The new-thread checkout handoff (6316 `usePullRequestHandoffs`, components/pullRequest/usePullRequestActions.ts:460-667,
/// and its copy in PullRequestDetailPanel.tsx:1192-1340): Check out, and Fix or Resolve with no composer beside the pull
/// request, open a draft in its project, run `git.preparePullRequestThread` for that draft, then put the task in it.
/// Ask and Explain open a draft without a checkout (`startAsk`). One handoff runs at a time, since they all check out
/// the same pull request.
@MainActor
final class PullRequestCheckoutHandoffs {
    private let environments: Environments
    private weak var sidebar: SidebarContentView?
    private let composer: () -> ComposerController?
    private let toasts: () -> ToastViewport
    /// Opens the draft for a project and shows the thread view.
    var openDraft: ((ProjectShell) -> Void)?
    /// The running handoff's kind (`handoff`), which disables the other buttons.
    private(set) var running: String? { didSet { if running != oldValue { observers.forEach { $0.run() } } } }
    private struct Observer { weak var owner: AnyObject?; let run: () -> Void }
    private var observers: [Observer] = []
    /// Runs on every start and end of a handoff, for each surface that shows its buttons. A workflow run makes a
    /// surface per item it opens, so the ones whose owner is gone leave here.
    func observe(_ owner: AnyObject, _ run: @escaping () -> Void) {
        observers.removeAll { $0.owner == nil || $0.owner === owner }
        observers.append(Observer(owner: owner, run: run))
    }

    init(environments: Environments, sidebar: SidebarContentView?, composer: @escaping () -> ComposerController?, toasts: @escaping () -> ToastViewport) {
        self.environments = environments
        self.sidebar = sidebar
        self.composer = composer
        self.toasts = toasts
    }

    /// What a handoff needs from the pull request (`PullRequestHandoffDetail`).
    struct Target {
        var environmentId: String
        var projectId: String
        var workspaceRoot: String
        var url: String
        var term: String
        init(environmentId: String, detail: PullRequestDetail) {
            self.environmentId = environmentId
            projectId = detail.projectId
            workspaceRoot = detail.workspaceRoot
            url = detail.url
            term = ChangeRequestTerminology.of(kind: detail.provider).singular
        }
    }

    /// The draft `openDraft` opened for the target's project, or nil when the project isn't listed here.
    private func openThread(_ target: Target) -> DraftSession? {
        let id = ProjectId(EnvironmentScope.key(target.environmentId, target.projectId))
        guard let project = sidebar?.snapshot?.projects.first(where: { $0.id == id }), let openDraft else { return nil }
        openDraft(project)
        guard let draft = composer()?.currentDraft, draft.projectId == id.rawValue else { return nil }
        return draft
    }

    /// `startAsk` (usePullRequestActions.ts:497-537): the question goes into a new thread's composer, no checkout.
    func startAsk(_ kind: String, _ target: Target, task: PullRequestHandoff.Task) {
        guard running == nil else { return }
        running = kind
        defer { running = nil }
        guard let draft = openThread(target), composer()?.appendHandoff(task, draftId: draft.draftId) == true else {
            toasts().show(ToastView(title: PullRequestCheckoutHandoff.askOpenFailed.title, message: PullRequestCheckoutHandoff.askOpenFailed.message, kind: .error))
            return
        }
        let copy = PullRequestCheckoutHandoff.asked(target.term, emptyPrompt: task.prompt.isEmpty)
        toasts().show(ToastView(title: copy.title, message: copy.message, kind: .success))
    }

    /// `startHandoff` (usePullRequestActions.ts:539-664). `task` nil is the page's Check out.
    func startHandoff(_ kind: String, _ target: Target, task: PullRequestHandoff.Task?, worktree: Bool = true) {
        guard running == nil else { return }
        running = kind
        let toasts = toasts()
        // Dismissing the loading toast cancels the handoff before it touches the draft (#46801, 35b6c5fd3c).
        let state = HandoffState()
        let gate = PullRequestCheckoutHandoff.Gate()
        let loading = ToastView(title: PullRequestCheckoutHandoff.preparing(target.term), kind: .loading)
        loading.onDidDismiss = {
            guard !state.settling else { return }
            state.cancelled = true
            // A worktree checkout frees a waiting send at once; a local one keeps moving the project's own checkout,
            // so its draft waits for it even when dismissed (`prepareDraftCheckout`, lines 405-416).
            if worktree { gate.settle(.failed) }
        }
        let loadingId = toasts.show(loading, timeout: 0)
        func finish(_ title: String, _ message: String?, _ kind: ToastQueue.Kind) {
            state.settling = true
            toasts.dismiss(loadingId)
            toasts.show(ToastView(title: title, message: message, kind: kind))
        }
        guard let draft = openThread(target),
              let payload = PullRequestPayloads.preparePullRequestThread(cwd: target.workspaceRoot, reference: target.url, mode: worktree ? "worktree" : "local",
                                                                          threadId: EnvironmentScope.localId(of: draft.threadId)) else {
            running = nil
            finish(PullRequestCheckoutHandoff.openFailed.title, PullRequestCheckoutHandoff.openFailed.message, .error)
            return
        }
        let composer = composer()
        composer?.trackCheckout(draftId: draft.draftId, gate: gate)
        let environments = environments
        Task { [weak self] in
            let result: Result<GitPreparePullRequestThreadResult, Error>
            do {
                let value = try await environments.request(target.environmentId, "git.preparePullRequestThread", payload)
                result = .success(try value.decode(as: GitPreparePullRequestThreadResult.self))
            } catch {
                result = .failure(error)
            }
            // Dismissed: the server checkout ran on, and a retry would have raced it, so the handoff ends only now.
            defer { composer?.endCheckout(draftId: draft.draftId, gate: gate); self?.running = nil }
            guard !state.cancelled else { gate.settle(.failed); return }
            switch result {
            case .failure(let error):
                gate.settle(.failed)
                finish(PullRequestCheckoutHandoff.prepareFailed(target.term), PullRequestCheckoutHandoff.failureDescription(GitController.message(error)), .error)
            case .success(let prepared):
                guard composer?.applyCheckout(draftId: draft.draftId, projectId: draft.projectId, branch: prepared.branch,
                                              worktreePath: prepared.worktreePath) == true else {
                    gate.settle(.moved)
                    state.settling = true
                    toasts.dismiss(loadingId)
                    return
                }
                gate.settle(.ready)
                if let task { _ = composer?.appendHandoff(task, draftId: draft.draftId) }
                if prepared.isOnPullRequestHead {
                    let copy = PullRequestCheckoutHandoff.done(target.term, local: !worktree, withTask: task != nil)
                    finish(copy.title, copy.message, .success)
                } else {
                    let copy = PullRequestCheckoutHandoff.offHead(target.term)
                    finish(copy.title, copy.message, .warning)
                }
            }
        }
    }
}

/// One handoff's flags, shared by its toast and its request.
@MainActor
private final class HandoffState {
    /// The loading toast was dismissed by hand.
    var cancelled = false
    /// The handoff is replacing its own toast, which is no dismissal.
    var settling = false
}
