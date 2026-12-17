import AppKit
import DesignSystem
import T3Client
import T3Protocol

/// Where a URL from an environment's output opens in the system browser (`useOpenInSystemBrowser`). The app sets it
/// to `PortForwardController.openInSystemBrowser`, so another machine's `localhost` opens through a forward.
@MainActor enum SystemBrowser {
    static var open: (_ url: URL, _ environmentId: String?) -> Void = { url, _ in NSWorkspace.shared.open(url) }
}

/// Forwarded ports (apps/web/src/state/portForwards.ts at 6316): who may forward, whether an environment runs on
/// this Mac, and the forwards the tunnel holds. The tunnel and the probes exist only once something asks.
@MainActor
final class PortForwardController {
    /// `ForwardLocality`: whether the environment runs on another machine.
    enum Locality { case remote, local, pending, unknown }

    private let environments: Environments
    private let config: (String) -> ServerProviderConfig?
    private let toasts: () -> ToastViewport?
    private(set) var forwards: [PortForward] = []
    /// Called when the forwards or a locality change, for the open palette.
    var onChange: (() -> Void)?
    /// The same, for the thread's servers card.
    var onServersChange: (() -> Void)?

    private var tunnelStorage: LoopbackTunnel?
    /// A probe's answer for one connection: each new connection probes anew (portForwards.ts:94-97).
    private var localities: [String: (generation: Int, value: Locality)] = [:]
    private var probes: [String: Task<Void, Never>] = [:]
    /// Media tickets are reused until shortly before they expire (previewTunnel.ts:14, 59-63).
    private var tickets: [String: (url: URL, route: URL, expires: Date)] = [:]
    /// The open palette keeps failed probes retrying (the atom stays mounted while it shows).
    private var retrying = false

    init(environments: Environments, config: @escaping (String) -> ServerProviderConfig?, toasts: @escaping () -> ToastViewport?) {
        self.environments = environments
        self.config = config
        self.toasts = toasts
        SystemBrowser.open = { [weak self] url, env in
            guard let self else { NSWorkspace.shared.open(url); return }
            Task { await self.openInSystemBrowser(url, environmentId: env) }
        }
    }

    private var tunnel: LoopbackTunnel {
        if let tunnelStorage { return tunnelStorage }
        let tunnel = LoopbackTunnel(access: { [weak self] env in await self?.tunnelURL(env) })
        tunnel.observe { [weak self] forwards in
            Task { @MainActor in
                self?.forwards = forwards
                self?.changed()
            }
        }
        tunnelStorage = tunnel
        return tunnel
    }

    /// The environment was removed: its forwards stop.
    func environmentRemoved(_ environmentId: String) {
        tickets[environmentId] = nil
        localities[environmentId] = nil
        probes.removeValue(forKey: environmentId)?.cancel()
        tunnelStorage?.stopForwards(environmentId: environmentId)
    }

    func stopAll() { tunnelStorage?.stopAll() }

    // MARK: Who may forward

    /// `tunnelsEnvironmentLoopback`: every environment but this app's own server is reached through the tunnel.
    func tunnelsLoopback(_ environmentId: String) -> Bool { environmentId != environments.primaryId }

    /// `canForwardPorts` with the connection and `terminal:operate` checks its callers add: connected, tunnelled,
    /// its server config read, the tunnel allowed there, and this session allowed to open it.
    func canForward(_ environmentId: String) -> Bool {
        guard tunnelsLoopback(environmentId), environments.connectedGenerations[environmentId] != nil,
              let config = config(environmentId), environments.canOperateTerminal(environmentId) else { return false }
        // `allowsPreviewTunnel` (contracts managedPolicy.ts:243-249).
        let setting = config.settings.raw["enablePreviewTunnel"]?.boolValue ?? true
        return setting && config.managedPolicy?["limits"]?["previewTunnel"]?.boolValue != false
    }

    /// The environments that may forward right now.
    var forwardable: [String] { environments.environmentIds.filter(canForward) }

    func label(_ environmentId: String) -> String { environments.label(environmentId) ?? environmentId }

    // MARK: Locality

    func locality(_ environmentId: String) -> Locality {
        guard let generation = environments.connectedGenerations[environmentId] else { return .unknown }
        if let known = localities[environmentId], known.generation == generation { return known.value }
        return probes[environmentId] != nil ? .pending : .unknown
    }

    /// Probes every forwardable environment not answered for its connection, and retries failures while the palette shows.
    func probeAll(retrying: Bool) {
        self.retrying = retrying
        for env in forwardable where locality(env) == .unknown { probe(env) }
    }

    /// One probe per connection, for the servers card; a failed one waits for the next connection, the palette or a link.
    func probeOnce(_ env: String) {
        if localities[env]?.generation != environments.connectedGenerations[env] { probe(env) }
    }

    private func changed() { onChange?(); onServersChange?() }

    private func probe(_ env: String, attempt: Int = 0) {
        guard let generation = environments.connectedGenerations[env], probes[env] == nil else { return }
        probes[env] = Task { [weak self] in
            // A probe can fail while the environment is briefly unreachable (a reconnect race): 1 s, 2 s, ... up to 30 s.
            if attempt > 0 { try? await Task.sleep(for: .seconds(min(30, 1 << min(attempt - 1, 5)))) }
            guard let self, !Task.isCancelled else { return }
            let shares = try? await self.tunnel.sharesLoopback(environmentId: env)
            guard !Task.isCancelled else { return }
            self.probes[env] = nil
            guard self.environments.connectedGenerations[env] == generation else { return }
            if let shares {
                self.localities[env] = (generation, shares ? .local : .remote)
                self.changed()
            } else {
                self.localities[env] = (generation, .unknown)
                if self.retrying { self.localities[env] = nil; self.probe(env, attempt: attempt + 1) }
            }
        }
    }

    /// The palette closed: failed probes stop retrying, answers stay.
    func stopRetrying() {
        retrying = false
        for (env, task) in probes where localities[env] == nil { task.cancel(); probes[env] = nil }
    }

    /// The answer for a link: the one known for this connection, else a probe now.
    private func resolveLocality(_ env: String) async -> Locality {
        let known = locality(env)
        if known == .local || known == .remote { return known }
        guard let generation = environments.connectedGenerations[env], let shares = try? await tunnel.sharesLoopback(environmentId: env) else { return .unknown }
        if environments.connectedGenerations[env] == generation { localities[env] = (generation, shares ? .local : .remote) }
        return shares ? .local : .remote
    }

    // MARK: Forwards

    func forward(_ env: String, port: Int) async throws -> PortForward {
        do { return try await tunnel.forward(environmentId: env, remotePort: port) }
        catch LoopbackTunnelError.sameMachine(let port) {
            if let generation = environments.connectedGenerations[env] { localities[env] = (generation, .local) }
            throw LoopbackTunnelError.sameMachine(port: port)
        }
    }

    func stop(_ forward: PortForward) { tunnelStorage?.stopForward(environmentId: forward.environmentId, remotePort: forward.remotePort) }

    func find(_ env: String, port: Int) -> PortForward? { forwards.first { $0.environmentId == env && $0.remotePort == port } }

    /// The palette's start action: a toast on success or failure (CommandPalettePortForwardItems.tsx:80-87).
    func start(_ env: String, port: Int) {
        Task {
            do {
                let forward = try await forward(env, port: port)
                toasts()?.show(ToastView(title: "Forwarded port \(port)", message: "Apps on this machine reach it at localhost:\(forward.localPort).", kind: .success))
            } catch {
                toasts()?.show(ToastView(title: "Could not forward port \(port)", message: Self.message(error), kind: .error))
            }
        }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "An error occurred."
    }

    // MARK: Links

    /// `useOpenInSystemBrowser` (apps/web/src/browser/useOpenInSystemBrowser.ts at 6316): this Mac's browser reaches
    /// another machine's loopback only through a forward, so those URLs open through one or not at all.
    func openInSystemBrowser(_ url: URL, environmentId: String?) async {
        guard let env = environmentId, let port = PortForward.loopbackWebPort(url), tunnelsLoopback(env) else {
            NSWorkspace.shared.open(url)
            return
        }
        let unreachable = "localhost:\(port) runs on another machine, and port forwarding isn't available for it right now."
        guard canForward(env) else { return fail("Unable to open in browser", unreachable) }
        switch await resolveLocality(env) {
        case .local: NSWorkspace.shared.open(url)
        case .remote:
            do {
                let forward = try await forward(env, port: port)
                if let local = forward.url(for: url.absoluteString) { NSWorkspace.shared.open(local) }
            } catch {
                fail("Could not forward port \(port)", Self.message(error))
            }
        case .pending, .unknown: fail("Could not forward port \(port)", LoopbackTunnelError.unavailable.errorDescription ?? unreachable)
        }
    }

    private func fail(_ title: String, _ message: String) {
        toasts()?.show(ToastView(title: title, message: message, kind: .error))
    }

    // MARK: Tunnel access

    /// The environment's `/api/preview/tunnel` with a media ticket (`createPreviewTunnelUrlReader`), or nil while it
    /// isn't connected. The URL holds the ticket, so it is never logged.
    private func tunnelURL(_ env: String) async -> URL? {
        guard environments.connectedGenerations[env] != nil, let shell = environments.session(env) else { return nil }
        let http = shell.http, token = shell.token
        // A route switch mints for the route in use.
        if let cached = tickets[env], cached.route == http.baseURL, cached.expires.timeIntervalSinceNow > 30 { return cached.url }
        guard let ticket = try? await http.webSocketTicket(token: token),
              var c = URLComponents(url: http.baseURL.appending(path: "api/preview/tunnel"), resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.queryItems = [URLQueryItem(name: "wsTicket", value: ticket.ticket)]
        guard let url = c.url else { return nil }
        let expires = T3Timestamp(ticket.expiresAt).date ?? Date().addingTimeInterval(60)
        tickets[env] = (url, http.baseURL, expires)
        return url
    }
}
