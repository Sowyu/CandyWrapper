import Darwin
import Foundation
import Network
import T3Protocol

/// A port of another environment that apps on this Mac reach at `localhost:localPort` (`DesktopPortForward`).
public struct PortForward: Sendable, Hashable {
    public var environmentId: String
    public var remotePort: Int
    public var localPort: Int
    public init(environmentId: String, remotePort: Int, localPort: Int) {
        self.environmentId = environmentId; self.remotePort = remotePort; self.localPort = localPort
    }

    /// `forwardedUrl`: `url` with its host and port moved to the forward's end on this machine.
    public func url(for url: String? = nil) -> URL? {
        var c = URLComponents(string: url ?? "http://localhost/") ?? URLComponents(string: "http://localhost/")!
        c.host = "localhost"
        c.port = localPort
        if c.path.isEmpty { c.path = "/" }
        return c.url
    }

    /// `loopbackWebPort`: the port of an http(s) URL on a loopback or wildcard host, nil for any other URL.
    public static func loopbackWebPort(_ url: URL) -> Int? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return nil }
        guard PreviewURL.isLoopbackHost(host) || ["::", "[::]"].contains(host) || host.hasSuffix(".localhost") else { return nil }
        return url.port ?? (scheme == "https" ? 443 : 80)
    }
}

public enum LoopbackTunnelError: Error, Equatable, LocalizedError {
    /// `LoopbackTunnelSameMachineError`.
    case sameMachine(port: Int)
    /// `LoopbackTunnelUnavailableError`: no tunnel access, or the probe could not tell.
    case unavailable
    /// `LoopbackTunnelForwardError`: no port on this machine could be bound.
    case forwardFailed(port: Int)

    /// The texts `forwardPort` shows (apps/web/src/state/portForwards.ts:150-170).
    public var errorDescription: String? {
        switch self {
        case .sameMachine(let port): "This environment runs on this computer, so localhost:\(port) already reaches it."
        case .unavailable: "This environment can't be reached right now. Try again once it reconnects."
        case .forwardFailed(let port): "Failed to forward port \(port) of this environment."
        }
    }
}

/// Forwarded ports (apps/desktop/src/preview/LoopbackTunnel.ts at 6316): a listener on this Mac's 127.0.0.1 per
/// forward, and one WebSocket to the environment's `/api/preview/tunnel?port=` per accepted connection, carrying
/// raw bytes both ways. Nothing runs without a forward: no listener, no timer, no probe.
public final class LoopbackTunnel: @unchecked Sendable {
    /// The environment's tunnel URL with a fresh `wsTicket`, or nil when it can't be reached. Called per connection.
    public typealias Access = @Sendable (_ environmentId: String) async -> URL?
    /// Whether the client end of a connection to a listener belongs to this user.
    public typealias OwnerCheck = @Sendable (_ client: Endpoint, _ listener: Endpoint) async -> Bool

    public struct Endpoint: Sendable, Equatable {
        public var address: String
        public var port: Int
        public init(address: String, port: Int) { self.address = address; self.port = port }
    }

    static let accessTimeout: Duration = .seconds(15)
    static let probeTimeout: Duration = .seconds(3)
    static let connectTimeout: Duration = .seconds(10)
    static let maxForwardConnections = 64
    static let ephemeralBindAttempts = 8
    /// Set by the environment when it reached the port and nothing listens (PreviewTunnel.ts:27).
    static let portRefusedHeader = "x-t3-tunnel-port-refused"

    private let access: Access
    private let ownerCheck: OwnerCheck
    private let assumesRemote: Bool
    private let queue = DispatchQueue(label: "candywrapper.loopback-tunnel")
    private let lock = NSLock()
    private var forwarded: [Key: ForwardState] = [:]
    private var pending: [Key: Task<PortForward, Error>] = [:]
    private var onChange: (@Sendable ([PortForward]) -> Void)?

    struct Key: Hashable { var environmentId: String; var port: Int }

    /// `assumesRemote` skips the same-machine probe; only tests set it.
    public init(access: @escaping Access, ownerCheck: @escaping OwnerCheck = ConnectionOwner.isOwn, assumesRemote: Bool = false) {
        self.access = access
        self.ownerCheck = ownerCheck
        self.assumesRemote = assumesRemote
    }

    deinit { for state in forwarded.values { state.stop() } }

    /// Called with every change to `forwards`, on any thread.
    public func observe(_ change: @escaping @Sendable ([PortForward]) -> Void) {
        lock.withLock { onChange = change }
    }

    public var forwards: [PortForward] {
        lock.withLock { forwarded.values.map(\.forward).sorted { ($0.environmentId, $0.remotePort) < ($1.environmentId, $1.remotePort) } }
    }

    // MARK: Forwards

    /// Listens on this machine's 127.0.0.1, on the same port when it is free. Refuses an environment whose loopback is
    /// this machine's, where a forward would accept the environment's own dials and loop.
    public func forward(environmentId: String, remotePort: Int) async throws -> PortForward {
        let key = Key(environmentId: environmentId, port: remotePort)
        let task: Task<PortForward, Error> = lock.withLock {
            if let existing = forwarded[key] { return Task { existing.forward } }
            if let running = pending[key] { return running }
            let task = Task { try await self.start(key) }
            pending[key] = task
            return task
        }
        return try await task.value
    }

    private func start(_ key: Key) async throws -> PortForward {
        defer { _ = lock.withLock { pending.removeValue(forKey: key) } }
        if !assumesRemote, try await sharesLoopback(environmentId: key.environmentId) {
            throw LoopbackTunnelError.sameMachine(port: key.port)
        }
        let state = ForwardState(key: key)
        let handler: @Sendable (NWConnection) -> Void = { [weak self, weak state] connection in
            guard let self, let state else { return connection.cancel() }
            self.serve(connection, state: state)
        }
        let listener: NWListener
        do {
            // `localhost` also names ::1, and a server here on ::1 or :: would keep answering it in place of the forward.
            let servedOverIPv6 = !LoopbackPort.canListen(key.port, host: "::1") || !LoopbackPort.canListen(key.port, host: "::")
            if servedOverIPv6 { listener = try await bindEphemeral(handler) } else {
                do { listener = try await Self.listen(port: key.port, queue: queue, handler: handler) }
                // Taken here, or privileged: any free port still reaches the environment's.
                catch { listener = try await bindEphemeral(handler) }
            }
        } catch {
            throw LoopbackTunnelError.forwardFailed(port: key.port)
        }
        state.listener = listener
        state.forward = PortForward(environmentId: key.environmentId, remotePort: key.port, localPort: Int(listener.port?.rawValue ?? 0))
        let (forward, change, all) = lock.withLock { () -> (PortForward, (@Sendable ([PortForward]) -> Void)?, [PortForward]) in
            forwarded[key] = state
            return (state.forward, onChange, forwarded.values.map(\.forward))
        }
        change?(all)
        return forward
    }

    /// An ephemeral 127.0.0.1 port can be one an IPv6 server here already answers `localhost` on. Rejected binds stay
    /// open until one is kept so the kernel can't hand them back. Only ::1 is probed: a dual-stack :: probe collides
    /// with this very bind (LoopbackTunnel.ts:580-597).
    private func bindEphemeral(_ handler: @escaping @Sendable (NWConnection) -> Void) async throws -> NWListener {
        var rejected: [NWListener] = []
        defer { rejected.forEach { $0.cancel() } }
        for _ in 0..<Self.ephemeralBindAttempts {
            let listener = try await Self.listen(port: 0, queue: queue, handler: handler)
            if let port = listener.port, LoopbackPort.canListen(Int(port.rawValue), host: "::1") { return listener }
            rejected.append(listener)
        }
        throw LoopbackTunnelError.forwardFailed(port: 0)
    }

    /// Stops listening and ends the connections the forward carries.
    public func stopForward(environmentId: String, remotePort: Int) {
        stop { $0 == Key(environmentId: environmentId, port: remotePort) }
    }

    /// Every forward of an environment, when it is removed.
    public func stopForwards(environmentId: String) {
        stop { $0.environmentId == environmentId }
    }

    public func stopAll() { stop { _ in true } }

    private func stop(where matches: (Key) -> Bool) {
        let (stopped, change, all) = lock.withLock { () -> ([ForwardState], (@Sendable ([PortForward]) -> Void)?, [PortForward]) in
            let keys = forwarded.keys.filter(matches)
            let states = keys.compactMap { forwarded.removeValue(forKey: $0) }
            return (states, onChange, forwarded.values.map(\.forward))
        }
        guard !stopped.isEmpty else { return }
        stopped.forEach { $0.stop() }
        change?(all)
    }

    /// Serves one connection to a forwarded port. Past the limit it closes at once, so a page hammering the port
    /// can't queue tunnels and access requests.
    private func serve(_ connection: NWConnection, state: ForwardState) {
        let local = NWPipe(connection)
        guard state.admit(local) else { return connection.cancel() }
        let key = state.key
        Task {
            defer { state.release(local) }
            guard (try? await local.start(queue: queue, timeout: Self.connectTimeout)) != nil,
                  let client = local.remoteEndpoint, let listener = local.localEndpoint,
                  await ownerCheck(client, listener),
                  let url = await requestAccess(key.environmentId),
                  let remote = try? await Self.dial(url, port: key.port, queue: queue) else { return local.close() }
            guard state.track(remote) else { return remote.close() }
            defer { state.untrack(remote) }
            await Self.splice(local, remote)
        }
    }

    private func requestAccess(_ environmentId: String) async -> URL? {
        let access = self.access
        return await Self.withTimeout(Self.accessTimeout) { await access(environmentId) } ?? nil
    }

    // MARK: Same-machine probe

    /// Whether the environment's loopback is this machine's, by tunnelling a nonce to a local probe. Without access
    /// the answer is unknown, not "another machine", since a forward could loop later.
    public func sharesLoopback(environmentId: String) async throws -> Bool {
        guard let url = await requestAccess(environmentId) else { throw LoopbackTunnelError.unavailable }
        return try await Self.probeLoopback(url, queue: queue)
    }

    /// True only when the nonce reaches this machine's probe; false only on proof the environment was reached and
    /// nothing local took it. Anything else is unknown.
    static func probeLoopback(_ tunnelURL: URL, queue: DispatchQueue) async throws -> Bool {
        let nonce = Data(UUID().uuidString.utf8)
        let answer = OneShot<Bool?>()
        let probe = try? await listen(port: 0, queue: queue) { connection in
            let pipe = NWPipe(connection)
            Task {
                defer { pipe.close() }
                guard (try? await pipe.start(queue: queue, timeout: probeTimeout)) != nil else { return }
                var received = Data()
                while received.count < nonce.count, let chunk = await pipe.receive() { received += chunk }
                if received.prefix(nonce.count) == nonce { answer.resolve(true) }
            }
        }
        guard let probe, let probePort = probe.port else { throw LoopbackTunnelError.unavailable }
        defer { probe.cancel() }
        let remote: TunnelPipe
        do { remote = try await dial(tunnelURL, port: Int(probePort.rawValue), queue: queue) }
        catch TunnelDialError.portRefused { return false }
        catch { throw LoopbackTunnelError.unavailable }
        defer { remote.close() }
        guard (try? await remote.send(nonce)) != nil else { throw LoopbackTunnelError.unavailable }
        // An answer or a close means a service on another machine took the connection.
        let reader = Task { _ = await remote.receive(); answer.resolve(false) }
        let timer = Task { try? await Task.sleep(for: probeTimeout); answer.resolve(nil) }
        let result = await answer.wait()
        reader.cancel(); timer.cancel()
        guard let result else { throw LoopbackTunnelError.unavailable }
        return result
    }

    // MARK: Dialling

    /// Over an SSH forward the environment's own origin is a loopback port here. That port is the environment, not
    /// one of its loopback servers, so it is dialled directly (LoopbackTunnel.ts:128-141).
    static func dial(_ tunnelURL: URL, port: Int, queue: DispatchQueue) async throws -> TunnelPipe {
        let scheme = tunnelURL.scheme?.lowercased()
        let endpointHost = (tunnelURL.host ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let endpointPort = tunnelURL.port ?? (scheme == "wss" ? 443 : 80)
        if isLoopbackName(endpointHost), endpointPort == port, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) {
            let pipe = NWPipe(NWConnection(host: NWEndpoint.Host(endpointHost), port: nwPort, using: .tcp))
            try await pipe.start(queue: queue, timeout: connectTimeout)
            return pipe
        }
        guard var c = URLComponents(url: tunnelURL, resolvingAgainstBaseURL: false) else { throw TunnelDialError.failed }
        c.queryItems = (c.queryItems ?? []).filter { $0.name != "port" } + [URLQueryItem(name: "port", value: String(port))]
        guard let url = c.url else { throw TunnelDialError.failed }
        return try await WebSocketPipe.open(url, timeout: connectTimeout)
    }

    /// Chromium names the host as typed, so IP literals arrive as names, and a fully qualified `localhost.` keeps its dot.
    static func isLoopbackName(_ typed: String) -> Bool {
        var name = typed.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        if let v4 = IPv4Address(name) { return v4.rawValue.first == 127 }
        if let v6 = IPv6Address(name) { return v6.isLoopback || (v6.asIPv4.map { $0.rawValue.first == 127 } ?? false) }
        return false
    }

    /// Runs both directions until either ends, then closes both. A WebSocket can't carry a half-close, so the first
    /// end closes the connection, as T3's `Effect.raceFirst` of the two pumps does.
    static func splice(_ a: TunnelPipe, _ b: TunnelPipe) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pump(a, to: b) }
            group.addTask { await pump(b, to: a) }
            await group.next()
            a.close()
            b.close()
            await group.waitForAll()
        }
    }

    /// Each chunk waits for the previous one to be written, so a slow reader slows the tunnel.
    static func pump(_ from: TunnelPipe, to: TunnelPipe) async {
        while let chunk = await from.receive() {
            guard !chunk.isEmpty else { continue }
            guard (try? await to.send(chunk)) != nil else { return }
        }
    }

    // MARK: Listening

    /// A listener bound to 127.0.0.1 only, once the kernel accepted the bind. Port 0 takes any free port.
    static func listen(port: Int, queue: DispatchQueue, handler: @escaping @Sendable (NWConnection) -> Void) async throws -> NWListener {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw LoopbackTunnelError.forwardFailed(port: port) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = handler
        let ready = OneShot<Bool>()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.resolve(true)
            case .failed, .cancelled, .waiting: ready.resolve(false)
            default: break
            }
        }
        listener.start(queue: queue)
        guard await ready.wait() else {
            listener.cancel()
            throw LoopbackTunnelError.forwardFailed(port: port)
        }
        listener.stateUpdateHandler = nil
        return listener
    }

    /// `undefined` after `timeout`, else the work's result.
    static func withTimeout<T: Sendable>(_ timeout: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// One forward's listener and the connections it carries.
private final class ForwardState: @unchecked Sendable {
    let key: LoopbackTunnel.Key
    var forward: PortForward
    var listener: NWListener?
    private let lock = NSLock()
    private var active = 0
    private var stopped = false
    private var pipes: [ObjectIdentifier: TunnelPipe] = [:]

    init(key: LoopbackTunnel.Key) {
        self.key = key
        forward = PortForward(environmentId: key.environmentId, remotePort: key.port, localPort: 0)
    }

    /// Counts a new connection, or refuses it past the limit or after a stop.
    func admit(_ pipe: TunnelPipe) -> Bool {
        lock.withLock {
            guard !stopped, active < LoopbackTunnel.maxForwardConnections else { return false }
            active += 1
            pipes[ObjectIdentifier(pipe)] = pipe
            return true
        }
    }

    func release(_ pipe: TunnelPipe) {
        lock.withLock { active -= 1; pipes[ObjectIdentifier(pipe)] = nil }
    }

    func track(_ pipe: TunnelPipe) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            pipes[ObjectIdentifier(pipe)] = pipe
            return true
        }
    }

    func untrack(_ pipe: TunnelPipe) { _ = lock.withLock { pipes.removeValue(forKey: ObjectIdentifier(pipe)) } }

    func stop() {
        let open = lock.withLock { () -> [TunnelPipe] in
            stopped = true
            return Array(pipes.values)
        }
        listener?.cancel()
        open.forEach { $0.close() }
    }
}

// MARK: Pipes

/// One end of a spliced connection: bytes in, bytes out, nil once it ends.
protocol TunnelPipe: AnyObject, Sendable {
    func send(_ data: Data) async throws
    func receive() async -> Data?
    func close()
}

enum TunnelDialError: Error {
    /// The environment reached the port and nothing listens there.
    case portRefused
    case failed
}

/// A TCP connection, accepted by a listener or dialled.
final class NWPipe: TunnelPipe, @unchecked Sendable {
    let connection: NWConnection
    init(_ connection: NWConnection) { self.connection = connection }

    /// Waits until the connection is ready. A dial that waits (nothing listens) counts as failed.
    func start(queue: DispatchQueue, timeout: Duration) async throws {
        let ready = OneShot<Bool>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.resolve(true)
            case .failed, .cancelled, .waiting: ready.resolve(false)
            default: break
            }
        }
        connection.start(queue: queue)
        let timer = Task { try? await Task.sleep(for: timeout); ready.resolve(false) }
        let ok = await ready.wait()
        timer.cancel()
        connection.stateUpdateHandler = nil
        guard ok else { connection.cancel(); throw TunnelDialError.failed }
    }

    var remoteEndpoint: LoopbackTunnel.Endpoint? { Self.endpoint(connection.currentPath?.remoteEndpoint ?? connection.endpoint) }
    var localEndpoint: LoopbackTunnel.Endpoint? { connection.currentPath?.localEndpoint.flatMap(Self.endpoint) }

    static func endpoint(_ endpoint: NWEndpoint) -> LoopbackTunnel.Endpoint? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let address: String
        switch host {
        case .ipv4(let v4): address = v4.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let v6): address = v6.asIPv4.map { $0.rawValue.map(String.init).joined(separator: ".") } ?? "\(v6)"
        case .name(let name, _): address = name
        @unknown default: return nil
        }
        return .init(address: address, port: Int(port.rawValue))
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    func receive() async -> Data? {
        await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data, !data.isEmpty { done.resume(returning: data) }
                else if isComplete || error != nil { done.resume(returning: nil) }
                else { done.resume(returning: Data()) }
            }
        }
    }

    /// A graceful close: what was sent is still delivered, then FIN.
    func close() { connection.cancel() }
}

/// The WebSocket to `/api/preview/tunnel`. Binary messages carry the bytes.
final class WebSocketPipe: NSObject, TunnelPipe, URLSessionWebSocketDelegate, @unchecked Sendable {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private let opened = OneShot<Result<Void, TunnelDialError>>()

    static func open(_ url: URL, timeout: Duration) async throws -> WebSocketPipe {
        let pipe = WebSocketPipe()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        pipe.session = URLSession(configuration: configuration, delegate: pipe, delegateQueue: nil)
        pipe.task = pipe.session.webSocketTask(with: url)
        pipe.task.maximumMessageSize = 16 * 1024 * 1024
        pipe.task.resume()
        let timer = Task { [weak pipe] in
            try? await Task.sleep(for: timeout)
            pipe?.opened.resolve(.failure(.failed))
        }
        let result = await pipe.opened.wait()
        timer.cancel()
        if case .failure(let error) = result {
            pipe.close()
            throw error
        }
        return pipe
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened.resolve(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A refusal about the port itself, told apart from a proxy answering because the environment is down.
        let refused = (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: LoopbackTunnel.portRefusedHeader) != nil
        opened.resolve(.failure(refused ? .portRefused : .failed))
    }

    func send(_ data: Data) async throws { try await task.send(.data(data)) }

    func receive() async -> Data? {
        switch try? await task.receive() {
        case .data(let data): data
        case .string(let text): Data(text.utf8)
        default: nil
        }
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }
}

/// A value that settles once; later resolutions are dropped.
final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    private var waiters: [CheckedContinuation<T, Never>] = []

    func resolve(_ value: T) {
        let waiting = lock.withLock { () -> [CheckedContinuation<T, Never>] in
            guard self.value == nil else { return [] }
            self.value = value
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume(returning: value) }
    }

    func wait() async -> T {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> T? in
                if let value { return value }
                waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

// MARK: Ownership and ports

/// Neither a forwarded port's clients nor T3's SOCKS clients can authenticate, so on macOS a listener serves only
/// clients of this user, and a connection whose owner can't be read is refused (LoopbackTunnel.ts:420-440).
public enum ConnectionOwner {
    static let lookupTimeout: TimeInterval = 5

    /// The client socket's owner from `lsof -nP -iTCP@<client> -F un`.
    public static func isOwn(client: LoopbackTunnel.Endpoint, listener: LoopbackTunnel.Endpoint) async -> Bool {
        // A page opens many connections at once, and waiting for lsof must not hold the cooperative threads.
        let output = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: lsof(["-nP", "-iTCP@\(client.address):\(client.port)", "-F", "un"])) }
        }
        return owner(lsof: output, client: client, listener: listener) == Int(getuid())
    }

    /// `lsof -F un` prints a process as `p<pid>` and `u<uid>`, then each socket as `n<local>-><remote>`. Without root
    /// it lists this user's processes only, so another user's client has no row.
    static func owner(lsof output: String, client: LoopbackTunnel.Endpoint, listener: LoopbackTunnel.Endpoint) -> Int? {
        let socket = "n\(client.address):\(client.port)->\(listener.address):\(listener.port)"
        var owner: Int?
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("p") { owner = nil }
            else if line.hasPrefix("u") { owner = Int(line.dropFirst()) }
            else if line == socket { return owner }
        }
        return nil
    }

    /// What lsof printed, or nothing when it could not run or took too long.
    private static func lsof(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/sbin/lsof")
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + lookupTimeout, execute: deadline)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}

/// `canListenOnHost`: whether a listener could bind `port` on `host` here, as Node's dual-stack listen would.
enum LoopbackPort {
    static func canListen(_ port: Int, host: String) -> Bool {
        guard port > 0, port <= 65_535 else { return false }
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var v6only: Int32 = host == "::" ? 0 : 1
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &v6only, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = in_port_t(UInt16(port).bigEndian)
        address.sin6_addr = host == "::" ? in6addr_any : in6addr_loopback
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        return bound == 0 && listen(fd, 1) == 0
    }
}
