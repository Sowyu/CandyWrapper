import Foundation
import Testing
@testable import T3Client
@testable import T3Transport
import T3Protocol

/// `ServerUpdater` against a fake server that plays T3's frames for each update path
/// (client-runtime state/server.ts:684-912, contracts server.ts:949-1003).
struct ServerUpdaterTests {
    final class Stages: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ServerUpdateStage] = []
        func add(_ s: ServerUpdateStage) { lock.withLock { if list.last != s { list.append(s) } } }
        var all: [ServerUpdateStage] { lock.withLock { list } }
    }

    /// The request with `tag` the client sent on `socket`.
    func request(_ socket: FakeSocket, _ tag: String) async -> RPCRequest? {
        @Sendable func find() -> RPCRequest? {
            for case .request(let r) in socket.sent where r.tag == tag { return r }
            return nil
        }
        _ = await eventually { find() != nil }
        return find()
    }

    func ready(_ version: String, outcome: [String: JSONValue]? = nil) -> JSONValue {
        var payload: [String: JSONValue] = ["at": .string("2026-10-14T00:00:00.000Z"),
                                            "environment": .object(["environmentId": .string("env"), "label": .string("box"), "serverVersion": .string(version),
                                                                    "capabilities": .object([:])])]
        if let outcome { payload["updateOutcome"] = .object(outcome) }
        return .object(["version": .number(1), "sequence": .number(2), "type": .string("ready"), "payload": .object(payload)])
    }

    func connected(_ outcomes: Int) async -> (ConnectionSupervisor, Harness) {
        let h = Harness(Array(repeating: .succeed, count: outcomes))
        let s = ConnectionSupervisor(dependencies: h.dependencies)
        await s.connect()
        _ = await eventually { await s.state.phase == .connected }
        return (s, h)
    }

    let old = "0.0.46-nightly.20261009.2861", new = "0.0.46-nightly.20261011.2994"

    @Test func bootServiceStreamsProgressRestartsAndChecksTheOutcome() async throws {
        let (s, h) = await connected(2)
        let stages = Stages()
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service"), "serverSelfUpdateProgress": .bool(true)])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        nudgeInterval: .milliseconds(10)) { stage, _ in stages.add(stage) }
        }
        let first = h.lastSocket!
        let call = try #require(await request(first, "server.updateServerWithProgress"))
        #expect(call.payload == .object(["targetVersion": .string(new)]))
        first.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("progress"), "stage": .string("downloading")])]))
        first.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("progress"), "stage": .string("installing")])]))
        let result: JSONValue = .object(["targetVersion": .string(new), "method": .string("boot-service"), "updateId": .string("u1")])
        first.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("complete"), "result": result])]))
        // The launcher stops the old process before the stream's exit arrives.
        #expect(await eventually { stages.all.last == .resuming })
        first.close()
        // The harness counts the attempt before it adds the socket, so wait for the new socket itself.
        #expect(await eventually { h.attemptCount == 2 && h.lastSocket !== first })
        let second = h.lastSocket!
        let lifecycle = try #require(await request(second, "subscribeServerLifecycle"))
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready(new, outcome: ["id": .string("u1"), "fromVersion": .string(old),
                                                                                    "targetVersion": .string(new), "status": .string("committed")])]))
        let done = try await update.value
        #expect(done.updateId == "u1")
        #expect(stages.all == [.downloading, .installing, .resuming])
    }

    /// A refused reconnect while the update restarts reads the server's startup answer: "Finishing update" (6360
    /// DesktopWindow.ts:286-297, httpResponseErrorGuard.ts:113-135).
    @Test func aRefusedReconnectReadsTheDatabaseUpgradeStep() async throws {
        let h = Harness([.succeed, .fail(ConnectionFailure.transient("503")), .succeed])
        let s = ConnectionSupervisor(dependencies: h.dependencies)
        await s.connect()
        _ = await eventually { await s.state.phase == .connected }
        final class Seen: @unchecked Sendable { let lock = NSLock(); var list: [DatabaseMigrationProgress?] = [] }
        let seen = Seen()
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("respawn")])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        nudgeInterval: .milliseconds(10),
                                        startupMigration: { DatabaseMigrationProgress(current: 3, total: 7, long: true) },
                                        onMigration: { p in seen.lock.withLock { seen.list.append(p) } }) { _, _ in }
        }
        let first = h.lastSocket!
        // The server drops the socket before its answer: the handoff.
        _ = try #require(await request(first, "server.updateServer"))
        first.close()
        #expect(await eventually { seen.lock.withLock { seen.list.contains(DatabaseMigrationProgress(current: 3, total: 7, long: true)) } })
        #expect(await eventually { h.lastSocket !== first })
        let second = h.lastSocket!
        let lifecycle = try #require(await request(second, "subscribeServerLifecycle"))
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready(new)]))
        _ = try await update.value
    }

    /// `DatabaseMigrationProgress` from a starting server's 503 body; a host's numbers are checked.
    @Test(arguments: [
        (#"{"status":"starting","migration":{"current":2,"total":5}}"#, DatabaseMigrationProgress(current: 2, total: 5)),
        (#"{"status":"starting","migration":{"current":5,"total":5,"long":true}}"#, DatabaseMigrationProgress(current: 5, total: 5, long: true)),
        (#"{"status":"starting","migration":null}"#, nil),
        (#"{"status":"starting","migration":{"current":0,"total":5}}"#, nil),
        (#"{"status":"starting","migration":{"current":6,"total":5}}"#, nil),
        (#"{"status":"starting","migration":{"current":1.5,"total":5}}"#, nil),
        (#"{"status":"starting","migration":{"current":1,"total":1e300}}"#, nil),
        (#"{"status":"ready","migration":{"current":1,"total":5}}"#, nil),
        (#"{"_tag":"EnvironmentHttpError"}"#, nil),
    ] as [(String, DatabaseMigrationProgress?)])
    func startupStatusBody(_ body: String, _ expected: DatabaseMigrationProgress?) {
        #expect(DatabaseMigrationProgress.fromStartupStatus(Data(body.utf8)) == expected)
    }

    @Test func aRolledBackUpdateFailsWithTheLaunchersReason() async throws {
        let (s, h) = await connected(2)
        let stages = Stages()
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service"), "serverSelfUpdateProgress": .bool(true)])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: true, capabilities: caps,
                                        nudgeInterval: .milliseconds(10)) { stage, _ in stages.add(stage) }
        }
        let first = h.lastSocket!
        let call = try #require(await request(first, "server.updateServerWithProgress"))
        #expect(call.payload == .object(["targetVersion": .string(new), "continueRunningThreads": .bool(true)]))
        let result: JSONValue = .object(["targetVersion": .string(new), "method": .string("boot-service"), "updateId": .string("u2")])
        first.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("complete"), "result": result])]))
        // A write that fails on the closed socket drops what hasn't been read, so close only once `complete` was.
        #expect(await eventually { stages.all.last == .resuming })
        first.close()
        // The harness counts the attempt before it adds the socket, so wait for the new socket itself.
        #expect(await eventually { h.attemptCount == 2 && h.lastSocket !== first })
        let second = h.lastSocket!
        let lifecycle = try #require(await request(second, "subscribeServerLifecycle"))
        // The old version's replayed ready event does not match the update id and is skipped.
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready(old)]))
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready(old, outcome: ["id": .string("u2"), "fromVersion": .string(old), "targetVersion": .string(new),
                                                                                    "status": .string("rolled-back"), "reason": .string("Trial did not become ready.")])]))
        await #expect(throws: ServerUpdater.Failure("Trial did not become ready.")) { try await update.value }
    }

    /// The update's one-second retry, decided on while the connection waited, used to cancel the attempt that had
    /// started in the meantime.
    @Test func aLateRetryLeavesARunningAttemptAlone() async throws {
        let calls = CallCounter()
        let s = ConnectionSupervisor(dependencies: .init(connect: {
            _ = await calls.next()
            try await Task.sleep(for: .seconds(3600))
            throw ConnectionFailure.transient("never")
        }))
        await s.connect()
        #expect(await eventually { await calls.count == 1 })
        #expect(await s.state.phase == .connecting)
        await s.retryIfWaiting()
        await settle()
        #expect(await calls.count == 1)
        await s.disconnect()
    }

    @Test func aTypedFailureReadsLikeT3() async throws {
        let (s, h) = await connected(1)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service")])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps) { _, _ in }
        }
        let socket = h.lastSocket!
        let call = try #require(await request(socket, "server.updateServer"))
        let error = RPCTypedError(tag: "ServerSelfUpdateError", fields: ["reason": .string("A server update is already in progress.")])
        socket.deliver(.exit(requestId: call.id, exit: .failure([.fail(error)])))
        await #expect(throws: ServerUpdater.Failure("Server update failed: A server update is already in progress.")) { try await update.value }
    }

    /// A Stable/Nightly switch sends the desktop track and the checked migration with the target (ServerUpdateAction.tsx:146-156).
    @Test func aTrackSwitchCarriesTheChannelAndMigration() async throws {
        let (s, h) = await connected(1)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service")])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        channel: "nightly", targetDatabaseMigration: 42) { _, _ in }
        }
        let socket = h.lastSocket!
        let call = try #require(await request(socket, "server.updateServer"))
        #expect(call.payload == .object(["targetVersion": .string(new), "channel": .string("nightly"), "targetDatabaseMigration": .number(42)]))
        let error = RPCTypedError(tag: "ServerSelfUpdateError", fields: ["reason": .string("stop here")])
        socket.deliver(.exit(requestId: call.id, exit: .failure([.fail(error)])))
        _ = try? await update.value
    }

    /// Older servers can drop the socket before the unary answer; the ready event's version proves it.
    @Test func aLegacyUnaryHandoffLossCountsAsAccepted() async throws {
        let (s, h) = await connected(2)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("respawn")])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        nudgeInterval: .milliseconds(10)) { _, _ in }
        }
        let first = h.lastSocket!
        _ = try #require(await request(first, "server.updateServer"))
        first.close()
        // The harness counts the attempt before it adds the socket, so wait for the new socket itself.
        #expect(await eventually { h.attemptCount == 2 && h.lastSocket !== first })
        let second = h.lastSocket!
        let lifecycle = try #require(await request(second, "subscribeServerLifecycle"))
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready(new)]))
        let done = try await update.value
        #expect(done == ServerSelfUpdateResult(targetVersion: new, method: "respawn"))
    }

    @Test func aDesktopAppGetsTheCommitTokenThenComesBackOnTheTarget() async throws {
        let (s, h) = await connected(2)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("desktop-managed"), "desktopAppUpdate": .bool(true),
                                             "serverSelfUpdateProgress": .bool(true)])
        #expect(caps.canUpdateRemotely)
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        nudgeInterval: .milliseconds(10)) { _, _ in }
        }
        let first = h.lastSocket!
        let call = try #require(await request(first, "server.updateServerWithProgress"))
        let result: JSONValue = .object(["targetVersion": .string("0.0.47"), "method": .string("desktop-app"), "desktopUpdateToken": .string("tok")])
        first.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("complete"), "result": result])]))
        first.deliver(.exit(requestId: call.id, exit: .success(.null)))
        let commit = try #require(await request(first, "server.commitDesktopUpdate"))
        #expect(commit.payload == .object(["requestId": .string("tok")]))
        // The commit never answers: the app quits and takes the socket with it.
        first.close()
        // The harness counts the attempt before it adds the socket, so wait for the new socket itself.
        #expect(await eventually { h.attemptCount == 2 && h.lastSocket !== first })
        let second = h.lastSocket!
        let lifecycle = try #require(await request(second, "subscribeServerLifecycle"))
        second.deliver(.chunk(requestId: lifecycle.id, values: [ready("0.0.47")]))
        let done = try await update.value
        #expect(done.targetVersion == "0.0.47")
    }

    @Test func noReadyEventTimesOut() async throws {
        let (s, h) = await connected(1)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service")])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps,
                                        resumeTimeout: .milliseconds(200)) { _, _ in }
        }
        let socket = h.lastSocket!
        let call = try #require(await request(socket, "server.updateServer"))
        socket.deliver(.exit(requestId: call.id, exit: .success(.object(["targetVersion": .string(new), "method": .string("boot-service"), "updateId": .string("u3")]))))
        await #expect(throws: ServerUpdater.Failure("The server did not resume on t3@\(new).")) { try await update.value }
    }

    /// A protocol 1 host (0.0.45): a bare socket carries the update, then the descriptor proves the restart
    /// (outdatedHostUpdate.ts:49-205).
    @Test func anOutdatedHostUpdatesOverABareSocket() async throws {
        let socket = FakeSocket()
        let connection = RPCConnection(socket: socket)
        await connection.start()
        final class Descriptors: @unchecked Sendable {
            let lock = NSLock(); var answers: [Int?]
            init(_ a: [Int?]) { answers = a }
            func next() throws -> EnvironmentDescriptor {
                let v = lock.withLock { answers.count > 1 ? answers.removeFirst() : answers[0] }
                guard let v else { throw URLError(.cannotConnectToHost) }
                let json = #"{"environmentId":"env","label":"box","serverVersion":"\#(v == 2 ? "2.0.0" : "0.0.45")","orchestrationProtocolVersion":\#(v),"capabilities":{}}"#
                return try JSONDecoder().decode(EnvironmentDescriptor.self, from: Data(json.utf8))
            }
        }
        let descriptors = Descriptors([1, nil, 2])
        let stages = Stages()
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service"), "serverSelfUpdateProgress": .bool(true)])
        let update = Task {
            try await ServerUpdater.runOutdated(connect: { connection }, descriptor: { try descriptors.next() }, environmentId: "env", label: "box",
                                                targetVersion: "2.0.0", capabilities: caps, pollInterval: .milliseconds(10)) { s, _ in stages.add(s) }
        }
        let call = try #require(await request(socket, "server.updateServerWithProgress"))
        #expect(call.payload == .object(["targetVersion": .string("2.0.0")]))
        socket.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("complete"),
                                                                     "result": .object(["targetVersion": .string("2.0.0"), "method": .string("boot-service")])])]))
        socket.close()
        #expect(try await update.value == "2.0.0")
        #expect(stages.all == [.downloading, .resuming])
    }

    @Test func anOutdatedHostThatCannotUpdateItselfSaysSo() async {
        await #expect(throws: ServerUpdater.Failure("Update T3 Code on box manually; it cannot update itself.")) {
            try await ServerUpdater.runOutdated(connect: { throw CancellationError() }, descriptor: { throw CancellationError() },
                                                environmentId: "env", label: "box", targetVersion: "2.0.0",
                                                capabilities: ServerUpdateCapabilities()) { _, _ in }
        }
    }

    @Test func aStreamThatEndsWithoutCompleteFails() async throws {
        let (s, h) = await connected(1)
        let caps = ServerUpdateCapabilities(["serverSelfUpdate": .string("boot-service"), "serverSelfUpdateProgress": .bool(true)])
        let update = Task {
            try await ServerUpdater.run(supervisor: s, targetVersion: new, continueRunningThreads: false, capabilities: caps) { _, _ in }
        }
        let socket = h.lastSocket!
        let call = try #require(await request(socket, "server.updateServerWithProgress"))
        socket.deliver(.chunk(requestId: call.id, values: [.object(["type": .string("progress"), "stage": .string("downloading")])]))
        socket.deliver(.exit(requestId: call.id, exit: .success(.null)))
        await #expect(throws: ServerUpdater.Failure("The t3@\(new) update ended before the server accepted the restart.")) { try await update.value }
    }
}
