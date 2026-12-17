import Foundation
import Testing
@testable import T3Client
@testable import T3Transport
import T3Protocol

/// `server.reportClientActivity` as T3's web client sends it (web lib/backgroundActivityReporter.ts at 6360).
struct ClientActivityTests {
    /// Short waits (the 250 ms debounce, the 2 s retry) run at once; the 75 s renewal parks.
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var sockets: [FakeSocket] = []
        var last: FakeSocket? { lock.withLock { sockets.last } }
    }

    private func make() -> (ConnectionSupervisor, Box) {
        let box = Box()
        let deps = ConnectionSupervisor.Dependencies(
            connect: {
                let socket = FakeSocket()
                box.lock.withLock { box.sockets.append(socket) }
                let c = RPCConnection(socket: socket)
                await c.start()
                return c
            },
            sleep: { d in if d >= .seconds(10) { try await Task.sleep(for: .seconds(3600)) } })
        return (ConnectionSupervisor(dependencies: deps), box)
    }

    private func reports(_ socket: FakeSocket?) -> [RPCRequest] {
        (socket?.sent ?? []).compactMap { if case .request(let r) = $0, r.tag == "server.reportClientActivity" { r } else { nil } }
    }

    @Test func scopesFollowT3Subscriptions() {
        let table: [(String, JSONValue, String?)] = [
            (VcsRPC.subscribeStatus, VcsRPC.cwd("/r"), "vcs-status|/r"),
            (VcsRPC.subscribeStatus, VcsRPC.summaryStatusInput(cwd: "/r"), nil),
            ("subscribeResourceTelemetry", .object([:]), "diagnostics"),
            ("orchestration.subscribeShell", .object([:]), nil),
        ]
        for (tag, payload, key) in table {
            #expect(ClientActivityState.scope(forSubscription: tag, payload: payload).map(ClientActivityState.key) == key)
        }
    }

    @Test func reportsOnConnectWithRetainedScopesAndStopsRenewingWhenInactive() async throws {
        let (supervisor, box) = make()
        await supervisor.startActivityReports(environmentId: "env-1", visible: true, active: true)
        await supervisor.connect()
        #expect(await eventually { reports(box.last).count == 1 })
        var first = try #require(reports(box.last).first)
        box.last?.deliver(.exit(requestId: first.id, exit: .success(.null)))
        #expect(first.payload["clientKind"] == .string("desktop-renderer"))
        #expect(first.payload["environmentId"] == .string("env-1"))
        #expect(first.payload["focused"] == .bool(true))
        #expect(first.payload["ttlMs"] == .number(120_000))
        #expect(first.payload["scopes"] == .array([.object(["type": .string("provider-status")])]))
        #expect(await supervisor.activity.renewal != nil)
        // A covered window stops the renewals even while the app is active; showing it again starts them.
        await supervisor.activityVisibilityChanged(false)
        #expect(await supervisor.activity.renewal == nil)
        await supervisor.activityVisibilityChanged(true)
        #expect(await supervisor.activity.renewal != nil)

        let status = supervisor.subscribe(VcsRPC.subscribeStatus, payload: { VcsRPC.cwd("/repo") }) { _ in }
        #expect(await eventually { reports(box.last).count == 2 })
        first = reports(box.last)[1]
        box.last?.deliver(.exit(requestId: first.id, exit: .success(.null)))
        #expect(first.payload["scopes"]?.arrayValue?.last == .object(["type": .string("vcs-status"), "cwd": .string("/repo")]))

        await supervisor.applicationResignedActive()
        #expect(await eventually { reports(box.last).count == 3 })
        #expect(reports(box.last)[2].payload["focused"] == .bool(false))
        #expect(await supervisor.activity.renewal == nil)
        status.cancel()
        await supervisor.disconnect()
    }

    /// An older server answers the unknown method with a defect; the session asks no more.
    @Test func refusalStaysQuietForTheSession() async throws {
        let (supervisor, box) = make()
        await supervisor.startActivityReports(environmentId: nil, visible: true, active: true)
        await supervisor.connect()
        #expect(await eventually { reports(box.last).count == 1 })
        let request = try #require(reports(box.last).first)
        box.last?.deliver(.exit(requestId: request.id, exit: .failure([.die(.string("Unknown tag"))])))
        #expect(await eventually { await supervisor.activity.refusedGeneration == 1 })
        #expect(await supervisor.activity.renewal == nil)
        await supervisor.applicationResignedActive()
        await supervisor.wakeup(.applicationActive)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports(box.last).count == 1)
        await supervisor.disconnect()
    }

    @Test func sendsNothingUntilStarted() async throws {
        let (supervisor, box) = make()
        await supervisor.connect()
        #expect(await eventually { box.last != nil })
        await supervisor.applicationResignedActive()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports(box.last).isEmpty)
        await supervisor.disconnect()
    }
}
