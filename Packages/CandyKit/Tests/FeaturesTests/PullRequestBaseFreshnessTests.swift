import AppKit
import Testing
import DesignSystem
@testable import Features

/// The base branch's out-of-date warning (6360 PullRequestBaseBranch.tsx).
@MainActor
struct PullRequestBaseFreshnessTests {
    @Test func summaryCountsCommits() {
        typealias T = PullRequestBaseFreshnessTrigger
        #expect(T.summary(baseBranch: "main", behindBy: nil) == "This branch is out-of-date with main.")
        #expect(T.summary(baseBranch: "main", behindBy: 1) == "This branch is out-of-date with main by 1 commit.")
        #expect(T.summary(baseBranch: "dev", behindBy: 3) == "This branch is out-of-date with dev by 3 commits.")
    }

    @Test func popoverBodyHasAButtonPerMethod() {
        let body = PullRequestBaseFreshnessBody(summary: "This branch is out-of-date with main by 3 commits.", methods: ["merge", "rebase"], pending: false)
        let size = body.intrinsicContentSize
        #expect(size.width <= PullRequestBaseFreshnessBody.maxWidth)
        #expect(size.height >= 16 + 2 + 16 + 8 + 24)
        let titles = body.subviews.compactMap { ($0 as? ButtonView)?.title }
        #expect(titles == ["Update branch", "Update with rebase"])
    }
}
