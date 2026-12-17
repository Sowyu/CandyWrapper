import AppKit
import Foundation
import Testing
@testable import DesignSystem
import T3Protocol
@testable import T3Store
@testable import Features

/// Thread groups (6316): the list rules of cr/state/threadGroups.ts and threadListLayout.ts:646-708, their cases from
/// threadList.test.ts and Sidebar.logic.test.ts, and the sidebar list they make.
@MainActor @Suite
struct SidebarThreadGroupTests {
    typealias P = SidebarPreview

    static func group(_ id: String, _ name: String, icon: [String: Any]? = nil) -> [String: Any] {
        var g: [String: Any] = ["id": id, "name": name]
        if let icon { g["icon"] = icon }
        return g
    }

    /// Two groups and loose threads: "Docs" (a1, a3) and "Release" (b1, b2, the open b2 among them), newest first by
    /// minutes ago.
    static func snapshot(extra: [String: [String: Any]] = [:]) -> ShellSnapshot {
        func t(_ id: String, _ title: String, _ ago: Double, _ kind: P.Kind = .read, group: [String: Any]? = nil) -> [String: Any] {
            var fields = extra[id] ?? [:]
            if let group { fields["group"] = group }
            return P.thread(id, title, project: id.hasPrefix("b") ? "p2" : "p1", kind: kind, minutesAgo: ago, extra: fields)
        }
        let docs = group("g-docs", "Docs", icon: ["kind": "lucide", "name": "book", "color": "blue"])
        let release = group("g-release", "Release")
        return P.snapshot(projects: [P.project("p1", "demo-repo"), P.project("p2", "candywrapper")], threads: [
            t("l1", "Loose newest", 1),
            t("a1", "Write the docs index", 3, group: docs),
            t("b1", "Cut the release branch", 5, .working, group: release),
            t("l2", "Loose older", 7),
            t("a3", "Proofread the docs", 9, .done, group: docs),
            t("b2", "Tag the release", 11, .input, group: release),
        ])
    }

    static func state(active: ThreadId? = "l1", groups: Bool = true) -> SidebarListState {
        var s = SidebarListState(activeThreadId: active)
        if groups { s.threadGroupEnvironments = [""] }
        return s
    }

    static func describe(_ items: [SidebarItem]) -> [String] {
        items.compactMap {
            switch $0 {
            case .groupHeader(let h): "# \(h.name) \(h.collapsed ? "closed" : "open") \(h.countLabel)"
            case .row(let r): r.groupOutline.map { "  \(r.id.rawValue)\($0.last ? " last" : "")" } ?? r.id.rawValue
            case .shelfHeader(let shelf, _, _, _): "[\(shelf.rawValue)]"
            default: nil
            }
        }
    }

    // MARK: threadGroups.ts

    struct Item: Equatable { var id: String; var group: String? }
    static func items(_ spec: String) -> [Item] {
        spec.split(separator: " ").map { part in
            let bits = part.split(separator: ":")
            return Item(id: String(bits[0]), group: bits.count > 1 ? String(bits[1]) : nil)
        }
    }
    static func grouping(_ i: Item) -> ThreadGroup? { i.group.map { ThreadGroup(id: $0, name: $0) } }

    @Test func membersGatherAtTheirHighestMember() {
        let list = Self.items("a b:g c d:g e:h f")
        #expect(ThreadGroups.adjacent(list, group: Self.grouping).map(\.id) == ["a", "b", "d", "c", "e", "f"])
        // Active lists the group blocks first, in that order (threadList.ts:266-272).
        #expect(ThreadGroups.adjacent(list, groupsFirst: true, group: Self.grouping).map(\.id) == ["b", "d", "e", "a", "c", "f"])
    }

    @Test func aPinnedMemberKeepsItsGroupInPinned() {
        var pinned = Self.items("p:g q")
        var active = Self.items("a b:g c:h d:g")
        ThreadGroups.placePinned(pinned: &pinned, active: &active, group: Self.grouping)
        #expect(pinned.map(\.id) == ["p", "q", "b", "d"])
        #expect(active.map(\.id) == ["a", "c"])
    }

    @Test func collapseKeysFlipFromEachSectionsStart() {
        #expect(!ThreadGroups.isCollapsed(.active, "g", toggled: []))
        #expect(ThreadGroups.isCollapsed(.snoozed, "g", toggled: []))
        #expect(ThreadGroups.isCollapsed(.active, "g", toggled: ["g"]))
        // Pinned and Active share the bare id; parked shelves scope theirs.
        #expect(ThreadGroups.isCollapsed(.pinned, "g", toggled: ["g"]))
        #expect(!ThreadGroups.isCollapsed(.settled, "g", toggled: ["settled:g"]))
        #expect(ThreadGroups.toggle(["g"], .active, "g") == [])
        #expect(ThreadGroups.toggle([], .snoozed, "g") == ["snoozed:g"])
        let full = (0..<200).map { "k\($0)" }
        #expect(ThreadGroups.toggle(full, .active, "new").count == 200)
        #expect(ThreadGroups.toggle(full, .active, "new").last == "new")
    }

    @Test func groupNamesAreCleaned() {
        #expect(ThreadGroup.name("  Docs\u{0007}work  ") == "Docs work")
        #expect(ThreadGroup.name("   ") == nil)
        #expect(ThreadGroup.name(String(repeating: "x", count: 90))?.count == 80)
    }

    @Test func groupDecodesAndEncodes() throws {
        let snapshot = Self.snapshot()
        let a1 = try #require(snapshot.threads.first { $0.id == "a1" })
        #expect(a1.group?.name == "Docs")
        #expect(a1.group?.icon?.objectValue?["color"] == .string("blue"))
        #expect(snapshot.threads.first { $0.id == "l1" }?.group == nil)
        #expect(ThreadGroup.json(nil) == .null)
        #expect(ThreadGroup.json(ThreadGroup(id: "x", name: "X")) == .object(["id": .string("x"), "name": .string("X")]))
    }

    @Test func listedGroupsSkipSettledOnesAndSortByName() {
        let snapshot = Self.snapshot(extra: ["b1": ["settledOverride": "settled"], "b2": ["settledOverride": "settled"]])
        #expect(ThreadGroups.listed(snapshot.threads).map(\.name) == ["Docs"])
        let both = Self.snapshot()
        #expect(ThreadGroups.listed(both.threads).map(\.name) == ["Docs", "Release"])
        // A group already holding every target is not offered.
        let a1 = both.threads.filter { $0.id == "a1" }
        #expect(ThreadGroups.joinable(both.threads, targets: a1).map(\.name) == ["Release"])
        #expect(ThreadGroups.match(" docs ", in: ThreadGroups.listed(both.threads))?.id == "g-docs")
    }

    @Test func pullRequestsCountOncePerGroup() {
        let pr: [String: Any] = ["projectId": "p1", "repository": "demo/repo", "number": 4, "url": "https://github.com/demo/repo/pull/4"]
        let snapshot = Self.snapshot(extra: ["a1": ["linkedPullRequest": pr], "a3": ["linkedPullRequest": pr]])
        #expect(ThreadGroups.pullRequestCount(snapshot.threads.filter { $0.group?.id == "g-docs" }) == 1)
    }

    // MARK: The list

    @Test func activeListsGroupBlocksFirstUnderTheirHeadings() {
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: Self.state(), nowMs: TimestampFormat.nowMs(P.referenceNow))
        let shown = Self.describe(items).prefix(9)
        #expect(Array(shown) == ["# Docs open 2", "  a1", "  a3 last", "# Release open 2", "  b1", "  b2 last", "l1", "l2", "[settled]"])
    }

    @Test func groupsOffOnTheirMachineListFlat() {
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: Self.state(groups: false), nowMs: TimestampFormat.nowMs(P.referenceNow))
        #expect(!items.contains { if case .groupHeader = $0 { true } else { false } })
        #expect(Self.describe(items).first == "l1")
    }

    @Test func aCollapsedGroupKeepsTheOpenThreadAndShowsItsMostUrgentStatus() {
        var state = Self.state(active: "b1")
        state.toggledGroupKeys = ["g-release"]
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        #expect(Self.describe(items).contains("# Release closed 2"))
        #expect(Self.describe(items).contains("  b1 last"))
        #expect(!Self.describe(items).contains { $0.contains("b2") })
        let header = items.compactMap { if case .groupHeader(let h) = $0, h.groupId == "g-release" { h } else { nil } }.first
        // b2 waits on input, which outranks b1's work (SidebarThreadGroup.tsx:64-100).
        #expect(header?.status == .input)
        #expect(header?.active == true)
    }

    @Test func groupedThreadsNeverWaitInWorking() {
        var state = Self.state()
        state.workingShelfEnabled = true
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        let working = items.compactMap { if case .row(let r) = $0, r.section == .working { r.id } else { nil } }
        #expect(!working.contains("b1"))
    }

    @Test func aPinnedMemberPullsItsGroupIntoPinned() {
        let snapshot = Self.snapshot(extra: ["a3": ["pinnedAt": P.iso(100)]])
        let items = SidebarListBuilder.items(snapshot: snapshot, state: Self.state(), nowMs: TimestampFormat.nowMs(P.referenceNow))
        let rows = items.compactMap { if case .row(let r) = $0 { (r.id.rawValue, r.section) } else { nil } }
        #expect(rows.first { $0.0 == "a1" }?.1 == .pinned)
        #expect(Self.describe(items).prefix(3) == ["# Docs open 2", "  a3", "  a1 last"])
    }

    @Test func snoozedGroupsStartCollapsedAndShareTheirWake() {
        let wake = ["snoozedUntil": P.iso(-90), "snoozedAt": P.iso(60)]
        var state = Self.state()
        state.snoozedExpanded = true
        // Docs, since a running or waiting thread never reads as snoozed.
        let snapshot = Self.snapshot(extra: ["a1": wake, "a3": wake])
        let items = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        let header = items.compactMap { if case .groupHeader(let h) = $0, h.section == .snoozed { h } else { nil } }.first
        #expect(header?.collapsed == true)
        #expect(header?.sharedWakeLabel != nil)
        state.toggledGroupKeys = ["snoozed:g-docs"]
        let open = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        let rows = open.compactMap { if case .row(let r) = $0, r.section == .snoozed { r } else { nil } }
        #expect(rows.count == 2)
        // The heading carries the shared wake, so the rows drop theirs.
        #expect(rows.allSatisfy { $0.snoozeLabel == nil })
    }

    @Test func foldersShowNoGroupHeadings() {
        var state = Self.state()
        state.boringSidebarEnabled = true
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        #expect(!items.contains { if case .groupHeader = $0 { true } else { false } })
    }

    @Test func redesignListsEachGroupAsASectionAboveTheProjects() {
        var state = Self.state()
        state.dither = true
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        let firstProject = items.firstIndex { if case .projectHeader = $0 { true } else { false } } ?? items.count
        let lastGroup = items.lastIndex { if case .groupHeader = $0 { true } else { false } } ?? -1
        #expect(lastGroup >= 0 && lastGroup < firstProject)
        let members = items.compactMap { if case .row(let r) = $0, r.groupOutline != nil { r } else { nil } }
        #expect(members.count == 4 && members.allSatisfy(\.inProjectSection))
    }

    /// Redesign's drop line: a thread joins an Active group dropped in its section and leaves it dropped in its
    /// project's; the group's rows never count as Pinned's.
    @Test func redesignDropsJoinAndLeaveGroups() throws {
        var state = Self.state()
        state.dither = true
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        var y: CGFloat = 0
        let tops = items.map { item in defer { y += item.height + SidebarListView.gap }; return y }
        func at(_ id: String) -> Int { items.firstIndex { if case .row(let r) = $0 { r.id.rawValue == id } else { false } }! }
        let demo = try #require(items.lazy.compactMap { if case .projectHeader(let h) = $0, h.label == "demo-repo" { h.key } else { nil } }.first)
        let sections = SidebarDitherDropPlanner.sections(items)
        #expect(sections.compactMap(\.group) == ["g-docs", "g-release"])
        #expect(sections.first { $0.group == "g-docs" }?.rows == [at("a1"), at("a3")])

        // l1 onto the line above a3: it joins Docs between its members.
        let join = try #require(SidebarDitherDropPlanner.threadDrop(items: items, tops: tops, dragged: "l1", ownSection: demo, y: tops[at("a3")] + 4))
        guard case .thread(let joined) = join.action else { Issue.record("not a thread drop"); return }
        #expect(joined.group == "g-docs")
        #expect(Array(joined.activeOrder.prefix(3)) == ["a1", "l1", "a3"])
        // a1 onto the line above l2, in its project's section: it leaves Docs.
        let leave = try #require(SidebarDitherDropPlanner.threadDrop(items: items, tops: tops, dragged: "a1", ownSection: demo, y: tops[at("l2")] + 4))
        guard case .thread(let left) = leave.action else { Issue.record("not a thread drop"); return }
        #expect(left.group == nil)
        // a3 back on its own place in Docs: nothing.
        #expect(SidebarDitherDropPlanner.threadDrop(items: items, tops: tops, dragged: "a3", ownSection: demo, y: tops[at("a3")] + 4) == nil)
    }

    @Test func tintTakesTheIconsColor() {
        var state = Self.state()
        state.groupTint = true
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: state, nowMs: TimestampFormat.nowMs(P.referenceNow))
        let headers = items.compactMap { if case .groupHeader(let h) = $0 { h } else { nil } }
        #expect(headers.first { $0.name == "Docs" }?.tint == "blue")
        // No icon, no tint (projectIconColors.ts:155-160).
        #expect(headers.first { $0.name == "Release" }?.tint == nil)
        #expect(SidebarListBuilder.groupTintColor(.object(["kind": .string("emoji"), "emoji": .string("📚")])) == nil)
    }

    @Test func cachedBuildsMatchFreshOnesWhenAGroupChanges() {
        let cache = SidebarListCache()
        let now = TimestampFormat.nowMs(P.referenceNow)
        let state = Self.state()
        var snapshot = Self.snapshot()
        _ = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: cache)
        // l2 joins Docs: the cache must place it under the heading, as a fresh build does.
        let i = snapshot.threads.firstIndex { $0.id == "l2" }!
        snapshot.threads[i].group = ThreadGroup(id: "g-docs", name: "Docs")
        cache.noteChanges(["l2"])
        #expect(cache.patch(snapshot: snapshot, state: state, nowMs: now) == nil)
        let cached = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now, cache: cache)
        let fresh = SidebarListBuilder.items(snapshot: snapshot, state: state, nowMs: now)
        #expect(cached == fresh)
        #expect(Self.describe(cached).prefix(4) == ["# Docs open 3", "  a1", "  l2", "  a3 last"])
    }

    @Test func memberRowsAreOutlineRows() {
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: Self.state(), nowMs: TimestampFormat.nowMs(P.referenceNow))
        let member = items.first { if case .row(let r) = $0 { r.id == "a1" } else { false } }!
        #expect(member.kind == .slim)
        #expect(member.height == 54)
        let header = items.first { if case .groupHeader = $0 { true } else { false } }!
        #expect(header.height == 36)
    }

    /// An `outline` row dims its project icon only when settled (6316 SidebarThreadRow.tsx:1552-1562); a slim row
    /// dims it whenever the thread isn't open.
    @Test func aReadMemberKeepsItsProjectIconInColor() throws {
        let items = SidebarListBuilder.items(snapshot: Self.snapshot(), state: Self.state(active: "b2"), nowMs: TimestampFormat.nowMs(P.referenceNow))
        let member = try #require(items.first { if case .row(let r) = $0 { r.id == "a1" } else { false } })
        guard case .row(let model) = member else { return }
        #expect(model.action != .unsettle && !model.isActive && model.groupOutline != nil)
        let row = SidebarSlimRowView(frame: NSRect(x: 0, y: 0, width: 240, height: member.height))
        row.configure(member)
        #expect(!row.monogram.dimmed)
        var loose = model
        loose.groupOutline = nil
        let slim = SidebarSlimRowView(frame: NSRect(x: 0, y: 0, width: 240, height: member.height))
        slim.configure(.row(loose))
        #expect(slim.monogram.dimmed)
    }
}
