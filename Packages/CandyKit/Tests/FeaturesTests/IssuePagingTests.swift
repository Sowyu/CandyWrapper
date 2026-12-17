import Testing
@testable import Features
import T3Protocol

/// T3's issueList.test.ts at 6347: continuations, refreshes that keep loaded pages, and rereads
/// (#45084 #45741 #46199 #50585).
@Suite struct IssuePagingTests {
    typealias L = IssueListLogic

    static func entry(_ key: String, updatedAt: String = "2026-10-01T00:00:00.000Z") -> IssueListEntry {
        IssueListEntry(tracker: "github", host: "github.com", scope: "acme/api", key: key, displayKey: "#\(key)",
                       title: "Issue \(key)", url: "https://github.com/acme/api/issues/\(key)", author: nil,
                       state: IssueState(category: "open", name: "open"), createdAt: "2026-10-01T00:00:00.000Z",
                       updatedAt: updatedAt, projectId: "api", projectTitle: "api")
    }

    static func answer(_ entries: [IssueListEntry] = [], errors: [IssueListProjectError] = [],
                       cursors: [String: String] = [:]) -> IssueListResult {
        IssueListResult(entries: entries, errors: errors, nextCursors: cursors)
    }

    let failure = IssueListProjectError(projectId: "api", projectTitle: "api", message: "rate limited")
    let firstFailure = IssueListProjectError(projectId: "web", projectTitle: "web", message: "boom")
    let cursors = ["github.com acme/api": "c1", "linear.app ENG": "l1"]
    let page2 = ["github.com acme/api": "page-2"]

    @Test func retryOfTheSameCursorsDropsTheContinuationsError() {
        let first = L.HeldPage(answer: Self.answer(errors: [firstFailure], cursors: cursors))
        let failed = L.continuePage(first, .page(Self.answer(errors: [failure], cursors: cursors)), asked: cursors)
        #expect(failed.errors.map(\.message) == ["boom", "rate limited"])
        #expect(failed.moreFailed)
        let retried = L.continuePage(failed, .page(Self.answer([Self.entry("2")])), asked: cursors)
        #expect(retried.errors.map(\.message) == ["boom"])
        #expect(!retried.moreFailed)
    }

    @Test func movesOnlyTheCursorsAskedFor() {
        let first = L.HeldPage(answer: Self.answer(cursors: cursors))
        let linear = L.cursors(cursors, host: "linear.app")
        #expect(linear == ["linear.app ENG": "l1"])
        let linearFailed = L.continuePage(first, .page(Self.answer(errors: [failure], cursors: linear)), asked: linear)
        let github = L.cursors(linearFailed.nextCursors, host: "github.com")
        let next = L.continuePage(linearFailed, .page(Self.answer([Self.entry("2")], cursors: ["github.com acme/api": "c2"])), asked: github)
        #expect(next.nextCursors == ["github.com acme/api": "c2", "linear.app ENG": "l1"])
        #expect(next.errors == [failure])
        let done = L.continuePage(next, .page(Self.answer()), asked: L.cursors(next.nextCursors, host: "github.com"))
        #expect(done.nextCursors == ["linear.app ENG": "l1"])
    }

    @Test func aFailedLoadMoreShowsOnlyUnderItsTracker() {
        let first = L.HeldPage(answer: Self.answer(cursors: cursors))
        let failed = L.continuePage(first, .failure("The next page failed."), asked: L.cursors(cursors, host: "linear.app"))
        #expect(L.moreFailure(failed, host: "linear.app") == "The next page failed.")
        #expect(L.moreFailure(failed, host: "github.com") == nil)
        let retried = L.continuePage(failed, .page(Self.answer()), asked: ["linear.app ENG": "l1"])
        #expect(L.moreFailure(retried, host: "linear.app") == nil)
    }

    @Test func refreshKeepsLoadedPages() {
        let first = L.Answer(id: 1, result: Self.answer([Self.entry("3")], cursors: page2))
        let held = L.hold(["env": first], [:])
        let continued = ["env": L.continuePage(held["env"]!, .page(Self.answer([Self.entry("2"), Self.entry("1")])), asked: page2)]
        // Closing #1 moves it to the top of the first page the refresh reads.
        let refreshed = L.Answer(id: 2, result: Self.answer([Self.entry("1", updatedAt: "2026-10-02T00:00:00.000Z"), Self.entry("3")], cursors: page2))
        let after = L.hold(["env": refreshed], continued)["env"]!
        #expect(after.entries.map(\.key).contains("2"))
        #expect(after.rereading == refreshed)
    }

    @Test func continuationThatAnswersAfterARefreshStays() {
        let first = L.Answer(id: 1, result: Self.answer([Self.entry("3")], cursors: page2))
        let page = L.hold(["env": first], [:])["env"]!
        let refreshed = L.Answer(id: 2, result: Self.answer([Self.entry("4"), Self.entry("3")], cursors: page2))
        let pages = L.hold(["env": refreshed], ["env": page])
        let continued = L.applyContinuation(pages, answers: ["env": refreshed], list: "", environmentId: "env", page: page,
                                            result: .page(Self.answer([Self.entry("2")])), asked: page2)
        let held = L.hold(["env": refreshed], continued)["env"]!
        #expect(held.entries.map(\.key) == ["3", "2"])
        #expect(held.rereading == refreshed)
    }

    @Test func anotherListStartsOver() {
        let first = L.hold(["env": L.Answer(id: 1, result: Self.answer([Self.entry("3")], cursors: page2))], [:], list: "open")["env"]!
        let continued = L.continuePage(first, .page(Self.answer([Self.entry("2")])), asked: page2)
        let closed = L.Answer(id: 2, result: Self.answer([Self.entry("1")], cursors: page2))
        let held = L.hold(["env": closed], ["env": continued], list: "closed")["env"]!
        #expect(held.entries.map(\.key) == ["1"])
        #expect(held.nextCursors == page2)
    }

    @Test func rereadDropsATicketClosedOutOfTheOpenList() async {
        let firstPage = [Self.entry("4"), Self.entry("3")]
        let first = L.hold(["env": L.Answer(id: 1, result: Self.answer(firstPage, cursors: page2))], [:])["env"]!
        let continued = L.continuePage(first, .page(Self.answer([Self.entry("2"), Self.entry("1")])), asked: page2)
        // Closing #2 leaves the open first page as it was, but it is a new read.
        let refreshed = L.Answer(id: 2, result: Self.answer(firstPage, cursors: page2))
        let held = L.hold(["env": refreshed], ["env": continued])["env"]!
        #expect(held.rereading == refreshed)
        let asked = Asked()
        let reread = await L.reread(held) { next in
            await asked.add(next)
            return .page(Self.answer([Self.entry("1")]))
        }
        #expect(await asked.all == [page2])
        #expect(reread.entries.map(\.key) == ["4", "3", "1"])
        #expect(reread.nextCursors.isEmpty)
        #expect(L.hold(["env": refreshed], ["env": reread])["env"] == reread)
    }

    @Test func staleContinuationIsIgnoredWhileRereading() {
        let first = L.Answer(id: 1, result: Self.answer([Self.entry("3")], cursors: page2))
        let page = L.hold(["env": first], [:])["env"]!
        let continued = ["env": L.continuePage(page, .page(Self.answer([Self.entry("2")], cursors: ["github.com acme/api": "page-3"])), asked: page2)]
        let refreshed = L.Answer(id: 2, result: Self.answer([Self.entry("3")], cursors: page2))
        // A page asked for before the refresh answers while the rows are read again: it is dropped.
        let out = L.applyContinuation(continued, answers: ["env": refreshed], list: "", environmentId: "env", page: continued["env"]!,
                                      result: .page(Self.answer([Self.entry("1")])), asked: ["github.com acme/api": "page-3"])
        #expect(out == continued)
    }
}

private actor Asked {
    var all: [[String: String]] = []
    func add(_ c: [String: String]) { all.append(c) }
}
