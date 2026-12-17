import Foundation

// The subset of `server.getConfig` and `subscribeServerConfig` the composer's pickers read:
// providers with their models and option descriptors, and the settings that seed new threads.
// Schemas: packages/contracts/src/server.ts:213-300 (ServerProvider), :75-86 (ServerProviderModel),
// packages/contracts/src/model.ts:7-53 (descriptors and selections). docs/protocol.md 9.4 and 9.6.

/// `RuntimeMode` (packages/contracts/src/providerPolicy.ts:25-32). Default `full-access`.
public struct RuntimeMode: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let approvalRequired: Self = "approval-required"
    public static let autoAcceptEdits: Self = "auto-accept-edits"
    public static let auto: Self = "auto"
    public static let fullAccess: Self = "full-access"
    /// The access picker's order (runtimeModeConfig.ts object order).
    public static let all: [RuntimeMode] = [.approvalRequired, .autoAcceptEdits, .auto, .fullAccess]
}

/// A `ProviderOptionSelection` value: a non-empty string or a boolean.
public enum ProviderOptionValue: Codable, Hashable, Sendable {
    case string(String)
    case bool(Bool)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) } else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        }
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
}

/// `ProviderOptionSelection` (model.ts:46-53): `{id, value}`.
public struct ProviderOptionSelection: Codable, Hashable, Sendable {
    public var id: String
    public var value: ProviderOptionValue
    public init(id: String, value: ProviderOptionValue) { self.id = id; self.value = value }
}

/// `ProviderOptionChoice` (model.ts:10-15).
public struct ProviderOptionChoice: Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var description: String?
    public var isDefault: Bool?
    public init(id: String, label: String, description: String? = nil, isDefault: Bool? = nil) {
        self.id = id; self.label = label; self.description = description; self.isDefault = isDefault
    }
}

/// `ProviderOptionDescriptor` (model.ts:18-44): a `select` with choices or a `boolean`. Unknown
/// types decode and are ignored by the pickers.
public struct ProviderOptionDescriptor: Codable, Hashable, Sendable {
    public struct Kind: OpenStringEnum {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let select: Self = "select"
        public static let boolean: Self = "boolean"
    }

    public var id: String
    public var label: String
    public var description: String?
    public var type: Kind
    public var options: [ProviderOptionChoice]
    public var currentValue: ProviderOptionValue?
    public var promptInjectedValues: [String]?
    /// 4928's `role: "reasoning"` marks a select as the reasoning control (contracts model.ts:31).
    public var role: String?

    /// `isReasoningControl` (client-runtime modelTraits.ts:12-23).
    public var isReasoningControl: Bool {
        (type == .select && role == "reasoning")
            || ["reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort", "thinking_level", "thought_level", "thinking"].contains(id)
    }

    public init(id: String, label: String, description: String? = nil, type: Kind, options: [ProviderOptionChoice] = [],
                currentValue: ProviderOptionValue? = nil, promptInjectedValues: [String]? = nil, role: String? = nil) {
        self.id = id; self.label = label; self.description = description; self.type = type; self.options = options
        self.currentValue = currentValue; self.promptInjectedValues = promptInjectedValues; self.role = role
    }

    private enum CodingKeys: String, CodingKey { case id, label, description, type, options, currentValue, promptInjectedValues, role }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        type = try c.decode(Kind.self, forKey: .type)
        options = try c.decodeIfPresent([ProviderOptionChoice].self, forKey: .options) ?? []
        currentValue = try c.decodeIfPresent(ProviderOptionValue.self, forKey: .currentValue)
        promptInjectedValues = try c.decodeIfPresent([String].self, forKey: .promptInjectedValues)
        role = try c.decodeIfPresent(String.self, forKey: .role)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(type, forKey: .type)
        if type == .select { try c.encode(options, forKey: .options) }
        try c.encodeIfPresent(currentValue, forKey: .currentValue)
        try c.encodeIfPresent(promptInjectedValues, forKey: .promptInjectedValues)
        try c.encodeIfPresent(role, forKey: .role)
    }
}

/// `ServerProviderModel` (server.ts:75-86). `capabilities` is `{optionDescriptors?} | null`; only
/// the descriptors are kept.
public struct ServerProviderModel: Decodable, Hashable, Sendable {
    public var slug: String
    public var name: String
    public var shortName: String?
    public var subProvider: String?
    public var aliases: [String]?
    /// `"new"` or absent.
    public var badge: String?
    public var isCustom: Bool
    public var isDefault: Bool?
    public var isLegacy: Bool?
    public var optionDescriptors: [ProviderOptionDescriptor]
    /// The model takes recorded audio, so Raw audio attaches a recording instead of a transcript (server.ts:104).
    public var supportsAudioInput: Bool

    public init(slug: String, name: String, shortName: String? = nil, subProvider: String? = nil, aliases: [String]? = nil,
                badge: String? = nil, isCustom: Bool = false, isDefault: Bool? = nil, isLegacy: Bool? = nil,
                optionDescriptors: [ProviderOptionDescriptor] = [], supportsAudioInput: Bool = false) {
        self.supportsAudioInput = supportsAudioInput
        self.slug = slug; self.name = name; self.shortName = shortName; self.subProvider = subProvider; self.aliases = aliases
        self.badge = badge; self.isCustom = isCustom; self.isDefault = isDefault; self.isLegacy = isLegacy
        self.optionDescriptors = optionDescriptors
    }

    private enum CodingKeys: String, CodingKey { case slug, name, shortName, subProvider, aliases, badge, isCustom, isDefault, isLegacy, capabilities, supportsAudioInput }
    private enum CapabilityKeys: String, CodingKey { case optionDescriptors }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slug = try c.decode(String.self, forKey: .slug)
        name = try c.decode(String.self, forKey: .name)
        shortName = try c.decodeIfPresent(String.self, forKey: .shortName)
        subProvider = try c.decodeIfPresent(String.self, forKey: .subProvider)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases)
        badge = try c.decodeIfPresent(String.self, forKey: .badge)
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault)
        isLegacy = try c.decodeIfPresent(Bool.self, forKey: .isLegacy)
        supportsAudioInput = (try? c.decodeIfPresent(Bool.self, forKey: .supportsAudioInput)) == true
        if (try? c.decodeNil(forKey: .capabilities)) == false, c.contains(.capabilities) {
            let caps = try c.nestedContainer(keyedBy: CapabilityKeys.self, forKey: .capabilities)
            optionDescriptors = try caps.decodeIfPresent([ProviderOptionDescriptor].self, forKey: .optionDescriptors) ?? []
        } else {
            optionDescriptors = []
        }
    }
}

/// `ServerProviderState` (server.ts): `ready`, `warning`, `error`, `disabled`, ...
public struct ServerProviderStatus: OpenStringEnum {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let ready: Self = "ready"
    public static let warning: Self = "warning"
    public static let error: Self = "error"
    public static let disabled: Self = "disabled"
}

/// `ServerProviderSlashCommand` (server.ts:102-112).
public struct ServerProviderSlashCommand: Codable, Hashable, Sendable {
    public struct Input: Codable, Hashable, Sendable { public var hint: String }
    public var name: String
    public var description: String?
    public var input: Input?
    public init(name: String, description: String? = nil, hint: String? = nil) {
        self.name = name; self.description = description; self.input = hint.map { Input(hint: $0) }
    }
}

/// `ServerProviderSkill` (server.ts:114-135).
public struct ServerProviderSkill: Codable, Hashable, Sendable {
    public var name: String
    public var description: String?
    public var path: String
    public var scope: String?
    public var enabled: Bool
    public var displayName: String?
    public var shortDescription: String?
    public var userInvocationOnly: Bool?
    public var userInvocable: Bool?
    public init(name: String, description: String? = nil, path: String, scope: String? = nil, enabled: Bool = true,
                displayName: String? = nil, shortDescription: String? = nil, userInvocable: Bool? = nil) {
        self.name = name; self.description = description; self.path = path; self.scope = scope; self.enabled = enabled
        self.displayName = displayName; self.shortDescription = shortDescription; self.userInvocable = userInvocable
    }
}

/// `ServerProviderWorkspaceSnapshot` (server.ts:137-145): skills and commands found under one cwd.
public struct ServerProviderWorkspaceSnapshot: Decodable, Hashable, Sendable {
    public var cwd: String
    public var checkedAt: String
    public var slashCommands: [ServerProviderSlashCommand]
    public var slashCommandsPending: Bool?
    public var skills: [ServerProviderSkill]
    /// A project's own models, for OpenCode's project config (server.ts:129-133 at 4928, #24585). Absent means the
    /// provider's machine `models`.
    public var models: [ServerProviderModel]?
    public var modelsPending: Bool?
    /// The directory scanned in place of `cwd` while its folder was missing (server.ts:154-155 at 6360, #58233).
    public var fallbackCwd: String?

    /// `isProviderWorkspaceSnapshotPending` (server.ts:147-152 at 4928): kept, and rescanned before its TTL.
    public var isPending: Bool { slashCommandsPending == true || modelsPending == true }
}

/// `ServerProvider` (server.ts:213-300), one configured provider instance. Fields nothing here
/// reads (auth, usage limits, advisories) are skipped.
public struct ServerProvider: Decodable, Hashable, Sendable {
    /// Health timestamps change without changing the composer or model picker.
    public func hasSamePresentation(as other: Self) -> Bool {
        var lhs = self, rhs = other
        lhs.checkedAt = nil; rhs.checkedAt = nil
        if let snapshots = lhs.workspaceSnapshots {
            lhs.workspaceSnapshots = snapshots.map { var value = $0; value.checkedAt = ""; return value }
        }
        if let snapshots = rhs.workspaceSnapshots {
            rhs.workspaceSnapshots = snapshots.map { var value = $0; value.checkedAt = ""; return value }
        }
        return lhs == rhs
    }

    public var instanceId: ProviderInstanceId
    /// Driver kind slug (`claudeAgent`, `codex`, ...). Picks the icon; never a routing key.
    public var driver: String
    public var displayName: String?
    public var accentColor: String?
    public var badgeLabel: String?
    public var continuationGroupKey: String?
    public var showInteractionModeToggle: Bool?
    public var reportsContextWindow: Bool?
    public var supportsConversationRollback: Bool?
    /// Absent or empty means every mode. Unknown values are dropped, like `ForwardCompatibleArray`.
    public var supportedRuntimeModes: [RuntimeMode]?
    public var requiresNewThreadForModelChange: Bool?
    public var enabled: Bool
    public var installed: Bool
    public var status: ServerProviderStatus
    public var message: String?
    /// `available` or `unavailable`; absent means available.
    public var availability: String?
    /// Why the agent cannot run (contracts server.ts:99, Nightly 4928); the Welcome page shows it.
    public var unavailableReason: String?
    public var models: [ServerProviderModel]
    /// `subProviders` (4928, contracts server.ts): the backends `models` run on, in order, matched by
    /// `ServerProviderModel.subProvider`. Pickers group models under them.
    public var subProviders: [SubProvider]?
    /// `updateRequiredModels` (contracts server.ts:103-108, 285): models the CLI needs a newer version for, kept apart
    /// from `models` so the picker only names them in its notice.
    public var updateRequiredModels: [UpdateRequiredModel]?
    /// Set for the one failed check that follows a ready one: pickers keep offering `models` (5258 server.ts:282-283,
    /// T3 commit 1a42ba1b5f).
    public var modelsRetained: Bool?
    public var slashCommands: [ServerProviderSlashCommand] = []
    public var skills: [ServerProviderSkill] = []
    public var workspaceSnapshots: [ServerProviderWorkspaceSnapshot]?
    /// Settings > Providers: the CLI version, `auth` (`{status, type?, label?, email?}`) and the last probe.
    public var version: String?
    public var auth: JSONValue?
    public var checkedAt: String?
    /// `usageLimits`: the subscription windows the account reports (Usage > Limits, `/usage-limits`).
    public var usageLimits: ProviderUsageLimits?
    /// `updateState` (`ServerProviderUpdateState`, contracts server.ts:231-237): a one-click update's progress.
    public var updateState: UpdateState?
    /// `versionAdvisory.latestVersion`, the version an update installs.
    public var latestVersion: String?
    /// The whole `versionAdvisory` (`{status, latestVersion, updateCommand, canUpdate, canInstallVersion?, message}`): Settings > Providers.
    public var versionAdvisory: JSONValue?
    /// `compatibilityAdvisory` (`{status: supported|unsupported|broken, message?}`) and `setup`
    /// (`{canAuthenticate?, canInstall?}`): the composer's provider status banner reads them.
    public var compatibilityAdvisory: JSONValue?
    public var setup: JSONValue?
    public var nativeSessions: JSONValue?
    public var configurableProviders: Bool?
    /// Its text generation can read a checkout, which review guides need; older servers omit it
    /// (`isProviderCheckoutInvestigationCapable`, contracts/server.ts at 6347, #55470).
    public var investigatesCheckout: Bool?
    /// `runtimePaths` (`{homePath, shadowHomePath}`, contracts server.ts:278-283): a managed Codex instance's homes.
    public var runtimePaths: JSONValue?
    /// `mcpStartupFailures` (6316 contracts server.ts:272-285): MCP servers that failed to start in this provider.
    public var mcpStartupFailures: [McpStartupFailure] = []

    /// `ServerProviderSubProvider`: a backend such as one of fx's; `unavailableReason` says why none of its models run.
    public struct SubProvider: Decodable, Hashable, Sendable {
        public var name: String
        public var unavailableReason: String?
        public init(name: String, unavailableReason: String? = nil) { self.name = name; self.unavailableReason = unavailableReason }
    }

    public struct UpdateRequiredModel: Decodable, Hashable, Sendable {
        public var slug: String, name: String, minVersion: String
        public init(slug: String, name: String, minVersion: String) { self.slug = slug; self.name = name; self.minVersion = minVersion }
    }

    public struct UpdateState: Hashable, Sendable {
        /// `queued`, `running`, `succeeded`, `failed` or `unchanged`.
        public var status: String
        public var startedAt: String?
        public var finishedAt: String?
        public var message: String?
        public init(status: String, finishedAt: String? = nil, message: String? = nil, startedAt: String? = nil) {
            self.status = status; self.startedAt = startedAt; self.finishedAt = finishedAt; self.message = message
        }
    }

    public init(instanceId: ProviderInstanceId, driver: String, displayName: String? = nil, enabled: Bool = true,
                installed: Bool = true, status: ServerProviderStatus = .ready, models: [ServerProviderModel] = []) {
        self.instanceId = instanceId; self.driver = driver; self.displayName = displayName; self.enabled = enabled
        self.installed = installed; self.status = status; self.models = models
    }

    private enum CodingKeys: String, CodingKey {
        case instanceId, driver, displayName, accentColor, badgeLabel, continuation, showInteractionModeToggle
        case supportsConversationRollback, reportsContextWindow, supportedRuntimeModes, requiresNewThreadForModelChange, enabled, installed
        case status, message, availability, unavailableReason, models, subProviders, updateRequiredModels, modelsRetained, slashCommands, skills, workspaceSnapshots, version, auth, checkedAt, usageLimits
        case updateState, versionAdvisory, compatibilityAdvisory, setup, nativeSessions, configurableProviders, runtimePaths
        case mcpStartupFailures, investigatesCheckout
    }
    private enum ContinuationKeys: String, CodingKey { case groupKey }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instanceId = try c.decode(ProviderInstanceId.self, forKey: .instanceId)
        driver = try c.decode(String.self, forKey: .driver)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        accentColor = try c.decodeIfPresent(String.self, forKey: .accentColor)
        badgeLabel = try c.decodeIfPresent(String.self, forKey: .badgeLabel)
        if c.contains(.continuation), (try? c.decodeNil(forKey: .continuation)) == false {
            continuationGroupKey = try c.nestedContainer(keyedBy: ContinuationKeys.self, forKey: .continuation)
                .decodeIfPresent(String.self, forKey: .groupKey)
        }
        showInteractionModeToggle = try c.decodeIfPresent(Bool.self, forKey: .showInteractionModeToggle)
        reportsContextWindow = try c.decodeIfPresent(Bool.self, forKey: .reportsContextWindow)
        supportsConversationRollback = try c.decodeIfPresent(Bool.self, forKey: .supportsConversationRollback)
        supportedRuntimeModes = try c.decodeIfPresent([RuntimeMode].self, forKey: .supportedRuntimeModes)?
            .filter { RuntimeMode.all.contains($0) }
        requiresNewThreadForModelChange = try c.decodeIfPresent(Bool.self, forKey: .requiresNewThreadForModelChange)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        status = try c.decode(ServerProviderStatus.self, forKey: .status)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        availability = try c.decodeIfPresent(String.self, forKey: .availability)
        unavailableReason = try? c.decodeIfPresent(String.self, forKey: .unavailableReason)
        models = try c.decodeIfPresent([ServerProviderModel].self, forKey: .models) ?? []
        subProviders = try? c.decodeIfPresent([SubProvider].self, forKey: .subProviders)
        updateRequiredModels = try? c.decodeIfPresent([UpdateRequiredModel].self, forKey: .updateRequiredModels)
        modelsRetained = try? c.decodeIfPresent(Bool.self, forKey: .modelsRetained)
        // Lenient: a malformed entry drops the list, never the provider.
        slashCommands = (try? c.decodeIfPresent([ServerProviderSlashCommand].self, forKey: .slashCommands)) ?? []
        skills = (try? c.decodeIfPresent([ServerProviderSkill].self, forKey: .skills)) ?? []
        workspaceSnapshots = try? c.decodeIfPresent([ServerProviderWorkspaceSnapshot].self, forKey: .workspaceSnapshots)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        auth = try? c.decodeIfPresent(JSONValue.self, forKey: .auth)
        checkedAt = try? c.decodeIfPresent(String.self, forKey: .checkedAt)
        usageLimits = ProviderUsageLimits(json: (try? c.decodeIfPresent(JSONValue.self, forKey: .usageLimits)) ?? nil)
        if let update = (try? c.decodeIfPresent(JSONValue.self, forKey: .updateState)) ?? nil, let status = update["status"]?.stringValue {
            updateState = UpdateState(status: status, finishedAt: update["finishedAt"]?.stringValue, message: update["message"]?.stringValue, startedAt: update["startedAt"]?.stringValue)
        }
        versionAdvisory = (try? c.decodeIfPresent(JSONValue.self, forKey: .versionAdvisory)) ?? nil
        latestVersion = versionAdvisory?["latestVersion"]?.stringValue
        compatibilityAdvisory = (try? c.decodeIfPresent(JSONValue.self, forKey: .compatibilityAdvisory)) ?? nil
        nativeSessions = try? c.decodeIfPresent(JSONValue.self, forKey: .nativeSessions)
        configurableProviders = try? c.decodeIfPresent(Bool.self, forKey: .configurableProviders)
        investigatesCheckout = try? c.decodeIfPresent(Bool.self, forKey: .investigatesCheckout)
        setup = (try? c.decodeIfPresent(JSONValue.self, forKey: .setup)) ?? nil
        runtimePaths = (try? c.decodeIfPresent(JSONValue.self, forKey: .runtimePaths)) ?? nil
        mcpStartupFailures = ((try? c.decodeIfPresent(JSONValue.self, forKey: .mcpStartupFailures)) ?? nil)?.arrayValue?
            .compactMap(McpStartupFailure.init) ?? []
    }

    /// `resolveProviderSkillsForCwd`: the workspace snapshot's skills, else the provider's.
    public func skills(cwd: String?) -> [ServerProviderSkill] { workspaceSnapshot(cwd)?.skills ?? skills }
    /// `resolveProviderSlashCommandsForCwd`.
    public func slashCommands(cwd: String?) -> [ServerProviderSlashCommand] { workspaceSnapshot(cwd)?.slashCommands ?? slashCommands }
    /// `resolveProvidersForCwd` (providerSkills.ts:136-154 at 4928, #24585): the provider with the cwd's own models.
    public func resolved(cwd: String?) -> ServerProvider {
        guard let models = workspaceSnapshot(cwd)?.models, models != self.models else { return self }
        var copy = self
        copy.models = models
        return copy
    }
    public func workspaceSnapshot(_ cwd: String?) -> ServerProviderWorkspaceSnapshot? {
        guard let cwd else { return nil }
        return workspaceSnapshots?.first { $0.cwd == cwd }
    }
}

/// The `ServerSettings` fields that seed a new thread's selection (contracts settings.ts:1116-1171).
public struct ServerThreadDefaults: Decodable, Hashable, Sendable {
    public var defaultModelSelection: ModelSelection?
    public var defaultRuntimeMode: RuntimeMode
    /// `fallbackModelSelection` (settings.ts at 4928, #26164): what a new thread starts on when the default's provider
    /// is out of usage. Absent before 4928.
    public var fallbackModelSelection: ModelSelection?
    /// `environmentIcon`: the machine kind the user picked for this environment, or nil for the detected one.
    public var environmentIcon: String?
    /// The whole settings object as sent, for the Settings pages (`ServerSettingsValues`).
    public var raw: JSONValue = .null

    public init(defaultModelSelection: ModelSelection? = nil, defaultRuntimeMode: RuntimeMode = .fullAccess, environmentIcon: String? = nil,
                raw: JSONValue = .null) {
        self.defaultModelSelection = defaultModelSelection
        self.defaultRuntimeMode = defaultRuntimeMode
        self.environmentIcon = environmentIcon
        self.raw = raw
    }

    private enum CodingKeys: String, CodingKey { case defaultModelSelection, defaultRuntimeMode, environmentIcon, fallbackModelSelection }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultModelSelection = try c.decodeIfPresent(ModelSelection.self, forKey: .defaultModelSelection)
        defaultRuntimeMode = try c.decodeIfPresent(RuntimeMode.self, forKey: .defaultRuntimeMode) ?? .fullAccess
        fallbackModelSelection = try? c.decodeIfPresent(ModelSelection.self, forKey: .fallbackModelSelection)
        // `ForwardCompatibleNullable`: an unknown kind reads as no override.
        let icon = try? c.decodeIfPresent(String.self, forKey: .environmentIcon)
        environmentIcon = icon.flatMap { ["server", "cloud", "linux", "desktop", "laptop", "mac-mini", "mac-studio"].contains($0) ? $0 : nil }
        raw = (try? JSONValue(from: decoder)) ?? .null
    }
}

/// `ServerConfig` reduced to providers and the thread defaults. The full reply is about 80 KB.
public struct ServerProviderConfig: Decodable, Hashable, Sendable {
    public var providers: [ServerProvider]
    public var settings: ServerThreadDefaults
    /// `keybindings`: the server's resolved rules (its defaults merged with the user's keybindings.json).
    public var keybindings: [ResolvedKeybindingRule]
    /// `environment.capabilities` booleans (threadAutoSettlement, threadRestartContinuation, ...).
    public var capabilities: Set<String> = []
    /// `environment.capabilities.fileAttachments` for this socket: a 6347 server offers 2 GiB here to a socket from its
    /// own machine or over Tailscale, and sets `tailscalePeer` when the peer has a Tailscale address (ws.ts at 6347).
    public var fileUploadBytes: Int?
    public var tailscalePeer = false
    /// `keybindingsConfigPath`: the server's keybindings.json.
    public var keybindingsConfigPath: String?
    /// `usageLimitSources`: never in a snapshot; `usageLimitSourcesUpdated` fills it and it survives snapshots.
    public var usageLimitSources: [UsageLimitSourceSnapshot] = []
    public var environmentThemes: [JSONValue] = []
    /// Stream-only like `usageLimitSources`: the last `hostPressureUpdated` (6316 server.ts:1183, 1385-1389).
    public var hostPressure: HostPressure?
    /// `environment.platform.os` (`darwin`, `linux`, `win32`).
    public var platformOS: String?
    /// `ServerConfig.cwd`: where the server runs; the Welcome page's install terminal starts there.
    public var cwd: String?
    /// `ServerConfig.homeDirectory` (6360 contracts server.ts:1112, #56165): the server user's home, which `~/` file
    /// links name. Older servers omit it.
    public var homeDirectory: String?
    /// `environment.capabilities.windowsDrivePaths`: false when the host can't open `C:\x`, nil when it doesn't say.
    public var windowsDrivePaths: Bool?
    /// `environment.label`: the descriptor's name for the host.
    public var environmentLabel: String?
    /// `availableEditors`: the editor ids the server found on its machine (`EditorId`, e.g. `file-manager`).
    public var availableEditors: [String] = []
    public var logsDirectoryPath: String?
    /// `observability` (`ServerObservability`, server.ts:340-357): the running server's log folder and OTLP exports.
    public var observability: JSONValue?
    public var keybindingIssues: [JSONValue] = []
    public var remoteOpenTargets: [JSONValue] = []
    /// `shellRevealInFileManager`: `shell.openInEditor` honors `reveal: true`.
    public var revealsInFileManager = false
    /// `shellRevealInFileManagerKind`: `finder`, `file-explorer` or `files`, the server's wording for its file manager.
    public var revealKind: String?
    /// `scratchWorkspaceRoot`: the folder threads without a project live in, nil when the server offers none.
    public var scratchWorkspaceRoot: String?
    /// `newProjectsRoot`: where "New project" creates name-only projects, nil when the server offers none.
    public var newProjectsRoot: String?
    /// `lastEventLoopStall` (server.ts:593-600, 637): the host's latest freeze, sent for a few minutes after it.
    public var lastEventLoopStall: ServerEventLoopStall?
    /// `directEndpoints[].httpBaseUrl` (server.ts:618-619): LAN and tailnet addresses the host reports. Empty while it
    /// listens on loopback only (DirectEndpoints.ts:52-59). Hints: check each answers as this environment.
    public var directEndpoints: [String] = []
    /// The `directEndpoints` of kind `tailnet`: this machine's Tailscale interface (contracts server.ts:1085-1086).
    public var tailnetEndpoints: Set<String> = []
    /// `serverTime` (4928 contracts server.ts, #36420): the host's clock when it built the config, so live timers count
    /// against host timestamps despite clock skew. Only a subscription's first snapshot is fresh. Absent before 4928.
    public var serverTime: T3Timestamp?
    /// `managedPolicy` (contracts server.ts:729, managedPolicy.ts:140-147 at 5258): the administrator's policy summary.
    public var managedPolicy: JSONValue?

    /// `managedCapabilityDenial` (managedPolicy.ts:223-236 at 5258): "{organization}'s policy does not allow {label}." when
    /// the policy's limits switch `capability` off, else nil.
    public func managedCapabilityDenial(_ capability: String, label: String) -> String? {
        guard let policy = managedPolicy, let organization = policy["organization"]?.stringValue,
              policy["limits"]?[capability]?.boolValue == false else { return nil }
        return "\(organization)'s policy does not allow \(label)."
    }

    /// "Managed by {organization}." when the policy locks `path`, sits inside a locked setting or holds one
    /// (`isManagedSettingPath`, 6316 contracts managedPolicy.ts:163-172), else nil.
    public func managedLock(_ path: String) -> String? {
        guard let policy = managedPolicy, let organization = policy["organization"]?.stringValue else { return nil }
        let locked = (policy["lockedSettings"]?.arrayValue ?? []).compactMap(\.stringValue)
        guard locked.contains(where: { $0 == path || $0.hasPrefix(path + ".") || path.hasPrefix($0 + ".") }) else { return nil }
        return "Managed by \(organization)."
    }

    public init(providers: [ServerProvider], settings: ServerThreadDefaults = ServerThreadDefaults(), keybindings: [ResolvedKeybindingRule] = [],
                capabilities: Set<String> = [], keybindingsConfigPath: String? = nil) {
        self.providers = providers
        self.settings = settings
        self.keybindings = keybindings
        self.capabilities = capabilities
        self.keybindingsConfigPath = keybindingsConfigPath
    }

    private enum CodingKeys: String, CodingKey {
        case providers, settings, keybindings, environment, keybindingsConfigPath, availableEditors, remoteOpenTargets, shellRevealInFileManager,
             shellRevealInFileManagerKind,
             scratchWorkspaceRoot, newProjectsRoot, lastEventLoopStall, threadFind, threadFindProgressive, threadLinkMetadata, observability, issues,
             directEndpoints, serverTime, cwd, managedPolicy, homeDirectory, featureFlags, secretProviderSettings, secretReferences
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decodeIfPresent([ServerProvider].self, forKey: .providers) ?? []
        settings = try c.decodeIfPresent(ServerThreadDefaults.self, forKey: .settings) ?? ServerThreadDefaults()
        keybindings = Keymap.decodeRules(try c.decodeIfPresent(JSONValue.self, forKey: .keybindings))
        let environment = try? c.decodeIfPresent(JSONValue.self, forKey: .environment)
        platformOS = environment?["platform"]?["os"]?.stringValue
        cwd = try? c.decodeIfPresent(String.self, forKey: .cwd)
        homeDirectory = (try? c.decodeIfPresent(String.self, forKey: .homeDirectory)).flatMap { $0.isEmpty ? nil : $0 }
        windowsDrivePaths = environment?["capabilities"]?["windowsDrivePaths"]?.boolValue
        environmentLabel = environment?["label"]?.stringValue
        serverTime = try? c.decodeIfPresent(T3Timestamp.self, forKey: .serverTime)
        managedPolicy = try? c.decodeIfPresent(JSONValue.self, forKey: .managedPolicy)
        capabilities = Set((environment?["capabilities"]?.objectValue ?? [:]).compactMap { $0.value.boolValue == true ? $0.key : nil })
        let fileAttachments = environment?["capabilities"]?["fileAttachments"]
        fileUploadBytes = fileAttachments?["maxUploadBytes"]?.intValue
        tailscalePeer = fileAttachments?["tailscalePeer"]?.boolValue == true
        // These flags live at ServerConfig's top level (server.ts:687-688).
        if try c.decodeIfPresent(Bool.self, forKey: .threadFind) == true { capabilities.insert("threadFind") }
        if try c.decodeIfPresent(Bool.self, forKey: .threadFindProgressive) == true { capabilities.insert("threadFindProgressive") }
        // `threadLinkMetadata` (4928 server.ts:725): `orchestration.getThreadLinkMetadata` answers unloaded thread chips.
        if (try? c.decodeIfPresent(Bool.self, forKey: .threadLinkMetadata)) == true { capabilities.insert(ThreadLinkMetadata.configFlag) }
        // 6360 server.ts:1155-1160: `featureFlags` (`hasFeatureFlag`) as `featureFlags.<name>`, and the secret settings flags.
        for (flag, on) in (try? c.decodeIfPresent(JSONValue.self, forKey: .featureFlags))?.objectValue ?? [:] where on.boolValue == true {
            capabilities.insert("featureFlags.\(flag)")
        }
        if (try? c.decodeIfPresent(Bool.self, forKey: .secretProviderSettings)) == true { capabilities.insert("secretProviderSettings") }
        if (try? c.decodeIfPresent(Bool.self, forKey: .secretReferences)) == true { capabilities.insert("secretReferences") }
        keybindingsConfigPath = try? c.decodeIfPresent(String.self, forKey: .keybindingsConfigPath)
        keybindingIssues = (try? c.decodeIfPresent([JSONValue].self, forKey: .issues)) ?? []
        observability = try? c.decodeIfPresent(JSONValue.self, forKey: .observability)
        logsDirectoryPath = observability?["logsDirectoryPath"]?.stringValue
        availableEditors = (try? c.decodeIfPresent([String].self, forKey: .availableEditors)) ?? []
        remoteOpenTargets = (try? c.decodeIfPresent([JSONValue].self, forKey: .remoteOpenTargets)) ?? []
        revealsInFileManager = (try? c.decodeIfPresent(Bool.self, forKey: .shellRevealInFileManager)) ?? false
        revealKind = try? c.decodeIfPresent(String.self, forKey: .shellRevealInFileManagerKind)
        scratchWorkspaceRoot = try? c.decodeIfPresent(String.self, forKey: .scratchWorkspaceRoot)
        newProjectsRoot = try? c.decodeIfPresent(String.self, forKey: .newProjectsRoot)
        lastEventLoopStall = try? c.decodeIfPresent(ServerEventLoopStall.self, forKey: .lastEventLoopStall)
        let endpoints = (try? c.decodeIfPresent([JSONValue].self, forKey: .directEndpoints)) ?? []
        directEndpoints = endpoints.compactMap { $0["httpBaseUrl"]?.stringValue }
        tailnetEndpoints = Set(endpoints.compactMap { $0["kind"]?.stringValue == "tailnet" ? $0["httpBaseUrl"]?.stringValue : nil })
    }
}

/// `ServerEventLoopStall` (server.ts:593-600): a stretch where the server's event loop could not run.
public struct ServerEventLoopStall: Decodable, Hashable, Sendable {
    public var detectedAt: String
    public var durationMs: Int
    /// One-minute load average. Absent on Windows.
    public var loadAverage: Double?
    public var cpuCount: Int

    public init(detectedAt: String, durationMs: Int, loadAverage: Double? = nil, cpuCount: Int) {
        self.detectedAt = detectedAt
        self.durationMs = durationMs
        self.loadAverage = loadAverage
        self.cpuCount = cpuCount
    }

    /// `hostFreezeNotice` (client-runtime/src/connection/hostFreeze.ts:12-25): the warning toast's title and description.
    public func notice(hostLabel: String) -> (title: String, description: String) {
        let seconds = Int((Double(durationMs) / 1000).rounded())
        let description = if let loadAverage, loadAverage > Double(cpuCount) {
            "Its CPU is overloaded (load \(Int(loadAverage.rounded())) on \(cpuCount) \(cpuCount == 1 ? "core" : "cores"))."
        } else {
            "T3 Code on \(hostLabel) was too busy to answer."
        }
        return ("\(hostLabel) froze for \(seconds)s", description)
    }
}

/// One `subscribeServerConfig` event (server.ts:784-853), the kinds the pickers follow. A snapshot
/// replaces the config; `providerStatuses` replaces the providers; `settingsUpdated` the defaults.
public enum ServerConfigEvent: Decodable, Sendable {
    case snapshot(ServerProviderConfig)
    case providerStatuses([ServerProvider])
    case settingsUpdated(ServerThreadDefaults)
    /// `keybindingsUpdated` (server.ts:791-796): the whole resolved list after keybindings.json changed.
    case keybindingsUpdated([ResolvedKeybindingRule])
    case keybindingsInvalid([ResolvedKeybindingRule], String)
    /// `usageLimitSourcesUpdated` (server.ts:830-843), sent to subscribers that pass `usageLimitSources: true`.
    case usageLimitSourcesUpdated([UsageLimitSourceSnapshot])
    case environmentThemesUpdated([JSONValue])
    /// `hostPressureUpdated` (6316 server.ts:1385-1389), sent to subscribers that pass `hostPressure: true`.
    case hostPressureUpdated(HostPressure)
    case other(String)

    private enum CodingKeys: String, CodingKey { case type, config, providers, settings, payload, keybindings, sources, issues, themes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "snapshot": self = .snapshot(try c.decode(ServerProviderConfig.self, forKey: .config))
        // Updates carry their fields in `payload` (apps/server/src/ws.ts:2955-3035).
        case "providerStatuses":
            let payload = try c.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
            self = .providerStatuses(try payload.decode([ServerProvider].self, forKey: .providers))
        case "settingsUpdated":
            let payload = try c.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
            self = .settingsUpdated(try payload.decode(ServerThreadDefaults.self, forKey: .settings))
        case "keybindingsUpdated":
            let payload = try c.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
            let rules = Keymap.decodeRules(try payload.decodeIfPresent(JSONValue.self, forKey: .keybindings))
            let issues = try payload.decodeIfPresent([JSONValue].self, forKey: .issues) ?? []
            if let issue = issues.first(where: { $0["kind"]?.stringValue?.hasPrefix("keybindings.") == true }) {
                self = .keybindingsInvalid(rules, issue["message"]?.stringValue ?? "Invalid keybindings configuration")
            } else { self = .keybindingsUpdated(rules) }
        case "environmentThemesUpdated":
            let payload = try c.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
            self = .environmentThemesUpdated(try payload.decode([JSONValue].self, forKey: .themes))
        case "usageLimitSourcesUpdated":
            let payload = try c.nestedContainer(keyedBy: CodingKeys.self, forKey: .payload)
            self = .usageLimitSourcesUpdated(UsageLimitSourceSnapshot.list(try payload.decodeIfPresent(JSONValue.self, forKey: .sources)))
        case "hostPressureUpdated": self = .hostPressureUpdated(try c.decode(HostPressure.self, forKey: .payload))
        default: self = .other(type)
        }
    }
}

extension ModelSelection {
    /// Builds the wire selection like `createModelSelection` (packages/shared/src/model.ts:474-485):
    /// the `options` key is omitted when there are none.
    public init(instanceId: ProviderInstanceId, model: String, selections: [ProviderOptionSelection]?) {
        let encoded: JSONValue? = (selections?.isEmpty ?? true) ? nil : .array(selections!.map { s in
            let value: JSONValue = switch s.value { case .string(let v): .string(v); case .bool(let b): .bool(b) }
            return .object(["id": .string(s.id), "value": value])
        })
        self.init(instanceId: instanceId, model: model, options: encoded)
    }

    /// `options` as selections. Accepts the array form and the legacy object form
    /// (`{effort:"max", fastMode:true}`, model.ts:55-80).
    public var optionSelections: [ProviderOptionSelection] {
        func value(_ v: JSONValue) -> ProviderOptionValue? {
            switch v {
            case .string(let s): s.isEmpty ? nil : .string(s)
            case .bool(let b): .bool(b)
            default: nil
            }
        }
        switch options {
        case .array(let items):
            return items.compactMap { item in
                guard let id = item["id"]?.stringValue, let raw = item["value"], let v = value(raw) else { return nil }
                return ProviderOptionSelection(id: id, value: v)
            }
        case .object(let fields):
            return fields.keys.sorted().compactMap { key in value(fields[key]!).map { ProviderOptionSelection(id: key, value: $0) } }
        default:
            return []
        }
    }
}

/// MCP sign-in from a thread (5258 provider.ts:44-86, rpc.ts:526-527, T3 commit 669d8941e2). Both need
/// `providers:manage` (clientRpcPermissions.ts:24-25). A `system_notice` with `mcpSignIn` offers it.
public enum McpSignInRPC {
    public static let start = "provider.mcpSignIn.start"
    public static let complete = "provider.mcpSignIn.complete"
    public static let errorTag = "ProviderMcpSignInError"

    /// `start` answers `{authorizationUrl, signedInAt}`: the page to approve on, or null with the time the server
    /// found it already signed in.
    public static func startInput(threadId: ThreadId, providerThreadId: String, server: String) -> JSONValue {
        .object(["threadId": .string(threadId.rawValue), "providerThreadId": .string(providerThreadId), "server": .string(server)])
    }

    /// `complete` takes the address the browser landed on after approving and answers `{signedInAt}`.
    public static func completeInput(threadId: ThreadId, providerThreadId: String, server: String, callbackUrl: String) -> JSONValue {
        .object(["threadId": .string(threadId.rawValue), "providerThreadId": .string(providerThreadId), "server": .string(server),
                 "callbackUrl": .string(callbackUrl)])
    }
}
