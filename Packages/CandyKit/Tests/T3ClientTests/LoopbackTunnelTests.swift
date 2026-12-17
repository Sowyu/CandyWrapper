import CryptoKit
import Foundation
import Network
import Testing
@testable import T3Client
@testable import T3Transport

/// Forwarded ports against `TunnelServer`, a small stand-in for an environment's `/api/preview/tunnel`: real
/// sockets on this Mac, real bytes both ways.
@Suite(.serialized)
struct LoopbackTunnelTests {
    static let queue = DispatchQueue(label: "loopback-tunnel-tests")

    @Test(.timeLimit(.minutes(1)))
    func carriesBytesBothWaysOnTheSamePortWhenFree() async throws {
        let echo = try await TCPServer.echo()
        let free = try await Self.freePort()
        let server = try await TunnelServer(routes: [free: echo.port])
        let tunnel = LoopbackTunnel(access: server.access)
        let changes = TunnelLog<[PortForward]>()
        tunnel.observe { changes.append($0) }

        let forward = try await tunnel.forward(environmentId: "env", remotePort: free)
        #expect(forward.localPort == free)
        #expect(tunnel.forwards == [forward])
        #expect(changes.values.last == [forward])

        let client = try await Self.connect(forward.localPort)
        try await client.send(Data("hello".utf8))
        #expect(await Self.read(client, count: 5) == Data("hello".utf8))
        // A megabyte each way, through several frames.
        let big = Data((0..<1_048_576).map { UInt8($0 % 251) })
        try await client.send(big)
        #expect(await Self.read(client, count: big.count) == big)
        // The same forward again is the same forward.
        #expect(try await tunnel.forward(environmentId: "env", remotePort: free) == forward)
        client.close()
        tunnel.stopAll()
        #expect(changes.values.last == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedEndClosesTheOther() async throws {
        let upstream = try await TCPServer { pipe in
            // Answers once, then ends its side.
            guard let request = await pipe.receive(), !request.isEmpty else { return pipe.close() }
            try? await pipe.send(Data("bye".utf8))
            pipe.close()
        }
        let server = try await TunnelServer(routes: [4100: upstream.port])
        let tunnel = LoopbackTunnel(access: server.access, assumesRemote: true)
        let forward = try await tunnel.forward(environmentId: "env", remotePort: 4100)

        // The environment's end: what it sent arrives, then the end.
        let a = try await Self.connect(forward.localPort)
        try await a.send(Data("hi".utf8))
        #expect(await Self.read(a, count: 3) == Data("bye".utf8))
        #expect(await a.receive() == nil)
        a.close()

        // This machine's end: a half-close can't cross a WebSocket, so the tunnel closes.
        let b = try await Self.connect(forward.localPort)
        let tunnelsBefore = server.closedTunnels.values.count
        b.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        #expect(await eventually(seconds: 5) { server.closedTunnels.values.count > tunnelsBefore })
        #expect(await b.receive() == nil)
        b.close()
        tunnel.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func refusedPortsAndMissingAccessCloseTheConnection() async throws {
        let server = try await TunnelServer(routes: [:])
        let tunnel = LoopbackTunnel(access: server.access, assumesRemote: true)
        let forward = try await tunnel.forward(environmentId: "env", remotePort: 4200)
        let refused = try await Self.connect(forward.localPort)
        try? await refused.send(Data("GET / HTTP/1.1\r\n\r\n".utf8))
        #expect(await refused.receive() == nil)
        #expect(server.refusals.values.contains(4200))
        refused.close()
        tunnel.stopAll()

        // No ticket: closed without dialling.
        let none = LoopbackTunnel(access: { _ in nil }, assumesRemote: true)
        let other = try await none.forward(environmentId: "env", remotePort: 4201)
        let client = try await Self.connect(other.localPort)
        #expect(await client.receive() == nil)
        client.close()
        none.stopAll()

        // A wrong ticket is refused by the server.
        let stale = LoopbackTunnel(access: { _ in server.url(ticket: "stale") }, assumesRemote: true)
        let third = try await stale.forward(environmentId: "env", remotePort: 4202)
        let rejected = try await Self.connect(third.localPort)
        #expect(await rejected.receive() == nil)
        rejected.close()
        stale.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func sameMachineProbe() async throws {
        // A server that dials whatever port it is asked reaches this Mac's probe: the same machine.
        let local = try await TunnelServer(routes: [:], passThrough: true)
        let here = LoopbackTunnel(access: local.access)
        #expect(try await here.sharesLoopback(environmentId: "env"))
        await #expect(throws: LoopbackTunnelError.sameMachine(port: 4300)) {
            try await here.forward(environmentId: "env", remotePort: 4300)
        }
        #expect(here.forwards.isEmpty)

        // One that refuses the probe port is another machine.
        let remote = try await TunnelServer(routes: [:])
        let there = LoopbackTunnel(access: remote.access)
        #expect(try await there.sharesLoopback(environmentId: "env") == false)

        // One that takes the connection and answers is another machine's service.
        let answering = try await TCPServer { pipe in try? await pipe.send(Data("SSH-2.0\r\n".utf8)) }
        let taken = try await TunnelServer(routes: [:], fallback: answering.port)
        #expect(try await LoopbackTunnel(access: taken.access).sharesLoopback(environmentId: "env") == false)

        // No access: unknown, so no forward.
        let unknown = LoopbackTunnel(access: { _ in nil })
        await #expect(throws: LoopbackTunnelError.unavailable) { try await unknown.sharesLoopback(environmentId: "env") }
        await #expect(throws: LoopbackTunnelError.unavailable) { try await unknown.forward(environmentId: "env", remotePort: 4301) }
    }

    @Test(.timeLimit(.minutes(1)))
    func connectionLimit() async throws {
        let gate = Gate()
        let tunnel = LoopbackTunnel(access: { _ in await gate.wait(); return nil }, ownerCheck: { _, _ in true }, assumesRemote: true)
        let forward = try await tunnel.forward(environmentId: "env", remotePort: 4400)
        var held: [NWPipe] = []
        for _ in 0..<LoopbackTunnel.maxForwardConnections { held.append(try await Self.connect(forward.localPort)) }
        // Give the held ones time to reach the access request.
        try await Task.sleep(for: .milliseconds(300))
        let extra = try await Self.connect(forward.localPort)
        let ended = await LoopbackTunnel.withTimeout(.seconds(3)) { await extra.receive() == nil }
        #expect(ended == true)
        extra.close()
        await gate.open()
        for pipe in held { #expect(await pipe.receive() == nil); pipe.close() }
        // Once they're gone, new connections are served again.
        let after = try await Self.connect(forward.localPort)
        #expect(await LoopbackTunnel.withTimeout(.seconds(3)) { await after.receive() == nil } == true)
        after.close()
        tunnel.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func cleanupWhenTheEnvironmentDropsOrIsRemoved() async throws {
        let echo = try await TCPServer.echo()
        let server = try await TunnelServer(routes: [4500: echo.port, 4501: echo.port])
        let tunnel = LoopbackTunnel(access: server.access, assumesRemote: true)
        let first = try await tunnel.forward(environmentId: "env", remotePort: 4500)
        let second = try await tunnel.forward(environmentId: "env", remotePort: 4501)
        let other = try await tunnel.forward(environmentId: "other", remotePort: 4500)

        // The environment goes away: its tunnels end, the listener stays for when it is back.
        let a = try await Self.connect(first.localPort)
        try await a.send(Data("x".utf8))
        #expect(await Self.read(a, count: 1) == Data("x".utf8))
        server.dropAll()
        #expect(await a.receive() == nil)
        a.close()
        let b = try await Self.connect(first.localPort)
        try await b.send(Data("y".utf8))
        #expect(await Self.read(b, count: 1) == Data("y".utf8))

        // Removed: every forward of it stops, with its connections; other environments keep theirs.
        tunnel.stopForwards(environmentId: "env")
        #expect(await b.receive() == nil)
        b.close()
        #expect(tunnel.forwards == [other])
        #expect(await Self.refuses(first.localPort))
        #expect(await Self.refuses(second.localPort))
        let c = try await Self.connect(other.localPort)
        try await c.send(Data("z".utf8))
        #expect(await Self.read(c, count: 1) == Data("z".utf8))
        c.close()
        tunnel.stopAll()
    }

    @Test func listensOnlyOnLoopback() async throws {
        let tunnel = LoopbackTunnel(access: { _ in nil }, assumesRemote: true)
        let forward = try await tunnel.forward(environmentId: "env", remotePort: 4600)
        // 127.0.0.1 only: nothing answers on ::1 or on this Mac's other addresses.
        #expect(LoopbackPort.canListen(forward.localPort, host: "::1"))
        let v6 = NWPipe(NWConnection(host: "::1", port: NWEndpoint.Port(rawValue: UInt16(forward.localPort))!, using: .tcp))
        #expect((try? await v6.start(queue: Self.queue, timeout: .seconds(2))) == nil)
        tunnel.stopAll()
    }

    @Test func lsofOwner() {
        let client = LoopbackTunnel.Endpoint(address: "127.0.0.1", port: 52000)
        let listener = LoopbackTunnel.Endpoint(address: "127.0.0.1", port: 3000)
        let output = "p100\nu501\nf12\nn127.0.0.1:3000->127.0.0.1:52000\np200\nu502\nf7\nn127.0.0.1:52000->127.0.0.1:3000\n"
        #expect(ConnectionOwner.owner(lsof: output, client: client, listener: listener) == 502)
        #expect(ConnectionOwner.owner(lsof: "p1\nu501\nf3\nn127.0.0.1:1->127.0.0.1:2\n", client: client, listener: listener) == nil)
        #expect(ConnectionOwner.owner(lsof: "", client: client, listener: listener) == nil)
    }

    @Test func names() {
        for name in ["localhost", "LOCALHOST.", "app.localhost", "127.0.0.1", "127.4.5.6", "::1", "::ffff:127.0.0.1"] {
            #expect(LoopbackTunnel.isLoopbackName(name), "\(name)")
        }
        for name in ["example.com", "10.0.0.1", "::", "0.0.0.0", "localhost.example.com"] {
            #expect(!LoopbackTunnel.isLoopbackName(name), "\(name)")
        }
        #expect(PortForward.loopbackWebPort(URL(string: "http://localhost:5173/a?b")!) == 5173)
        #expect(PortForward.loopbackWebPort(URL(string: "https://127.0.0.1/")!) == 443)
        #expect(PortForward.loopbackWebPort(URL(string: "http://0.0.0.0:8080")!) == 8080)
        #expect(PortForward.loopbackWebPort(URL(string: "http://[::1]:3000")!) == 3000)
        #expect(PortForward.loopbackWebPort(URL(string: "http://example.com:3000")!) == nil)
        #expect(PortForward.loopbackWebPort(URL(string: "ws://localhost:3000")!) == nil)
        let forward = PortForward(environmentId: "e", remotePort: 3000, localPort: 49152)
        #expect(forward.url()?.absoluteString == "http://localhost:49152/")
        #expect(forward.url(for: "http://0.0.0.0:3000/app?x=1#y")?.absoluteString == "http://localhost:49152/app?x=1#y")
    }

    // MARK: Helpers

    static func connect(_ port: Int) async throws -> NWPipe {
        let pipe = NWPipe(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp))
        try await pipe.start(queue: queue, timeout: .seconds(5))
        return pipe
    }

    static func refuses(_ port: Int) async -> Bool { (try? await connect(port)) == nil }

    static func read(_ pipe: NWPipe, count: Int) async -> Data {
        var data = Data()
        while data.count < count, let chunk = await pipe.receive() { data += chunk }
        return data
    }

    static func freePort() async throws -> Int {
        let listener = try await LoopbackTunnel.listen(port: 0, queue: queue) { $0.cancel() }
        defer { listener.cancel() }
        return Int(listener.port!.rawValue)
    }
}

final class TunnelLog<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [T] = []
    func append(_ value: T) { lock.withLock { stored.append(value) } }
    var values: [T] { lock.withLock { stored } }
}

actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A TCP server on 127.0.0.1 that runs `serve` per connection.
final class TCPServer: @unchecked Sendable {
    let listener: NWListener
    var port: Int { Int(listener.port!.rawValue) }

    init(_ serve: @escaping @Sendable (NWPipe) async -> Void) async throws {
        listener = try await LoopbackTunnel.listen(port: 0, queue: LoopbackTunnelTests.queue) { connection in
            let pipe = NWPipe(connection)
            Task {
                guard (try? await pipe.start(queue: LoopbackTunnelTests.queue, timeout: .seconds(5))) != nil else { return }
                await serve(pipe)
            }
        }
    }

    static func echo() async throws -> TCPServer {
        try await TCPServer { pipe in
            while let chunk = await pipe.receive() {
                if chunk.isEmpty { continue }
                guard (try? await pipe.send(chunk)) != nil else { break }
            }
            pipe.close()
        }
    }

    deinit { listener.cancel() }
}

/// `/api/preview/tunnel` as PreviewTunnel.ts serves it: a `wsTicket`, a `port`, the port dialled before the upgrade,
/// 404 with `x-t3-tunnel-port-refused` when nothing listens, then raw bytes in binary frames.
final class TunnelServer: @unchecked Sendable {
    static let ticket = "test-ticket"
    let routes: [Int: Int]
    let passThrough: Bool
    let fallback: Int?
    let refusals = TunnelLog<Int>()
    let closedTunnels = TunnelLog<Int>()
    private var tcp: TCPServer!
    private let lock = NSLock()
    private var open: [ObjectIdentifier: NWPipe] = [:]

    /// `routes` maps a requested port to the port dialled here, so the "environment's" ports differ from this Mac's.
    init(routes: [Int: Int], passThrough: Bool = false, fallback: Int? = nil) async throws {
        self.routes = routes
        self.passThrough = passThrough
        self.fallback = fallback
        tcp = try await TCPServer { [weak self] pipe in await self?.handle(pipe) }
    }

    func url(ticket: String = TunnelServer.ticket) -> URL {
        URL(string: "ws://127.0.0.1:\(tcp.port)/api/preview/tunnel?wsTicket=\(ticket)")!
    }

    var access: LoopbackTunnel.Access { { [url = url()] _ in url } }

    /// Ends every tunnel, as the environment does when its session ends.
    func dropAll() {
        let pipes = lock.withLock { Array(open.values) }
        pipes.forEach { $0.close() }
    }

    private func handle(_ client: NWPipe) async {
        var buffer = Data()
        while buffer.range(of: Data("\r\n\r\n".utf8)) == nil, let chunk = await client.receive() { buffer += chunk }
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return client.close() }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        let rest = Data(buffer[end.upperBound...])
        let lines = head.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let query = URLComponents(string: target)?.queryItems ?? []
        let headers = Dictionary(lines.dropFirst().compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { a, _ in a })
        guard query.first(where: { $0.name == "wsTicket" })?.value == Self.ticket else {
            return await respond(client, "401 Unauthorized", headers: [])
        }
        guard let port = query.first(where: { $0.name == "port" })?.value.flatMap(Int.init), let key = headers["sec-websocket-key"] else {
            return await respond(client, "400 Bad Request", headers: [])
        }
        let dialled = routes[port] ?? (passThrough ? port : fallback)
        guard let dialled, let upstream = try? await LoopbackTunnelTests.connect(dialled) else {
            refusals.append(port)
            return await respond(client, "404 Not Found", headers: ["x-t3-tunnel-port-refused: 1"])
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        try? await client.send(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n".utf8))
        lock.withLock { open[ObjectIdentifier(client)] = client; open[ObjectIdentifier(upstream)] = upstream }
        let leftover = rest
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                // Frames from the client, unmasked, to the upstream.
                var frames = leftover
                while true {
                    while let frame = Self.takeFrame(&frames) {
                        switch frame.opcode {
                        case 0x0, 0x1, 0x2: guard (try? await upstream.send(frame.payload)) != nil else { return }
                        case 0x8: return
                        case 0x9: try? await client.send(Self.frame(0xA, frame.payload))
                        default: break
                        }
                    }
                    guard let chunk = await client.receive() else { return }
                    frames += chunk
                }
            }
            group.addTask {
                while let chunk = await upstream.receive() {
                    if chunk.isEmpty { continue }
                    guard (try? await client.send(Self.frame(0x2, chunk))) != nil else { return }
                }
            }
            await group.next()
            try? await client.send(Self.frame(0x8, Data([0x03, 0xE8])))
            client.close()
            upstream.close()
            await group.waitForAll()
        }
        lock.withLock { open[ObjectIdentifier(client)] = nil; open[ObjectIdentifier(upstream)] = nil }
        closedTunnels.append(port)
    }

    private func respond(_ client: NWPipe, _ status: String, headers: [String]) async {
        let head = (["HTTP/1.1 \(status)", "Content-Length: 0", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
        try? await client.send(Data(head.utf8))
        client.close()
    }

    static func frame(_ opcode: UInt8, _ payload: Data) -> Data {
        var out = Data([0x80 | opcode])
        switch payload.count {
        case ..<126: out.append(UInt8(payload.count))
        case ..<65_536: out.append(126); out.append(UInt8(payload.count >> 8)); out.append(UInt8(payload.count & 0xFF))
        default:
            out.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xFF)) }
        }
        return out + payload
    }

    /// The first whole frame in `buffer`, unmasked, removed from it.
    static func takeFrame(_ buffer: inout Data) -> (opcode: UInt8, payload: Data)? {
        let bytes = [UInt8](buffer)
        guard bytes.count >= 2 else { return nil }
        let opcode = bytes[0] & 0x0F
        let masked = bytes[1] & 0x80 != 0
        var length = Int(bytes[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3]); offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = bytes[2..<10].reduce(0) { $0 << 8 | Int($1) }; offset = 10
        }
        let maskOffset = offset
        if masked { offset += 4 }
        guard bytes.count >= offset + length else { return nil }
        var payload = Array(bytes[offset..<offset + length])
        if masked { for i in payload.indices { payload[i] ^= bytes[maskOffset + i % 4] } }
        buffer = Data(bytes[(offset + length)...])
        return (opcode, Data(payload))
    }
}
