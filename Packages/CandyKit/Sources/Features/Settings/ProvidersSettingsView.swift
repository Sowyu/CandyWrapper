import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// Settings > Providers logic (ProviderSettingsPanel.tsx, ProviderInstanceCard.tsx, ProviderModelsSection.tsx,
/// providerStatus.ts, providerDriverMeta.ts).
public enum ProvidersLogic {
    /// `providerInstanceFieldsDropped` (#48964): an older server saves an instance without the fields its schema
    /// lacks, like `usageAccess`.
    public static func fieldsDropped(sent: JSONValue, saved: JSONValue?) -> Bool {
        guard let saved, let fields = sent.objectValue else { return false }
        return fields.contains { key, value in key != "config" && value != .null && saved[key] == nil }
    }

    /// `providerClients` in presentation order: driver, label, whether it has a default instance
    /// (6316 client-runtime providerClients.ts:50-74). 6316 dropped Grok's client, so its instances list last.
    public static let drivers: [(driver: String, label: String, hasDefault: Bool)] = [
        ("codex", "Codex", true), ("claudeAgent", "Claude", true), ("cursor", "Cursor", true), ("fx", "fx", true),
        ("opencode", "OpenCode", true), ("antigravity", "Antigravity", true), ("kiro", "Kiro", true), ("muse", "Muse Code", true),
        ("pi", "Pi", true), ("acpRegistry", "ACP Registry", false),
    ]

    /// T3 3814 provider-fx/src/client.ts:12-16. Older runtimes must never receive an fx mutation.
    public static func addableDrivers(providers: [ServerProvider]) -> [(driver: String, label: String, hasDefault: Bool)] {
        drivers.filter { $0.driver != "acpRegistry" && ($0.driver != "fx" || providers.contains { $0.driver == "fx" }) }
    }

    public static func label(_ driver: String) -> String? { drivers.first { $0.driver == driver }?.label }

    public struct UpdateMachine: Sendable {
        public var environmentId: String
        public var label: String
        public var candidates: [ServerProvider]
    }

    /// `useProviderUpdates().machines` (6316 ProviderUpdatesAction.tsx:88-109): each machine with one-click updates.
    public static func updateMachines(_ environments: [(id: String, label: String, providers: [ServerProvider])]) -> [UpdateMachine] {
        environments.compactMap { e in
            let candidates = ProviderUpdateCandidates.candidates(e.providers).filter { ProviderUpdateCandidates.canOneClick($0, among: e.providers) }
            return candidates.isEmpty ? nil : UpdateMachine(environmentId: e.id, label: e.label, candidates: candidates)
        }
    }

    /// `readsUsage` (6316 ProviderInstanceCard.tsx:1006-1008): the Usage page reads this driver (`PROVIDER_PRESENTATION`).
    public static func readsUsage(_ driver: String) -> Bool { UsageProviderKind.allCases.contains { $0.driverKind == driver } }

    /// Whether the server asks before reading usage (#43948, 2026-11-27). No capability marks it, so the switch shows on
    /// servers with `hostPressure` (70709c4d4d, the next day) or where an answer is already saved; a 5258 server would
    /// ignore the key.
    // ponytail: capability proxy, switch to a real usage access capability if T3 adds one.
    public static func asksUsageAccess(capabilities: Set<String>, instance: JSONValue) -> Bool {
        capabilities.contains("hostPressure") || instance["usageAccess"]?.stringValue != nil
    }

    /// One card in the list (`InstanceRow`).
    public struct Row: Equatable, Sendable {
        public var instanceId: String
        public var instance: JSONValue
        public var driver: String
        public var isDefault: Bool
        public var isDirty: Bool
        public var enabled: Bool { ProjectSettings.providerInstanceEnabled(instance) }
    }

    /// `rows`: each driver's default slot (Codex and Claude always; others when configured or enabled), then its
    /// other instances, then instances of drivers this build doesn't ship. Cursor shows only when the server has it.
    public static func rows(settings: ServerSettingsValues, providers: [ServerProvider], target: String? = nil) -> [Row] {
        let configured = settings["providerInstances"].objectValue ?? [:]
        let visible = drivers.filter { driver in
            (driver.driver != "cursor" || providers.contains { $0.instanceId.rawValue == "cursor" })
                && (driver.driver != "fx" || providers.contains { $0.driver == "fx" })
        }
        var byDriver: [String: [(String, JSONValue)]] = [:]
        for (id, instance) in configured.sorted(by: { $0.key < $1.key }) {
            byDriver[instance["driver"]?.stringValue ?? "", default: []].append((id, instance))
        }
        var rows: [Row] = []
        for d in visible {
            let explicit = configured[d.driver]
            let effective = explicit ?? .object(["driver": .string(d.driver)])
            let isDirty = explicit != nil
            // An instance of another driver can own this id; it is listed under its own driver (#51499).
            let takenByOtherDriver = explicit != nil && explicit?["driver"]?.stringValue != d.driver
            if (d.hasDefault || isDirty) && !takenByOtherDriver && (d.driver == "codex" || d.driver == "claudeAgent" || isDirty
                                             || ProjectSettings.providerInstanceEnabled(effective) || d.driver == target) {
                rows.append(Row(instanceId: d.driver, instance: effective, driver: d.driver, isDefault: true, isDirty: isDirty))
            }
            for (id, instance) in byDriver[d.driver] ?? [] where id != d.driver {
                rows.append(Row(instanceId: id, instance: instance, driver: d.driver, isDefault: false, isDirty: true))
            }
        }
        let known = Set(visible.map(\.driver))
        for (driver, list) in byDriver.sorted(by: { $0.key < $1.key }) where !known.contains(driver) {
            for (id, instance) in list {
                rows.append(Row(instanceId: id, instance: instance, driver: driver, isDefault: false, isDirty: true))
            }
        }
        return rows
    }

    /// Redesign's headline for a provider switched on here that the server reports as disabled.
    public static let serverOffHeadline = "Off on this server"

    /// `getProviderSummary`.
    public static func summary(_ p: ServerProvider?) -> (headline: String, detail: String?) {
        guard let p else { return ("Checking provider status", "Waiting for the server to report installation and authentication details.") }
        if !p.enabled || p.status.rawValue == "disabled" {
            return ("Disabled", p.message ?? "This provider is installed but disabled for new sessions in T3 Code.")
        }
        // The first check reports installed false, so it read Not found until it ended (6360 providerStatus.ts:80, #58182).
        if WelcomePageLogic.state(p, settings: nil) == .checking { return ("Checking provider status", p.message) }
        if !p.installed { return ("Not found", p.message ?? "CLI not detected on PATH.") }
        let authLabel = p.auth?["label"]?.stringValue ?? p.auth?["type"]?.stringValue
        switch p.auth?["status"]?.stringValue {
        case "unauthenticated": return (authLabel.map { "Not authenticated · \($0)" } ?? "Not authenticated", p.message)
        default: break
        }
        if isAntigravitySignInUnchecked(p) { return ("Installed · Sign-in not checked", p.message) }
        if p.status.rawValue == "warning" { return ("Needs attention", p.message ?? "The provider is installed, but the server could not fully verify it.") }
        if p.status.rawValue == "error" { return ("Unavailable", p.message ?? "The provider failed its startup checks.") }
        if p.auth?["status"]?.stringValue == "authenticated" { return (authLabel.map { "Authenticated · \($0)" } ?? "Authenticated", p.message) }
        return ("Available", p.message)
    }

    /// `isAntigravitySignInUnchecked` (providerStatus.ts:27-39, #18623): Antigravity's health check verifies the
    /// install, not the Google sign-in. API key and Agent Platform warnings still need attention.
    static func isAntigravitySignInUnchecked(_ p: ServerProvider) -> Bool {
        let type = p.auth?["type"]?.stringValue
        return p.driver == "antigravity" && p.installed && p.status.rawValue == "warning" && p.auth?["status"]?.stringValue == "unknown"
            && (type == nil || type == "oauth-personal" || type == "oauth-business")
    }

    /// `getProviderStatusKey` (providerStatus.ts:41-45): disabled, neutral (no dot) or the server's status.
    public static func statusKey(_ p: ServerProvider?) -> String {
        if let p, !p.enabled { return "disabled" }
        if let p, isAntigravitySignInUnchecked(p) { return "neutral" }
        return p?.status.rawValue ?? "warning"
    }

    /// `getProviderVersionLabel`.
    public static func versionLabel(_ version: String?) -> String? {
        guard let version, !version.isEmpty else { return nil }
        if let m = version.firstMatch(of: /^agy_acp_server_(\d{4})(\d{2})(\d{2})_\d+(?:_(\w+))?$/) {
            return "\(m.1)-\(m.2)-\(m.3)" + (m.4.map { " \($0)" } ?? "")
        }
        return version.first?.isNumber == true ? "v\(version)" : version
    }

    /// The custom models in an instance's config (`readConfigCustomModels`): a string or `{slug, name?}`.
    public static func customModels(_ instance: JSONValue) -> [(slug: String, name: String, raw: JSONValue)] {
        (instance["config"]?["customModels"]?.arrayValue ?? []).compactMap { entry in
            if let s = entry.stringValue { return (s, s, entry) }
            guard let slug = entry["slug"]?.stringValue else { return nil }
            return (slug, entry["name"]?.stringValue ?? slug, entry)
        }
    }

    public struct DisplayModel: Equatable, Sendable {
        public var slug: String
        public var name: String
        public var isCustom: Bool
        public var capabilities: [String]
    }

    /// `placedHiddenSet` (ProviderModelsSection.tsx:166-170): a held model sits where it was before its own toggle.
    public static func placedHidden(_ hidden: Set<String>, held: [String: Bool]) -> Set<String> {
        hidden.subtracting(held.filter { !$0.value }.keys).union(held.filter(\.value).keys)
    }

    /// `deriveProviderModelsForDisplay` then `groupModelsForDisplay`: favorites, visible, hidden; each in the
    /// saved order, then the server's.
    public static func displayModels(live: [ServerProviderModel], custom: [(slug: String, name: String, raw: JSONValue)],
                                     favorites: Set<String>, hidden: Set<String>, order: [String]) -> [DisplayModel] {
        // Reasoning is the norm, so only its absence is labeled, and only when another model has it.
        let flag = live.contains { $0.optionDescriptors.contains(where: \.isReasoningControl) }
        var models = live.filter { !$0.isCustom }.map { DisplayModel(slug: $0.slug, name: $0.name, isCustom: false, capabilities: capabilities($0, flagMissingReasoning: flag)) }
        // A custom entry with a built-in slug only renames that built-in on the server, so the built-in row already
        // shows it (ProviderInstanceCard.tsx:183-199, T3 3105 ffb4af8d5).
        let builtIn = Set(models.map(\.slug))
        models += custom.filter { !builtIn.contains($0.slug) }.map { c in
            DisplayModel(slug: c.slug, name: c.name, isCustom: true, capabilities: live.first { $0.slug == c.slug }.map { capabilities($0, flagMissingReasoning: false) } ?? [])
        }
        // ProviderModelsSection.tsx (#23479): a favorite the provider no longer reports keeps a row, so its star can be cleared.
        let reported = Set(models.map(\.slug))
        models += favorites.subtracting(reported).sorted().map { DisplayModel(slug: $0, name: $0, isCustom: false, capabilities: []) }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let original = Dictionary(models.enumerated().map { ($1.slug, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = models.sorted { l, r in
            let lf = favorites.contains(l.slug), rf = favorites.contains(r.slug)
            if lf != rf { return lf }
            switch (rank[l.slug], rank[r.slug]) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return original[l.slug]! < original[r.slug]!
            }
        }
        func isHidden(_ m: DisplayModel) -> Bool { !m.isCustom && hidden.contains(m.slug) }
        return sorted.filter { favorites.contains($0.slug) } + sorted.filter { !favorites.contains($0.slug) && !isHidden($0) }
            + sorted.filter { !favorites.contains($0.slug) && isHidden($0) }
    }

    /// `describeModelCapabilities` (ProviderModelsSection.tsx:39-67): Fast mode, then No reasoning for a discovered
    /// model without a reasoning control while others have one. Custom models and the alias slugs prove nothing.
    static func capabilities(_ m: ServerProviderModel, flagMissingReasoning: Bool) -> [String] {
        let d = m.optionDescriptors
        var labels: [String] = []
        if d.contains(where: { $0.id == "fastMode" || ($0.id == "serviceTier" && $0.type == .select && $0.options.contains { $0.id == "fast" || $0.label == "Fast" }) }) {
            labels.append("Fast mode")
        }
        if flagMissingReasoning, !m.isCustom, !["default", "auto"].contains(m.slug), !d.contains(where: \.isReasoningControl) {
            labels.append("No reasoning")
        }
        return labels
    }

    /// `handleAdd`'s validation: nil when the slug can be added.
    public static func customModelError(_ input: String, live: [DisplayModel], custom: [String]) -> String? {
        let slug = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if slug.isEmpty { return "Enter a model slug." }
        if live.contains(where: { !$0.isCustom && $0.slug == slug }) { return "That model is already built in." }
        if slug.count > 256 { return "Model slugs must be 256 characters or less." }
        if custom.contains(slug) { return "That custom model is already saved." }
        return nil
    }

    /// `nextHiddenModelsForBulkToggle`: hide every built-in model, or show them all when all are hidden.
    public static func bulkToggle(_ models: [DisplayModel], hidden: [String]) -> [String] {
        let builtIn = models.filter { !$0.isCustom }.map(\.slug)
        if builtIn.allSatisfy(hidden.contains) { return hidden.filter { !builtIn.contains($0) } }
        var seen = Set<String>()
        return (hidden + builtIn).filter { seen.insert($0).inserted }
    }

    /// Runtime fields per driver (each driver's settings schema, `providerSettingsForm` annotations, in `order`).
    public struct Field: Sendable {
        public var key, title, detail, placeholder: String; public var secret = false; public var redacted = false; public var options: [(String, String)] = []; public var defaultValue = ""
        /// The field schema's pattern, checked on the trimmed text (`fieldAcceptsString`, ProviderSettingsForm.tsx:96-101).
        public var pattern: String?
        /// `field.accepts`: an empty value clears the field, so it always passes.
        public func accepts(_ text: String) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let pattern, !trimmed.isEmpty else { return true }
            return trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }
    public static func fields(_ driver: String, config: JSONValue? = nil) -> [Field] {
        func binary(_ name: String, _ detail: String) -> Field { Field(key: "binaryPath", title: "Binary path", detail: detail, placeholder: name) }
        switch driver {
        case "fx": return [binary("fx", "Path to the fx binary. All fx instances on this machine share its fx login.")]
        case "codex": return [binary("codex", "Path to the Codex binary used by this instance."),
                              Field(key: "homePath", title: "CODEX_HOME path", detail: "Custom Codex home and config directory.", placeholder: "~/.codex"),
                              Field(key: "shadowHomePath", title: "Shadow home path",
                                    detail: "Account-specific Codex home. Keeps auth.json separate while sharing state from CODEX_HOME.",
                                    placeholder: "~/.codex-t3/personal"),
                              Field(key: "launchArgs", title: "Launch arguments", detail: "Additional CLI arguments passed to codex app-server on session start.",
                                    placeholder: "")]
        case "claudeAgent": return [binary("claude", "Path to the Claude binary used by this instance."),
                                    Field(key: "homePath", title: "CLAUDE_CONFIG_DIR path",
                                          detail: "Custom Claude home and config directory. Keeps .claude.json and .claude separate.", placeholder: "~/.claude"),
                                    Field(key: "autoCompactWindow", title: "Auto-compact after",
                                          detail: "Compact after 100,000 to 1,000,000 tokens. Leave empty to use Claude's default.", placeholder: "e.g. 300000",
                                          pattern: #"^(?:|[1-9]\d{5}|1000000)$"#),  // contracts settings.ts:764,823-825
                                    // contracts settings.ts:710-725.
                                    Field(key: "idleCompaction", title: "Compact idle threads",
                                          detail: "When to compact an idle thread over 200,000 tokens: after you return, just before its prompt cache expires, or never. Overrides the default in General settings.",
                                          placeholder: "", options: ServerSettingsValues.instanceIdleCompactionModes.map { ($0.value, $0.label) }, defaultValue: "default"),
                                    Field(key: "launchArgs", title: "Launch arguments", detail: "Additional CLI arguments passed on session start.",
                                          placeholder: "e.g. --chrome")]
        case "grok": return [binary("grok", "Path to the Grok CLI binary.")]
        case "muse": return [binary("muse", "Path to the Muse Code binary on this environment. Sign in with muse login on that host.")]
        case "pi": return [binary("pi", "Path to the Pi coding agent binary."),
                           Field(key: "launchArgs", title: "Launch arguments", detail: "Additional CLI arguments passed to pi --mode rpc on session start.", placeholder: "")]
        case "opencode": return [binary("opencode", "Path to the OpenCode binary."),
                                 Field(key: "serverUrl", title: "Server URL", detail: "Leave blank to let T3 Code spawn the server when needed.",
                                       placeholder: "http://127.0.0.1:4096"),
                                 Field(key: "serverPassword", title: "Server password", detail: "Stored separately on the host.", placeholder: "Optional",
                                       secret: true, redacted: true)]
        case "antigravity":
            let fields = [
            Field(key: "authMethod", title: "Sign-in method", detail: "Google account and Gemini Enterprise use your existing plan. Gemini API key and Agent Platform charge per use to your key or Google Cloud project.", placeholder: "", options: [("oauth-personal", "Google account"), ("oauth-business", "Gemini Enterprise"), ("gemini-api-key", "Gemini API key"), ("agent-platform", "Agent Platform (Vertex AI)")], defaultValue: "oauth-personal"),
            Field(key: "apiKey", title: "API key", detail: "Gemini or Vertex AI express key. Stored separately on the host.", placeholder: "Optional", secret: true, redacted: true),
            Field(key: "gcpProject", title: "GCP project", detail: "Required for Gemini Enterprise. Agent Platform uses it when no API key is set.", placeholder: "my-project-id"),
            Field(key: "gcpLocation", title: "GCP location", detail: "Region for Gemini Enterprise or Agent Platform.", placeholder: "us-central1"),
            binary("Automatic", "Custom ACP executable. Leave empty to select automatically.")]
            // `visibleWhen` (#40494, settings.ts:888-947, ProviderSettingsForm.tsx:309-325): a field hides only while
            // it is empty and the sign-in method, unset meaning its first option, does not use it.
            // Without a config every field is listed, as `deriveProviderSettingsFields` does without a value.
            guard let config else { return fields }
            let method = config["authMethod"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "oauth-personal"
            let uses: [String: [String]] = ["apiKey": ["gemini-api-key", "agent-platform"],
                                            "gcpProject": ["oauth-business", "agent-platform"], "gcpLocation": ["oauth-business", "agent-platform"]]
            let configured = { (key: String) in
                guard let value = config[key] else { return false }
                return value != .null && value.stringValue != ""
            }
            return fields.filter { f in uses[f.key].map { $0.contains(method) || configured(f.key) } ?? true }
        case "acpRegistry":
            let local = config?["source"]?.stringValue == "local"
            return [Field(key: "source", title: "ACP source", detail: "", placeholder: "", options: [("registry", "ACP Registry"), ("local", "Local command")], defaultValue: "registry"),
                Field(key: "agentId", title: "Registry agent ID", detail: "Agent identifier from the official ACP Registry, for example 'devin'.", placeholder: "devin"),
                Field(key: "commandPath", title: "Executable override", detail: "Executable on this environment. For registry agents, this overrides the distribution executable while keeping its arguments and environment.", placeholder: "Registry default"),
                Field(key: "authMethodId", title: "Authentication method", detail: "Optional ACP authentication method ID. By default, the first agent-managed method is selected.", placeholder: "auto")].filter { !local || ["source", "commandPath"].contains($0.key) }
        default: return []
        }
    }

    /// `nextProviderConfigWithFieldValue` with `clearWhenEmpty: "omit"`: an empty value drops the key.
    public static func config(_ instance: JSONValue, set key: String, to value: String) -> JSONValue {
        var o = instance.objectValue ?? [:]
        var config = o["config"]?.objectValue ?? [:]
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && !(o["driver"]?.stringValue == "antigravity" && key == "binaryPath") && !(o["driver"]?.stringValue == "acpRegistry" && key == "agentId") { config.removeValue(forKey: key) } else { config[key] = .string(trimmed) }
        if config.isEmpty { o.removeValue(forKey: "config") } else { o["config"] = .object(config) }
        return .object(o)
    }
}

/// Settings > Providers (ProviderSettingsPanel.tsx `EnvironmentProviderSettings`): one environment's provider
/// instances as a list beside the selected instance's editor, then the health check interval.
public final class ProvidersSettingsView: ScopedSettingsPage {
    private let placeholder = SettingsNoticeView("")
    let providers = ProvidersSectionView()
    private var healthRow: SettingsRowView!
    private let health = NumberFieldView(value: 300, size: .sm)
    private let healthUnit = LabelView("seconds", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var selected: String?
    private var refreshing = false
    private var expandedModelAdd: Set<String> = []
    /// `heldPlacements` (#31637, ProviderModelsSection.tsx:153-175): per instance, a model toggled on its own keeps the
    /// group it was in before, until a bulk toggle or a new page regroups the list. The value is "placed as hidden".
    private var heldPlacements: [String: [String: Bool]] = [:]
    /// Per instance: the variables the rows last matched or published, and the rows (`ProviderEnvironmentSection` state).
    private var environmentDrafts: [String: (published: [ProviderEnvironmentLogic.Variable], rows: [ProviderEnvironmentLogic.Draft])] = [:]
    private var environmentDraftId = 0
    /// Rows added here, and the variable names each instance's server has delivered (#30115).
    private var localEnvironmentDraftIds = Set<Int>()
    private var environmentSeenNames: [String: Set<String>] = [:]
    /// Instances with an update request in flight (`updatingProviderInstanceIds`).
    private var updatingInstances: Set<String> = []
    /// The instance the editor was built for.
    private var editorInstance: String?
    /// The open editor's Unrestricted switch, kept in step with the server while that editor stays up.
    private weak var unrestrictedSwitchView: SwitchView?
    private var unrestrictedSwitchInstance: String?
    private var unrestrictedSwitch: (String, SwitchView)? {
        get { unrestrictedSwitchView.flatMap { v in unrestrictedSwitchInstance.map { ($0, v) } } }
        set { unrestrictedSwitchInstance = newValue?.0; unrestrictedSwitchView = newValue?.1 }
    }
    /// The managed Codex setup and Runtime fold of the open editor, kept across rebuilds so a sign-in in
    /// progress and the fold's state survive each provider snapshot (React keeps them by key).
    private var codexViews: (key: String, setup: CodexSetupView, runtime: FoldedSettingsSectionView, fields: CodexManagedRuntimeFields)?
    private let usageProviders = SettingsSectionView(title: "Usage providers", rows: [])
    private let addHub = ButtonView("Add hub", icon: .plus, variant: .outline, size: .xs)
    private var updatingCursor = false
    private lazy var textGenerators = TextGeneratorsSection(context: context)

    private struct ListInput: Equatable {
        var row: ProvidersLogic.Row
        var provider: ServerProvider?
        var environment: SettingsScopeEnvironment
        var projectIds: [String]
        var projectOverride: Bool??
        var selected: Bool
        var updating: Bool
    }
    private struct EditorInput: Equatable {
        var list: ListInput
        var favorites: [ModelFavorite]
        var preferences: JSONValue?
        var addOpen: Bool
        var drafts: [ProviderEnvironmentLogic.Draft]
    }
    private var listCache: [String: (ListInput, ProviderListRow)] = [:]
    private var editorInput: EditorInput?
    private struct ModelsInput: Equatable {
        var row: ProvidersLogic.Row
        var models: [ServerProviderModel]
        var favorites: [ModelFavorite]
        var preferences: JSONValue?
        var environment: String
        var canWrite: Bool
        var shared: Bool
    }
    private var modelsCache: (ModelsInput, SettingsSectionView, ProviderModelsView)?

    /// The checked label reads the live timestamps; the cards do not display them.
    private static func contentProvider(_ provider: ServerProvider?) -> ServerProvider? {
        guard var provider else { return nil }
        provider.checkedAt = nil
        provider.workspaceSnapshots = provider.workspaceSnapshots?.map { snapshot in
            var snapshot = snapshot
            snapshot.checkedAt = ""
            return snapshot
        }
        provider.usageLimits?.checkedAt = ""
        if var advisory = provider.versionAdvisory?.objectValue {
            advisory.removeValue(forKey: "checkedAt")
            provider.versionAdvisory = .object(advisory)
        }
        return provider
    }

    public init(context: SettingsPageContext) {
        super.init(context: context)
        sentence.singleEnvironment = true
        anchors["providers"] = providers
        healthRow = buildHealth()
        anchors["usage-providers"] = usageProviders
        addHub.iconSize = 12
        usageProviders.headerAction = addHub
        addHub.action = { [weak self] in self?.openAddHub() }
        // 6316 ProviderSettingsPanel.tsx:1184-1200 (#55152): first in Advanced, no reset. A 5258 server lacks the key.
        // ponytail: not disabled for a client without providers:manage, the server refuses the write; gate it when hosts grant less
        let autoUpdate = serverSwitch("provider-auto-update",
                                      "Install newer provider CLIs when no agent is working. Needs provider update checks; pinned or manually installed CLIs are left alone.",
                                      key: "autoUpdateProviders", reset: nil, label: "Automatically update provider CLIs")
        binder.add { [weak self, weak autoUpdate] in
            guard let self else { return }
            autoUpdate?.isHidden = !self.context.scope.allStore("autoUpdateProviders")
        }
        var advancedRows: [any SettingsGroupRow] = [autoUpdate, healthRow!]
        if !DesignGeometry.usesClassic(self) { advancedRows.append(idleCompactionRow()) }
        // Text generators sit between Usage providers and Advanced (ProviderSettingsPanel.tsx:1148-1165 at 4928).
        textGenerators.host = self
        anchors["text-generators"] = textGenerators.section
        body = [placeholder, providers, usageProviders, textGenerators.section, section(nil, "Advanced", advancedRows)]
        providers.add.action = { [weak self] in self?.openAddProvider() }
        providers.addRow.action = { [weak self] in self?.openAddProvider() }
        providers.refresh.action = { [weak self] in self?.refreshProviders() }
        binder.add { [weak self] in self?.update() }
    }

    /// `selectSingleEnvironmentScope`: the chosen environment, else the primary, else the first connected.
    var environment: SettingsScopeEnvironment? { context.scope.singleEnvironment }

    private func update() {
        let scope = context.scope
        sentence.impliedMachine = environment?.id
        sentence.refresh()
        guard let env = environment, let settings = env.settings else {
            placeholder.message = scope.selection.machine != nil ? "Reconnect \(scope.label) to set up its providers." : "Connect an environment to set up its providers."
            setHidden(placeholder, false)
            setHidden(providers, true)
            for item in body.dropFirst(2) { setHidden(item, true) }
            listCache = [:]
            editorInput = nil
            modelsCache = nil
            return
        }
        setHidden(placeholder, true)
        setHidden(providers, false)
        for item in body.dropFirst(2) { setHidden(item, false) }
        let live = context.configs[env.id]?.providers ?? []
        let rows = ProvidersLogic.rows(settings: settings, providers: live)
        let chosen = rows.first { $0.instanceId == selected } ?? rows.first
        providers.add.isEnabled = env.canWrite
        providers.addRow.isEnabled = env.canWrite
        providers.refresh.isEnabled = !refreshing
        // `ProviderUpdatesAction` (6316 ProviderUpdatesAction.tsx:88-109, 140-178): every connected machine this
        // connection may manage, with its one-click provider updates.
        let machines = ProvidersLogic.updateMachines(context.scope.connected.filter(\.canWrite).map { e in
            (e.id, e.label, context.configs[e.id]?.providers ?? [])
        })
        providers.setUpdates(machines.isEmpty && !updatingAll ? nil : (updatingAll ? "Updating…" : "Update all"),
                             tooltip: machines.map { m in "\(m.label): " + m.candidates.map { ProvidersLogic.label($0.driver) ?? $0.driver }.joined(separator: ", ") }
                                .joined(separator: "\n"))
        providers.update.isEnabled = !updatingAll
        providers.update.action = { [weak self] in self?.updateAll(machines) }
        let last = live.map { $0.checkedAt ?? "" }.max()
        providers.setChecked(refreshing ? "Refreshing providers" : last.map { iso -> String in
            let label = TimestampFormat.formatRelativeTimeLabel(iso, nowMs: context.nowMs())
            return label.isEmpty ? "Checked unavailable" : "Checked \(label)"
        })
        // The project's checkouts on this environment (settings.providers.tsx:28-34). Servers without
        // `projectProviderInstanceOverrides` would drop the patch, so they keep the machine switch (ProviderSettingsPanel.tsx:588-593).
        let projectIds = scope.isProjectScope && env.capabilities.contains("projectProviderInstanceOverrides")
            ? scope.targets.filter { $0.environmentId == env.id }.compactMap(\.projectId) : []
        var nextCache: [String: (ListInput, ProviderListRow)] = [:]
        func input(_ row: ProvidersLogic.Row) -> ListInput {
            ListInput(row: row, provider: Self.contentProvider(live.first { $0.instanceId.rawValue == row.instanceId }),
                      environment: env, projectIds: projectIds,
                      projectOverride: projectIds.first.map { ProjectSettings.providerOverride(settings, projectId: $0, instanceId: row.instanceId) },
                      selected: row.instanceId == chosen?.instanceId, updating: updatingInstances.contains(row.instanceId))
        }
        providers.list = rows.map { row in
            let state = input(row)
            if let cached = listCache[row.instanceId], cached.0 == state {
                nextCache[row.instanceId] = cached
                return cached.1
            }
            let p = live.first { $0.instanceId.rawValue == row.instanceId }
            let override = projectIds.first.map { ProjectSettings.providerOverride(settings, projectId: $0, instanceId: row.instanceId) }
            let item = ProviderListRow(row: row, provider: p, enabled: override.map { $0 ?? row.enabled })
            item.isSelected = row.instanceId == chosen?.instanceId
            item.onSelect = { [weak self] in self?.selected = row.instanceId; self?.refresh() }
            if projectIds.isEmpty {
                item.toggle.isEnabled = env.canWrite
                item.toggle.onChange = { [weak self] on in self?.setEnabled(row, on, env: env.id) }
            } else {
                item.toggle.isEnabled = env.canWrite
                item.toggle.onChange = { [weak self] on in self?.writeProjectOverride(row, on, projectIds: projectIds, env: env.id) }
                if let value = override ?? nil {
                    item.overrideControls = projectOverrideControls(row, projectEnabled: value, readOnly: !env.canWrite, projectIds: projectIds, env: env.id)
                }
            }
            let name = row.instance["displayName"]?.stringValue ?? ProvidersLogic.label(row.driver) ?? row.driver
            item.advisory = advisoryButton(row, provider: p, readOnly: !env.canWrite, displayName: name, micro: true)
            if updatingInstances.contains(row.instanceId) || ProviderVersionAdvisoryLogic.isUpdating(p) {
                item.updateProgress = (ProviderVersionAdvisoryLogic.isUpdating(p) ? p?.updateState?.message : nil) ?? "Starting update"
            }
            nextCache[row.instanceId] = (state, item)
            return item
        }
        listCache = nextCache
        if let chosen {
            // A server echo arriving while a field of the same editor has focus would drop what is being typed
            // (T3's inputs keep their draft across renders). Keep that editor; its writes read the live instance.
            let editing = editorInstance == chosen.instanceId && editorInput?.list.environment.id == env.id
                && providers.editor?.isFirstResponderInside == true
            let preferences = context.modelPreferences?(env.id) ?? ([], .object([:]))
            var state = EditorInput(list: input(chosen), favorites: preferences.favorites.filter { $0.provider.rawValue == chosen.instanceId },
                                    preferences: preferences.providers[chosen.instanceId], addOpen: expandedModelAdd.contains(chosen.instanceId),
                                    drafts: environmentDrafts[chosen.instanceId]?.rows ?? [])
            if !editing, editorInput != state {
                providers.editor = editor(chosen, provider: live.first { $0.instanceId.rawValue == chosen.instanceId }, env: env)
                editorInstance = chosen.instanceId
                state.drafts = environmentDrafts[chosen.instanceId]?.rows ?? []
                editorInput = state
            }
            if let (id, toggle) = unrestrictedSwitch, id == chosen.instanceId, let live = liveInstance(id) {
                toggle.isOn = UnrestrictedAccess.isOn(live)
            }
        } else {
            providers.editor = nil
            editorInstance = nil
            editorInput = nil
            modelsCache = nil
        }
        providers.needsLayout = true
        // Health check interval: the resolved value against the profile's preset.
        let s = ServerSettingsValues(.object(settings.raw))
        let seconds = (BackgroundActivity.resolveServer(s).providerHealthRefreshInterval / 1000).rounded()
        let preset = (BackgroundActivity.presets[BackgroundActivity.resolveServer(s).profile]!.providerHealthRefreshInterval / 1000).rounded()
        if !health.isFirstResponderInside { health.value = seconds }
        healthUnit.text = seconds == 1 ? "second" : "seconds"  // #53372
        healthUnit.frame.size.width = ceil(healthUnit.textWidth) + 1
        (healthRow.accessories.last as? ResetSlot)?.isShown = seconds != preset && env.canWrite
        health.isEnabled = env.canWrite
        updateUsageProviders(env, settings: s)
        textGenerators.update(env, settings: s)
    }

    private func openAddProvider() {
        guard let env = environment, env.canWrite, let window else { return }
        let ids = Set(env.settings?["providerInstances"].objectValue?.keys.map { $0 } ?? [])
        let dialog = ProviderAddWizardView(context: context, environment: env.id, label: env.label, existing: ids)
        let host = ModalHost.present(dialog, in: window)
        dialog.close = { [weak host] in host?.close() }
        dialog.onCreated = { [weak self] id in self?.selected = id; self?.refresh() }
        dialog.onAddChatGptAccount = { [weak self, weak host] in host?.close(animated: false); self?.openAddChatGptAccount(env.id) }
    }

    // MARK: Usage providers (UsageProviderSettings.tsx)

    /// 4928 dropped the setting, since Cursor usage now comes from the SDK account (T3 4c3a9d5818, PR #32448;
    /// 3824 packages/contracts/src/settings.ts:1300). Servers that still have it always send it.
    static func showsCursorKeychainToggle(platformOS: String?, settings: ServerSettingsValues) -> Bool {
        platformOS == "darwin" && settings.raw["cursorKeychainUsageEnabled"] != nil
    }

    /// The Cursor Keychain switch on a Mac server, then one row per CLIProxyAPI hub with Remove, or "No hubs configured."
    private func updateUsageProviders(_ env: SettingsScopeEnvironment, settings: ServerSettingsValues) {
        addHub.isHidden = !env.canWrite
        var rows: [any SettingsGroupRow] = []
        if Self.showsCursorKeychainToggle(platformOS: context.configs[env.id]?.platformOS, settings: settings) {
            let toggle = SwitchView(isOn: settings["cursorKeychainUsageEnabled"].boolValue == true)
            toggle.setAccessibilityLabel("Cursor account usage")
            toggle.isEnabled = env.canWrite && !updatingCursor
            toggle.onChange = { [weak self] on in self?.setCursorUsage(on, env: env.id) }
            rows.append(row("cursor-keychain-usage", title: "Cursor account usage",
                            detail: "Read your existing Cursor CLI login from macOS Keychain to show account history and monthly limits. macOS may ask you to allow access.",
                            control: toggle))
        }
        let sources = (settings["usageLimitSources"].objectValue ?? [:]).sorted { $0.key < $1.key }
        if sources.isEmpty {
            rows.append(SettingsRowView(title: "No hubs configured."))
        } else {
            for (id, source) in sources {
                let url = source["url"]?.stringValue ?? ""
                let label = source["label"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? url
                let enabled = source["enabled"]?.boolValue ?? true
                let remove = ButtonView("Remove", variant: .ghost, size: .xs)
                remove.isHidden = !env.canWrite
                remove.action = { [weak self] in self?.confirmRemoveHub(id: id, label: label, env: env.id) }
                // 5258 UsageProviderSettings.tsx:63: an `http` source names its kind.
                let kind = source["kind"]?.stringValue == "http" ? "HTTP quota source" : "CLI Proxy"
                rows.append(SettingsRowView(title: label, detail: kind + (enabled ? "" : " · Disabled") + (label != url ? " · \(url)" : ""), control: remove))
            }
        }
        usageProviders.group.rows = rows
    }

    private func setCursorUsage(_ on: Bool, env: String) {
        guard let request = context.request else { return }
        updatingCursor = true
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": .object(["cursorKeychainUsageEnabled": .bool(on)])]))
                self?.context.applySettings?(env, result)
                _ = try? await request(env, "server.refreshProviders", .object([:]))
            } catch {
                self?.context.toast?("Could not update Cursor account usage", "\(error)", .error)
            }
            self?.updatingCursor = false
            self?.refresh()
        }
    }

    /// Removing a hub deletes its stored management key, so it asks first.
    private func confirmRemoveHub(id: String, label: String, env: String) {
        guard let window else { return }
        let d = DialogView(kind: .alertDialog, title: "Remove \(label)?",
                           message: "The hub's management key is deleted from this server. Its accounts leave the Limits view; the hub itself is untouched. Add it again with the URL and key to bring them back.")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Remove hub", variant: .destructive)
        d.footerButtons = [cancel, ok]
        let host = ModalHost.present(d, in: window)
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak self, weak host] in
            host?.close()
            self?.writeHubPatch(env, .object([id: .null]))
        }
    }

    private func writeHubPatch(_ env: String, _ sources: JSONValue) {
        guard let request = context.request else { return }
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": .object(["usageLimitSources": sources])]))
                self?.context.applySettings?(env, result)
            } catch {
                self?.context.toast?("Could not update usage providers", "\(error)", .error)
            }
        }
    }

    /// `AddUsageLimitSourceDialog`: Hub URL, Management key and an optional Label; the key goes to that server only.
    private func openAddHub() {
        guard let env = environment, let window else { return }
        let d = DialogView(title: "Add a CLIProxyAPI hub",
                           message: "Show the quota of every account the hub pools, next to the providers on \(env.label). The key stays on that server.")
        d.maxWidth = 448
        let url = InputView(placeholder: "https://hub.example.ts.net:8318")
        let key = SecureInputView()
        let label = InputView(placeholder: "Defaults to the hub's host name")
        d.panelContent = [UsageHubFormView([("Hub URL", url), ("Management key", key), ("Label (optional)", label)])]
        let cancel = ButtonView("Cancel", variant: .outline)
        let add = ButtonView("Add hub")
        add.isEnabled = false
        d.footerVariant = .bare
        d.footerButtons = [cancel, add]
        let host = ModalHost.present(d, in: window)
        let validate: @MainActor (String) -> Void = { _ in
            add.isEnabled = !url.text.trimmingCharacters(in: .whitespaces).isEmpty && !key.text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        url.onChange = validate
        key.onChange = validate
        cancel.action = { [weak host] in host?.close() }
        add.action = { [weak self, weak host] in
            let u = url.text.trimmingCharacters(in: .whitespaces)
            var entry: [String: JSONValue] = ["kind": .string("cliproxy"), "url": .string(u),
                                              "managementKey": .string(key.text.trimmingCharacters(in: .whitespaces)), "enabled": .bool(true)]
            let l = label.text.trimmingCharacters(in: .whitespaces)
            if !l.isEmpty { entry["label"] = .string(l) }
            host?.close()
            self?.writeHubPatch(env.id, .object([UsageHubLogic.sourceId(u): .object(entry)]))
        }
        // AddUsageLimitSourceDialog.tsx (#36755): Enter in any field adds the hub once it's valid.
        let submit: @MainActor () -> Void = { if add.isEnabled { add.action?() } }
        url.onSubmit = submit
        key.onSubmit = submit
        label.onSubmit = submit
        DispatchQueue.main.async { window.makeFirstResponder(url) }
    }

    // MARK: Writes

    /// `server.updateSettings` with a `providerInstanceMutation` (usePersistEnvironmentProviderInstanceMutation).
    /// `confirmProviderInstanceRemoval` (4928 ProviderSettingsPanel.tsx): the question, then what goes.
    private func confirmRemoval(_ question: String, _ consequence: String = "", then remove: @escaping @MainActor () -> Void) {
        guard let confirm = context.confirm else { return remove() }
        confirm("\(question)\nIts saved settings, including any custom binary path, will be removed.\(consequence)", true, remove)
    }

    private func mutate(_ env: String, _ mutation: JSONValue, patch: [String: JSONValue] = [:], failure: String,
                        done: (@MainActor () -> Void)? = nil) {
        guard let request = context.request else { done?(); return }
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": .object(patch), "providerInstanceMutation": mutation]))
                self?.context.applySettings?(env, result)
                if let id = mutation["instanceId"]?.stringValue, let sent = mutation["instance"],
                   ProvidersLogic.fieldsDropped(sent: sent, saved: result["providerInstances"]?[id]) {
                    self?.context.toast?(failure, "This environment does not support this setting. Update T3 Code on it.", .error)
                }
            } catch {
                self?.context.toast?(failure, "\(error)", .error)
            }
            done?()
        }
    }

    /// The custom model list last sent per instance, until its reply lands.
    private var sentCustomModels: [String: [JSONValue]] = [:]

    /// customModelSaves.logic.ts (#36906): a second edit before the first save's reply builds on that save, so it keeps it.
    private func saveCustomModels(_ row: ProvidersLogic.Row, env: String, base: JSONValue, _ edit: ([JSONValue]) -> [JSONValue]) {
        let list = edit(sentCustomModels[row.instanceId] ?? base["config"]?["customModels"]?.arrayValue ?? [])
        var o = base.objectValue ?? [:]
        var config = o["config"]?.objectValue ?? [:]
        config["customModels"] = .array(list)
        o["config"] = .object(config)
        sentCustomModels[row.instanceId] = list
        mutate(env, .object(["operation": .string("upsert"), "instanceId": .string(row.instanceId), "instance": .object(o)]),
               failure: "Could not update provider instance") { [weak self] in
            if self?.sentCustomModels[row.instanceId] == list { self?.sentCustomModels[row.instanceId] = nil }
        }
    }

    private func upsert(_ row: ProvidersLogic.Row, _ next: JSONValue, env: String, patch: [String: JSONValue] = [:]) {
        mutate(env, .object(["operation": .string("upsert"), "instanceId": .string(row.instanceId), "instance": next]), patch: patch,
               failure: "Could not update provider instance")
    }

    /// `onUpdate` with `enabled`: disabling the text generation instance resets that model to the default.
    private func setEnabled(_ row: ProvidersLogic.Row, _ on: Bool, env: String) {
        var o = row.instance.objectValue ?? [:]
        o["enabled"] = .bool(on)
        var patch: [String: JSONValue] = [:]
        let settings = environment?.settings
        if !on, row.enabled, settings?["textGenerationModelSelection"]["instanceId"]?.stringValue == row.instanceId {
            patch["textGenerationModelSelection"] = ServerSettingsValues.fields["textGenerationModelSelection"]!.defaultValue
        }
        upsert(row, .object(o), env: env, patch: patch)
    }

    /// `writeProjectOverride` (ProviderSettingsPanel.tsx:931-940): every checkout of the project on this environment
    /// gets the same `enabled`, or drops it for nil. The machine's own instance stays untouched.
    private func writeProjectOverride(_ row: ProvidersLogic.Row, _ enabled: Bool?, projectIds: [String], env: String) {
        guard let settings = environment?.settings, let request = context.request else { return }
        let patch = ProjectSettings.providerOverridePatch(settings, projectIds: projectIds, instanceId: row.instanceId, enabled: enabled)
        Task { [weak self] in
            do {
                let result = try await request(env, "server.updateSettings", .object(["patch": .object(["projectSettingsOverrides": patch])]))
                self?.context.applySettings?(env, result)
            } catch {
                self?.context.toast?("Setting not saved", "\(error)", .error)
            }
        }
    }

    /// `ProjectOverrideInheritance` and the reset arrow (ProviderInstanceCard.tsx:487-553, :1072-1085): a primary
    /// layers glyph whose popover lists Project (effective) and Device, then "Reset to the device setting".
    private func projectOverrideControls(_ row: ProvidersLogic.Row, projectEnabled: Bool, readOnly: Bool, projectIds: [String], env: String) -> NSView {
        let box = DSView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
        let inheritance = InheritanceButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        inheritance.state = .overridden
        inheritance.summary = "Overridden for this project"
        inheritance.button.setAccessibilityLabel("Overridden for this project. Show where this value comes from")
        inheritance.onOpen = { trigger in
            let chain = ChainView()
            chain.add(header: nil, machine: "", layers: [("Project", projectEnabled ? "On" : "Off", true, true),
                                                          ("Device", row.enabled ? "On" : "Off", false, true)])
            _ = PopoverView(content: chain, padding: .none, width: .md)
                .show(from: trigger, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        }
        let name = row.instance["displayName"]?.stringValue ?? ProvidersLogic.label(row.driver) ?? row.driver
        let reset = ResetSlot(label: "\(name) enablement", tooltip: "Reset to the device setting")
        reset.frame = NSRect(x: 20, y: 0, width: 20, height: 20)
        reset.isShown = true
        reset.button.isEnabled = !readOnly
        reset.action = { [weak self] in self?.writeProjectOverride(row, nil, projectIds: projectIds, env: env) }
        box.addSubview(inheritance)
        box.addSubview(reset)
        return box
    }

    private func refreshProviders() {
        guard let env = environment?.id, let request = context.request, !refreshing else { return }
        refreshing = true
        refresh()
        Task { [weak self] in
            _ = try? await request(env, "server.refreshProviders", .object(["refreshModels": .bool(true)]))
            self?.refreshing = false
            self?.refresh()
        }
    }

    private func buildHealth() -> SettingsRowView {
        health.step = 30
        health.range = 0 ... .infinity
        health.frame.size = NSSize(width: 128, height: 28)
        health.setAccessibilityLabel("Provider health check interval in seconds")
        healthUnit.lineHeight = 16
        healthUnit.frame.size = NSSize(width: ceil(healthUnit.textWidth) + 1, height: 16)
        let r = row("provider-health-check-interval", detail: "Refresh provider status, versions, and models in the background. Set to 0 to disable.",
                    control: SettingsControlGroup([health, healthUnit]))
        let info = ButtonView(nil, icon: .info, variant: .ghostMuted, size: .iconMicro)
        info.iconSize = 14
        info.setAccessibilityLabel("Background policy details")
        _ = TooltipController.attach(to: info, text: "This interval is configured here, then the shared Background activity policy decides whether provider probes may run when the timer fires. Custom intervals appear as Advanced in General settings.", delay: 0.2)
        let reset = ResetSlot(label: "provider health check interval")
        r.accessories = [info, reset]
        health.onChange = { [weak self] value in self?.writeHealth(.number(BackgroundActivity.normalizeIntervalSeconds(value) * 1000)) }
        reset.action = { [weak self] in self?.writeHealth(nil) }
        return r
    }

    /// The interval goes to the page's environment only (`useUpdateEnvironmentSettings`).
    private func writeHealth(_ ms: JSONValue?) {
        guard let env = environment, let settings = env.settings, let request = context.request else { return }
        var ba = BackgroundActivity.overrideSettings(settings, ms.map { ["providerHealthRefreshInterval": $0] } ?? [:])
        if ms == nil, case .object(var o) = ba, case .object(var overrides)? = o["overrides"] {
            overrides.removeValue(forKey: "providerHealthRefreshInterval")
            o["overrides"] = .object(overrides)
            ba = .object(o)
        }
        Task { [weak self] in
            do {
                let result = try await request(env.id, "server.updateSettings", .object(["patch": .object(["backgroundActivity": ba])]))
                self?.context.applySettings?(env.id, result)
            } catch {
                self?.context.toast?("Setting not saved", "\(error)", .error)
            }
        }
    }

    // MARK: Managed Codex

    private func codexViews(_ row: ProvidersLogic.Row, provider: ServerProvider?, env: String, readOnly: Bool,
                            current: @escaping @MainActor () -> JSONValue) -> (setup: CodexSetupView, runtime: FoldedSettingsSectionView, fields: CodexManagedRuntimeFields) {
        let key = env + "\u{0}" + row.instanceId
        if let views = codexViews, views.key == key {
            views.setup.update(provider: provider, enabled: row.enabled, readOnly: readOnly)
            views.fields.update(provider: provider)
            views.runtime.alphaValue = readOnly ? 0.5 : 1
            return (views.setup, views.runtime, views.fields)
        }
        codexViews?.setup.stop()
        let setup = CodexSetupView(context: context, environment: env, instance: row.instanceId, provider: provider, enabled: row.enabled, readOnly: readOnly)
        setup.onHeightChange = { [weak self] in self?.onHeightChange?() }
        // `onModeChange`: the instance enabled, in the chosen setup mode.
        setup.onModeChange = { [weak self] mode in
            var o = current().objectValue ?? [:]
            var config = o["config"]?.objectValue ?? [:]
            config["enabled"] = .bool(true); config["setupMode"] = .string(mode)
            o["enabled"] = .bool(true); o["config"] = .object(config)
            self?.upsert(row, .object(o), env: env)
        }
        let fields = CodexManagedRuntimeFields(context: context, environment: env, instance: row.instanceId, provider: provider)
        let runtime = FoldedSettingsSectionView(title: "Runtime", rows: fields.rows)
        runtime.alphaValue = readOnly ? 0.5 : 1
        runtime.onHeightChange = { [weak self] in self?.onHeightChange?() }
        codexViews = (key, setup, runtime, fields)
        return (setup, runtime, fields)
    }

    private func codexSetup(_ row: ProvidersLogic.Row, provider: ServerProvider?, env: String, readOnly: Bool,
                            current: @escaping @MainActor () -> JSONValue) -> CodexSetupView {
        codexViews(row, provider: provider, env: env, readOnly: readOnly, current: current).setup
    }

    private func codexRuntime(_ row: ProvidersLogic.Row, provider: ServerProvider?, env: String, readOnly: Bool) -> FoldedSettingsSectionView {
        codexViews?.runtime ?? FoldedSettingsSectionView(title: "Runtime", rows: [])
    }

    /// `AddProviderInstanceDialog`'s "Continue with ChatGPT" (AddProviderInstanceDialog.tsx:365-372, 682-686)
    /// swaps the wizard for `AddManagedCodexAccountDialog`.
    private func openAddChatGptAccount(_ env: String) {
        guard let window else { return }
        let dialog = ProviderCodexAccountDialog(context: context, environment: env)
        let host = ModalHost.present(dialog, in: window)
        dialog.close = { [weak host] in host?.close() }
        dialog.onCreated = { [weak self] id in self?.selected = id; self?.refresh() }
    }

    // MARK: Editor

    private func editor(_ row: ProvidersLogic.Row, provider: ServerProvider?, env: SettingsScopeEnvironment) -> ProviderEditorView {
        let displayName = row.instance["displayName"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            ?? ProvidersLogic.label(row.driver) ?? row.driver
        let e = ProviderEditorView()
        let readOnly = !env.canWrite
        // Writes start from the instance as the server has it now: the editor can outlive an echo while a field has focus.
        let current: @MainActor () -> JSONValue = { [weak self] in self?.liveInstance(row.instanceId) ?? row.instance }
        // Header: title, icon, version, reset (dirty default) or delete (other instances).
        let header = SettingsSectionView(title: displayName, rows: [])
        header.icon = ProviderIcon.make(driver: row.driver, displayName: displayName, size: 16, color: Themed.color(\.foreground, 0.8),
                                        badge: ProviderBadge.settingsCard(row, displayName: displayName))
        var actions: [NSView] = []
        if let v = ProvidersLogic.versionLabel(provider?.version) {
            let code = LabelView(v, font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
            code.lineHeight = 16
            code.frame.size = NSSize(width: ceil(code.textWidth) + 1, height: 16)
            actions.append(code)
        }
        if let advisory = advisoryButton(row, provider: provider, readOnly: readOnly, displayName: displayName) { actions.append(advisory) }
        if row.isDefault && row.isDirty {
            let reset = ResetSlot(label: "\(ProvidersLogic.label(row.driver) ?? row.driver) provider settings")
            reset.isShown = !readOnly
            reset.frame.size = NSSize(width: 20, height: 20)
            // Removing saved settings asks first (ProviderSettingsPanel.tsx, #29480); a default-off driver also turns off.
            let name = displayName ?? ProvidersLogic.label(row.driver) ?? row.driver
            let turnsOff = row.enabled && ProjectSettings.defaultDisabledDrivers.contains(row.driver)
            reset.action = { [weak self] in
                self?.confirmRemoval("Reset the \(name) provider to its defaults?", turnsOff ? " It will also be turned off." : "") {
                    self?.mutate(env.id, .object(["operation": .string("remove"), "instanceId": .string(row.instanceId)]), failure: "Could not reset provider instance")
                }
            }
            actions.append(reset)
        } else if !row.isDefault {
            let delete = ButtonView(nil, icon: .trash2, variant: .ghostDestructive, size: .iconXs)
            delete.setAccessibilityLabel("Delete instance \(row.instanceId)")
            delete.isEnabled = !readOnly
            let name = displayName ?? ProvidersLogic.label(row.driver) ?? row.driver
            delete.action = { [weak self] in
                self?.confirmRemoval("Remove the \(name) provider instance?") {
                    self?.mutate(env.id, .object(["operation": .string("remove"), "instanceId": .string(row.instanceId)]), failure: "Could not delete provider instance")
                }
            }
            actions.append(delete)
        }
        // Redesign names the action for a provider that is already signed in, as the Authentication row does: "Sign in"
        // beside "Authenticated as" read as a sign-in that had failed (G4, round 2).
        let authenticated = provider?.auth?["status"]?.stringValue == "authenticated"
        let signIn = ButtonView(authenticated && ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? "Change account" : "Sign in",
                                variant: .outline, size: .xs)
        signIn.isEnabled = !readOnly && row.enabled && provider?.installed == true
        signIn.action = { [weak self] in
            guard let self else { return }
            let terminal = ComposerProviderAuthTerminal(context: self.context, environment: env.id, instance: row.instanceId)
            let dialog = DialogView(title: "Sign in to " + displayName)
            dialog.maxWidth = 680
            dialog.panelContent = [terminal]
            if let host = self.context.presentDialog?(dialog) {
                let previous = host.onDismiss
                host.onDismiss = { [weak dialog, weak terminal] in previous?(); terminal?.close(); dialog?.panelContent = [] }
            }
        }
        // 6316's editor header has no sign-in (ProviderInstanceCard.tsx:1322-1353): the Setup section's Account row
        // signs in. Redesign keeps its header action.
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { actions.append(signIn) }
        header.headerAction = actions.isEmpty ? nil : SettingsControlGroup(actions, gap: 6)
        let name = InputView(placeholder: ProvidersLogic.label(row.driver) ?? "Instance label", text: row.instance["displayName"]?.stringValue ?? "", size: .sm)
        name.frame.size = NSSize(width: 224, height: 28)
        name.setAccessibilityLabel("Display name")
        name.isEnabled = !readOnly
        name.onCommit = { [weak self] text in
            var o = current().objectValue ?? [:]
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t != (o["displayName"]?.stringValue ?? "") else { return }
            if t.isEmpty { o.removeValue(forKey: "displayName") } else { o["displayName"] = .string(t) }
            self?.upsert(row, .object(o), env: env.id)
        }
        // `ProviderAccentColorPicker layout="inline"` before the name, committing 120 ms after the last change.
        let accent = ProviderAccentColorButton(displayName: displayName, color: row.instance["accentColor"]?.stringValue) { [weak self] color in
            var o = current().objectValue ?? [:]
            guard color != ProviderEnvironmentLogic.accentColor(o["accentColor"]?.stringValue) else { return }
            if let color { o["accentColor"] = .string(color) } else { o.removeValue(forKey: "accentColor") }
            self?.upsert(row, .object(o), env: env.id)
        }
        accent.isEnabled = !readOnly
        // Redesign gives the accent button its own labelled row, so it never reads as a stray "+" by the name field.
        let redesign = DesignGeometry.usesClassic(self)
        let nameControl = redesign ? SettingsControlGroup([name], gap: 8) : SettingsControlGroup([accent, name], gap: 8)
        nameControl.frame.size = NSSize(width: redesign ? 224 : 28 + 8 + 224, height: 28)
        let nameRow = SettingsRowView(title: "Display name", control: nameControl)
        var accentRow: SettingsRowView?
        if redesign {
            accent.setTooltip(row.instance["accentColor"] == nil ? "Add accent color" : "Accent color")
            accent.setAccessibilityLabel("Accent color")
            let accentControl = SettingsControlGroup([accent], gap: 8)
            accentControl.frame.size = NSSize(width: 28, height: 28)
            accentRow = SettingsRowView(title: "Accent color", detail: "Marks this provider's badge in pickers and the sidebar.",
                                        control: accentControl)
        }
        let status = SettingsRowView(title: "Status")
        // RedactedSensitiveText.tsx:47 uses 11pt mono at 1.5 line height. Baseline alignment
        // with the 12/16 status spans makes the account line 17pt tall.
        if provider?.auth?["status"]?.stringValue == "authenticated",
           let email = provider?.auth?["email"]?.stringValue, !email.isEmpty {
            status.statusLineHeight = 17
        }
        let signedIn = provider?.auth?["status"]?.stringValue == "authenticated" && !(provider?.auth?["email"]?.stringValue ?? "").isEmpty
        if !ThemeRuntime.isDither(dark: effectiveAppearance.isDark), row.enabled, !signedIn {
            let summary = ProvidersLogic.summary(provider)
            status.detailView = ProviderStatusLineView(headline: summary.headline, detail: summary.detail, key: ProvidersLogic.statusKey(provider))
        } else {
            status.status = statusLine(row, provider)
        }
        // `Usage access` (6316 ProviderInstanceCard.tsx:1006-1010, :1473-1485, #43948): for agents the Usage page reads,
        // on only once allowed. Saved by rewriting the instance like the name.
        var usageRow: SettingsRowView?
        if ProvidersLogic.readsUsage(row.driver),
           ProvidersLogic.asksUsageAccess(capabilities: context.configs[env.id]?.capabilities ?? [], instance: row.instance) {
            let toggle = SwitchView(isOn: row.instance["usageAccess"]?.stringValue == "allowed")
            toggle.isEnabled = !readOnly
            toggle.setAccessibilityLabel("Usage access for \(displayName)")
            toggle.onChange = { [weak self] on in
                var o = current().objectValue ?? [:]
                o["usageAccess"] = .string(on ? "allowed" : "denied")
                self?.upsert(row, .object(o), env: env.id)
            }
            usageRow = SettingsRowView(title: "Usage access", detail: UsageAccess.reads(driver: row.driver), control: toggle)
        }
        header.group.rows = [status, nameRow] + (accentRow.map { [$0] } ?? []) + (usageRow.map { [$0] } ?? [])
        var sections: [NSView & SettingsGroupRow] = [header]

        // ProviderSettingsPanel.tsx:970-1014: a managed Codex instance gets the ChatGPT setup and its own
        // folded Runtime card instead of the generic sign-in and config fields.
        let managedCodex = row.driver == "codex" && CodexSetupLogic.setupMode(row.instance["config"]) == "managed"
        // 6316 ProviderSettingsPanel.tsx:1431-1490: Antigravity, managed Codex, then any provider the server can install.
        let installs = row.driver == "antigravity" || (!readOnly && provider?.setup?["canInstall"]?.boolValue == true)
        if row.driver == "antigravity" || (!managedCodex && installs) {
            let binary = row.instance["config"]?["binaryPath"]?.stringValue ?? ""
            let enable: @MainActor () -> Void = { [weak self] in
                var o = current().objectValue ?? [:]
                o["enabled"] = .bool(true)
                self?.upsert(row, .object(o), env: env.id)
            }
            sections.append(SettingsSectionView(title: "Setup", rows: ProviderSetupRows.rows(
                context: context, environment: env.id, environmentLabel: env.label, instance: row.instanceId, provider: provider,
                binaryPath: row.driver == "antigravity" ? binary : "", enabled: row.enabled, readOnly: readOnly, name: ProvidersLogic.label(row.driver) ?? provider?.displayName ?? row.driver,
                managedRuntime: row.driver == "antigravity", onEnable: enable,
                onHeightChange: { [weak self] in self?.onHeightChange?() })))
        } else if managedCodex {
            sections.append(SettingsSectionView(title: "Setup", rows: [codexSetup(row, provider: provider, env: env.id, readOnly: readOnly, current: current)]))
        } else if !readOnly && provider?.setup?["canAuthenticate"]?.boolValue == true || row.driver == "acpRegistry" {
            let auth = ProviderAuthenticationView(context: context, environment: env.id, label: env.label,
                instance: row.instanceId, provider: provider, readOnly: readOnly)
            auth.onHeightChange = { [weak self] in self?.onHeightChange?() }
            sections.append(SettingsSectionView(title: "Setup", rows: [auth]))
        }

        if row.driver == "acpRegistry", let provider, provider.nativeSessions?["canList"]?.boolValue == true {
            let sessions = ProviderAcpSessionsView(context: context, environment: env.id, instance: row.instanceId, provider: provider, readOnly: readOnly)
            sessions.onHeightChange = { [weak self] in self?.onHeightChange?() }
            sections.append(SettingsSectionView(title: "Sessions", rows: [sessions]))
        }

        // Setup: drivers with a dedicated variable field (Cursor's API key).
        let envFields = ProviderEnvironmentLogic.fields(row.driver)
        let variables = ProviderEnvironmentLogic.variables(row.instance)
        if !envFields.isEmpty {
            sections.append(SettingsSectionView(title: "Setup", rows: envFields.map { f in
                let control = ProviderEnvironmentFieldControl(field: f, variable: variables.first { $0.name == f.name }, enabled: !readOnly,
                    commit: { [weak self] value in
                        self?.upsert(row, ProviderEnvironmentLogic.instance(current(), environment: ProviderEnvironmentLogic.setting(ProviderEnvironmentLogic.variables(current()), field: f, to: value)), env: env.id)
                    },
                    remove: { [weak self] in
                        self?.upsert(row, ProviderEnvironmentLogic.instance(current(), environment: ProviderEnvironmentLogic.variables(current()).filter { $0.name != f.name }), env: env.id)
                    })
                return SettingsRowView(title: f.label, detail: f.detail, control: control)
            }))
        }

        // A server from before idle compaction modes reads no per-instance override and would keep compacting
        // after "Never" (settings.ts:1328-1375), so the row waits for one that does.
        let readsModes = context.configs[env.id].map { ServerSettingsValues($0.settings.raw).readsIdleCompactionModes } ?? false
        var fields: [ProvidersLogic.Field] = managedCodex ? [] : ProvidersLogic.fields(row.driver, config: row.instance["config"] ?? .object([:]))
        fields.removeAll { $0.key == "idleCompaction" && !readsModes }
        if !DesignGeometry.usesClassic(self) {
            for i in fields.indices where fields[i].key == "idleCompaction" {
                fields[i].detail = "When to compact an idle thread over 200,000 tokens: after you return, just before its prompt cache expires, or never. Overrides the default in Providers > Advanced."
            }
        }
        if managedCodex { sections.append(codexRuntime(row, provider: provider, env: env.id, readOnly: readOnly)) }
        if !fields.isEmpty {
            let rows: [any SettingsGroupRow] = fields.map { f in
                let saved = row.instance["config"]?[f.key]?.stringValue ?? f.defaultValue
                let control: NSView
                if !f.options.isEmpty {
                    let select = settingsSelect(f.options.map { $0.1 }, width: 224)
                    select.selectedIndex = f.options.firstIndex { $0.0 == saved }
                    select.isEnabled = !readOnly
                    select.setAccessibilityLabel(f.title)
                    select.onChange = { [weak self] index in
                        self?.upsert(row, ProvidersLogic.config(current(), set: f.key, to: f.options[index].0), env: env.id)
                    }
                    control = select
                } else if f.secret {
                    // `SecretInput` (settings/SecretInput.tsx, T3 3105 d514a8c61): a value the server stores apart arrives
                    // redacted, so the field stays empty with "Stored secret, enter a new value to replace", and an
                    // empty commit keeps it. Since 3315 a Clear button sits beside a saved one (ProviderSettingsForm.tsx:414-435).
                    let configured = f.redacted && !saved.isEmpty
                    let field = SecretFieldControl(label: f.title, saved: configured, enabled: !readOnly)
                    field.input.placeholder = configured ? "Stored secret, enter a new value to replace" : f.placeholder
                    field.input.text = f.redacted ? "" : saved
                    field.input.onSubmit = { [weak self, weak field] in
                        guard let input = field?.input, !(configured && input.text.isEmpty) else { return }
                        self?.upsert(row, ProvidersLogic.config(current(), set: f.key, to: input.text), env: env.id)
                    }
                    field.clear.action = { [weak self] in self?.upsert(row, ProvidersLogic.config(current(), set: f.key, to: ""), env: env.id) }
                    control = field
                } else {
                    // `ProviderSettingsTextInput` (ProviderSettingsForm.tsx:618-662, #35100): a value the field's schema
                    // refuses stays in the field, marked invalid, with "Enter a valid value. It was not saved." under it.
                    let field = ValidatedFieldControl(placeholder: f.placeholder, text: saved)
                    field.input.isEnabled = !readOnly
                    field.input.setAccessibilityLabel(f.title)
                    field.onHeightChange = { [weak self] in self?.onHeightChange?() }
                    field.input.onCommit = { [weak self, weak field] text in
                        guard f.accepts(text) else { field?.rejected = true; return }
                        field?.rejected = false
                        guard text.trimmingCharacters(in: .whitespacesAndNewlines) != saved else { return }
                        self?.upsert(row, ProvidersLogic.config(current(), set: f.key, to: text), env: env.id)
                    }
                    control = field
                }
                return SettingsRowView(title: f.title, detail: f.detail, control: control)
            }
            sections.append(SettingsSectionView(title: "Runtime", rows: rows))
        }

        if row.driver == "acpRegistry", row.instance["config"]?["source"]?.stringValue == "local" {
            let args = SettingsProviderArgumentsView((row.instance["config"]?["commandArgs"]?.arrayValue ?? []).compactMap(\.stringValue), enabled: !readOnly) { [weak self] values in
                var instance = current().objectValue ?? [:]
                var config = instance["config"]?.objectValue ?? [:]
                config["commandArgs"] = .array(values.map(JSONValue.string)); instance["config"] = .object(config)
                self?.upsert(row, .object(instance), env: env.id)
            }
            args.onHeightChange = { [weak self] in self?.onHeightChange?() }
            sections.append(SettingsSectionView(title: "Command", rows: [args]))
        }

        // Environment: the generic variables, without the ones a Setup field owns.
        let owned = Set(envFields.map(\.name))
        let generic = variables.filter { !owned.contains($0.name) }
        let list = ProviderEnvironmentVariablesView(rows: envDrafts(row.instanceId, generic), enabled: !readOnly)
        list.onRowsChange = { [weak self] rows in
            guard let self else { return }
            self.environmentDrafts[row.instanceId] = (generic, rows)
            guard let published = ProviderEnvironmentLogic.publish(rows) else { return }
            self.environmentDrafts[row.instanceId] = (published, rows)
            let dedicated = ProviderEnvironmentLogic.variables(current()).filter { owned.contains($0.name) }
            self.upsert(row, ProviderEnvironmentLogic.instance(current(), environment: dedicated + published), env: env.id)
        }
        let addVariable = ButtonView("Add variable", icon: .plus, variant: .outline, size: .sm)
        addVariable.iconSize = 12
        addVariable.isEnabled = !readOnly
        addVariable.frame.size = addVariable.intrinsicContentSize
        addVariable.action = { [weak self] in
            guard let self else { return }
            self.environmentDraftId += 1
            self.localEnvironmentDraftIds.insert(self.environmentDraftId)
            self.environmentDrafts[row.instanceId] = (generic, list.rows + [ProviderEnvironmentLogic.Draft(id: self.environmentDraftId)])
            self.refresh()
            self.onHeightChange?()
        }
        let variablesRow = SettingsRowView(title: "Variables", detail: "API keys, base URLs, and other per-instance CLI settings.", control: SettingsControlGroup([addVariable]))
        variablesRow.footer = list.rows.isEmpty ? nil : list
        var environmentRows: [any SettingsGroupRow] = [variablesRow]
        if let unrestricted = unrestrictedRow(row, provider: provider, env: env, displayName: displayName, readOnly: readOnly) {
            environmentRows.insert(unrestricted, at: 0)
        }
        sections.append(SettingsSectionView(title: "Environment", rows: environmentRows))

        // Provider health changes do not rebuild the model list or its search draft.
        let resolved = context.modelPreferences?(env.id) ?? ([], .object([:]))
        let prefs = resolved.providers[row.instanceId]
        let shared = context.configs[env.id].map { ModelPreferences.serverOwned($0.settings.raw) } ?? false
        let modelsInput = ModelsInput(row: row, models: provider?.models ?? [],
                                      favorites: resolved.favorites.filter { $0.provider.rawValue == row.instanceId }, preferences: prefs,
                                      environment: env.id, canWrite: env.canWrite, shared: shared)
        var stableInput = modelsInput
        if let cached = modelsCache {
            stableInput.favorites = cached.0.favorites
            stableInput.preferences = cached.0.preferences
        }
        let retainedModels = modelsCache.flatMap { $0.0 == stableInput ? $0.2 : nil }
        let modelsSection: SettingsSectionView
        if let cached = modelsCache, cached.0 == modelsInput {
            modelsSection = cached.1
        } else {
            let hidden = (prefs?["hiddenModels"]?.arrayValue ?? []).compactMap(\.stringValue)
            let order = (prefs?["modelOrder"]?.arrayValue ?? []).compactMap(\.stringValue)
            let favorites = Set(resolved.favorites.filter { $0.provider.rawValue == row.instanceId }.map(\.model))
            let custom = ProvidersLogic.customModels(row.instance)
            let held = heldPlacements[row.instanceId] ?? [:]
            let placed = ProvidersLogic.placedHidden(Set(hidden), held: held)
            let models = ProvidersLogic.displayModels(live: provider?.models ?? [], custom: custom, favorites: favorites, hidden: placed, order: order)
            let modelsView = retainedModels ?? ProviderModelsView(models: models, favorites: favorites, hidden: Set(hidden), driver: row.driver, canManage: !readOnly,
                                                sharedPreferences: shared)
            modelsView.placedHidden = placed
            if retainedModels != nil { modelsView.update(models: models, favorites: favorites, hidden: Set(hidden)) }
            modelsView.onHold = { [weak self] slug, wasHidden in
                guard let self else { return }
                if let slug { if self.heldPlacements[row.instanceId]?[slug] == nil { self.heldPlacements[row.instanceId, default: [:]][slug] = wasHidden } }
                else { self.heldPlacements[row.instanceId] = nil }
            }
            modelsView.builtinModels = provider?.models ?? []
            modelsView.addOpen = expandedModelAdd.contains(row.instanceId)
            modelsView.onAddOpen = { [weak self] open in
                if open { self?.expandedModelAdd.insert(row.instanceId) } else { self?.expandedModelAdd.remove(row.instanceId) }
                self?.onHeightChange?()
            }
            modelsView.onFavorite = { [weak self] slug in self?.context.toggleFavorite?(env.id, ProviderInstanceId(rawValue: row.instanceId), slug); self?.refresh() }
            // Read the other list live: a focused toggle keeps this editor across server echoes, so `hidden`
            // and `order` above can be one write behind.
            // Takes the page as an argument: a nested func reading `context` would capture self strongly through the
            // closures below and keep every visited page alive.
            func live(_ page: ProvidersSettingsView) -> (hidden: [String], order: [String]) {
                let p = (page.context.modelPreferences?(env.id) ?? ([], .object([:]))).providers[row.instanceId]
                return ((p?["hiddenModels"]?.arrayValue ?? []).compactMap(\.stringValue), (p?["modelOrder"]?.arrayValue ?? []).compactMap(\.stringValue))
            }
            modelsView.onHidden = { [weak self] next in
                guard let self else { return }
                self.writePreferences(env.id, row.instanceId, hidden: next, order: live(self).order)
            }
            modelsView.onOrder = { [weak self] next in
                guard let self else { return }
                self.writePreferences(env.id, row.instanceId, hidden: live(self).hidden, order: next)
            }
            modelsView.onAdd = { [weak self] slug in
                self?.expandedModelAdd.remove(row.instanceId)
                self?.saveCustomModels(row, env: env.id, base: current()) { $0 + [.string(slug)] }
            }
            modelsView.customDefinitions = Dictionary(uniqueKeysWithValues: custom.map { ($0.slug, $0.raw) })
            func slug(_ entry: JSONValue) -> String? { entry.stringValue ?? entry["slug"]?.stringValue }
            modelsView.onEdit = { [weak self] definition in
                self?.saveCustomModels(row, env: env.id, base: current()) { list in
                    list.map { slug($0) == definition["slug"]?.stringValue ? definition : $0 }
                }
            }
            modelsView.onRemove = { [weak self] removed in
                self?.saveCustomModels(row, env: env.id, base: current()) { $0.filter { slug($0) != removed } }
                let slug = removed
                self?.writePreferences(env.id, row.instanceId, hidden: hidden, order: order.filter { $0 != slug })
            }
            modelsView.onHeightChange = { [weak self] in self?.onHeightChange?() }
            modelsSection = retainedModels != nil ? modelsCache!.1 : SettingsSectionView(title: "Models", rows: [modelsView])
            modelsCache = (modelsInput, modelsSection, modelsView)
        }
        sections.append(modelsSection)
        if !DesignGeometry.usesClassic(self) {
            for section in sections.compactMap({ $0 as? SettingsSectionView }) { section.group.variant = .embedded }
        }
        e.sections = sections
        return e
    }

    /// CandyWrapper's Unrestricted switch (`UnrestrictedAccess`): a Claude instance on a server that applies instance
    /// environments. It reads and writes the same variable as the list below, and follows the server's settings.
    private func unrestrictedRow(_ row: ProvidersLogic.Row, provider: ServerProvider?, env: SettingsScopeEnvironment,
                                 displayName: String, readOnly: Bool) -> SettingsRowView? {
        guard let settings = env.settings,
              let state = UnrestrictedAccess.state(settings: .object(settings.raw), instanceId: row.instanceId, driver: row.driver,
                                                   version: provider?.version, canManage: true) else { unrestrictedSwitch = nil; return nil }
        let toggle = SwitchView(isOn: state.on)
        toggle.setAccessibilityLabel(UnrestrictedAccess.label)
        toggle.isEnabled = !readOnly
        toggle.onChange = { [weak self, weak toggle] on in
            guard let self else { return }
            let write: @MainActor () -> Void = { [weak self, weak toggle] in
                guard let self, let raw = (self.environment?.settings?.raw).map(JSONValue.object) else { return }
                toggle?.isOn = on
                self.mutate(env.id, UnrestrictedAccess.payload(raw, instanceId: row.instanceId, driver: row.driver, on: on)["providerInstanceMutation"]!,
                            failure: on ? "Could not turn on Unrestricted" : "Could not turn off Unrestricted")
            }
            guard on else { return write() }
            toggle?.isOn = false
            UnrestrictedAccess.confirm(in: self.window, environment: env.id, instance: row.instanceId, machine: env.label,
                                       provider: displayName, then: write)
        }
        unrestrictedSwitch = (row.instanceId, toggle)
        let unconfirmed = state.on && UnrestrictedAccess.needsConfirm(environment: env.id, instance: row.instanceId)
        return SettingsRowView(title: UnrestrictedAccess.label,
                               detail: (state.unsupportedHint.map { $0 + " " } ?? "") + "Sets \(UnrestrictedAccess.variable)=1, so Claude Code deletes files without asking in Full access, from each thread's next session. While this window is connected, CandyWrapper also approves the safety checks Claude Code still stops on before commands. Applies to every Full access thread on this instance. Anthropic recommends it only for throwaway containers."
                                   + (unconfirmed ? " " + UnrestrictedAccess.unconfirmedHint : ""),
                               control: toggle)
    }

    private func liveInstance(_ id: String) -> JSONValue? {
        guard let env = environment, let settings = env.settings else { return nil }
        return ProvidersLogic.rows(settings: settings, providers: context.configs[env.id]?.providers ?? []).first { $0.instanceId == id }?.instance
    }

    /// The version advisory button, or nil when the provider is current. `Update now` runs `server.updateProvider`;
    /// `Install vX` passes the compatibility advisory's recommended version.
    private func advisoryButton(_ row: ProvidersLogic.Row, provider p: ServerProvider?, readOnly: Bool, displayName: String, micro: Bool = false) -> ButtonView? {
        guard let p, let presentation = ProviderVersionAdvisoryLogic.presentation(p, enabled: row.enabled) else { return nil }
        let updating = updatingInstances.contains(row.instanceId) || ProviderVersionAdvisoryLogic.isUpdating(p)
        let progress = updating ? ((ProviderVersionAdvisoryLogic.isUpdating(p) ? p.updateState?.message : nil) ?? "Starting update") : nil
        let problem = !updating && (p.updateState?.status == "failed" || p.updateState?.status == "unchanged") ? p.updateState?.message : nil
        var run: (@MainActor () -> Void)?
        if !readOnly, let env = environment?.id {
            if presentation.targetVersion != nil {
                if ProviderVersionAdvisoryLogic.canInstallRecommended(p) { run = { [weak self] in self?.runUpdate(env, p, target: presentation.targetVersion) } }
            } else if ProviderVersionAdvisoryLogic.canUpdate(p) || ProviderVersionAdvisoryLogic.reinstallCommand(p) != nil {
                run = { [weak self] in if !updating { self?.runUpdate(env, p, target: nil) } }
            }
        }
        let b = providerVersionAdvisoryButton(presentation, updating: updating, progress: progress, problem: problem, run: run, micro: micro) { [weak self] command in
            self?.context.copy?(command, "\(displayName) update command copied")
        }
        b.frame.size = micro ? NSSize(width: 20, height: 20) : NSSize(width: 24, height: 24)
        return b
    }

    private var updatingAll = false

    /// `updateAll`: every candidate at once, then one toast naming the failures.
    private func updateAll(_ machines: [ProvidersLogic.UpdateMachine]) {
        guard !updatingAll, let request = context.request else { return }
        updatingAll = true
        refresh()
        Task { [weak self] in
            // ponytail: one update after another where T3 runs them together; run them in parallel if a long list waits.
            var failures: [String] = []
            for m in machines {
                for p in m.candidates {
                    let input: JSONValue = .object(["provider": .string(p.driver), "instanceId": .string(p.instanceId.rawValue)])
                    do { _ = try await request(m.environmentId, "server.updateProvider", input) }
                    catch { failures.append("\(m.label): \(ProvidersLogic.label(p.driver) ?? p.driver): \(error)") }
                }
            }
            guard let self else { return }
            if !failures.isEmpty { self.context.toast?("Could not update providers", failures.joined(separator: "\n"), .error) }
            self.updatingAll = false
            self.refresh()
        }
    }

    private func runUpdate(_ env: String, _ p: ServerProvider, target: String?) {
        guard let request = context.request, !updatingInstances.contains(p.instanceId.rawValue) else { return }
        updatingInstances.insert(p.instanceId.rawValue)
        refresh()
        var input: [String: JSONValue] = ["provider": .string(p.driver), "instanceId": .string(p.instanceId.rawValue)]
        if let target { input["targetVersion"] = .string(target) }
        Task { [weak self] in
            do {
                _ = try await request(env, "server.updateProvider", .object(input))
            } catch {
                self?.context.toast?("Could not update \(ProvidersLogic.label(p.driver) ?? p.driver)", "\(error)", .error)
            }
            self?.updatingInstances.remove(p.instanceId.rawValue)
            self?.refresh()
        }
    }

    /// The rows to show: the page's drafts while what they last published still matches the server (T3 keeps
    /// its draft rows until the environment changes from elsewhere), else fresh rows from the server.
    private func envDrafts(_ instanceId: String, _ server: [ProviderEnvironmentLogic.Variable]) -> [ProviderEnvironmentLogic.Draft] {
        let seen = environmentSeenNames[instanceId, default: []]
        environmentSeenNames[instanceId] = seen.union(server.map(\.name))
        let held = environmentDrafts[instanceId]
        if let held, held.published == server { return held.rows }
        var rows = server.map { v -> ProviderEnvironmentLogic.Draft in environmentDraftId += 1; return .init(id: environmentDraftId, v) }
        // ProviderInstanceCard.tsx (#30115): a re-delivery keeps rows typed here that the server never acknowledged.
        let names = Set(server.map(\.name))
        rows += (held?.rows ?? []).filter { localEnvironmentDraftIds.contains($0.id) && !seen.contains($0.name) && !names.contains($0.name) }
        environmentDrafts[instanceId] = (server, rows)
        return rows
    }

    /// `providerModelPreferences[instanceId]` on the environment or this client.
    private func writePreferences(_ env: String, _ instanceId: String, hidden: [String], order: [String]) {
        func unique(_ a: [String]) -> [String] { var s = Set<String>(); return a.filter { !$0.isEmpty && s.insert($0).inserted } }
        context.writeModelPreferences?(env, instanceId, unique(hidden), unique(order))
        refresh()
    }

    /// The editor's status line: "Authenticated as <email> · <label>", else the summary headline and detail.
    private func statusLine(_ row: ProvidersLogic.Row, _ p: ServerProvider?) -> String {
        guard row.enabled else { return "Disabled" }
        let summary = ProvidersLogic.summary(p)
        if p?.auth?["status"]?.stringValue == "authenticated", let email = p?.auth?["email"]?.stringValue, !email.isEmpty {
            let label = p?.auth?["label"]?.stringValue ?? p?.auth?["type"]?.stringValue
            // ponytail: the email stays masked; T3 reveals it on click (RedactedSensitiveText). Add the toggle if users ask for it
            return "Authenticated as \(String(repeating: "•", count: 8))" + (label.map { " · \($0)" } ?? "")
                + (summary.detail.map { " · \($0)" } ?? "")
        }
        return summary.headline + (summary.detail.map { " · \($0)" } ?? "")
    }
}

/// The editor's Status line when the provider isn't signed in (6316 ProviderInstanceCard.tsx:1097-1135, 1355-1364):
/// `flex flex-wrap items-baseline gap-x-1.5` of a 6pt dot for a warning or an error, the headline, and "· detail",
/// which takes its own line when it doesn't fit beside the headline. Sits `pt-0.5` under the title, in 12pt muted text.
final class ProviderStatusLineView: DSView, SettingsGroupRow {
    private let dot = CALayer()
    private let dotColor: NSColor?
    private let headline = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let detail = TextBlockView()

    init(headline text: String, detail detailText: String?, key: String) {
        dotColor = key == "error" ? Themed.color(\.destructive) : key == "warning" ? Themed.color(\.warning) : nil
        super.init(frame: .zero)
        headline.text = text
        headline.lineHeight = 16
        detail.text = detailText.map { "· " + $0 } ?? ""
        detail.font = DSFont.ui(12)
        detail.lineHeight = 16
        detail.color = Themed.color(\.mutedForeground)
        detail.isHidden = detailText == nil
        dot.cornerRadius = 3
        dot.isHidden = dotColor == nil
        layer?.addSublayer(dot)
        addSubview(headline)
        addSubview(detail)
    }

    private var lead: CGFloat { dotColor == nil ? 0 : 6 + 6 }
    private func detailInline(_ width: CGFloat) -> Bool {
        lead + ceil(headline.textWidth) + 6 + detailWidth <= width
    }
    private var detailWidth: CGFloat { ceil((detail.text as NSString).size(withAttributes: [.font: DSFont.ui(12)]).width) }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !detail.isHidden else { return 2 + 16 }
        return detailInline(width) ? 2 + 16 : 2 + 16 + detail.height(forWidth: width)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: 0, y: 2 + 5, width: 6, height: 6)
        CATransaction.commit()
        let hw = min(ceil(headline.textWidth) + 1, max(0, w - lead))
        headline.frame = NSRect(x: lead, y: 2, width: hw, height: 16)
        guard !detail.isHidden else { return }
        if detailInline(w) {
            detail.frame = NSRect(x: lead + hw + 5, y: 2, width: max(0, w - lead - hw - 5), height: 16)
        } else {
            detail.frame = NSRect(x: 0, y: 18, width: w, height: detail.height(forWidth: w))
        }
    }

    override func updateLayer() {
        super.updateLayer()
        dot.backgroundColor = dotColor?.cgColor(in: self)
    }
}

extension NSView {
    /// Whether the window's first responder is this view or inside it (a focused field).
    var isFirstResponderInside: Bool {
        // Only a text field holds a draft worth keeping; a clicked toggle or arrow doesn't.
        guard let responder = window?.firstResponder as? NSView, responder is NSText || responder is NSTextField else { return false }
        return responder === self || responder.isDescendant(of: self)
    }
}

/// The Providers section: its header (title, the add button, "Checked …" refresh) over the card that holds
/// the instance list (`17rem`, `bg-muted/10`, `border-r`) beside the editor.
final class ProvidersSectionView: DSView, SettingsGroupRow {
    private let title = LabelView("Providers", font: DSFont.ui(14), color: Themed.color(\.contrastForeground, 0.7))
    let add = ButtonView(nil, icon: .plus, variant: .ghostMuted, size: .iconXs)
    let refresh = ButtonView("", icon: .refreshCw, variant: .ghostMuted, size: .xs)
    /// `ProviderUpdatesAction`: "Update all", only while some machine has a one-click provider update.
    let update = ButtonView("Update all", variant: .ghostMuted, size: .xs)
    private var updateTooltip: TooltipController?
    private let card = BoxView()
    private let listFill = CALayer()
    private let divider = CALayer()
    let addRow = SidebarStyleAddRow()
    var list: [ProviderListRow] = [] {
        didSet {
            guard !oldValue.elementsEqual(list, by: { $0 === $1 }) else { return }
            oldValue.filter { old in !list.contains { $0 === old } }.forEach { $0.removeFromSuperview() }
            list.filter { $0.superview !== card }.forEach(card.addSubview)
            needsLayout = true
        }
    }
    var editor: ProviderEditorView? {
        didSet {
            guard oldValue !== editor else { return }
            oldValue?.removeFromSuperview()
            editor.map(card.addSubview)
            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.lineHeight = 20
        addSubview(title)
        add.iconSize = 14
        add.setAccessibilityLabel("Add provider")
        add.isEnabled = false
        _ = TooltipController.attach(to: add, text: "Add provider")
        addSubview(add)
        refresh.iconSize = 14
        refresh.setAccessibilityLabel("Refresh provider status")
        _ = TooltipController.attach(to: refresh, text: "Refresh provider status")
        addSubview(refresh)
        update.isHidden = true
        updateTooltip = TooltipController.attach(to: update, text: "")
        addSubview(update)
        var style = BoxStyle()
        style.radius = 14
        style.border = Themed.color(\.contrastBorder, 0.6)
        style.fill = Themed.color(\.card, 0.4)
        style.shadows = [BoxShadow(y: 1, blur: 2, color: Themed.black(0.05))]
        card.boxStyle = style
        card.layer?.masksToBounds = true
        addSubview(card)
        card.layer?.addSublayer(listFill)
        card.layer?.addSublayer(divider)
        addRow.isEnabled = false
        card.addSubview(addRow)
    }

    func setChecked(_ text: String?) { refresh.title = text ?? ""; needsLayout = true }
    func setUpdates(_ title: String?, tooltip: String) {
        update.isHidden = title == nil
        update.title = title ?? ""
        updateTooltip?.text = tooltip
        needsLayout = true
    }

    private var twoColumns: Bool { bounds.width >= 768 }

    // ProviderSettingsPanel.tsx:1031-1049: divide-y is inside each row's box.
    private var listGap: CGFloat { DesignGeometry.usesClassic(self) ? 1 : 0 }
    private func listHeight(width: CGFloat) -> CGFloat { list.reduce(0) { $0 + $1.height(forWidth: width) + listGap } + 44 }

    func height(forWidth width: CGFloat) -> CGFloat {
        let editorWidth = width >= 768 ? width - 272 - 2 : width - 2
        let editorHeight = (editor?.height(forWidth: editorWidth) ?? 60)
        let listWidth: CGFloat = width >= 768 || DesignGeometry.usesClassic(self) ? 272 : width - 2
        let listHeight = listHeight(width: listWidth)
        let cardHeight = width >= 768 ? max(512, listHeight, editorHeight) : listHeight + 1 + editorHeight
        return 28 + 10 + cardHeight + 2
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        // The section title of SettingsSectionView: 6316's `text-base font-semibold text-foreground` (settingsLayout.tsx:259).
        let dither = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let classic = DesignGeometry.usesClassic(self)
        title.font = classic ? DSFont.ui(14) : DSFont.ui(16, weight: .semibold)
        title.lineHeight = classic ? 20 : 24
        title.color = Themed.color(\.contrastForeground, classic ? 0.7 : 1)
        title.frame = NSRect(x: 16, y: classic ? 4 : 2, width: ceil(title.textWidth) + 1, height: title.lineHeight ?? 20)
        add.frame = NSRect(x: title.frame.maxX + 4, y: 2, width: 24, height: 24)
        // Redesign keeps one way to add a provider, the list's last row: the "+" by the title repeated it (G4, round 2).
        add.isHidden = dither
        // `-me-2 flex gap-2`: the ghost buttons' padding sits past the card's text edge.
        let rs = refresh.intrinsicContentSize
        let edge = classic ? w - 16 : w - 8
        refresh.frame = NSRect(x: edge - rs.width, y: (28 - rs.height) / 2, width: rs.width, height: rs.height)
        let us = update.intrinsicContentSize
        update.frame = NSRect(x: refresh.frame.minX - 8 - us.width, y: (28 - us.height) / 2, width: us.width, height: us.height)
        card.frame = NSRect(x: 0, y: 38, width: w, height: bounds.height - 38)
        // Not `insetBy`: on a card smaller than 2pt it returns `.null`, whose infinite origin crashed
        // CALayer when the page laid out before it had a size (opening Providers from a link).
        let inner = CGRect(x: 1, y: 1, width: max(0, card.bounds.width - 2), height: max(0, card.bounds.height - 2))
        var y = inner.minY
        let listWidth = twoColumns ? 272 : inner.width
        for row in list {
            let h = row.height(forWidth: listWidth)
            row.frame = NSRect(x: inner.minX, y: y, width: listWidth, height: h)
            y += h + listGap
        }
        addRow.frame = NSRect(x: inner.minX, y: y, width: listWidth, height: 44)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if twoColumns {
            listFill.frame = CGRect(x: inner.minX, y: inner.minY, width: 272, height: inner.height)
            divider.frame = CGRect(x: inner.minX + 272, y: inner.minY, width: 1, height: inner.height)
            editor?.frame = NSRect(x: inner.minX + 273, y: inner.minY, width: inner.width - 273, height: inner.height)
        } else {
            listFill.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: y + 44 - inner.minY)
            divider.frame = CGRect(x: inner.minX, y: y + 44, width: inner.width, height: 1)
            editor?.frame = NSRect(x: inner.minX, y: y + 45, width: inner.width, height: inner.maxY - y - 45)
        }
        CATransaction.commit()
    }

    override func updateLayer() {
        super.updateLayer()
        listFill.backgroundColor = Themed.color(\.muted, 0.1).cgColor(in: self)
        divider.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }

    /// The list's last row: "+ Add provider" (`px-4 py-3 text-sm text-muted-foreground`).
    final class SidebarStyleAddRow: ControlView {
        private let icon = IconView(name: .plus, size: 16)
        private let label = LabelView("Add provider", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            scalesWhenPressed = false
            transitions = .colors // transition-colors hover:bg-muted/25 hover:text-foreground (ProviderSettingsPanel.tsx:1196)
            label.lineHeight = 20
            addSubview(icon)
            addSubview(label)
            restyle()
        }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
        override func updateLayer() { restyle() }
        private func restyle() {
            let hot = state.hovered || state.focusVisible
            label.color = Themed.color(hot ? \.foreground : \.mutedForeground)
            icon.strokeColor = label.color
            Motion.setBackground(layer, hot ? Themed.color(\.muted, 0.25).cgColor(in: self) : nil)
        }
        override func layout() {
            super.layout()
            icon.frame = NSRect(x: 16, y: (bounds.height - 16) / 2, width: 16, height: 16)
            label.frame = NSRect(x: 44, y: (bounds.height - 20) / 2, width: bounds.width - 60, height: 20)
        }
    }
}

/// One instance in the list (ProviderInstanceCard.tsx `mode === "list"`): icon, name, version, status line, switch.
final class ProviderListRow: ControlView {
    let toggle = SwitchView(isOn: false)
    private let icon: NSView
    private let name = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
    private let version = LabelView("", font: DSFont.mono(12), color: Themed.color(\.mutedForeground))
    private let status = TextBlockView()
    private let dot = CALayer()
    private let fill = CALayer()
    private let showsDot: Bool
    private let enabled: Bool
    var onSelect: (() -> Void)?
    var isSelected = false { didSet { Motion.transitioning(window == nil ? [] : transitions) { restyle() } } }
    /// The version advisory button (`icon-micro`) after the version, and the update progress in place of the status.
    var advisory: ButtonView? { didSet { oldValue?.removeFromSuperview(); advisory.map(addSubview); needsLayout = true } }
    var updateProgress: String? { didSet { if let updateProgress { status.text = updateProgress; dot.isHidden = true } } }
    /// The project override's inheritance glyph and reset arrow before the switch (`flex h-5 items-center gap-1`).
    var overrideControls: NSView? { didSet { oldValue?.removeFromSuperview(); overrideControls.map(addSubview); needsLayout = true } }
    private var overrideWidth: CGFloat { overrideControls == nil ? 0 : 40 + 4 }

    /// `enabled` is the project's effective value when a project override applies (ProviderInstanceCard.tsx:672).
    init(row: ProvidersLogic.Row, provider: ServerProvider?, enabled effective: Bool? = nil) {
        let on = effective ?? row.enabled
        let displayName = row.instance["displayName"]?.stringValue ?? ProvidersLogic.label(row.driver) ?? row.driver
        icon = ProviderIcon.make(driver: row.driver, displayName: displayName, size: 16, color: Themed.color(\.foreground, 0.8),
                                 badge: ProviderBadge.settingsCard(row, displayName: displayName))
        enabled = on
        let key = on ? ProvidersLogic.statusKey(provider.map { var p = $0; p.enabled = true; return p }) : "disabled"
        showsDot = key == "warning" || key == "error"
        super.init(frame: .zero)
        scalesWhenPressed = false
        transitions = [.background] // transition-colors on the row (ProviderInstanceCard.tsx:914)
        layer?.addSublayer(fill)
        name.text = displayName
        name.lineHeight = 20
        version.text = ProvidersLogic.versionLabel(provider?.version) ?? ""
        version.lineHeight = 16
        // `liveProvider.enabled` is machine-wide; a project override can turn it on (ProviderInstanceCard.tsx:680-683).
        var summary: (headline: String, detail: String?) = !on ? ("Disabled", nil) : effective == nil ? ProvidersLogic.summary(provider) : ProvidersLogic.summary(provider.map { var p = $0; p.enabled = true; return p })
        // Redesign: a switch that is on beside "Disabled" read as a contradiction; the server's report is what's off.
        if on, summary.headline == "Disabled", DesignGeometry.usesClassic(self) { summary.headline = ProvidersLogic.serverOffHeadline }
        status.text = summary.headline + (showsDot ? summary.detail.map { " · \($0)" } ?? "" : "")
        status.font = DSFont.ui(12)
        status.lineHeight = 18
        status.maxLines = 2
        status.color = Themed.color(\.mutedForeground, 0.8)
        dot.cornerRadius = 3
        dot.backgroundColor = (key == "error" ? Themed.color(\.destructive) : Themed.color(\.warning)).cgColor
        dot.isHidden = !showsDot
        layer?.addSublayer(dot)
        for v in [icon, name, version, status, toggle] as [NSView] { addSubview(v) }
        toggle.isOn = on
        toggle.setAccessibilityLabel("Enable \(displayName)")
        action = { [weak self] in self?.onSelect?() }
        setAccessibilityLabel("Select \(displayName)")
        restyle()
    }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    /// `min-h-18 py-3`: the name line, `mt-0.5`, and up to two status lines.
    func height(forWidth width: CGFloat) -> CGFloat {
        let right = width - 16 - toggle.intrinsicContentSize.width - 12 - overrideWidth
        let sx: CGFloat = 16 + 20 + 12 + (showsDot ? 12 : 0)
        return max(72, 12 + 20 + 2 + status.height(forWidth: max(0, right - sx)) + 12)
    }

    private func restyle() {
        // `bg-foreground/[0.06]` selected, `hover:bg-muted/25` (ProviderInstanceCard.tsx:1178).
        Motion.setBackground(fill, isSelected ? Themed.color(\.foreground, 0.06).cgColor(in: self) : state.hoverOrPressed ? Themed.color(\.muted, 0.25).cgColor(in: self) : nil)
        let dim: CGFloat = !enabled && !isSelected && !state.hoverOrPressed ? 0.6 : 1
        // `opacity-60 transition-opacity group-hover:opacity-100` (ProviderInstanceCard.tsx:918-922).
        for v in [icon, name, version, status] as [NSView] { HoverReveal.fade(v, to: dim) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.frame = bounds
        CATransaction.commit()
        let s = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: bounds.width - 16 - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        let textX: CGFloat = 16 + 20 + 12
        let right = toggle.frame.minX - 12 - overrideWidth
        overrideControls?.frame = NSRect(x: toggle.frame.minX - 4 - overrideWidth + 4, y: (bounds.height - 20) / 2, width: overrideWidth - 4, height: 20)
        icon.frame = NSRect(x: 16 + 2, y: 12 + 2, width: 16, height: 16)
        let nw = min(ceil(name.textWidth) + 1, max(0, right - textX))
        name.frame = NSRect(x: textX, y: 12, width: nw, height: 20)
        let vw = min(96, ceil(version.textWidth) + 1)
        version.frame = NSRect(x: textX + nw + 8, y: 14, width: max(0, min(vw, right - textX - nw - 8)), height: 16)
        advisory?.frame = NSRect(x: version.text.isEmpty ? textX + nw + 8 : version.frame.maxX + 8, y: 12, width: 20, height: 20)
        var sx = textX
        if showsDot && !dot.isHidden {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            dot.frame = CGRect(x: sx, y: 34 + 6, width: 6, height: 6)
            CATransaction.commit()
            sx += 6 + 6
        }
        status.frame = NSRect(x: sx, y: 12 + 20 + 2, width: max(0, right - sx), height: status.height(forWidth: max(0, right - sx)))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if toggle.frame.contains(p) || overrideControls?.frame.contains(p) == true { return }
        super.mouseDown(with: event)
    }
}

/// The editor column (`space-y-6 p-4`).
final class ProviderEditorView: DSView {
    var sections: [NSView & SettingsGroupRow] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; sections.forEach(addSubview); needsLayout = true } }
    func height(forWidth width: CGFloat) -> CGFloat {
        let padding: CGFloat = DesignGeometry.usesClassic(self) ? 16 : 0
        return sections.reduce(0) { $0 + $1.height(forWidth: width - 2 * padding) } + 24 * CGFloat(max(0, sections.count - 1)) + 32
    }
    override func layout() {
        super.layout()
        let padding: CGFloat = DesignGeometry.usesClassic(self) ? 16 : 0
        var y: CGFloat = 16
        for s in sections {
            let h = s.height(forWidth: bounds.width - 2 * padding)
            s.frame = NSRect(x: padding, y: y, width: bounds.width - 2 * padding, height: h)
            y += h + 24
        }
    }
}

/// `ProviderModelsSection` inside the Models card (`px-4 py-3`): the note, the toolbar (filter, Disable all, count,
/// Add custom model), the grouped list, and the add form.
final class ProviderModelsView: DSView, SettingsGroupRow {
    private let note = TextBlockView()
    private let filter = InputView(placeholder: "Filter models", text: "", size: .sm)
    private let bulk = ButtonView("Disable all", variant: .ghostMuted, size: .xs)
    private let count = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let addButton = ButtonView("Add custom model", icon: .plus, variant: .ghostMuted, size: .xs)
    private let addInput = InputView(placeholder: "model-slug", text: "", size: .sm)
    private let addConfirm = ButtonView("Add", variant: .outline, size: .sm)
    private let addCancel = ButtonView("Cancel", variant: .ghost, size: .sm)
    private let errorText = LabelView("", font: DSFont.ui(12), color: Themed.color(\.destructive))
    private var rows: [NSView] = []
    var builtinModels: [ServerProviderModel] = []
    private let driver: String
    private var models: [ProvidersLogic.DisplayModel]
    private var favorites: Set<String>
    private var hiddenSlugs: Set<String>
    private let canManage: Bool
    var onFavorite: ((String) -> Void)?
    var onHidden: (([String]) -> Void)?
    /// A single toggle passes its model and whether it was hidden; a bulk toggle passes nil to drop every held placement.
    var onHold: ((String?, Bool) -> Void)?
    /// The hidden set the groups follow, which keeps a toggled row in place; nil follows `hiddenSlugs`.
    var placedHidden: Set<String>?
    var onOrder: (([String]) -> Void)?
    var onAdd: ((String) -> Void)?
    var onEdit: ((JSONValue) -> Void)?
    var customDefinitions: [String: JSONValue] = [:]
    private var editedSlug: String?
    var onRemove: ((String) -> Void)?
    var onAddOpen: ((Bool) -> Void)?
    var onHeightChange: (() -> Void)?
    var addOpen = false { didSet { syncAdd() } }
    private var error: String? { didSet { errorText.text = error ?? ""; errorText.isHidden = error == nil; onHeightChange?() } }

    static let placeholders = ["codex": "gpt-6.7-codex-ultra-preview", "claudeAgent": "claude-sonnet-5", "cursor": "claude-sonnet-4-6",
                               "opencode": "openai/gpt-5", "pi": "anthropic/claude-sonnet-5"]

    /// `sharedPreferences`: the environment keeps favorites, visibility and order (2994 servers,
    /// ProviderInstanceCard.tsx:1293-1295), not this device.
    init(models: [ProvidersLogic.DisplayModel], favorites: Set<String>, hidden: Set<String>, driver: String, canManage: Bool,
         sharedPreferences: Bool = false) {
        self.driver = driver
        self.models = models
        self.favorites = favorites
        self.hiddenSlugs = hidden
        self.canManage = canManage && driver != "antigravity"
        super.init(frame: .zero)
        note.text = sharedPreferences
            ? "Model preferences and custom models are saved on the selected environment and shared across connected devices."
            : "Favorites, visibility, and ordering are saved on this device. Custom models are saved on the selected environment."
        note.font = DSFont.ui(12)
        note.lineHeight = 16
        note.color = Themed.color(\.mutedForeground)
        addSubview(note)
        filter.frame.size = NSSize(width: 224, height: 28)
        filter.setAccessibilityLabel("Filter models")
        filter.isHidden = models.count <= 8
        filter.onChange = { [weak self] _ in self?.rebuild(); self?.onHeightChange?() }
        filter.escapeClears = true
        addSubview(filter)
        let builtIn = models.filter { !$0.isCustom }
        bulk.title = !builtIn.isEmpty && builtIn.allSatisfy { hidden.contains($0.slug) } ? "Enable all" : "Disable all"
        bulk.isHidden = builtIn.isEmpty
        bulk.action = { [weak self] in
            guard let self else { return }
            self.onHold?(nil, false)
            self.onHidden?(ProvidersLogic.bulkToggle(self.models, hidden: Array(self.hiddenSlugs)))
        }
        addSubview(bulk)
        let fav = models.filter { favorites.contains($0.slug) }.count
        let hid = models.filter { !$0.isCustom && hidden.contains($0.slug) }.count
        count.text = "\(models.count) model\(models.count == 1 ? "" : "s")" + (fav > 0 ? " · \(fav) favorite\(fav == 1 ? "" : "s")" : "") + (hid > 0 ? " · \(hid) hidden" : "")
        count.lineHeight = 16
        addSubview(count)
        addButton.iconSize = 12
        addButton.isHidden = !self.canManage
        addButton.action = { [weak self] in self?.onAddOpen?(true); self?.addOpen = true }
        addSubview(addButton)
        addInput.placeholder = Self.placeholders[driver] ?? "model-slug"
        addInput.onChange = { [weak self] _ in if self?.error != nil { self?.error = nil } }
        addInput.onSubmit = { [weak self] in self?.submitAdd() }
        addInput.onCommand = { [weak self] selector in
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            self?.cancelAdd()
            return true
        }
        // Settings' Esc monitor runs before the field sees the key (#41686).
        addInput.takesEscape = { [weak self] in self?.cancelAdd(); return self != nil }
        addConfirm.action = { [weak self] in self?.submitAdd() }
        addCancel.action = { [weak self] in self?.cancelAdd() }
        for v in [addInput, addConfirm, addCancel, errorText] as [NSView] { addSubview(v) }
        errorText.lineHeight = 16
        errorText.isHidden = true
        rebuild()
        syncAdd()
    }

    private struct RowInput: Equatable {
        var model: ProvidersLogic.DisplayModel
        var favorite: Bool
        var hidden: Bool
    }
    private var rowCache: [String: (RowInput, ModelRow)] = [:]
    private(set) var createdModelRows = 0

    func update(models: [ProvidersLogic.DisplayModel], favorites: Set<String>, hidden: Set<String>) {
        guard self.models != models || self.favorites != favorites || hiddenSlugs != hidden else { return }
        self.models = models
        self.favorites = favorites
        hiddenSlugs = hidden
        filter.isHidden = models.count <= 8
        let builtIn = models.filter { !$0.isCustom }
        bulk.title = !builtIn.isEmpty && builtIn.allSatisfy { hidden.contains($0.slug) } ? "Enable all" : "Disable all"
        bulk.isHidden = builtIn.isEmpty
        let fav = models.filter { favorites.contains($0.slug) }.count
        let hid = models.filter { !$0.isCustom && hidden.contains($0.slug) }.count
        count.text = "\(models.count) model\(models.count == 1 ? "" : "s")" + (fav > 0 ? " · \(fav) favorite\(fav == 1 ? "" : "s")" : "") + (hid > 0 ? " · \(hid) hidden" : "")
        let slugs = Set(models.map(\.slug))
        rowCache = rowCache.filter { slugs.contains($0.key) }
        rebuild()
        onHeightChange?()
    }

    private func syncAdd() {
        for v in [addInput, addConfirm, addCancel] as [NSView] { v.isHidden = !addOpen || !canManage }
        addButton.isHidden = !canManage || addOpen
        needsLayout = true
        if addOpen { DispatchQueue.main.async { [weak self] in guard let self else { return }; self.window?.makeFirstResponder(self.addInput) } }
    }

    private func submitAdd() {
        let custom = models.filter(\.isCustom).map(\.slug)
        if let e = ProvidersLogic.customModelError(addInput.text, live: models, custom: custom) { error = e; return }
        let slug = addInput.text.trimmingCharacters(in: .whitespacesAndNewlines)
        addInput.text = ""
        error = nil
        addOpen = false
        onAdd?(slug)
    }

    private func cancelAdd() { addInput.text = ""; error = nil; addOpen = false; onAddOpen?(false) }

    private var filtering: Bool { !filter.isHidden && !filter.text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func group(_ m: ProvidersLogic.DisplayModel) -> String {
        favorites.contains(m.slug) ? "favorite" : !m.isCustom && (placedHidden ?? hiddenSlugs).contains(m.slug) ? "hidden" : "visible"
    }

    private func rebuild() {
        let previousRows = rows
        rows = []
        let q = filter.text.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = filtering ? models.filter { $0.name.lowercased().contains(q) || $0.slug.lowercased().contains(q) } : models
        if visible.isEmpty {
            let empty = LabelView(filtering ? "No models match." : "No models reported for this provider yet.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            empty.lineHeight = 16
            rows.append(empty)
        }
        let favoriteCount = models.filter { favorites.contains($0.slug) }.count
        for (i, m) in visible.enumerated() {
            let g = group(m)
            let starts = i == 0 || group(visible[i - 1]) != g
            if starts && ((favoriteCount > 0 && g == "favorite") || (favoriteCount > 0 && g == "visible") || g == "hidden") {
                let label = LabelView(g == "favorite" ? "Favorites" : g == "visible" ? "All" : "Hidden from picker", font: DSFont.ui(11),
                                      color: Themed.color(\.mutedForeground))
                label.lineHeight = 16
                label.identifier = NSUserInterfaceItemIdentifier(i == 0 ? "first-group" : "group")
                rows.append(label)
            }
            let index = models.firstIndex { $0.slug == m.slug }!
            let canUp = !filtering && index > 0 && group(models[index - 1]) == g
            let canDown = !filtering && index + 1 < models.count && group(models[index + 1]) == g
            let state = RowInput(model: m, favorite: favorites.contains(m.slug), hidden: !m.isCustom && hiddenSlugs.contains(m.slug))
            let row: ModelRow
            if let cached = rowCache[m.slug], cached.0 == state {
                row = cached.1
            } else {
                row = ModelRow(model: m, favorite: state.favorite, hidden: state.hidden, canUp: canUp, canDown: canDown,
                               showMoves: !filtering && !state.hidden, canManage: canManage)
                createdModelRows += 1
                rowCache[m.slug] = (state, row)
            }
            row.setMovement(canUp: canUp, canDown: canDown, showMoves: !filtering && !state.hidden)
            row.onFavorite = { [weak self] in self?.onFavorite?(m.slug) }
            row.onHidden = { [weak self] hide in
                guard let self else { return }
                guard hide != self.hiddenSlugs.contains(m.slug) else { return }
                self.onHold?(m.slug, self.hiddenSlugs.contains(m.slug))
                var next = Array(self.hiddenSlugs)
                if hide { next.append(m.slug) } else { next.removeAll { $0 == m.slug } }
                self.onHidden?(next)
            }
            row.onMove = { [weak self] dir in
                guard let self else { return }
                var order = self.models.map(\.slug)
                guard let index = order.firstIndex(of: m.slug), order.indices.contains(index + dir) else { return }
                order.swapAt(index, index + dir)
                self.onOrder?(order)
            }
            row.onRemove = { [weak self] in self?.onRemove?(m.slug) }
            row.onEdit = { [weak self] in self?.editedSlug = m.slug; self?.rebuild(); self?.onHeightChange?() }
            rows.append(row)
            if editedSlug == m.slug {
                let editor = ComposerCustomModelEditor(entry: customDefinitions[m.slug] ?? .string(m.slug), driver: driver, builtins: builtinModels)
                editor.onHeightChange = { [weak self] in self?.needsLayout = true; self?.onHeightChange?() }
                editor.onCancel = { [weak self] in self?.editedSlug = nil; self?.rebuild(); self?.onHeightChange?() }
                editor.onSave = { [weak self] definition in self?.editedSlug = nil; self?.onEdit?(definition) }
                rows.append(editor)
            }
        }
        let mounted = Set(rows.map(ObjectIdentifier.init))
        previousRows.filter { !mounted.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        rows.filter { $0.superview !== self }.forEach(addSubview)
        needsLayout = true
    }

    private func layoutAll(width: CGFloat, place: Bool) -> CGFloat {
        var y: CGFloat = 12
        let nh = note.height(forWidth: width - 32)
        if place { note.frame = NSRect(x: 16, y: y, width: width - 32, height: nh) }
        y += nh + 12
        // Toolbar.
        if place {
            var x: CGFloat = 16
            if !filter.isHidden { filter.frame = NSRect(x: x, y: y, width: min(224, width - 32), height: 28); x += 224 + 8 }
            if !bulk.isHidden {
                let bw = bulk.intrinsicContentSize.width
                bulk.frame = NSRect(x: x, y: y + 2, width: bw, height: 24)
                x += bw + 8
            }
            count.frame = NSRect(x: x, y: y + 6, width: ceil(count.textWidth) + 1, height: 16)
            let aw = addButton.intrinsicContentSize.width
            // ProviderModelsSection.tsx:338 pulls the ghost button's end padding to the column edge.
            addButton.frame = NSRect(x: width - (DesignGeometry.usesClassic(self) ? 16 : 8) - aw, y: y + 2, width: aw, height: 24)
        }
        y += 28 + 8
        for r in rows {
            let isLabel = r is LabelView
            let top: CGFloat = isLabel ? (r.identifier?.rawValue == "first-group" ? 4 : 20) : 0
            let h: CGFloat = r is ComposerCustomModelEditor ? r.intrinsicContentSize.height + 12 : isLabel ? 16 + 6 : 28
            if place { r.frame = NSRect(x: 16 + (isLabel ? 8 : 0) - (isLabel ? 0 : 8), y: y + top, width: width - 32 + (isLabel ? -8 : 16), height: r is ComposerCustomModelEditor ? h - 12 : isLabel ? 16 : 28) }
            y += top + h
        }
        if addOpen && canManage {
            y += 12
            if place {
                let bw = addConfirm.intrinsicContentSize.width, cw = addCancel.intrinsicContentSize.width
                addCancel.frame = NSRect(x: width - 16 - cw, y: y, width: cw, height: 28)
                addConfirm.frame = NSRect(x: addCancel.frame.minX - 8 - bw, y: y, width: bw, height: 28)
                addInput.frame = NSRect(x: 16, y: y, width: max(0, addConfirm.frame.minX - 8 - 16), height: 28)
            }
            y += 28
        }
        if error != nil {
            y += 8
            if place { errorText.frame = NSRect(x: 16, y: y, width: width - 32, height: 16) }
            y += 16
        }
        return y + 12
    }

    func height(forWidth width: CGFloat) -> CGFloat { layoutAll(width: width, place: false) }
    override func layout() { super.layout(); _ = layoutAll(width: bounds.width, place: true) }

    /// One model (`grid h-7 grid-cols-[1.5rem_minmax(0,1fr)_auto_minmax(5.5rem,auto)_auto]`): star, name and slug,
    /// capabilities, move and custom actions, the picker switch.
    final class ModelRow: DSView {
        private let star = ButtonView(nil, icon: .star, variant: .ghostMuted, size: .iconMicro)
        private let name = LabelView("", font: DSFont.ui(12), color: Themed.color(\.foreground, 0.9))
        private let slug = LabelView("", font: DSFont.mono(11), color: Themed.color(\.mutedForeground, 0.7))
        private let custom = LabelView("custom", font: DSFont.ui(11), color: Themed.color(\.mutedForeground, 0.7))
        private let caps = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground, 0.7))
        private let up = ButtonView(nil, icon: .arrowUp, variant: .ghostMuted, size: .iconMicro)
        private let down = ButtonView(nil, icon: .arrowDown, variant: .ghostMuted, size: .iconMicro)
        private let remove = ButtonView(nil, icon: .x, variant: .ghostMuted, size: .iconMicro)
        private let edit = ButtonView(nil, icon: .pencil, variant: .ghostMuted, size: .iconMicro)
        private let toggle = SwitchView(isOn: true, size: .sm)
        private var showMoves: Bool
        private let isCustom: Bool
        /// `rounded-md transition-colors hover:bg-muted/30` (ProviderModelsSection.tsx:478).
        private var hover: HoverGroup?
        var onFavorite: (() -> Void)?
        var onHidden: ((Bool) -> Void)?
        var onMove: ((Int) -> Void)?
        var onRemove: (() -> Void)?
        var onEdit: (() -> Void)?

        init(model: ProvidersLogic.DisplayModel, favorite: Bool, hidden: Bool, canUp: Bool, canDown: Bool, showMoves: Bool, canManage: Bool) {
            self.showMoves = showMoves
            isCustom = model.isCustom
            super.init(frame: .zero)
            alphaValue = hidden ? 0.5 : 1
            star.iconSize = 12
            if favorite { star.iconColor = Themed.color(\.warning) }
            star.setAccessibilityLabel("\(favorite ? "Remove" : "Add") \(model.name) \(favorite ? "from" : "to") favorites")
            _ = TooltipController.attach(to: star, text: favorite ? "Remove from favorites" : "Add to favorites")
            star.action = { [weak self] in self?.onFavorite?() }
            name.text = model.name
            name.lineHeight = 16
            if hidden { name.color = Themed.color(\.mutedForeground) }
            slug.text = model.name != model.slug ? model.slug : ""
            slug.lineHeight = 14
            custom.isHidden = !model.isCustom
            custom.lineHeight = 14
            caps.text = model.capabilities.joined(separator: " · ")
            caps.lineHeight = 14
            for (b, label) in [(up, "Move \(model.name) up"), (down, "Move \(model.name) down"), (remove, "Remove \(model.slug)")] {
                b.iconSize = 12
                b.setAccessibilityLabel(label)
            }
            _ = TooltipController.attach(to: up, text: "Move up")
            _ = TooltipController.attach(to: down, text: "Move down")
            _ = TooltipController.attach(to: remove, text: "Remove custom model")
            up.isEnabled = canUp
            down.isEnabled = canDown
            up.isHidden = !showMoves
            down.isHidden = !showMoves
            up.action = { [weak self] in self?.onMove?(-1) }
            down.action = { [weak self] in self?.onMove?(1) }
            remove.isHidden = !model.isCustom
            remove.isEnabled = canManage
            remove.action = { [weak self] in self?.onRemove?() }
            edit.isHidden = !model.isCustom
            edit.isEnabled = canManage
            edit.setAccessibilityLabel("Edit custom model")
            edit.action = { [weak self] in self?.onEdit?() }
            toggle.isOn = !hidden
            toggle.isEnabled = !model.isCustom
            toggle.setAccessibilityLabel("Show \(model.name) in the model picker")
            _ = TooltipController.attach(to: toggle, text: model.isCustom ? "Custom models are always shown in the picker" : hidden ? "Hidden from picker" : "Shown in picker")
            toggle.onChange = { [weak self] on in self?.onHidden?(!on) }
            for v in [star, name, slug, custom, caps, up, down, remove, edit, toggle] as [NSView] { addSubview(v) }
            layer?.cornerRadius = 6
            hover = HoverGroup(self) { [weak self] _ in self?.restyleHover(transitioning: true) }
        }

        func setMovement(canUp: Bool, canDown: Bool, showMoves: Bool) {
            guard up.isEnabled != canUp || down.isEnabled != canDown || self.showMoves != showMoves else { return }
            self.showMoves = showMoves
            up.isEnabled = canUp
            down.isEnabled = canDown
            up.isHidden = !showMoves
            down.isHidden = !showMoves
            needsLayout = true
        }

        private func restyleHover(transitioning: Bool) {
            let color = hover?.hovered == true ? Themed.color(\.muted, 0.3).cgColor(in: self) : nil
            Motion.transitioning(transitioning ? .background : []) { Motion.setBackground(layer, color) }
        }

        override func updateLayer() { restyleHover(transitioning: false) }

        override func layout() {
            super.layout()
            let h = bounds.height
            star.frame = NSRect(x: 8, y: (h - 20) / 2, width: 20, height: 20)
            let ts = toggle.intrinsicContentSize
            toggle.frame = NSRect(x: bounds.width - 8 - ts.width, y: (h - ts.height) / 2, width: ts.width, height: ts.height)
            // Actions column: at least 88 wide, buttons right-aligned.
            var ax = toggle.frame.minX - 8
            for b in [remove, edit, down, up] where !b.isHidden { ax -= 20; b.frame = NSRect(x: ax, y: (h - 20) / 2, width: 20, height: 20); ax -= 2 }
            let actionsLeft = min(ax, toggle.frame.minX - 8 - 88)
            let classic = DesignGeometry.usesClassic(self)
            func textWidth(_ label: LabelView) -> CGFloat { classic ? ceil(label.textWidth) + 1 : label.textWidth }
            let cw = caps.text.isEmpty ? 0 : textWidth(caps)
            caps.frame = NSRect(x: actionsLeft - 8 - cw, y: (h - 14) / 2, width: cw, height: 14)
            let textRight = caps.frame.minX - 8
            var x: CGFloat = 8 + 24 + 8
            let nw = min(textWidth(name), max(0, textRight - x))
            name.frame = NSRect(x: x, y: (h - 16) / 2, width: nw, height: 16)
            x += nw + 8
            if !slug.text.isEmpty {
                let sw = min(textWidth(slug), max(0, textRight - x))
                slug.frame = NSRect(x: x, y: (h - 14) / 2 + 1, width: sw, height: 14)
                x += sw + 8
            }
            if !custom.isHidden { custom.frame = NSRect(x: x, y: (h - 14) / 2 + 1, width: min(ceil(custom.textWidth) + 1, max(0, textRight - x)), height: 14) }
        }
    }
}

public enum UsageHubLogic {
    /// `sourceIdFromUrl`: `cliproxy-<host>`, dots and dashes kept, anything else (a port's colon) folded to a dash.
    public static func sourceId(_ url: String) -> String {
        let host = URL(string: url).flatMap { u in u.host.map { h in u.port.map { "\(h):\($0)" } ?? h } } ?? url
        var slug = host.lowercased().replacingOccurrences(of: "[^a-z0-9.-]+", with: "-", options: .regularExpression)
        slug = slug.replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression)
        return "cliproxy-\(slug.isEmpty ? "hub" : slug)"
    }
}

/// The add hub form: labels over inputs, `grid gap-4` with `gap-1.5` inside each field.
final class UsageHubFormView: DSView {
    private let fields: [(LabelView, NSView)]
    init(_ fields: [(String, NSView)]) {
        self.fields = fields.map { (FormLabel.make($0.0), $0.1) }
        super.init(frame: .zero)
        for (l, v) in self.fields { addSubview(l); addSubview(v) }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: CGFloat(fields.count) * 70 - 16) }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for (l, v) in fields {
            l.frame = NSRect(x: 0, y: y, width: bounds.width, height: 16)
            v.frame = NSRect(x: 0, y: y + 22, width: bounds.width, height: 32)
            y += 70
        }
    }
}

extension ProviderBadge {
    /// `titleIconNode` (ProviderInstanceCard.tsx:732-750): the badge only with an accent color, `size-5`
    /// around the 16pt glyph and two more points out, ringed in `card`.
    @MainActor
    static func settingsCard(_ row: ProvidersLogic.Row, displayName: String) -> ProviderBadge? {
        ProviderEnvironmentLogic.accentColor(row.instance["accentColor"]?.stringValue).map {
            ProviderBadge(initials: ProviderIcon.initials(displayName), accent: $0, size: .small, overhang: 4, ring: Themed.color(\.card))
        }
    }
}

/// A 224pt settings text field that can hold a refused value: `aria-invalid` on the input and a destructive
/// `text-2xs` note under it (`flex flex-col gap-1`, ProviderSettingsForm.tsx:634-660).
final class ValidatedFieldControl: DSView {
    let input: InputView
    private let note = LabelView("Enter a valid value. It was not saved.", font: DSFont.ui(11), color: Themed.color(\.destructive))
    var onHeightChange: (() -> Void)?
    var rejected = false {
        didSet {
            guard rejected != oldValue else { return }
            input.isInvalid = rejected
            note.isHidden = !rejected
            invalidateIntrinsicContentSize()
            superview?.invalidateIntrinsicContentSize()
            superview?.needsLayout = true
            onHeightChange?()
        }
    }

    init(placeholder: String, text: String) {
        input = InputView(placeholder: placeholder, text: text, size: .sm)
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 28))
        note.lineHeight = 16
        note.isHidden = true
        addSubview(input)
        addSubview(note)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 224, height: rejected ? 28 + 4 + 16 : 28) }
    override func layout() {
        super.layout()
        input.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 28)
        note.frame = NSRect(x: 0, y: 32, width: bounds.width, height: 16)
    }
}
