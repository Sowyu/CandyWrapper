import DesignSystem
import T3Protocol

/// The sidebar links a person can hide, Settings > General > Sidebar > Navigation entries
/// (6316 packages/client-runtime/src/navigationEntries.ts, settings/SidebarNavigationSettings.tsx, #45136).
/// Client setting `hiddenNavigationEntries`, per device like T3's `t3code.hiddenNavigationEntries`.
public enum NavigationEntries {
    public static let all: [(id: String, label: String, icon: IconName)] = [
        ("pullRequests", "Pull requests", .gitPullRequestArrow), ("issues", "Issues", .circleDot), ("usage", "Usage", .chartNoAxesColumn),
    ]

    /// The hidden ids, in the order they were hidden, ignoring values this client doesn't know.
    public static func hidden(_ settings: ClientSettings) -> [String] {
        guard case .array(let values) = settings["hiddenNavigationEntries"] else { return [] }
        let known = Set(all.map(\.id))
        return values.compactMap { $0.stringValue }.filter(known.contains)
    }

    public static func isShown(_ id: String, _ settings: ClientSettings) -> Bool { !hidden(settings).contains(id) }

    /// The patch that shows or hides one entry.
    public static func toggle(_ id: String, shown: Bool, _ settings: ClientSettings) -> [String: JSONValue] {
        var next = hidden(settings).filter { $0 != id }
        if !shown { next.append(id) }
        return ["hiddenNavigationEntries": .array(next.map(JSONValue.string))]
    }

    /// The trigger's "1 of 3 on".
    public static func summary(_ settings: ClientSettings) -> String { "\(all.count - hidden(settings).count) of \(all.count) on" }
}
