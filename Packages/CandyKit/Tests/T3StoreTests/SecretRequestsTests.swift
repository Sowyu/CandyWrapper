import Testing
@testable import T3Store

/// T3 6347 secretRequest.test.ts `secretRequestReasonParts`, `secretRequestLink` and #44810's bracketed sign-in URLs.
struct SecretRequestReasonPartsTests {
    @Test func reasonPartsNameTheLinkOnce() {
        let cases: [(url: String?, reason: String, before: String, href: String?, after: String)] = [
            (nil, "Go to https://A.dev?state=abc.", "Go to ", "https://a.dev/?state=abc", "."),
            ("https://a.dev/keys", "Skip https://a.dev/keys_ and https://a.dev/keys/ for [https://a.dev/keys](https://a.dev/keys).",
             "Skip https://a.dev/keys_ and https://a.dev/keys/ for ", "https://a.dev/keys", "."),
            (nil, "Sign in at https://a.dev/login. Then paste it.", "Sign in at ", "https://a.dev/login", ". Then paste it."),
            ("https://a.dev", "Open https://a.dev to sign in", "Open ", "https://a.dev/", " to sign in"),
            ("https://a.dev/keys", "to create checkouts ", "to create checkouts ", "https://a.dev/keys", ""),
            ("https://a.dev", "Not https://a.dev-old or https://a.dev.io: open https://a.dev, then paste.",
             "Not https://a.dev-old or https://a.dev.io: open ", "https://a.dev/", ", then paste."),
            (nil, "Did you open https://a.dev? Paste it.", "Did you open ", "https://a.dev/", "? Paste it."),
            (nil, "Open [keys](https://a.dev/keys) and copy one.", "Open keys (", "https://a.dev/keys", ") and copy one."),
            ("https://a.dev", "Use https://b.dev/?next=https://a.dev", "Use https://b.dev/?next=https://a.dev ", "https://a.dev/", ""),
            (nil, "Paste the code.", "Paste the code.", nil, ""),
        ]
        for c in cases {
            let p = SecretRequests.reasonParts(url: c.url, reason: c.reason)
            #expect(p.before == c.before && p.after == c.after, "\(c.reason)")
            #expect(p.link?.href == c.href, "\(c.reason)")
        }
        for (reason, href) in [
            ("Open https://[2001:db8::1]:8443/setup to continue.", "https://[2001:db8::1]:8443/setup"),
            ("Visit https://example.org/setup?scope[]=repo to continue.", "https://example.org/setup?scope[]=repo"),
            ("Open [https://a.dev/x?scope[]=repo](https://a.dev/x?scope[]=repo) and sign in.", "https://a.dev/x?scope[]=repo"),
        ] { #expect(SecretRequests.link(url: nil, reason: reason)?.href == href, "\(reason)") }
        let url = "https://a.dev/page_(keys)"
        let after = String(repeating: ")", count: 32_000) + "."
        let p = SecretRequests.reasonParts(url: url, reason: "Open " + url + after)
        #expect(p.before == "Open " && p.link?.host == "a.dev" && p.after == after)
    }

    @Test func variableNamesBecomeAPrefix() {
        #expect(SecretRequests.variablePrefix("OPENAI_API_KEY") == "OPENAI_API_KEY")
        #expect(SecretRequests.variablePrefix("_X1") == "_X1")
        #expect(SecretRequests.variablePrefix("Deploy token") == nil)
        #expect(SecretRequests.variablePrefix("1KEY") == nil)
        #expect(SecretRequests.variablePrefix(String(repeating: "A", count: 49)) == nil)
        #expect(SecretRequests.privacyLabel(delivery: "file") == "Agent access for 24h")
        #expect(SecretRequests.privacyLabel(delivery: nil) == "Hidden from agent")
    }
}
