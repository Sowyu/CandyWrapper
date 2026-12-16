import AppKit
import Testing
import DesignSystem
import T3Protocol
import T3Store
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

    /// `useThreadHandoffBannerItem` (ThreadHandoffBanner.tsx:102-255): T3's texts and buttons per state, a dismissed
    /// failure hidden, and the limited-link notice only on a moved, fenced thread without a move of its own.
    @Test func bannerFollowsTheMove() {
        func item(_ state: ThreadHandoff.State, canMove: Bool = true, dismissed: Set<String> = []) -> ThreadHandoffBanner.Item? {
            ThreadHandoffBanner.item(threadId: "t1", handoff: Self.handoff(state), linkOrigin: nil, canMove: canMove, canAdopt: true, dismissed: dismissed)
        }
        let pending = item(.pending)
        #expect(pending?.id == "thread-handoff:t1:h1:pending")
        #expect(pending?.content.title == "Moving to Mini when this turn ends" && pending?.content.description == "Sending a message keeps it here instead.")
        #expect(pending?.actions == [.keepHere] && pending?.content.actions == ["Keep it here"])
        #expect(item(.departing)?.content.title == "Moving to Mini…" && item(.departing)?.actions == [])
        let departed = item(.departed)
        #expect(departed?.content.title == "This thread continues on Mini" && departed?.content.description == "This copy is read-only.")
        #expect(departed?.actions == [.openThere] && departed?.content.actions == ["Open on Mini"])
        let failed = item(.failed)
        #expect(failed?.content.variant == .error && failed?.content.title == "Could not move to Mini" && failed?.content.description == "Offline")
        #expect(failed?.actions == [.tryAgain] && failed?.content.dismissible == true)
        #expect(item(.failed, canMove: false)?.actions == [])
        #expect(item(.failed, dismissed: ["h1"]) == nil)

        let fenced = ThreadLinkOrigin(sessionId: "s", label: "Laptop", access: "agent")
        let adopt = ThreadHandoffBanner.item(threadId: "thread:import:x", handoff: nil, linkOrigin: fenced, canMove: true, canAdopt: true)
        #expect(adopt?.id == "thread-handoff:thread:import:x:adopt" && adopt?.content.title == "This thread was moved here over a limited link")
        #expect(adopt?.actions == [.adopt] && adopt?.content.actions == ["Make it a normal thread"])
        #expect(ThreadHandoffBanner.item(threadId: "t1", handoff: nil, linkOrigin: fenced, canMove: true, canAdopt: true) == nil)
        #expect(ThreadHandoffBanner.item(threadId: "thread:import:x", handoff: nil, linkOrigin: fenced, canMove: true, canAdopt: false)?.actions == [])
    }

    /// threadActionMenu.logic.ts:444-452: "Continue on another machine…" before Share with guest, off while running.
    @Test func menuOffersTheMove() {
        var state = ThreadActionMenu.State()
        #expect(!ThreadActionMenu.items(state).contains { $0.id == "continue-elsewhere" })
        state.canContinueElsewhere = true
        state.isRunning = true
        let entry = ThreadActionMenu.items(state).first { $0.id == "continue-elsewhere" }
        #expect(entry?.label == "Continue on another machine…" && entry?.disabled == true)
    }

    /// The move request card asks for the machines once, keeps the user's pick and drops the project with it, and
    /// shows an answer's error (HandoffRequestCard.tsx:87-135).
    @Test func handoffRequestCardAsksOnceAndKeepsPicks() async throws {
        let model = ThreadViewModel()
        var asked = 0
        model.handoffOptions = { asked += 1; return ([ThreadHandoffOption(environmentId: "box", label: "Box")], nil) }
        var answers: [String?] = []
        model.answerHandoffRequest = { _, target, _ in answers.append(target); return target == nil ? "Offline" : nil }
        let item = try JSONDecoder().decode(TurnItem.self, from: Data((#"{"id":"h1","threadId":"t1","type":"handoff_request","#
            + #""runId":null,"nodeId":null,"providerTurnId":null,"parentItemId":null,"ordinal":0,"status":"completed","updatedAt":"2026-12-16T10:00:00Z"}"#).utf8))
        #expect(model.handoffCard("r", item).options == nil)
        _ = model.handoffCard("r", item)
        for _ in 0..<20 where model.handoffCard("r", item).options == nil { await Task.yield() }
        #expect(asked == 1 && model.handoffCard("r", item).options?.first?.label == "Box")
        model.pickHandoffProject("r", ProjectId("p1"))
        model.pickHandoffTarget("r", "box")
        #expect(model.handoffCard("r", item).picked == "box" && model.handoffCard("r", item).project == nil)
        model.answerHandoff("r", item, target: nil, projectId: nil)
        for _ in 0..<20 where answers.isEmpty { await Task.yield() }
        #expect(answers == [nil])
    }
}
