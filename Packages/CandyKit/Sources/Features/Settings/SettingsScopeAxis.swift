import Foundation

/// The scope sentence's menus as data (6316 settingsScopeAxis.ts and SettingsScopeSentence.tsx's option builders).
public enum SettingsScopeAxis {
    /// One menu row (`ScopeOption`). `pinned` is nil for rows without a pin button.
    public struct Option: Equatable, Sendable {
        public var value: String
        public var label: String
        public var secondary: String = ""
        public var offline = false
        public var pinned: Bool?
    }

    // MARK: Labels

    /// `settingsScopeEnvironmentAddress`: the URL's host and port, else the URL, else the id.
    public static func environmentAddress(_ e: SettingsScopeEnvironment) -> String {
        guard let url = e.displayURL, !url.isEmpty else { return e.id }
        guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty else { return url }
        return parts.port.map { "\(host):\($0)" } ?? host
    }

    /// `settingsScopeEnvironmentLabels`: a second part only when another environment has the same label.
    public static func environmentLabels(_ e: SettingsScopeEnvironment, _ all: [SettingsScopeEnvironment]) -> (primary: String, secondary: String) {
        let duplicates = all.filter { $0.id != e.id && $0.label == e.label }
        guard !duplicates.isEmpty else { return (e.label, "") }
        let address = environmentAddress(e)
        let secondary = duplicates.contains { $0.displayURL == e.displayURL } ? e.id
            : duplicates.contains { environmentAddress($0) == address } ? (e.displayURL.flatMap { $0.isEmpty ? nil : $0 } ?? e.id)
            : address
        return (e.label, secondary)
    }

    public static func environmentLabel(_ e: SettingsScopeEnvironment, _ all: [SettingsScopeEnvironment]) -> String {
        let l = environmentLabels(e, all)
        return l.secondary.isEmpty ? l.primary : "\(l.primary) · \(l.secondary)"
    }

    /// `settingsScopeProjectMachines`: each member's environment, once.
    public static func projectMachines(_ group: SettingsScopeProject, _ all: [SettingsScopeEnvironment], includeAddresses: Bool = false) -> [String] {
        var seen = Set<String>()
        return group.members.compactMap { m -> String? in
            let text: String
            if let e = all.first(where: { $0.id == m.environmentId }) {
                let l = environmentLabels(e, all)
                let address = !l.secondary.isEmpty ? l.secondary : includeAddresses ? environmentAddress(e) : ""
                text = includeAddresses || !address.isEmpty ? "\(l.primary) · \(address)" : l.primary
            } else {
                text = m.environmentLabel ?? m.environmentId
            }
            return seen.insert(text).inserted ? text : nil
        }
    }

    /// `fileDisplayName`: the folder's last component.
    static func folderName(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }

    /// `settingsScopeCheckoutLabel`: repeated folder names fall back to the full path.
    public static func checkoutLabel(_ checkout: SettingsScopeProject.Member, _ checkouts: [SettingsScopeProject.Member]) -> String {
        let name = folderName(checkout.workspaceRoot)
        return checkouts.filter { folderName($0.workspaceRoot) == name }.count > 1 ? checkout.workspaceRoot : name
    }

    // MARK: Choices

    /// `settingsScopeCheckoutChoices`: empty unless the selection spans several checkouts on one environment.
    public static func checkoutChoices(_ group: SettingsScopeProject, _ selection: SettingsScopeSelection) -> [SettingsScopeProject.Member] {
        let selected = group.members.first { $0.physicalKey == selection.checkout }
        let environmentId = selection.machine ?? selected?.environmentId
        let members = environmentId.map { id in group.members.filter { $0.environmentId == id } } ?? group.members
        return members.count > 1 && members.allSatisfy({ $0.environmentId == members[0].environmentId }) ? members : []
    }

    /// `selectEnvironmentAxis`: keeps the project, drops the checkout.
    public static func selectEnvironment(_ selection: SettingsScopeSelection, _ machine: String?) -> SettingsScopeSelection {
        SettingsScopeSelection(machine: machine, project: selection.project)
    }

    /// `selectProjectAxis`: keeps the environment, drops the checkout.
    public static func selectProject(_ selection: SettingsScopeSelection, _ project: String?) -> SettingsScopeSelection {
        SettingsScopeSelection(machine: selection.machine, project: project)
    }

    /// `selectCheckoutAxis`: a checkout also picks its environment; "All checkouts" keeps the environment.
    public static func selectCheckout(_ selection: SettingsScopeSelection, _ checkout: SettingsScopeProject.Member?) -> SettingsScopeSelection {
        guard let checkout else { return SettingsScopeSelection(machine: selection.machine, project: selection.project) }
        return SettingsScopeSelection(machine: checkout.environmentId, project: selection.project, checkout: checkout.physicalKey)
    }

    /// `orderPinnedEnvironmentsFirst` (client-runtime state/presentation.ts:41-68): stable within each part.
    public static func pinnedFirst(_ all: [SettingsScopeEnvironment]) -> [SettingsScopeEnvironment] {
        all.filter(\.pinned) + all.filter { !$0.pinned }
    }

    /// `EnvironmentScopeMenu`'s rows: the environments that hold the chosen project, pinned first.
    public static func environmentOptions(_ scope: SettingsScopeState) -> [Option] {
        let all = pinnedFirst(scope.environments)
        let project = scope.projects.first { $0.key == scope.selection.project }
        let holding = project.map { Set($0.members.map(\.environmentId)) }
        return all.filter { holding?.contains($0.id) ?? true }.map { e in
            let l = environmentLabels(e, all)
            return Option(value: e.id, label: l.primary,
                          secondary: all.count <= 1 ? "" : (l.secondary.isEmpty ? environmentAddress(e) : l.secondary),
                          offline: !e.connected, pinned: e.pinnable ? e.pinned : nil)
        }
    }

    /// `ProjectScopeMenu`'s rows: a location only where it tells rows apart, and "Archived".
    public static func projectOptions(_ scope: SettingsScopeState) -> [Option] {
        let groups = scope.projectMenu
        let rows = groups.map { ($0, projectMachines($0, scope.environments, includeAddresses: true).joined(separator: ", ")) }
        var names: [String: Int] = [:], pairs: [String: Int] = [:]
        for (g, machines) in rows { names[g.displayName, default: 0] += 1; pairs[g.displayName + "\u{0}" + machines, default: 0] += 1 }
        return rows.map { g, machines in
            let sameName = names[g.displayName, default: 0] > 1
            let location = !sameName ? (scope.environments.count > 1 ? g.workspaceRoot : "")
                : pairs[g.displayName + "\u{0}" + machines, default: 0] > 1 ? "\(machines) · \(g.workspaceRoot)" : machines
            let secondary = g.archived ? ["Archived", location].filter { !$0.isEmpty }.joined(separator: " · ") : location
            return Option(value: g.key, label: g.displayName, secondary: secondary)
        }
    }

    /// `CheckoutScopeMenu`'s rows: the folder name over its path.
    public static func checkoutOptions(_ checkouts: [SettingsScopeProject.Member]) -> [Option] {
        checkouts.map { Option(value: $0.physicalKey, label: folderName($0.workspaceRoot), secondary: $0.workspaceRoot) }
    }

    /// `keepOrder` (useOrderWhileOpen.ts): rows keep the order the menu opened with; new ones follow in their own order.
    public static func keepOrder(_ options: [Option], _ order: [String]?) -> [Option] {
        guard let order else { return options }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return options.enumerated().sorted { a, b in
            (rank[a.element.value] ?? order.count + a.offset) < (rank[b.element.value] ?? order.count + b.offset)
        }.map(\.element)
    }

    /// `foldSearchText` over label, secondary and value (SettingsScopeSentence.tsx:337-347).
    public static func matches(_ option: Option, _ query: String) -> Bool {
        let needle = fold(query.trimmingCharacters(in: .whitespaces))
        return needle.isEmpty || fold("\(option.label) \(option.secondary) \(option.value)").contains(needle)
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    /// More than six rows turn the menu into a searchable combobox (`optionValues.length > 6`).
    public static let comboboxThreshold = 6
}
