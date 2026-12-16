import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// Continue a thread on another machine (nightly-diff-6316-wire.md B2 and A1).
@MainActor
struct ThreadHandoffTests {
    static func handoff(_ state: ThreadHandoff.State) -> ThreadHandoff {
        ThreadHandoff(state: state, handoffId: "h1", environmentId: "e2", label: "Mini", threadId: state == .departed ? "t9" : nil,
                      lastError: state == .failed ? "Offline" : nil)
    }

    /// `threadHandoffSendBlockReason` (ThreadHandoffBanner.tsx:39-48) comes before rewinding and loading
    /// (ChatView.tsx:4409-4412); pending and failed moves leave the composer open.
    @Test func departingAndDepartedCopiesBlockSending() {
        var block = ComposerLogic.SendBlock(rewinding: true)
        block.handoff = Self.handoff(.departing)
        #expect(block.reason == "Moving to Mini")
        block.handoff = Self.handoff(.departed)
        #expect(block.reason == "Continues on Mini")
        block.handoff = Self.handoff(.pending)
        #expect(block.reason == "Rewinding conversation")
        block.handoff = Self.handoff(.failed)
        block.rewinding = false
        #expect(block.reason == nil)
    }
}
