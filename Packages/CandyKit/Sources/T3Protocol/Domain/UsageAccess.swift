import Foundation

/// An enabled agent whose usage files a 6316 server has not been allowed to read yet; nothing was read
/// (6316 contracts/src/usage.ts:161-169, #43948). Servers before 6316 read every agent without asking and send none.
public struct UsageAccessRequest: Equatable, Hashable, Sendable {
    public var instanceId: String
    public var driver: String
    public var provider: String
    /// Folders a grant would let T3 read; empty when finding them would itself read the agent.
    public var paths: [String]

    public init(instanceId: String, driver: String, provider: String, paths: [String] = []) {
        self.instanceId = instanceId; self.driver = driver; self.provider = provider; self.paths = paths
    }

    public init?(json: JSONValue) {
        guard let id = json["instanceId"]?.stringValue, let driver = json["driver"]?.stringValue else { return nil }
        self.init(instanceId: id, driver: driver, provider: json["provider"]?.stringValue ?? driver,
                  paths: (json["paths"]?.arrayValue ?? []).compactMap(\.stringValue))
    }
}

/// Usage access, the per-agent consent a 6316 server needs before it reads usage history and sign-ins
/// (`ProviderInstanceConfig.usageAccess`, 6316 contracts/src/providerInstance.ts:83-95).
public enum UsageAccess {
    /// `usageAccessReadsLabel` / `UsageAccessReads` (6316 apps/web/src/components/usage/UsageAccessReads.tsx:5-22).
    public static func reads(driver: String) -> String {
        switch driver {
        case "claudeAgent": "Reads its session history, and its sign-in to match limits to your account and ask Anthropic for your reset credits."
        case "opencode": "Reads its usage database, and its Go key to ask OpenCode for your Go limits."
        case "antigravity": "Reads its conversation history, and its sign-in to ask Google for your limits."
        case "cursor": "Asks Grok Build for your account's usage, using the API key you gave T3 Code."
        default: "Reads its session history."
        }
    }

    /// `usageAccessReadsLabel` (6316 client-runtime/src/state/usageAccess.ts:74-88): the short note beside the question's switch.
    public static func readsLabel(driver: String) -> String {
        switch driver {
        case "claudeAgent", "grok", "antigravity": "Session history and sign-in"
        case "opencode": "Usage database and Go key"
        case "cursor": "Account usage from Cursor"
        default: "Session history"
        }
    }

    public static let title = "Show agent usage?"
    public static let intro = "T3 Code reads these from each agent, system-wide. Pick which agents to allow."
    public static let saveFailed = "Could not save usage access"

    /// `withProviderUsageAccess` (providerInstance.ts:91-95): the saved instance, or a bare `{driver}`, with the answer.
    public static func instance(_ saved: JSONValue?, driver: String, allowed: Bool) -> JSONValue {
        var object = saved?.objectValue ?? ["driver": .string(driver)]
        object["usageAccess"] = .string(allowed ? "allowed" : "denied")
        return .object(object)
    }

    /// The `server.updateSettings` payload that saves one answer (UsageAccessDialog.tsx:82-100): an empty patch and an
    /// `upsert` of the instance rewritten from its saved settings.
    public static func payload(providerInstances: JSONValue?, instanceId: String, driver: String, allowed: Bool) -> JSONValue {
        .object(["patch": .object([:]), "providerInstanceMutation": .object([
            "operation": .string("upsert"), "instanceId": .string(instanceId),
            "instance": instance(providerInstances?[instanceId], driver: driver, allowed: allowed),
        ])])
    }

    /// `unansweredUsageAccessRequests` (6316 packages/client-runtime/src/state/usageAccess.ts:55-71): a summary lists who
    /// was unanswered when its scan began, so check it against live settings. Nothing is asked without `providers:manage`
    /// or before settings load, and an agent removed or turned off since the scan is dropped.
    public static func unanswered(_ requests: [UsageAccessRequest], canAnswer: Bool, providerInstances: JSONValue?,
                                  enabledInstances: Set<String>?) -> [UsageAccessRequest] {
        guard canAnswer, let enabledInstances else { return [] }
        return requests.filter {
            providerInstances?[$0.instanceId]?["usageAccess"] == nil && enabledInstances.contains($0.instanceId)
        }
    }

    /// The saved answer for one instance: true allowed, false denied, nil unanswered (or a server before 6316).
    public static func answer(providerInstances: JSONValue?, instanceId: String) -> Bool? {
        switch providerInstances?[instanceId]?["usageAccess"]?.stringValue {
        case "allowed": true
        case "denied": false
        default: nil
        }
    }
}
