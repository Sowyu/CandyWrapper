import AppKit
import Testing
import T3Protocol
@testable import Features

/// `parseThreadLinkHref(href, appOrigins)` (6360 shared/src/threadLinks.test.ts, e67464b51d).
@MainActor
struct AppOriginThreadLinks6360Tests {
    @Test func readsEitherThreadRouteOnAnAppOriginAndNothingElseThere() {
        let origins = ["https://t3.example.com:8443"]
        for path in ["/threads/env-1/thread-1", "/env-1/thread-1"] {
            let link = ThreadLink(href: "https://t3.example.com:8443\(path)", appOrigins: origins)
            #expect(link?.environmentId == "env-1" && link?.threadId == "thread-1" && link?.hosted == true)
            #expect(ThreadLink(href: "https://t3.example.com:8443\(path)", appOrigins: []) == nil)
            #expect(ThreadLink(href: "https://t3.example.com:9443\(path)", appOrigins: origins) == nil)
            #expect(ThreadLink(href: "https://t3.example.com:8443\(path)?x=1", appOrigins: origins) == nil)
        }
        for path in ["/api/environment", "/settings/about", "/draft/draft-1", "/a/b/c"] {
            #expect(ThreadLink(href: "https://t3.example.com:8443\(path)", appOrigins: origins) == nil)
        }
        // A base URL with a trailing slash and a default port names the same origin.
        #expect(ThreadLink(href: "http://127.0.0.1/e/t", appOrigins: ["http://127.0.0.1:80/"]) != nil)
        #expect(ThreadLink(href: "https://t3.example.com:8443/env-1/thread-1#x", appOrigins: origins) == nil)
        // The other forms read as before.
        #expect(ThreadLink(href: "t3-thread://v2/env/thread", appOrigins: origins)?.threadId == "thread")
        #expect(ThreadLink(href: "https://app.t3.codes/threads/env/thread", appOrigins: origins)?.environmentId == "env")
    }

    @Test func aLinkToTheMessageServerDrawsAsAThreadChip() {
        let origin = "http://127.0.0.1:47392/"
        let doc = MarkdownDocument(parsing: "[Short](http://127.0.0.1:47392/env-1/thread-1) and <http://127.0.0.1:47392/threads/env-1/thread-2> and [Elsewhere](http://127.0.0.1:47393/env-1/thread-1)")
        var lookedUp: [String] = []
        let chips = MarkdownContextChips.links(in: doc, environmentId: "env-1", appOrigins: [origin]) { key in
            lookedUp.append(key)
            return nil
        }
        #expect(lookedUp == ["t3-thread://v2/env-1/thread-1", "t3-thread://v2/env-1/thread-2"])
        #expect(chips?.appOrigins == [origin])
        // An autolink's text is its own URL, which is no label.
        let chip = chips?.threadLinkChip(threadId: "t3-thread://v2/env-1/thread-2", label: "http://127.0.0.1:47392/threads/env-1/thread-2")
        #expect(chip?.look.label == "Thread no longer available")
        #expect(MarkdownContextChips.links(in: doc, environmentId: "env-1") { _ in nil } == nil)
    }
}
