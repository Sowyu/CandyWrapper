import Foundation

/// Route choice for an environment with several routes, as T3 makes it on every attempt and while connected on a
/// fallback (client-runtime connection/driver.ts:83-130, supervisor.ts:74-81, 176-185, 414-475).
public enum RouteCheck {
    public struct Outcome: Sendable, Equatable {
        /// The first route in preference order whose check passed.
        public var first: URL?
        /// Routes whose check failed before the answer was known. Later routes were cancelled, so they aren't here.
        public var silent: [URL]
    }

    /// How long a route's check may stay unanswered before the routes after it get their turn: T3's
    /// ROUTE_CHECK_HEAD_START_MS (client-runtime connection/driver.ts:65, 95-133). A LAN address on another network
    /// usually doesn't refuse, it just never answers, so without this every connect away from home waited out the
    /// whole 2.5 s check before it tried the tunnel.
    public static let headStart: Duration = .milliseconds(500)

    /// Checks every route at once and returns the first, in preference order, whose check passes: a dead LAN address
    /// ahead of a working tunnel costs one check timeout, not one per route. Within `headStart` a route waits for every
    /// tier ahead of it; after it, a route still being checked is passed over and the first that passed wins.
    ///
    /// A tier is a run of routes of one `kind`, such as a work and a home LAN address, and they race: the first of
    /// them to answer wins without waiting on a silent peer. `prioritized`, the remembered or switch-target route,
    /// is a tier of its own (driver.ts `connectOverRoutes` at 6347, #57086).
    public static func check(_ routes: [URL], kind: ((URL) -> Int)? = nil, prioritized: URL? = nil,
                             headStart: Duration = RouteCheck.headStart,
                             check: @escaping @Sendable (URL) async -> Bool) async -> Outcome {
        guard !routes.isEmpty else { return Outcome(first: nil, silent: []) }
        var tiers: [Range<Int>] = []
        for i in routes.indices {
            if let kind, let last = tiers.last, kind(routes[i]) == kind(routes[i - 1]),
               routes[i] != prioritized, routes[i - 1] != prioritized {
                tiers[tiers.count - 1] = last.lowerBound..<(i + 1)
            } else {
                tiers.append(i..<(i + 1))
            }
        }
        return await withTaskGroup(of: (Int, Bool)?.self) { group in
            for (index, route) in routes.enumerated() { group.addTask { (index, await check(route)) } }
            // nil marks the end of the head start.
            group.addTask { try? await Task.sleep(for: headStart); return nil }
            var results = [Bool?](repeating: nil, count: routes.count)
            var headStartOver = false
            func silent() -> [URL] { results.enumerated().compactMap { $0.element == false ? routes[$0.offset] : nil } }
            func winner() -> Int? {
                if headStartOver { return results.firstIndex(of: true) }
                // A route that passed in the earliest tier whose earlier tiers all failed. It runs after every
                // answer, so the first route of a tier to pass is the only one that has.
                for tier in tiers {
                    if let i = tier.first(where: { results[$0] == true }) { return i }
                    if tier.contains(where: { results[$0] == nil }) { return nil }
                }
                return nil
            }
            for await event in group {
                if let (index, answered) = event { results[index] = answered } else { headStartOver = true }
                if let i = winner() { group.cancelAll(); return Outcome(first: routes[i], silent: silent()) }
                if !results.contains(nil) { break }
            }
            group.cancelAll()
            return Outcome(first: nil, silent: silent())
        }
    }

    /// The routes ahead of `current` worth checking now, best first. Empty when `current` is the preferred route.
    public static func better(than current: URL, in routes: [URL], skipping: (URL) -> Bool) -> [URL] {
        guard let index = routes.firstIndex(where: { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(current) }) else { return [] }
        return routes[..<index].filter { !skipping($0) }
    }
}

/// Routes that stayed silent or failed right after a switch, skipped for a while so a dead LAN address isn't checked
/// on every signal and a flaky one can't bounce the connection (supervisor.ts:74-81, 176-185, 1050-1060).
public struct RouteBackoff: Sendable {
    /// T3 checks a silent route half as often each time, from 2 minutes up to 30.
    public static let silentBase: TimeInterval = 60
    public static let silentMax: TimeInterval = 1_800
    /// A better route that answered its check but failed to connect.
    public static let switchCooldown: TimeInterval = 300

    private var silent: [String: (failures: Int, until: Date)] = [:]
    private var cooldown: [String: Date] = [:]

    public init() {}

    public func skips(_ route: URL, now: Date = Date()) -> Bool {
        let key = EnvironmentRoute.origin(route)
        return (silent[key]?.until ?? .distantPast) > now || (cooldown[key] ?? .distantPast) > now
    }

    public mutating func silent(_ route: URL, now: Date = Date()) {
        let key = EnvironmentRoute.origin(route)
        let failures = (silent[key]?.failures ?? 0) + 1
        silent[key] = (failures, now + min(Self.silentMax, Self.silentBase * pow(2, Double(failures))))
    }

    public mutating func answered(_ route: URL) { silent[EnvironmentRoute.origin(route)] = nil }

    public mutating func switchFailed(_ route: URL, now: Date = Date()) {
        cooldown[EnvironmentRoute.origin(route)] = now + Self.switchCooldown
    }

    /// Another network: a silent route may answer now (supervisor.ts:1340, `forgetSilentRoutes`).
    public mutating func networkChanged() { silent = [:] }
}

/// The route an environment connected on last, tried first on the next cold start (supervisor.ts `startupRouteId`
/// at 6347, #57086). It is kept with the route list it came from, so a reordered or edited list forgets it.
public enum LastConnectedRoute {
    static func key(_ environmentId: String) -> String { "lastConnectedRoute." + environmentId }
    static func signature(_ routes: [URL]) -> String { routes.map(EnvironmentRoute.origin).joined(separator: " ") }

    public static func recall(_ registration: EnvironmentRegistration, defaults: UserDefaults = .standard) -> URL? {
        guard let saved = defaults.dictionary(forKey: key(registration.environmentId)) as? [String: String],
              saved["routes"] == signature(registration.routes), let origin = saved["route"] else { return nil }
        return registration.routes.first { EnvironmentRoute.origin($0) == origin }
    }

    public static func remember(_ route: URL, _ registration: EnvironmentRegistration, defaults: UserDefaults = .standard) {
        let value = ["route": EnvironmentRoute.origin(route), "routes": signature(registration.routes)]
        guard defaults.dictionary(forKey: key(registration.environmentId)) as? [String: String] != value else { return }
        defaults.set(value, forKey: key(registration.environmentId))
    }
}
