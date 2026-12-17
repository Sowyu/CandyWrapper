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

    /// The trigger is a button too: a press, Enter or Space opens it and keeps it open, and the next press closes it.
    @Test func pressAndKeysToggleThePopover() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = PopupHost.host(for: window)
        defer { host.closeAll() }
        let trigger = PullRequestBaseFreshnessTrigger(frame: NSRect(x: 20, y: 20, width: 80, height: 16))
        trigger.baseBranch = "main"
        try #require(window.contentView).addSubview(trigger)
        #expect(trigger.acceptsFirstResponder)
        #expect(trigger.accessibilityPerformPress())
        #expect(host.popups.count == 1)
        #expect(trigger.accessibilityPerformPress())
        #expect(host.popups.isEmpty)
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        trigger.keyDown(with: space)
        #expect(host.popups.count == 1)
        // The host closing it (Escape, a press outside) lets the next press open it again.
        host.closeAll()
        #expect(trigger.accessibilityPerformPress())
        #expect(host.popups.count == 1)
    }
}
