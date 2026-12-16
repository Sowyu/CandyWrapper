import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// A group heading's drag (6316 SidebarThreadGroup.tsx:297-345, Sidebar.tsx:2279-2340): the heading lifts like a
/// thread row and its member rows follow it in the same frame; the other units of its section open the slot. It
/// moves only within its section (`SidebarGroupSort`). Leaving the list sideways drags the members as thread context.
struct SidebarGroupDrag {
    var header: SidebarGroupHeaderModel
    var units: [SidebarGroupSort.Unit] = []
    /// The lifted unit's index in `units`.
    var from = 0
    /// The slot among the other units the preview shows it in; -1 until the plan first reads the list.
    var slot = -1
    var drop: SidebarGroupSort.Drop?
    /// The member rows' keys, which ride with the heading.
    var memberKeys: [String] { header.memberIds.map { "thread:\($0.rawValue)" } }
}

extension SidebarListView {
    /// A press on a group heading moved `dragDistance`. Only a heading whose every member can be arranged lifts
    /// (`draggable`, Sidebar.tsx:4070-4076); a drag starting elsewhere goes on as thread context.
    func beginGroupHeadingDrag(_ row: SidebarRowBase, _ h: SidebarGroupHeaderModel, event: NSEvent, press: NSPoint) {
        guard sort == nil, !h.memberIds.isEmpty, let i = indexByKey[h.key] else { return }
        closeHoverCard()
        let sortable = (h.section == .pinned || h.section == .active) && canSortGroup?(h) == true
        let item = NSPasteboardItem()
        item.setString(h.memberIds.map(\.rawValue).joined(separator: "\n"), forType: .sidebarThreads)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let ghostView = SidebarThreadDragGhostView(title: h.name.isEmpty ? "Thread" : h.name, count: h.memberIds.count)
        ghostView.appearance = effectiveAppearance
        let ghost = ghostView.image()
        let point = convert(event.locationInWindow, from: nil)
        let size = ghost.size
        dragging.setDraggingFrame(NSRect(x: point.x + 12, y: point.y + 12, width: size.width, height: size.height),
                                  contents: sortable ? NSImage(size: size, flipped: false) { _ in true } : ghost)
        let session = beginDraggingSession(with: [dragging], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        let s = SidebarSortSession(id: h.memberIds[0], key: h.key, section: h.section, grabOffset: convert(press, from: nil).y - tops[i],
                                   sortable: sortable, session: session, ghost: ghost)
        s.outside = !sortable
        s.group = SidebarGroupDrag(header: h)
        sort = s
        guard sortable else { return }
        let escape = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard self != nil else { return timer.invalidate() }
            MainActor.assumeIsolated {
                if CGEventSource.keyState(.combinedSessionState, key: 53) { self?.cancelSort() }
            }
        }
        RunLoop.main.add(escape, forMode: .common)
        s.escape = escape
        rebuildSortPlan(animated: false)
        moveSort(to: event.locationInWindow)
    }

    /// The section's units at rest. A heading that left the list (another client moved the group) ends the sort.
    func rebuildGroupPlan(animated: Bool) {
        guard let s = sort, var g = s.group else { return }
        g.units = SidebarGroupSort.units(items, section: g.header.section)
        guard let from = g.units.firstIndex(where: { $0.groupId == g.header.groupId }) else {
            s.lost = true
            s.outside = true
            g.drop = nil
            s.group = g
            placeGroup(animated: animated)
            return
        }
        g.from = from
        if !SidebarGroupSort.slots(g.units, from: from, section: g.header.section).contains(g.slot) { g.slot = from }
        g.drop = SidebarGroupSort.drop(g.units, from: from, to: g.slot, section: g.header.section)
        s.group = g
        for key in [s.key] + g.memberKeys { visible[key]?.layer?.zPosition = 10 }
        placeGroup(animated: animated)
    }

    /// The span of a unit's rows at rest, from its heading's top to its last row's bottom.
    private func span(_ unit: SidebarGroupSort.Unit) -> CGFloat {
        guard let first = unit.rows.first, let last = unit.rows.last else { return 0 }
        return tops[last] + items[last].height - tops[first]
    }

    /// The lifted heading follows the pointer inside the list; the slot is the place among the other units its
    /// middle has passed, held to the slots the section allows.
    func moveGroup(_ lifted: NSView, pointer p: NSPoint) {
        guard let s = sort, var g = s.group, g.units.indices.contains(g.from) else { return }
        let block = g.units[g.from]
        let rect = visibleRect
        var top = p.y - s.grabOffset
        top = min(max(top, rect.minY), rect.maxY - lifted.frame.height)
        lifted.layer?.removeAllAnimations()
        lifted.frame.origin.y = top
        let center = top + span(block) / 2
        let rest = g.units.enumerated().filter { $0.offset != g.from }.map(\.element)
        let slots = SidebarGroupSort.slots(g.units, from: g.from, section: g.header.section)
        var slot = rest.reduce(0) { n, unit in tops[unit.rows[0]] + span(unit) / 2 < center ? n + 1 : n }
        slot = min(max(slot, slots.lowerBound), slots.upperBound)
        // The slot counts units without the lifted one, so its own place is `from`.
        if slot != g.slot {
            g.slot = slot
            g.drop = SidebarGroupSort.drop(g.units, from: g.from, to: slot, section: g.header.section)
            if g.drop != nil { Haptics.tap(.alignment) }
            s.group = g
            placeGroup(animated: true)
        } else {
            placeMembers(headingTop: top)
        }
    }

    /// The members sit under the lifted heading as they do at rest (the heading publishes its offset to them).
    private func placeMembers(headingTop: CGFloat) {
        guard let s = sort, let g = s.group, g.units.indices.contains(g.from) else { return }
        let block = g.units[g.from]
        let base = tops[block.rows[0]]
        for row in block.rows.dropFirst() {
            guard let view = visible[items[row].key] else { continue }
            view.layer?.removeAllAnimations()
            view.layer?.zPosition = 10
            view.frame.origin.y = headingTop + tops[row] - base
        }
    }

    /// Every unit of the section where the preview puts it; the lifted block stays with the pointer. Outside the
    /// list, or with no unit to move, everything rests.
    func placeGroup(animated: Bool) {
        guard let s = sort, let g = s.group else { return }
        let animate = animated && !Motion.reduced
        var wanted: [Int: CGFloat] = [:]
        if !s.outside, g.units.indices.contains(g.from), let first = g.units.first?.rows.first {
            var order = g.units
            let block = order.remove(at: g.from)
            order.insert(block, at: min(g.slot, order.count))
            var y = tops[first]
            for unit in order {
                let base = tops[unit.rows[0]]
                if unit != block { for row in unit.rows { wanted[row] = y + tops[row] - base } }
                y += span(unit) + Self.gap
            }
        }
        for (key, view) in visible {
            guard let i = indexByKey[key] else { continue }
            if key == s.key || g.memberKeys.contains(key) {
                guard s.outside else { continue }
                let rest = frame(at: i)
                if view.frame.minY != rest.minY {
                    let from = view.frame.minY - rest.minY
                    view.frame = rest
                    if animate { slide(view, from: from) }
                }
                view.layer?.zPosition = 0
                continue
            }
            let y = wanted[i] ?? tops[i]
            if view.frame.minY != y {
                let from = view.frame.minY - y
                view.frame.origin.y = y
                if animate { slide(view, from: from) }
            }
        }
        if !s.outside, let heading = visible[s.key] { placeMembers(headingTop: heading.frame.minY) }
    }
}
