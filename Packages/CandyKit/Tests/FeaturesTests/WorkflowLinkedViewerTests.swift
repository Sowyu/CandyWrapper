import AppKit
import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// What opens over a run (6316 WorkflowInbox.tsx:1977-2071, WorkflowThreadPane.tsx, WorkflowReferences.tsx:101-203)
/// and the shown step's chips (WorkflowRunFeed.tsx:659-670).
@MainActor
struct WorkflowLinkedViewerTests {
    static let runJSON = WorkflowInboxLogicTests.run("w", "Nightly release", "https://example.com/o/r/pull/9", progress:
        #"{"done":2,"failed":0,"step":null}"#, updated: "2026-12-01T12:20:00.000Z").replacingOccurrences(of: "\"waiting\"", with: "\"running\"")

    static func step(_ name: String, thread: String, start: String, end: String) -> String {
        #"{"name":"\#(name)","kind":"agent","status":"completed","attempts":1,"detail":null,"threadId":"\#(thread)","environmentId":null,"#
            + #""result":null,"said":null,"startedAt":"2026-12-01T\#(start):00.000Z","endedAt":"2026-12-01T\#(end):00.000Z"}"#
    }

    /// The run "w" with two agent steps; the pull request touched by `review`, the doc by both.
    static let detail: WorkflowRunDetail = WorkflowInboxLogicTests.decode(#"{"run":"# + runJSON + #","steps":["#
        + step("build", thread: "t1", start: "12:00", end: "12:05") + "," + step("review", thread: "t2", start: "12:06", end: "12:10") + "],"
        + #""references":[{"kind":"pullRequest","key":"o/r#9","address":{"projectId":"p","repository":"o/r","number":9},"title":"Fix","url":"https://example.com/o/r/pull/9","state":"open","steps":["review"],"origin":"step"},"#
        + #"{"kind":"doc","key":"spec","address":null,"title":"Release spec","url":"https://example.com/spec","state":"draft","steps":["build","review"],"origin":"step"}]}"#)

    static func page() -> WorkflowsPageView {
        let page = WorkflowInboxLogicTests.page(needsYou: false)
        page.inbox.pickForTests("w")
        page.detail = detail
        page.layoutSubtreeIfNeeded()
        return page
    }

    /// WorkflowInbox.tsx:944-960: the list takes the keyboard when its runs arrive, but not from a field.
    @Test func theListTakesTheKeyboardWhenItAppears() {
        let page = WorkflowInboxLogicTests.page(needsYou: false)
        let runs = page.content
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        let root = NSView(frame: window.contentLayoutRect)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView = root
        root.addSubview(page)
        root.addSubview(field)
        page.content = .loading
        window.makeFirstResponder(page)
        page.content = runs
        #expect(window.firstResponder === page.inbox)
        page.content = .loading
        window.makeFirstResponder(field)
        page.content = runs
        #expect(window.firstResponder !== page.inbox)
    }

    @Test func theShownStepListsWhatItTouched() {
        let page = Self.page()
        // Small chips draw the label alone; their accessibility label keeps the title.
        #expect(page.inbox.feed.stepChipLabels == ["#9 Fix", "Release spec"])
    }

    @Test func aKindWithNoViewShowsItsCardAndAPressedChipClosesIt() throws {
        let page = Self.page()
        let doc = Self.detail.references[1].subject
        page.inbox.feed.onOpenReference?(doc)
        let viewer = try #require(page.inbox.linkedViewer)
        #expect(viewer.content is WorkflowReferenceCardView)
        #expect(viewer.barLabels == ["Back to run", "Open on the web"])
        // Esc sits inside the Back button, not beside it.
        #expect(!viewer.subviews.contains { $0 is KbdView })
        #expect(page.inbox.feed.shownItem == .reference(kind: "doc", key: "spec"))
        page.inbox.feed.onOpenReference?(doc)
        #expect(page.inbox.linkedViewer == nil && page.inbox.feed.shownItem == nil)
    }

    /// The viewer takes the keyboard as it opens, so Esc goes back without a click, and the list has the keys again.
    @Test func escapeClosesTheItemRightAfterItOpens() throws {
        let page = Self.page()
        let window = NSWindow(contentRect: page.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = page
        page.inbox.feed.onOpenReference?(Self.detail.references[1].subject)
        #expect(window.firstResponder === page.inbox.linkedViewer)
        let esc = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.firstResponder?.keyDown(with: esc)
        #expect(page.inbox.linkedViewer == nil)
        #expect(window.firstResponder === page.inbox)
    }

    @Test func anIssueOrPullRequestOffersItsOwnPage() throws {
        let page = Self.page()
        var opened = false
        page.linkedView = { _ in NSView() }
        page.linkedPage = { r in r.kind == "pullRequest" ? { opened = true } : nil }
        page.inbox.feed.onOpenReference?(Self.detail.references[0].subject)
        let viewer = try #require(page.inbox.linkedViewer)
        #expect(viewer.barLabels == ["Back to run", "Open on its own page", "Open on the web"])
        viewer.onOpenPage?()
        #expect(opened)
    }

    @Test func anAgentsThreadOpensOverTheRunAndAgainCloses() throws {
        let page = Self.page()
        var released = 0, left: WorkflowThreadTarget?
        page.threadView = { _ in NSView() }
        page.onCloseLinked = { released += 1 }
        page.onOpenThread = { left = $0 }
        let t = WorkflowThreadTarget(threadId: "t2", environmentId: nil)
        page.inbox.openThread(t)
        let viewer = try #require(page.inbox.linkedViewer)
        // A thread has no page of its own here, as in T3 (`useOpenReferencePage` returns null for it).
        #expect(viewer.barLabels == ["Back to run"])
        #expect(page.inbox.feed.shownItem == .thread(t))
        page.inbox.openThread(t)
        #expect(page.inbox.linkedViewer == nil && released == 1)
        // Without a view from the app the thread opens in the thread view.
        page.threadView = nil
        page.inbox.openThread(t)
        #expect(page.inbox.linkedViewer == nil && left == t)
    }
}
