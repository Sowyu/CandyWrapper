import Foundation
import Testing
@testable import T3Protocol
@testable import Features

/// #38294: which issue links get a preview card, after client-runtime issueLinks.test.ts.
struct IssueLinkLogicTests {
    static func identity(_ json: String) throws -> RepositoryIdentity { try JSONDecoder().decode(RepositoryIdentity.self, from: Data(json.utf8)) }

    @Test func resolvesGitHostLinks() throws {
        let gh = try Self.identity(#"{"canonicalKey":"github.com/pingdotgg/t3code","locator":{"source":"git-remote","remoteName":"origin","remoteUrl":"https://github.com/pingdotgg/t3code.git"},"provider":"github","owner":"pingdotgg","name":"t3code","displayName":"pingdotgg/t3code"}"#)
        let projects: [IssueLinkLogic.Project] = [(id: "p1", identity: gh)]
        let own = IssueLinkLogic.target(url: "https://github.com/PingDotGG/t3code/issues/12", projects: projects)
        #expect(own == IssueRef(projectId: "p1", tracker: "github", host: "github.com", scope: "pingdotgg/t3code", key: "12"))
        // Another repository on the host borrows the project's credentials and keeps its own scope.
        #expect(IssueLinkLogic.target(url: "https://github.com/octo/other/issues/3", projects: projects)?.scope == "octo/other")
        #expect(IssueLinkLogic.target(url: "https://github.com/pingdotgg/t3code/pull/12", projects: projects) == nil)
        #expect(IssueLinkLogic.target(url: "https://github.evil.com/pingdotgg/t3code/issues/12", projects: projects) == nil)
        #expect(IssueLinkLogic.target(url: "https://github.com/pingdotgg/t3code/issues/12", projects: []) == nil)
        #expect(IssueLinkLogic.target(url: "https://github.com/pingdotgg/t3code/issues/0", projects: projects) == nil)
    }

    /// Linear links (issueLinks.test.ts at 6360; #43211 any case of host, #44693 the explicit HTTPS port).
    @Test func resolvesLinearLinksThroughTheConnectedWorkspace() throws {
        let trackers = try JSONDecoder().decode(IssueTrackerConnectionList.self, from: Data(#"""
        {"trackers":[{"tracker":"linear","displayName":"Linear","host":"linear.app","scopeNoun":"team",
          "credential":{"label":"Personal API key","helpUrl":null},"connected":true,"account":"julius","detail":null,
          "workspace":"acme","scopes":[]}],
         "bindings":{"p1":{"tracker":"linear","scope":"API"},"p2":{"tracker":"linear","scope":"WEB","additionalScopes":["DOCS"]}}}
        """#.utf8))
        let projects: [IssueLinkLogic.Project] = [(id: "p1", identity: nil), (id: "p2", identity: nil)]
        func resolve(_ url: String, _ list: IssueTrackerConnectionList? = trackers) -> IssueRef? {
            IssueLinkLogic.target(url: url, projects: projects, trackers: list)
        }
        #expect(resolve("https://linear.app/acme/issue/WEB-17/fix-it") == IssueRef(projectId: "p2", tracker: "linear", host: "linear.app", scope: "WEB", key: "WEB-17"))
        #expect(resolve("https://linear.app/acme/issue/DOCS-4").map { [$0.projectId, $0.scope] } == ["p2", "DOCS"])
        #expect(resolve("https://linear.app/acme/issue/OPS-3").map { [$0.projectId, $0.scope, $0.key] } == ["p1", "OPS", "OPS-3"])
        #expect(resolve("https://LINEAR.APP/acme/issue/WEB-17")?.projectId == "p2")
        #expect(resolve("https://linear.app:443/acme/issue/WEB-17")?.projectId == "p2")
        #expect(resolve("https://linear.app:8443/acme/issue/WEB-17") == nil)
        #expect(resolve("https://linear.app.evil.example/acme/issue/WEB-17") == nil)
        #expect(resolve("https://linear.app/othercorp/issue/WEB-17") == nil)
        #expect(resolve("https://linear.app/acme/issue/WEB-17", nil) == nil)

        // A second account reaches its own workspace, through only the projects bound with it.
        var both = trackers
        var second = trackers.trackers[0]
        second.accountId = "second"; second.workspace = "othercorp"
        both.accounts = [second]
        both.bindings = ["p1": trackers.bindings["p1"]!]
        both.accountBindings = ["p2": .init(tracker: "linear", accountId: "second", scope: "WEB", additionalScopes: ["DOCS"])]
        #expect([resolve("https://linear.app/othercorp/issue/WEB-17", both)?.projectId, resolve("https://linear.app/acme/issue/WEB-17", both)?.projectId] == ["p2", "p1"])
    }

    @Test func spotsLinearLinksCheaply() {
        #expect(IssueLinkLogic.mayContainStandaloneIssueLink("[issue](https://linear.app/acme/issue/WEB-17)"))
        #expect(IssueLinkLogic.mayContainStandaloneIssueLink("[issue](https://LINEAR.APP/acme/issue/WEB-17)"))
        #expect(IssueLinkLogic.mayContainStandaloneIssueLink("[issue](https://linear.app:443/acme/issue/WEB-17)"))
        #expect(!IssueLinkLogic.mayContainStandaloneIssueLink("[issue](https://github.com/acme/web/issues/7)"))
    }
}
