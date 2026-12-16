import DesignSystem
import T3Protocol

/// `useThreadHandoffBannerItem` (ThreadHandoffBanner.tsx:83-256 at 6316): the composer notice for a thread's move to a
/// linked machine, waiting (Keep it here), under way, moved (Open on X) or failed (Try again, dismissible), and for a
/// thread moved here over a limited link (Make it a normal thread).
public enum ThreadHandoffBanner {
    public enum Action: Equatable, Sendable {
        case keepHere, openThere, tryAgain, adopt
        /// The failed move's X: hide it here and clear it on the environment.
        case dismiss
    }

    public struct Item: Equatable {
        /// `thread-handoff:<thread>:<handoff>:<state>`, or `…:adopt`.
        public var id: String
        public var content: ComposerNoticeBannerView.Content
        /// The buttons, in the content's `actions` order.
        public var actions: [Action]
    }

    /// `threadId` is the thread's own id on its environment; `moved` is `isMovedThreadId` of it. `dismissed` holds the
    /// failed moves dismissed here.
    public static func item(threadId: String, handoff: ThreadHandoff?, linkOrigin: ThreadLinkOrigin?, canMove: Bool,
                            canAdopt: Bool, dismissed: Set<String> = []) -> Item? {
        guard let handoff else {
            guard isMovedThreadId(threadId), let origin = linkOrigin, origin.isFenced else { return nil }
            return Item(id: "thread-handoff:\(threadId):adopt",
                        content: .init(variant: .neutral, icon: .monitorUp, title: "This thread was moved here over a limited link",
                                       description: "Its agent can change only what \(origin.label) started here and cannot use this machine's links, until you make it a normal thread.",
                                       actions: canAdopt ? ["Make it a normal thread"] : []),
                        actions: canAdopt ? [.adopt] : [])
        }
        let id = "thread-handoff:\(threadId):\(handoff.handoffId):\(handoff.state.rawValue)"
        let machine = handoff.label
        switch handoff.state {
        case .pending:
            // T3 disables Keep it here for a session that may not move threads; here the button is left out.
            return Item(id: id, content: .init(variant: .neutral, icon: .monitorUp, title: "Moving to \(machine) when this turn ends",
                                               description: "Sending a message keeps it here instead.", actions: canMove ? ["Keep it here"] : []),
                        actions: canMove ? [.keepHere] : [])
        case .departing:
            return Item(id: id, content: .init(variant: .neutral, icon: .monitorUp, title: "Moving to \(machine)…"), actions: [])
        case .departed:
            return Item(id: id, content: .init(variant: .neutral, icon: .monitorUp, title: "This thread continues on \(machine)",
                                               description: "This copy is read-only.", actions: ["Open on \(machine)"],
                                               actionIcons: [.arrowUpRight]),
                        actions: [.openThere])
        case .failed:
            if dismissed.contains(handoff.handoffId) { return nil }
            return Item(id: id, content: .init(variant: .error, icon: .triangleAlert, title: "Could not move to \(machine)",
                                               description: handoff.lastError, actions: canMove ? ["Try again"] : [],
                                               dismissLabel: "Dismiss", dismissible: true),
                        actions: canMove ? [.tryAgain] : [])
        default:
            return nil
        }
    }
}
