import Foundation
import T3Protocol

/// `server.reportClientActivity` (contracts background.ts:67-80, rpc.ts:1365 at 6360). The server's `BackgroundPolicy`
/// keeps a lease per client and runs scoped work, like provider status refreshes and the remote half of
/// `subscribeVcsStatus`, only while some lease is in the foreground (BackgroundPolicy.ts:116-160). A client that never
/// reports holds no lease, so the server skips that work for it.
///
/// T3's web client reports on focus, blur, visibility, the first input after two quiet minutes, scope and connection
/// changes, and every 75 s (web lib/backgroundActivityReporter.ts at 6360). CandyWrapper sends the same reports but
/// renews every 75 s only while it is the active app with a window in view; once that ends it sends one report and
/// stops, and the lease lapses after 120 s.
// ponytail: no renewals while inactive, so the server's "performance" profile stops scoped work for us 120 s after we
// resign, where T3's web client keeps it alive; renew while visible too if a user on that profile misses it.
struct ClientActivityState {
    static let renewInterval: Duration = .seconds(75)
    static let leaseTTLMilliseconds = 120_000
    static let recentInteraction: Duration = .seconds(120)
    static let unchangedSkip: Duration = .seconds(15)
    static let reportTimeout: Duration = .seconds(15)
    static let retryDelay: Duration = .seconds(2)
    static let clientIdKey = "t3.backgroundActivity.clientId"

    var enabled = false
    var environmentId: String?
    var visible = true
    var lastInteraction: ContinuousClock.Instant?
    /// Retained scopes by stable key, with the number of subscriptions holding each.
    var scopes: [String: (scope: JSONValue, count: Int)] = [:]
    /// The session that refused the method. An older server lacks it; asking again on that session is pointless.
    var refusedGeneration: Int?
    var lastSent: (generation: Int, fingerprint: String, at: ContinuousClock.Instant)?
    var inFlight: (generation: Int, fingerprint: String)?
    var debounce: Task<Void, Never>?
    var renewal: Task<Void, Never>?
    var retry: Task<Void, Never>?

    /// `stableScopeKey` (backgroundActivityReporter.ts:88-102).
    static func key(_ scope: JSONValue) -> String {
        let type = scope["type"]?.stringValue ?? ""
        switch type {
        case "provider-status": return "\(type)|\(scope["instanceId"]?.stringValue ?? "")"
        case "vcs-status", "git-refs": return "\(type)|\(scope["cwd"]?.stringValue ?? "")"
        case "thread": return "\(type)|\(scope["threadId"]?.stringValue ?? "")"
        default: return type
        }
    }

    /// `scopeForSubscription` (backgroundActivityReporter.ts:176-188): the remote status stream and resource telemetry.
    static func scope(forSubscription tag: String, payload: JSONValue) -> JSONValue? {
        if tag == "subscribeResourceTelemetry" { return .object(["type": .string("diagnostics")]) }
        guard tag == VcsRPC.subscribeStatus, payload["includeRemote"]?.boolValue != false,
              let cwd = payload["cwd"]?.stringValue else { return nil }
        return .object(["type": .string("vcs-status"), "cwd": .string(cwd)])
    }

    static func clientId(_ defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: clientIdKey), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: clientIdKey)
        return id
    }

    /// `createActivityReport` (backgroundActivityReporter.ts:126-160) for a desktop renderer.
    static func report(environmentId: String?, clientId: String, visible: Bool, focused: Bool, recentlyInteracted: Bool,
                       scopes: [String: (scope: JSONValue, count: Int)], observedAt: Date) -> JSONValue {
        var list: [JSONValue] = [.object(["type": .string("provider-status")])]
        for key in scopes.keys.sorted() { if let s = scopes[key] { list.append(s.scope) } }
        var o: [String: JSONValue] = [
            "clientId": .string(clientId),
            "clientKind": .string("desktop-renderer"),
            "visible": .bool(visible),
            "focused": .bool(focused),
            "recentlyInteracted": .bool(recentlyInteracted),
            "appState": .string(visible ? "active" : "background"),
            "scopes": .array(list),
            "ttlMs": .number(Double(leaseTTLMilliseconds)),
            "observedAt": .string(ISO8601DateFormatter.fractional.string(from: observedAt)),
        ]
        if let environmentId { o["environmentId"] = .string(environmentId) }
        return .object(o)
    }

    /// `reportFingerprint` (backgroundActivityReporter.ts:162-172): everything but the time.
    static func fingerprint(_ report: JSONValue) -> String {
        ["visible", "focused", "recentlyInteracted", "appState"].map { report[$0]?.boolValue.map(String.init) ?? report[$0]?.stringValue ?? "" }
            .joined(separator: ",") + "|" + (report["scopes"]?.arrayValue ?? []).map(key).joined(separator: ",")
    }
}

private extension ISO8601DateFormatter {
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

extension ConnectionSupervisor {
    /// Turns on activity reports. The app calls this once per environment, with the window's visibility now.
    public func startActivityReports(environmentId: String?, visible: Bool, active: Bool) {
        guard !activity.enabled else { return }
        activity.enabled = true
        activity.environmentId = environmentId
        activity.visible = visible
        appActive = active
        activityChanged()
    }

    /// The app's windows became visible or hidden (`visibilitychange`).
    public func activityVisibilityChanged(_ visible: Bool) {
        guard activity.visible != visible else { return }
        activity.visible = visible
        if !visible { activity.retry?.cancel(); activity.retry = nil }
        activityChanged()
    }

    /// A key, click, scroll or pointer move. Reports only when the last one was over two minutes ago
    /// (`recordInteraction`, backgroundActivityReporter.ts:325-335).
    public func activityInteraction() {
        let now = deps.now()
        let wasRecent = activity.lastInteraction.map { now - $0 <= ClientActivityState.recentInteraction } ?? false
        activity.lastInteraction = now
        if !wasRecent { activityChanged() }
    }

    func retainActivityScope(_ scope: JSONValue) {
        let key = ClientActivityState.key(scope)
        if let held = activity.scopes[key] {
            activity.scopes[key] = (held.scope, held.count + 1)
        } else {
            activity.scopes[key] = (scope, 1)
            activityChanged()
        }
    }

    func releaseActivityScope(_ scope: JSONValue) {
        let key = ClientActivityState.key(scope)
        guard let held = activity.scopes[key] else { return }
        if held.count > 1 { activity.scopes[key] = (held.scope, held.count - 1); return }
        activity.scopes[key] = nil
        activityChanged()
    }

    /// Something a report carries changed: send one after 250 ms, as T3 debounces its requests.
    func activityChanged() {
        guard activity.enabled else { return }
        updateRenewal()
        activity.debounce?.cancel()
        let sleep = deps.sleep
        activity.debounce = Task {
            do { try await sleep(.milliseconds(250)) } catch { return }
            self.sendActivityReport(isRetry: false)
        }
    }

    /// Renews the lease every 75 s while the app is active, in view and connected; nothing runs otherwise.
    func updateRenewal() {
        let wanted = activity.enabled && appActive && activity.visible && connection != nil && activity.refusedGeneration != state.generation
        if !wanted { activity.renewal?.cancel(); activity.renewal = nil; return }
        guard activity.renewal == nil else { return }
        let sleep = deps.sleep
        activity.renewal = Task {
            while !Task.isCancelled {
                do { try await sleep(ClientActivityState.renewInterval) } catch { return }
                self.sendActivityReport(isRetry: false)
            }
        }
    }

    /// fe47dec7ea: an environment that isn't connected gets no report; its next session reports on connect.
    func sendActivityReport(isRetry: Bool) {
        guard activity.enabled, let connection else { return }
        let generation = state.generation
        guard activity.refusedGeneration != generation else { return }
        let now = deps.now()
        let recent = activity.lastInteraction.map { now - $0 <= ClientActivityState.recentInteraction } ?? false
        let payload = ClientActivityState.report(
            environmentId: activity.environmentId, clientId: ClientActivityState.clientId(),
            visible: activity.visible, focused: appActive && activity.visible, recentlyInteracted: recent,
            scopes: activity.scopes, observedAt: Date())
        if isRetry, !activity.visible { return }
        let fingerprint = ClientActivityState.fingerprint(payload)
        if let last = activity.lastSent, last.generation == generation, last.fingerprint == fingerprint,
           now - last.at < ClientActivityState.unchangedSkip { return }
        if let flight = activity.inFlight, flight.generation == generation, flight.fingerprint == fingerprint { return }
        activity.retry?.cancel(); activity.retry = nil
        activity.lastSent = nil
        activity.inFlight = (generation, fingerprint)
        Task {
            let result: Result<JSONValue, Error>
            do {
                result = .success(try await withTimeout(ClientActivityState.reportTimeout) {
                    try await connection.request("server.reportClientActivity", payload: payload)
                })
            } catch { result = .failure(error) }
            self.activityReportFinished(generation: generation, fingerprint: fingerprint, sentAt: now,
                                        isRetry: isRetry, result: result)
        }
    }

    private func activityReportFinished(generation: Int, fingerprint: String, sentAt: ContinuousClock.Instant,
                                        isRetry: Bool, result: Result<JSONValue, Error>) {
        if activity.inFlight?.generation == generation, activity.inFlight?.fingerprint == fingerprint { activity.inFlight = nil }
        switch result {
        case .success:
            activity.lastSent = (generation, fingerprint, sentAt)
        case .failure(let error as RPCClientError) where !error.isTransport:
            // An older server refuses the unknown method; stay quiet until the next session.
            activity.refusedGeneration = generation
            updateRenewal()
        case .failure:
            // A timeout or a lost socket. One retry after 2 s while visible, as T3 does; a lost socket reports again
            // when the next session connects.
            guard !isRetry, activity.visible, generation == state.generation, connection != nil else { return }
            let sleep = deps.sleep
            activity.retry = Task {
                do { try await sleep(ClientActivityState.retryDelay) } catch { return }
                self.sendActivityReport(isRetry: true)
            }
        }
    }
}
