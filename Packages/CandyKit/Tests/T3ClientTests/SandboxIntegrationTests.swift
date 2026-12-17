import Foundation
import Testing
@testable import T3Client
@testable import T3Transport
import T3Protocol

/// Runs against the sandbox server from scripts/sandbox-server (127.0.0.1:47391). Never points at the
/// live service. Opt-in: scripts/test-integration, which fails here when the sandbox isn't running.
@Suite(.serialized, .integration)
struct SandboxIntegrationTests {
    // CW_SANDBOX_URL and CW_SANDBOX_TOKEN point it at another sandbox, like the 4928 one on 47392.
    static let baseURL = URL(string: ProcessInfo.processInfo.environment["CW_SANDBOX_URL"] ?? "http://127.0.0.1:47391")!
    // From the home folder, not from this file: a worktree under /tmp has no CandyWrapper-research beside it.
    static let tokenFile = ProcessInfo.processInfo.environment["CW_SANDBOX_TOKEN"].map { URL(filePath: $0) }
        ?? URL(filePath: NSHomeDirectory()).appending(path: "CandyWrapper-research/sandbox/session.token")

    /// Descriptor and cached bearer, or nil when the sandbox isn't usable.
    static func sandbox() async -> (EnvironmentHTTP, EnvironmentDescriptor, String)? {
        var http = EnvironmentHTTP(baseURL: baseURL)
        http.timeout = 2
        guard let descriptor = try? await http.descriptor(),
              let token = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              let session = try? await http.session(token: token), session.authenticated
        else { return nil }
        return (http, descriptor, token)
    }

    /// The server decodes our activity report (contracts background.ts:67-80) and answers it.
    @Test(.timeLimit(.minutes(1)))
    func clientActivityReportIsAccepted() async throws {
        let (http, descriptor, token) = try #require(await Self.sandbox(), "start scripts/sandbox-server first")
        let supervisor = ConnectionSupervisor(dependencies: .init(connect: ConnectionSupervisor.directConnector(
            http: http, environmentId: descriptor.environmentId,
            identity: ClientIdentity(appVersion: "0.0.0-candykit-test"), token: { token })))
        await supervisor.startActivityReports(environmentId: descriptor.environmentId, visible: true, active: true)
        let status = supervisor.subscribe(VcsRPC.subscribeStatus, payload: { VcsRPC.cwd(NSHomeDirectory()) }) { _ in }
        await supervisor.connect()
        #expect(await eventually(seconds: 20) {
            let activity = await supervisor.activity
            return activity.lastSent != nil || activity.refusedGeneration != nil
        })
        #expect(await supervisor.activity.refusedGeneration == nil)
        #expect(await supervisor.activity.scopes.count == 1)
        status.cancel()
        await supervisor.disconnect()
    }

    @Test(.timeLimit(.minutes(2)))
    func connectSubscribeInterruptAndReconnect() async throws {
        let (http, descriptor, token) = try #require(await Self.sandbox(), "start scripts/sandbox-server first")
        #expect(descriptor.isCompatible)
        let ticket = try await http.webSocketTicket(token: token)
        #expect(!ticket.ticket.isEmpty)

        let supervisor = ConnectionSupervisor(dependencies: .init(connect: ConnectionSupervisor.directConnector(
            http: http, environmentId: descriptor.environmentId,
            identity: ClientIdentity(appVersion: "0.0.0-candykit-test"), token: { token })))
        await supervisor.connect()
        #expect(await eventually(seconds: 30) { await supervisor.state.phase == .connected })

        let config = try await supervisor.request("server.getConfig")
        #expect(config["environment"]?["environmentId"]?.stringValue == descriptor.environmentId)

        let connection = try #require(await supervisor.currentConnection)
        var kinds: [String] = []
        do {
            let shell = await connection.stream("orchestration.subscribeShell", payload: .object(["requestCompletionMarker": .bool(true)]))
            for try await item in shell {
                let kind = item["kind"]?.stringValue ?? "?"
                kinds.append(kind)
                if kind == "synchronized" { break }
            }
        }
        // Leaving the scope dropped the stream, which sent Interrupt. The session stays usable.
        #expect(kinds.first == "snapshot")
        #expect(kinds.last == "synchronized")
        _ = try await connection.request("server.probe")

        // Unknown tags fail only that request, as a Die.
        do {
            _ = try await connection.request("projects.list")
            Issue.record("expected a Die")
        } catch let e as RPCClientError {
            guard case .failure(let causes) = e, case .die = causes.first else {
                Issue.record("expected Die, got \(e)")
                return
            }
        }

        await connection.close(reason: "integration test")
        #expect(await eventually(seconds: 30) {
            let s = await supervisor.state
            return s.generation == 2 && s.phase == .connected
        })
        _ = try await supervisor.request("server.probe")
        await supervisor.disconnect()
        #expect(await supervisor.state.status == .available)
    }
}
