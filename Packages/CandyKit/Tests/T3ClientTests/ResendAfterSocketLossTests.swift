import Foundation
import Testing
@testable import T3Client
@testable import T3Transport
import T3Protocol

/// `resendAfterSocketLoss` (client-runtime operations/commands.ts at 6347): a command whose reply died with the socket
/// goes again, same command id, on the next session, and gives up once the supervisor stops trying.
struct ResendAfterSocketLossTests {
    private static func dispatches(_ socket: FakeSocket?) -> [RPCRequest] {
        socket?.sent.compactMap { if case .request(let r) = $0, r.tag == "orchestration.dispatchCommand" { r } else { nil } } ?? []
    }

    private static let command: JSONValue = .object(["type": .string("message.dispatch"), "commandId": .string("cmd-1")])

    @Test func aCommandLostWithTheSocketGoesAgainWithTheSameId() async throws {
        let h = Harness([.succeed, .succeed])
        let s = ConnectionSupervisor(dependencies: h.dependencies)
        await s.connect()
        #expect(await eventually { await s.state.phase == .connected })
        let first = h.lastSocket!
        let send = Task { try await s.resendAfterSocketLoss { try await s.request("orchestration.dispatchCommand", payload: Self.command) } }
        #expect(await eventually { Self.dispatches(first).count == 1 })
        first.close()
        #expect(await eventually { h.lastSocket !== first && Self.dispatches(h.lastSocket).count == 1 })
        let second = h.lastSocket!
        let resent = Self.dispatches(second)[0]
        #expect(resent.payload == Self.command)
        second.deliver(.exit(requestId: resent.id, exit: .success(.object(["sequence": .number(7)]))))
        #expect(try await send.value == .object(["sequence": .number(7)]))
        await s.disconnect()
    }

    @Test func aStoppedConnectionGivesUpInsteadOfWaiting() async {
        let h = Harness([.succeed])
        let s = ConnectionSupervisor(dependencies: h.dependencies)
        await s.connect()
        #expect(await eventually { await s.state.phase == .connected })
        let first = h.lastSocket!
        let send = Task { try await s.resendAfterSocketLoss { try await s.request("orchestration.dispatchCommand", payload: Self.command) } }
        #expect(await eventually { Self.dispatches(first).count == 1 })
        first.close()
        #expect(await eventually { await s.state.phase != .connected })
        await s.disconnect()
        await #expect(throws: RPCClientError.self) { try await send.value }
    }

    @Test func aCallWithNoSessionFailsAtOnce() async {
        let s = ConnectionSupervisor(dependencies: Harness([]).dependencies)
        await #expect(throws: RPCClientError.self) {
            try await s.resendAfterSocketLoss { try await s.request("orchestration.dispatchCommand", payload: Self.command) }
        }
    }

    @Test func aRejectedCommandIsNotResent() async {
        let h = Harness([.succeed, .succeed])
        let s = ConnectionSupervisor(dependencies: h.dependencies)
        await s.connect()
        #expect(await eventually { await s.state.phase == .connected })
        let socket = h.lastSocket!
        let send = Task { try await s.resendAfterSocketLoss { try await s.request("orchestration.dispatchCommand", payload: Self.command) } }
        #expect(await eventually { Self.dispatches(socket).count == 1 })
        socket.deliver(.exit(requestId: Self.dispatches(socket)[0].id, exit: .failure([.fail(RPCTypedError(tag: "OrchestrationDispatchCommandError", fields: [:]))])))
        await #expect(throws: RPCClientError.self) { try await send.value }
        #expect(Self.dispatches(socket).count == 1)
        await s.disconnect()
    }
}
