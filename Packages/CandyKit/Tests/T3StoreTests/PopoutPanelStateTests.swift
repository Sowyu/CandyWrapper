import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// A thread pop-out's right panel hides the tabs that hold another conversation and leaves them stored for the main
/// window (6316 rightPanelStore.ts:1815-1834, ChatView.tsx:1335-1340).
@Suite struct PopoutPanelStateTests {
    static let side = RightPanelSurface.sideChat(ThreadId("env:side"))

    @Test func aPopoutHidesConversationTabsAndHandsTheActiveOneOver() {
        let stored = RightPanelState(isOpen: true, activeSurfaceId: Self.side.id, surfaces: [Self.side, .diff, .files])
        let shown = stored.withoutConversations()
        #expect(shown.surfaces == [.diff, .files])
        #expect(shown.activeSurfaceId == RightPanelSurface.diff.id)
        #expect(shown.isOpen)
    }

    @Test func aPanelOfOnlyConversationsShowsClosedAndEmpty() {
        let stored = RightPanelState(isOpen: true, activeSurfaceId: Self.side.id, surfaces: [Self.side, .subagents])
        #expect(stored.withoutConversations() == RightPanelState())
    }

    @Test func aPanelWithoutConversationsIsUnchanged() {
        let stored = RightPanelState(isOpen: true, activeSurfaceId: "files", surfaces: [.diff, .files])
        #expect(stored.withoutConversations() == stored)
    }

    @Test func writingBackKeepsTheStoredConversationTabs() {
        let stored = RightPanelState(isOpen: true, activeSurfaceId: Self.side.id, surfaces: [Self.side, .diff])
        var popout = stored.withoutConversations()
        popout.open(.files)
        let written = popout.keepingConversations(of: stored)
        #expect(written.surfaces.contains(Self.side))
        #expect(written.surfaces.contains(.files))
        #expect(written.activeSurfaceId == popout.activeSurfaceId)
        // Shown again in a pop-out, the written state is what the pop-out had.
        #expect(written.withoutConversations().surfaces == popout.surfaces)
    }
}
