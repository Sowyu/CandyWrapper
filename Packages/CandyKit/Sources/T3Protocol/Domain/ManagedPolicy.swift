import Foundation

/// `ManagedPolicySummary` (contracts managedPolicy.ts:96-151 at 6360): what a server tells clients about the policy an
/// administrator deployed on its machine. Every screen asks this one type why something is off, with T3's words
/// (client-runtime contractLabels.ts:78-127, contracts managedPolicy.ts:152-260). A server without the field has no
/// policy, and nothing changes.
public struct ManagedPolicy: Hashable, Sendable {
    public var organization: String
    public var supportURL: URL?
    /// Dot paths into `ServerSettings` that users cannot change.
    public var lockedSettings: [String]
    /// `limits.maxRuntimeMode`: the broadest mode any thread may run in.
    public var maxRuntimeMode: RuntimeMode?
    /// `limits.clients`: the kinds of client the server accepts. Nil accepts all.
    public var clients: [String]?
    /// The boolean limits that are `false`: `connect`, `previewTunnel`, `webhookTasks` and the rest.
    public var deniedCapabilities: Set<String>
    /// `limits.providers.allowedDrivers`. Nil allows every driver.
    public var allowedDrivers: [String]?
    /// `limits.providers.lockedInstanceFields`, per driver.
    public var lockedInstanceFields: [String: [String]]
    /// `limits.updates.mode`: "off" stops every update.
    public var updatesMode: String?
    /// `limits.updates.allowNightly`.
    public var allowNightly: Bool?

    /// Reads the summary leniently, as data from a host: a blank organization means no policy, and lists are capped.
    public init?(_ json: JSONValue?) {
        guard let json, let organization = json["organization"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !organization.isEmpty else { return nil }
        func strings(_ value: JSONValue?) -> [String]? { value?.arrayValue.map { Array($0.prefix(256).compactMap(\.stringValue)) } }
        self.organization = String(organization.prefix(200))
        supportURL = json["supportUrl"]?.stringValue.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
            .flatMap { ["https", "http"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        lockedSettings = strings(json["lockedSettings"]) ?? []
        let limits = json["limits"]
        maxRuntimeMode = limits?["maxRuntimeMode"]?.stringValue.map(RuntimeMode.init(rawValue:)).flatMap { RuntimeMode.all.contains($0) ? $0 : nil }
        clients = strings(limits?["clients"])
        deniedCapabilities = Set(Self.capabilityKeys.filter { limits?[$0]?.boolValue == false })
        allowedDrivers = strings(limits?["providers"]?["allowedDrivers"])
        var locked: [String: [String]] = [:]
        if case .object(let fields)? = limits?["providers"]?["lockedInstanceFields"] {
            for (driver, paths) in fields.prefix(64) { locked[driver] = strings(paths) ?? [] }
        }
        lockedInstanceFields = locked
        updatesMode = limits?["updates"]?["mode"]?.stringValue
        allowNightly = limits?["updates"]?["allowNightly"]?.boolValue
    }

    static let capabilityKeys = ["connect", "webhookTasks", "telemetry", "browserCookieImport", "previewTunnel",
                                 "worktreeLayoutCommands", "linkedEnvironments"]

    /// `ManagedCapability` and its words (`CAPABILITY_LABELS`, managedPolicy.ts:215-223).
    public enum Capability: String, CaseIterable, Sendable {
        case remoteClients, connect, webhookTasks, browserCookieImport, previewTunnel, worktreeLayoutCommands, linkedEnvironments
        var label: String {
            switch self {
            case .remoteClients: "connecting from other devices"
            case .connect: "T3 Connect"
            case .webhookTasks: "webhook tasks"
            case .browserCookieImport: "importing browser cookies"
            case .previewTunnel: "opening this machine's local servers on other devices"
            case .worktreeLayoutCommands: "project worktree layout commands"
            case .linkedEnvironments: "linked environments"
            }
        }
    }

    /// `managedCapabilityDenial`: "{organization}'s policy does not allow {capability}." or nil.
    public func denial(_ capability: Capability) -> String? {
        let denied = capability == .remoteClients ? clients.map { !$0.contains("remote") } ?? false
            : deniedCapabilities.contains(capability.rawValue)
        return denied ? "\(organization)'s policy does not allow \(capability.label)." : nil
    }

    /// `managedUpdatesDenial`: "{organization} manages T3 Code updates." when updates are off.
    public var updatesDenial: String? { updatesMode == "off" ? "\(organization) manages T3 Code updates." : nil }

    /// `managedRuntimeModeDenial`: "{organization} limits threads to {ceiling}." when `mode` is above the ceiling.
    public func runtimeModeDenial(_ mode: RuntimeMode) -> String? {
        guard let ceiling = maxRuntimeMode, Self.isAbove(mode, ceiling) else { return nil }
        return "\(organization) limits threads to \(Self.modeLabels[ceiling] ?? ceiling.rawValue)."
    }

    /// `clampManagedRuntimeMode`: `mode` when allowed, else the broadest of `modes` (narrowest first) that is.
    public func clamp(_ mode: RuntimeMode, modes: [RuntimeMode] = RuntimeMode.all) -> RuntimeMode? {
        guard let ceiling = maxRuntimeMode, Self.isAbove(mode, ceiling) else { return mode }
        return modes.last { !Self.isAbove($0, ceiling) }
    }

    /// `isManagedDriverAllowed`.
    public func allowsDriver(_ driver: String) -> Bool { allowedDrivers?.contains(driver) ?? true }

    /// "Managed by {organization}." when `path` is locked, sits inside a locked setting or holds one (`isManagedSettingPath`).
    public func settingLock(_ path: String) -> String? {
        lockedSettings.contains { $0 == path || $0.hasPrefix(path + ".") || path.hasPrefix($0 + ".") } ? "Managed by \(organization)." : nil
    }

    /// "This environment is managed by {organization}." (`ManagedByOrganization`, ManagedPolicy.tsx:50-71).
    public var managedByLine: String { "This environment is managed by \(organization)." }

    /// `isRuntimeModeAbove` (providerPolicy.ts): broader than `ceiling` in `RuntimeMode.all`'s order. An unknown mode is above.
    static func isAbove(_ mode: RuntimeMode, _ ceiling: RuntimeMode) -> Bool {
        guard let c = RuntimeMode.all.firstIndex(of: ceiling) else { return false }
        return (RuntimeMode.all.firstIndex(of: mode) ?? Int.max) > c
    }

    static let modeLabels: [RuntimeMode: String] = [.approvalRequired: "Supervised", .autoAcceptEdits: "Auto-accept edits",
                                                     .auto: "Auto", .fullAccess: "Full access"]
}

public extension Optional where Wrapped == ManagedPolicy {
    /// Nil-safe asks, so a server without a policy reads as allowing everything.
    func denial(_ capability: ManagedPolicy.Capability) -> String? { self?.denial(capability) }
    var updatesDenial: String? { self?.updatesDenial }
    func runtimeModeDenial(_ mode: RuntimeMode) -> String? { self?.runtimeModeDenial(mode) }
    func allowsDriver(_ driver: String) -> Bool { self?.allowsDriver(driver) ?? true }
}
