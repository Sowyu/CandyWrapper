import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// The Workflows inbox's list rules, ported from 6316 workflowInbox.logic.test.ts plus the cases its page relies on.
@Suite struct WorkflowInboxLogicTests {
    static func decode<T: Decodable>(_ json: String) -> T { try! JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    static func run(_ id: String, _ title: String, _ url: String, subjectKind: String = "url", progress: String? = nil,
                    updated: String = "2026-12-01T10:00:00.000Z", ended: Bool = false) -> String {
        """
        {"runId":"\(id)","workflow":"\(url.contains("/pull/") ? "pr-review" : "issue-triage")","version":1,"title":"\(title)",
         "status":"waiting","detail":null,"result":null,"pauses":0,"retired":false,"resumesAt":null,"parentRunId":null,"parentStep":null,
         "subject":{"kind":"\(subjectKind)","key":"\(url)","address":"\(url)","title":"","url":"\(url)"},
         \(progress.map { "\"progress\":\($0)," } ?? "")
         "startedAt":"2026-12-01T10:00:00.000Z","updatedAt":"\(updated)","endedAt":\(ended ? "\"2026-12-01T11:00:00.000Z\"" : "null")}
        """
    }

    static func question(_ runId: String, _ askedAt: String, _ kind: String) -> String {
        #"{"runId":"\#(runId)","name":"ask","request":{"title":"\#(runId)?","choices":["Yes","No"]},"kind":"\#(kind)","askedAt":"\#(askedAt)","thread":null}"#
    }

    static let snapshot: WorkflowRunsSnapshot = decode("""
    {"workflows":[],"runs":[\(run("a", "#1 Crash on start", "https://example.com/o/r/issues/1")),
      \(run("b", "PR #2 Fix crash", "https://example.com/o/r/pull/2")),\(run("c", "#3 Slow diff", "https://example.com/o/r/issues/3"))],
     "questions":[\(question("a", "2026-12-01T10:00:00.000Z", "bug")),\(question("b", "2026-12-01T11:00:00.000Z", "merge")),
      \(question("c", "2026-12-01T12:00:00.000Z", "bug"))]}
    """)
    static let rows = WorkflowInboxLogic.rows(snapshot)

    @Test func readsASubjectsKindBeforeItsAddressAndOnlyItsPath() {
        let s: WorkflowRunsSnapshot = Self.decode("""
        {"workflows":[],"runs":[\(Self.run("a", "Issue", "https://github.com/acme/app/issues/7?next=/pull/8", subjectKind: "issue")),
          \(Self.run("b", "Page", "https://example.com/report?next=/pull/8#/issues/9")),\(Self.run("c", "PR", "https://github.com/acme/app/pull/8")),
          \(Self.run("d", "Broken", "not a url /pull/8"))],
         "questions":[\(["a", "b", "c", "d"].map { Self.question($0, "2026-12-01T10:00:00.000Z", "bug") }.joined(separator: ","))]}
        """)
        #expect(WorkflowInboxLogic.rows(s).map(\.item) == [.issue, .other, .pr, .other])
    }

    @Test func advancesToTheNextOpenRowThenBackThenToNothing() {
        let keys = Self.rows.map(\.key)
        let (a, b, c) = (keys[0], keys[1], keys[2])
        #expect(WorkflowInboxLogic.next(Self.rows, from: a) { $0 != a } == b)
        // The last row resolved: the nearest open one before it.
        #expect(WorkflowInboxLogic.next(Self.rows, from: c) { $0 == a } == a)
        #expect(WorkflowInboxLogic.next(Self.rows, from: c) { _ in false } == nil)
    }

    @Test func stepsOverAnsweredRowsAndStaysAtEitherEnd() {
        let keys = Self.rows.map(\.key)
        let open: (String) -> Bool = { $0 != keys[1] }
        #expect(WorkflowInboxLogic.step(Self.rows, from: keys[0], by: 1, isOpen: open) == keys[2])
        #expect(WorkflowInboxLogic.step(Self.rows, from: keys[2], by: 1, isOpen: open) == keys[2])
        #expect(WorkflowInboxLogic.step(Self.rows, from: nil, by: -1, isOpen: open) == keys[2])
        #expect(WorkflowInboxLogic.step(Self.rows, from: keys[0], by: -1, isOpen: open) == keys[0])
    }

    @Test func theQueueSortsFiltersAndKeepsAnsweredRowsInPlace() {
        let open = Array(Self.rows.dropFirst())
        let all = WorkflowInboxLogic.queue(open: open, answered: [Self.rows[0]], filter: .init())
        #expect(all.map(\.runId) == ["a", "b", "c"])
        let newest = WorkflowInboxLogic.queue(open: Self.rows, answered: [], filter: .init(sort: .newest))
        #expect(newest.map(\.runId) == ["c", "b", "a"])
        #expect(WorkflowInboxLogic.queue(open: Self.rows, answered: [], filter: .init(kind: "bug")).map(\.runId) == ["a", "c"])
        #expect(WorkflowInboxLogic.queue(open: Self.rows, answered: [], filter: .init(text: "  crash PR ")).map(\.runId) == ["b"])
    }

    @Test func linksPutTheSubjectFirstAndSendTheRestToTheWeb() {
        let pr: WorkflowRunSubject = Self.decode(#"{"kind":"pullRequest","key":"p","address":{"projectId":"x","repository":"o/r","number":12},"title":"","url":"https://h/o/r/pull/12"}"#)
        let thread: WorkflowRunSubject = Self.decode(#"{"kind":"thread","key":"t","address":{"threadId":"T1"},"title":"Agent","url":null}"#)
        let page: WorkflowRunSubject = Self.decode(#"{"kind":"url","key":"u","address":{"url":"https://docs.example.com/a"},"title":"","url":"https://docs.example.com/a"}"#)
        var row = Self.rows[0]
        row.run?.subject = pr
        let links = WorkflowInboxLogic.links(row, references: [thread, pr, page])
        #expect(links.inApp.map(\.key) == ["p", "t"])
        #expect(links.external.map(\.label) == ["docs.example.com"])
        #expect(WorkflowInboxLogic.label(pr) == "#12" && WorkflowInboxLogic.primaryLink(row) == pr)
    }

    @Test func aRowsPhaseSaysItsStepWhileWorkingAndAStallAfterFifteenMinutes() {
        let node = WorkflowRunNode(run: Self.decode(Self.run("w", "W", "https://x/y", progress:
            #"{"done":3,"failed":0,"step":{"name":"run-tests","kind":"step","status":"running","startedAt":"2026-12-01T10:05:00.000Z"}}"#)
            .replacingOccurrences(of: "\"waiting\"", with: "\"running\"")))
        let start = T3Timestamp.parseEpochMs("2026-12-01T10:05:00.000Z")!
        let fresh = WorkflowInboxLogic.phase(node, nowMs: start + 60_000)
        #expect(fresh.text == "run tests" && fresh.tone == .working && fresh.since == "2026-12-01T10:05:00.000Z")
        let stalled = WorkflowInboxLogic.phase(node, nowMs: start + 16 * 60_000)
        #expect(stalled.text == "run tests · may be stalled" && stalled.tone == .input)
        #expect(WorkflowInboxLogic.track(node).filled == 3)
    }

    static let now = T3Timestamp.parseEpochMs("2026-12-01T12:30:00.000Z")!

    /// The page with three questions and a working run, held at `now`, for the baselines.
    @MainActor static func page(needsYou: Bool, armed: Bool = false, runOpen: Bool = false, size: NSSize = NSSize(width: 960, height: 520)) -> WorkflowsPageView {
        let working = run("w", "Nightly release", "https://example.com/o/r/pull/9", progress:
            #"{"done":3,"failed":0,"step":{"name":"run-tests","kind":"step","status":"running","startedAt":"2026-12-01T12:20:00.000Z"}}"#,
            updated: "2026-12-01T12:20:00.000Z").replacingOccurrences(of: "\"waiting\"", with: "\"running\"")
        let described = #"{"runId":"b","name":"merge","request":{"title":"Merge PR #2?","data":{"body":"Checks passed and one review approved."},"choices":["Merge","Hold"],"choiceDetails":[{"value":"Merge","description":"Squash and delete the branch"},{"value":"Hold","requireReason":true}]},"kind":"merge","askedAt":"2026-12-01T11:00:00.000Z","thread":null}"#
        let s: WorkflowRunsSnapshot = decode("""
        {"workflows":[{"name":"issue-triage","version":1,"triggers":[],"asks":[{"kind":"bug","label":"Bug?"}]},{"name":"pr-review","version":1,"triggers":[],"asks":[{"kind":"merge","label":"Merge"}]}],
         "runs":[\(run("a", "#1 Crash on start", "https://example.com/o/r/issues/1")),\(run("b", "PR #2 Fix crash", "https://example.com/o/r/pull/2")),
          \(run("c", "#3 Slow diff", "https://example.com/o/r/issues/3")),\(working)],
         "questions":[\(question("a", "2026-12-01T10:00:00.000Z", "bug")),\(described),\(question("c", "2026-12-01T12:00:00.000Z", "bug"))]}
        """)
        let page = WorkflowsPageView(frame: NSRect(origin: .zero, size: size))
        page.inbox.clock = { now }
        page.onOpenDefinitions = {}
        page.needsYou = needsYou
        page.content = .runs(s)
        if needsYou {
            if armed || runOpen { page.inbox.pickForTests("b") }
            if armed { _ = page.inbox.arm(2) }
            if runOpen { page.inbox.toggleRun() }
        }
        page.layoutSubtreeIfNeeded()
        return page
    }

    @MainActor @Test func aNumberArmsAChoiceAndAReasonIsAskedForWhenItNeedsOne() {
        let page = Self.page(needsYou: true, armed: true)
        #expect(page.inbox.queueKeys.count == 3)
        #expect(page.shownRunId == "b")
    }

    @Test func emptyStatesAndCountsReadAsT3Says() {
        #expect(WorkflowInboxLogic.countsLine(allRuns: true, runs: 1, waiting: 2, shownWaiting: 0, answered: 1) == "1 run · 2 waiting on you · 1 answered")
        #expect(WorkflowInboxLogic.countsLine(allRuns: false, runs: 0, waiting: 3, shownWaiting: 2, answered: 0) == "2 waiting")
        let clear = WorkflowInboxLogic.queueClear(answered: 2, hiddenWaiting: 1)
        #expect(clear.title == "Queue clear." && clear.line == "2 answered in this session. 1 more waits outside this filter." && clear.showAll)
        #expect(WorkflowInboxLogic.queueClear(answered: 0, hiddenWaiting: 0).title == "Nothing here waits on you.")
        var armed = Self.rows[0].ask!.view.choices[1]
        armed.requireReason = true
        #expect(WorkflowInboxLogic.hint(pending: nil, error: nil, armed: armed, reason: " ", reasonFocused: false, canAnswer: true, keysHere: true).key == "⌘ Enter")
    }
}
