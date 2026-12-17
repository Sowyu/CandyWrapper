import AppKit
import Testing
import DesignSystem
@testable import Features

/// `ThreadDetailsBlocks` (6360 ThreadDetailsBlocks.tsx, 314b013673): the card lays its blocks out in the saved order,
/// neighbors of one group share a section, and the height doesn't depend on the order.
@MainActor
struct ThreadDetailsReorder6360Tests {
    @Test func blocksFollowTheSavedOrder() {
        let card = ThreadDetailsCardView(frame: NSRect(x: 0, y: 0, width: ThreadDetailsCardView.width, height: 600))
        card.showsOpenIn = true
        card.layoutSubtreeIfNeeded()
        let height = card.preferredHeight
        #expect(card.runContext.frame.minY < card.openIn.frame.minY && card.openIn.frame.minY < card.branch.frame.minY)

        // Version Control first: Workspace now sits under it, behind one rule.
        var order = ThreadDetailsItems.Order.defaultOrder
        order.removeAll { ["branch", "git", "repositories"].contains($0) }
        order.insert(contentsOf: ["branch", "git", "repositories"], at: 0)
        card.order = order
        card.layoutSubtreeIfNeeded()
        #expect(card.branch.frame.minY < card.runContext.frame.minY)
        #expect(card.branch.frame.minY == 8)
        #expect(card.preferredHeight == height)

        // Splitting a group makes two sections of it.
        card.order = ["openIn", "branch", "environment"] + ThreadDetailsItems.Order.defaultOrder.filter { !["openIn", "branch", "environment"].contains($0) }
        card.layoutSubtreeIfNeeded()
        #expect(card.openIn.frame.minY < card.branch.frame.minY && card.branch.frame.minY < card.runContext.frame.minY)
    }

    /// VoiceOver's Move up and Move down step past the next shown block and stop at the ends.
    @Test func gripActionsMoveOnePlace() {
        let saved = ClientSettingsStore.shared.current["threadDetailsOrder"]
        defer { ClientSettingsStore.shared.update(["threadDetailsOrder": saved]) }
        ClientSettingsStore.shared.update(["threadDetailsOrder": .array([])])
        let card = ThreadDetailsCardView(frame: NSRect(x: 0, y: 0, width: ThreadDetailsCardView.width, height: 600))
        card.showsOpenIn = true
        card.layoutSubtreeIfNeeded()
        #expect(!card.moveBlock("environment", by: -1))
        #expect(card.moveBlock("openIn", by: -1))
        card.layoutSubtreeIfNeeded()
        #expect(card.openIn.frame.minY < card.runContext.frame.minY || card.openIn.frame.minY < card.workspace.frame.minY)
        #expect(card.moveBlock("openIn", by: 1))
        card.layoutSubtreeIfNeeded()
        #expect(card.runContext.frame.minY < card.openIn.frame.minY)
    }
}
