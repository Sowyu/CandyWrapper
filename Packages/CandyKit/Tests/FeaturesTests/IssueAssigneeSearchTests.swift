import Foundation
import Testing
import T3Protocol
@testable import Features

/// The Jira assignee filter finds people by email through the tracker's search (6360, #50581).
@MainActor
struct IssueAssigneeSearchTests {
    @Test func searchedPeopleShowWhateverTheQueryMatched() {
        let known = [PullRequestActor(login: "ada", name: "Ada Lovelace"), PullRequestActor(login: "bob", name: nil)]
        let searched = [PullRequestActor(login: "acc-123", name: "Grace Hopper"), PullRequestActor(login: "ada", name: "Ada Lovelace")]
        let rows = IssuesPageView.assigneeChoices(known, selected: nil, query: "grace@example.com", searched: searched)
        // "ada" came back from the search too, so it stays; "acc-123" matched only by email.
        #expect(rows.map(\.login) == ["ada", "acc-123"])
        #expect(IssuesPageView.assigneeChoices(known, selected: "zed", query: "", searched: []).map(\.login) == ["zed", "ada", "bob"])
        #expect(IssuesPageView.assigneeChoices(known, selected: nil, query: "lovel", searched: []).map(\.login) == ["ada"])
    }

    @Test func candidatesReadTheSearchFlag() throws {
        let json = #"{"labels":[],"assignees":[],"truncated":true,"assigneeSearch":true}"#
        #expect(try JSONDecoder().decode(IssueCandidates.self, from: Data(json.utf8)).assigneeSearch == true)
        let old = #"{"labels":[],"assignees":[],"truncated":false}"#
        #expect(try JSONDecoder().decode(IssueCandidates.self, from: Data(old.utf8)).assigneeSearch == nil)
    }
}
