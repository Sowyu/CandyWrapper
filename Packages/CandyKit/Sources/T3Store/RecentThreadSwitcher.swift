import Foundation

/// Ctrl+Tab's recent threads (6316 #36480, web/components/recentThreads/recentThreadSwitcher.logic.ts and
/// recentThreadVisits.logic.ts): a tap flips to the previous thread, a hold shows the list, releasing Ctrl opens.
public enum RecentThreadSwitcher {
    public static let nextCommand = "thread.recent.next"
    public static let previousCommand = "thread.recent.previous"
    /// `SHOW_DELAY_MS`: Ctrl held this long shows the list.
    public static let showDelayMs = 200
    /// `RECENT_THREAD_LIMIT`.
    public static let limit = 10

    public struct Open: Equatable, Sendable {
        public var order: [String]
        public var highlight: Int
        public var shown: Bool
        /// The first row is not the thread on screen, so it may be picked.
        public var covered: Bool
    }

    public enum Event: Equatable, Sendable {
        case tab(backwards: Bool), show, commit, choose(Int), cancel
    }

    public struct Result: Equatable, Sendable {
        public var state: Open?
        public var switchTo: String?
        static let closed = Result(state: nil, switchTo: nil)
    }

    public struct Options: Equatable, Sendable {
        public var backwards: Bool
        public var covered: Bool
        /// This window's own visits at the head of `order`.
        public var ownCount: Int
        public init(backwards: Bool, covered: Bool, ownCount: Int) {
            self.backwards = backwards; self.covered = covered; self.ownCount = ownCount
        }
    }

    /// `openSwitcher`: forward highlights the previous thread; backward the oldest of this window's visits, else the
    /// last row; a covered first row is highlighted itself.
    public static func open(_ order: [String], _ o: Options) -> Result {
        if order.isEmpty || (order.count == 1 && !o.covered) { return .closed }
        let highlight = o.covered ? 0 : o.backwards ? (o.ownCount >= 2 ? o.ownCount - 1 : order.count - 1) : 1
        return Result(state: Open(order: order, highlight: highlight, shown: false, covered: o.covered), switchTo: nil)
    }

    /// `tapTarget`: where a tap without holding goes.
    public static func tapTarget(_ order: [String], _ o: Options) -> String? {
        guard let state = open(order, o).state else { return nil }
        return update(state, .commit).switchTo
    }

    /// `updateSwitcher`.
    public static func update(_ state: Open, _ event: Event) -> Result {
        let count = state.order.count
        switch event {
        case .tab(let backwards):
            var next = state
            next.highlight = (state.highlight + (backwards ? -1 : 1) + count) % count
            next.shown = true
            return Result(state: next, switchTo: nil)
        case .show:
            var next = state
            next.shown = true
            return Result(state: next, switchTo: nil)
        case .commit: return choose(state, state.highlight)
        case .choose(let i): return choose(state, i)
        case .cancel: return .closed
        }
    }

    private static func choose(_ state: Open, _ index: Int) -> Result {
        guard state.order.indices.contains(index), index != 0 || state.covered else { return .closed }
        return Result(state: nil, switchTo: state.order[index])
    }

    /// `switcherKeyEvent`: a key-down while the list is open. `key` is "Escape", "Tab", "Enter" or anything else.
    public static func keyEvent(key: String, ctrl: Bool, shift: Bool, command: String?) -> Event? {
        if key == "Escape" { return .cancel }
        // Ctrl's key-up was missed, such as when it was released over another window.
        if !ctrl { return .commit }
        if command == nextCommand { return .tab(backwards: false) }
        if command == previousCommand { return .tab(backwards: true) }
        if key == "Tab" { return .tab(backwards: shift) }
        if key == "Enter" { return .commit }
        return nil
    }

    /// `recentThreadList`: this window's visits first, never cut, then the most recently used threads up to the limit.
    public static func list(visits: [String], visible: Set<String>, fill: () -> [(key: String, recentUse: Double)]) -> (keys: [String], ownCount: Int) {
        var keys = visits.filter(visible.contains)
        let own = keys.count
        if own >= limit { return (keys, own) }
        var seen = Set(keys)
        for c in fill().sorted(by: { $0.recentUse > $1.recentUse }) {
            if keys.count >= limit { break }
            if seen.contains(c.key) || !visible.contains(c.key) { continue }
            seen.insert(c.key)
            keys.append(c.key)
        }
        return (keys, own)
    }

    /// `recordThreadVisit`: most recent first, in memory, per window.
    public static func record(_ key: String, in visits: [String]) -> [String] {
        [key] + visits.filter { $0 != key }
    }
}
