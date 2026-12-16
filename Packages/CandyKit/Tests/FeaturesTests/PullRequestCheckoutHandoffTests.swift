import Testing
@testable import Features

/// The new-thread checkout handoff (6316 usePullRequestActions.ts:400-667, lib/draftWorkspaceDefaults.ts:41-66, useComposerSend.ts:1992-2034).
@MainActor
struct PullRequestCheckoutHandoffTests {
    @Test func aWaitingSendGoesOnlyAfterAReadyCheckout() {
        typealias H = PullRequestCheckoutHandoff
        #expect(H.afterWait(.ready, sameDraft: true, sameText: true) == .send)
        // Typed into the draft while it waited: the user looks again (`watchComposerSendEdits`).
        #expect(H.afterWait(.ready, sameDraft: true, sameText: false) == .reportChanged)
        // A failed or dismissed checkout keeps the prompt unsent (#43855).
        #expect(H.afterWait(.failed, sameDraft: true, sameText: true) == .keep)
        #expect(H.afterWait(.moved, sameDraft: true, sameText: true) == .reportChanged)
        #expect(H.afterWait(.ready, sameDraft: false, sameText: true) == .keep)
    }

    @Test func theGateSettlesOnceForEveryWaiter() async {
        let gate = PullRequestCheckoutHandoff.Gate()
        async let first = gate.wait()
        async let second = gate.wait()
        await Task.yield()
        gate.settle(.failed)
        // A later settle (the server answering after a dismissal) changes nothing.
        gate.settle(.ready)
        #expect(await first == .failed)
        #expect(await second == .failed)
        #expect(await gate.wait() == .failed)
    }

    @Test func toastCopy() {
        typealias H = PullRequestCheckoutHandoff
        #expect(H.preparing("merge request") == "Preparing the merge request checkout...")
        #expect(H.done("pull request", local: true, withTask: false).title == "Checked out here")
        #expect(H.done("pull request", local: false, withTask: true).title == "Checkout ready")
        #expect(H.failureDescription("An error occurred.").hasPrefix("Check that the branch still exists"))
        #expect(H.failureDescription("fatal: bad ref") == "fatal: bad ref")
    }
}
