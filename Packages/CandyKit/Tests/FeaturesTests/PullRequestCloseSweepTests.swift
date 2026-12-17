import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// The pull request list's close sweep (6360 PullRequestsPage.tsx:1084-1180, usePullRequestActions.ts:311-379).
@MainActor
struct PullRequestCloseSweepTests {
    /// usePullRequestActions.browser.test.tsx at 8d1f3d46dc: one failed close reads "pull request".
    @Test(arguments: [
        (1, 1, false, "Closed 1 pull request"),
        (3, 3, false, "Closed 3 pull requests"),
        (0, 1, true, "Closed 0 of 1 pull request"),
        (1, 2, true, "Closed 1 of 2 pull requests"),
    ])
    func toastTitle(closed: Int, total: Int, failed: Bool, expected: String) {
        #expect(PullRequestListLogic.batchCloseTitle(closed: closed, total: total, failed: failed) == expected)
    }

    private func entry(_ n: Int) -> PullRequestListEntry {
        PullRequestListEntry(projectId: "p", repository: "o/r", number: n, title: "PR \(n)")
    }

    private func buttons(_ row: NSView) -> [ButtonView] { row.subviews.compactMap { $0 as? ButtonView } }

    /// A row the sweep covers, or a close in flight, shows its quick actions without Shift, disabled and spinning.
    @Test func busyRowShowsSpinningQuickActions() {
        let row = PullRequestRowView()
        row.onCloseSweep = { _, _ in }
        row.configure(entry(1), selected: false, showProvider: false, matchedElsewhere: false, speedMode: false, nowMs: 0)
        #expect(buttons(row).allSatisfy { $0.isHidden })
        #expect(buttons(row).first?.onSweep != nil)
        row.setSweeping(true)
        #expect(buttons(row).allSatisfy { !$0.isHidden && !$0.isEnabled && $0.showsSpinner })
        row.setSweeping(false)
        #expect(buttons(row).allSatisfy { $0.isHidden && $0.isEnabled && !$0.showsSpinner })
        row.configure(entry(1), selected: false, showProvider: false, matchedElsewhere: false, speedMode: true, closing: true, nowMs: 0)
        #expect(buttons(row).allSatisfy { !$0.isHidden && !$0.isEnabled })
    }
}
