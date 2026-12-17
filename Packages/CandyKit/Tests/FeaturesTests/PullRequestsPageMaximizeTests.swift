import AppKit
import Testing
@testable import Features
import DesignSystem
@testable import T3Store

/// 6360 PullRequestsPage.tsx:1181-1194: the page's panel maximizes over the list, opens straight into maximized
/// when closed, and forgets it when it closes.
@MainActor
struct PullRequestsPageMaximizeTests {
    @Test func maximizeSqueezesTheListAndEndsWithThePanel() {
        let container = PullRequestsPageContainer(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
        // Nothing to show: the toggle does nothing.
        container.toggleMaximized()
        #expect(!container.maximizedAway)

        container.mutate { $0.openPullRequest(PullRequestSurfaceTarget(projectId: "p", repository: "o/r", number: 7)) }
        container.mutate { $0.isOpen = false }
        // Closed with a pull request: opens straight into maximized.
        container.toggleMaximized()
        container.layoutSubtreeIfNeeded()
        #expect(container.panelState.isOpen && container.maximizedAway)
        #expect(container.page.isHidden && container.page.frame.width == 0)
        #expect(container.rightPanel.frame.width == 1200 && container.rightPanel.isMaximized)
        #expect(!container.maximize.isHidden && container.maximize.isPressed)
        // The panel toggle sits over the panel, right of maximize.
        #expect(container.page.panelToggle.superview === container)
        #expect(container.maximize.frame.maxX + 4 == container.page.panelToggle.frame.minX)

        container.toggleMaximized()
        container.layoutSubtreeIfNeeded()
        #expect(!container.maximizedAway && !container.page.isHidden && container.page.frame.width > 0)

        container.toggleMaximized()
        container.mutate { $0.isOpen = false }
        container.layoutSubtreeIfNeeded()
        #expect(!container.maximized && container.maximize.isHidden)
        #expect(container.page.panelToggle.superview === container.page)
        container.mutate { $0.isOpen = true }
        #expect(!container.maximizedAway)
    }

    @Test func aShownGuideMaximizes() {
        let container = PullRequestsPageContainer(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
        container.mutate { $0.openPullRequest(PullRequestSurfaceTarget(projectId: "p", repository: "o/r", number: 7)) }
        container.guideShown()
        #expect(container.maximizedAway)
    }
}
