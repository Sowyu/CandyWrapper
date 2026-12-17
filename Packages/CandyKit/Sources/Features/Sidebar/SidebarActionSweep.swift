import AppKit
import T3Protocol
import T3Store

/// The action sweep (6347 Sidebar.tsx:2164-2224, #14768, #53972): a settle, un-settle or wake button pressed and
/// dragged applies its action to every row between the press and the pointer that sits in the pressed row's section.
/// The covered rows take the selected fill and show the verb; leaving the list sideways drops the sweep, and a
/// release there applies nothing.
extension SidebarListView {
    /// `resolveSidebarSweepKeys` (Sidebar.logic.ts:481-491 at 6347).
    /// The pull request list's close sweep uses it too.
    nonisolated static func sweepIds<Key: Equatable>(_ order: [Key], from origin: Key, to target: Key,
                                                     canApply: (Key) -> Bool) -> [Key] {
        guard let a = order.firstIndex(of: origin), let b = order.firstIndex(of: target) else { return [] }
        return order[min(a, b)...max(a, b)].filter(canApply)
    }

    /// `sidebarThreadKeyAtY` (Sidebar.logic.ts:493-502): the last thread row starting at or above `y`, with `y` held
    /// inside the visible part of the list.
    func sweepRow(atY y: CGFloat) -> ThreadId? {
        let shown = visibleRect
        let y = shown.isEmpty ? y : min(max(y, shown.minY), shown.maxY - 1)
        var id: ThreadId?
        for (i, item) in items.enumerated() {
            guard case .row(let r) = item else { continue }
            if id != nil, tops[i] > y { break }
            id = r.id
        }
        return id
    }

    func beginActionSweep(_ row: SidebarRowBase, event: NSEvent) {
        guard case .row(let origin)? = row.item, let window else { return }
        closeHoverCard()
        let action = origin.action
        let verb: SidebarDropVerb = switch action {
        case .settle: .settle
        case .unsettle: .unsettle
        case .unsnooze: .wake
        }
        func rows() -> [SidebarRowModel] { items.compactMap { if case .row(let r) = $0 { r } else { nil } } }
        var swept: [ThreadId] = []
        var target: ThreadId?
        func show(_ ids: [ThreadId]) {
            swept = ids
            let set = Set(ids)
            for view in visible.values {
                guard case .row(let r)? = view.item else { continue }
                view.lift = set.contains(r.id) ? SidebarRowBase.Lift(verb: verb, overPinned: false, sweep: true) : nil
            }
        }
        func canApply(_ all: [SidebarRowModel]) -> (ThreadId) -> Bool {
            let sections = Dictionary(all.map { ($0.id, $0.section) }, uniquingKeysWith: { a, _ in a })
            return { sections[$0] == origin.section }
        }
        func move(_ windowPoint: NSPoint) {
            let p = convert(windowPoint, from: nil)
            // Leaving the list backs out of the press (#53972).
            if p.x < bounds.minX || p.x > bounds.maxX {
                target = nil
                if !swept.isEmpty { show([]) }
                return
            }
            guard let key = sweepRow(atY: p.y), key != target else { return }
            target = key
            let all = rows()
            show(Self.sweepIds(all.map(\.id), from: origin.id, to: key, canApply: canApply(all)))
        }
        // `onStart: sweepTo(originKey)`.
        target = origin.id
        show([origin.id])
        move(event.locationInWindow)
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { e, stop in
            guard let e else { return }
            if e.type == .leftMouseDragged { return move(e.locationInWindow) }
            stop.pointee = true
            let p = convert(e.locationInWindow, from: nil)
            let ids = p.x < bounds.minX || p.x > bounds.maxX ? [] : swept.filter(canApply(rows()))
            show([])
            for id in ids {
                switch action {
                case .settle: rowActions.settle(id)
                case .unsettle: rowActions.unsettle(id)
                case .unsnooze: rowActions.unsnooze(id)
                }
            }
        }
    }
}
