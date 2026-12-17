import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// The From badge on a thread a linked agent delegated (6360 ChatView.tsx:4139-4143, ChatHeader.tsx:438-453, #49993).
@MainActor
struct FromBadge6360Tests {
    private let origin = #""linkOrigin":{"sessionId":"s","label":"Old name"}"#
    private let delegated = #""delegatedFrom":{"environmentId":"mini","threadId":"parent","title":"Plan"}"#
    private func shell(_ fields: String) -> ThreadShell {
        ComposerFeedbackTests.shell(#""status":"idle","latestRunId":null,"# + fields)
    }

    @Test func badgeNamesTheSourceByItsCurrentName() {
        let label: (String) -> String? = { $0 == "mini" ? "Studio Mac" : nil }
        let renamed = shell(origin + "," + delegated)
        #expect(ThreadLineageController.linkOriginLabel(renamed, environmentLabel: label) == "Studio Mac")
        // A source this client doesn't know keeps the label from delegation.
        #expect(ThreadLineageController.linkOriginLabel(renamed, environmentLabel: { _ in nil }) == "Old name")
        #expect(ThreadLineageController.linkOriginLabel(shell(origin), environmentLabel: label) == "Old name")
        // Without a link origin there is no badge, even for a delegated thread.
        #expect(ThreadLineageController.linkOriginLabel(shell(delegated), environmentLabel: label) == nil)
    }

    @Test func badgeSitsAfterTheTitleAndInRedesignsPill() {
        let header = ThreadHeaderView(frame: NSRect(x: 0, y: 0, width: 900, height: ThreadHeaderView.height))
        header.projectTitle = "candy"
        header.threadTitle = "Fix the build"
        header.layoutSubtreeIfNeeded()
        let badge = header.subviews.compactMap { $0 as? BadgeView }.first { $0.variant == .info }
        #expect(badge?.isHidden == true)
        header.linkOrigin = "Studio Mac"
        header.layoutSubtreeIfNeeded()
        #expect(badge?.title == "From Studio Mac")
        #expect(badge?.isHidden == false)
        let title = header.subviews.compactMap { $0 as? ThreadHeaderTitleView }.first!
        #expect(badge?.frame.minX == title.frame.maxX)
        #expect(badge?.frame.height == 16)
        #expect(header.pill.origin.text == "From Studio Mac")
        let before = header.pill.intrinsicContentSize.width
        header.linkOrigin = nil
        #expect(header.pill.intrinsicContentSize.width < before)
    }
}
