import Testing
@testable import Features
import T3Protocol

/// #48407: an import that made the thread but failed to copy history keeps Delete off and Import open for a retry.
@MainActor @Suite struct ProviderAcpSessionsTests {
    let session: JSONValue = .object(["sessionId": .string("s1"), "importedThreadId": .null])
    let other: JSONValue = .object(["sessionId": .string("s2")])

    @Test func failedHistoryCopyRecordsTheOwnerThread() {
        let error = RPCTypedError(tag: "AcpRegistryOperationError", fields: ["message": .string("copy failed"), "threadId": .string("t1")])
        let thread = ProviderAcpSessionsView.ownerThread(of: error)
        #expect(thread == .string("t1"))
        let updated = ProviderAcpSessionsView.recordOwnership([session, other], sessionId: .string("s1"), threadId: thread, pending: true)
        #expect(updated[0]["importedThreadId"] == .string("t1"))
        #expect(ProviderAcpSessionsView.needsImport(updated[0]))
        #expect(updated[1] == other)
    }

    @Test func otherFailuresLeaveTheSessionFree() {
        #expect(ProviderAcpSessionsView.ownerThread(of: RPCTypedError(tag: "AcpRegistryOperationError", fields: ["message": .string("x")])) == nil)
        #expect(ProviderAcpSessionsView.ownerThread(of: RPCTypedError(tag: "OtherError", fields: ["threadId": .string("t1")])) == nil)
        let done = ProviderAcpSessionsView.recordOwnership([session], sessionId: .string("s1"), threadId: .string("t1"), pending: false)
        #expect(!ProviderAcpSessionsView.needsImport(done[0]))
        #expect(ProviderAcpSessionsView.needsImport(session))
    }
}
