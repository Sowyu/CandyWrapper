import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import T3Protocol

/// How this client names itself to the server (protocol.md 2.2). Attribution only.
public struct ClientIdentity: Sendable, Equatable {
    public var label: String
    public var appVersion: String
    /// `direct`, `ssh` or `relay`.
    public var connectionMethod: String
    /// `AuthClientMetadataDeviceType`: the app is `desktop`, the helper `bot`.
    public var deviceType: String
    /// `clientOs`: `macOS`, `Linux`, ...
    public var os: String

    public init(label: String = "CandyWrapper", appVersion: String, connectionMethod: String = "direct", deviceType: String = "desktop", os: String = "macOS") {
        self.label = label
        // The server drops values over 64 characters.
        self.appVersion = String(appVersion.prefix(64))
        self.connectionMethod = connectionMethod
        self.deviceType = deviceType
        self.os = os
    }
}

public enum EnvironmentHTTPError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Non-2xx. `body` is the tagged error when the server sent one (an empty 400 has none).
    case status(Int, EnvironmentHTTPErrorBody?)
    case network(String)
    case timedOut
    case invalidResponse(String)

    public var description: String {
        switch self {
        case .status(let code, let body): "HTTP \(code)" + (body.map { " \($0.tag) \($0.reason ?? $0.message ?? "")" } ?? "")
        case .network(let m): "Network error: \(m)"
        case .timedOut: "The environment did not respond."
        case .invalidResponse(let m): "Invalid response: \(m)"
        }
    }
}

/// Bearer HTTP calls to one environment (protocol.md 4 and 5). Tokens never appear in logs or URLs.
public struct EnvironmentHTTP: Sendable {
    /// The origin calls go to. A relay environment's follows `currentBaseURL`, shared by every copy of this value.
    public var baseURL: URL { base.value }
    private let base: BaseBox
    private let sessions: SessionBox
    private var session: URLSession { sessions.value }
    /// Asked before each call that carries a token, when set. A T3 Connect tunnel's endpoint can change between
    /// tokens, and T3 replaces a relay target's base with the current one before it builds and signs a request
    /// (client-runtime environmentHttpAuth.ts:155-177, audit TR-1). The answer also becomes `baseURL`.
    public var currentBaseURL: (@Sendable () async throws -> URL)?
    /// T3's auth request timeout (authorization/remote.ts:25).
    public var timeout: TimeInterval = 10
    /// Headers for an authenticated request, used instead of `Bearer <token>` when set. T3 Connect
    /// sets it to `Authorization: DPoP <token>` plus a proof for that method and URL. After a 401,
    /// `send` asks once more with `rejected` set to the refused token, then retries.
    public var authorize: (@Sendable (_ method: String, _ url: URL, _ rejected: String?) async throws -> [String: String])?

    /// Cookie-free ephemeral session. A cookie would beat the Authorization header (protocol.md 4.2).
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    public init(baseURL: URL, session: URLSession = EnvironmentHTTP.defaultSession) {
        base = BaseBox(baseURL)
        sessions = SessionBox(session)
    }

    /// The session every copy of this value shares, swapped by `resetConnections`.
    private final class SessionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: URLSession
        /// Made by `replace`, so this box may invalidate it. The shared default session is never invalidated.
        private var owned = false
        init(_ session: URLSession) { current = session }
        var value: URLSession { lock.withLock { current } }
        func replace() {
            let (old, wasOwned): (URLSession, Bool) = lock.withLock {
                let old = (current, owned)
                current = URLSession(configuration: current.configuration)
                owned = true
                return old
            }
            // Calls already running on the old session finish there.
            if wasOwned { old.finishTasksAndInvalidate() }
        }
    }

    private final class BaseBox: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL
        init(_ url: URL) { self.url = url }
        var value: URL {
            get { lock.withLock { url } }
            set { lock.withLock { url = newValue } }
        }
    }

    /// Moves `baseURL` to the current relay endpoint, for links built without a call, like signed asset URLs.
    /// Call it when a session connects. Does nothing without `currentBaseURL` or when the endpoint can't be read.
    public func refreshBaseURL() async {
        if let url = try? await currentBaseURL?() { base.value = url }
    }

    /// The base for a call with `token`: the current relay endpoint when there is one.
    private func resolvedBase(token: String?) async throws -> URL {
        guard token != nil, let currentBaseURL else { return baseURL }
        let url = try await currentBaseURL()
        base.value = url
        return url
    }

    /// Moves this environment's calls to a new session, so the next call opens a new connection. After a socket died
    /// without a close, the keep-alive connections to the same host are usually dead too, and a call on one waits out
    /// its whole timeout (T3 handles the same case with LONG_RESUME_PROBE_TIMEOUT, connection/supervisor.ts:60-62).
    /// `URLSession.reset` doesn't help: a pooled connection that never failed is reused after it.
    public func resetConnections() {
        sessions.replace()
    }


    /// `GET /.well-known/t3/environment`, no auth.
    public func descriptor() async throws -> EnvironmentDescriptor {
        try await send("GET", ".well-known/t3/environment", token: nil, as: EnvironmentDescriptor.self)
    }

    /// A restarting server's database upgrade step, from the 503 it answers until it serves
    /// (`rejectRequestsUntilServing`, httpResponseErrorGuard.ts:113-135 at 6360). Nil for any other answer.
    public func startupMigration() async -> DatabaseMigrationProgress? {
        var request = URLRequest(url: baseURL.appending(path: ".well-known/t3/environment"), timeoutInterval: min(timeout, 2.5))
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 503 else { return nil }
        return DatabaseMigrationProgress.fromStartupStatus(data)
    }

    /// `POST /oauth/token`: redeems a pairing code for a bearer token. Form encoded.
    public func exchangeToken(_ request: TokenExchangeRequest) async throws -> AccessTokenResult {
        try await send("POST", "oauth/token", token: nil, body: request.formBody,
                       contentType: "application/x-www-form-urlencoded", as: AccessTokenResult.self)
    }

    /// Pairs with a one-time code: checks the descriptor's protocol version first (protocol.md 1.2).
    public func pair(code: String, identity: ClientIdentity) async throws -> (EnvironmentDescriptor, AccessTokenResult) {
        let descriptor = try await descriptor()
        guard descriptor.isCompatible else {
            throw EnvironmentHTTPError.invalidResponse("orchestration protocol \(descriptor.protocolVersion) is not supported")
        }
        let token = try await exchangeToken(TokenExchangeRequest(subjectToken: code, clientLabel: identity.label,
                                                                 clientDeviceType: identity.deviceType, clientOS: identity.os))
        return (descriptor, token)
    }

    /// `GET /api/auth/session`. Never 401; unauthenticated callers get `authenticated: false`.
    public func session(token: String?) async throws -> AuthSessionState {
        // A timeout says nothing about grants (client-runtime/src/state/session.ts:39-75, 3814).
        var request = self
        request.timeout = max(0.001, min(timeout, 60))
        while true {
            try Task.checkCancellation()
            do {
                return try await request.send("GET", "api/auth/session", token: token, as: AuthSessionState.self)
            } catch EnvironmentHTTPError.timedOut where request.timeout < 60 {
                request.timeout = min(request.timeout * 2, 60)
            }
        }
    }

    /// `POST /api/auth/websocket-ticket`. Mint a fresh one for every connection attempt.
    public func webSocketTicket(token: String) async throws -> WebSocketTicket {
        try await send("POST", "api/auth/websocket-ticket", token: token, as: WebSocketTicket.self)
    }

    /// Authenticated GET of a typed route, for example `api/orchestration/shell`.
    public func get<T: Decodable>(_ path: String, token: String, as type: T.Type) async throws -> T {
        try await send("GET", path, token: token, as: T.self)
    }

    /// Authenticated JSON POST of a typed route. A nil body sends none.
    public func post<B: Encodable, T: Decodable>(_ path: String, _ body: B?, token: String, as type: T.Type) async throws -> T {
        let data = try body.map { try JSONEncoder().encode($0) }
        return try await send("POST", path, token: token, body: data, contentType: data == nil ? nil : "application/json", as: T.self)
    }

    /// Authenticated request with a raw body, for routes like `api/voice/transcribe` that take bytes. An empty
    /// reply (204) reads as null.
    public func send(_ method: String, _ path: String, body: Data?, contentType: String?, token: String) async throws -> JSONValue {
        try await send(method, path, token: token, body: body, contentType: contentType, as: JSONValue.self)
    }

    // MARK: Host access (Settings > Connections)

    /// `GET /api/connect/link-state` (needs `relay:read`).
    public func cloudLinkState(token: String) async throws -> CloudLinkState {
        try await get("api/connect/link-state", token: token, as: CloudLinkState.self)
    }

    /// `POST /api/connect/reachability` (environmentHttp.ts:1010-1015): the server checks its T3 Connect
    /// tunnel now and answers with the result, which the next link state also reports.
    public func checkReachability(token: String) async throws -> ConnectReachability {
        try await post("api/connect/reachability", Optional<JSONValue>.none, token: token, as: ConnectReachability.self)
    }

    /// `POST /api/connect/preferences` (needs `relay:write`). The server applies it itself.
    public func setCloudPreferences(_ request: CloudPreferencesRequest, token: String) async throws -> CloudLinkState {
        try await post("api/connect/preferences", request, token: token, as: CloudLinkState.self)
    }

    /// `POST /api/auth/pairing-token`: a one-time pairing credential. Only this reply carries the secret.
    public func createPairingCredential(_ request: PairingCredentialRequest, token: String) async throws -> PairingCredentialResult {
        try await post("api/auth/pairing-token", request, token: token, as: PairingCredentialResult.self)
    }

    /// `POST /api/auth/pairing-links/revoke {id}`.
    public func revokePairingLink(id: String, token: String) async throws {
        _ = try await post("api/auth/pairing-links/revoke", ["id": id], token: token, as: JSONValue.self)
    }

    /// `POST /api/auth/clients/revoke {sessionId}`.
    public func revokeClient(sessionId: String, token: String) async throws {
        _ = try await post("api/auth/clients/revoke", ["sessionId": sessionId], token: token, as: JSONValue.self)
    }

    /// `POST /api/auth/connect-devices/approve {pairingLinkId}` (4928 environmentHttp.ts:653-659).
    public func approveConnectDevice(pairingLinkId: String, token: String) async throws {
        _ = try await post("api/auth/connect-devices/approve", ["pairingLinkId": pairingLinkId], token: token, as: JSONValue.self)
    }

    /// `POST /api/auth/connect-devices/revoke {proofKeyThumbprint}` (environmentHttp.ts:661-667).
    public func revokeConnectDevice(proofKeyThumbprint: String, token: String) async throws {
        _ = try await post("api/auth/connect-devices/revoke", ["proofKeyThumbprint": proofKeyThumbprint], token: token, as: JSONValue.self)
    }

    /// `POST /api/auth/clients/revoke-others`, the count of revoked sessions.
    public func revokeOtherClients(token: String) async throws -> Int {
        try await post("api/auth/clients/revoke-others", String?.none, token: token, as: RevokeOthersResult.self).revokedCount
    }

    #if canImport(Darwin)
    /// GET of a signed asset URL from `assets.createUrl` (`/api/assets/<token>/<name>`, protocol.md 5).
    /// The signed path is the credential. Bodies over `maxBytes` are refused, like T3's `readBounded`.
    public func asset(_ relativeURL: String, token: String?, maxBytes: Int) async throws -> Data {
        guard let url = URL(string: relativeURL, relativeTo: try await resolvedBase(token: token))?.absoluteURL else {
            throw EnvironmentHTTPError.invalidResponse("asset URL \(relativeURL)")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        if let token { try await setAuthorization(&request, token: token) }
        let tooLarge = EnvironmentHTTPError.invalidResponse("asset larger than \(maxBytes) bytes")
        do {
            // Bounded while it streams, as `readBounded` does (projectFaviconCache.ts:51-74): a declared or
            // running size over the limit stops the download instead of buffering it whole.
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw EnvironmentHTTPError.invalidResponse("not HTTP") }
            guard (200..<300).contains(http.statusCode) else { throw EnvironmentHTTPError.status(http.statusCode, nil) }
            if http.expectedContentLength > Int64(maxBytes) { bytes.task.cancel(); throw tooLarge }
            var data = Data()
            if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
            for try await byte in bytes {
                guard data.count < maxBytes else { bytes.task.cancel(); throw tooLarge }
                data.append(byte)
            }
            return data
        } catch let e as EnvironmentHTTPError {
            throw e
        } catch let e as URLError where e.code == .timedOut {
            throw EnvironmentHTTPError.timedOut
        } catch {
            throw EnvironmentHTTPError.network(error.localizedDescription)
        }
    }
    #endif

    /// `ws(s)://host/ws?wsTicket=...&client...&orchestrationProtocol=2`, in the official order
    /// (authorization/remote.ts:40-84, compatibility.ts:38-42).
    public func webSocketURL(ticket: String, identity: ClientIdentity) -> URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.path = "/ws"
        c.queryItems = [
            URLQueryItem(name: "wsTicket", value: ticket),
            URLQueryItem(name: "clientSurface", value: "desktop"),
            URLQueryItem(name: "clientAppVersion", value: identity.appVersion),
            URLQueryItem(name: "clientDeviceType", value: identity.deviceType),
            URLQueryItem(name: "clientOs", value: identity.os),
            URLQueryItem(name: "connectionMethod", value: identity.connectionMethod),
            URLQueryItem(name: "orchestrationProtocol", value: String(T3Protocol.orchestrationProtocolVersion)),
            // Large frames arrive in parts on 4928 servers; older ones ignore it (rpc/session.ts:250, ws.ts frameParts).
            URLQueryItem(name: "frameParts", value: "1"),
            // One Ack frees up to four chunks once the server advertises `wsAckWindow` (session.ts:428-429 at 6316).
            URLQueryItem(name: "ackWindow", value: String(RPCConnection.maxAckWindow)),
        ]
        if let caps = T3Protocol.clientCapabilitiesQueryItem { c.queryItems?.append(URLQueryItem(name: caps.name, value: caps.value)) }
        // URLComponents leaves `+` alone in queries; the ticket is base64url so it has none.
        return c.url!
    }

    private func setAuthorization(_ request: inout URLRequest, token: String, rejected: String? = nil) async throws {
        guard let authorize, let url = request.url else {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            return
        }
        for (name, value) in try await authorize(request.httpMethod ?? "GET", url, rejected) { request.setValue(value, forHTTPHeaderField: name) }
    }

    private func send<T: Decodable>(_ method: String, _ path: String, token: String?, body: Data? = nil,
                                    contentType: String? = nil, as: T.Type) async throws -> T {
        func request(_ base: URL) -> URLRequest {
            // `appending(path:)` would escape a query's `?`, so a path like `ThreadHistoryRequest.path` keeps its query apart.
            let parts = path.split(separator: "?", maxSplits: 1)
            var url = base.appending(path: String(parts.first ?? ""))
            if parts.count == 2, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                c.percentEncodedQuery = String(parts[1])
                url = c.url ?? url
            }
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = method
            request.httpShouldHandleCookies = false
            // Required on /api/orchestration/*, ignored elsewhere (protocol.md 1.2).
            request.setValue(String(T3Protocol.orchestrationProtocolVersion), forHTTPHeaderField: "x-t3-orchestration-protocol")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            request.httpBody = body
            return request
        }
        var first = request(try await resolvedBase(token: token))
        if let token { try await setAuthorization(&first, token: token) }
        do {
            return try await perform(first, as: T.self)
        } catch EnvironmentHTTPError.status(401, _) where authorize != nil && token != nil {
            // The DPoP token was refused: once more with a fresh one (environmentHttpAuth.ts:148-207). The fresh token
            // can belong to another tunnel, so the retry is rebuilt on its origin before it is signed.
            let sent = first.value(forHTTPHeaderField: "Authorization")?.split(separator: " ").last.map(String.init)
            var renewed = first
            try await setAuthorization(&renewed, token: token!, rejected: sent)
            guard currentBaseURL != nil else { return try await perform(renewed, as: T.self) }
            var retry = request(try await resolvedBase(token: token))
            try await setAuthorization(&retry, token: token!)
            return try await perform(retry, as: T.self)
        }
    }

    private func perform<T: Decodable>(_ request: URLRequest, as: T.Type) async throws -> T {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError where e.code == .timedOut {
            throw EnvironmentHTTPError.timedOut
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw EnvironmentHTTPError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw EnvironmentHTTPError.invalidResponse("not HTTP") }
        guard (200..<300).contains(http.statusCode) else {
            throw EnvironmentHTTPError.status(http.statusCode, try? JSONDecoder().decode(EnvironmentHTTPErrorBody.self, from: data))
        }
        if data.isEmpty, let empty = JSONValue.null as? T { return empty }
        do {
            return try JSONValue(parsing: data).decode(as: T.self)
        } catch {
            throw EnvironmentHTTPError.invalidResponse("\(T.self): \(error)")
        }
    }
}
