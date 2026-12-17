import Foundation

/// A saved remote environment (client-runtime connection/catalog.ts `BearerConnectionRegistration`
/// with its `alternateRoutes`, direct routes only). Everything here is safe on disk; each route's
/// bearer token lives in the Keychain under the route's connection id.
public struct EnvironmentRegistration: Codable, Sendable, Equatable, Identifiable {
    /// The descriptor's `environmentId`, the environment's identity. Never a URL.
    public var environmentId: String
    /// The descriptor's `label`, shown in hover text and badges.
    public var sshAlias: String?
    public var sshTarget: SshEnvironmentTarget?
    public var label: String
    /// The preferred route: the server's HTTP origin.
    public var httpBaseURL: URL
    /// More routes to the same environment, in preference order after `httpBaseURL`.
    public var alternateRoutes: [URL]
    /// The descriptor's `platform.machine`, for the sidebar glyph. Nil means `server`.
    public var machine: String?
    /// False keeps the registration and its token but never connects (T3's `disabledEnvironmentIds`).
    public var enabled: Bool
    public var createdAt: Date
    /// The T3 Connect route, when the machine was added from the signed-in account (T3's
    /// `RelayConnectionRegistration`, or a relay route on a paired machine).
    public var relay: RelayLink?
    /// Pinned on this device (T3's `pinnedEnvironmentIds`, connection/storage.ts:791-834): listed first under "Pinned".
    public var pinned = false

    public var id: String { environmentId }

    /// The relay route's place in `routes`: the tunnel origin, last. It has no Keychain token;
    /// `T3ConnectAuthorizer` mints a DPoP token for each connect.
    public var relayRoute: URL? { relay.flatMap { URL(string: $0.endpoint.httpBaseUrl) } }

    public func isRelayRoute(_ url: URL) -> Bool {
        relayRoute.map { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(url) } ?? false
    }

    /// Reached only through T3 Connect. Sign-out removes these (routes.ts:364-370).
    public var isRelayOnly: Bool { relay != nil && routes.allSatisfy(isRelayRoute) }

    /// `connectionRouteLabel`: "T3 Connect" for the relay route, else the direct route's label.
    /// An SSH environment's tunnel route reads `SSH user@hostname` (routes.ts:180-185).
    public func routeLabel(_ url: URL) -> String {
        if let sshTarget, url == httpBaseURL { return sshTarget.routeLabel }
        return isRelayRoute(url) ? "T3 Connect" : EnvironmentRoute.label(url)
    }

    /// Every route, preferred first (`connectionRoutes`).
    public var routes: [URL] {
        get { [httpBaseURL] + alternateRoutes }
        set {
            guard let first = newValue.first else { return }
            httpBaseURL = first
            alternateRoutes = Array(newValue.dropFirst())
        }
    }

    public init(environmentId: String, label: String, httpBaseURL: URL, alternateRoutes: [URL] = [], machine: String? = nil,
                enabled: Bool = true, createdAt: Date = Date()) {
        self.environmentId = environmentId
        self.label = label
        self.httpBaseURL = httpBaseURL
        self.alternateRoutes = alternateRoutes
        self.machine = machine
        self.enabled = enabled
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey { case environmentId, sshAlias, sshTarget, label, httpBaseURL, alternateRoutes, machine, enabled, createdAt, relay, pinned }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        environmentId = try c.decode(String.self, forKey: .environmentId)
        sshTarget = try c.decodeIfPresent(SshEnvironmentTarget.self, forKey: .sshTarget)
        sshAlias = try c.decodeIfPresent(String.self, forKey: .sshAlias)
        label = try c.decode(String.self, forKey: .label)
        httpBaseURL = try c.decode(URL.self, forKey: .httpBaseURL)
        alternateRoutes = try c.decodeIfPresent([URL].self, forKey: .alternateRoutes) ?? []
        machine = try c.decodeIfPresent(String.self, forKey: .machine)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        relay = try c.decodeIfPresent(RelayLink.self, forKey: .relay)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }
}

/// A machine's T3 Connect link: the account that listed it and the tunnel endpoint the relay reported.
/// Ids and URLs only; no token.
public struct RelayLink: Codable, Sendable, Equatable {
    /// The Clerk user id (the relay JWT `sub`). A different account signing in drops the route.
    public var accountId: String
    public var endpoint: RelayEndpoint

    public init(accountId: String, endpoint: RelayEndpoint) {
        self.accountId = accountId
        self.endpoint = endpoint
    }
}

/// The saved environments: one JSON document in Application Support (T3's `ConnectionCatalogDocument`,
/// docs/research/L-multi-environment.md 1.3) and one Keychain item per environment for its token.
/// The local environment is platform-managed like T3's primary and is never written here.
///
/// Calls block on file and Keychain I/O. A Keychain read can wait on an access prompt, so the app
/// calls this off the main thread.
public struct EnvironmentCatalog: Sendable {
    public let file: URL
    public let credentials: CredentialStore

    public static var defaultFile: URL {
        URL.applicationSupportDirectory.appending(path: "CandyWrapper/environments.json")
    }

    public init(file: URL = EnvironmentCatalog.defaultFile, credentials: CredentialStore = CredentialStore()) {
        self.file = file
        self.credentials = credentials
    }

    struct Document: Codable {
        static let currentVersion = 1
        var version = Document.currentVersion
        var environments: [EnvironmentRegistration] = []
        /// Ids removed on this device, so T3 Connect adoption doesn't save them again (storageDocument.ts
        /// `removedEnvironmentIds`). Optional, so older documents decode and an empty list stays out of the file.
        var removedEnvironmentIds: [String]?
    }

    private struct Header: Decodable { var version: Int }

    public enum CatalogError: Error, Equatable {
        /// A newer CandyWrapper wrote the document. This build reads it but never overwrites it.
        case newerVersion(Int)
    }

    /// Every mutation reads, changes and writes the document under this lock, so two at once (two quick
    /// "Add" clicks, sign-out racing a switch) can't lose a write. One lock for every catalog value.
    // ponytail: one process-wide lock for every file; per-file locks if tests or a second catalog contend
    private static let lock = NSLock()

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try body()
    }

    /// Registrations in the order they were added. A missing file is an empty catalog. A document that
    /// doesn't decode is moved aside, as T3 copies a corrupt one to `document:corrupt:<timestamp>`.
    /// A document from a newer version stays where it is (a downgrade must not wipe it).
    public func load() -> [EnvironmentRegistration] { locked { read() } }

    /// The ids removed on this device that T3 Connect adoption skips.
    public func removedIds() -> [String] { locked { readDocument().removedEnvironmentIds ?? [] } }

    private func read() -> [EnvironmentRegistration] { readDocument().environments }

    private func readDocument() -> Document {
        guard let data = try? Data(contentsOf: file) else { return Document() }
        if let header = try? JSONDecoder.catalog.decode(Header.self, from: data), header.version > Document.currentVersion {
            return (try? JSONDecoder.catalog.decode(Document.self, from: data)) ?? Document()
        }
        if let document = try? JSONDecoder.catalog.decode(Document.self, from: data) {
            return document
        }
        let aside = file.deletingLastPathComponent()
            .appending(path: file.deletingPathExtension().lastPathComponent + ".corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: file, to: aside)
        return Document()
    }

    /// Saves the token for the registration's route, then the registration, and returns what was saved.
    /// An id that is already saved keeps its place, switch and routes: the route joins them, or replaces
    /// the route with the same origin (registry.ts `register`, routes.ts `upsertRoute`).
    @discardableResult
    public func add(_ registration: EnvironmentRegistration, token: String, knownAddressOnly: Bool = false) throws -> EnvironmentRegistration {
        try locked {
            let route = registration.httpBaseURL
            var all = read()
            let removed = readDocument().removedEnvironmentIds
            if knownAddressOnly {
                try Pairing.assertKnownAddress(environmentId: registration.environmentId, route: route, saved: all)
            }
            try credentials.save(token: token, environmentId: EnvironmentRoute.connectionId(environmentId: registration.environmentId, route))
            var saved = registration
            if let i = all.firstIndex(where: { $0.environmentId == registration.environmentId }) {
                saved = all[i]
                if let target = registration.sshTarget {
                    // Each SSH connect forwards a new loopback port: the new tunnel replaces the old one and its token.
                    let old = saved.httpBaseURL, dropOld = saved.sshTarget != nil && old != route
                    if dropOld { try? credentials.delete(environmentId: EnvironmentRoute.connectionId(environmentId: saved.environmentId, old)) }
                    saved.routes = [route] + saved.routes.filter { $0 != route && !(dropOld && $0 == old) }
                    saved.sshTarget = target; saved.sshAlias = target.alias
                }
                saved.label = registration.label
                saved.machine = registration.machine ?? saved.machine
                saved.routes = EnvironmentRoute.upsert(route, into: saved.routes)
                all[i] = saved
            } else {
                all.append(saved)
            }
            // Registering by hand clears the removal record (storageDocument.ts `registerConnectionInCatalog`).
            try write(all, removed: removed?.filter { $0 != registration.environmentId })
            return saved
        }
    }

    /// Saves a machine from the T3 Connect account (`RelayConnectionRegistration`). A machine already
    /// saved over direct routes keeps them and gains the relay route last, as T3 ranks relay last
    /// (routes.ts:110-117). New machines start switched on.
    /// Adding a machine by hand clears its removal record.
    @discardableResult
    public func addRelay(_ record: RelayEnvironmentRecord, accountId: String, machine: String? = nil) throws -> EnvironmentRegistration {
        try locked {
            let document = readDocument()
            var all = document.environments
            let saved = try Self.upsertRelay(record, accountId: accountId, machine: machine, into: &all)
            try write(all, removed: document.removedEnvironmentIds?.filter { $0 != record.environmentId })
            return saved
        }
    }

    /// T3 Connect adoption (layer.ts `adoptDiscoveredEnvironments`, registry.ts:618-625): saves each listed
    /// machine that is compatible, not saved under any route, not removed on this device and not `skipping`
    /// (this device's own environment, which the account also lists). One write for the whole listing.
    /// Returns the registrations it saved, in listing order.
    public func adoptRelay(_ machines: [T3ConnectMachine], accountId: String, skipping: String?) throws -> [EnvironmentRegistration] {
        try locked {
            let document = readDocument()
            var all = document.environments
            let removed = Set(document.removedEnvironmentIds ?? [])
            var adopted: [EnvironmentRegistration] = []
            for m in machines where m.environmentId != skipping && m.availability != .checking && m.unsupportedReason == nil
                && !removed.contains(m.environmentId) && !all.contains(where: { $0.environmentId == m.environmentId }) {
                // One bad endpoint skips that machine only, as T3 logs and goes on.
                if let saved = try? Self.upsertRelay(m.record, accountId: accountId, machine: m.machine, into: &all) { adopted.append(saved) }
            }
            if !adopted.isEmpty { try write(all) }
            return adopted
        }
    }

    private static func upsertRelay(_ record: RelayEnvironmentRecord, accountId: String, machine: String?,
                                    into all: inout [EnvironmentRegistration]) throws -> EnvironmentRegistration {
        guard let tunnel = URL(string: record.endpoint.httpBaseUrl), tunnel.host != nil else {
            throw RelayError(.invalidResponse("Relay returned an environment without an endpoint."), action: .connect)
        }
        let link = RelayLink(accountId: accountId, endpoint: record.endpoint)
        var saved: EnvironmentRegistration
        if let i = all.firstIndex(where: { $0.environmentId == record.environmentId }) {
            saved = all[i]
            let direct = saved.routes.filter { !saved.isRelayRoute($0) && EnvironmentRoute.origin($0) != EnvironmentRoute.origin(tunnel) }
            saved.relay = link
            saved.routes = direct + [tunnel]
            saved.machine = machine ?? saved.machine
            all[i] = saved
        } else {
            saved = EnvironmentRegistration(environmentId: record.environmentId, label: record.label, httpBaseURL: tunnel, machine: machine)
            saved.relay = link
            all.append(saved)
        }
        return saved
    }

    /// Sign-out or an account switch (managedAuth.tsx:46-57): machines reached only through T3 Connect
    /// are forgotten, the rest lose their relay route. `keepingAccount` keeps the links of that account.
    /// Sign-out and a switch also forget the removal records, so the next listing adds every machine again
    /// (registry.ts:1181-1182). Returns the removed ids and the registrations that changed.
    @discardableResult
    public func removeRelay(keepingAccount: String? = nil) throws -> (removed: [String], updated: [EnvironmentRegistration]) {
        try locked {
            let document = readDocument()
            var removed: [String] = [], updated: [EnvironmentRegistration] = []
            var kept: [EnvironmentRegistration] = []
            for var r in document.environments {
                guard let link = r.relay, link.accountId != keepingAccount else { kept.append(r); continue }
                if r.isRelayOnly {
                    removed.append(r.environmentId)
                    continue
                }
                r.routes = r.routes.filter { !r.isRelayRoute($0) }
                r.relay = nil
                updated.append(r)
                kept.append(r)
            }
            let changed = !removed.isEmpty || !updated.isEmpty
            let forget = (keepingAccount == nil || changed) && document.removedEnvironmentIds != nil
            guard changed || forget else { return ([], []) }
            try write(kept, removed: forget ? [] : nil)
            return (removed, updated)
        }
    }

    /// Forgets the registration and every route's token, and records the removal so T3 Connect adoption
    /// leaves the machine out (storageDocument.ts `removeConnectionFromCatalog`). There is no server-side
    /// logout (protocol.md 4.7).
    public func remove(environmentId: String) throws {
        try locked {
            let document = readDocument()
            let routes = document.environments.first { $0.environmentId == environmentId }?.routes ?? []
            try write(document.environments.filter { $0.environmentId != environmentId },
                      removed: (document.removedEnvironmentIds ?? []).filter { $0 != environmentId } + [environmentId])
            for route in routes {
                try credentials.delete(environmentId: EnvironmentRoute.connectionId(environmentId: environmentId, route))
            }
        }
    }

    /// Drops one route and its token (registry.ts `removeRoute`). The last route goes with the
    /// environment through `remove`, so this refuses it.
    @discardableResult
    public func removeRoute(_ route: URL, environmentId: String) throws -> EnvironmentRegistration? {
        try locked {
            var all = read()
            guard let i = all.firstIndex(where: { $0.environmentId == environmentId }), all[i].routes.count > 1 else { return nil }
            let origin = EnvironmentRoute.origin(route)
            if all[i].isRelayRoute(route) { all[i].relay = nil }
            all[i].routes = all[i].routes.filter { EnvironmentRoute.origin($0) != origin }
            try write(all)
            try credentials.delete(environmentId: EnvironmentRoute.connectionId(environmentId: environmentId, route))
            return all[i]
        }
    }

    /// The dragged route order (registry.ts `reorderRoutes`). The same routes in a new order; anything
    /// else is refused. Tokens are keyed by route, so they stay.
    @discardableResult
    public func reorderRoutes(_ routes: [URL], environmentId: String) throws -> EnvironmentRegistration? {
        try locked {
            var all = read()
            guard let i = all.firstIndex(where: { $0.environmentId == environmentId }) else { return nil }
            let origins = { (urls: [URL]) in urls.map(EnvironmentRoute.origin) }
            guard Set(origins(routes)) == Set(origins(all[i].routes)), routes.count == all[i].routes.count else { return nil }
            all[i].routes = routes.compactMap { url in all[i].routes.first { EnvironmentRoute.origin($0) == EnvironmentRoute.origin(url) } }
            try write(all)
            return all[i]
        }
    }

    public func setEnabled(_ enabled: Bool, environmentId: String) throws {
        try locked {
            var all = read()
            guard let i = all.firstIndex(where: { $0.environmentId == environmentId }) else { return }
            all[i].enabled = enabled
            try write(all)
        }
    }

    public func setPinned(_ pinned: Bool, environmentId: String) throws {
        try locked {
            var all = read()
            guard let i = all.firstIndex(where: { $0.environmentId == environmentId }), all[i].pinned != pinned else { return }
            all[i].pinned = pinned
            try write(all)
        }
    }

    /// The server's new label after a rename, so the saved row and the sidebar show it before the next pairing.
    public func setLabel(_ label: String, environmentId: String) throws {
        try locked {
            var all = read()
            guard let i = all.firstIndex(where: { $0.environmentId == environmentId }), all[i].label != label else { return }
            all[i].label = label
            try write(all)
        }
    }

    /// The token for `route`, or for the preferred route.
    public func token(environmentId: String, route: URL? = nil) throws -> String? {
        guard let route = route ?? load().first(where: { $0.environmentId == environmentId })?.httpBaseURL else { return nil }
        return try credentials.load(environmentId: EnvironmentRoute.connectionId(environmentId: environmentId, route))
    }

    /// `removed` nil keeps the stored removal records.
    private func write(_ environments: [EnvironmentRegistration], removed: [String]? = nil) throws {
        let existing = try? Data(contentsOf: file)
        if let existing, let header = try? JSONDecoder.catalog.decode(Header.self, from: existing),
           header.version > Document.currentVersion {
            throw CatalogError.newerVersion(header.version)
        }
        let removed = removed ?? existing.flatMap { try? JSONDecoder.catalog.decode(Document.self, from: $0) }?.removedEnvironmentIds
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.catalog.encode(Document(environments: environments, removedEnvironmentIds: removed?.isEmpty == false ? removed : nil))
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

private extension JSONEncoder {
    static var catalog: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

private extension JSONDecoder {
    static var catalog: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
