import Foundation

// Subscription limits: the contract (packages/contracts/src/providerUsageLimits.ts) and the pooling,
// pace and reset maths shared by every client (packages/shared/src/usageLimits.ts).

/// `ServerProviderUsageWindow` (providerUsageLimits.ts:20-27).
public struct UsageLimitWindow: Hashable, Sendable {
    public var id: String
    /// `session`, `weekly`, `monthly` or `other`.
    public var kind: String
    public var label: String
    public var usedPercent: Double
    public var resetsAt: String?
    public var windowDurationMins: Double?

    public init(id: String, kind: String, label: String, usedPercent: Double, resetsAt: String? = nil, windowDurationMins: Double? = nil) {
        self.id = id; self.kind = kind; self.label = label; self.usedPercent = usedPercent
        self.resetsAt = resetsAt; self.windowDurationMins = windowDurationMins
    }

    init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue, let kind = json["kind"]?.stringValue,
              ["session", "weekly", "monthly", "other"].contains(kind), let label = json["label"]?.stringValue,
              let used = json["usedPercent"]?.doubleValue else { return nil }
        self.init(id: id, kind: kind, label: label, usedPercent: used, resetsAt: json["resetsAt"]?.stringValue,
                  windowDurationMins: json["windowDurationMins"]?.doubleValue)
    }

    var resetMs: Int64? { resetsAt.flatMap(T3Timestamp.parseEpochMs) }
}

/// `ServerProviderResetCredits`.
public struct UsageResetCredits: Hashable, Sendable {
    /// `ServerProviderResetCreditOption` (4928 providerUsageLimits.ts): one kind of banked reset, such as
    /// Claude's weekly reset or its Fable-only one, redeemed by its `creditId`.
    public struct Option: Hashable, Sendable {
        public var creditId: String
        public var label: String
        public var description: String
        public var availableCount: Int
        public var expiresAt: String?
        public init(creditId: String, label: String, description: String, availableCount: Int, expiresAt: String? = nil) {
            self.creditId = creditId; self.label = label; self.description = description; self.availableCount = availableCount; self.expiresAt = expiresAt
        }
    }
    public var availableCount: Int
    public var nextExpiresAt: String?
    public var nextCreditId: String?
    /// Present when resets differ in what they refill; absent from 3824 servers.
    public var options: [Option]?
    public init(availableCount: Int, nextExpiresAt: String? = nil, nextCreditId: String? = nil, options: [Option]? = nil) {
        self.availableCount = availableCount; self.nextExpiresAt = nextExpiresAt; self.nextCreditId = nextCreditId; self.options = options
    }
}

/// `ServerProviderUsageLimits` (providerUsageLimits.ts:52-80).
public struct ProviderUsageLimits: Hashable, Sendable {
    public var checkedAt: String
    public var windows: [UsageLimitWindow]
    public var credentialFingerprint: String?
    public var resetCredits: UsageResetCredits?
    public struct ExternalUsage: Hashable, Sendable { public var label: String; public var url: String }
    public var externalUsage: ExternalUsage?
    /// `unsupported` or `probeFailed`.
    public var unavailableReason: String?
    public var unavailableMessage: String?

    public init(checkedAt: String, windows: [UsageLimitWindow], credentialFingerprint: String? = nil, resetCredits: UsageResetCredits? = nil,
                unavailableReason: String? = nil, unavailableMessage: String? = nil) {
        self.checkedAt = checkedAt; self.windows = windows; self.credentialFingerprint = credentialFingerprint
        self.resetCredits = resetCredits; self.unavailableReason = unavailableReason; self.unavailableMessage = unavailableMessage
    }

    public init?(json: JSONValue?) {
        guard let json, case .object = json, let checkedAt = json["checkedAt"]?.stringValue else { return nil }
        self.checkedAt = checkedAt
        windows = (json["windows"]?.arrayValue ?? []).compactMap(UsageLimitWindow.init(json:))
        credentialFingerprint = json["credentialFingerprint"]?.stringValue
        if let r = json["resetCredits"], let count = r["availableCount"]?.intValue {
            // `ForwardCompatibleArray`: an option this client can't read is dropped, not the whole list.
            let options = r["options"]?.arrayValue.map { $0.compactMap { o -> UsageResetCredits.Option? in
                guard let id = o["creditId"]?.stringValue, let label = o["label"]?.stringValue,
                      let text = o["description"]?.stringValue, let n = o["availableCount"]?.intValue else { return nil }
                return UsageResetCredits.Option(creditId: id, label: label, description: text, availableCount: n, expiresAt: o["expiresAt"]?.stringValue)
            } }
            resetCredits = UsageResetCredits(availableCount: count, nextExpiresAt: r["nextExpiresAt"]?.stringValue,
                                             nextCreditId: r["nextCreditId"]?.stringValue, options: options)
        }
        if let e = json["externalUsage"], let label = e["label"]?.stringValue, let url = e["url"]?.stringValue { externalUsage = ExternalUsage(label: label, url: url) }
        unavailableReason = json["unavailable"]?["reason"]?.stringValue
        unavailableMessage = json["unavailable"]?["message"]?.stringValue
        needsUsageAccess = json["needsUsageAccess"]?.boolValue == true
    }

    /// Limits need the server to read the agent's sign-in, and nobody allowed usage access yet
    /// (6316 contracts/src/providerUsageLimits.ts:60-61, #43948).
    public var needsUsageAccess = false

    var checkedMs: Int64 { T3Timestamp.parseEpochMs(checkedAt) ?? 0 }
}

/// `UsageLimitSourceAccount` (providerUsageLimits.ts:97-106).
public struct UsageLimitSourceAccount: Hashable, Sendable {
    public var id: String
    public var driver: String
    public var email: String?
    public var plan: String?
    /// The workspace whose quota this is, from 2994 on (0be20c86c, providerUsageLimits.ts:96).
    public var workspaceId: String?
    /// The models the hub routes to this account; nil when the hub's list was unreadable (5258 providerUsageLimits.ts:81-82).
    public var models: [String]?
    public var usageLimits: ProviderUsageLimits
    public init(id: String, driver: String, email: String? = nil, plan: String? = nil, workspaceId: String? = nil, models: [String]? = nil,
                usageLimits: ProviderUsageLimits) {
        self.id = id; self.driver = driver; self.email = email; self.plan = plan; self.workspaceId = workspaceId; self.models = models
        self.usageLimits = usageLimits
    }
}

/// `HttpQuotaAccount` (5258 providerUsageLimits.ts:87-100): a user-hosted quota endpoint's account, tied to one
/// provider instance when it names one.
public struct HttpQuotaAccount: Hashable, Sendable {
    public var id: String
    public var label: String
    public var providerInstanceId: String?
    public var windows: [UsageLimitWindow]
    public init(id: String, label: String, providerInstanceId: String? = nil, windows: [UsageLimitWindow]) {
        self.id = id; self.label = label; self.providerInstanceId = providerInstanceId; self.windows = windows
    }
}

/// `UsageLimitSourceSnapshot` (providerUsageLimits.ts:113-120): one configured hub.
public struct UsageLimitSourceSnapshot: Hashable, Sendable {
    public var id: String
    public var label: String
    public var checkedAt: String
    public var accounts: [UsageLimitSourceAccount]
    public var error: String?
    /// `cliproxy` or `http` (5258 providerUsageLimits.ts:107-119).
    public var kind: String
    /// The hub's origin, which also serves the agents sent through it.
    public var origin: String?
    /// The hub's canonical endpoint, which identifies it across environments (6360 usageLimits.ts:358-369).
    public var endpoint: String?
    /// An `http` source's accounts.
    public var quotaAccounts: [HttpQuotaAccount]
    public init(id: String, label: String, checkedAt: String = "", accounts: [UsageLimitSourceAccount], error: String? = nil,
                kind: String = "cliproxy", origin: String? = nil, quotaAccounts: [HttpQuotaAccount] = []) {
        self.id = id; self.label = label; self.checkedAt = checkedAt; self.accounts = accounts; self.error = error
        self.kind = kind; self.origin = origin; self.quotaAccounts = quotaAccounts
    }

    public static func list(_ json: JSONValue?) -> [UsageLimitSourceSnapshot] {
        (json?.arrayValue ?? []).compactMap { s in
            let kind = s["kind"]?.stringValue
            guard let id = s["id"]?.stringValue, kind == "cliproxy" || kind == "http", let label = s["label"]?.stringValue else { return nil }
            let accounts = (s["accounts"]?.arrayValue ?? []).compactMap { a -> UsageLimitSourceAccount? in
                guard let id = a["id"]?.stringValue, let driver = a["driver"]?.stringValue,
                      let limits = ProviderUsageLimits(json: a["usageLimits"]) else { return nil }
                return UsageLimitSourceAccount(id: id, driver: driver, email: a["email"]?.stringValue, plan: a["plan"]?.stringValue,
                                               workspaceId: a["workspaceId"]?.stringValue,
                                               models: a["models"]?.arrayValue?.compactMap(\.stringValue), usageLimits: limits)
            }
            let quotas = (s["quotaAccounts"]?.arrayValue ?? []).compactMap { a -> HttpQuotaAccount? in
                guard let id = a["id"]?.stringValue, let label = a["label"]?.stringValue else { return nil }
                let windows = (a["windows"]?.arrayValue ?? []).compactMap(UsageLimitWindow.init(json:))
                return HttpQuotaAccount(id: id, label: label, providerInstanceId: a["providerInstanceId"]?.stringValue, windows: windows)
            }
            var snapshot = UsageLimitSourceSnapshot(id: id, label: label, checkedAt: s["checkedAt"]?.stringValue ?? "", accounts: accounts,
                                            error: s["error"]?.stringValue, kind: kind!, origin: s["origin"]?.stringValue, quotaAccounts: quotas)
            snapshot.endpoint = s["endpoint"]?.stringValue
            return snapshot
        }
    }
}

/// `ProviderConsumeResetCreditInput`: a native instance, or a hub's account and credit.
public enum UsageResetCreditTarget: Equatable, Sendable {
    case instance(String)
    /// A native instance's chosen credit (4928 `creditId`, #34106).
    case instanceCredit(String, creditId: String)
    case hub(sourceId: String, accountId: String, creditId: String)

    public var payload: JSONValue {
        switch self {
        case .instance(let id): .object(["instanceId": .string(id)])
        case .instanceCredit(let id, let c): .object(["instanceId": .string(id), "creditId": .string(c)])
        case .hub(let s, let a, let c): .object(["sourceId": .string(s), "accountId": .string(a), "creditId": .string(c)])
        }
    }
    var isHub: Bool { if case .hub = self { true } else { false } }
}

/// What the limits views read from one environment: its label, providers and hubs.
public struct UsageLimitsEnvironment: Sendable {
    public var environmentId: String
    public var label: String
    public var providers: [ServerProvider]
    public var sources: [UsageLimitSourceSnapshot]
    public init(environmentId: String, label: String, providers: [ServerProvider], sources: [UsageLimitSourceSnapshot]) {
        self.environmentId = environmentId; self.label = label; self.providers = providers; self.sources = sources
    }
}

/// One subscription account (`LimitAccount`, usageLimits.ts:126-150).
public struct UsageLimitAccount: Equatable, Sendable {
    public var key: String
    public var driver: String
    public var displayName: String?
    public var email: String?
    public var plan: String?
    public var accentColor: String?
    public var environments: [(environmentId: String, label: String)]
    public var sourceLabel: String?
    public var redeem: (environmentId: String, target: UsageResetCreditTarget)?
    public var limits: ProviderUsageLimits

    public static func == (l: Self, r: Self) -> Bool {
        l.key == r.key && l.driver == r.driver && l.displayName == r.displayName && l.email == r.email && l.plan == r.plan
            && l.environments.map(\.environmentId) == r.environments.map(\.environmentId) && l.sourceLabel == r.sourceLabel
            && l.redeem?.environmentId == r.redeem?.environmentId && l.redeem?.target == r.redeem?.target && l.limits == r.limits
    }
}

public enum UsageLimitPace: String, Sendable { case ahead, on, under }

/// One window pooled across accounts (`LimitPoolWindow`, usageLimits.ts:337-357).
public struct UsageLimitPoolWindow: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public var account: UsageLimitAccount
        public var window: UsageLimitWindow?
        /// `LimitPoolMember.refillPercent`: how much of the account's share its next reset hands back.
        public var refillPercent: Double = 0
    }
    public struct Reset: Equatable, Sendable {
        public var account: UsageLimitAccount
        public var window: UsageLimitWindow
        public var at: Int64
        public var restoresPercent: Int
    }
    public var id: String
    public var kind: String
    public var label: String
    public var columns: [Column]
    public var remainingPercent: Int
    public var usedPercent: Int
    public var pace: UsageLimitPace?
    /// `paceRemainingPercent` (#44160): the share of the window still to run, for the even-pace tick.
    public var paceRemainingPercent: Int? = nil
    public var resets: [Reset]
}

public struct UsageLimitPool: Equatable, Sendable {
    public var driver: String
    public var accounts: [UsageLimitAccount]
    public var windows: [UsageLimitPoolWindow]
}

/// `UsageLimitsReport` (providerUsageLimits.ts:152-176): the `/usage-limits` panel's snapshot.
public struct UsageLimitsReport: Equatable, Sendable {
    public struct Account: Equatable, Sendable {
        public var id: String
        public var driver: String
        public var label: String
        public var plan: String?
        public var email: String?
        public var sourceLabel: String?
        public var instanceId: String?
        public var resetCreditTarget: UsageResetCreditTarget?
        public var displayName: String?
        public var accentColor: String?
        public var limits: ProviderUsageLimits
    }
    public var createdAt: String
    public var accounts: [Account]
    public var notices: [String]
}

public enum UsageLimitsLogic {
    public static let chatGptUsageURL = "https://chatgpt.com/#settings/Usage"
    /// `CHATGPT_USAGE_LIMIT_CODE` and `CHATGPT_WORKSPACE_USAGE_LIMIT_CODE` (packages/shared/src/usageLimits.ts:20-24): a
    /// thread's `lastErrorCode` when ChatGPT plan use in other apps hit its limit, or a Business admin's cap on it.
    public static let chatGptUsageLimitCode = "subscription_sharing_usage_limit_exceeded"
    public static let chatGptWorkspaceUsageLimitCode = "subscription_sharing_workplace_individual_usage_limit_exceeded"
    /// `CHATGPT_WORKSPACE_ADMIN_REQUEST` (usageLimits.ts:25-27): OpenAI's partner guidelines fix this wording.
    public static let chatGptWorkspaceAdminRequest =
        "I've reached the limit for using my ChatGPT plan in T3 Code. Could you increase our workspace's usage limits so I can continue?\n\nGo to admin.openai.com → Workspace → Usage limits. Thank you!"

    /// `CURSOR_USAGE_WINDOWS` (usageLimits.ts:32-48).
    public static let cursorWindows: [(id: String, label: String, description: String)] = [
        ("totalPercentUsed", "Overall", "All usage on your plan this billing cycle."),
        ("autoPercentUsed", "Cursor Models", "Grok, Composer, and Auto use this allowance."),
        ("apiPercentUsed", "Other Models", "Usage allowance for third-party models such as Claude, GPT, and Gemini."),
    ]

    public static func cursorWindowDetails(_ id: String) -> (label: String, description: String)? {
        cursorWindows.first { $0.id == id }.map { ($0.label, $0.description) }
    }

    /// `cursorUsageWindowDetails` with the pool (usageLimits.ts, #34421): a lone Overall, or an Overall that only repeats
    /// Cursor Models, shows without a label or description. Nil `label` hides the card's title.
    public static func cursorWindowDetails(_ id: String, pool: UsageLimitPool) -> (label: String?, description: String?)? {
        guard let details = cursorWindowDetails(id) else { return nil }
        if (pool.windows.count == 1 && id == "totalPercentUsed") || hasDuplicateCursorTotal(pool) { return (nil, nil) }
        return (details.label, details.description)
    }

    /// `hasDuplicateCursorTotal`: Overall and Cursor Models alone, every Overall member also holding a Cursor Models
    /// window with the same use and reset, as a plan with one pool reports.
    static func hasDuplicateCursorTotal(_ pool: UsageLimitPool) -> Bool {
        guard pool.windows.count == 2, let total = pool.windows.first(where: { $0.id == "totalPercentUsed" }),
              let auto = pool.windows.first(where: { $0.id == "autoPercentUsed" }) else { return false }
        let totalMembers = total.columns.compactMap { c in c.window.map { (c.account, $0) } }
        let autoMembers = auto.columns.filter { $0.window != nil }
        guard totalMembers.count == autoMembers.count else { return false }
        return totalMembers.allSatisfy { m in
            m.0.limits.windows.contains { $0.id == auto.id && $0.kind == auto.kind && $0.usedPercent == m.1.usedPercent && $0.resetsAt == m.1.resetsAt }
        }
    }

    static let kindOrder = ["session": 0, "weekly": 1, "monthly": 2, "other": 3]

    /// `PROVIDER_DISPLAY_NAMES` (4928 contracts model.ts:197-209).
    public static let providerDisplayNames = ["antigravity": "Antigravity", "codex": "Codex", "claudeAgent": "Claude", "cursor": "Cursor", "grok": "Grok",
                                       "fx": "fx", "kiro": "Kiro", "muse": "Muse Code", "acpRegistry": "ACP Registry", "pi": "Pi", "opencode": "OpenCode"]

    /// `providersWithLimits`: enabled, installed, available and reporting usage at all.
    public static func providersWithLimits(_ providers: [ServerProvider]) -> [ServerProvider] {
        providers.filter { $0.enabled && $0.installed && $0.availability != "unavailable" && $0.usageLimits != nil }
    }

    static func authStatus(_ p: ServerProvider) -> String? { p.auth?["status"]?.stringValue }
    static func authEmail(_ p: ServerProvider) -> String? { p.auth?["email"]?.stringValue }
    static func authLabel(_ p: ServerProvider) -> String? { p.auth?["label"]?.stringValue }
    static func authWorkspace(_ p: ServerProvider) -> String? { p.auth?["workspaceId"]?.stringValue }

    /// `usesChatGptSharing`.
    public static func usesChatGptSharing(_ p: ServerProvider) -> Bool {
        authStatus(p) == "authenticated" && p.auth?["subscriptionSharing"]?.boolValue == true
    }

    /// `collectExternalUsageLinks`: one destination per service.
    public static func externalUsageLinks(_ environments: [UsageLimitsEnvironment]) -> [(label: String, url: String, message: String?)] {
        var order: [String] = []
        var links: [String: (label: String, url: String, message: String?)] = [:]
        for env in environments {
            for p in providersWithLimits(env.providers) {
                guard let external = p.usageLimits?.externalUsage, authStatus(p) == "authenticated" else { continue }
                if links[external.url] == nil { order.append(external.url) }
                links[external.url] = (external.label, external.url, p.usageLimits?.unavailableMessage)
            }
        }
        return order.compactMap { links[$0] }
    }

    /// `accountKey`: the reported email, else an identical credential.
    static func accountKey(_ driver: String, _ email: String?, _ limits: ProviderUsageLimits?) -> String? {
        if let e = email?.trimmingCharacters(in: .whitespaces).lowercased(), !e.isEmpty { return "\(driver):\(e)" }
        return limits?.credentialFingerprint.map { "\(driver):credential:\($0)" }
    }

    /// `AccountReport` (usageLimits.ts:128-140 in 2994): what a provider or hub says about one login.
    struct AccountReport {
        var driver: String, email: String?, workspaceId: String?, limits: ProviderUsageLimits?
        init(_ p: ServerProvider) { driver = p.driver; email = authEmail(p); workspaceId = authWorkspace(p); limits = p.usageLimits }
        init(_ a: UsageLimitSourceAccount) { driver = a.driver; email = a.email; workspaceId = a.workspaceId; limits = a.usageLimits }
    }

    /// `accountKeyResolver` (usageLimits.ts:142-166 in 2994): one email in two workspaces is two
    /// accounts. A report without a workspace (a hub, an older server) joins the only workspace
    /// known for its email, and gets no key when there are several. With no workspace anywhere,
    /// as on servers before 2994, this is `accountKey`.
    static func accountKeyResolver(_ reports: [AccountReport]) -> (AccountReport) -> String? {
        var workspaces: [String: Set<String>] = [:]
        for r in reports {
            if let key = accountKey(r.driver, r.email, r.limits), let w = r.workspaceId { workspaces[key, default: []].insert(w) }
        }
        return { r in
            guard let key = accountKey(r.driver, r.email, r.limits) else { return nil }
            if let w = r.workspaceId { return "\(key):\(w)" }
            guard let known = workspaces[key] else { return key }
            return known.count == 1 ? "\(key):\(known.first!)" : nil
        }
    }

    /// `limitsNotice`: the line shown when there are no bars.
    public static func notice(_ limits: ProviderUsageLimits) -> String? {
        if limits.unavailableReason == "unsupported" { return limits.unavailableMessage ?? "This account has no subscription limits." }
        if limits.unavailableReason == "probeFailed" { return limits.unavailableMessage ?? "Could not read limits." }
        return limits.windows.isEmpty ? "No limits reported." : nil
    }

    /// `collectLimitAccounts` (usageLimits.ts:157-284).
    public static func accounts(_ environments: [UsageLimitsEnvironment]) -> [UsageLimitAccount] {
        var order: [String] = []
        var accounts: [String: UsageLimitAccount] = [:]
        var creditSources: [String: UsageLimitAccount] = [:]
        var hubRedeems: [String: UsageLimitAccount] = [:]
        // The freshest report that names a plan gives it (4928 usageLimits.ts, #25214).
        var planSources: [String: UsageLimitAccount] = [:]
        func merge(_ key: String, _ next: UsageLimitAccount) {
            if next.plan != nil, planSources[key].map({ next.limits.checkedMs > $0.limits.checkedMs }) ?? true { planSources[key] = next }
            if let r = next.redeem, r.target.isHub, hubRedeems[key].map({ next.limits.checkedMs > $0.limits.checkedMs }) ?? true {
                hubRedeems[key] = next
            }
            if next.limits.resetCredits != nil, creditSources[key].map({ next.limits.checkedMs > $0.limits.checkedMs }) ?? true {
                creditSources[key] = next
            }
            guard let previous = accounts[key] else { accounts[key] = next; order.append(key); return }
            let fresher = next.limits.checkedMs > previous.limits.checkedMs
            var envs = previous.environments
            for e in next.environments where !envs.contains(where: { $0.environmentId == e.environmentId }) { envs.append(e) }
            let winner = fresher ? next : previous
            let creditSource = creditSources[key]
            var merged = previous
            // A hub e-mail names the account better than the driver's default instance name (#28065).
            let hubEmail = [previous, next].contains { $0.environments.isEmpty && $0.email != nil }
            let displayName = previous.displayName ?? next.displayName
            merged.displayName = hubEmail && displayName?.lowercased() == providerDisplayNames[previous.driver]?.lowercased() ? nil : displayName
            merged.plan = planSources[key]?.plan ?? previous.plan ?? next.plan
            merged.accentColor = previous.accentColor ?? next.accentColor
            merged.environments = envs
            merged.sourceLabel = envs.isEmpty ? (previous.sourceLabel ?? next.sourceLabel) : nil
            merged.redeem = hubRedeems[key]?.redeem ?? (creditSource != nil ? creditSource!.redeem : (winner.redeem ?? previous.redeem ?? next.redeem))
            var limits = winner.limits
            limits.resetCredits = creditSource?.limits.resetCredits
            merged.limits = limits
            accounts[key] = merged
        }
        let resolveKey = accountKeyResolver(environments.flatMap { env in
            env.providers.filter(\.enabled).map(AccountReport.init) + env.sources.flatMap(\.accounts).map(AccountReport.init)
        })
        for env in environments {
            for p in providersWithLimits(env.providers) {
                guard let limits = p.usageLimits, notice(limits) == nil else { continue }
                let display = p.displayName?.trimmingCharacters(in: .whitespaces)
                merge(resolveKey(AccountReport(p)) ?? "\(env.environmentId):\(p.instanceId.rawValue)",
                      UsageLimitAccount(key: "\(env.environmentId):\(p.instanceId.rawValue)", driver: p.driver,
                                        displayName: display?.isEmpty == false ? display : nil, email: authEmail(p), plan: authLabel(p),
                                        accentColor: p.accentColor, environments: [(env.environmentId, env.label)], sourceLabel: nil,
                                        redeem: (env.environmentId, .instance(p.instanceId.rawValue)), limits: limits))
            }
        }
        let labelEnvironment = environments.count > 1
        for env in environments {
            for source in env.sources {
                let sourceLabel = labelEnvironment ? "\(env.label) · \(source.label)" : source.label
                for a in source.accounts where notice(a.usageLimits) == nil {
                    let display: String? = a.email == nil ? a.id.replacingOccurrences(of: #"\.json$"#, with: "", options: [.regularExpression, .caseInsensitive]) : nil
                    let redeem = a.usageLimits.resetCredits?.nextCreditId.map {
                        (env.environmentId, UsageResetCreditTarget.hub(sourceId: source.id, accountId: a.id, creditId: $0))
                    }
                    let key = "\(source.id):\(a.id)" + (a.workspaceId.map { ":\($0)" } ?? "")
                    merge(resolveKey(AccountReport(a)) ?? key,
                          UsageLimitAccount(key: key, driver: a.driver, displayName: display, email: a.email, plan: a.plan,
                                            accentColor: nil, environments: [], sourceLabel: sourceLabel, redeem: redeem, limits: a.usageLimits))
                }
            }
        }
        return order.compactMap { accounts[$0] }
    }

    /// An `http` hub's quota accounts under one heading (`collectHttpQuotaSources`).
    public struct QuotaSource: Equatable, Sendable {
        public var key: String
        public var label: String
        public var accounts: [HttpQuotaAccount]
    }

    private static let hostPattern = try! NSRegularExpression(pattern: #"^https?://(\[[\da-f:.]+\]|[^:/?#@]+)(?::\d+)?(?:/|$)"#,
                                                               options: .caseInsensitive)

    /// `hubIdentity` (usageLimits.ts:358-369 at 6360): a hub on another machine is the same hub from every environment
    /// that reaches it; one on loopback, a wildcard address or a `.localhost` name is each environment's own.
    public static func hubIdentity(_ environmentId: String, _ source: UsageLimitSourceSnapshot) -> String {
        let endpoint = source.endpoint
        let host = endpoint.flatMap { e -> String? in
            let ns = e as NSString
            guard let m = hostPattern.firstMatch(in: e, range: NSRange(location: 0, length: ns.length)) else { return nil }
            return ns.substring(with: m.range(at: 1))
        }
        let local: Bool = {
            guard let host = host?.lowercased() else { return true }
            let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return bare == "localhost" || bare.hasPrefix("127.") || bare == "::1" || bare == "0.0.0.0" || bare == "::"
                || host.range(of: #"\.localhost\.*$|^\[::ffff:(?:127\.|7f[\da-f]{2}:)"#, options: .regularExpression) != nil
        }()
        if let endpoint, !local { return endpoint }
        return "\(environmentId):\(source.id)"
    }

    /// `collectHttpQuotaSources` (#49716): each hub once, its freshest snapshot, named after its environment only when
    /// several environments show and one of them reaches it.
    public static func quotaSources(_ environments: [UsageLimitsEnvironment]) -> [QuotaSource] {
        var order: [String] = []
        var seen: [String: (source: UsageLimitSourceSnapshot, labels: [String])] = [:]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ s: String) -> Double {
            (iso.date(from: s) ?? ISO8601DateFormatter().date(from: s))?.timeIntervalSince1970 ?? -.infinity
        }
        for env in environments {
            for source in env.sources where source.kind == "http" && !source.quotaAccounts.isEmpty {
                let key = hubIdentity(env.environmentId, source)
                if var entry = seen[key] {
                    if !entry.labels.contains(env.label) { entry.labels.append(env.label) }
                    if date(source.checkedAt) > date(entry.source.checkedAt) { entry.source = source }
                    seen[key] = entry
                } else {
                    order.append(key)
                    seen[key] = (source, [env.label])
                }
            }
        }
        return order.compactMap { key in
            guard let entry = seen[key] else { return nil }
            let label = environments.count > 1 && entry.labels.count == 1 ? "\(entry.labels[0]) · \(entry.source.label)" : entry.source.label
            return QuotaSource(key: key, label: label, accounts: entry.source.quotaAccounts)
        }
    }

    /// `collectLimitNotices`: hubs and providers that could not be read.
    public static func notices(_ environments: [UsageLimitsEnvironment]) -> [String] {
        func label(_ env: String, _ subject: String) -> String { environments.count > 1 ? "\(env) · \(subject)" : subject }
        var out: [String] = []
        for env in environments {
            for p in providersWithLimits(env.providers) {
                if p.usageLimits?.unavailableReason == "unsupported" { continue }
                let display = p.displayName?.trimmingCharacters(in: .whitespaces)
                let name = display?.isEmpty == false ? display! : p.driver
                if let limits = p.usageLimits, let n = notice(limits) { out.append("\(label(env.label, name)): \(n)") }
            }
            for s in env.sources {
                if let error = s.error { out.append("\(label(env.label, s.label)): \(error)") }
                else if s.accounts.isEmpty { out.append("\(label(env.label, s.label)): No accounts reported.") }
            }
        }
        return out
    }

    /// `remainingPercent`: quota left, 0...100.
    public static func remainingPercent(_ w: UsageLimitWindow) -> Int { Int(UsageFormat.jsRound(100 - max(0, min(100, w.usedPercent)))) }

    /// `usageLimitDisplayPercent` (6316 packages/shared/src/usageLimits.ts:868): with "Show usage consumed" on,
    /// bars and figures count up from 0% used instead of down from 100% left.
    public static func displayPercent(_ remaining: Int, showUsed: Bool) -> Int { showUsed ? 100 - remaining : remaining }

    /// `elapsedShare`: how far into the window the clock is, 0...1, or nil without a length or reset.
    public static func elapsedShare(_ w: UsageLimitWindow, nowMs: Int64) -> Double? {
        guard let reset = w.resetMs, let mins = w.windowDurationMins else { return nil }
        let length = mins * 60_000
        guard length > 0 else { return nil }
        return max(0, min(1, (length - Double(reset - nowMs)) / length))
    }

    static func pace(used: Double, elapsed: Double) -> UsageLimitPace {
        let gap = used - elapsed * 100
        return gap > 5 ? .ahead : gap < -5 ? .under : .on
    }

    /// `paceOf`: within five points of the clock is on pace.
    public static func pace(_ w: UsageLimitWindow, nowMs: Int64) -> UsageLimitPace? {
        elapsedShare(w, nowMs: nowMs).map { pace(used: w.usedPercent, elapsed: $0) }
    }

    /// `formatDuration`: `2h 13m`, `3d 4h`, `12m`.
    public static func duration(_ ms: Double) -> String {
        let r = max(0, ms)
        let days = Int(r / 86_400_000), hours = Int(r.truncatingRemainder(dividingBy: 86_400_000) / 3_600_000)
        let minutes = Int(r.truncatingRemainder(dividingBy: 3_600_000) / 60_000)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        // Time left under a minute counts as a minute, so a countdown never reads "0m" early (#53822).
        return "\(r > 0 ? max(1, minutes) : 0)m"
    }

    /// `formatResetsIn` (packages/shared/src/usageLimits.ts:606-613 in 2994): "Resets momentarily" in the
    /// last minute, where "resets in 0m" used to show (262532709). T3 capitalizes only that one.
    public static func resetsIn(_ w: UsageLimitWindow, nowMs: Int64) -> String? {
        guard let reset = w.resetMs else { return nil }
        if reset <= nowMs { return "resets now" }
        if reset - nowMs < 60_000 { return "Resets momentarily" }
        return "resets in \(duration(Double(reset - nowMs)))"
    }

    /// `ResetCreditChoice` (packages/shared/src/usageLimits.ts, #34106): one redeemable reset as the
    /// views offer it, with its target already naming the chosen credit.
    public struct ResetChoice: Equatable, Sendable {
        public var key: String
        public var summary: String
        public var actionLabel: String
        public var confirmDescription: String
        public var availableCount: Int
        public var target: UsageResetCreditTarget
    }

    /// `resetCreditChoices`: an option per kind of reset on an instance that lists them, else the
    /// banked count as one choice.
    public static func resetChoices(_ c: UsageResetCredits, target: UsageResetCreditTarget, nowMs: Int64, compact: Bool = false) -> [ResetChoice] {
        if let options = c.options, case .instance(let id) = target {
            return options.map { o in
                let expires = o.expiresAt.flatMap(T3Timestamp.parseEpochMs).map { duration(Double($0 - nowMs)) }
                return ResetChoice(key: o.creditId, summary: "\(o.label) · \(o.availableCount) left" + (expires.map { " · expires in \($0)" } ?? ""),
                                   actionLabel: "Use", confirmDescription: "\(o.label): \(o.description) This cannot be undone.",
                                   availableCount: o.availableCount, target: .instanceCredit(id, creditId: o.creditId))
            }
        }
        return [ResetChoice(key: "next", summary: resetCreditsSummary(c, nowMs: nowMs, compact: compact), actionLabel: "Use reset",
                            confirmDescription: "This redeems one credit on your account and clears the current rate-limit windows. It cannot be undone.",
                            availableCount: c.availableCount, target: target)]
    }

    /// `resetCreditsSummary`.
    public static func resetCreditsSummary(_ c: UsageResetCredits, nowMs: Int64, compact: Bool = false) -> String {
        let expiresIn = c.nextExpiresAt.flatMap(T3Timestamp.parseEpochMs).map { duration(Double($0 - nowMs)) }
        if c.availableCount == 0 { return "No reset credits banked" }
        if compact { return "\(c.availableCount) banked" + (expiresIn.map { " · expires in \($0)" } ?? "") }
        return "\(c.availableCount) \(c.availableCount == 1 ? "reset credit" : "reset credits") banked" + (expiresIn.map { " · next expires in \($0)" } ?? "")
    }

    /// `collectLimitPools` (usageLimits.ts:386-417): accounts by driver, ordered by the session reset.
    public static func pools(_ accounts: [UsageLimitAccount], nowMs: Int64) -> [UsageLimitPool] {
        var drivers: [String] = []
        var byDriver: [String: [UsageLimitAccount]] = [:]
        for a in accounts {
            if byDriver[a.driver] == nil { drivers.append(a.driver) }
            byDriver[a.driver, default: []].append(a)
        }
        return drivers.map { driver in
            let members = byDriver[driver]!
            let orderWindow = sortWindows(driver, members.flatMap(\.limits.windows), always: true) { ($0.id, $0.kind, $0.label) }.first
            // The next refill, which for an account out of weekly quota is when its session is usable again.
            func orderReset(_ a: UsageLimitAccount) -> Double {
                guard let o = orderWindow, let w = a.limits.windows.first(where: { poolKey(driver, $0) == poolKey(driver, o) }),
                      let at = poolMember(a, w, nowMs: nowMs).window.resetMs else {
                    return .infinity
                }
                return Double(at)
            }
            func sortName(_ a: UsageLimitAccount) -> String { (a.displayName ?? a.email ?? a.key).lowercased() }
            let sorted = members.enumerated().sorted { l, r in
                let a = orderReset(l.element), b = orderReset(r.element)
                if a != b { return a < b }
                let na = sortName(l.element), nb = sortName(r.element)
                if na != nb { return na.localizedCompare(nb) == .orderedAscending }
                if l.element.key != r.element.key { return l.element.key < r.element.key }
                return l.offset < r.offset
            }.map(\.element)
            return UsageLimitPool(driver: driver, accounts: sorted, windows: poolWindows(sorted, nowMs: nowMs))
        }
    }

    /// `poolMember` (usageLimits.ts:416-457, T3 5b72385065): with no weekly quota left (Claude's `seven_day`, Codex's
    /// weekly window) an account's session shows 0% left. Its refill depends on both resets: a spent session must also
    /// reset, and a partly spent one only gets its unused part back when the week resets. A stale or missing reset
    /// time gives no estimate.
    static func poolMember(_ account: UsageLimitAccount, _ reported: UsageLimitWindow, nowMs: Int64)
        -> (window: UsageLimitWindow, refillPercent: Double) {
        let spentWeekly = reported.kind == "session" ? account.limits.windows.first { w in
            w.usedPercent >= 100 && (account.driver == "claudeAgent" ? w.id == "seven_day" : account.driver == "codex" && w.kind == "weekly")
        } : nil
        guard let spentWeekly else { return (reported, reported.usedPercent) }
        var resetsAt: String?
        var refill: Double = 0
        // `Date.parse` of a bad checkedAt is NaN, and every comparison with it fails.
        if let weekly = spentWeekly.resetMs, let session = reported.resetMs, let checked = T3Timestamp.parseEpochMs(account.limits.checkedAt) {
            let cutoff = max(nowMs, checked)
            if weekly > cutoff && session > cutoff {
                if session <= weekly {
                    resetsAt = spentWeekly.resetsAt; refill = 100
                } else if reported.usedPercent >= 100 {
                    resetsAt = reported.resetsAt; refill = 100
                } else {
                    resetsAt = spentWeekly.resetsAt; refill = 100 - max(0, min(100, reported.usedPercent))
                }
            }
        }
        // Suppression is not session spending, so it has no session pace clock.
        var window = reported
        window.usedPercent = 100
        window.resetsAt = resetsAt
        window.windowDurationMins = nil
        return (window, refill)
    }

    /// `poolKey` (6347 usageLimits.ts:774-779, #46206): Codex primary/secondary ids name slots, so they pool by kind;
    /// its individual credit cap is a separate allowance.
    static func poolKey(_ driver: String, _ w: UsageLimitWindow) -> String {
        driver == "codex" && w.id != "individual" ? w.kind : "\(w.kind):\(w.id)"
    }

    /// `antigravityWindowGroup` (6347 usageLimits.ts:653-683, #49811, #55141): Gemini first, then Claude and GPT,
    /// then the rest, each family's windows together. Older servers name the family before a dot; the primary
    /// family's labels now omit it.
    static func antigravityGroup(id: String, label rawLabel: String) -> (rank: Int, key: String) {
        let label = rawLabel.trimmingCharacters(in: .whitespaces).lowercased()
        let labelGroup = (try? /^(.+?)(?: · .+| session| weekly)$/.wholeMatch(in: label))?.output.1.trimmingCharacters(in: .whitespaces)
        let idPrefix = (try? /^(.+)-[^-]+$/.wholeMatch(in: id))?.output.1.lowercased()
        let key = idPrefix ?? (labelGroup != "antigravity" ? labelGroup : nil) ?? id.lowercased()
        if idPrefix == "gemini" || idPrefix?.hasPrefix("gemini-") == true || label == "session" || label == "weekly"
            || label.hasPrefix("gemini ") || labelGroup?.hasPrefix("gemini") == true {
            return (0, idPrefix ?? "gemini")
        }
        if idPrefix == "3p" || idPrefix?.hasPrefix("3p-") == true || label.hasPrefix("claude and gpt ")
            || labelGroup?.contains("claude") == true || labelGroup?.contains("gpt") == true {
            return (1, idPrefix ?? "3p")
        }
        return (2, key)
    }

    /// `compareUsageWindows` as a stable sort: Antigravity by family, then kind, then id; others by kind.
    /// `always` sorts other drivers too (`.sort(compareUsageWindows)[0]`); `sortUsageWindows` leaves them as is.
    static func sortWindows<W>(_ driver: String?, _ windows: [W], always: Bool = false,
                               _ fields: (W) -> (id: String, kind: String, label: String)) -> [W] {
        guard windows.count > 1, driver == "antigravity" || always else { return windows }
        return windows.enumerated().sorted { l, r in
            let a = fields(l.element), b = fields(r.element)
            if driver == "antigravity" {
                let ga = antigravityGroup(id: a.id, label: a.label), gb = antigravityGroup(id: b.id, label: b.label)
                if ga.rank != gb.rank { return ga.rank < gb.rank }
                if ga.key != gb.key { return ga.key.localizedCompare(gb.key) == .orderedAscending }
                if a.kind != b.kind { return (kindOrder[a.kind] ?? 3) < (kindOrder[b.kind] ?? 3) }
                if a.id != b.id { return a.id.localizedCompare(b.id) == .orderedAscending }
                return l.offset < r.offset
            }
            let ka = kindOrder[a.kind] ?? 3, kb = kindOrder[b.kind] ?? 3
            return ka != kb ? ka < kb : l.offset < r.offset
        }.map(\.element)
    }

    /// `withOrderedWindows`: an account's windows in `sortUsageWindows` order.
    static func orderedWindows(_ driver: String, _ limits: ProviderUsageLimits) -> ProviderUsageLimits {
        var l = limits
        l.windows = sortWindows(driver, limits.windows) { ($0.id, $0.kind, $0.label) }
        return l
    }

    static func poolWindows(_ accounts: [UsageLimitAccount], nowMs: Int64) -> [UsageLimitPoolWindow] {
        var keys: [String] = []
        var byKey: [String: [(account: UsageLimitAccount, window: UsageLimitWindow, refill: Double)]] = [:]
        for a in accounts {
            for reported in a.limits.windows {
                let (w, refill) = poolMember(a, reported, nowMs: nowMs)
                let key = poolKey(a.driver, w)
                if byKey[key] == nil { keys.append(key) }
                byKey[key, default: []].append((a, w, refill))
            }
        }
        let pools = keys.map { key -> UsageLimitPoolWindow in
            let members = byKey[key]!
            let first = members[0].window
            let used = members.reduce(0) { $0 + $1.window.usedPercent } / Double(members.count)
            let timed = members.compactMap { m in elapsedShare(m.window, nowMs: nowMs).map { (used: m.window.usedPercent, elapsed: $0) } }
            let timedUsed = timed.reduce(0) { $0 + $1.used } / Double(max(1, timed.count))
            let meanElapsed = timed.isEmpty ? nil : timed.reduce(0) { $0 + $1.elapsed } / Double(timed.count)
            let resets = members.compactMap { m -> UsageLimitPoolWindow.Reset? in
                guard let at = m.window.resetMs else { return nil }
                return .init(account: m.account, window: m.window, at: at,
                             restoresPercent: Int(UsageFormat.jsRound(m.refill / Double(members.count))))
            }.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
            return UsageLimitPoolWindow(
                id: first.id, kind: first.kind, label: first.label,
                columns: accounts.map { a in
                    let m = members.first { $0.account.key == a.key }
                    return .init(account: a, window: m?.window, refillPercent: m?.refill ?? 0)
                },
                remainingPercent: Int(UsageFormat.jsRound(100 - used)), usedPercent: Int(UsageFormat.jsRound(used)),
                pace: meanElapsed.map { pace(used: timedUsed, elapsed: $0) },
                paceRemainingPercent: meanElapsed.map { Int(UsageFormat.jsRound((1 - $0) * 100)) }, resets: resets)
        }
        return sortWindows(accounts.first?.driver, pools, always: true) { ($0.id, $0.kind, $0.label) }
    }

    /// `displayLimitWindows`: Cursor's two pools instead of the combined figure when both are there.
    public static func displayWindows(_ pool: UsageLimitPool) -> [UsageLimitPoolWindow] {
        guard pool.driver == "cursor" else { return pool.windows }
        let both = pool.windows.contains { $0.id == "autoPercentUsed" } && pool.windows.contains { $0.id == "apiPercentUsed" }
            || hasDuplicateCursorTotal(pool)
        func rank(_ id: String) -> Int { cursorWindows.firstIndex { $0.id == id } ?? cursorWindows.count }
        return pool.windows.filter { !both || $0.id != "totalPercentUsed" }.enumerated()
            .sorted { (rank($0.element.id), $0.offset) < (rank($1.element.id), $1.offset) }.map(\.element)
    }

    /// `hasProviderUsageLimits`: whether Limits has anything to say about this driver.
    public static func hasLimits(driver: String, providers: [ServerProvider], sources: [UsageLimitSourceSnapshot]) -> Bool {
        providersWithLimits(providers).contains { $0.driver == driver }
            || sources.contains { s in s.accounts.contains { $0.driver == driver } || unreadableHub(s) }
    }

    /// A hub that could not be read may route any driver. An HTTP quota source never lists accounts here, so its
    /// failure says nothing about which providers have limits (6347 usageLimits.ts, #43740).
    static func unreadableHub(_ s: UsageLimitSourceSnapshot) -> Bool { s.kind == "cliproxy" && s.error != nil && s.accounts.isEmpty }

    /// `isUsageLimitsCommand`.
    public static func isUsageLimitsCommand(_ prompt: String) -> Bool {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/usage-limits"
    }

    /// `collectProviderUsageLimits` (usageLimits.ts:611-729): a point-in-time report for one instance.
    public static func report(instanceId: String, providers: [ServerProvider], sources: [UsageLimitSourceSnapshot], nowMs: Int64) -> UsageLimitsReport? {
        guard let selected = providers.first(where: { $0.instanceId.rawValue == instanceId }),
              hasLimits(driver: selected.driver, providers: providers, sources: sources) else { return nil }
        let resolveKey = accountKeyResolver(providers.filter(\.enabled).map(AccountReport.init) + sources.flatMap(\.accounts).map(AccountReport.init))
        // One account on several instances counts once (usageLimits.ts:669-697, T3 780b62dd26): a usable reading beats
        // one with a notice, else the fresher one wins, and the freshest reading with reset credits supplies them.
        typealias Snapshot = (provider: ServerProvider, limits: ProviderUsageLimits)
        var order: [String] = []
        var byAccount: [String: (usage: Snapshot, credits: Snapshot?)] = [:]
        for p in providersWithLimits(providers) where p.driver == selected.driver {
            guard let limits = p.usageLimits else { continue }
            let snapshot: Snapshot = (p, limits)
            let key = resolveKey(AccountReport(p)) ?? "instance:\(p.instanceId.rawValue)"
            let previous = byAccount[key]
            let previousUsable = previous.map { notice($0.usage.limits) == nil } ?? false
            let usable = notice(limits) == nil
            let wins = previous.map { (usable && !previousUsable) || (usable == previousUsable && limits.checkedMs > $0.usage.limits.checkedMs) } ?? true
            let previousCredits = previous?.credits ?? nil
            let credits = limits.resetCredits != nil && previousCredits.map({ limits.checkedMs > $0.limits.checkedMs }) ?? true
                ? snapshot : previousCredits
            if previous == nil { order.append(key) }
            byAccount[key] = (wins ? snapshot : previous!.usage, credits)
        }
        let native = order.compactMap { byAccount[$0] }
        let nativeAccounts = Set(native.compactMap { n -> String? in
            guard let key = resolveKey(AccountReport(n.usage.provider)), !n.usage.limits.windows.isEmpty,
                  n.usage.limits.unavailableReason == nil else { return nil }
            return key
        })
        var accounts: [UsageLimitsReport.Account] = []
        var notices: [String] = []
        for (usage, credits) in native {
            let p = usage.provider, limits = usage.limits
            let key = resolveKey(AccountReport(p))
            let hub = sources.flatMap { s in s.accounts.map { (source: s, account: $0) } }
                .filter { key != nil && resolveKey(AccountReport($0.account)) == key
                    && $0.account.usageLimits.resetCredits != nil && notice($0.account.usageLimits) == nil }
                .enumerated().sorted { ($1.element.account.usageLimits.checkedMs, $0.offset) < ($0.element.account.usageLimits.checkedMs, $1.offset) }
                .first?.element
            let hubCreditId = hub?.account.usageLimits.resetCredits?.nextCreditId
            let showHubCredits = hub.map { h in credits.map { h.account.usageLimits.checkedMs > $0.limits.checkedMs } ?? true } ?? false
            let display = p.displayName?.trimmingCharacters(in: .whitespaces)
            var shown = orderedWindows(p.driver, limits)
            if let c = showHubCredits ? hub?.account.usageLimits.resetCredits : credits?.limits.resetCredits { shown.resetCredits = c }
            accounts.append(.init(
                id: p.instanceId.rawValue, driver: p.driver,
                label: "\(display?.isEmpty == false ? display! : p.driver) [\(p.instanceId.rawValue)]",
                plan: authLabel(p).flatMap { $0.isEmpty ? nil : $0 }, email: authEmail(p), sourceLabel: nil, instanceId: p.instanceId.rawValue,
                resetCreditTarget: hubCreditId.flatMap { id in hub.map { .hub(sourceId: $0.source.id, accountId: $0.account.id, creditId: id) } }
                    ?? .instance(credits?.provider.instanceId.rawValue ?? p.instanceId.rawValue),
                displayName: p.displayName.flatMap { $0.isEmpty ? nil : $0 }, accentColor: p.accentColor.flatMap { $0.isEmpty ? nil : $0 }, limits: shown))
        }
        for s in sources {
            let matching = s.accounts.filter { $0.driver == selected.driver }
            for a in matching {
                if let key = resolveKey(AccountReport(a)), nativeAccounts.contains(key) { continue }
                accounts.append(.init(
                    id: "\(s.id):\(a.id)", driver: a.driver, label: "\(s.label) · \(a.id)", plan: a.plan, email: a.email, sourceLabel: "CLI Proxy",
                    instanceId: nil,
                    resetCreditTarget: a.usageLimits.resetCredits?.nextCreditId.map { .hub(sourceId: s.id, accountId: a.id, creditId: $0) },
                    displayName: nil, accentColor: nil, limits: orderedWindows(a.driver, a.usageLimits)))
            }
            if let error = s.error, !matching.isEmpty || s.accounts.isEmpty { notices.append("\(s.label): \(error)") }
        }
        return UsageLimitsReport(createdAt: UsageFormat.isoString(nowMs), accounts: accounts, notices: notices)
    }

    /// `accountLabel` (ComposerUsageLimits.tsx:13-24): the driver, then the instance when it adds something.
    public static func reportAccountLabel(_ a: UsageLimitsReport.Account, driverLabel: String) -> String {
        guard let instanceId = a.instanceId else { return a.label }
        let display = a.displayName?.trimmingCharacters(in: .whitespaces)
        let instance = display?.isEmpty == false ? display! : (instanceId != a.driver ? instanceId : "")
        return !instance.isEmpty && instance.lowercased() != driverLabel.lowercased() ? "\(driverLabel) · \(instance)" : driverLabel
    }

    /// `accountInitials`: `someone@example.com` to `SE`.
    public static func accountInitials(_ email: String) -> String {
        let parts = email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let s = "\(parts.first?.first.map(String.init) ?? "")\(parts.count > 1 ? parts[1].first.map(String.init) ?? "" : "")".uppercased()
        return s.isEmpty ? "?" : s
    }

    /// `accountHue`: a stable hue per address, JS `(hash * 31 + code) | 0` over UTF-16 units.
    public static func accountHue(_ email: String) -> Int {
        var hash: Int32 = 0
        for u in email.utf16 { hash = hash &* 31 &+ Int32(u) }
        return Int(abs(Int64(hash)) % 360)
    }
}

/// The thread details card's limits (5258 components/chat/ThreadDetailsUsage.logic.ts, #30778, #41291).
public enum ThreadDetailsLimits: Equatable, Sendable {
    case instance(ProviderUsageLimits)
    case pool([UsageLimitPoolWindow])
}

extension UsageLimitsLogic {
    /// `instanceHubs` (5258 usageLimits.ts:907-913): the hubs whose origin is the instance's endpoint.
    public static func instanceHubs(_ provider: ServerProvider, _ sources: [UsageLimitSourceSnapshot]) -> [UsageLimitSourceSnapshot] {
        guard let endpoint = provider.auth?["endpoint"]?.stringValue else { return [] }
        return sources.filter { $0.origin == endpoint }
    }

    /// `hubRoutes` (5258 usageLimits.ts:916-939): the hub accounts that serve a model, those that list it, else
    /// every account of the driver.
    public static func hubRoutes(_ sources: [UsageLimitSourceSnapshot], driver: String, model: String?) -> (UsageLimitSourceAccount) -> Bool {
        // Claude Code's 1M-context suffix is not part of the model id a hub routes.
        let full = model?.replacingOccurrences(of: #"\[1m\]$"#, with: "", options: [.regularExpression, .caseInsensitive])
        // A thinking suffix such as "gpt-5.2(high)" routes by its base model when one lists it.
        let base = full?.replacingOccurrences(of: #"\([^)]*\)$"#, with: "", options: .regularExpression)
        func lists(_ id: String?) -> Bool { sources.contains { $0.accounts.contains { $0.models?.contains(id ?? "") == true } } }
        let slug = lists(base) ? base : full
        func listed(_ a: UsageLimitSourceAccount) -> Bool { slug.map { a.models?.contains($0) == true } ?? false }
        let serving = Set(sources.flatMap { $0.accounts.filter(listed).map(\.driver) })
        // Aliases such as "opus" are listed by no hub, so no listing falls back to the driver.
        if serving.isEmpty { return { $0.driver == driver && $0.models?.isEmpty != true } }
        // An account whose model list was unreadable may serve the model too.
        return { a in a.models != nil ? listed(a) : serving.contains(a.driver) || a.driver == driver }
    }

    /// `resolveThreadDetailsLimits` (5258 ThreadDetailsUsage.logic.ts:26-45): the instance's own limits, or for an
    /// instance sent to a hub that reads none of its own, the pool of the accounts the hub spends on its model.
    public static func threadDetailsLimits(instanceId: String?, model: String?, providers: [ServerProvider],
                                           sources: [UsageLimitSourceSnapshot], nowMs: Int64) -> ThreadDetailsLimits? {
        guard let provider = providers.first(where: { $0.instanceId.rawValue == instanceId }) else { return nil }
        // ponytail: the report keeps 4928's driver match, not 5258's hub routing (usageLimits.ts:941-1070); the card
        // reads only this instance's entry, so routing changes nothing here. Port it with the Usage page's hub view.
        let report = UsageLimitsLogic.report(instanceId: provider.instanceId.rawValue, providers: providers, sources: sources, nowMs: nowMs)
        guard let own = report?.accounts.first(where: { $0.instanceId == provider.instanceId.rawValue })?.limits
                ?? provider.usageLimits.map({ orderedWindows(provider.driver, $0) }) else {
            return nil
        }
        let hubs = instanceHubs(provider, sources)
        if notice(own) == nil || hubs.isEmpty { return .instance(own) }
        return hubPool(driver: provider.driver, model: model, providers: providers, hubs: hubs, nowMs: nowMs) ?? .instance(own)
    }

    /// `hubPool` (5258 ThreadDetailsUsage.logic.ts:74-111).
    static func hubPool(driver: String, model: String?, providers: [ServerProvider], hubs: [UsageLimitSourceSnapshot], nowMs: Int64) -> ThreadDetailsLimits? {
        let routes = hubRoutes(hubs, driver: driver, model: model)
        let routed = hubs.map { s -> UsageLimitSourceSnapshot in var s = s; s.accounts = s.accounts.filter(routes); return s }
        let readable = routed.flatMap(\.accounts).filter { notice($0.usageLimits) == nil }
        guard !readable.isEmpty else { return nil }
        // A signed-in login joins only as a fresher reading of an account the hub routes to.
        let signedIn = providers.filter { p in
            readable.contains { a in
                a.driver == p.driver && a.workspaceId == authWorkspace(p) && a.email != nil && a.email?.lowercased() == authEmail(p)?.lowercased()
            }
        }
        let env = UsageLimitsEnvironment(environmentId: "thread-details", label: "", providers: signedIn, sources: routed)
        let pools = UsageLimitsLogic.pools(accounts([env]), nowMs: nowMs)
        return pools.isEmpty ? nil : .pool(pools.flatMap(displayWindows))
    }

    /// `resolveThreadHttpQuotas` (5258 ThreadDetailsUsage.logic.ts:47-64): an `http` source's windows for this instance.
    public static func threadHttpQuotas(instanceId: String?, sources: [UsageLimitSourceSnapshot]) -> [(key: String, accountLabel: String, window: UsageLimitWindow)] {
        guard let instanceId else { return [] }
        return sources.filter { $0.kind == "http" }.flatMap { s in
            s.quotaAccounts.filter { $0.providerInstanceId == instanceId }.flatMap { a in
                a.windows.map { (key: "\(s.id)|\(a.id)|\($0.id)", accountLabel: a.label, window: $0) }
            }
        }
    }

    /// `nextPoolReset` (5258 ThreadDetailsUsage.logic.ts:66-72): a pooled window skips resets that restore nothing.
    public static func nextPoolReset(_ w: UsageLimitPoolWindow, nowMs: Int64) -> UsageLimitPoolWindow.Reset? {
        let pooled = w.members.count > 1
        return w.resets.first { $0.at > nowMs && (!pooled || $0.restoresPercent > 0) }
    }

    /// `poolSources` (5258 ThreadDetailsUsage.logic.ts:113-119): the hubs the pool reads, and whether a login joins.
    public static func poolSources(_ w: UsageLimitPoolWindow) -> (hubs: [String], signedIn: Bool) {
        var hubs: [String] = []
        for m in w.members where m.account.environments.isEmpty {
            if let l = m.account.sourceLabel, !hubs.contains(l) { hubs.append(l) }
        }
        return (hubs, w.members.contains { !$0.account.environments.isEmpty })
    }
}

extension UsageLimitPoolWindow {
    /// `members`: the columns whose account reports this window.
    public var members: [Column] { columns.filter { $0.window != nil } }
}
