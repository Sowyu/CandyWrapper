import Foundation
import Network
import Testing
@testable import T3Client
@testable import T3Transport

/// One real HTTP request through a forward to the 6316 sandbox's `/api/preview/tunnel` (127.0.0.1:47392). The
/// sandbox runs on this Mac, so the same-machine rule is skipped here only. Opt-in: scripts/test-integration.
@Suite(.serialized, .integration)
struct LoopbackTunnelIntegrationTests {
    static let baseURL = URL(string: ProcessInfo.processInfo.environment["CW_TUNNEL_SANDBOX_URL"] ?? "http://127.0.0.1:47392")!
    static let tokenFile = ProcessInfo.processInfo.environment["CW_TUNNEL_SANDBOX_TOKEN"].map { URL(filePath: $0) }
        ?? URL(filePath: NSHomeDirectory()).appending(path: "CandyWrapper-research/sandbox-6316/session.token")

    @Test(.timeLimit(.minutes(1)))
    func httpRequestThroughARealTunnel() async throws {
        var configured = EnvironmentHTTP(baseURL: Self.baseURL)
        configured.timeout = 5
        let http = configured
        let token = try #require(try? String(contentsOf: Self.tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                                 "start the 6316 sandbox server first")
        let page = try await TCPServer { pipe in
            var request = Data()
            while request.range(of: Data("\r\n\r\n".utf8)) == nil, let chunk = await pipe.receive() { request += chunk }
            let body = "through the tunnel"
            try? await pipe.send(Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8))
            pipe.close()
        }
        let base = Self.baseURL
        let tunnel = LoopbackTunnel(access: { _ in
            guard let ticket = try? await http.webSocketTicket(token: token),
                  var c = URLComponents(url: base.appending(path: "api/preview/tunnel"), resolvingAgainstBaseURL: false) else { return nil }
            c.scheme = base.scheme == "https" ? "wss" : "ws"
            c.queryItems = [URLQueryItem(name: "wsTicket", value: ticket.ticket)]
            return c.url
        }, assumesRemote: true)
        // The real probe agrees that the sandbox shares this Mac's loopback.
        #expect(try await tunnel.sharesLoopback(environmentId: "sandbox"))

        let forward = try await tunnel.forward(environmentId: "sandbox", remotePort: page.port)
        let url = try #require(forward.url(for: "http://localhost:\(page.port)/hello"))
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "through the tunnel")
        tunnel.stopAll()
    }
}
