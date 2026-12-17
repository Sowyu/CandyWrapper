import AppKit
import DesignSystem
import Features
import T3Client
import T3Protocol
import T3Store

/// Continue a thread on another machine (Nightly 6316): whether a thread's environment may move it
/// (`canMoveThreadsAtom`, state/threadHandoff.ts:14-21), the dialog (ThreadHandoffDialog.tsx:45-200), and the banner's
/// Keep it here, Dismiss and Make it a normal thread (ThreadHandoffBanner.tsx:83-256).
@MainActor
final class ThreadHandoffController {
    private let environments: Environments
    private weak var threads: ThreadController?
    private var host: ModalHost?
    /// Failed moves closed here, hidden until the environment clears them (`dismissedThreadHandoffsAtom`).
    private(set) var dismissed: Set<String> = []
    /// Settings > Connections, for "Link one in Settings".
    var openConnections: (() -> Void)?

    init(environments: Environments, threads: ThreadController) {
        self.environments = environments
        self.threads = threads
    }

    /// `canMoveThreadsAtom`: the environment offers linked environments and this session may call `threadHandoff.start`
    /// there (`orchestration:operate`).
    func canMove(_ environmentId: String?) -> Bool {
        guard let environmentId, let config = threads?.composer.config(environmentId) else { return false }
        return PeerLinks.offered(capabilities: config.capabilities, settings: config.settings.raw) && environments.canOperate(environmentId)
    }

    /// `openThreadHandoffDialog` for a scoped thread id. The dialog closes before the move starts; a failure shows as
    /// a toast and the thread's banner.
    // ponytail: every machine draws the server glyph; pass the sidebar's machine kinds when someone misses them
    func present(_ threadId: ThreadId, in window: NSWindow) {
        guard host == nil, let env = threadId.environmentId else { return }
        let dialog = ThreadHandoffDialog()
        let host = ModalHost.present(dialog, in: window)
        host.thread = threadId
        self.host = host
        host.onDismiss = { [weak self, weak host] in if self?.host === host { self?.host = nil } }
        dialog.onClose = { [weak host] in host?.close() }
        dialog.onOpenSettings = { [weak self, weak host] in
            host?.close()
            self?.openConnections?()
        }
        dialog.onMove = { [weak self, weak host] option, projectId in
            host?.close()
            self?.start(threadId, environmentId: env, target: option, projectId: projectId)
        }
        // "Add project and move" (ThreadHandoffDialog.tsx:180-193): the add dialog takes over, then the move starts.
        let source = threads?.project(of: threadId)
        dialog.onCloneAndMove = { [weak self, weak host] option in
            host?.close()
            guard let source else { return }
            self?.threads?.addToMachine.openForHandoff(source, targetEnvironmentId: option.environmentId) { [weak self] projectId in
                self?.start(threadId, environmentId: env, target: option, projectId: projectId)
            }
        }
        dialog.projects = { [weak self] target in self?.threads?.handoffProjects(source: source, target: target) ?? ([], nil, false) }
        Task { [weak dialog, environments] in
            do {
                let reply = try await environments.request(env, ThreadHandoffRPC.options, ThreadHandoffRPC.optionsInput(threadId: threadId.localId))
                dialog?.show(options: ThreadHandoffOption.list(reply))
            } catch {
                dialog?.show(error: Self.message(error) ?? "Could not ask the linked machines.")
            }
        }
    }

    private func start(_ threadId: ThreadId, environmentId: String, target: ThreadHandoffOption, projectId: ProjectId?) {
        Task { [weak self, environments] in
            do {
                _ = try await environments.request(environmentId, ThreadHandoffRPC.start, ThreadHandoffRPC.startInput(
                    threadId: threadId.localId, environmentId: target.environmentId, projectId: projectId))
            } catch {
                self?.toast("Could not move the thread to \(target.label)", error)
            }
        }
    }

    /// "Keep it here" on a waiting move, or with `handoffId` the failed move's Dismiss, which hides it here at once and
    /// clears it on the environment for every client.
    func cancel(_ threadId: ThreadId, handoffId: String? = nil) {
        guard let env = threadId.environmentId else { return }
        if let handoffId { dismissed.insert(handoffId) }
        Task { [weak self, environments] in
            do {
                _ = try await environments.request(env, ThreadHandoffRPC.cancel, ThreadHandoffRPC.cancelInput(threadId: threadId.localId, handoffId: handoffId))
            } catch {
                if handoffId == nil { self?.toast("Could not cancel the move", error) }
            }
        }
    }

    /// "Make it a normal thread" on a thread moved here over a limited link.
    func adopt(_ threadId: ThreadId) {
        guard let env = threadId.environmentId else { return }
        Task { [weak self, environments] in
            do {
                _ = try await environments.request(env, ThreadHandoffRPC.adopt, ThreadHandoffRPC.adoptInput(threadId: threadId.localId))
            } catch {
                self?.toast("Could not make it a normal thread", error)
            }
        }
    }

    private func toast(_ title: String, _ error: Error) {
        _ = threads?.panel.toasts.show(ToastView(title: title, message: Self.message(error), kind: .error))
    }

    private static func message(_ error: Error) -> String? {
        let text = ((error as? RPCClientError)?.typedError?.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
