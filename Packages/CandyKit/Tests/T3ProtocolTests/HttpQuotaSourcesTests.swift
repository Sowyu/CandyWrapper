import Testing
@testable import T3Protocol

/// `collectHttpQuotaSources` and `hubIdentity` at 6360 (#49716, usageLimits.ts:323-369).
struct HttpQuotaSourcesTests {
    private func source(_ id: String, endpoint: String?, checkedAt: String, account: String = "Team") -> UsageLimitSourceSnapshot {
        var s = UsageLimitSourceSnapshot(id: id, label: "Hub", checkedAt: checkedAt, accounts: [], kind: "http",
                                         quotaAccounts: [HttpQuotaAccount(id: "a", label: account, windows: [])])
        s.endpoint = endpoint
        return s
    }

    @Test func aSharedHubShowsOnceWithItsFreshestSnapshot() {
        let envs = [
            UsageLimitsEnvironment(environmentId: "e1", label: "Laptop", providers: [],
                                   sources: [source("h", endpoint: "https://quota.example.com/v1", checkedAt: "2026-12-01T10:00:00.000Z", account: "Old")]),
            UsageLimitsEnvironment(environmentId: "e2", label: "Server", providers: [],
                                   sources: [source("other-id", endpoint: "https://quota.example.com/v1", checkedAt: "2026-12-01T11:00:00.000Z", account: "New")]),
        ]
        let shown = UsageLimitsLogic.quotaSources(envs)
        #expect(shown.count == 1)
        #expect(shown[0].label == "Hub" && shown[0].accounts.map(\.label) == ["New"])
    }

    @Test func loopbackHubsStayPerEnvironmentAndNameTheirEnvironment() {
        let envs = [
            UsageLimitsEnvironment(environmentId: "e1", label: "Laptop", providers: [],
                                   sources: [source("h", endpoint: "http://127.0.0.1:8317", checkedAt: "")]),
            UsageLimitsEnvironment(environmentId: "e2", label: "Server", providers: [],
                                   sources: [source("h", endpoint: "http://localhost:8317/", checkedAt: "")]),
        ]
        #expect(UsageLimitsLogic.quotaSources(envs).map(\.label) == ["Laptop · Hub", "Server · Hub"])
        // One environment: no environment name.
        #expect(UsageLimitsLogic.quotaSources([envs[0]]).map(\.label) == ["Hub"])
    }

    @Test func hubIdentity() {
        func id(_ endpoint: String?) -> String { UsageLimitsLogic.hubIdentity("env", source("h", endpoint: endpoint, checkedAt: "")) }
        #expect(id("https://quota.example.com/v1") == "https://quota.example.com/v1")
        #expect(id("http://[::1]:80/") == "env:h")
        #expect(id("http://0.0.0.0:1") == "env:h")
        #expect(id("http://box.localhost/") == "env:h")
        #expect(id("http://[::ffff:127.0.0.1]/") == "env:h")
        #expect(id(nil) == "env:h")
        #expect(id("ftp://quota.example.com") == "env:h")
    }
}
