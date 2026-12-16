import Foundation
import T3Protocol
import T3Store

// Workflows as one workspace (6316 apps/web/src/components/workflows/workflowInbox.logic.ts, T3 #48616 b338d3de25
// and its follow-ups). Line numbers below are in that file unless they name another.

/// A question open on a run: what a row is decided by (:20-27).
public struct WorkflowInboxAsk: Hashable, Sendable {
    /// The question's own key, which its draft, answer and progress are kept under.
    public var key: String
    public var question: WorkflowQuestion
    public var view: WorkflowQuestionView
    /// The question's kind, or "" for one asked without one.
    public var kind: String

    public init(_ question: WorkflowQuestion) {
        key = question.key
        self.question = question
        view = WorkflowRuns.read(question)
        kind = question.kind ?? ""
    }
}

/// A row of the list, in either scope (:29-40): an open question with its run under Needs you, a whole run under All runs.
public struct WorkflowInboxRow: Hashable, Sendable {
    public enum Item: Hashable, Sendable { case issue, pr, other }
    public var key: String
    /// The run the row is: the one that asks under Needs you, the whole piece of work under All runs.
    public var runId: String
    public var run: WorkflowRun?
    public var ask: WorkflowInboxAsk?
    public var item: Item

    /// `title` (WorkflowInbox.tsx:1510).
    public var title: String { run?.title ?? ask?.view.title ?? runId }
}

public enum WorkflowInboxSort: String, Sendable { case oldest, newest }

public struct WorkflowInboxFilter: Equatable, Sendable {
    public var text = ""
    /// Nil for every kind.
    public var kind: String?
    public var sort: WorkflowInboxSort = .oldest
    public init(text: String = "", kind: String? = nil, sort: WorkflowInboxSort = .oldest) {
        self.text = text; self.kind = kind; self.sort = sort
    }
}

/// What a question links to (:170-176): what the app's own views open, and what only opens on the web.
public struct WorkflowInboxLinks: Equatable, Sendable {
    public var inApp: [WorkflowRunSubject]
    public var external: [(label: String, url: String)]
    public static func == (a: Self, b: Self) -> Bool {
        a.inApp == b.inApp && a.external.map(\.url) == b.external.map(\.url) && a.external.map(\.label) == b.external.map(\.label)
    }
    public static let none = WorkflowInboxLinks(inApp: [], external: [])
}

public enum WorkflowInboxLogic {
    /// `itemOf` (:57-66): the subject's kind first, then only its address's path.
    static func item(_ run: WorkflowRun?) -> WorkflowInboxRow.Item {
        guard let subject = run?.subject else { return .other }
        if subject.kind == "pullRequest" { return .pr }
        if subject.kind == "issue" { return .issue }
        // `parseUrl` takes only an absolute address; Foundation would read "not a url /pull/8" as a relative path.
        let path = subject.url.flatMap { URL(string: $0) }.flatMap { $0.scheme == nil || $0.host == nil ? nil : $0.path } ?? ""
        if path.range(of: #"/pulls?/\d+"#, options: .regularExpression) != nil { return .pr }
        if path.range(of: #"/issues/\d+"#, options: .regularExpression) != nil { return .issue }
        return .other
    }

    /// `workflowInboxRows` (:68-75): Needs you, one row per open question.
    public static func rows(_ snapshot: WorkflowRunsSnapshot) -> [WorkflowInboxRow] {
        let runs = Dictionary(snapshot.runs.map { ($0.runId, $0) }, uniquingKeysWith: { a, _ in a })
        return snapshot.questions.map { q in
            let run = runs[q.runId]
            let ask = WorkflowInboxAsk(q)
            return .init(key: ask.key, runId: q.runId, run: run, ask: ask, item: item(run))
        }
    }

    private static func firstQuestion(_ node: WorkflowRunNode) -> WorkflowQuestion? {
        node.questions.first ?? node.children.lazy.compactMap(firstQuestion).first
    }

    /// `workflowInboxRunRows` (:80-94): All runs, one row per piece of work with the first question open in it.
    public static func runRows(_ nodes: [WorkflowRunNode]) -> [WorkflowInboxRow] {
        nodes.map { node in
            .init(key: "run:\(node.run.runId)", runId: node.run.runId, run: node.run,
                  ask: firstQuestion(node).map(WorkflowInboxAsk.init), item: item(node.run))
        }
    }

    /// `matchesText` (:96-108): every word in the question, the title, the workflow or a tag.
    static func matches(_ row: WorkflowInboxRow, _ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return true }
        let haystack = ([row.ask?.view.title ?? "", row.run?.title ?? "", row.run?.workflow ?? ""] + (row.run?.tags ?? []))
            .joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    /// `workflowInboxRunList` (:111-116).
    public static func runList(_ rows: [WorkflowInboxRow], text: String) -> [WorkflowInboxRow] {
        rows.filter { matches($0, text) }
    }

    /// `workflowInboxQueue` (:122-139): open rows plus the rows answered this session, which keep their place.
    public static func queue(open: [WorkflowInboxRow], answered: [WorkflowInboxRow], filter: WorkflowInboxFilter) -> [WorkflowInboxRow] {
        let openKeys = Set(open.map(\.key))
        let rows = open + answered.filter { !openKeys.contains($0.key) }
        let direction = filter.sort == .oldest
        return rows
            .filter { (filter.kind == nil || $0.ask?.kind == filter.kind) && matches($0, filter.text) }
            .enumerated()
            .sorted { l, r in
                let a = l.element.ask?.question.askedAt ?? "", b = r.element.ask?.question.askedAt ?? ""
                if a != b { return direction ? a < b : a > b }
                if l.element.key != r.element.key { return l.element.key < r.element.key }
                return l.offset < r.offset
            }
            .map(\.element)
    }

    /// `workflowInboxNext` (:145-155): the next open row after `from`, else the nearest open one before it, else nil.
    public static func next(_ queue: [WorkflowInboxRow], from: String, isOpen: (String) -> Bool) -> String? {
        guard let at = queue.firstIndex(where: { $0.key == from }) else { return queue.first { isOpen($0.key) }?.key }
        if let after = queue[(at + 1)...].first(where: { isOpen($0.key) }) { return after.key }
        return queue[..<at].last { isOpen($0.key) }?.key
    }

    /// `workflowInboxStep` (:158-169): the open row `step` rows away, skipping answered ones; stays put at either end.
    public static func step(_ queue: [WorkflowInboxRow], from: String?, by step: Int, isOpen: (String) -> Bool) -> String? {
        let openRows = queue.filter { isOpen($0.key) || $0.key == from }
        if openRows.isEmpty { return nil }
        guard let from, let at = openRows.firstIndex(where: { $0.key == from }) else {
            return (step == 1 ? openRows.first : openRows.last)?.key
        }
        return openRows[min(openRows.count - 1, max(0, at + step))].key
    }

    // MARK: References (client-runtime workflows.ts:970-1004)

    /// `workflowReferenceIssue`'s test: an issue whose address reads as an `IssueRef`.
    static func isIssue(_ r: WorkflowRunSubject) -> Bool {
        guard r.kind == "issue" else { return false }
        return ["projectId", "tracker", "scope", "key"].allSatisfy { r.address[$0]?.stringValue?.isEmpty == false }
    }

    static func issueKey(_ r: WorkflowRunSubject) -> String? { isIssue(r) ? r.address["key"]?.stringValue : nil }

    /// `workflowReferencePullRequest`: a pull request whose address reads as a `PullRequestRef`.
    static func pullRequestNumber(_ r: WorkflowRunSubject) -> Int? {
        guard r.kind == "pullRequest", r.address["projectId"]?.stringValue?.isEmpty == false,
              r.address["repository"]?.stringValue?.isEmpty == false,
              case .number(let n)? = r.address["number"], n >= 1, n == n.rounded() else { return nil }
        return Int(n)
    }

    /// `workflowReferenceThreadId`.
    public static func threadId(_ r: WorkflowRunSubject) -> String? {
        r.kind == "thread" ? r.address["threadId"]?.stringValue : nil
    }

    /// `workflowReferenceLabel`: `#412`, a tracker's own key, the title, or the host of its web address.
    public static func label(_ r: WorkflowRunSubject) -> String {
        if let n = pullRequestNumber(r) { return "#\(n)" }
        if let key = issueKey(r) { return key.allSatisfy(\.isNumber) ? "#\(key)" : key }
        if !r.title.isEmpty { return r.title }
        return r.url.flatMap { URL(string: $0)?.host } ?? r.kind
    }

    /// `opensInApp` (:178-181).
    public static func opensInApp(_ r: WorkflowRunSubject) -> Bool {
        isIssue(r) || pullRequestNumber(r) != nil || threadId(r) != nil
    }

    /// `workflowInboxPrimaryLink` (:184-187): the subject, when the app can open it.
    public static func primaryLink(_ row: WorkflowInboxRow) -> WorkflowRunSubject? {
        row.run?.subject.flatMap { opensInApp($0) ? $0 : nil }
    }

    /// `workflowInboxLinks` (:189-222): the subject first, each item once; the web links the app's views don't cover.
    public static func links(_ row: WorkflowInboxRow, references: [WorkflowRunSubject]) -> WorkflowInboxLinks {
        var seen = Set<String>()
        let all = (((row.run?.subject).map { [$0] } ?? []) + references).filter { seen.insert("\($0.kind):\($0.key)").inserted }
        let inApp = all.filter(opensInApp)
        var covered = Set(inApp.compactMap(\.url))
        var external: [(label: String, url: String)] = []
        func add(_ label: String, _ url: String) {
            guard covered.insert(url).inserted else { return }
            external.append((label, url))
        }
        for r in all where !opensInApp(r) { if let url = r.url { add(label(r), url) } }
        for link in row.ask?.view.links ?? [] { add(link.label, link.url) }
        return .init(inApp: inApp, external: external)
    }

    // MARK: A row's progress (WorkflowRunProgress.tsx)

    static let slots = 8
    /// `QUIET_MS`: past this long without a change, a working run is worth a second look.
    static let quietMs: Double = 15 * 60_000

    /// `WorkflowRunTrack` (:30-60): how many of the eight dots are filled, and whether the next is ringed.
    public static func track(_ node: WorkflowRunNode) -> (filled: Int, ringed: Bool, ended: Bool) {
        let ended = node.run.endedAt != nil
        let done = Int(node.run.progress?.done ?? 0)
        return (min(done, ended ? slots : slots - 1), !ended, ended)
    }

    /// `useWorkflowRunPhase` (:68-96): the step it is on while it works, else its state; and since when.
    public static func phase(_ node: WorkflowRunNode, nowMs: Int64) -> (text: String, tone: WorkflowRunTone, since: String) {
        let run = node.run
        let state = WorkflowRuns.state(node)
        let ended = run.endedAt != nil
        let step = run.progress?.step
        let onStep = !ended && step != nil && state.tone == .working
        let changed = max(T3Timestamp.parseEpochMs(run.updatedAt).map(Double.init) ?? 0,
                          step.flatMap { T3Timestamp.parseEpochMs($0.startedAt) }.map(Double.init) ?? 0)
        let stalled = !ended && state.tone == .working && Double(nowMs) - changed > quietMs
        let text = onStep ? step!.name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") : state.word
        return (stalled ? "\(text) · may be stalled" : text, stalled ? .input : state.tone,
                ended ? (run.endedAt ?? run.updatedAt) : onStep ? step!.startedAt : run.updatedAt)
    }

    // MARK: The footer and the empty states (WorkflowInbox.tsx:1253-1317, 2107-2142)

    /// The list's empty line.
    public static func emptyLine(allRuns: Bool, neverRan: Bool, anyOpen: Bool) -> String {
        allRuns ? (neverRan ? "Has not run yet." : "No run matches the filter.")
            : anyOpen ? "No question matches the filter." : "Nothing waits on you."
    }

    /// The footer's counts.
    public static func countsLine(allRuns: Bool, runs: Int, waiting: Int, shownWaiting: Int, answered: Int) -> String {
        var line = allRuns ? "\(runs) \(runs == 1 ? "run" : "runs") · \(waiting) waiting on you" : "\(shownWaiting) waiting"
        if answered > 0 { line += " · \(answered) answered" }
        return line
    }

    /// `QueueClear`: its title, its line, and whether Show all is offered.
    public static func queueClear(answered: Int, hiddenWaiting: Int) -> (title: String, line: String, showAll: Bool) {
        var line = answered == 0 ? "" : "\(answered) answered in this session. "
        if hiddenWaiting > 0 { line += "\(hiddenWaiting) more \(hiddenWaiting == 1 ? "waits" : "wait") outside this filter." }
        return (answered == 0 ? "Nothing here waits on you." : "Queue clear.", line.trimmingCharacters(in: .whitespaces), hiddenWaiting > 0)
    }

    /// The decision's hint line (WorkflowInbox.tsx:1811-1862).
    public static func hint(pending: String?, error: String?, armed: WorkflowQuestionChoice?, reason: String, reasonFocused: Bool,
                            canAnswer: Bool, keysHere: Bool) -> (text: String, key: String?, tone: WorkflowRunTone) {
        if let pending { return ("Sending \(pending)…", nil, .quiet) }
        if let error { return ("Not answered: \(error). Nothing changed; try again.", nil, .failed) }
        if let armed {
            let needsReason = armed.requireReason && reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return (needsReason ? "\(armed.value) needs a reason. Write it, then press" : "Answer \(armed.value)? Press",
                    needsReason || reasonFocused ? "⌘ Enter" : "Enter", .working)
        }
        if !canAnswer { return ("You can read this question but not answer it here.", nil, .quiet) }
        return (keysHere ? "Pick with a number, then confirm with Enter, or click a choice." : "Click a choice, or press Esc and pick with a number.", nil, .quiet)
    }

    /// `Evidence` (:2072-2105): what the run did before it asked, one line per step.
    public static func evidence(_ steps: [WorkflowStep]) -> [(name: String, line: String, failed: Bool)] {
        steps.filter { $0.kind != "ask" }.map { s in
            let said = s.said ?? WorkflowRuns.resultLines(s.result).map { l in l.label.map { "\($0): \(l.value)" } ?? l.value }.joined(separator: ", ")
            return (s.name, said.isEmpty ? s.status : said, s.status == "failed")
        }
    }
}
