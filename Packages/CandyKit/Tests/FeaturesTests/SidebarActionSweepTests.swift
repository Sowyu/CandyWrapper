import AppKit
import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// The settle, un-settle and wake sweep (6347 Sidebar.logic.ts:481-502, Sidebar.tsx:2164-2224).
@MainActor
struct SidebarActionSweepTests {
    /// `resolveSidebarSweepKeys`: the rows between origin and target, either way, that the action applies to.
    @Test(arguments: [
        ("b", "b", ["b"]),
        ("a", "b", ["a", "b"]),
        ("b", "a", ["a", "b"]),
        ("a", "e", ["a", "b", "d", "e"]), // "c" is in another section
        ("e", "c", ["d", "e"]),
        ("a", "z", []),
        ("z", "a", []),
    ])
    func sweepIds(origin: String, target: String, expected: [String]) {
        let order = ["a", "b", "c", "d", "e"].map { ThreadId($0) }
        let ids = SidebarListView.sweepIds(order, from: ThreadId(origin), to: ThreadId(target), canApply: { $0 != ThreadId("c") })
        #expect(ids == expected.map { ThreadId($0) })
    }

    /// A swept row shows the verb with the selected fill and no lifted shadow.
    @Test func sweptRowShowsTheVerbFlat() throws {
        let c = SidebarContentView()
        c.now = { SidebarPreview.referenceNow }
        c.setSnapshot(SidebarPreview.richSnapshot(), animated: false)
        c.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
        c.layoutSubtreeIfNeeded()
        let row = try #require(c.list.visible.values.first { if case .row? = $0.item { true } else { false } })
        row.lift = SidebarRowBase.Lift(verb: .settle, overPinned: false, sweep: true)
        row.layoutSubtreeIfNeeded()
        #expect(row.dropBadge?.isHidden == false)
        #expect(row.layer?.sublayers?.allSatisfy { $0.shadowOpacity == 0 } == true)
    }
}
