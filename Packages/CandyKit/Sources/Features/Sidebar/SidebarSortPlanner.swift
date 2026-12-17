import CoreGraphics
import T3Protocol
import T3Store

/// The thread list as T3's sortable sees it (6316 Sidebar.logic.ts:212-253): thread rows, group headings and the
/// structural markers. Markers are zero height at rest; during a drag the boundaries open 24pt for their labels
/// and an empty section's placeholder opens a 36pt target.
enum SidebarSortMarker: Sendable {
    /// The top boundary, also the landing target when there are no pins.
    case pinnedHeader
    /// The boundary between pinned and active rows.
    case pinnedDivider
    case activePlaceholder
    case workingHeader
    case snoozedHeader
    case settledHeader
    case settledPlaceholder

    var isShelfHeader: Bool { self == .workingHeader || self == .snoozedHeader || self == .settledHeader }
    var isBoundary: Bool { self == .pinnedHeader || self == .pinnedDivider }
    var isPlaceholder: Bool { self == .activePlaceholder || self == .settledPlaceholder }
}

/// `SidebarListItem`. A thread under a group heading carries the group's id; a member of a collapsed group keeps
/// its place in the order and draws no row (`hidden`).
enum SidebarSortItem: Equatable, Sendable {
    case thread(ThreadId, SidebarSection, group: String? = nil, hidden: Bool = false)
    /// A group's heading. Its members follow it.
    case group(String, SidebarSection, collapsed: Bool = false)
    case marker(SidebarSortMarker)

    var threadId: ThreadId? { if case .thread(let id, _, _, _) = self { id } else { nil } }
    var marker: SidebarSortMarker? { if case .marker(let m) = self { m } else { nil } }
    var isHeading: Bool { if case .group = self { true } else { false } }
    var isHidden: Bool { if case .thread(_, _, _, true) = self { true } else { false } }
    /// The thread's group, or the heading's.
    var groupId: String? {
        switch self {
        case .thread(_, _, let g, _): g
        case .group(let g, _, _): g
        case .marker: nil
        }
    }
    /// An ungrouped thread.
    var isLoose: Bool { if case .thread(_, _, nil, _) = self { true } else { false } }

    /// `sidebarListItemId`: the list's own row keys, so a heading is keyed per section.
    var key: String {
        switch self {
        case .thread(let id, _, _, _): "thread:\(id.rawValue)"
        case .group(let g, let s, _): "group:\(s.rawValue):\(g)"
        case .marker(let m): "marker:\(m)"
        }
    }

    func inGroup(_ group: String?) -> Bool {
        if case .thread(_, _, let g?, _) = self { g == group } else { false }
    }
}

/// `SidebarDropTarget`: the destination section and the manual orders after the move.
public struct SidebarDropTarget: Equatable, Sendable {
    public struct Bounds: Equatable, Sendable {
        public var before: ThreadId?
        public var after: ThreadId?
    }

    public var section: SidebarSection
    public var pinnedOrder: [ThreadId]
    public var activeOrder: [ThreadId]
    /// The headings and threads of the target section, by row key, in the order the drop gives them.
    var rows: [String] = []
    /// The group the dropped thread ends in.
    public var group: String?
    /// The threads whose order keys bound the dropped row. Set when the target section lists a group: a group takes
    /// the place of its first member, so the rows next to the drop are not always the bounds.
    public var bounds: Bounds?
    /// The member that becomes first in the dragged thread's group once the thread moves.
    public var heir: ThreadId?
    /// The members that list above the dropped thread in the group it ends in, in order.
    public var above: [ThreadId]?
    /// The row keeps its place and its group, so the drop changes nothing.
    public var stays = false

    public init(section: SidebarSection, pinnedOrder: [ThreadId], activeOrder: [ThreadId]) {
        self.section = section; self.pinnedOrder = pinnedOrder; self.activeOrder = activeOrder
    }
}

/// `SidebarDropVerb` (Sidebar.logic.ts:257-276): what a drop does, shown on the lifted row.
public enum SidebarDropVerb: Sendable {
    case pin, unpin, settle, unsettle, wake

    public static func resolve(from: SidebarSection, to: SidebarSection?) -> SidebarDropVerb? {
        guard let to, to != from, to != .working, to != .snoozed else { return nil }
        if to == .pinned { return .pin }
        if to == .settled { return .settle }
        if from == .pinned { return .unpin }
        if from == .settled { return .unsettle }
        return .wake
    }

    var title: String {
        switch self {
        case .pin: "Pin"
        case .unpin: "Unpin"
        case .settle: "Settle"
        case .unsettle: "Un-settle"
        case .wake: "Wake"
        }
    }
}

enum SidebarSortPlanner {
    /// `SIDEBAR_DRAG_LABEL_HEIGHT`: room each pinned boundary opens for its label while dragging.
    static let labelHeight: CGFloat = 24
    static let cardHeight: CGFloat = 82
    static let slimHeight: CGFloat = 36

    /// `sidebarListItems` (6316 Sidebar.tsx:2406-2470) from the rendered list: indices into `list` for each
    /// sortable item, nil for markers and the hidden members of a collapsed group, which have no row of their own.
    static func items(_ list: [SidebarItem]) -> (items: [SidebarSortItem], rows: [Int?]) {
        var items: [SidebarSortItem] = [], rows: [Int?] = []
        func add(_ item: SidebarSortItem, _ row: Int?) { items.append(item); rows.append(row) }
        var hasGroups = false
        let threads = list.indices.filter {
            switch list[$0] {
            case .row, .shelfHeader: return true
            case .groupHeader: hasGroups = true; return true
            default: return false
            }
        }
        guard !threads.isEmpty else { return ([], []) }
        // A heading lists all its section's members, collapsed ones included; the rows that draw follow it.
        var memberRow: [ThreadId: Int] = [:]
        if hasGroups {
            for i in threads { if case .row(let r) = list[i], r.groupOutline != nil { memberRow[r.id] = i } }
        }
        var listed = Set<ThreadId>()
        add(.marker(.pinnedHeader), nil)
        var dividerAdded = false
        func divider() {
            guard !dividerAdded else { return }
            dividerAdded = true
            add(.marker(.pinnedDivider), nil)
            add(.marker(.activePlaceholder), nil)
        }
        for i in threads {
            switch list[i] {
            case .row(let r):
                if hasGroups, listed.contains(r.id) { continue }
                if r.section != .pinned { divider() }
                add(.thread(r.id, r.section, group: r.groupOutline?.groupId), i)
            case .groupHeader(let h):
                if h.section != .pinned { divider() }
                add(.group(h.groupId, h.section, collapsed: h.collapsed), i)
                for id in h.memberIds {
                    let row = memberRow[id]
                    add(.thread(id, h.section, group: h.groupId, hidden: row == nil), row)
                    listed.insert(id)
                }
            case .shelfHeader(let shelf, _, _, _):
                divider()
                switch shelf {
                case .working: add(.marker(.workingHeader), i)
                case .snoozed: add(.marker(.snoozedHeader), i)
                case .settled: add(.marker(.settledHeader), i); add(.marker(.settledPlaceholder), nil)
                }
            default: break
            }
        }
        divider()
        return (items, rows)
    }

    /// `sectionAtSidebarSlot`: the section a slot belongs to, read off the markers above it.
    static func section(at index: Int, in items: [SidebarSortItem]) -> SidebarSection {
        var section = SidebarSection.pinned
        for item in items.prefix(index) {
            switch item.marker {
            case .pinnedDivider?: section = .active
            case .workingHeader?: section = .working
            case .snoozedHeader?: section = .snoozed
            case .settledHeader?: section = .settled
            default: break
            }
        }
        return section
    }

    /// `resolveSidebarDropTarget` (6316 Sidebar.logic.ts:297-460) for a thread row. A thread dropped under a group's
    /// heading or between its members joins the group; dropped anywhere else in Pinned or Active, it leaves its group.
    /// In Active, groups list above ungrouped threads, so a drop across that line returns nil. A heading's own drag
    /// is `SidebarGroupSort`'s.
    static func target(_ items: [SidebarSortItem], active: Int, over: Int) -> SidebarDropTarget? {
        guard items.indices.contains(active), items.indices.contains(over),
              case .thread(_, _, let own, _) = items[active] else { return nil }
        func item(_ list: [SidebarSortItem], _ i: Int) -> SidebarSortItem? { list.indices.contains(i) ? list[i] : nil }
        var rest = items
        let lifted = rest.remove(at: active)
        let down = over > active
        var at = over
        switch items[over] {
        case .group(let g, _, let collapsed) where !down:
            // A collapsed heading takes the drop, whichever member the open thread leaves visible.
            if collapsed || item(items, over + 1)?.inGroup(g) != true { at += 1 }
        case .thread(_, _, let g?, _) where down:
            // Below a collapsed group's visible row, the drop lands past the rows it hides.
            while item(rest, at)?.isHidden == true && item(rest, at)?.inGroup(g) == true { at += 1 }
        default: break
        }
        at = min(at, rest.count)
        var moved = rest
        moved.insert(lifted, at: at)
        let section = section(at: at, in: moved)
        guard section != .working, section != .snoozed else { return nil }

        var pinnedOrder: [ThreadId] = [], activeOrder: [ThreadId] = []
        var pinnedRows: [String] = [], activeRows: [String] = []
        var listsGroup = own != nil
        var current = SidebarSection.pinned
        loop: for entry in moved {
            switch entry {
            case .marker(.pinnedDivider): current = .active
            case .marker(let m) where m.isShelfHeader: break loop
            case .marker: break
            case .thread(let id, _, _, _):
                if current == .pinned { pinnedRows.append(entry.key); pinnedOrder.append(id) }
                else { activeRows.append(entry.key); activeOrder.append(id) }
            case .group:
                if current == .pinned { pinnedRows.append(entry.key) } else { activeRows.append(entry.key) }
                if current == section { listsGroup = true }
            }
        }
        let before = item(moved, at - 1), after = item(moved, at + 1)
        let group: String?
        if section == .settled || over == active {
            group = own
        } else if case .group(let g, _, _)? = before {
            group = g
        } else if case .thread(_, _, let g?, _)? = before, after?.inGroup(g) == true || g == own {
            group = g
        } else {
            group = nil
        }
        // The first row below the drop that still lists: a heading counts only while a member follows it.
        var below: SidebarSortItem?
        for i in (at + 1)..<max(at + 1, moved.count) {
            let entry = moved[i]
            switch entry {
            case .marker(let m): if !m.isPlaceholder { below = entry }
            case .thread: below = entry
            case .group(let g, _, _): if item(moved, i + 1)?.inGroup(g) == true { below = entry }
            }
            if below != nil { break }
        }
        // Active lists groups before ungrouped threads, so a row cannot land on the other side of that line.
        let crosses: Bool
        if group == nil {
            if let below, below.isHeading || (below.threadId != nil && !below.isLoose) { crosses = true } else { crosses = false }
        } else {
            crosses = before?.isLoose == true
        }
        if section == .active && crosses { return nil }

        // The first member of a row's unit: the row itself, or the first member of its group.
        func lead(_ index: Int, _ step: Int) -> ThreadId? {
            guard let entry = item(moved, index) else { return nil }
            if let m = entry.marker {
                // The Pinned label and the placeholders sit inside a section, before its rows. A drop on one still
                // has the section's first row as its bound; without it the keys sort last.
                return m == .pinnedHeader || m.isPlaceholder ? lead(index + step, step) : nil
            }
            // In Active, a unit is bounded only by units of its own kind.
            if section == .active && entry.isLoose == (group != nil) { return lead(index + step, step) }
            if entry.isLoose { return entry.threadId }
            let g = entry.groupId
            var first = index
            while item(moved, first - 1)?.inGroup(g) == true { first -= 1 }
            if entry.isHeading { first += 1 }
            // A heading that lost its only member to this drag has no unit.
            if let member = item(moved, first), member.inGroup(g) { return member.threadId }
            return lead(index + step, step)
        }
        let joins = group != nil
        var target = SidebarDropTarget(section: section, pinnedOrder: pinnedOrder, activeOrder: activeOrder)
        target.rows = section == .pinned ? pinnedRows : section == .active ? activeRows : []
        target.group = group
        if let own, case .group? = item(items, active - 1), let next = item(items, active + 1), next.inGroup(own),
           !(group == own && before?.isHeading == true) {
            target.heir = next.threadId
        }
        if joins {
            var top = at
            while item(moved, top - 1)?.inGroup(group) == true { top -= 1 }
            target.above = moved[top..<at].compactMap(\.threadId)
        }
        target.stays = at == active && group == own
        if listsGroup && section != .settled {
            let lower: ThreadId? = if joins, case .thread(let id, _, _, _)? = before { id } else { lead(at - (joins ? 2 : 1), -1) }
            let upper: ThreadId? = joins ? (after?.inGroup(group) == true ? after?.threadId : nil) : lead(at + 1, 1)
            target.bounds = .init(before: lower, after: upper)
        }
        return target
    }

    /// The parts of the list state the preview reads (`createSidebarSortingStrategy` inputs).
    struct Context: Equatable {
        var settledExpanded = false
        var settledVisibleCount = SidebarListBuilder.settledInitialCount
        var routeThreadId: ThreadId?
        var snoozedCount = 0
        /// Working beta: the inbox is time-ordered, so the lifted row previews at the top of the ungrouped rows.
        var activeTimeOrdered = false
        /// The time-ordered inbox's threads by return, newest first: a thread leaving its group within Active lands at
        /// its own time.
        var activeTimeOrder: [ThreadId] = []
    }

    /// `createSidebarSortingStrategy.project` (6316 Sidebar.drag.ts:180-370): each item's top in the preview of
    /// dropping `active` on `target`, nil for items the preview hides. `tops` and `heights` are the resting layout,
    /// markers and hidden members zero high.
    static func project(_ items: [SidebarSortItem], tops: [CGFloat], heights: [CGFloat], active: Int,
                        target: SidebarDropTarget, context: Context) -> [CGFloat?] {
        guard case .thread(let activeId, let activeSection, let activeGroup, _)? = items.indices.contains(active) ? items[active] : nil,
              let firstTop = tops.first else { return [] }
        var groups: [SidebarSection: [SidebarSortItem]] = [:]
        for entry in items {
            switch entry {
            case .marker: continue
            case .thread(let id, let section, _, let hidden):
                if id != activeId && !hidden { groups[section, default: []].append(entry) }
            case .group(let g, let section, _):
                // A heading whose last listed member is leaving has no row after the drop.
                let emptied = activeGroup == g && activeSection == section && target.group != g && !items.contains {
                    if case .thread(let other, let s, g?, _) = $0 { other != activeId && s == section } else { false }
                }
                if !emptied { groups[section, default: []].append(entry) }
            }
        }
        let lifted = SidebarSortItem.thread(activeId, target.section, group: activeGroup)
        let liftedKey = lifted.key
        switch target.section {
        case .pinned, .active:
            var group = groups[target.section] ?? []
            let at: Int
            if target.section == .active && context.activeTimeOrdered && target.group == nil {
                // The time-ordered inbox lists a returning thread first among the ungrouped ones; one that only leaves
                // its group keeps its time.
                if activeSection == .active, let rank = context.activeTimeOrder.firstIndex(of: activeId) {
                    let ranks = Dictionary(context.activeTimeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                    at = group.firstIndex { $0.isLoose && (ranks[$0.threadId!] ?? Int.max) > rank } ?? group.count
                } else {
                    at = group.firstIndex { $0.isLoose } ?? group.count
                }
            } else {
                // Pinned and Active keep the dragged position.
                let ranks = Dictionary(target.rows.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
                let rank = ranks[liftedKey] ?? Int.max
                at = group.firstIndex { (ranks[$0.key] ?? ($0.isHeading ? -1 : Int.max)) > rank } ?? group.count
            }
            group.insert(lifted, at: at)
            groups[target.section] = group
        case .settled:
            // Settled history orders by when work ended, so a thread settled now lands first.
            // ponytail: rendered settled rows stand in for the whole shelf; read sortSettledThreads if a hidden row matters
            groups[.settled] = [lifted] + (groups[.settled] ?? [])
        case .working, .snoozed: break
        }
        let settledOrder = groups[.settled] ?? []
        // The settled order names threads only, so a shelf with group headings keeps its rows as listed.
        if !settledOrder.contains(where: \.isHeading) {
            var settled = context.settledExpanded ? Array(settledOrder.prefix(context.settledVisibleCount)) : []
            if let route = context.routeThreadId, !settled.contains(where: { $0.threadId == route }),
               let routeRow = settledOrder.first(where: { $0.threadId == route }) {
                settled.append(routeRow)
            }
            groups[.settled] = settled
        }

        var projected: [SidebarSortItem] = []
        func section(_ s: SidebarSection, placeholder: SidebarSortMarker) {
            if let rows = groups[s], !rows.isEmpty { projected += rows } else { projected.append(.marker(placeholder)) }
        }
        projected.append(.marker(.pinnedHeader))
        projected += groups[.pinned] ?? []
        projected.append(.marker(.pinnedDivider))
        section(.active, placeholder: .activePlaceholder)
        if items.contains(.marker(.workingHeader)) {
            projected.append(.marker(.workingHeader))
            projected += groups[.working] ?? []
        }
        if !(groups[.snoozed] ?? []).isEmpty
            || ((activeSection != .snoozed || context.snoozedCount > 1) && items.contains(.marker(.snoozedHeader))) {
            projected.append(.marker(.snoozedHeader))
            projected += groups[.snoozed] ?? []
        }
        projected.append(.marker(.settledHeader))
        section(.settled, placeholder: .settledPlaceholder)

        var indexByKey: [String: Int] = [:]
        for (i, entry) in items.enumerated() { indexByKey[entry.key] = i }
        let projectedHeights = projected.map { entry -> CGFloat in
            switch entry {
            case .marker(let m) where m.isBoundary: return labelHeight
            case .marker(let m) where m.isPlaceholder: return slimHeight
            case .thread(let id, let s, let g, _) where id == activeId:
                // A row under a heading has its own height, which it keeps within its section.
                if g != nil { return s == activeSection ? heights[active] : slimHeight }
                return s == .pinned || s == .active || s == .working ? cardHeight : slimHeight
            default: return indexByKey[entry.key].map { heights[$0] } ?? slimHeight
            }
        }
        // The shelf's auto margin gives room to the labels and resized rows, keeping the shelves at
        // their measured bottom.
        var shelfSpace: CGFloat = 0
        if let firstShelf = items.firstIndex(where: { $0.marker?.isShelfHeader == true }), firstShelf > 0,
           tops[firstShelf] > tops[firstShelf - 1] + heights[firstShelf - 1] + 1, let lastTop = tops.last, let lastHeight = heights.last {
            shelfSpace = max(0, lastTop + lastHeight - firstTop - (projectedHeights.reduce(0) { $0 + $1 + 1 } - 1))
        }
        var result = [CGFloat?](repeating: nil, count: items.count)
        var top = firstTop
        for (p, entry) in projected.enumerated() {
            if entry.marker?.isShelfHeader == true { top += shelfSpace; shelfSpace = 0 }
            if let i = indexByKey[entry.key] { result[i] = top }
            top += projectedHeights[p] + 1
        }
        result[active] = tops[active]
        return result
    }
}

extension SidebarSortItem: Hashable {}
extension SidebarSortMarker: Hashable {}
