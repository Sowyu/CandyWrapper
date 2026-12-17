import Testing
import T3Protocol
@testable import Features

/// `authorProfileUrl` per host (6360 source-control-*/definition.ts, #45573).
struct PullRequestAuthorProfileTests {
    typealias L = PullRequestDetailLogic

    @Test func hostsLinkProfilesButNotBots() {
        let pr = "https://github.com/o/r/pull/1"
        #expect(L.authorProfileURL(PullRequestActor(login: "octo cat"), provider: "github", repositoryURL: pr) == "https://github.com/octo%20cat")
        #expect(L.authorProfileURL(PullRequestActor(login: "dependabot", isBot: true), provider: "github", repositoryURL: pr) == nil)
        #expect(L.authorProfileURL(PullRequestActor(login: "renovate[bot]"), provider: "github", repositoryURL: pr) == nil)
        #expect(L.authorProfileURL(PullRequestActor(login: "dev"), provider: "gitlab", repositoryURL: "https://git.example.com:8443/g/p/-/merge_requests/2")
                == "https://git.example.com:8443/dev")
        #expect(L.authorProfileURL(PullRequestActor(login: "tanner"), provider: "tanstack-source", repositoryURL: "x") == "https://source.tanstack.com/@tanner")
        #expect(L.authorProfileURL(PullRequestActor(login: "dev"), provider: "forgejo", repositoryURL: pr) == nil)
        #expect(L.authorProfileURL(nil, provider: "github", repositoryURL: pr) == nil)
    }
}
