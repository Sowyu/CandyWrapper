import Foundation
import T3Protocol

/// Why an RPC call failed. A `LocalizedError`, so `localizedDescription` is `description` and never
/// "The operation couldn't be completed. (T3Transport.RPCClientError error 0.)".
public enum RPCClientError: LocalizedError, Sendable, Equatable, CustomStringConvertible {
    /// The server answered with `Exit` `Failure`.
    case failure([RPCCause])
    /// A connection-level `Defect` frame. Every pending call fails with it; the socket stays open.
    case defect(JSONValue)
    case protocolError(JSONValue)
    /// The socket closed or failed. Every pending call and stream fails with this.
    case transport(RPCTransportError)

    /// The declared error from the first `Fail` cause, if any.
    public var typedError: RPCTypedError? {
        guard case .failure(let causes) = self else { return nil }
        for case .fail(let e) in causes { return e }
        return nil
    }

    public var isTransport: Bool { if case .transport = self { return true }; return false }

    public var description: String {
        switch self {
        case .failure(let causes):
            if let e = typedError {
                if let message = e.message { return message }
                // `ServerNpmReleaseError.message` is built on the client (contracts server.ts:1019-1025).
                if e.tag == "ServerNpmReleaseError", let reason = e.fields["reason"]?.stringValue {
                    return "Could not check the configured npm registry: \(reason)"
                }
                return e.fields["reason"]?.stringValue ?? e.tag
            }
            for case .die(let d) in causes { return d.stringValue ?? "Request failed." }
            return "Request was interrupted."
        case .defect(let d): return d.stringValue ?? "Server defect."
        case .protocolError: return "Client protocol error."
        case .transport(let t): return t.description
        }
    }

    public var errorDescription: String? { description }
}

/// One Effect RPC session over one socket (protocol.md 2.3 to 2.6).
///
/// Frames are decoded on a detached task, so neither the main thread nor this actor parses JSON.
/// Writes go through one ordered outbox so an `Ack` never blocks the consumer that caused it.
public actor RPCConnection {
    /// The descriptor checked while opening this socket, when the connector supplies it.
    public nonisolated let serverVersion: String?
    public nonisolated let serverCapabilities: Set<String>
    private let socket: any RPCSocket
    private var nextID = 1
    private var unary: [RPCRequestID: CheckedContinuation<JSONValue, Error>] = [:]
    private var streams: [RPCRequestID: StreamState] = [:]
    private var pongWaiters: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextPongWaiter = 0
    private var closeWaiters: [CheckedContinuation<RPCClientError, Never>] = []
    private var closedWith: RPCClientError?
    private var receiveTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private let outbox: AsyncStream<Data>.Continuation
    private let outboxStream: AsyncStream<Data>
    /// Liveness while a reply is owed or traffic is expected. T3's client pings every 5 s and drops
    /// a socket that brings no frame for 15 s (client-runtime rpc/protocol.ts:10-12, session.ts:203).
    /// CandyWrapper sends no idle pings (see `ConnectionSupervisor`), so a socket that dies without a
    /// close it can see would wedge every call and stream for good: a peer that half-closes in the
    /// middle of a frame, or a network that drops packets, leaves URLSession's `receive()` waiting
    /// forever. So while a unary call or a stream's first answer is outstanding, or the owner set
    /// `watched` because a turn is running, `livenessInterval` without any inbound frame sends two
    /// Pings (see `round`), and three intervals without any frame (T3's 15 s) close the socket, which makes the
    /// supervisor reconnect. A server busy for less than that never trips it. Nothing runs while
    /// nothing is owed or watched.
    private let livenessInterval: Duration
    private let clock: SleepClock
    private var lastInbound: ContinuousClock.Instant
    /// The last frame or frame part, or the open. Unlike `lastInbound`, a reply becoming owed doesn't move it.
    private var lastFrameAt: ContinuousClock.Instant
    private var watchdog: Task<Void, Never>?
    /// The watchdog's ordering check: the streams that existed when it pinged, and how many Pongs it still needs.
    /// 5258 servers also write `{"_tag":"Pong"}` every 20 s on their own (apps/server/src/socketHeartbeat.ts:7-10,
    /// ws.ts:3952), and a ping carries no id, so one Pong can't prove the server read the ping. The watchdog sends
    /// two pings and takes the barrier only after two Pongs: one may be a heartbeat, the other answers its first ping.
    // ponytail: assumes at most one heartbeat per round, which breaks only if the server takes 20 s to answer a
    // ping; give pings an id if T3 ever adds one.
    private struct PingRound { var streams: [RPCRequestID]; var pongsLeft: Int }
    private var round: PingRound?
    var pingOutstanding: Bool { round != nil }
    /// Set while the owner expects traffic, like a running turn. See `livenessInterval`.
    private var watched = false
    private var watchGeneration = 0
    private let traceNumber = RPCTrace.connectionNumber()

    public init(socket: any RPCSocket, livenessInterval: Duration = .seconds(5), serverVersion: String? = nil, serverCapabilities: Set<String> = []) {
        self.init(socket: socket, livenessInterval: livenessInterval, clock: .continuous, serverVersion: serverVersion, serverCapabilities: serverCapabilities)
    }

    /// `clock` drives the watchdog; tests step it by hand.
    init(socket: any RPCSocket, livenessInterval: Duration, clock: SleepClock, serverVersion: String? = nil, serverCapabilities: Set<String> = []) {
        self.socket = socket
        self.serverVersion = serverVersion
        self.serverCapabilities = serverCapabilities
        self.livenessInterval = livenessInterval
        self.clock = clock
        lastInbound = clock.now()
        lastFrameAt = lastInbound
        (outboxStream, outbox) = AsyncStream<Data>.makeStream()
    }

    /// True while the liveness watchdog runs. For tests.
    var watchdogRunning: Bool { watchdog != nil }

    /// Stream chunks one `Ack` releases (`effectiveAckWindow`, packages/client-runtime/src/rpc/session.ts:405-430,
    /// 511-531 at 6316, f1f5c2b4ee #48440). One until the server advertises `wsAckWindow`; the socket URL asks for
    /// `ackWindow=4`, which servers without the capability ignore.
    public private(set) var ackWindow = 1
    /// `DEFAULT_SOCKET_ACK_WINDOW` and `MAX_SOCKET_ACK_WINDOW` (packages/shared/src/socketFrameParts.ts:9-10).
    public static let maxAckWindow = 4
    /// `SOCKET_BYTE_WINDOWED_STREAMS` (socketFrameParts.ts:12-15): terminal output stays one Ack per chunk.
    static let byteWindowedStreams: Set<String> = ["terminal.attach", "terminal.observe"]

    /// `resolveAckWindow` (session.ts:75-78): the advertised window, at most 4; nil or less than one is one.
    public func setAckWindow(_ advertised: Int?) {
        ackWindow = max(1, min(advertised ?? 1, Self.maxAckWindow))
    }

    /// Sees every frame that doesn't decode, with the decoder's error, before the connection closes over it. The helper
    /// logs its length and first bytes, redacted; the app leaves it unset.
    nonisolated(unsafe) public static var onUndecodableFrame: (@Sendable (Data, String) -> Void)?

    /// Starts reading and writing. Call once, before the first request.
    public func start() {
        guard receiveTask == nil else { return }
        let socket = socket
        let traceNumber = traceNumber
        receiveTask = Task.detached { [weak self] in
            // 4928 servers split frames over 48 KiB into parts that start with U+001E when the socket URL names
            // `frameParts` (shared/src/socketFrameParts.ts:7-81, #23758). No JSON message starts with that byte, so
            // joining is safe on every server. Each part counts as inbound traffic, so a big snapshot on a slow
            // link keeps the liveness watchdog fed instead of tripping it halfway through.
            var parts = Data()
            while true {
                let messages: [RPCServerMessage]
                var frame = Data()
                do {
                    frame = try await socket.receive()
                    if frame.first == 0x1E {
                        parts.append(frame.dropFirst())
                        await self?.partReceived()
                        continue
                    }
                    if !parts.isEmpty {
                        parts.append(frame)
                        frame = parts
                        parts = Data()
                    }
                    if OpenTiming.active {
                        // The socket hands over whole messages: first and last byte arrive before this line.
                        OpenTiming.mark("frame received", "\(frame.count) bytes")
                        messages = try OpenTiming.measure("frame parsed", "\(frame.count) bytes") { try RPCFrame.decodeServer(frame) }
                    } else {
                        messages = try RPCFrame.decodeServer(frame)
                    }
                } catch let e as RPCTransportError {
                    await self?.shutDown(.transport(e))
                    return
                } catch let error as DecodingError {
                    RPCConnection.onUndecodableFrame?(frame, String(describing: error))
                    await self?.shutDown(.transport(.invalidFrame("undecodable frame")))
                    return
                } catch {
                    await self?.shutDown(.transport(.closed(error.localizedDescription)))
                    return
                }
                PerfCounters.received(messages.count)
                if RPCTrace.enabled { RPCTrace.write(traceNumber, "rx", RPCTrace.describe(messages), String(frame.count)) }
                guard let self else { return }
                await self.handle(messages)
            }
        }
        let frames = outboxStream
        writeTask = Task.detached { [weak self] in
            for await frame in frames {
                do { try await socket.send(frame) } catch {
                    await self?.shutDown(.transport(.closed("send failed: \(error.localizedDescription)")))
                    return
                }
            }
        }
    }

    // MARK: Public API

    /// Unary call. Throws `RPCClientError`, or `CancellationError` after sending `Interrupt`.
    public func request(_ tag: String, payload: JSONValue = .object([:])) async throws -> JSONValue {
        let id = allocateID()
        let latencyID = UUID()
        await SlowRPCRequestTracker.shared.start(id: latencyID, method: tag)
        defer { Task { await SlowRPCRequestTracker.shared.finish(id: latencyID) } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONValue, Error>) in
                if let closedWith { return c.resume(throwing: closedWith) }
                if Task.isCancelled { return c.resume(throwing: CancellationError()) }
                unary[id] = c
                write(.request(RPCRequest(id: id, tag: tag, payload: payload)))
                armWatchdog()
                OpenTiming.mark("request sent", tag)
            }
        } onCancel: {
            Task { await self.cancelUnary(id) }
        }
    }

    /// Streaming call. The request goes out now; values arrive as the consumer pulls them.
    /// Each `Chunk` is acked once its last value has been handed to the consumer, so the server
    /// never runs more than one chunk ahead (protocol.md 2.4). Cancelling the consuming task,
    /// or dropping the stream, sends `Interrupt`.
    /// `snapshotFirst`: the server always sends a first chunk, so the stream owes it until it arrives, even after
    /// a Pong. T3 answers Ping apart from its handlers (effect RpcServer.ts:806-807), and `subscribeServerConfig`
    /// awaits `loadServerConfig` before its snapshot (ws.ts:2960-2965), so a Pong doesn't prove the snapshot is coming.
    public func stream(_ tag: String, payload: JSONValue = .object([:]), snapshotFirst: Bool = false) -> RPCStream {
        let id = allocateID()
        let state = StreamState()
        state.snapshotFirst = snapshotFirst
        state.byteWindowed = Self.byteWindowedStreams.contains(tag)
        if let closedWith {
            state.end = .failure(closedWith)
            streams[id] = state
        } else {
            streams[id] = state
            write(.request(RPCRequest(id: id, tag: tag, payload: payload)))
            armWatchdog()
            OpenTiming.mark("request sent", tag)
        }
        return RPCStream(handle: StreamHandle(id: id, connection: self))
    }

    /// Sends `Ping` and waits for `Pong`.
    public func ping(timeout: Duration) async throws {
        try await withTimeout(timeout, error: RPCTransportError.pingTimedOut) { [self] in
            try await awaitPong()
        }
    }

    /// Closes the socket. Every pending call and stream fails with a transport error.
    public func close(reason: String = "closed by client") {
        shutDown(.transport(.closed(reason)))
    }

    public var isClosed: Bool { closedWith != nil }

    /// Keeps the liveness watchdog running while `on`, even with nothing owed.
    /// `generation` orders calls sent through separate tasks, which may land out of order: an older one is dropped.
    public func setWatched(_ on: Bool, generation: Int? = nil) {
        if let generation {
            guard generation > watchGeneration else { return }
            watchGeneration = generation
        }
        watched = on
        if on { armWatchdog() }
    }

    /// Returns when the connection is closed, with the reason.
    public func waitUntilClosed() async -> RPCClientError {
        if let closedWith { return closedWith }
        return await withCheckedContinuation { closeWaiters.append($0) }
    }

    // MARK: Internals

    private func allocateID() -> RPCRequestID {
        defer { nextID += 1 }
        return .string(String(nextID))
    }

    private func write(_ message: RPCClientMessage) {
        guard closedWith == nil, let data = try? RPCFrame.encode(message) else { return }
        if RPCTrace.enabled {
            switch message {
            case .request(let r): RPCTrace.write(traceNumber, "req", "\(r.id)", r.tag, String(data.count))
            case .interrupt(let id): RPCTrace.write(traceNumber, "int", "\(id)")
            default: break
            }
        }
        outbox.yield(data)
    }

    private func awaitPong() async throws {
        nextPongWaiter += 1
        let key = nextPongWaiter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if let closedWith { return c.resume(throwing: closedWith) }
                if Task.isCancelled { return c.resume(throwing: CancellationError()) }
                pongWaiters[key] = c
                write(.ping)
            }
        } onCancel: {
            Task { await self.cancelPong(key) }
        }
    }

    private func cancelPong(_ key: Int) {
        pongWaiters.removeValue(forKey: key)?.resume(throwing: CancellationError())
    }

    private func cancelUnary(_ id: RPCRequestID) {
        guard let c = unary.removeValue(forKey: id) else { return }
        write(.interrupt(id))
        c.resume(throwing: CancellationError())
    }

    fileprivate func cancelStream(_ id: RPCRequestID) {
        guard let state = streams.removeValue(forKey: id) else { return }
        if state.end == nil { write(.interrupt(id)) }
        state.waiter?.resume(returning: nil)
        state.waiter = nil
    }

    fileprivate func nextValue(_ id: RPCRequestID) async throws -> JSONValue? {
        guard let state = streams[id] else { return nil }
        if let value = takeValue(id, state) { return value }
        if let end = state.end {
            streams[id] = nil
            if case .failure(let e) = end { throw e }
            return nil
        }
        if Task.isCancelled { cancelStream(id); return nil }
        return try await withCheckedThrowingContinuation { state.waiter = $0 }
    }

    /// Hands out the next buffered value and acks its chunk when it was the chunk's last.
    /// Each buffered chunk gets its own Ack, since T3's terminal window frees one chunk per Ack
    /// (OutputProtocol.ts:34-40). Other streams send one Ack per `ackWindow` chunks.
    private func takeValue(_ id: RPCRequestID, _ state: StreamState) -> JSONValue? {
        guard state.head < state.buffer.count else { return nil }
        let value = state.buffer[state.head]
        state.head += 1
        while state.chunkEnds.first == state.head {
            state.chunkEnds.removeFirst()
            guard state.end == nil else { continue }
            if ackWindow <= 1 || state.byteWindowed {
                state.ackedChunks = 0
                write(.ack(id))
            } else {
                state.ackedChunks += 1
                if state.ackedChunks >= ackWindow {
                    state.ackedChunks = 0
                    write(.ack(id))
                }
            }
        }
        if state.head == state.buffer.count {
            state.buffer.removeAll(keepingCapacity: true)
            state.head = 0
        }
        return value
    }

    /// Frames received so far, parts included: proof the socket is alive that needs no reply
    /// (client-runtime rpc/session.ts:228-238).
    public private(set) var inboundFrames = 0

    /// How long since the socket delivered anything.
    public var quietFor: Duration { clock.now() - lastFrameAt }

    private func partReceived() {
        inboundFrames += 1
        lastInbound = clock.now()
        lastFrameAt = lastInbound
    }

    private func handle(_ messages: [RPCServerMessage]) {
        inboundFrames += 1
        lastInbound = clock.now()
        lastFrameAt = lastInbound
        defer { if watchdog != nil, !needsWatchdog { watchdog?.cancel(); watchdog = nil } }
        for message in messages {
            switch message {
            case .chunk(let id, let values):
                guard let state = streams[id], state.end == nil, !values.isEmpty else { continue }
                state.answered = true
                state.buffer.append(contentsOf: values)
                state.chunkEnds.append(state.buffer.count)
                if let w = state.waiter {
                    state.waiter = nil
                    w.resume(returning: takeValue(id, state))
                }
            case .exit(let id, let exit):
                let result: Result<JSONValue, RPCClientError> = switch exit {
                case .success(let v): .success(v)
                case .failure(let causes): .failure(.failure(causes))
                }
                if let c = unary.removeValue(forKey: id) {
                    c.resume(with: result.mapError { $0 as Error })
                } else if let state = streams[id] {
                    finish(id, state, result.map { _ in () })
                }
            case .defect(let d):
                failPending(.defect(d))
            case .clientProtocolError(let e):
                failPending(.protocolError(e))
            case .pong:
                // Any Pong, a heartbeat too, proves the socket is alive, which is all `ping(timeout:)` asks.
                // Once the round has its Pongs the server answered in order, so every stream subscribed before
                // the round is being served. A quiet one (a terminal, a status feed) owes nothing more. One that
                // owes a snapshot still waits for it (audit TR-2).
                if var r = round {
                    r.pongsLeft -= 1
                    round = r.pongsLeft > 0 ? r : nil
                    if r.pongsLeft <= 0 {
                        for id in r.streams { if let state = streams[id], !state.snapshotFirst { state.answered = true } }
                    }
                }
                let waiters = pongWaiters.values
                pongWaiters.removeAll()
                waiters.forEach { $0.resume() }
            case .unknown:
                continue
            }
        }
    }

    // MARK: Liveness

    /// A unary call, or a stream that has had neither a chunk nor its exit yet.
    private var owesReply: Bool { !unary.isEmpty || streams.values.contains { !$0.answered && $0.end == nil } }
    private var needsWatchdog: Bool { watched || owesReply }

    private func armWatchdog() {
        guard watchdog == nil, closedWith == nil else { return }
        // The silence counts from when a reply became owed, not from the last frame of an idle hour.
        lastInbound = clock.now()
        let interval = livenessInterval
        let clock = clock
        watchdog = Task { [weak self] in
            while true {
                do { try await clock.sleep(interval, nil) } catch { return }
                guard let self, await self.livenessTick() else { return }
            }
        }
    }

    /// One watchdog step; false ends the watchdog. Pings only after a quiet interval, so a socket
    /// that keeps delivering frames costs nothing, and a slow call on a live socket costs two Pings
    /// per interval.
    private func livenessTick() -> Bool {
        guard closedWith == nil, needsWatchdog else { watchdog = nil; return false }
        let quiet = clock.now() - lastInbound
        if quiet >= livenessInterval * 3 {
            watchdog = nil
            shutDown(.transport(.pingTimedOut))
            return false
        }
        if quiet >= livenessInterval, round == nil {
            // Pings from `ping(timeout:)` already in flight answer ahead of this round's.
            round = PingRound(streams: Array(streams.keys), pongsLeft: 2 + pongWaiters.count)
            write(.ping)
            write(.ping)
        }
        return true
    }

    private func finish(_ id: RPCRequestID, _ state: StreamState, _ end: Result<Void, RPCClientError>) {
        guard state.end == nil else { return }
        state.end = end
        if let w = state.waiter, state.head >= state.buffer.count {
            state.waiter = nil
            streams[id] = nil
            switch end {
            case .success: w.resume(returning: nil)
            case .failure(let e): w.resume(throwing: e)
            }
        }
    }

    private func failPending(_ error: RPCClientError) {
        let calls = unary
        unary.removeAll()
        calls.values.forEach { $0.resume(throwing: error) }
        for (id, state) in streams { finish(id, state, .failure(error)) }
    }

    private func shutDown(_ error: RPCClientError) {
        guard closedWith == nil else { return }
        closedWith = error
        failPending(error)
        let pongs = pongWaiters.values
        pongWaiters.removeAll()
        pongs.forEach { $0.resume(throwing: error) }
        let waiters = closeWaiters
        closeWaiters.removeAll()
        waiters.forEach { $0.resume(returning: error) }
        outbox.finish()
        socket.close()
        receiveTask?.cancel()
        watchdog?.cancel()
        watchdog = nil
    }
}

/// Per-stream buffer. Only touched on the RPCConnection actor.
private final class StreamState {
    var buffer: [JSONValue] = []
    var head = 0
    /// The buffer index just past each unacked chunk's last value, oldest first.
    var chunkEnds: [Int] = []
    var end: Result<Void, RPCClientError>?
    var waiter: CheckedContinuation<JSONValue?, Error>?
    /// A chunk arrived, so the server has answered the subscription.
    var answered = false
    /// Only a chunk answers it; a Pong doesn't.
    var snapshotFirst = false
    /// A terminal stream: one Ack per chunk whatever the window.
    var byteWindowed = false
    /// Chunks handed out since the last Ack, for the window.
    var ackedChunks = 0
}

/// Interrupts the stream when the last reference goes away before the stream ended.
final class StreamHandle: Sendable {
    let id: RPCRequestID
    let connection: RPCConnection

    init(id: RPCRequestID, connection: RPCConnection) {
        self.id = id
        self.connection = connection
    }

    deinit {
        let id = id, connection = connection
        Task { await connection.cancelStream(id) }
    }
}

/// Values of one RPC stream. Single consumer.
public struct RPCStream: AsyncSequence, Sendable {
    public typealias Element = JSONValue
    let handle: StreamHandle

    public var requestID: RPCRequestID { handle.id }

    public func makeAsyncIterator() -> Iterator { Iterator(handle: handle) }

    public struct Iterator: AsyncIteratorProtocol, Sendable {
        let handle: StreamHandle

        public mutating func next() async throws -> JSONValue? {
            let handle = handle
            return try await withTaskCancellationHandler {
                try await handle.connection.nextValue(handle.id)
            } onCancel: {
                Task { await handle.connection.cancelStream(handle.id) }
            }
        }
    }

    /// Decodes each value as `T`.
    public func decoded<T: Decodable & Sendable>(as type: T.Type) -> AsyncThrowingMapSequence<RPCStream, T> {
        map { try $0.decode(as: T.self) }
    }
}

extension RPCConnection {
    /// Typed unary call.
    public func request<P: Encodable & Sendable, R: Decodable>(_ tag: String, _ payload: P, as: R.Type) async throws -> R {
        try await request(tag, payload: JSONValue(encoding: payload)).decode(as: R.self)
    }
}
