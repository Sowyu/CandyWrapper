import AppKit
import Testing
import T3Protocol
@testable import Features

/// `ThreadPullRequestsMiniList` at 6360 (ThreadStatusIndicators.tsx:833-923, #53568): at most 8 rows, runs of one
/// chain grouped under a stack heading, and how many it left out.
@MainActor
struct ThreadPullRequestsMiniListTests {
    static func link(_ number: Int, head: String, base: String = "main") -> ThreadPullRequestLink {
        let json = """
            {"host":"github.com","repository":"o/r","number":\(number),"url":"https://github.com/o/r/pull/\(number)","source":"manual",
             "linkedAt":"2026-09-01T00:00:00Z","snapshot":{"title":"PR \(number)","headBranch":"\(head)","baseBranch":"\(base)","state":"open",
             "isDraft":false,"updatedAt":null,"syncedAt":"2026-09-01T00:00:00Z"},"stack":null}
            """
        return try! JSONDecoder().decode(ThreadPullRequestLink.self, from: Data(json.utf8))
    }

    @Test func previewGroupsStacksAndCountsTheRest() {
        // A three-layer stack and eight lone pull requests: 11 lines, 8 shown.
        let stack = [Self.link(1, head: "a"), Self.link(2, head: "b", base: "a"), Self.link(3, head: "c", base: "b")]
        let lone = (10..<18).map { Self.link($0, head: "x\($0)") }
        let lines = ThreadPullRequests.lines(stack + lone)
        let (shown, hidden) = ThreadPullRequestsMiniListView.preview(lines)
        #expect(hidden == 3)
        #expect(shown.map(\.count).reduce(0, +) == 8)
        #expect(shown.contains { $0.map(\.link.number) == [1, 2, 3] })
        #expect(shown.filter { $0.count == 1 }.count == 5)

        var badge = SidebarPullRequestBadge(glyph: .stack, tone: .open, text: "11", label: "", opensList: true)
        badge.lines = lines
        // Popup: 8 rows of 24 with 7 gaps of 4, the stack box's heading (2 + 16 + 4 + 2), then `mt-1` and the button.
        let popup = ThreadPullRequestsMiniListView(badge: badge)
        let popupHeight: CGFloat = 16 + 192 + 28 + 24 + 4 + 24
        #expect(popup.popupSize.height == popupHeight)
        // Footer: 8 lines of 16 with 7 gaps of 6, the heading (4 + 16 + 6 + 4), then `pt-1` and "+3 more".
        let footer = ThreadPullRequestsMiniListView(badge: badge, drawsSurface: false)
        let footerHeight: CGFloat = 16 + 128 + 42 + 30 + 4 + 16
        #expect(footer.popupSize.height == footerHeight)

        // Fewer than eight: nothing left out, no button.
        let few = ThreadPullRequestsMiniListView.preview(ThreadPullRequests.lines(Array(lone.prefix(2))))
        #expect(few.hidden == 0 && few.shown.count == 2)
    }
}
