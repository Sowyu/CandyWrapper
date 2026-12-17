import Foundation
import Testing
import T3Protocol
@testable import T3Client

/// `/ws/voice` against a scripted environment (client-runtime voice-input/stream.ts).
@MainActor
struct SpeechStreamTests {
    final class FakeSocket: SpeechStream.Socket, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [URLSessionWebSocketTask.Message] = []
        private(set) var closed = false
        let incoming: AsyncStream<URLSessionWebSocketTask.Message>
        private let push: AsyncStream<URLSessionWebSocketTask.Message>.Continuation
        private var iterator: AsyncStream<URLSessionWebSocketTask.Message>.Iterator

        init() {
            (incoming, push) = AsyncStream.makeStream()
            iterator = incoming.makeAsyncIterator()
        }
        var sent: [URLSessionWebSocketTask.Message] { lock.withLock { _sent } }
        func reply(_ json: String) { push.yield(.string(json)) }
        /// Holds the first audio frame back, so a later frame would overtake it.
        var slowFirstChunk = false
        func send(_ message: URLSessionWebSocketTask.Message) async throws {
            if slowFirstChunk, case .data = message {
                slowFirstChunk = false
                try await Task.sleep(for: .milliseconds(50))
            }
            lock.withLock { _sent.append(message) }
        }
        func receive() async throws -> URLSessionWebSocketTask.Message {
            guard let next = await iterator.next() else { throw SpeechStream.Failure.closed }
            return next
        }
        func close() { closed = true; push.finish() }
    }

    static func settle() async { for _ in 0..<20 { await Task.yield() } ; try? await Task.sleep(for: .milliseconds(20)) }

    var dataSizes: (FakeSocket) -> [Int] = { $0.sent.compactMap { if case .data(let d) = $0 { d.count } else { nil } } }
    var strings: (FakeSocket) -> [String] = { $0.sent.compactMap { if case .string(let s) = $0 { s } else { nil } } }

    @Test func sendsTwoChunksAtATimeThenFinishes() async throws {
        let socket = FakeSocket()
        var partial: [String] = []
        let stream = SpeechStream(socket: socket, options: .object(["speechLanguage": .string("auto")]), pcm16: false,
                                  partialText: true, onText: { partial.append($0 + $1) })
        await Self.settle()
        let start = try JSONValue(parsing: Data(strings(socket)[0].utf8))
        #expect(start["type"]?.stringValue == "start" && start["partialText"] == nil && start["audioEncoding"] == nil)

        // Nothing goes before ready; then at most two one-second chunks are unacknowledged.
        stream.feed([Float](repeating: 0.1, count: 40_000))
        await Self.settle()
        #expect(dataSizes(socket).isEmpty)
        socket.reply(#"{"type":"ready"}"#)
        await Self.settle()
        #expect(dataSizes(socket) == [64_000, 64_000])
        socket.reply(#"{"type":"update","revision":0,"text":{"committed":"hel","tentative":"lo"}}"#)
        await Self.settle()
        #expect(dataSizes(socket) == [64_000, 64_000, 32_000])
        #expect(partial == ["hello"])

        let final = Task { try await stream.finish() }
        await Self.settle()
        #expect(strings(socket).last == #"{"type":"finish"}"#)
        socket.reply(#"{"type":"update","revision":1,"text":null}"#)
        socket.reply(#"{"type":"update","revision":2,"text":null}"#)
        socket.reply(#"{"type":"finished","text":"hello world"}"#)
        #expect(try await final.value == "hello world")
        #expect(socket.closed)
    }

    @Test func pcm16HalvesTheBytesAndErrorsFail() async throws {
        let socket = FakeSocket()
        let stream = SpeechStream(socket: socket, options: .object([:]), pcm16: true, partialText: false)
        await Self.settle()
        let start = try JSONValue(parsing: Data(strings(socket)[0].utf8))
        #expect(start["audioEncoding"]?.stringValue == "pcm16" && start["partialText"] == .bool(false))
        socket.reply(#"{"type":"ready"}"#)
        await Self.settle()
        stream.feed([0.5, -0.5])
        await Self.settle()
        #expect(dataSizes(socket) == [4])
        socket.reply(#"{"type":"error","message":"Live transcription failed. Please try recording again."}"#)
        await Self.settle()
        await #expect(throws: SpeechStream.Failure.environment("Live transcription failed. Please try recording again.")) {
            try await stream.finish()
        }
    }

    @Test func framesKeepTheirOrderWhenOneIsSlow() async throws {
        let socket = FakeSocket()
        socket.slowFirstChunk = true
        let stream = SpeechStream(socket: socket, options: .object([:]), pcm16: false, partialText: false)
        socket.reply(#"{"type":"ready"}"#)
        await Self.settle()
        stream.feed([Float](repeating: 0.1, count: 20_000))
        let final = Task { try await stream.finish() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(dataSizes(socket) == [64_000, 16_000])
        #expect(strings(socket).last == #"{"type":"finish"}"#)
        if case .string = socket.sent.last {} else { Issue.record("finish went out before the audio") }
        stream.cancel()
        await #expect(throws: SpeechStream.Failure.closed) { try await final.value }
    }

    @Test func anUpdateWithoutAChunkInFlightIsAProtocolError() async throws {
        let socket = FakeSocket()
        let stream = SpeechStream(socket: socket, options: .object([:]), pcm16: false, partialText: false)
        socket.reply(#"{"type":"ready"}"#)
        socket.reply(#"{"type":"update","revision":0,"text":null}"#)
        await Self.settle()
        await #expect(throws: SpeechStream.Failure.unexpected) { try await stream.finish() }
    }
}
