import Foundation
import T3Protocol

/// Marks the open thread visited, as ChatView's visit effect does (apps/web/src/components/ChatView.tsx:2938-3000).
/// A visit clears the row's unread (Done) and wake marks, never its run status. Servers with visit tracking
/// (`lastVisitedAt` present on the shell) get a `thread.visit` command; older ones keep a local watermark.
///
/// 6316 sends a mid-turn visit at most once a minute and retries a failed one after 10 s (63e3dfc951 #48483,
/// packages/client-runtime/src/state/threadVisits.ts:13-14, 190-305). Each visit is a command whose event bumps the
/// thread's shell row for every client, so a watched streaming thread sent six a minute before.
public struct ThreadVisitTracker: Sendable {
    /// `VISIT_DISPATCH_THROTTLE_MS` (threadVisits.ts:13).
    public static let throttleMs: Int64 = 60_000
    /// `VISIT_RETRY_THROTTLE_MS` (threadVisits.ts:14).
    public static let retryThrottleMs: Int64 = 10_000

    public enum Decision: Equatable, Sendable {
        case none
        /// `markThreadVisited`: the local watermark moves to the thread's `updatedAt`.
        case local(T3Timestamp)
        /// Send `thread.visit` with this watermark after `delayMs` (0 sends now).
        case dispatch(T3Timestamp, delayMs: Int64)
    }

    private var lastDispatchedKey: String?
    /// The watermark of the last dispatch, for the wake test.
    private var lastDispatchedMs: Int64?
    private var lastDispatchAtMs: Int64?
    private var lastDispatchRoute: String?
    /// The last dispatch failed; the next decision for its route retries on the shorter throttle.
    private var retryPending = false

    public init() {}

    /// What to do for the open thread's shell. `routeKey` is the scoped thread id. `wokeAt` is the thread's wake
    /// (`SidebarModel.threadWokeAt`): a wake later than the shell's `updatedAt` is the watermark instead, and an unseen
    /// one sends at once (`wakeAwareVisitShell`, ThreadVisitWatermark.tsx:20-38; threadVisits.ts:198-201, 284-296).
    public mutating func decide(_ shell: ThreadShell, routeKey: String, local: T3Timestamp?, nowMs: Int64,
                                wokeAt: T3Timestamp? = nil) -> Decision {
        guard let shellUpdated = shell.updatedAt.epochMs else { return .none }
        let woke = wokeAt?.epochMs
        let wakeIsLatest = woke.map { $0 > shellUpdated } ?? false
        let watermark = wakeIsLatest ? wokeAt ?? shell.updatedAt : shell.updatedAt
        let updated = wakeIsLatest ? woke ?? shellUpdated : shellUpdated
        let visited = SidebarModel.resolveThreadLastVisitedAt(server: shell.lastVisitedAt, local: local)?.epochMs
        let sameRoute = lastDispatchRoute == routeKey
        if let visited, visited >= updated {
            // Already seen, so a later mark-unread stays even though no visit went out for this watermark
            // (threadVisits.ts:174-179 at 4928, #29814).
            if !shell.lastVisitedAt.isAbsent {
                lastDispatchedKey = Self.key(routeKey, watermark)
                if sameRoute, (lastDispatchedMs ?? .min) < updated { lastDispatchedMs = updated }
            }
            return .none
        }
        guard !shell.lastVisitedAt.isAbsent else { return .local(watermark) }
        let retrying = retryPending && sameRoute
        // Dedupe per watermark: the effect re-runs before the command's echo lands, and a mark-unread on the
        // open thread stays until new activity lands or the thread is reopened.
        guard retrying || lastDispatchedKey != Self.key(routeKey, watermark) else { return .none }
        let elapsed = sameRoute ? lastDispatchAtMs.map { nowMs - $0 } ?? Self.throttleMs : Self.throttleMs
        if retrying { return .dispatch(watermark, delayMs: max(0, Self.retryThrottleMs - elapsed)) }
        // An unseen completion or wake publishes at once; mid-turn bumps ride a trailing throttle.
        let completed = SidebarModel.presentLatestRun(shell)?.completedAt?.epochMs
        let unseenCompletion = completed.map { c in visited.map { c > $0 } ?? true } ?? false
        // A sent wake visit covers the wake before its echo lands, so streaming in that window stays throttled.
        let wakeSeen = max(visited ?? .min, sameRoute ? lastDispatchedMs ?? .min : .min)
        let unseenWake = woke.map { $0 > wakeSeen } ?? false
        return .dispatch(watermark, delayMs: unseenCompletion || unseenWake || elapsed >= Self.throttleMs ? 0 : Self.throttleMs - elapsed)
    }

    /// The command went out for this watermark (the shell's `updatedAt`, or the wake `decide` returned).
    public mutating func didDispatch(_ shell: ThreadShell, routeKey: String, nowMs: Int64, watermark: T3Timestamp? = nil) {
        let watermark = watermark ?? shell.updatedAt
        lastDispatchedKey = Self.key(routeKey, watermark)
        lastDispatchedMs = watermark.epochMs
        lastDispatchAtMs = nowMs
        lastDispatchRoute = routeKey
        retryPending = false
    }

    /// The server refused the visit or the connection dropped. Nothing is scheduled: the next shell change of the
    /// route, a reconnect's included, sends it again after `retryThrottleMs`, so a dead connection isn't polled.
    public mutating func didFail(routeKey: String) {
        if lastDispatchRoute == routeKey { retryPending = true }
    }

    /// A new route starts an independent tracker (T3 3814 ThreadVisitWatermark.tsx:9-20).
    public mutating func reset() {
        lastDispatchedKey = nil
        lastDispatchedMs = nil
        lastDispatchAtMs = nil
        lastDispatchRoute = nil
        retryPending = false
    }

    private static func key(_ routeKey: String, _ watermark: T3Timestamp) -> String { "\(routeKey):\(watermark.raw)" }
}

extension ThreadCommands {
    /// `visitThread` (packages/client-runtime/src/operations/commands.ts:539-548). `opened` says the user opened
    /// the thread, and `searchQuery` is the palette query that picked it (orchestrationV2.ts:2843-2852). Servers
    /// before Nightly 3669 ignore both, so callers send them only to a server whose shells carry `opens`.
    public static func visit(_ threadId: ThreadId, visitedAt: T3Timestamp, opened: Bool = false, searchQuery: String? = nil,
                             commandId: String = newCommandId()) -> JSONValue {
        var fields: [String: JSONValue] = ["visitedAt": .string(visitedAt.raw)]
        if opened { fields["opened"] = .bool(true) }
        if let searchQuery, !searchQuery.isEmpty { fields["searchQuery"] = .string(searchQuery) }
        return command("thread.visit", threadId, commandId, fields)
    }
}
