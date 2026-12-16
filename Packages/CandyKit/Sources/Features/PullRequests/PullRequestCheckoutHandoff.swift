import Foundation

/// The new-thread checkout handoff (6316 `usePullRequestHandoffs`, components/pullRequest/usePullRequestActions.ts:400-667,
/// and PullRequestDetailPanel.tsx:1192-1340): open a draft in the pull request's project, check the pull request out for
/// it, then put the task in its composer. A send from the draft waits for the checkout (`trackPendingDraftCheckout`,
/// lib/draftWorkspaceDefaults.ts:41-66). This holds the parts without AppKit or the network.
public enum PullRequestCheckoutHandoff {
    /// How a checkout a send waited on ended (`CheckoutOutcome`).
    public enum Outcome: Equatable, Sendable {
        /// The draft now has the checkout's branch and workspace.
        case ready
        /// The checkout failed or the loading toast was dismissed: the prompt stays unsent (#43855, 236202ad5f).
        case failed
        /// The draft left the project meanwhile (`isInProject`).
        case moved
    }

    /// What a send waiting on a checkout does next (`onSendWithRouting`, useComposerSend.ts:2025-2034, and
    /// `waitBeforeSend`, 1992-2014): it goes only after a ready checkout, on the same draft, with the text it had.
    public enum AfterWait: Equatable, Sendable { case send, keep, reportChanged }
    public static func afterWait(_ outcome: Outcome, sameDraft: Bool, sameText: Bool) -> AfterWait {
        switch outcome {
        case .failed: return .keep
        case .moved: return sameDraft ? .reportChanged : .keep
        case .ready: return !sameDraft ? .keep : sameText ? .send : .reportChanged
        }
    }
    public static let changedBeforeSend = "Draft changed while preparing this message. Review it and send again."

    /// Settles once; every send waiting on it resumes with the outcome.
    @MainActor public final class Gate {
        public private(set) var outcome: Outcome?
        private var waiters: [CheckedContinuation<Outcome, Never>] = []
        public init() {}
        public func wait() async -> Outcome {
            if let outcome { return outcome }
            return await withCheckedContinuation { waiters.append($0) }
        }
        public func settle(_ outcome: Outcome) {
            guard self.outcome == nil else { return }
            self.outcome = outcome
            let resumed = waiters
            waiters = []
            for waiter in resumed { waiter.resume(returning: outcome) }
        }
    }

    // MARK: Toasts (usePullRequestActions.ts:560-664, pullRequestCheckoutToast.ts:6-21)

    public static func preparing(_ term: String) -> String { "Preparing the \(term) checkout..." }
    public static let openFailed = (title: "Could not open a thread for the checkout", message: "Try again from the project, or open a thread first.")
    public static func prepareFailed(_ term: String) -> String { "Could not prepare the \(term) checkout" }
    /// `checkoutFailureDescription` (pullRequestDetail.logic.ts:1688-1698): the git error, else the hint.
    public static func failureDescription(_ message: String?) -> String {
        guard let message, !message.isEmpty, message != "An error occurred." else {
            return "Check that the branch still exists and is not checked out elsewhere, then try again."
        }
        return message
    }
    /// The toast once the checkout is ready, or nil for the off-head warning's caller to show `offHead`.
    public static func done(_ term: String, local: Bool, withTask: Bool) -> (title: String, message: String) {
        if withTask { return ("Checkout ready", "The task is in the composer. Read it over, then send.") }
        return local ? ("Checked out here", "This repository is on the \(term)'s branch, with a thread open on it.")
            : ("Checked out", "The \(term) is in its own worktree, with a thread open on it.")
    }
    public static func offHead(_ term: String) -> (title: String, message: String) {
        ("Checked out, but not confirmed on the latest commit",
         "This checkout could not be confirmed at the \(term)'s latest commit, so its code may differ. Local commits or uncommitted work keep a checkout where it is.")
    }
    /// `startAsk`'s toasts (usePullRequestActions.ts:505-536).
    public static let askOpenFailed = (title: "Could not open a thread", message: "Try again from the project, or open a thread first.")
    public static func asked(_ term: String, emptyPrompt: Bool) -> (title: String, message: String) {
        ("Asked in a thread", emptyPrompt ? "The \(term) is in the composer. Type your question, then send."
            : "The question is in the composer. Read it over, then send.")
    }
}
