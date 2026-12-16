import AppKit
import Testing
@testable import DesignSystem
@testable import Features

/// The subagent pill floats over the timeline, so timeline rows can scroll under it; in Redesign dark its fill must
/// hide them (the user's 1.14.10 screenshot, 2026-10-28).
@MainActor
struct SubagentPanelOverlapTests {
    /// Redesign's surfaces are opaque whatever Reduce Transparency says (the user, 2026-11-21: "no more blurs").
    @Test func pillFillIsOpaque() {
        let probe = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        probe.appearance = NSAppearance(named: .darkAqua)
        #expect(DitherPill.fill(in: probe).alpha == 1)
    }
}
