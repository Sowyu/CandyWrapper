import AppKit
import Testing
@testable import Features

/// The + menu and the "Open a surface" launcher list 6316's surfaces (RightPanelTabs.tsx:399-480).
@MainActor
struct RightPanelViewTests {
    @Test func surfacesFollowSixThreeOneSix() {
        let rows = SurfaceLauncherView.actions(filesAvailable: true, diffAvailable: true, subagents: false, sideChat: true)
        #expect(rows.map(\.label) == ["Browser", "Terminal", "Files", "Diff", "Pull request", "Linked items", "Device", "Subagents", "Side chat"])
        #expect(rows.first { $0.label == "Subagents" }?.kind == nil)
        #expect(SurfaceLauncherView.actions(filesAvailable: true, diffAvailable: true, subagents: true).first { $0.shortcut == "A" }?.kind == .subagents)
        // Off a server thread there is no Subagents row.
        #expect(!SurfaceLauncherView.actions(filesAvailable: true, diffAvailable: true).contains { $0.label == "Subagents" })
    }
}
