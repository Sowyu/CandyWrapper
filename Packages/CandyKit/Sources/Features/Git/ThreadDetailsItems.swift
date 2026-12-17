import DesignSystem
import Foundation
import T3Protocol

/// What the thread details card shows (4928 components/chat/threadDetailsItems.ts, #26904). Ids are stored
/// in the `threadDetailsItems` client setting, so they never change.
public enum ThreadDetailsItems {
    public struct Item: Sendable, Equatable {
        public let id: String
        public let label: String
        public let defaultVisible: Bool
    }

    /// `THREAD_DETAILS_ITEMS`, in T3's order (6316 components/chat/threadDetailsItems.ts:7-39, #29705 #44714 #50033 #55118).
    public static let all: [Item] = [
        Item(id: "environment", label: "Environment", defaultVisible: true),
        Item(id: "workspace", label: "Local checkout or worktree", defaultVisible: true),
        Item(id: "openIn", label: "Open in editor", defaultVisible: true),
        Item(id: "scripts", label: "Project scripts", defaultVisible: true),
        Item(id: "branch", label: "Branch and pull request", defaultVisible: true),
        Item(id: "gitActions", label: "Git actions", defaultVisible: true),
        Item(id: "repositories", label: "Repositories", defaultVisible: true),
        Item(id: "changes", label: "Changes", defaultVisible: true),
        Item(id: "servers", label: "Servers", defaultVisible: true),
        Item(id: "automations", label: "Automations", defaultVisible: true),
        Item(id: "lineage", label: "Lineage", defaultVisible: true),
        Item(id: "sideChats", label: "Side chats", defaultVisible: true),
        Item(id: "tasks", label: "Agent tasks", defaultVisible: false),
        Item(id: "usage", label: "Usage limits", defaultVisible: false),
        Item(id: "context", label: "Context window", defaultVisible: false),
        Item(id: "machineLoad", label: "Machine load", defaultVisible: false),
    ]

    /// Items split out of an older one start as that one was set, until changed (`SPLIT_FROM`, threadDetailsItems.ts:50).
    static let splitFrom = ["repositories": "gitActions", "workspace": "environment"]

    /// Items that change nothing under Redesign: its environment and worktree sit in the machine row under the composer,
    /// which always shows, and it has no context window section. Their stored choices stay for the other themes.
    public static let redesignInert: Set<String> = ["environment", "workspace", "context"]

    /// The items a theme offers: all of them, or under Redesign those it shows in the header pill, its actions menu
    /// and the Thread details dropdown.
    public static func items(redesign: Bool) -> [Item] { redesign ? all.filter { !redesignInert.contains($0.id) } : all }

    /// People who turned on the retired Labs toggle keep Usage and Context until they change them (threadDetailsItems.ts:41-46).
    static func defaultVisible(_ item: Item, _ settings: ClientSettings) -> Bool {
        if item.id == "usage" || item.id == "context" { return settings.bool("threadDetailsUsageEnabled") }
        if let from = splitFrom[item.id] { return settings["threadDetailsItems"].objectValue?[from]?.boolValue ?? true }
        return item.defaultVisible
    }

    /// `resolveThreadDetailsVisibility`.
    public static func visibility(_ settings: ClientSettings) -> [String: Bool] {
        let stored = settings["threadDetailsItems"].objectValue ?? [:]
        return Dictionary(uniqueKeysWithValues: all.map { ($0.id, stored[$0.id]?.boolValue ?? defaultVisible($0, settings)) })
    }

    /// `setThreadDetailsItem`: stores only choices that differ from the default, so a later default change reaches everyone else.
    public static func setting(_ settings: ClientSettings, _ item: Item, visible: Bool) -> JSONValue {
        let previous = settings["threadDetailsItems"].objectValue ?? [:]
        var stored = previous
        stored[item.id] = nil
        if visible != defaultVisible(item, settings) { stored[item.id] = .bool(visible) }
        // Changing the older item would otherwise change the split one's default with it (threadDetailsItems.ts:72-84).
        if let split = splitFrom.first(where: { $0.value == item.id })?.key, previous[split] == nil {
            stored[split] = .bool(previous[item.id]?.boolValue ?? true)
        }
        return .object(stored)
    }

    /// `isDefaultThreadDetailsVisibility`.
    public static func isDefault(_ visibility: [String: Bool], redesign: Bool = false) -> Bool {
        items(redesign: redesign).allSatisfy { visibility[$0.id] == $0.defaultVisible }
    }

    /// `RESET_THREAD_DETAILS_ITEMS`: also clears the retired Labs flag, so Usage and Context return to off.
    public static let reset: [String: JSONValue] = ["threadDetailsItems": .object([:]), "threadDetailsOrder": .array([]), "threadDetailsUsageEnabled": .bool(false)]

    /// The reset a theme offers. Under Redesign it leaves the items Redesign doesn't offer as they show now, so the
    /// other themes get them back unchanged.
    public static func reset(_ settings: ClientSettings, redesign: Bool) -> [String: JSONValue] {
        guard redesign else { return reset }
        let shown = visibility(settings)
        var kept: [String: JSONValue] = [:]
        for item in all where redesignInert.contains(item.id) && shown[item.id] != item.defaultVisible {
            kept[item.id] = .bool(shown[item.id] ?? item.defaultVisible)
        }
        return ["threadDetailsItems": .object(kept), "threadDetailsOrder": .array([]), "threadDetailsUsageEnabled": .bool(false)]
    }

    /// `ThreadDetailsItemsMenuItems`: the card's context menu and the Settings row share it. `settings` reads the
    /// latest values when an item toggles, `write` saves a patch.
    /// `redesign` lists only the items Redesign shows, under a label that names where they show.
    @MainActor
    public static func menuItems(redesign: Bool = false, settings: @escaping @MainActor () -> ClientSettings = { ClientSettingsStore.shared.current },
                                 write: @escaping @MainActor ([String: JSONValue]) -> Void = { ClientSettingsStore.shared.update($0) }) -> [MenuItem] {
        let shown = visibility(settings())
        var rows: [MenuItem] = [.label(redesign ? "Show in the header and Thread details" : "Show in thread details")]
        for item in items(redesign: redesign) {
            var row = MenuItem.checkbox(item.label, checked: shown[item.id] ?? false) { on in
                write(["threadDetailsItems": setting(settings(), item, visible: on)])
            }
            row.keepsOpen = true
            rows.append(row)
        }
        rows.append(.separator)
        let ordered = Order.isDefault(Order.resolve(settings()))
        rows.append(MenuItem("Reset to default", disabled: isDefault(shown, redesign: redesign) && ordered) {
            write(reset(settings(), redesign: redesign))
        })
        return rows
    }

    /// The card's movable blocks (`THREAD_DETAILS_BLOCKS`, 6360 threadDetailsItems.ts:90-116, 314b013673). A block in
    /// a group shares one section with group neighbors next to it. Ids are saved in `threadDetailsOrder`, never rename one.
    public enum Order {
        public enum Group: Sendable { case workspace, versionControl }
        public struct Block: Sendable, Equatable {
            public let id: String
            public let group: Group?
            public let label: String
        }
        public static let blocks: [Block] = [
            Block(id: "environment", group: .workspace, label: "Environment"),
            Block(id: "workspace", group: .workspace, label: "Local checkout or worktree"),
            Block(id: "openIn", group: .workspace, label: "Open in editor"),
            Block(id: "scripts", group: .workspace, label: "Project scripts"),
            Block(id: "branch", group: .versionControl, label: "Branch and pull request"),
            Block(id: "git", group: .versionControl, label: "Git actions"),
            Block(id: "repositories", group: .versionControl, label: "Repositories"),
            Block(id: "servers", group: nil, label: "Servers"),
            Block(id: "automations", group: nil, label: "Automations"),
            Block(id: "relationships", group: nil, label: "Lineage and side chats"),
            Block(id: "tasks", group: nil, label: "Agent tasks"),
            Block(id: "usage", group: nil, label: "Usage limits"),
            Block(id: "context", group: nil, label: "Context window"),
            Block(id: "machineLoad", group: nil, label: "Machine load"),
        ]
        public static let defaultOrder = blocks.map(\.id)
        public static func block(_ id: String) -> Block? { blocks.first { $0.id == id } }

        /// `resolveThreadDetailsOrder`: the saved order first; a block it never mentions, such as one added later,
        /// keeps its default neighbor. Unknown ids drop, so a downgrade keeps working.
        public static func resolve(_ settings: ClientSettings) -> [String] {
            let saved = settings["threadDetailsOrder"].arrayValue?.prefix(256).compactMap(\.stringValue) ?? []
            var order: [String] = []
            for id in saved where defaultOrder.contains(id) && !order.contains(id) { order.append(id) }
            for (index, id) in defaultOrder.enumerated() where !order.contains(id) {
                let at = index == 0 ? 0 : (order.firstIndex(of: defaultOrder[index - 1]).map { $0 + 1 } ?? order.count)
                order.insert(id, at: at)
            }
            return order
        }

        /// `moveThreadDetailsBlock`: moves `id` to where `target` is; an order equal to the default saves as `[]`.
        public static func move(_ order: [String], _ id: String, to target: String) -> JSONValue {
            guard let from = order.firstIndex(of: id), let to = order.firstIndex(of: target) else { return .array(order.map(JSONValue.string)) }
            var next = order
            next.insert(next.remove(at: from), at: to)
            return isDefault(next) ? .array([]) : .array(next.map(JSONValue.string))
        }

        public static func isDefault(_ order: [String]) -> Bool { order == defaultOrder }
    }
}
