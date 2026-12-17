import AppKit
import Testing
@testable import Features

/// Pull request sections keep their open state per pull request across right-panel tab switches
/// (`openSections`, PullRequestSummaryTab.tsx at 6347, #47985).
@MainActor
struct PanelTabStateTests {
    @Test func summarySectionsRememberOnlyTheReadersToggles() throws {
        let view = PullRequestSummaryView(frame: NSRect(x: 0, y: 0, width: 600, height: 800))
        // Own URLs: the memory is per process, and other suites render the fixture's pull request.
        var a = try PullRequestFixtures.detail()
        a.url += "-tab-state"
        var b = a
        b.url += "-other"
        defer { PullRequestSummaryView.memory[a.url] = nil; PullRequestSummaryView.memory[b.url] = nil }
        view.set(a, activityPending: false, activityError: nil, nowMs: 0)
        view.revealChecks()
        #expect(PullRequestSummaryView.memory[a.url]?.open["checks"] == true)
        // Switching to another pull request restores its defaults without recording them as toggles.
        view.set(b, activityPending: false, activityError: nil, nowMs: 0)
        #expect(PullRequestSummaryView.memory[b.url]?.open["checks"] == nil)
        // And back: the first keeps Checks open.
        view.set(a, activityPending: false, activityError: nil, nowMs: 0)
        #expect(PullRequestSummaryView.memory[a.url]?.open["checks"] == true)
    }
}
