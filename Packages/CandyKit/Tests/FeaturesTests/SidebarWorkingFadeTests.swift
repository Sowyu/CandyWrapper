import AppKit
import DesignSystem
import Foundation
import T3Protocol
import Testing
@testable import Features
@testable import T3Store

/// Rows moving into or out of Working fade instead of sliding (6316 Sidebar.motion.ts:14-17, #51706).
@MainActor
@Suite struct SidebarWorkingFadeTests {
    private func row(_ id: String, _ section: SidebarSection) -> SidebarItem { GroupDrag6316Tests.row(id, section) }

    @Test func onlyAMoveToOrFromWorkingCrosses() {
        #expect(SidebarListView.crossesWorking(row("a", .active), row("a", .working)))
        #expect(SidebarListView.crossesWorking(row("a", .working), row("a", .settled)))
        #expect(!SidebarListView.crossesWorking(row("a", .active), row("a", .settled)))
        #expect(!SidebarListView.crossesWorking(row("a", .working), row("a", .working)))
        #expect(!SidebarListView.crossesWorking(nil, row("a", .working)))
    }

    @Test func aRowStartingWorkGetsANewViewInsteadOfSliding() {
        let motion = Motion.reducedOverride
        Motion.reducedOverride = false
        defer { Motion.reducedOverride = motion }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [], backing: .buffered, defer: false)
        let list = SidebarListView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
        window.contentView?.addSubview(list)
        list.setItems([row("a", .active), row("b", .active)], animated: false)
        let before = list.view(forKey: "thread:a")
        list.setItems([row("b", .active), row("a", .working)], animated: true)
        let after = list.view(forKey: "thread:a")
        #expect(before != nil && after != nil && before !== after)
        // A row that only moved within its section keeps its view and slides.
        let b = list.view(forKey: "thread:b")
        list.setItems([row("a", .working), row("b", .active)], animated: true)
        #expect(list.view(forKey: "thread:b") === b)
    }
}
