import Foundation
import Testing
@testable import T3Client

/// The browser's owner keeps its client, and the client's event closures reach back to the owner
/// (BrowserController's `Stream`). Stopping the client must break that loop so both go away.
@MainActor
struct PreviewStreamClientTests {
    final class Owner {
        var client: PreviewStreamClient?
        var messages = 0
    }

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    func makeOwner(urlCalls: Calls = Calls()) -> Owner {
        let owner = Owner()
        var events = PreviewStreamClient.Events()
        events.onMessage = { _ in owner.messages += 1 }
        events.onUnauthorized = { _ = owner }
        owner.client = PreviewStreamClient(maxWidth: 800, maxHeight: 600, url: { _, _ in urlCalls.bump(); throw URLError(.badURL) }, events: events)
        return owner
    }

    @Test func stoppedClientIsReleased() async throws {
        weak var owner: Owner?
        weak var client: PreviewStreamClient?
        let calls = Calls()
        do {
            let o = makeOwner(urlCalls: calls)
            owner = o
            client = o.client
            o.client?.start()
            // Stop while the run loop sleeps before its retry.
            #expect(await eventually { calls.count > 0 })
            o.client?.stop()
        }
        // The run task lets go of the client once its cancelled retry sleep returns.
        for _ in 0..<1500 where owner != nil || client != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(owner == nil)
        #expect(client == nil)
    }

    /// serverBrowserStream.test.ts "changes the frame cap in place only on a server that supports it": without the
    /// server's `frameCapSupported` the caller reconnects, and the next connection asks for the new cap.
    @Test func frameCapNeedsServerSupport() {
        let o = makeOwner()
        #expect(o.client?.setFrameCap(maxWidth: 800, maxHeight: 600) == true)
        #expect(o.client?.setFrameCap(maxWidth: 1200, maxHeight: 900) == false)
        #expect(o.client?.maxWidth == 1200 && o.client?.maxHeight == 900)
        o.client?.stop()
    }

    @Test func neverStartedClientIsReleasedAfterStop() {
        weak var owner: Owner?
        do {
            let o = makeOwner()
            owner = o
            o.client?.stop()
        }
        #expect(owner == nil)
    }
}
