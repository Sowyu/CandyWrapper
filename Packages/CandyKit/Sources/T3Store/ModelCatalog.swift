import Foundation
import T3Protocol

// Providers and models from the server config, shaped for the composer's model picker and traits
// menu. Ported from apps/web/src/providerInstances.ts, components/chat/ModelPickerContent.tsx,
// modelPickerSearch.ts, modelOrdering.ts, TraitsPicker.tsx and packages/shared/src/model.ts.
// Research notes: docs/research/I-composer-flow.md section 5.

/// One configured provider instance (`ProviderInstanceEntry`, providerInstances.ts:116-140).
public struct ProviderInstanceEntry: Hashable, Sendable, Identifiable {
    public let provider: ServerProvider
    public var id: ProviderInstanceId { provider.instanceId }
    public var driver: String { provider.driver }
    public var models: [ServerProviderModel] { provider.models }

    // ponytail: displayName or the humanized instance id; T3 also maps driver slugs to brand names
    // (PROVIDER_DISPLAY_NAMES) when a server omits displayName, add that table when one does
    public var displayName: String {
        if let name = provider.displayName?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        return provider.instanceId.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
    }

    public var isAvailable: Bool { provider.availability != "unavailable" }
    /// `isProviderInstancePickerReady` (providerInstances.ts:69-82, #39114): also true after a check that only failed or
    /// ran late, since an earlier check's models stay offered.
    public var isReady: Bool {
        if isHealthy { return true }
        guard provider.enabled, isAvailable, provider.subProviders == nil else { return false }
        if provider.modelsRetained == true { return true }
        // The sign-in was confirmed, so the warning is about something else, such as a late catalog.
        return provider.status == .warning && provider.installed && provider.auth?["status"]?.stringValue == "authenticated" && !models.isEmpty
    }
    /// `isProviderInstanceHealthy` (providerInstances.ts:55-67): enabled, available and `ready`. A warning still offers
    /// the models of sub-providers that report no problem of their own (#29388).
    public var isHealthy: Bool {
        guard provider.enabled, isAvailable else { return false }
        if provider.status == .ready { return true }
        guard provider.status == .warning, let subs = provider.subProviders else { return false }
        let usable = Set(subs.filter { $0.unavailableReason == nil }.map(\.name))
        return models.contains { $0.subProvider.map(usable.contains) == true }
    }
    /// Enabled and available: may be chosen even before its probe says ready.
    public var isSelectable: Bool { provider.enabled && isAvailable }
    /// Picker rails show enabled instances only.
    public var isVisibleInPicker: Bool { provider.enabled }

    /// `getDefaultProviderInstanceModel`: declared default, first built-in, first model.
    public var defaultModel: String? {
        models.first { $0.isDefault == true && !$0.isCustom }?.slug ?? models.first { !$0.isCustom }?.slug ?? models.first?.slug
    }

    public func model(_ slug: String) -> ServerProviderModel? {
        models.first { $0.slug == slug } ?? models.first { $0.aliases?.contains(slug) == true }
    }

    /// Runtime modes offered for this provider, in T3's order (ChatComposer.tsx:2161-2174).
    public var runtimeModes: [RuntimeMode] {
        guard let supported = provider.supportedRuntimeModes, !supported.isEmpty else { return RuntimeMode.all }
        return RuntimeMode.all.filter(supported.contains)
    }
}

/// Every provider instance in server order.
public struct ProviderCatalog: Hashable, Sendable {
    public let entries: [ProviderInstanceEntry]

    public init(_ providers: [ServerProvider]) { entries = providers.map(ProviderInstanceEntry.init) }

    /// `applyProviderInstanceSettings` (providerInstances.ts:197-209, 2994) for a project: an instance the project
    /// switched on or off takes that `enabled`, so pickers hide or offer it there. Without a project or an
    /// override the server's machine-wide value stands.
    public init(_ providers: [ServerProvider], settings: ServerSettingsValues?, projectId: String?) {
        guard let settings, let projectId else { self.init(providers); return }
        self.init(providers.map { p in
            guard let enabled = ProjectSettings.providerOverride(settings, projectId: projectId, instanceId: p.instanceId.rawValue) else { return p }
            var p = p
            p.enabled = enabled
            return p
        })
    }

    public func entry(_ id: ProviderInstanceId?) -> ProviderInstanceEntry? { id.flatMap { id in entries.first { $0.id == id } } }

    /// `resolveSelectableProviderInstanceEntry` (providerInstances.ts:296-310): the first requested
    /// candidate that is selectable, else the first ready instance, else a selectable one not in error.
    public func resolveInstance(_ candidates: [ProviderInstanceId?]) -> ProviderInstanceEntry? {
        for id in candidates { if let e = entry(id), e.isSelectable { return e } }
        return entries.first(where: \.isHealthy) ?? entries.first { $0.isSelectable && $0.provider.status != .error }
    }
}

// MARK: - Display names

public enum ModelNames {
    /// `getDisplayModelName` (providerIconUtils.ts): the short name when preferred, without a leading
    /// sub-provider qualifier.
    public static func display(_ model: ServerProviderModel, preferShortName: Bool = false) -> String {
        let name = preferShortName ? (model.shortName ?? model.name) : model.name
        guard let q = model.subProvider?.trimmingCharacters(in: .whitespaces), !q.isEmpty,
              name.lowercased().hasPrefix(q.lowercased()) else { return name }
        var rest = name.dropFirst(q.count)
        guard let first = rest.first, first.isWhitespace || ".:/-".contains(first) else { return name }
        rest = rest.drop { $0.isWhitespace || ".:/-".contains($0) }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    /// The model trigger's label (`getTriggerDisplayModelName`).
    public static func trigger(_ model: ServerProviderModel) -> String { display(model, preferShortName: true) }

    public static func trigger(_ model: ServerProviderModel, driver: String?, spoken: Bool = true) -> String {
        guard spoken else { return display(model, preferShortName: true) }
        var model = model
        if model.shortName?.isEmpty != false { model.shortName = shortName(model.name, driver: driver) }
        return display(model, preferShortName: true)
    }

    /// T3 3814, packages/provider-core/src/modelShortName.ts:1-71 and
    /// packages/client-runtime/src/providerClients.ts:19-59. Keep family names when the remaining
    /// words describe only a version or variant on another provider.
    public static func shortName(_ name: String, driver: String?) -> String? {
        let families: [String] = switch driver {
        case "codex": ["GPT-", "GPT "]
        case "claudeAgent": ["Claude "]
        case "antigravity": ["Gemini "]
        case "cursor", "grok": ["Grok "]
        case "muse": ["Muse "]
        default: []
        }
        let variants: Set<String> = ["pro", "flash", "mini", "max", "lite", "nano", "ultra", "plus", "fast", "turbo",
            "preview", "latest", "thinking", "reasoning", "build", "code", "image", "vision", "audio", "live",
            "custom", "tools", "exp", "experimental", "chat", "tts", "stt", "non", "transcribe"]
        func words(_ text: String) -> [String] {
            text.replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
                .components(separatedBy: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-")))
                .filter { !$0.isEmpty && $0.range(of: #"^v?\d+(?:\.\d+)*[a-z]?$"#, options: [.regularExpression, .caseInsensitive]) == nil }
        }
        func namesModel(_ text: String) -> Bool { words(text).contains { !variants.contains($0.lowercased()) } }
        let unprefixed = name.replacingOccurrences(of: #"^[A-Z][\w.&\- ]{0,24}: (?=\S)"#, with: "", options: .regularExpression)
        var short: String?
        if let prefix = ["Claude ", "GPT-", "GPT ", "Gemini ", "Muse ", "Grok "].first(where: unprefixed.hasPrefix) {
            let rest = String(unprefixed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if families.contains(prefix) ? !words(rest).isEmpty : namesModel(rest) {
                short = rest.rangeOfCharacter(from: .whitespacesAndNewlines) != nil ? rest : rest.replacingOccurrences(of: "-", with: " ")
            }
        }
        let result = short ?? (namesModel(unprefixed) ? unprefixed : name)
        return result == name ? nil : result
    }
}

// MARK: - Favorites

/// A favorite model, stored like T3's client setting `favorites: [{provider, model}]`
/// (contracts settings.ts:414-429). `provider` holds an instance id.
public struct ModelFavorite: Codable, Hashable, Sendable {
    public var provider: ProviderInstanceId
    public var model: String
    public init(provider: ProviderInstanceId, model: String) { self.provider = provider; self.model = model }
}

// MARK: - Search

/// `scoreModelPickerSearch` (modelPickerSearch.ts) on `scoreQueryMatch` (packages/shared/src/searchRanking.ts).
/// Lower is better; nil means no match.
public enum ModelPickerSearch {
    static let favoriteBoost = 24

    public static func normalize(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    static func searchText(_ m: ServerProviderModel, _ e: ProviderInstanceEntry) -> String {
        normalize([m.name, m.shortName, m.subProvider, e.driver, e.displayName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
    }

    public static func score(_ m: ServerProviderModel, entry e: ProviderInstanceEntry, query: String, isFavorite: Bool) -> Int? {
        let tokens = normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.isEmpty { return 0 }
        let exactQuery = tokens.joined(separator: " ")
        if [m.name, m.shortName ?? ""].contains(where: { normalize($0).split(whereSeparator: \.isWhitespace).joined(separator: " ") == exactQuery }) { return -1000 }
        // Each field keeps its slot's weight when an earlier optional one is missing (modelSearch.ts at 6347, #50617).
        // The ID finds a model whose name reads differently (modelSearch.ts:24 at 5258, #42041).
        let fields = [m.name, m.shortName, m.subProvider, e.driver, e.displayName, searchText(m, e), m.slug].enumerated()
            .compactMap { i, value in value.flatMap { $0.isEmpty ? nil : (normalize($0), i * 10) } }
        var score = 0
        for token in tokens {
            var best: Int?
            for (field, base) in fields {
                if let s = queryMatch(field, token, exact: base, prefix: base + 2, boundary: base + 4, includes: base + 6,
                                      fuzzy: token.count >= 3 ? base + 100 : nil) {
                    best = min(best ?? .max, s)
                }
            }
            guard let best else { return nil }
            score += best
        }
        return isFavorite ? score - favoriteBoost : score
    }

    static func lengthPenalty(_ value: [Character], _ query: [Character]) -> Int { min(64, max(0, value.count - query.count)) }

    /// `scoreQueryMatch`: exact, prefix, word boundary, substring, then subsequence.
    static func queryMatch(_ valueString: String, _ queryString: String, exact: Int, prefix: Int, boundary: Int, includes: Int, fuzzy: Int?) -> Int? {
        let value = Array(valueString), query = Array(queryString)
        guard !value.isEmpty, !query.isEmpty else { return nil }
        if value == query { return exact }
        if valueString.hasPrefix(queryString) { return prefix }
        var bestBoundary: Int?
        for marker in [" ", "-", "_", "/"] {
            if let r = valueString.range(of: marker + queryString) {
                let index = valueString.distance(from: valueString.startIndex, to: r.lowerBound) + 1
                bestBoundary = min(bestBoundary ?? .max, index)
            }
        }
        if bestBoundary != nil { return boundary }
        if valueString.contains(queryString) { return includes }
        if let fuzzy, let s = subsequence(value, query) { return fuzzy + s }
        return nil
    }

    /// `scoreSubsequenceMatch`.
    static func subsequence(_ value: [Character], _ query: [Character]) -> Int? {
        var qi = 0, first = -1, previous = -1, gaps = 0
        for (vi, c) in value.enumerated() where c == query[qi] {
            if first == -1 { first = vi }
            if previous != -1 { gaps += vi - previous - 1 }
            previous = vi
            qi += 1
            if qi == query.count {
                let span = vi - first + 1 - query.count
                return gaps * 3 + span
            }
        }
        return nil
    }
}

// MARK: - Picker sections

/// Which rail entry is selected: the Favorites pseudo-entry or one instance.
public enum ModelPickerRail: Hashable, Sendable {
    case favorites
    case instance(ProviderInstanceId)
}

/// One row of the model list.
public enum ModelPickerRow: Hashable, Sendable {
    case model(ModelPickerItem)
    /// The "Legacy models" expander of one instance.
    case legacy(instance: ProviderInstanceId, count: Int, expanded: Bool)
    /// A backend heading of a provider with `subProviders` (#29388): its models show while expanded, and an
    /// unavailable one is disabled, showing its reason instead of the count.
    case subProvider(instance: ProviderInstanceId, name: String, count: Int, expanded: Bool, unavailableReason: String?)

    /// `modelPickerSubProviderSectionKey`'s identity, for the expanded set.
    public static func subProviderKey(_ instance: ProviderInstanceId, _ name: String) -> String { "\(instance.rawValue)\u{0}\(name)" }
}

public struct ModelPickerItem: Hashable, Sendable {
    public let model: ServerProviderModel
    public let entry: ProviderInstanceEntry
    public let isFavorite: Bool
    public let isSelected: Bool
    public var key: String { "\(entry.id.rawValue):\(model.slug)" }
}

/// One rail button (ModelPickerSidebar.tsx).
public struct ModelPickerRailEntry: Hashable, Sendable {
    public let entry: ProviderInstanceEntry
    /// Not ready and not reachable: drawn at 50% and not clickable.
    public let isDisabled: Bool
    public let tooltip: String
}

/// The picker's derived state for one render: rail entries and list rows. Pure; the view keeps the
/// rail choice, the query and the expanded legacy sections.
public struct ModelPickerSections: Sendable {
    public let rail: [ModelPickerRailEntry]
    public let rows: [ModelPickerRow]
    /// The rail hides while searching (`showSidebar`).
    public let showsRail: Bool

    /// `selectedKeys` (`instance:slug`): the models a multi-model draft picked, each shown selected
    /// (`selectedModelKeySet`, ModelPickerContent.tsx:219-235); nil marks only the active model.
    /// `groupsOlder`: Redesign folds every model a newer one of its tier replaced under "Older models", not only those
    /// the server marks legacy (`ModelGenerations.older`).
    public init(catalog: ProviderCatalog, active: ProviderInstanceId, activeModel: String, favorites: [ModelFavorite],
                rail selected: ModelPickerRail, query: String, expandedLegacy: Set<ProviderInstanceId>, selectedKeys: Set<String>? = nil, preferences: JSONValue = .object([:]),
                expandedSubProviders: Set<String> = [], groupsOlder: Bool = false) {
        let favoriteKeys = Set(favorites.map { "\($0.provider.rawValue):\($0.model)" })
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let visible = catalog.entries.filter(\.isVisibleInPicker)
        rail = visible.map { e in
            ModelPickerRailEntry(entry: e, isDisabled: !e.isReady, tooltip: Self.tooltip(e))
        }
        showsRail = !searching && !visible.isEmpty

        // `shouldIncludeModelPickerOption`: models of ready instances only.
        // ponytail: the OpenCode and Antigravity "unavailable but selected" exception is skipped; add it with those drivers
        var flat: [ModelPickerItem] = []
        for e in catalog.entries where e.isReady {
            let preference = preferences[e.id.rawValue]
            let hidden = Set((preference?["hiddenModels"]?.arrayValue ?? []).compactMap(\.stringValue))
            let order = (preference?["modelOrder"]?.arrayValue ?? []).compactMap(\.stringValue)
            let models = e.models.enumerated().filter { $0.element.isCustom || !hidden.contains($0.element.slug) }
                .sorted { a, b in
                    let left = order.firstIndex(of: a.element.slug) ?? Int.max
                    let right = order.firstIndex(of: b.element.slug) ?? Int.max
                    return left == right ? a.offset < b.offset : left < right
                }.map(\.element)
            // A model the provider reports twice lists once (#31590).
            var seen = Set<String>()
            for m in models {
                let key = "\(e.id.rawValue):\(m.slug)"
                guard seen.insert(key).inserted else { continue }
                flat.append(ModelPickerItem(model: m, entry: e, isFavorite: favoriteKeys.contains(key),
                                            isSelected: selectedKeys.map { $0.contains(key) }
                                                ?? (e.id == active && (m.slug == activeModel || m.aliases?.contains(activeModel) == true))))
            }
        }

        if searching {
            let ranked = flat.enumerated().compactMap { order, item -> (ModelPickerItem, Int, Int)? in
                guard let s = ModelPickerSearch.score(item.model, entry: item.entry, query: query, isFavorite: item.isFavorite) else { return nil }
                return (item, s, order)
            }
            rows = ranked.sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                if a.0.isFavorite != b.0.isFavorite { return a.0.isFavorite }
                return a.2 < b.2
            }.map { .model($0.0) }
            return
        }

        switch selected {
        case .favorites:
            // `sortProviderModelItems` with the instance order; favorites are not grouped.
            let order = Dictionary(uniqueKeysWithValues: catalog.entries.enumerated().map { ($1.id, $0) })
            rows = flat.enumerated().filter { $0.element.isFavorite }
                .sorted { (order[$0.element.entry.id] ?? .max, $0.offset) < (order[$1.element.entry.id] ?? .max, $1.offset) }
                .map { .model($0.element) }
        case .instance(let id):
            // Favorites first, then server order; legacy models fold under one expander.
            let items = flat.enumerated().filter { $0.element.entry.id == id }
                .sorted { ($0.element.isFavorite ? 0 : 1, $0.offset) < ($1.element.isFavorite ? 0 : 1, $1.offset) }
                .map(\.element)
            // A provider whose models run on several backends lists each as a collapsible heading, after the
            // models outside any (`groupModelsBySubProvider`, ModelPickerContent.tsx:750-793 at 4928).
            if let subs = catalog.entry(id)?.provider.subProviders, !subs.isEmpty {
                let names = Set(subs.map(\.name))
                var grouped: [ModelPickerRow] = items.filter { !names.contains($0.model.subProvider ?? "") }.map { .model($0) }
                for sub in subs {
                    let models = items.filter { $0.model.subProvider == sub.name }
                    let expanded = expandedSubProviders.contains(ModelPickerRow.subProviderKey(id, sub.name))
                    grouped.append(.subProvider(instance: id, name: sub.name, count: models.count, expanded: expanded,
                                                unavailableReason: sub.unavailableReason))
                    if expanded { grouped += models.map { .model($0) } }
                }
                rows = grouped
                return
            }
            // A favorited legacy model lists with the current ones (ModelPickerContent.tsx:656-666).
            var current = items.filter { $0.model.isLegacy != true || $0.isFavorite }
            var legacy = items.filter { $0.model.isLegacy == true && !$0.isFavorite }
            if groupsOlder {
                let keep = Set(items.filter { $0.isFavorite || $0.isSelected }.map(\.model.slug))
                let older = ModelGenerations.older(items.map(\.model), keep: keep)
                current = items.filter { !older.contains($0.model.slug) }
                legacy = items.filter { older.contains($0.model.slug) }
                // Everything older would leave an empty tab behind a toggle: list them all instead.
                if current.isEmpty { legacy = []; current = items }
            }
            if legacy.isEmpty {
                rows = items.map { .model($0) }
            } else {
                let expanded = expandedLegacy.contains(id)
                // The toggle trails the list, so expanding it reveals older models above it (#28076,
                // ModelPickerContent.tsx:747-751).
                rows = current.map { .model($0) } + (expanded ? legacy.map { .model($0) } : [])
                    + [.legacy(instance: id, count: legacy.count, expanded: expanded)]
            }
        }
    }

    /// `describeUnavailableInstance` (ModelPickerSidebar.tsx:19-31).
    static func tooltip(_ e: ProviderInstanceEntry) -> String {
        let label = e.displayName
        if !e.provider.enabled || e.provider.status == .disabled { return "\(label) — Disabled in settings." }
        if e.isReady { return label }
        let kind = e.provider.status == .error ? "Unavailable" : e.provider.status == .warning ? "Limited" : "Not ready"
        if let msg = e.provider.message?.trimmingCharacters(in: .whitespaces), !msg.isEmpty { return "\(label) — \(kind). \(msg)" }
        return "\(label) — \(kind)."
    }

    /// Initial rail choice (ModelPickerContent.tsx:254-266): Favorites when any exist, else the active instance.
    public static func initialRail(active: ProviderInstanceId, favorites: [ModelFavorite], catalog: ProviderCatalog) -> ModelPickerRail {
        if let e = catalog.entry(active), !e.isReady { return .instance(active) }
        return favorites.isEmpty ? .instance(active) : .favorites
    }

    /// `adjacentModelPickerProvider`: Favorites, then the ready instances, wrapping around.
    public static func adjacentRail(_ current: ModelPickerRail, direction: Int, catalog: ProviderCatalog) -> ModelPickerRail {
        let order: [ModelPickerRail] = [.favorites] + catalog.entries.filter { $0.isVisibleInPicker && $0.isReady }.map { .instance($0.id) }
        guard let i = order.firstIndex(of: current) else { return direction > 0 ? order[0] : order[order.count - 1] }
        return order[(i + direction + order.count) % order.count]
    }
}

// MARK: - Traits

/// Option descriptors resolved against a selection, and the selections a pick or a send produces
/// (packages/shared/src/model.ts:124-300, composerProviderState.tsx:73-155, TraitsPicker.tsx:494-566).
public enum ModelTraits {
    static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func defaultChoice(_ d: ProviderOptionDescriptor) -> String? { d.options.first { $0.isDefault == true }?.id }

    /// `resolveDescriptorChoiceValue`.
    static func resolveChoice(_ d: ProviderOptionDescriptor, _ raw: String?) -> String? {
        guard let t = trimmed(raw) else { return d.currentValue?.string ?? defaultChoice(d) }
        if d.options.isEmpty { return t }
        if d.promptInjectedValues?.contains(t) == true, d.options.contains(where: { $0.id == t }) { return defaultChoice(d) }
        if d.options.contains(where: { $0.id == t }) { return t }
        return d.currentValue?.string ?? defaultChoice(d)
    }

    /// `getProviderOptionDescriptors`: the model's descriptors with `currentValue` set from the selections.
    /// Without `includePlanAgent`, as in the composer, the agent select leaves out the plan agent
    /// (`withoutPlanAgentOption`, providerModels.ts:103-123 at 6347): a model naming plan as its agent falls back to the
    /// declared default, never to the first agent left (#51475).
    public static func descriptors(_ model: ServerProviderModel?, selections: [ProviderOptionSelection]?,
                                   includePlanAgent: Bool = true) -> [ProviderOptionDescriptor] {
        (model?.optionDescriptors ?? []).compactMap { base in
            var d = base
            if !includePlanAgent, d.type == .select, d.id == "agent" {
                d.options.removeAll { $0.id == "plan" }
                guard !d.options.isEmpty else { return nil }
                if let stored = d.currentValue?.string, !d.options.contains(where: { $0.id == stored }) { d.currentValue = nil }
                if d.currentValue == nil { d.currentValue = defaultChoice(d).map { .string($0) } }
            }
            let raw = selections?.first { $0.id == d.id }?.value ?? d.currentValue
            switch d.type {
            case .boolean:
                if case .bool(let b) = raw { d.currentValue = .bool(b) }
            case .select:
                let v = raw?.string.map { resolveChoice(d, $0) } ?? resolveChoice(d, d.currentValue?.string)
                d.currentValue = v.map { .string($0) }
            default:
                return nil
            }
            return d
        }
    }

    /// `getProviderOptionCurrentValue` without reported selections.
    public static func currentValue(_ d: ProviderOptionDescriptor) -> ProviderOptionValue? {
        if d.type == .boolean { return d.currentValue }
        if let v = d.currentValue?.string { return .string(v) }
        return defaultChoice(d).map { .string($0) }
    }

    /// `getProviderOptionCurrentLabel`.
    public static func currentLabel(_ d: ProviderOptionDescriptor) -> String? {
        if d.type == .boolean { return d.currentValue?.bool.map { $0 ? "On" : "Off" } }
        let v = currentValue(d)?.string
        return d.options.first { $0.id == v }?.label
    }

    /// `buildProviderOptionSelectionsFromDescriptors`: every descriptor's current value.
    public static func selections(from descriptors: [ProviderOptionDescriptor]) -> [ProviderOptionSelection]? {
        let out = descriptors.compactMap { d in currentValue(d).map { ProviderOptionSelection(id: d.id, value: $0) } }
        return out.isEmpty ? nil : out
    }

    /// What a trait pick stores: the descriptors with one value replaced, flattened to selections
    /// (TraitsPicker.tsx `updateDescriptors(replaceDescriptorCurrentValue(...))`).
    public static func pick(_ descriptors: [ProviderOptionDescriptor], id: String, value: ProviderOptionValue) -> [ProviderOptionSelection]? {
        selections(from: descriptors.map { d in
            guard d.id == id else { return d }
            var n = d
            switch (d.type, value) {
            case (.boolean, .bool), (.select, .string): n.currentValue = value
            default: break
            }
            return n
        })
    }

    /// `withImplicitFastModeDefault`: a `fastMode:false` when the model has the switch and nothing set it.
    public static func withImplicitFastMode(_ model: ServerProviderModel?, _ selections: [ProviderOptionSelection]?) -> [ProviderOptionSelection]? {
        if selections?.contains(where: { $0.id == "fastMode" }) == true { return selections }
        guard model?.optionDescriptors.contains(where: { $0.type == .boolean && $0.id == "fastMode" }) == true else { return selections }
        return (selections ?? []) + [ProviderOptionSelection(id: "fastMode", value: .bool(false))]
    }

    /// The options a send carries (`modelOptionsForDispatch`): only ids that were set explicitly,
    /// resolved against the descriptors, plus the implicit fast mode default.
    /// `hasRuntimeModelCatalog` (providerModels.ts at 4928): drivers that discover their models at runtime.
    static let runtimeCatalogDrivers: Set<String> = ["opencode", "antigravity", "cursor", "pi", "acpRegistry"]

    /// `isRuntimeModelDefaultAlias`: Antigravity's and ACP's default marker (`DEFAULT_MODEL_BY_PROVIDER`, model.ts:144-159).
    static func isRuntimeDefaultMarker(_ driver: String, _ model: String?) -> Bool {
        (driver == "antigravity" && model == "antigravity-default") || (driver == "acpRegistry" && model == "default")
    }

    /// `keepsUnavailableModelOptions`: Antigravity lists its default only as an alias, so its lookups are not gaps.
    static func keepsUnavailableModelOptions(_ driver: String, _ model: String?) -> Bool {
        driver != "antigravity" && !isRuntimeDefaultMarker(driver, model) && runtimeCatalogDrivers.contains(driver)
    }

    public static func dispatchOptions(_ model: ServerProviderModel?, _ selections: [ProviderOptionSelection]?) -> [ProviderOptionSelection]? {
        let withFast = withImplicitFastMode(model, selections)
        guard let withFast, !withFast.isEmpty else { return nil }
        let ids = Set(withFast.map(\.id))
        let out = (Self.selections(from: descriptors(model, selections: withFast)) ?? []).filter { ids.contains($0.id) }
        return out.isEmpty ? nil : out
    }

    /// `REASONING_SELECT_DESCRIPTOR_IDS` (client-runtime modelTraits.ts:17-20): `REASONING_EFFORT_OPTION_IDS`
    /// plus "thinking". Cursor names its effort `reasoning_effort` (dd86a02096).
    static let reasoningIds: Set<String> = ["reasoningEffort", "reasoning", "effort", "variant", "reasoning_effort", "thinking_level", "thought_level", "thinking"]
    /// `REASONING_EFFORT_OPTION_IDS` (client-runtime state/threadExecution.ts:308-316 at 5258, Antigravity's `thinking_level`
    /// from #26929, ACP's `thought_level` from #40136), in order.
    /// `DEFAULT_VARIANT_CHOICE_ID` (shared model.ts:288 at 5258, #27333): the variant choice that sends no variant, which
    /// the server offers custom OpenCode models with no inferable default.
    public static let defaultVariantChoiceId = "t3:default"
    public static let reasoningEffortIds = ["reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort", "thinking_level", "thought_level", "thinking"]

    /// `buildTraitsTriggerDisplay`: labels joined by " · ", Fast merged into the reasoning label.
    /// `ultrathink` is true when the prompt carries the Ultrathink prefix or word.
    /// `provider` is the driver: Codex's `serviceTier` folds into the speed (TraitsPicker.tsx:506-527).
    public static func triggerLabel(_ descriptors: [ProviderOptionDescriptor], ultrathink: Bool = false, provider: String? = nil) -> String {
        var fastFallback: String?, speed: String?, reasoningIndex = -1
        var labels: [String] = []
        let primary = descriptors.first { $0.type == .select }?.id
        for d in descriptors {
            if d.id == "fastMode", d.type == .boolean {
                speed = d.currentValue?.bool == true ? "Fast" : nil
                fastFallback = speed ?? "Normal"
                continue
            }
            // 6316 modelTraits.ts:131-137: Ultracode shows only while on, by its own label.
            if d.id == "ultracode", d.type == .boolean {
                if d.currentValue?.bool == true { labels.append(d.label) }
                continue
            }
            if provider == "codex", d.id == "serviceTier", d.type == .select {
                let value = currentValue(d)?.string
                let fast = d.options.first { $0.label == "Fast" }, ultrafast = d.options.first { $0.label == "Ultrafast" }
                let isFast = fast != nil && value == fast?.id, isUltrafast = ultrafast != nil && value == ultrafast?.id
                if ((fast != nil || ultrafast != nil) && value == "default") || isFast || isUltrafast {
                    speed = isUltrafast ? "Ultrafast" : isFast ? "Fast" : nil
                    fastFallback = d.options.first { $0.id == value }?.label ?? "Normal"
                    continue
                }
            }
            let label = ultrathink && d.id == primary ? "Ultrathink"
                : d.type == .boolean ? "\(d.label) \(d.currentValue?.bool == true ? "On" : "Off")"
                // Pi's thinking select shows its own label before a level is picked (#27397, modelTraits.ts:168-176 at 4928).
                : currentLabel(d) ?? (d.id == "thinking" ? d.label : nil)
            guard let label, !label.isEmpty else { continue }
            if reasoningIndex == -1, d.type == .select, reasoningIds.contains(d.id) { reasoningIndex = labels.count }
            labels.append(label)
        }
        if labels.isEmpty, let fastFallback { return fastFallback }
        if let speed {
            if reasoningIndex >= 0 { labels[reasoningIndex] += " \(speed)" } else { labels.append(speed) }
        }
        return labels.joined(separator: " · ")
    }

    // MARK: Ultrathink (packages/shared/src/model.ts:302-305, 510-529)

    public static let ultrathinkPrefix = "Ultrathink:\n"

    /// `isClaudeUltrathinkPrompt`: the word "ultrathink" anywhere.
    public static func isUltrathinkPrompt(_ text: String) -> Bool {
        text.range(of: #"\bultrathink\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// True when the body (without our prefix) names ultrathink, which locks the effort control.
    public static func ultrathinkInBody(_ text: String) -> Bool {
        isUltrathinkPrompt(text.replacingOccurrences(of: #"^Ultrathink:\s*"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    /// `applyClaudePromptEffortPrefix` for `ultrathink`: prefixes the prompt unless it is a slash command.
    public static func applyUltrathinkPrefix(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return ultrathinkPrefix }
        if t.range(of: #"^/[^\s/]+(\s|$)"#, options: .regularExpression) != nil || t.hasPrefix("Ultrathink:") { return t }
        return ultrathinkPrefix + t
    }

    /// Picking another effort strips the prefix.
    public static func stripUltrathinkPrefix(_ text: String) -> String {
        text.replacingOccurrences(of: #"^Ultrathink:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
    // MARK: Effort stepping (TraitsPicker.tsx:264-353, composerProviderState.tsx:169-218)

    /// One `composer.increaseEffort` or `composer.decreaseEffort` press: the new prompt and caret, and
    /// the selections to store, or nil options when only the Ultrathink prefix changed.
    public struct ReasoningStep: Equatable, Sendable {
        public let prompt: String
        /// UTF-16 offset into `prompt`.
        public let cursor: Int
        public let options: [ProviderOptionSelection]?
    }

    /// `getComposerReasoningStep`: moves the first reasoning select one option in `direction`, wrapping
    /// at both ends. Nil when the model has no reasoning select with two options or "ultrathink" sits in
    /// the prompt body. `cursor` is a UTF-16 offset into `prompt` and stays on the same character.
    public static func reasoningStep(model: ServerProviderModel?, options: [ProviderOptionSelection]?,
                                     prompt: String, cursor: Int, direction: Int) -> ReasoningStep? {
        let descriptors = descriptors(model, selections: withImplicitFastMode(model, options))
        let selects = descriptors.filter { $0.type == .select }
        let controlled = selects.first?.promptInjectedValues?.isEmpty == false && isUltrathinkPrompt(prompt)
        if controlled && ultrathinkInBody(prompt) { return nil }
        guard let d = selects.first(where: { reasoningIds.contains($0.id) }), d.options.count >= 2 else { return nil }
        let isPrimary = d.id == selects.first?.id
        let ordered = direction > 0 ? d.options : Array(d.options.reversed())
        // A value outside the catalog steps from the catalog default, or from the end when there is none.
        let position = [isPrimary && controlled ? "ultrathink" : currentValue(d)?.string, defaultChoice(d)]
            .lazy.compactMap { v in ordered.firstIndex { $0.id == v } }.first ?? -1
        for option in ordered[(position + 1)...] + ordered[..<max(position, 0)] {
            guard !option.id.isEmpty else { return nil }
            if d.promptInjectedValues?.contains(option.id) == true {
                // A slash command refuses the Ultrathink prefix, so skip that level.
                let next = applyUltrathinkPrefix(prompt)
                if next.hasPrefix(ultrathinkPrefix) { return step(prompt, cursor, to: next, options: nil) }
                continue
            }
            guard let picked = pick(descriptors, id: d.id, value: .string(option.id)) else { return nil }
            return step(prompt, cursor, to: isPrimary && controlled ? stripUltrathinkPrefix(prompt) : prompt, options: picked)
        }
        return nil
    }

    /// Keeps the caret on the same character: adding the prefix also trims the prompt, so the kept text
    /// starts right after the prefix (composerProviderState.tsx:207-213).
    private static func step(_ prompt: String, _ cursor: Int, to next: String, options: [ProviderOptionSelection]?) -> ReasoningStep {
        guard next != prompt else { return ReasoningStep(prompt: prompt, cursor: cursor, options: options) }
        let length = prompt.utf16.count, nextLength = next.utf16.count
        let leading = length - String(prompt.drop { $0.isWhitespace }).utf16.count
        let trimmedLength = prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        let keptStart = options != nil ? 0 : nextLength - trimmedLength
        let offset = options != nil ? nextLength - length : keptStart - leading
        return ReasoningStep(prompt: next, cursor: min(nextLength, max(keptStart, cursor + offset)), options: options)
    }
}

/// Redesign's "Older models" (the user, 2026-11-21: "i only want to see the latest frontier ones"): a provider's models
/// grouped by tier, the name without its version number, so GPT-6.2-Sol, GPT-6-Sol and GPT-5.6-Sol are one tier and
/// Claude Opus 5.5 and Claude Opus 5.1 another. The highest version in each tier is current and the rest are older.
public enum ModelGenerations {
    /// The slugs of the older models among `models`: those the server marks legacy, and those a higher version of the
    /// same tier replaced. Custom models, names with no version and every slug in `keep` (the selected model and the
    /// favorites) never count as older.
    // ponytail: guesses from names; a "Pro" tier named like a version slips through. Drop the name rule once the server
    // marks every replaced model `isLegacy`.
    public static func older(_ models: [ServerProviderModel], keep: Set<String> = []) -> Set<String> {
        let parsed = models.map { m in (m, m.isCustom ? nil : tierAndVersion(m.name.isEmpty ? m.slug : m.name)) }
        var newest: [String: [Int]] = [:]
        for case let (_, (tier, version)?) in parsed {
            if let top = newest[tier], compare(version, top) <= 0 { continue }
            newest[tier] = version
        }
        var out = Set<String>()
        for (m, parts) in parsed where !keep.contains(m.slug) && !m.isCustom {
            if m.isLegacy == true { out.insert(m.slug); continue }
            guard let (tier, version) = parts, let top = newest[tier] else { continue }
            if compare(version, top) < 0 { out.insert(m.slug) }
        }
        return out
    }

    /// The name split into its tier and its version: the first word that is a number (`6.2`, `v4`), the rest joined.
    /// Nil when no word is a number.
    static func tierAndVersion(_ name: String) -> (tier: String, version: [Int])? {
        let words = name.lowercased().split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" || $0 == "/" })
        guard let i = words.firstIndex(where: { version($0) != nil }), let v = version(words[i]) else { return nil }
        var rest = words; rest.remove(at: i)
        return (rest.joined(separator: " "), v)
    }

    private static func version(_ word: Substring) -> [Int]? {
        let digits = word.first == "v" ? word.dropFirst() : word
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    /// Part by part as numbers, a missing part as 0, so 6.2 > 6.1 > 6 > 5.6 and 6 == 6.0.
    static func compare(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}
