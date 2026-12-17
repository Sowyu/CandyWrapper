import Testing
import T3Protocol
@testable import Features

/// The Author and Labels searches in the PR list's Filters menu (6360 pullRequestList.logic.test.ts).
struct PullRequestListFilterChoicesTests {
    typealias L = PullRequestListLogic

    @Test func labelsKeepColorAndCountWhileSearching() {
        let facets = [L.LabelFacet(name: "bug", color: "d73a4a", count: 3), L.LabelFacet(name: "docs", color: nil, count: 1)]
        let hosted = [PullRequestLabel(name: "Bug", color: "ffffff"), PullRequestLabel(name: "infra", color: "0e8a16")]
        let choices = L.labelChoices(facets, hosted: hosted, query: "b")
        // The host already searched, so its answers stay even when the local text misses them.
        #expect(choices.map(\.name) == ["bug", "infra"])
        #expect(L.labelChoices(facets, hosted: hosted, query: "").map(\.name) == ["bug", "docs", "infra"])
        // A chosen label the search hides keeps its loaded color and count (#43655), or the host's color (#43862).
        #expect(L.selectedLabels(facets, hosted: [], values: ["BUG"]) == [facets[0]])
        #expect(L.selectedLabels(facets, hosted: hosted, values: ["infra", "gone"])
                == [L.LabelFacet(name: "infra", color: "0e8a16", count: 0), L.LabelFacet(name: "gone", color: nil, count: 0)])
        let seen = L.rememberLabels([PullRequestLabel(name: "infra", color: "000000"), PullRequestLabel(name: "old", color: "111111")], hosted)
        #expect(seen.map(\.name) == ["Bug", "infra", "old"] && seen[1].color == "0e8a16")
    }

    @MainActor @Test func aHiddenServerFilterIsNotCounted() {
        var m = PullRequestsPageView.Model()
        let all = PullRequestsPageView.HostOption(value: "", label: "All servers", kind: nil)
        m.serverOptions = [all, .init(value: "env-1", label: "Local", kind: nil)]
        m.server = "env-1"
        #expect(m.filterCount == 0)
        m.serverOptions.append(.init(value: "env-2", label: "Remote", kind: nil))
        #expect(m.filterCount == 1)
    }

    @Test func authorsFromTheHostFollowLoadedMatches() {
        let loaded = (0..<17).map { L.AuthorFacet(actor: PullRequestActor(login: "dev\($0)"), count: 1, mergedCount: 0) }
        let choices = L.authorChoices(loaded, hosted: [PullRequestActor(login: "dev3"), PullRequestActor(login: "devHost")], query: "dev")
        #expect(choices.count == 18 && choices[15].actor.login == "devHost" && choices[16].actor.login == "dev15")
        let picked = L.selectedAuthor(loaded, hosted: [PullRequestActor(login: "Ghost", avatarUrl: "https://a/g.png")], value: "ghost")
        #expect(picked?.actor.avatarUrl == "https://a/g.png" && picked?.count == 0)
        #expect(L.selectedAuthor(loaded, hosted: [], value: nil) == nil)
    }
}
