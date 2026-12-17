import Foundation
import T3Protocol
import T3Transport

/// Live transcription over `/ws/voice` (client-runtime voice-input/stream.ts, apps/server/src/speech/stream.ts at 6316).
/// The client sends `{type:"start"}`, waits for `ready`, then sends audio in chunks of at most one second with two
/// unacknowledged at a time; each `update` acknowledges one chunk and may carry partial text. `finish` follows the last
/// chunk and the environment answers `finished` with the whole transcript.
@MainActor
public final class SpeechStream {
    /// One frame each way. A `URLSessionWebSocketTask` in the app, a fake in tests.
    public protocol Socket: AnyObject, Sendable {
        func send(_ message: URLSessionWebSocketTask.Message) async throws
        func receive() async throws -> URLSessionWebSocketTask.Message
        func close()
    }

    public enum Failure: Error, Equatable {
        case environment(String)
        case unexpected
        case closed
        case stalled
    }

    /// `SPEECH_STREAM_MAX_CHUNK_BYTES`: one second of Float32.
    static let maxChunkBytes = 16_000 * 4
    /// The client gives up on a silent environment after this long (stream.ts armTimeout).
    static let stallSeconds: TimeInterval = 120

    private let socket: Socket
    private let pcm16: Bool
    private let onText: (_ committed: String, _ tentative: String) -> Void
    private var pending = Data()
    private var inFlight = 0
    private var ready = false
    private var finishing = false
    private var finishSent = false
    private var revision = -1
    private var result: Result<String, Error>?
    private var waiter: CheckedContinuation<String, Error>?
    private var reader: Task<Void, Never>?
    private var stall: Task<Void, Never>?
    private var lastSend: Task<Void, Never>?

    /// `pcm16` when the status says `supportsStreamPcm16`; `partialText: false` asks for acknowledgements only.
    public init(socket: Socket, options: JSONValue, pcm16: Bool, partialText: Bool,
                onText: @escaping (_ committed: String, _ tentative: String) -> Void = { _, _ in }) {
        self.socket = socket
        self.pcm16 = pcm16
        self.onText = onText
        var start: [String: JSONValue] = ["type": .string("start"), "options": options]
        if pcm16 { start["audioEncoding"] = .string("pcm16") }
        if !partialText { start["partialText"] = .bool(false) }
        let first = String(decoding: JSONValue.object(start).utf8, as: UTF8.self)
        armStall()
        reader = Task { [weak self] in
            do {
                try await socket.send(.string(first))
                while true {
                    let message = try await socket.receive()
                    guard let self, self.result == nil else { return }
                    try self.handle(message)
                    if self.result != nil { return }
                }
            } catch {
                self?.fail(error as? Failure ?? .closed)
            }
        }
    }

    /// 16 kHz mono samples as they arrive from the microphone.
    public func feed(_ samples: [Float]) {
        guard result == nil, !finishing, !samples.isEmpty else { return }
        if pcm16 {
            let pcm = samples.map { s -> Int16 in
                let c = max(-1, min(1, s))
                return Int16((c < 0 ? c * 32768 : c * 32767).rounded()).littleEndian
            }
            pcm.withUnsafeBytes { pending.append(contentsOf: $0) }
        } else {
            samples.withUnsafeBytes { pending.append(contentsOf: $0) }
        }
        pump()
    }

    /// Sends what's left and `finish`, then waits for the whole transcript.
    public func finish() async throws -> String {
        finishing = true
        pump()
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    public func cancel() { fail(.closed) }

    private func pump() {
        guard ready, result == nil, !finishSent else { return }
        while inFlight < 2, !pending.isEmpty {
            let size = min(pending.count, Self.maxChunkBytes)
            let chunk = pending.prefix(size)
            pending = Data(pending.dropFirst(size))
            inFlight += 1
            send(.data(Data(chunk)))
        }
        // The environment handles frames in order, so finish follows the last audio at once.
        if finishing, pending.isEmpty {
            finishSent = true
            send(.string(#"{"type":"finish"}"#))
        }
    }

    private func send(_ message: URLSessionWebSocketTask.Message) {
        armStall()
        let socket = socket, previous = lastSend
        // Each frame waits for the one before it: two sends started side by side can reach the socket in either order.
        lastSend = Task { [weak self] in
            await previous?.value
            do { try await socket.send(message) } catch { self?.fail(.closed) }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) throws {
        let data: Data = switch message {
        case .string(let s): Data(s.utf8)
        case .data(let d): d
        @unknown default: Data()
        }
        guard let event = try? JSONValue(parsing: data) else { throw Failure.unexpected }
        switch event["type"]?.stringValue {
        case "ready":
            guard !ready else { throw Failure.unexpected }
            ready = true
            stall?.cancel()
            pump()
        case "update":
            let next = Int(event["revision"]?.doubleValue ?? -1)
            guard inFlight > 0, next >= revision else { throw Failure.unexpected }
            revision = next
            inFlight -= 1
            stall?.cancel()
            if let text = event["text"], text != .null {
                onText(text["committed"]?.stringValue ?? "", text["tentative"]?.stringValue ?? "")
            }
            pump()
            if inFlight > 0 || finishSent { armStall() }
        case "finished":
            guard finishSent else { throw Failure.unexpected }
            complete(.success(event["text"]?.stringValue ?? ""))
        case "error":
            throw Failure.environment(event["message"]?.stringValue ?? "Live transcription failed.")
        default:
            throw Failure.unexpected
        }
    }

    private func armStall() {
        stall?.cancel()
        stall = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.stallSeconds))
            guard !Task.isCancelled else { return }
            self?.fail(.stalled)
        }
    }

    private func fail(_ failure: Failure) {
        complete(.failure(failure))
    }

    private func complete(_ outcome: Result<String, Error>) {
        guard result == nil else { return }
        result = outcome
        stall?.cancel()
        stall = nil
        reader?.cancel()
        pending = Data()
        socket.close()
        waiter?.resume(with: outcome)
        waiter = nil
    }
}

/// `URLSessionWebSocketTask` as a speech socket.
public final class URLSessionSpeechSocket: SpeechStream.Socket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public init(url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        task.maximumMessageSize = 1 << 20
        task.resume()
    }

    public func send(_ message: URLSessionWebSocketTask.Message) async throws { try await task.send(message) }
    public func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    public func close() { task.cancel(with: .normalClosure, reason: nil) }
}

extension EnvironmentHTTP {
    /// `getEnvironmentSpeechStreamUrl` (client-runtime voice-input/environment.ts:235-253): a `media` ticket from
    /// `POST /api/auth/websocket-ticket/media` on `/ws/voice`.
    public func speechStreamURL(token: String) async throws -> URL {
        let ticket = try await send("POST", "api/auth/websocket-ticket/media", body: nil, contentType: nil, token: token)
        guard let value = ticket["ticket"]?.stringValue,
              var c = URLComponents(url: baseURL.appending(path: "ws/voice"), resolvingAgainstBaseURL: false) else {
            throw SpeechStream.Failure.unexpected
        }
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.queryItems = [URLQueryItem(name: "wsTicket", value: value)]
        guard let url = c.url else { throw SpeechStream.Failure.unexpected }
        return url
    }
}
