import AppKit
import Foundation
import T3Protocol
import Testing
@testable import Features
@testable import T3Store

/// Dragging a thread group's heading (6316 SidebarThreadGroup.tsx:297-345, Sidebar.logic.ts:299-575).
@MainActor
@Suite struct GroupDrag6316Tests {
    static func row(_ id: String, _ section: SidebarSection, group: String? = nil) -> SidebarItem {
        var r = SidebarRowModel(id: ThreadId(id), variant: .card, action: .settle, section: section, title: id,
                                status: .ready, topStatus: nil, isGoal: false, isUnread: false, isWoke: false, isPinned: section == .pinned,
                                recedes: false, isActive: false, isRegeneratingTitle: false, timeLabel: "2m", providers: [])
        r.groupOutline = group.map { SidebarGroupOutline(groupId: $0, last: false, active: false) }
        return .row(r)
    }

    static func heading(_ group: String, _ section: SidebarSection, members: [String], collapsed: Bool = false) -> SidebarItem {
        .groupHeader(SidebarGroupHeaderModel(groupId: group, section: section, group: ThreadGroup(id: group, name: group.uppercased()),
                                             memberIds: members.map { ThreadId($0) }, collapsed: collapsed, active: false))
    }

    /// Active: groups A (a1, a2) and B (b1, collapsed with b2 hidden), then loose l1 and l2.
    static let active: [SidebarItem] = [
        heading("a", .active, members: ["a1", "a2"]), row("a1", .active, group: "a"), row("a2", .active, group: "a"),
        heading("b", .active, members: ["b1", "b2"], collapsed: true),
        row("l1", .active), row("l2", .active),
    ]

    @Test func unitsReadHeadingsWithTheirRows() {
        let units = SidebarGroupSort.units(Self.active, section: .active)
        #expect(units.map(\.groupId) == ["a", "b", nil, nil])
        #expect(units[0].rows == [0, 1, 2] && units[1].rows == [3])
        // A collapsed group still holds its hidden members' places.
        #expect(units[1].threads == ["b1", "b2"])
        #expect(SidebarGroupSort.units(Self.active, section: .pinned).isEmpty)
    }

    /// In Active a group stays above the ungrouped threads, and its keys fall between the first members of the
    /// groups around it (`crosses` and `lead`, Sidebar.logic.ts:380-406).
    @Test func activeGroupsStayAboveLooseThreads() throws {
        let units = SidebarGroupSort.units(Self.active, section: .active)
        #expect(SidebarGroupSort.slots(units, from: 0, section: .active) == 0...1)
        #expect(SidebarGroupSort.drop(units, from: 0, to: 0, section: .active) == nil)
        #expect(SidebarGroupSort.drop(units, from: 0, to: 2, section: .active) == nil)
        let down = try #require(SidebarGroupSort.drop(units, from: 0, to: 1, section: .active))
        #expect(down.order == ["b1", "b2", "a1", "a2", "l1", "l2"])
        #expect(down.before == "b1" && down.after == nil)
        let up = try #require(SidebarGroupSort.drop(units, from: 1, to: 0, section: .active))
        #expect(up.before == nil && up.after == "a1")
    }

    /// In Pinned a group may land between loose threads; its bounds are the units around it.
    @Test func pinnedGroupsMoveAmongThreads() throws {
        let items: [SidebarItem] = [Self.row("p1", .pinned), Self.heading("g", .pinned, members: ["g1"]), Self.row("g1", .pinned, group: "g"),
                                    Self.row("p2", .pinned)]
        let units = SidebarGroupSort.units(items, section: .pinned)
        #expect(SidebarGroupSort.slots(units, from: 1, section: .pinned) == 0...2)
        let drop = try #require(SidebarGroupSort.drop(units, from: 1, to: 2, section: .pinned))
        #expect(drop.order == ["p1", "p2", "g1"] && drop.before == "p2" && drop.after == nil)
    }

    /// Redesign drops on a line between units: the nearest allowed boundary, none at the group's own place.
    @Test func redesignLineDrop() throws {
        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for item in Self.active { tops.append(y); y += item.height + SidebarListView.gap }
        let below = try #require(SidebarGroupSort.lineDrop(Self.active, tops: tops, groupId: "a", section: .active, y: tops[4]))
        #expect(below.drop.order == ["b1", "b2", "a1", "a2", "l1", "l2"])
        #expect(below.lineY == tops[4] - SidebarListView.gap / 2)
        // Past the loose threads the line holds above them.
        #expect(SidebarGroupSort.lineDrop(Self.active, tops: tops, groupId: "a", section: .active, y: y + 100)?.lineY == below.lineY)
        #expect(SidebarGroupSort.lineDrop(Self.active, tops: tops, groupId: "a", section: .active, y: 0) == nil)
    }

    /// `orderKeysWithin`: keys in a row between the bounds, skipping taken keys; Active's top uses the key for now;
    /// a bound without a key writes nothing.
    @Test func keysWithinBounds() throws {
        let keys: [ThreadId: String] = ["x": "c", "y": "g", "z": "e"]
        let two = try #require(PinOrderKey.keysWithin(before: "x", after: "y", keys: keys, count: 2))
        #expect(two.count == 2 && two.allSatisfy { $0 > "c" && $0 < "g" && $0 != "e" } && two[0] < two[1])
        #expect(PinOrderKey.keysWithin(before: "missing", after: nil, keys: keys, count: 1) == nil)
        let top = SidebarModel.activeOrderKey(atMs: 1_760_000_000_000)
        let first = try #require(PinOrderKey.keysWithin(before: nil, after: nil, keys: [:], count: 1, topKey: top)?.first)
        #expect(first > top)
        #expect(SidebarModel.activeOrderKey(atMs: 5) > SidebarModel.activeOrderKey(atMs: 6))
    }
}
