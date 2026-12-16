import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// What a pull request does with no thread beside it: on the Pull requests and Issues pages, and over a workflow run.
extension PullRequestDetailBinding {
    /// The tasks open a new thread, Fix and Resolve on a checkout (6316 PullRequestDetailPanel.tsx:1360-1440,
    /// 1520-1590). The linked threads count opens the palette on the pull request's link
    /// (PullRequestThreadLinks.tsx:163-171), and "Link to thread" opens the thread picker (:186-200).
    /// Set `checkouts` first or later; every built view follows it.
    func standAlone(snapshot: @escaping () -> ShellSnapshot?, onSearchThreads: @escaping (String) -> Void) {
        surface.configure { [weak self] view in
            view.onShowLinkedThreads = { [weak self] in if let url = self?.detail?.url { onSearchThreads(url) } }
            view.onLinkThread = { [weak self] in self?.openThreadPicker(snapshot()) }
            view.handoffAttaches = false
            view.handoffRunning = self?.checkouts?.running
            view.onHandoff = { [weak self] kind in
                guard let self, let checkouts = self.checkouts, let env = self.environmentId, let d = self.detail else { return }
                let target = PullRequestCheckoutHandoffs.Target(environmentId: env, detail: d)
                switch kind {
                case "ask": checkouts.startAsk(kind, target, task: PullRequestHandoff.ask(d))
                case "explain": checkouts.startAsk(kind, target, task: PullRequestHandoff.explain(d))
                case "findings": checkouts.startHandoff(kind, target, task: PullRequestHandoff.fixFindings(d, checks: d.checks, inThisThread: false))
                default: checkouts.startHandoff("conflicts", target, task: PullRequestHandoff.resolveConflicts(d, inThisThread: false))
                }
            }
        }
    }

    /// `ThreadLinkPicker` in a dialog: the environment's unarchived threads, newest first, those already linked
    /// disabled. A pick links the pull request and closes it; a failure toasts (PullRequestThreadLinks.tsx:95-131).
    private func openThreadPicker(_ snapshot: ShellSnapshot?) {
        guard pickerHost == nil, let env = environmentId, let d = detail, let parsed = ChangeRequestURL.parse(d.url),
              let window = surface.loaded?.window, let snapshot else { return }
        let key = ThreadPullRequestKey(host: parsed.host, repository: parsed.repository, number: parsed.number).normalized
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        // ponytail: lists threads the shell holds; T3 also mounts older settled title matches (useThreadSearch), add when asked
        let threads = snapshot.threads.filter { $0.id.environmentId == env && $0.archivedAt == nil }
            .sorted { ($0.updatedAt.epochMs ?? 0) > ($1.updatedAt.epochMs ?? 0) }
        let term = ChangeRequestTerminology.of(kind: d.provider).singular
        let picker = ThreadLinkPicker(title: "Link \(term) to a thread")
        picker.candidates = threads.map { t in
            .init(id: t.id.localId.rawValue, title: t.title, project: projects[t.projectId],
                  linked: (t.pullRequests ?? []).contains { ThreadPullRequestKey(host: $0.host, repository: $0.repository, number: $0.number).normalized == key })
        }
        let host = ModalHost.present(picker.dialog, in: window)
        pickerHost = host
        host.onDismiss = { [weak self] in self?.pickerHost = nil }
        picker.onSelect = { [weak self, weak picker] localId in
            guard let self, let picker, let thread = threads.first(where: { $0.id.localId.rawValue == localId }) else { return }
            picker.pending = true
            Task { [weak self] in
                do {
                    _ = try await self?.environments.dispatch(thread.id, PullRequestPayloads.link(threadId: localId, key: key, url: d.url))
                    host.close()
                    self?.readLinkedThreads()
                } catch {
                    picker.pending = false
                    self?.toast("Could not link the \(term)", (error as? RPCClientError)?.description ?? "\(error)", .error)
                }
            }
        }
        DispatchQueue.main.async { window.makeFirstResponder(picker.input) }
    }
}
