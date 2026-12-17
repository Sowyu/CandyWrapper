import AppKit
import CoreGraphics
import Testing
import T3Protocol
import T3Store
@testable import Features

/// The drag planner against Sidebar.logic.test.ts's shapes: the empty pinned target, the move order and
/// the preview's room for labels.
struct SidebarSortPlannerTests {
    let a1 = ThreadId("env:a1"), a2 = ThreadId("env:a2"), s1 = ThreadId("env:s1")

    var items: [SidebarSortItem] {
        [.marker(.pinnedHeader), .marker(.pinnedDivider), .marker(.activePlaceholder),
         .thread(a1, .active), .thread(a2, .active), .marker(.settledHeader), .marker(.settledPlaceholder), .thread(s1, .settled)]
    }

    @Test func emptyPinnedBlockTakesADropAtTheTop() throws {
        let pin = try #require(SidebarSortPlanner.target(items, active: 4, over: 0))
        #expect(pin.section == .pinned)
        #expect(pin.pinnedOrder == [a2])
        #expect(pin.activeOrder == [a1])
        let first = try #require(SidebarSortPlanner.target(items, active: 4, over: 2))
        #expect(first.section == .active)
        #expect(first.activeOrder == [a2, a1])
        let settle = try #require(SidebarSortPlanner.target(items, active: 4, over: 7))
        #expect(settle.section == .settled)
    }

    @Test func previewOpensLabelRoomAndTheGap() throws {
        // Rest: markers zero high at the slot they open in; a1 at 0, a2 at 83, the settled header at 166.
        let tops: [CGFloat] = [0, 0, 0, 0, 83, 166, 199, 199]
        let heights: [CGFloat] = [0, 0, 0, 82, 82, 32, 0, 36]
        let target = try #require(SidebarSortPlanner.target(items, active: 4, over: 0))
        let y = SidebarSortPlanner.project(items, tops: tops, heights: heights, active: 4, target: target,
                                           context: .init(settledExpanded: true))
        // Pinned label (24), the lifted card's slot (82), the Active label (24), then a1.
        #expect(y[0] == 0)
        #expect(y[1] == 108) // 24 + 1 + 82 + 1
        #expect(y[3] == 133) // then 24 + 1
        // The active placeholder stays hidden while active has a row; the lifted row keeps its own place.
        #expect(y[2] == nil)
        #expect(y[4] == 83)
    }

    @Test func dropVerbFollowsTheDestination() {
        #expect(SidebarDropVerb.resolve(from: .active, to: .pinned) == .pin)
        #expect(SidebarDropVerb.resolve(from: .pinned, to: .active) == .unpin)
        #expect(SidebarDropVerb.resolve(from: .snoozed, to: .active) == .wake)
        #expect(SidebarDropVerb.resolve(from: .active, to: .snoozed) == nil)
        #expect(SidebarDropVerb.resolve(from: .settled, to: .settled) == nil)
    }
}

/// Thread drags with thread groups, Sidebar.logic.test.ts's "thread groups" cases (6316): joining under a heading or
/// between members, leaving, the collapsed heading, and the line between groups and ungrouped threads in Active.
struct SidebarSortGroupPlannerTests {
    static func id(_ s: String) -> ThreadId { ThreadId(s) }
    static func member(_ s: String, _ g: String, hidden: Bool = false) -> SidebarSortItem {
        .thread(id(s), .active, group: g, hidden: hidden)
    }
    static func loose(_ s: String, _ section: SidebarSection = .active) -> SidebarSortItem { .thread(id(s), section) }

    /// G is open. H is collapsed, so its member draws no row.
    let grouped: [SidebarSortItem] = [
        .marker(.pinnedHeader), .marker(.pinnedDivider),
        .group("G", .active), member("g1", "G"), member("g2", "G"),
        .group("H", .active, collapsed: true), member("h1", "H", hidden: true),
        loose("a"), loose("b"), loose("c"),
        .marker(.settledHeader), loose("s1", .settled),
    ]

    func index(_ items: [SidebarSortItem], _ key: String) -> Int {
        items.firstIndex { $0.threadId?.rawValue == key || ($0.isHeading && $0.groupId == key) }!
    }

    func target(_ items: [SidebarSortItem], _ drag: String, _ over: String) -> SidebarDropTarget? {
        SidebarSortPlanner.target(items, active: index(items, drag), over: index(items, over))
    }

    @Test(arguments: [
        ("a", "g1", "G", "a g1 g2"),      // under a heading
        ("a", "g2", "G", "g1 a g2"),      // between members
        ("g2", "b", nil, "b g2 c"),       // out of its group
        ("g1", "g2", "G", "g2 g1 h1"),    // last in its own group
        ("c", "H", "H", "c h1"),          // on a collapsed heading
    ] as [(String, String, String?, String)])
    func aThreadDroppedEndsInItsGroup(drag: String, over: String, group: String?, order: String) throws {
        let t = try #require(target(grouped, drag, over))
        #expect(t.group == group)
        #expect(t.activeOrder.map(\.rawValue).joined(separator: " ").contains(order))
        #expect(t.section == .active)
        // A group in the section bounds the keys by units.
        #expect(t.bounds != nil)
    }

    @Test func boundsAndHeir() throws {
        // Under G's heading: below the Active label, above g1, which keeps its key.
        let under = try #require(target(grouped, "a", "g1"))
        #expect(under.bounds == .init(before: nil, after: Self.id("g1")))
        #expect(under.above == [])
        // g1 leads G; dropped last in it, g2 takes its place.
        let last = try #require(target(grouped, "g1", "g2"))
        #expect(last.heir == Self.id("g2"))
        #expect(last.above == [Self.id("g2")])
        #expect(last.bounds == .init(before: Self.id("g2"), after: nil))
        // Out of G between b and c: the bounds are the loose rows around it.
        let out = try #require(target(grouped, "g2", "b"))
        #expect(out.heir == nil)
        #expect(out.bounds == .init(before: Self.id("b"), after: Self.id("c")))
        // Dropped back on itself it stays.
        #expect(try #require(target(grouped, "a", "a")).stays)
    }

    @Test func dropsAtTheVisibleEdgesOfACollapsedGroupThatShowsOnlyTheOpenThread() throws {
        func collapsed(_ open: String) -> [SidebarSortItem] {
            [.marker(.pinnedDivider), Self.loose("above"), .group("A", .active, collapsed: true)]
                + ["one", "two", "three"].map { Self.member($0, "A", hidden: $0 != open) } + [Self.loose("below")]
        }
        // Below the visible row, the drop lands past the hidden rows that follow it.
        let below = try #require(target(collapsed("two"), "above", "two"))
        #expect(below.group == nil)
        #expect(below.activeOrder.map(\.rawValue) == ["one", "two", "three", "above", "below"])
        // Up onto a collapsed heading, the drop joins the group even with the open thread visible.
        let onHeading = try #require(target(collapsed("three"), "below", "A"))
        #expect(onHeading.group == "A")
        #expect(onHeading.activeOrder.map(\.rawValue) == ["above", "below", "one", "two", "three"])
    }

    @Test func noDropAcrossTheLineBetweenGroupsAndUngroupedThreads() throws {
        // g1 above its own heading would list loose above the groups.
        #expect(target(grouped, "g1", "G") == nil)
        // An open H: h1 dropped on its own heading leaves the group.
        var open = grouped
        open[5] = .group("H", .active)
        open[6] = Self.member("h1", "H")
        #expect(try #require(target(open, "h1", "H")).group == nil)
        // A thread with a group can't land among the loose rows below it, and joining keeps it above them.
        #expect(target(grouped, "c", "a") != nil)
        #expect(try #require(target(grouped, "c", "a")).group == nil)
    }

    /// The bug seen on screen: dragging an ungrouped thread left G's heading where it rested, above the Pinned and
    /// Active labels, while its members moved down with the preview.
    @Test func headingsMoveWithTheirMembersInThePreview() throws {
        // Rest: markers zero high, headings 36, members 36, loose cards 82, the settled header 32.
        var tops: [CGFloat] = [], heights: [CGFloat] = []
        var y: CGFloat = 0
        for item in grouped {
            let h: CGFloat = switch item {
            case .marker(.settledHeader): 32
            case .marker: 0
            case .group: 36
            case .thread(_, _, _, true): 0
            case .thread(_, _, let g, _): g == nil ? 82 : 36
            }
            tops.append(y)
            heights.append(h)
            if h > 0 { y += h + 1 }
        }
        let c = index(grouped, "c")
        let t = try #require(target(grouped, "c", "a"))
        let p = SidebarSortPlanner.project(grouped, tops: tops, heights: heights, active: c, target: t, context: .init())
        let label = try #require(p[1]), heading = try #require(p[index(grouped, "G")]), g1 = try #require(p[index(grouped, "g1")])
        // The Pinned and Active labels open above the heading, and the heading sits right above its first member.
        #expect(heading == label + SidebarSortPlanner.labelHeight + 1)
        #expect(g1 == heading + 36 + 1)
        let h = try #require(p[index(grouped, "H")]), g2 = try #require(p[index(grouped, "g2")])
        #expect(h == g2 + 36 + 1)
        // The collapsed group's hidden member draws nothing.
        #expect(p[index(grouped, "h1")] == nil)
    }

    /// With the Working shelf the inbox orders by return: g2 leaving G previews at its own time among the loose rows,
    /// a returning thread first.
    @Test func timeOrderedInboxPlacesAThreadLeavingItsGroupAtItsTime() throws {
        var tops: [CGFloat] = [], heights: [CGFloat] = []
        for (i, _) in grouped.enumerated() { tops.append(CGFloat(i) * 37); heights.append(36) }
        let t = try #require(target(grouped, "g2", "c"))
        #expect(t.group == nil)
        let ids = ["a", "b", "g2", "c"].map(Self.id)
        var context = SidebarSortPlanner.Context(activeTimeOrdered: true, activeTimeOrder: ids)
        let g2 = index(grouped, "g2")
        var p = SidebarSortPlanner.project(grouped, tops: tops, heights: heights, active: g2, target: t, context: context)
        // b, then the slot g2 previews in, then c.
        let b = try #require(p[index(grouped, "b")]), c = try #require(p[index(grouped, "c")])
        #expect(c == b + 36 + 1 + 36 + 1)
        // Without its time it goes first among the loose rows.
        context.activeTimeOrder = []
        p = SidebarSortPlanner.project(grouped, tops: tops, heights: heights, active: g2, target: t, context: context)
        #expect(try #require(p[index(grouped, "b")]) == #require(p[index(grouped, "a")]) + 37)
        #expect(try #require(p[index(grouped, "a")]) > #require(p[index(grouped, "h1")] ?? p[index(grouped, "H")]) + 37)
    }

    @Test func aHeadingWhoseLastMemberLeavesHidesInThePreview() throws {
        var tops: [CGFloat] = [], heights: [CGFloat] = []
        for (i, _) in grouped.enumerated() { tops.append(CGFloat(i) * 37); heights.append(36) }
        // An open H whose only member leaves for the loose rows.
        var open = grouped
        open[5] = .group("H", .active)
        open[6] = Self.member("h1", "H")
        let t = try #require(target(open, "h1", "b"))
        #expect(t.group == nil)
        let p = SidebarSortPlanner.project(open, tops: tops, heights: heights, active: 6, target: t, context: .init())
        #expect(p[5] == nil)
        #expect(p[index(open, "G")] != nil)
    }

    @MainActor @Test func listItemsCarryHeadingsAndHiddenMembers() {
        // G is collapsed and shows only its open member b1; a1 draws no row.
        let list: [SidebarItem] = [GroupDrag6316Tests.heading("G", .active, members: ["a1", "b1"], collapsed: true),
                                   GroupDrag6316Tests.row("b1", .active, group: "G"), GroupDrag6316Tests.row("c1", .active)]
        let (items, rows) = SidebarSortPlanner.items(list)
        #expect(items == [.marker(.pinnedHeader), .marker(.pinnedDivider), .marker(.activePlaceholder),
                          .group("G", .active, collapsed: true), .thread(Self.id("a1"), .active, group: "G", hidden: true),
                          .thread(Self.id("b1"), .active, group: "G"), .thread(Self.id("c1"), .active)])
        #expect(rows == [nil, nil, nil, 0, nil, 1, 2])
    }
}

@MainActor
struct SidebarShelfRestoreTests {
    @Test func shelvesComeBackExpanded() throws {
        let suite = "dev.candywrapper.tests.shelves"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SidebarContentView.settledExpandedKey)
        defaults.set(true, forKey: SidebarContentView.snoozedExpandedKey)
        let content = SidebarContentView()
        content.shelfDefaults = defaults
        #expect(content.state.settledExpanded)
        #expect(content.state.snoozedExpanded)
        #expect(!content.state.workingExpanded)
    }
}
