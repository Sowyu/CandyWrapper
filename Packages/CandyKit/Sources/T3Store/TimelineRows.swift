import Foundation
import T3Protocol

/// `TimelineLatestRun` (MessagesTimeline.logic.ts:507-510).
public struct TimelineLatestRun: Sendable, Hashable {
    public var runId: RunId
    public var status: ThreadStatus
    public var requestedAt: T3Timestamp?
    public var startedAt: T3Timestamp?
    public var completedAt: T3Timestamp?
    /// The run is still open but its provider turn already ended, so nothing generates while the server settles it
    /// (models.ts:44-48, T3 07d38b8d17).
    public var turnEnded: Bool

    public init(runId: RunId, status: ThreadStatus, requestedAt: T3Timestamp? = nil, startedAt: T3Timestamp? = nil,
                completedAt: T3Timestamp? = nil, turnEnded: Bool = false) {
        self.runId = runId
        self.status = status
        self.requestedAt = requestedAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.turnEnded = turnEnded
    }
}

/// One timeline row (`MessagesTimelineRow`, MessagesTimeline.logic.ts:514-648). Ids are stable
/// across derivations, so the view can diff by `id`.
///
/// Skipped: `html-render`, `mcp-app` (web content, later milestone) and `worktree-setup`
/// (composer state). `durationStart` and `revertTurnCount` are left out: the renderer never reads
/// the first, and rollback is out of scope for a read-only view.
public struct TimelineRow: Sendable, Hashable, Identifiable {
    /// `indirect` keeps each payload in its own shared box: the largest case (`workLive`, two work entries)
    /// made every row 2 KB inline, and a 2,000-message thread copies its row arrays on every history page.
    public indirect enum Kind: Sendable, Hashable {
        /// One user or assistant message. The assistant flags decide the footer and copy button.
        case message(
            ChatMessage, projectedItem: ProjectedTurnItem?, showAssistantMeta: Bool, showAssistantCopyButton: Bool,
            assistantCopyStreaming: Bool)
        /// The footer under an answer that trailing tool rows pushed down.
        case assistantMeta(ChatMessage, projectedItem: ProjectedTurnItem?, showAssistantCopyButton: Bool, assistantCopyStreaming: Bool)
        /// A lone tool call (`displayLabel` set) or the expanded body of a group (`isExpandedToolGroup`).
        case work(groupedEntries: [WorkLogEntry], isExpandedToolGroup: Bool, displayLabel: String?)
        /// The live activity line of a running turn.
        case workLive(entry: WorkLogEntry, groupedEntries: [WorkLogEntry], groupId: String, expanded: Bool, active: Bool, thought: WorkLogEntry?)
        /// "Working for 12s" header; `createdAt` is the turn start. `compacting` replaces it: "Compacting…"
        /// while a `/compact` waits for its compaction row, or why a compaction T3 Code started holds the
        /// user's message back (TimelineWorkGroupRows.tsx:286-300, MessagesTimeline.logic.ts:1611-1631).
        case working(compacting: String?)
        case pendingApproval(PendingApproval)
        /// Placeholder while running with no visible activity. `compacting` blanks it (:3793-3795).
        /// `label` replaces "Thinking" while the run waits on subagents it launched (#36334).
        /// `providerDriver` draws that provider's logo in place of the brain while it starts (`ProviderStartingIcon`, #41928).
        case thinking(groupId: String?, expanded: Bool?, compacting: Bool, label: String? = nil, providerDriver: String? = nil)
        /// Header of a settled group of tool calls.
        case workToggle(WorkToggle)
        /// "Worked for 22s" header of a settled turn.
        /// `deferredWorkItemIds`: anchor rows inside the fold whose work the server deferred; opening the fold loads them
        /// (MessagesTimeline.logic.ts:597-611, 1941-1972 at 4928, #26240). In the boxed payload, so rows stay small.
        case turnFold(runId: RunId, label: String, expanded: Bool, deferredWorkItemIds: [String] = [])
        case attemptFold(runId: RunId, attemptId: RunAttemptId, label: String, expanded: Bool, deferredWorkItemIds: [String] = [])
        /// `failed` draws red with `failure`, the item's summary, after the label (MessagesTimeline.tsx:1327-1377).
        case contextCompaction(label: String, active: Bool, failed: Bool = false, failure: String? = nil)
        /// fork, handoff, interrupt result, secret request, subagent (grouped), created-thread summary.
        case event(ProjectedTurnItem, subagents: [ProjectedTurnItem]?, resourceSummary: Bool)
        case proposedPlan(ProposedPlan)
        /// An agent's HTML page (`html-render`).
        case htmlRender(HtmlRenderReference)
        /// An MCP App (`mcp-app`).
        case mcpApp(McpAppEntry)
        /// The images the agent opened in the tool group above, kept in view while the group is folded
        /// (`viewed-images`, MessagesTimeline.logic.ts:589-595, 718-727 at 4928, #30473).
        /// `pending` holds the paths only running reads opened (#42921).
        case viewedImages(paths: [String], pending: Set<String> = [])
    }

    public struct WorkToggle: Sendable, Hashable {
        public var runId: RunId?
        public var groupId: String
        public var hiddenCount: Int
        public var expanded: Bool
        public var summary: String
        public var summaryKind: ToolGroupSummaryKind
        public var toolSurface: String?
        public var toolIcon: JSONValue?
        /// `browser`, `device`, `t3-code` or `pull-request` for a lone T3 tool.
        public var summaryToolIcon: String?
        public var hasFailure: Bool
    }

    public var id: String
    /// Nil only for `working` and `thinking` rows without a known turn start.
    public var createdAt: T3Timestamp?
    public var kind: Kind
    /// The next row is also a work log row, so no gap between them.
    public var continuesWorkLog = false
    /// Another of your messages follows directly, so the two sit closer together (MessagesTimeline.logic.ts:643-648 at 4928).
    public var groupedWithNext = false
    /// Another of your messages sits directly above, so the joined corners tighten.
    public var groupedWithPrevious = false
    /// The message above is a steer too, so the steer label shows once.
    public var continuesSteer = false
    /// The working row's and a turn fold's subagents: how many still run, and for the working row the group that folds
    /// the turn's work and agents together (`TurnAgents`, MessagesTimeline.logic.ts:522-524, 589-591, 629-631 at 6316).
    public var agents: TurnAgents?
    /// "Show N more" or "Show less" under the last subagent row of a turn (`AgentDisclosure`, :526-530, 699).
    public var agentDisclosure: AgentDisclosure?

    public struct TurnAgents: Sendable, Hashable {
        public var running: Int
        /// Set on the working row only: the `collapsed-work:<run>` group, which is open unless the user folded it.
        public var groupId: String?
        public var expanded: Bool
        public init(running: Int, groupId: String? = nil, expanded: Bool = true) {
            self.running = running
            self.groupId = groupId
            self.expanded = expanded
        }
    }

    public struct AgentDisclosure: Sendable, Hashable {
        /// `agents:<run>`, toggled through `expandedWorkGroupIds`.
        public var groupId: String
        /// Rows past the limit.
        public var count: Int
        public var expanded: Bool
        public init(groupId: String, count: Int, expanded: Bool) {
            self.groupId = groupId
            self.count = count
            self.expanded = expanded
        }
    }
    /// A turn or attempt fold's deferred anchors (`Kind.turnFold`).
    public var deferredWorkItemIds: [String] {
        switch kind {
        case .turnFold(_, _, _, let ids), .attemptFold(_, _, _, _, let ids): ids
        default: []
        }
    }

    public init(id: String, createdAt: T3Timestamp?, kind: Kind) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
    }

    public var message: ChatMessage? {
        switch kind {
        case .message(let m, _, _, _, _), .assistantMeta(let m, _, _, _): m
        default: nil
        }
    }

    /// An open turn or attempt fold.
    public var isExpandedFold: Bool {
        switch kind {
        case .turnFold(_, _, let expanded, _), .attemptFold(_, _, _, let expanded, _): expanded
        default: false
        }
    }

    var isWorkLog: Bool {
        switch kind {
        case .work, .workToggle, .workLive, .thinking: true
        // Subagent and "Run interrupted" rows are lines of the work log (`timelineRowIsWorkLog`,
        // MessagesTimeline.logic.ts:2892-2903 at 6316).
        case .event(let p, _, _): p.item.type == .subagent || p.item.type == .runInterruptResult
        default: false
        }
    }
}

/// Inputs of `deriveMessagesTimelineRows` (MessagesTimeline.logic.ts:1326-1346). The expansion
/// sets are UI state and default to empty, so everything starts collapsed.
public struct TimelineRowsInput: Sendable {
    public var entries: [TimelineEntry]
    public var pendingApprovals: [PendingApproval] = []
    public var latestRun: TimelineLatestRun?
    public var runningRunId: RunId?
    public var expandedRunIds: Set<RunId> = []
    public var expandedAttemptIds: Set<RunAttemptId> = []
    public var expandedWorkGroupIds: Set<String> = []
    public var isWorking = false
    /// Runless work is live (a provider-native subagent thread).
    public var runlessWorkActive = false
    public var activeTurnStartedAt: T3Timestamp?
    /// The activity run's provider has not answered yet (`providerStartingLabel`, ChatView.tsx:1605-1616): its step
    /// replaces the Thinking label (TimelineWorkGroupRows.tsx:458-474).
    public var providerStarting: RunStartup.ProviderStarting?
    /// A `/compact` runs and its compaction has not completed (`isCompacting`, ChatView.tsx:3597-3619).
    public var isCompacting = false
    /// "Tool calls in chat" is Zen: entries were filtered to final answers (`filteringToolCalls`), so turns
    /// don't fold and the working row leaves once the answer lands (MessagesTimeline.logic.ts:1574, 1669-1671, 1872-1877).
    public var zen = false
    /// Zen's live answer line for the Thinking row, read before the filter (`liveAnswerPreview`, MessagesTimeline.tsx:1188-1189 at 4928).
    public var liveAnswerPreview: String?
    /// Child threads that wait on the user, by what they wait on (`subagentRequests`, MessagesTimeline.logic.ts:1880 at 6316).
    /// Their subagent rows always show, also in a folded turn.
    public var subagentRequests: [ThreadId: PendingSubagentRequest] = [:]

    public init(
        entries: [TimelineEntry], latestRun: TimelineLatestRun? = nil, runningRunId: RunId? = nil,
        expandedRunIds: Set<RunId> = [], expandedAttemptIds: Set<RunAttemptId> = [],
        expandedWorkGroupIds: Set<String> = [], isWorking: Bool = false, runlessWorkActive: Bool = false,
        activeTurnStartedAt: T3Timestamp? = nil
    ) {
        self.entries = entries
        self.latestRun = latestRun
        self.runningRunId = runningRunId
        self.expandedRunIds = expandedRunIds
        self.expandedAttemptIds = expandedAttemptIds
        self.expandedWorkGroupIds = expandedWorkGroupIds
        self.isWorking = isWorking
        self.runlessWorkActive = runlessWorkActive
        self.activeTurnStartedAt = activeTurnStartedAt
    }

    /// Everything a thread view needs, derived from the projection like `ChatView` does
    /// (G-timeline-data.md 1.4).
    ///
    /// // ponytail: no usage-limit stand-in run, background-work hold or local dispatch timing
    /// (RT/threadExecution.ts); add them with the composer.
    public init(projection: ThreadProjection) {
        var memo = Memo()
        self = Self.derive(projection: projection, memo: &memo).input
    }

    /// What `derive(projection:memo:)` keeps between updates of one thread.
    public struct Memo: Sendable {
        var entries = TimelineEntries.Memo()
        var questions = TimelineEntries.QuestionHistoryCache()

        public init() {}

        /// After the last derive: how many entries an older history page put in front of the
        /// previous ones, which all stayed as they were. Nil for any other change.
        public var prepended: Int? { entries.prepended }
    }

    /// `init(projection:)` against the previous update: only changed rows are rebuilt. `changed`
    /// lists the entries replaced in place; nil when the entry list changed shape.
    public static func derive(projection: ThreadProjection, memo: inout Memo) -> (input: TimelineRowsInput, changed: [Int]?) {
        let rows = TimelineEntries.projectingQuestionHistory(projection.visibleTurnItems, requests: projection.runtimeRequests,
                                                             cache: &memo.questions)
        var (entries, changed) = TimelineEntries.derive(
            visibleTurnItems: rows, attempts: projection.attempts, nodes: projection.nodes, plans: projection.plans, memo: &memo.entries)
        if let opening = WorkflowOpening.messageId(projection),
           let i = entries.firstIndex(where: { $0.message?.id == opening && $0.message?.role == .user }),
           case .message(var m, let projected) = entries[i].kind {
            m.workflowOpening = true
            entries[i].kind = .message(m, projectedItem: projected)
        }
        let state = TimelineRunState(projection: projection)
        var input = TimelineRowsInput(
            entries: entries, latestRun: state.latestRun, runningRunId: state.runningRunId, isWorking: state.isWorking,
            runlessWorkActive: state.runlessWorkStartedAt != nil,
            activeTurnStartedAt: state.activeTurnStartedAt)
        input.pendingApprovals = PendingRequests.derive(projection).approvals
        input.isCompacting = state.isWorking && TimelineRunState.compactRequestActive(projection, latestRun: state.latestRun)
        input.providerStarting = state.latestRun.flatMap { latest in projection.runs.first { $0.id == latest.runId } }
            .flatMap { RunStartup.providerStarting(for: $0, in: projection) }
        return (input, changed)
    }

    /// Everything but the entries matches `other`: the row pass would fold and group the same way.
    func sameContext(_ other: TimelineRowsInput) -> Bool {
        latestRun == other.latestRun && runningRunId == other.runningRunId && isWorking == other.isWorking
            && isCompacting == other.isCompacting && providerStarting == other.providerStarting && pendingApprovals == other.pendingApprovals
            && runlessWorkActive == other.runlessWorkActive && activeTurnStartedAt == other.activeTurnStartedAt
            && expandedRunIds == other.expandedRunIds && expandedAttemptIds == other.expandedAttemptIds
            && expandedWorkGroupIds == other.expandedWorkGroupIds && subagentRequests == other.subagentRequests
    }
}

/// Run state the row pass reads (RT/threadExecution.ts:35-290, session-logic.ts:1069-1079).
public struct TimelineRunState: Sendable, Hashable {
    /// `deriveThreadActivityRun`: the newest run doing work, else the newest unheld run.
    public var latestRun: TimelineLatestRun?
    /// `deriveThreadRuntime.activeRunId`: the newest preparing, starting or running run.
    public var runningRunId: RunId?
    /// Phase `connecting` or `running`.
    public var isWorking: Bool
    public var runlessWorkStartedAt: T3Timestamp?
    public var activeTurnStartedAt: T3Timestamp?

    public init(projection: ThreadProjection) {
        // One pass over the runs for the three newest, each the first of the highest ordinal as `max(by:)` keeps it. It
        // runs on every streamed word, and four filtered copies of a 900-run thread's runs took 0.4 ms of each.
        var doing: Int?, running: Int?, unheldIndex: Int?
        let runs = projection.runs
        for i in runs.indices {
            let run = runs[i]
            switch run.status {
            case .preparing, .starting, .running:
                if running.map({ runs[$0].ordinal < run.ordinal }) ?? true { running = i }
                if doing.map({ runs[$0].ordinal < run.ordinal }) ?? true { doing = i }
            case .waiting:
                if doing.map({ runs[$0].ordinal < run.ordinal }) ?? true { doing = i }
            default: break
            }
            if !(run.status == .queued && run.queueHeld == true), unheldIndex.map({ runs[$0].ordinal < run.ordinal }) ?? true { unheldIndex = i }
        }
        let activity = (doing ?? unheldIndex).map { runs[$0] }
        latestRun = activity.map {
            TimelineLatestRun(runId: $0.id, status: $0.status, requestedAt: $0.requestedAt, startedAt: $0.startedAt, completedAt: $0.completedAt,
                              turnEnded: Self.turnEnded($0, projection.providerTurns))
        }
        runningRunId = running.map { runs[$0].id }
        isWorking = activity.map { [.preparing, .starting, .queued, .running, .waiting].contains($0.status) } ?? false
        // A provider-native subagent thread has a runless root turn whose status follows the child.
        if projection.thread.isProviderNativeSubagent,
            let root = projection.nodes.last(where: { $0.kind == "root_turn" && $0.runId == nil }),
            ["pending", "running", "waiting"].contains(root.status)
        {
            runlessWorkStartedAt = root.startedAt
        }
        if let run = activity, isWorking {
            activeTurnStartedAt = run.startedAt ?? run.requestedAt
        } else {
            activeTurnStartedAt = runlessWorkStartedAt
        }
        isWorking = isWorking || runlessWorkStartedAt != nil
    }

    /// `turnEnded` in `summarizeThreadRun` (threadExecution.ts:52-71): an active run whose attempt's latest provider
    /// turn is neither pending nor running.
    static func turnEnded(_ run: Run, _ providerTurns: [JSONValue]) -> Bool {
        guard [.preparing, .starting, .running, .waiting].contains(run.status), let attempt = run.activeAttemptId?.rawValue else { return false }
        func ordinal(_ turn: JSONValue) -> Double { if case .number(let n)? = turn["ordinal"] { return n }; return 0 }
        var latest: (turn: JSONValue, ordinal: Double)?
        for turn in providerTurns where turn["runAttemptId"]?.stringValue == attempt {
            let n = ordinal(turn)
            if latest.map({ $0.ordinal < n }) ?? true { latest = (turn, n) }
        }
        guard let status = latest?.turn["status"]?.stringValue else { return false }
        return status != "pending" && status != "running"
    }

    /// The server half of `isCompacting` (ChatView.tsx:3598-3615): the latest user message is a bare
    /// `/compact` in the unsettled activity run, and no completed compaction of that run has arrived.
    public static func compactRequestActive(_ projection: ThreadProjection, latestRun: TimelineLatestRun?) -> Bool {
        guard let run = latestRun, [.preparing, .queued, .starting, .running, .waiting].contains(run.status) else { return false }
        let items = projection.visibleTurnItems
        guard let index = items.lastIndex(where: { $0.item.type == .userMessage }) else { return false }
        let user = items[index].item
        guard user.runId == run.runId, (user["attachments"]?.arrayValue?.isEmpty ?? true),
              user.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/compact" else { return false }
        return !items[index...].contains { $0.item.type == .compaction && $0.item.runId == run.runId && $0.item.status == .completed }
    }
}

/// Port of the row pass in apps/web/src/components/chat/MessagesTimeline.logic.ts.
public enum TimelineRows {
    static let liveActivityRowId = "live-activity-row"
    static let workingRowId = "working-indicator-row"

    static func workGroupId(_ entryId: String) -> String { "work-group:\(entryId)" }

    // MARK: Run helpers (L:74-84, 712-958)

    /// `timelineEntryRunId`.
    static func runId(_ entry: TimelineEntry) -> RunId? {
        switch entry.kind {
        case .message(let m, _): m.role == .assistant ? m.runId : nil
        case .proposedPlan(let p): p.runId
        case .work(let w): w.runId
        case .event: nil
        case .htmlRender(_, let run), .mcpApp(_, let run), .sentMessage(_, let run): run
        }
    }

    /// `deriveTerminalAssistantMessageIds`: the last assistant message per run (or per prompt for
    /// runless replies) gets the footer and never folds.
    /// A mid-turn async reply is never the terminal one (MessagesTimeline.logic.ts:787-814 at 6316).
    static func terminalAssistantMessageIds(_ entries: [TimelineEntry]) -> Set<MessageId> {
        var lastByKey: [String: MessageId] = [:]
        var unkeyedIndex = 0
        for entry in entries {
            guard let message = entry.message else { continue }
            if message.role == .user { unkeyedIndex += 1; continue }
            guard message.role == .assistant, entry.messageRow?.item.assistantDelivery != "async" else { continue }
            lastByKey[message.runId.map { "turn:\($0.rawValue)" } ?? "unkeyed:\(unkeyedIndex)"] = message.id
        }
        return Set(lastByKey.values)
    }

    /// `deriveUnsettledRunId`: the running run, or the latest run until it records completion.
    static func unsettledRunId(_ latestRun: TimelineLatestRun?, runningRunId: RunId?) -> RunId? {
        if let runningRunId { return runningRunId }
        guard let latestRun else { return nil }
        let settled = latestRun.completedAt != nil && ![.running, .starting, .waiting].contains(latestRun.status)
        return settled ? nil : latestRun.runId
    }

    /// How many subagent rows a turn shows before "Show N more" (`INLINE_AGENT_LIMIT`, MessagesTimeline.logic.ts:520 at 6316).
    public static let inlineAgentLimit = 3

    /// `liveSubagentCardEntryIds` (MessagesTimeline.logic.ts:965-991 at 6316): a small batch of adjacent subagent rows
    /// of one run and provider turn stays visible while any member's child still works. A batch over the inline
    /// limit folds with its turn; the working and fold rows count its live members instead.
    static func liveSubagentCardEntryIds(_ entries: [TimelineEntry]) -> Set<String> {
        var visible = Set<String>()
        var batch: [TimelineEntry] = []
        func flush() {
            if batch.count <= inlineAgentLimit, batch.contains(where: { isWorkActive($0.eventItem!.item.status) }) {
                visible.formUnion(batch.map(\.id))
            }
            batch = []
        }
        for entry in entries {
            guard let item = entry.eventItem?.item, item.type == .subagent else { flush(); continue }
            if let previous = batch.last?.eventItem?.item, previous.runId != item.runId || previous.providerTurnId != item.providerTurnId {
                flush()
            }
            batch.append(entry)
        }
        flush()
        return visible
    }

    /// `isOrchestrationV2WorkActive` (orchestrationV2.ts:705-709).
    static func isWorkActive(_ status: TurnItemStatus) -> Bool { status == .pending || status == .running || status == .waiting }

    /// `timelineEntryFoldRunId` (L:862-878): the run whose fold an entry joins.
    static func foldRunId(_ entry: TimelineEntry, runlessKey: RunId?) -> RunId? {
        switch entry.kind {
        case .work(let w): return w.itemType == .systemNotice ? nil : (w.runId ?? runlessKey)
        case .message(let m, _): return m.role == .assistant ? (m.runId ?? runlessKey) : nil
        case .event(let row):
            return entry.isPersistentResourceCard || row.item.type == .subagent ? (row.item.runId ?? runlessKey) : nil
        case .proposedPlan, .htmlRender, .mcpApp, .sentMessage: return nil
        }
    }

    /// The turns subagent rows group by (`groupTimelineEntriesByTurn`, MessagesTimeline.logic.ts:1186-1282 at 6316), in
    /// order, with their subagent entries, and the last prompt's runless key. A resumed subagent keeps the turn that
    /// started it, like the turn folds. A finished child's wake that the previous turn launched joins that turn too,
    /// and when it reports completed delegated tasks it lands in `completedWakeIds`: the launching turn already shows
    /// their result. `separateWakeRunIds` keeps the live run's wakes apart.
    static func subagentTurns(_ entries: [TimelineEntry], separateWakeRunIds: Set<RunId>)
        -> (turns: [(runId: RunId, agents: [TimelineEntry])], runlessKey: RunId?, completedWakeIds: Set<String>)
    {
        var promptIndexByRunId: [RunId: Int] = [:]
        for (index, entry) in entries.enumerated() where startsResponse(entry) {
            if let runId = entry.message?.runId ?? entry.work?.runId, promptIndexByRunId[runId] == nil { promptIndexByRunId[runId] = index }
        }
        var order: [RunId] = []
        var agents: [RunId: [TimelineEntry]] = [:]
        var runlessKey: RunId?, responseKey: RunId?, previousKey: RunId?
        var wakes = WakeMatcher(separateRunIds: separateWakeRunIds)
        var completedWakeIds = Set<String>()
        for (index, entry) in entries.enumerated() {
            if let previous = previousKey, let item = wakes.match(entry, previous: previous) {
                if item.string("outcome") == "completed", NotificationSource.kind(item["source"]) == "delegated_task" {
                    completedWakeIds.insert(entry.id)
                }
            } else if startsResponse(entry) {
                let boundaryRunId = entry.message?.runId ?? entry.work?.runId
                runlessKey = boundaryRunId == nil ? RunId("runless:\(entry.id)") : nil
                responseKey = boundaryRunId ?? runlessKey
                previousKey = responseKey
                continue
            }
            if let m = entry.message, m.role == .user { continue }
            guard let ownRunId = foldRunId(entry, runlessKey: runlessKey) else { continue }
            let resolved = responseKey.map { (promptIndexByRunId[ownRunId] ?? -1) > index ? $0 : ownRunId } ?? ownRunId
            let runId = wakes.target(resolved)
            previousKey = runId
            guard let item = entry.eventItem?.item, item.type == .subagent else { continue }
            wakes.record(item, run: runId)
            if agents[runId] == nil { order.append(runId) }
            agents[runId, default: []].append(entry)
        }
        return (order.map { ($0, agents[$0] ?? []) }, runlessKey, completedWakeIds)
    }

    /// The wake half of `groupTimelineEntriesByTurn` (MessagesTimeline.logic.ts:1205-1231 at 6316): a notification
    /// that settles subagents the previous turn launched moves its own run into that turn, so the launching turn and
    /// its continuation fold as one "Worked for" row. Runs in `separateRunIds` (the live one) keep their wakes apart.
    struct WakeMatcher {
        let separateRunIds: Set<RunId>
        var taskRuns: [String: RunId] = [:], threadRuns: [String: RunId] = [:]
        var targets: [RunId: RunId] = [:]

        init(separateRunIds: Set<RunId>) { self.separateRunIds = separateRunIds }

        /// The wake's item when `entry` is a wake for `previous`, after pointing its run at `previous`.
        mutating func match(_ entry: TimelineEntry, previous: RunId) -> TurnItem? {
            guard let wake = entry.work, wake.itemType == .notification, let run = wake.runId, run != previous,
                  !separateRunIds.contains(run), let item = wake.projectedItem?.item,
                  TimelineRows.wakeMatches(item, run: previous, taskRuns: taskRuns, threadRuns: threadRuns)
            else { return nil }
            targets[run] = previous
            return item
        }

        func target(_ run: RunId) -> RunId { targets[run] ?? run }

        /// `createSubagentWakeMatcher().record`.
        mutating func record(_ item: TurnItem, run: RunId) {
            guard item.type == .subagent else { return }
            if let task = item.string("subagentId") { taskRuns[task] = run }
            if let child = item.string("childThreadId") { threadRuns[child] = run }
        }
    }

    /// `createSubagentWakeMatcher().matches` (client-runtime state/subagentRuntime.ts:107-137 at 6316): a settled
    /// notification about tasks or a child thread that `run` launched.
    static func wakeMatches(_ item: TurnItem, run: RunId, taskRuns: [String: RunId], threadRuns: [String: RunId]) -> Bool {
        guard item.type == .notification, let outcome = item.string("outcome"), outcome != "updated", outcome != "unknown" else { return false }
        let source = item["source"]
        switch NotificationSource.kind(source) {
        case "delegated_task":
            let ids = source?["taskIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
            return !ids.isEmpty && ids.allSatisfy { taskRuns[$0] == run }
        case "subagent":
            if let sourceRun = item.string("sourceRunId") { return RunId(sourceRun) == run }
            return source?["childThreadId"]?.stringValue.flatMap { threadRuns[$0] } == run
        default:
            return false
        }
    }

    /// `timelineEntryStartsResponse`: a real prompt or an automatic wake. A steer continues its turn.
    static func startsResponse(_ entry: TimelineEntry) -> Bool {
        if let m = entry.message {
            return m.role == .user && m.inputIntent != .steer && m.inputIntent != .promotedQueuedToSteer
        }
        return entry.work?.itemType == .notification
    }

    /// `lastResponseBoundaryIndex` (MessagesTimeline.logic.ts at 6347, #57355): a command completion delivered during
    /// its turn doesn't start a new response. A wake after the answer does.
    static func lastResponseBoundaryIndex(_ entries: [TimelineEntry]) -> Int {
        var index = entries.count - 1
        while index >= 0 {
            let entry = entries[index]
            if startsResponse(entry) {
                guard let work = entry.work, WorkLog.isCommandCompletion(work.structuredPayload) else { return index }
                let previous = index > 0 ? entries[index - 1] : nil
                let previousRun = previous.flatMap { $0.message.map(\.runId) ?? $0.work?.runId }
                if previous == nil || work.runId == nil || previousRun != work.runId { return index }
            }
            index -= 1
        }
        return -1
    }

    /// `liveAnswerPreview` (MessagesTimeline.logic.ts:1485-1498 at 4928): the first sentence of the newest assistant
    /// text or thought since the response began, which Zen's Thinking row shows in place of "Thinking".
    public static func liveAnswerPreview(_ entries: [TimelineEntry]) -> String? {
        let boundary = lastResponseBoundaryIndex(entries)
        var index = entries.count - 1
        while index > boundary {
            let entry = entries[index]
            let text = entry.message.map { $0.role == .assistant ? $0.text : "" }
                ?? (entry.work?.itemType == .reasoning ? entry.work?.detail ?? "" : "")
            let line = liveThoughtLine(text)
            if !line.isEmpty { return line }
            index -= 1
        }
        return nil
    }

    /// `deriveActiveVisualResponseRunIds` (L:900-927).
    static func activeVisualResponseRunIds(_ entries: [TimelineEntry], unsettledRunId: RunId?, isWorking: Bool) -> Set<RunId> {
        guard let unsettledRunId else { return [] }
        var ids: Set<RunId> = [unsettledRunId]
        guard isWorking else { return ids }
        for entry in entries.dropFirst(lastResponseBoundaryIndex(entries) + 1) {
            if let id = runId(entry) { ids.insert(id) }
        }
        return ids
    }

    /// `timelineEntryFailedItem`: a top-level failed `error` item.
    static func failedItem(_ entry: TimelineEntry) -> TurnItem? {
        let item: TurnItem? = switch entry.kind {
        case .event(let row): row.item
        case .work(let w): w.projectedItem?.item
        default: nil
        }
        guard let item, item.type == .error, item.status == .failed, item.parentItemId == nil else { return nil }
        return item
    }

    /// `failedTimelineRunIds` (L:941-956).
    static func failedRunIds(_ entries: [TimelineEntry], latestRun: TimelineLatestRun?) -> Set<RunId> {
        var failed = Set<RunId>()
        if let latestRun, latestRun.status == .failed { failed.insert(latestRun.runId) }
        for entry in entries { if let id = failedItem(entry)?.runId { failed.insert(id) } }
        return failed
    }

    // MARK: Folds (L:739-806, 961-1138)

    struct TurnFold {
        var runId: RunId
        var anchorEntryId: String
        var createdAt: T3Timestamp
        var hiddenEntryIds: Set<String>
        /// Every entry in the segment, including the cards a fold never hides.
        var entryIds: Set<String>
        var label: String
    }

    struct AttemptFold {
        var runId: RunId
        var attemptId: RunAttemptId
        var createdAt: T3Timestamp
        var hiddenEntryIds: Set<String>
        var deferredWorkItemIds: [String] = []
    }

    /// The source item ids of deferred anchors among `entries`, in order.
    static func deferredWorkItemIds<S: Sequence>(_ entries: S) -> [String] where S.Element == TimelineEntry {
        entries.compactMap { entry in
            guard let row = entry.work?.projectedItem, row.item.hasDeferredWork else { return nil }
            return row.sourceItemId.rawValue
        }
    }

    /// `completeSupersededReplyEntryIds` (MessagesTimeline.logic.ts:722-768, T3 2994 ec43786140): final replies of
    /// superseded attempts that finished before the steer replaced them. A steer stamps the attempt's `completedAt`
    /// when it is sent, and the provider closes a reply it cut off only after that, so a reply that completed earlier
    /// was whole. It must be the attempt's last output: trailing tool or reasoning work means the attempt went on.
    ///
    /// 4928 (`retainedAssistantReplyEntryIds`, MessagesTimeline.logic.ts at 4928, #34501): an answer whose provider
    /// marks it `phase: "final_answer"` always stays, and the timing guess applies only to answers without a phase.
    static func completeSupersededReplyEntryIds(_ entries: [TimelineEntry]) -> Set<String> {
        var lastOutput: [RunAttemptId: TimelineEntry] = [:]
        var ids = Set<String>()
        for entry in entries {
            if case .message(_, let row?) = entry.kind, row.item.type == .assistantMessage, row.item.assistantPhase == "final_answer" {
                ids.insert(entry.id)
            }
            guard let attempt = entry.attempt, attempt.status == "superseded" else { continue }
            switch entry.kind {
            case .message(let message, _) where message.role != .user: break
            case .work(let work) where work.itemType != .systemNotice && work.itemType != .notification: break
            default: continue
            }
            // Rows inside a deferred group's ordinals were not sent, so they cannot end the attempt (L:815-825 at 4928).
            if let end = lastOutput[attempt.id]?.work?.projectedItem?.item, end.hasDeferredWork,
               let last = end.deferredWork?.lastOrdinal,
               let ordinal = entry.work?.projectedItem?.item.ordinal ?? entry.messageRow?.item.ordinal, last > ordinal
            {
                continue
            }
            lastOutput[attempt.id] = entry
        }
        for entry in lastOutput.values {
            guard case .message(let message, let row) = entry.kind, !message.streaming, let item = row?.item,
                  item.type == .assistantMessage, item.assistantPhase == nil, item.status == .completed,
                  let done = item.completedAt?.epochMs, let superseded = entry.attempt?.completedAt?.epochMs, done < superseded
            else { continue }
            ids.insert(entry.id)
        }
        return ids
    }

    /// `deriveSupersededAttemptFolds`: hides provider output of a superseded attempt that the steer cut off. User
    /// messages, handoffs, resource cards, live subagents and notices stay; failed runs and attempts whose reply
    /// was already complete are exempt.
    static func supersededAttemptFolds(_ entries: [TimelineEntry], unfoldedRunIds: Set<RunId>, liveSubagentEntryIds: Set<String>,
                                       completeReplyEntryIds: Set<String> = []) -> [String: AttemptFold] {
        let completeAttemptIds = completeReplyEntryIds.isEmpty ? []
            : Set(entries.compactMap { completeReplyEntryIds.contains($0.id) ? $0.attempt?.id : nil })
        var order: [RunAttemptId] = []
        var byAttempt: [RunAttemptId: [TimelineEntry]] = [:]
        for entry in entries {
            guard let attempt = entry.attempt, attempt.status == "superseded", !completeAttemptIds.contains(attempt.id),
                !unfoldedRunIds.contains(attempt.runId),
                entry.message?.role != .user, entry.eventItem?.item.type != .handoff,
                !entry.isPersistentResourceCard, !entry.isWebContent, !liveSubagentEntryIds.contains(entry.id),
                entry.work?.itemType != .systemNotice
            else { continue }
            if byAttempt[attempt.id] == nil { order.append(attempt.id) }
            byAttempt[attempt.id, default: []].append(entry)
        }
        var folds: [String: AttemptFold] = [:]
        for id in order {
            guard let group = byAttempt[id], let first = group.first, let attempt = first.attempt else { continue }
            folds[first.id] = AttemptFold(runId: attempt.runId, attemptId: attempt.id, createdAt: first.createdAt,
                                          hiddenEntryIds: Set(group.map(\.id)), deferredWorkItemIds: deferredWorkItemIds(group))
        }
        return folds
    }

    /// `computeElapsedMs` (L:482-488).
    static func elapsedMs(_ start: T3Timestamp?, _ end: T3Timestamp?) -> Double? {
        guard let s = start?.epochMs, let e = end?.epochMs else { return nil }
        return Double(max(0, e - s))
    }

    /// `maxIsoTimestamp` (L:489-497).
    static func maxTimestamp(_ a: T3Timestamp?, _ b: T3Timestamp?) -> T3Timestamp? {
        guard let a else { return b }
        guard let b else { return a }
        guard let am = a.epochMs else { return b }
        guard let bm = b.epochMs else { return a }
        return bm > am ? b : a
    }

    /// `timelineEntryEnd` (MessagesTimeline.logic.ts:1031-1039 at 6316, #52794): a message ends when it last
    /// changed; work cut short by Stop or a restart ends when it stopped, not when it started.
    static func entryEnd(_ entry: TimelineEntry) -> T3Timestamp {
        if let message = entry.message { return message.updatedAt }
        guard let item = entry.work?.projectedItem?.item, let completed = item.completedAt,
              item.status == .interrupted || item.status == .cancelled else { return entry.createdAt }
        return maxTimestamp(entry.createdAt, completed) ?? entry.createdAt
    }

    /// `deriveTurnFolds` (MessagesTimeline.logic.ts:1363-1549 at 6316): a settled turn hides its activity before the
    /// terminal answer behind "Worked for ...". Failed error rows, work in progress and resource cards stay. A
    /// stopped turn stays open only while it is the latest run (#46443), and a failed one folds like any other (#49837).
    ///
    /// Also `deriveStandaloneTrailingWorkEntryIds` (:1320-1353): work after a folding turn's terminal reply that is
    /// still running or failed stays as its own rows instead of grouping.
    static func turnFolds(
        _ entries: [TimelineEntry], terminalIds: Set<MessageId>, latestRun: TimelineLatestRun?, unfoldedRunIds: Set<RunId>,
        runlessWorkActive: Bool, liveSubagentEntryIds: Set<String>, completeSupersededReplyEntryIds: Set<String> = [],
        separateWakeRunIds: Set<RunId> = []
    ) -> (folds: [String: TurnFold], standaloneTrailing: Set<String>, retainedReplies: Set<String>) {
        var interruptedRunIds = Set<RunId>()
        // A stopped turn ran until its stop landed.
        var stoppedAtByRunId: [RunId: T3Timestamp] = [:]
        // Where each run's prompt sits (T3 3105 9a01524f3, MessagesTimeline.logic.ts:1034-1040).
        var promptIndexByRunId: [RunId: Int] = [:]
        for (index, entry) in entries.enumerated() {
            if startsResponse(entry), let runId = entry.message?.runId ?? entry.work?.runId, promptIndexByRunId[runId] == nil {
                promptIndexByRunId[runId] = index
            }
            if let item = entry.eventItem?.item, let runId = item.runId,
                item.type == .runInterruptRequest || item.type == .runInterruptResult
            {
                interruptedRunIds.insert(runId)
                if item.type == .runInterruptResult { stoppedAtByRunId[runId] = maxTimestamp(stoppedAtByRunId[runId], entry.createdAt) }
            }
        }
        struct Group {
            var entries: [TimelineEntry] = []
            var terminal: TimelineEntry?
            var hasStreamingMessage = false
            var startBoundary: T3Timestamp?
            var anchorEntryId: String
            /// Each steer after the turn has produced output starts a new segment at this index into `entries`,
            /// so the steer sits between the work it split (a8bb769d65, L:1038-1042).
            var steerSegments: [(startIndex: Int, steer: TimelineEntry)] = []
            /// Each subagent wake run folded into this turn starts at this index into `entries` (6360, #58145).
            var wakeSegments: [(startIndex: Int, runId: RunId)] = []
        }
        var order: [RunId] = []
        var groups: [RunId: Group] = [:]
        var runlessKey: RunId?
        var responseKey: RunId?
        var pendingBoundary: (createdAt: T3Timestamp, anchorEntryId: String)?
        var wakes = WakeMatcher(separateRunIds: separateWakeRunIds)
        var previousKey: RunId?
        for (index, entry) in entries.enumerated() {
            if let previous = previousKey, wakes.match(entry, previous: previous) != nil {
                // The wake joins the turn that launched its subagents, below.
            } else if startsResponse(entry) {
                pendingBoundary = index + 1 < entries.count ? (entry.createdAt, entries[index + 1].id) : nil
                let boundaryRunId = entry.message?.runId ?? entry.work?.runId
                runlessKey = boundaryRunId == nil ? RunId("runless:\(entry.id)") : nil
                responseKey = boundaryRunId ?? runlessKey
                previousKey = responseKey
                continue
            }
            if let m = entry.message, m.role == .user, m.inputIntent == .steer || m.inputIntent == .promotedQueuedToSteer {
                // L:1064-1075. Back-to-back steers split once, after the last of them.
                if let steerRunId = (m.runId ?? responseKey).map(wakes.target), let count = groups[steerRunId]?.entries.count, count > 0 {
                    if groups[steerRunId]!.steerSegments.last?.startIndex == count { groups[steerRunId]!.steerSegments.removeLast() }
                    groups[steerRunId]!.steerSegments.append((count, entry))
                }
                continue
            }
            guard let ownRunId = foldRunId(entry, runlessKey: runlessKey) else { continue }
            // Resuming a subagent moves its item to the resuming run, but the item keeps its place in the turn that
            // started it. It folds with that turn, so the later run's fold still opens under its own prompt.
            let resolvedRunId = responseKey.map { (promptIndexByRunId[ownRunId] ?? -1) > index ? $0 : ownRunId } ?? ownRunId
            let runId = wakes.target(resolvedRunId)
            if let item = entry.eventItem?.item { wakes.record(item, run: runId) }
            previousKey = runId
            if groups[runId] == nil {
                order.append(runId)
                // Each prompt starts at most one turn; a second turn after it uses its own first entry.
                groups[runId] = Group(startBoundary: pendingBoundary?.createdAt, anchorEntryId: pendingBoundary?.anchorEntryId ?? entry.id)
                pendingBoundary = nil
            }
            if resolvedRunId != runId, groups[runId]!.wakeSegments.last?.runId != resolvedRunId {
                groups[runId]!.wakeSegments.append((groups[runId]!.entries.count, resolvedRunId))
            }
            groups[runId]!.entries.append(entry)
            if let message = entry.message {
                if terminalIds.contains(message.id) { groups[runId]!.terminal = entry }
                if message.streaming { groups[runId]!.hasStreamingMessage = true }
            }
        }

        func isFoldableTrailing(_ entry: TimelineEntry) -> Bool {
            entry.work.map { $0.toolLifecycleStatus != .inProgress && !WorkLog.displayIndicatesFailure($0) } ?? false
        }
        var folds: [String: TurnFold] = [:]
        var standaloneTrailing = Set<String>()
        var retainedReplies = Set<String>()
        for runId in order {
            guard let group = groups[runId] else { continue }
            // `deriveFoldRetainedAssistantEntryIds` (L:1292-1318): replies a folded turn keeps beside its answer.
            // ponytail: groups by fold run only, T3 also counts unfoldable events in the response; add if a card ever pauses a turn.
            if !group.hasStreamingMessage {
                let steerIndexes = Set(group.steerSegments.map(\.startIndex))
                var replies: [TurnFoldReplies.Entry] = []
                for index in 0...group.entries.count {
                    if steerIndexes.contains(index) { replies.append(.steer) }
                    if index < group.entries.count, let reply = foldReplyEntry(group.entries[index]) { replies.append(reply) }
                }
                retainedReplies.formUnion(TurnFoldReplies.retainedIds(replies))
            }
            if unfoldedRunIds.contains(runId) || (runlessWorkActive && runId == runlessKey) || group.hasStreamingMessage { continue }
            let terminalIndex = group.terminal.flatMap { t in group.entries.firstIndex { $0.id == t.id } } ?? group.entries.count
            if group.terminal != nil {
                for entry in group.entries[(terminalIndex + 1)...] where entry.work != nil
                    && entry.work?.sourceActivityKind != "context-compaction" && !isFoldableTrailing(entry) {
                    standaloneTrailing.insert(entry.id)
                }
            }
            // A stopped run stays itemized only until a newer run starts.
            if interruptedRunIds.contains(runId), latestRun == nil || latestRun?.runId == runId { continue }
            var hidden = Set<String>()
            // Folded dividers lose their place in the turn, so only the latest stays visible (MessagesTimeline.logic.ts at 4928, #34177).
            let visibleCompactionId = group.entries.last { $0.work?.sourceActivityKind == "context-compaction" }?.id
            for (index, entry) in group.entries.enumerated() {
                if entry.id == group.terminal?.id { continue }
                let isCompaction = entry.work?.sourceActivityKind == "context-compaction"
                if !isCompaction, index > terminalIndex, !isFoldableTrailing(entry) { continue }
                // Linked resources and still-working children outlive their run.
                // A finished reply a steer superseded answers its prompt, so it stays out (MessagesTimeline.logic.ts:1110-1116).
                if entry.id == visibleCompactionId || entry.isPersistentResourceCard || liveSubagentEntryIds.contains(entry.id)
                    || completeSupersededReplyEntryIds.contains(entry.id) || retainedReplies.contains(entry.id) {
                    continue
                }
                // A failed error row never folds away (:1444).
                if failedItem(entry) != nil { continue }
                if entry.work?.itemType == .notification { continue }
                // User input stays visible after the surrounding work settles (80df91b52b, MessagesTimeline.logic.ts:1151-1152).
                if entry.work?.questionAnswer != nil { continue }
                hidden.insert(entry.id)
            }
            // A lone compaction stays visible; it folds only with other work.
            func hidesNonCompaction(_ entries: ArraySlice<TimelineEntry>) -> Bool {
                entries.contains { hidden.contains($0.id) && $0.work?.sourceActivityKind != "context-compaction" }
            }
            guard !hidden.isEmpty, hidesNonCompaction(group.entries[...]), let first = group.entries.first, let last = group.entries.last else { continue }

            let isLatest = latestRun?.runId == runId
            // A subagent card after the terminal message was spawned by background work once the turn settled, so it adds
            // no turn time (MessagesTimeline.logic.ts:1230-1244 at 5258, #38869).
            let lateSubagentIds = Set(group.entries.enumerated().compactMap { index, entry in
                index > terminalIndex && entry.work?.itemType == .subagent ? entry.id : nil
            })
            let lastTurnEntry = group.entries.last { !lateSubagentIds.contains($0.id) } ?? last
            let stoppedAt = stoppedAtByRunId[runId]
            let lastWorkEnd = entryEnd(lastTurnEntry)
            let lastEntryEnd = maxTimestamp(lastWorkEnd, stoppedAt) ?? lastWorkEnd
            let turnEnd = maxTimestamp(group.terminal?.message?.updatedAt, lastEntryEnd) ?? lastEntryEnd
            // Wake runs folded into this turn count their own time, not the wait before them (L:1537-1564 at 6360).
            let spans: [(runId: RunId, startIndex: Int, start: T3Timestamp)] = [(runId, 0, group.startBoundary ?? first.createdAt)]
                + group.wakeSegments.map { ($0.runId, $0.startIndex, group.entries[$0.startIndex].createdAt) }
            var elapsed: Double? = 0
            for (index, span) in spans.enumerated() {
                let spanMs: Double?
                if latestRun?.runId == span.runId, let started = latestRun?.startedAt, let completed = latestRun?.completedAt {
                    spanMs = elapsedMs(started, completed)
                } else if index + 1 < spans.count {
                    let end = group.entries[span.startIndex..<spans[index + 1].startIndex].filter { !lateSubagentIds.contains($0.id) }
                        .reduce(nil) { maxTimestamp($0, entryEnd($1)) } ?? span.start
                    spanMs = elapsedMs(span.start, end)
                } else {
                    spanMs = elapsedMs(span.start, turnEnd)
                }
                elapsed = elapsed.flatMap { total in spanMs.map { total + $0 } }
            }
            let duration = elapsed.map(formatDuration)
            let isStoppedTurn = interruptedRunIds.contains(runId) || (isLatest && latestRun?.status == .interrupted)
            let label = isStoppedTurn
                ? (duration.map { "You stopped after \($0)" } ?? "You stopped this response")
                : (duration.map { "Worked for \($0)" } ?? "Worked")
            // The top row keeps the whole turn's time, steers included. Work after a steer folds under its own row
            // below that steer, keyed apart from the run so each segment opens on its own (L:1197-1221).
            func segment(_ entries: ArraySlice<TimelineEntry>) -> (hidden: Set<String>, ids: Set<String>) {
                let ids = Set(entries.map(\.id))
                return (hidden.intersection(ids), ids)
            }
            let firstSegment = segment(group.entries[..<(group.steerSegments.first?.startIndex ?? group.entries.count)])
            folds[group.anchorEntryId] = TurnFold(
                runId: runId, anchorEntryId: group.anchorEntryId, createdAt: group.startBoundary ?? first.createdAt,
                hiddenEntryIds: firstSegment.hidden, entryIds: firstSegment.ids, label: label)
            for (index, split) in group.steerSegments.enumerated() {
                let end = index + 1 < group.steerSegments.count ? group.steerSegments[index + 1].startIndex : group.entries.count
                let entries = group.entries[split.startIndex..<end]
                guard let anchor = entries.first, hidesNonCompaction(entries) else { continue }
                let segmentEnd = entries.filter { !lateSubagentIds.contains($0.id) }.map(entryEnd)
                    .reduce(index == group.steerSegments.count - 1 ? stoppedAt : nil, maxTimestamp) ?? split.steer.createdAt
                let ms = elapsedMs(split.steer.createdAt, segmentEnd)
                let members = segment(entries)
                folds[anchor.id] = TurnFold(
                    runId: RunId("\(runId.rawValue):steer:\(split.steer.id)"), anchorEntryId: anchor.id, createdAt: split.steer.createdAt,
                    hiddenEntryIds: members.hidden, entryIds: members.ids, label: ms.map { "Continued for \(formatDuration($0))" } ?? "Continued")
            }
        }
        return (folds, standaloneTrailing, retainedReplies)
    }

    /// `timelineEntryToTurnFoldReplyEntry` (MessagesTimeline.logic.ts:1147-1166 at 6316).
    static func foldReplyEntry(_ entry: TimelineEntry) -> TurnFoldReplies.Entry? {
        switch entry.kind {
        case .message(let message, let row):
            guard message.role == .assistant else { return nil }
            // `isBlankSettledReply` (:1110-1117).
            if !message.streaming, message.attachments.isEmpty, message.text.allSatisfy(\.isWhitespace) { return nil }
            let item = row?.item.type == .assistantMessage ? row?.item : nil
            return .assistant(id: entry.id, text: message.text, phase: item?.assistantPhase, delivery: item?.assistantDelivery)
        case .work(let work):
            if work.questionAnswer != nil { return .questionAnswer }
            if work.itemType == .reasoning { return .reasoning }
            return TurnFoldReplies.entry(work.projectedItem?.item)
        case .event(let row):
            return TurnFoldReplies.entry(row.item)
        default:
            return TurnFoldReplies.entry(nil)
        }
    }

    // MARK: Pre-passes (L:1246-1299)

    /// `HIDEABLE_TOOL_CALL_ITEM_TYPES` (4928 client-runtime work-log/presentation.ts:355-361).
    static let hideableToolCallItemTypes: Set<TurnItemType> = [.commandExecution, .fileChange, .fileSearch, .webSearch, .dynamicTool]

    /// `workEntryHiddenByToolCallVisibility` (presentation.ts:363-370), the "Tool calls in chat" setting (#30000):
    /// `hideAll` hides every command, edit, search and tool row, `hideSuccessful` only the completed ones that
    /// show no failure.
    public static func hiddenByToolCallVisibility(_ entry: WorkLogEntry, _ visibility: String) -> Bool {
        guard visibility != "showAll", let type = entry.itemType, hideableToolCallItemTypes.contains(type) else { return false }
        guard visibility == "hideSuccessful" else { return true }
        return entry.toolLifecycleStatus == .completed && !WorkLog.displayIndicatesFailure(entry)
    }

    /// `timelineRowEntries`' filter (4928 MessagesTimeline.logic.ts:1514-1560). Zen keeps the prompts, each turn's
    /// final answer once the turn moved past it, answers to a steer, kept replies and the work that needs the user.
    public static func filteringToolCalls(_ entries: [TimelineEntry], visibility: String, input: TimelineRowsInput? = nil) -> [TimelineEntry] {
        guard visibility != "showAll" else { return entries }
        guard visibility == "zen" else {
            return entries.filter { entry in entry.work.map { !hiddenByToolCallVisibility($0, visibility) } ?? true }
        }
        let answering = input?.isWorking == true && input?.latestRun?.turnEnded != true
        let answeringRunId = answering ? unsettledRunId(input?.latestRun, runningRunId: input?.runningRunId) : nil
        let answeringFrom = answering ? lastResponseBoundaryIndex(entries) + 1 : entries.count
        let terminalIds = terminalAssistantMessageIds(entries)
        let steerAnswers = inFlightSteerAnswerIds(entries)
        let retained = completeSupersededReplyEntryIds(entries)
        // Replies a folded turn keeps also show in Zen once the turn settled (MessagesTimeline.logic.ts:1808-1821 at 6316).
        let separateWakeRunIds: Set<RunId> = input?.latestRun.flatMap { $0.status != .completed ? [$0.runId] : nil } ?? []
        let foldRetained = turnFolds(entries, terminalIds: terminalIds, latestRun: input?.latestRun, unfoldedRunIds: [],
                                     runlessWorkActive: false, liveSubagentEntryIds: [],
                                     separateWakeRunIds: separateWakeRunIds).retainedReplies
        let pending = Set(input?.pendingApprovals.map(\.requestId) ?? [])
        return entries.enumerated().filter { index, entry in
            guard let message = entry.message else { return shownAsFinalAnswerOnly(entry, pendingApprovalRequestIds: pending) }
            return message.role != .assistant || steerAnswers.contains(message.id) || retained.contains(entry.id)
                || ((terminalIds.contains(message.id) || foldRetained.contains(entry.id))
                    && index < answeringFrom && (answeringRunId == nil || message.runId != answeringRunId))
        }.map(\.element)
    }

    /// `workShownAsFinalAnswerOnly` (L:1444-1462): subagent cards hide; pending approvals, answered questions,
    /// compactions, wakes and errors stay.
    static func shownAsFinalAnswerOnly(_ entry: TimelineEntry, pendingApprovalRequestIds: Set<String>) -> Bool {
        if case .event(let row) = entry.kind { return row.item.type != .subagent }
        guard let work = entry.work else { return true }
        if let item = work.projectedItem?.item, item.type == .approvalRequest, let id = item.requestId, pendingApprovalRequestIds.contains(id) { return true }
        return work.questionAnswer != nil || work.sourceActivityKind == "context-compaction" || startsResponse(entry)
            || work.tone == .error || work.sourceActivityKind == "runtime.error"
            || (work.itemType == .error && work.toolLifecycleStatus != .completed)
    }

    /// `deriveInFlightSteerAnswerIds` (L:1464-1483): the first reply after a steer, once another reply follows it.
    static func inFlightSteerAnswerIds(_ entries: [TimelineEntry]) -> Set<MessageId> {
        var ids = Set<MessageId>(), awaitingReply = false, candidate: MessageId?
        for entry in entries {
            if entry.work?.itemType == .reasoning { continue }
            let reply = entry.message.flatMap { $0.role == .assistant ? $0 : nil }
            if let candidate, reply != nil { ids.insert(candidate) }
            candidate = nil
            if let m = entry.message, m.role == .user {
                awaitingReply = m.inputIntent == .steer || m.inputIntent == .promotedQueuedToSteer
            } else if let reply, awaitingReply {
                candidate = reply.id
                awaitingReply = false
            }
        }
        return ids
    }

    /// `withoutSubagentDelegationRows` (6316 MessagesTimeline.logic.ts:1652-1683, #52489): a running or completed
    /// `delegate_task` call whose output names a task id that an app-owned subagent card of the same run carries
    /// draws no row of its own, so the card stands alone and "Waiting on N subagents" counts it. A failed call, one
    /// with an error result and one with no task id still show. Ids only: prompts can repeat.
    static func withoutSubagentDelegationRows(_ entries: [TimelineEntry]) -> [TimelineEntry] {
        var childrenByRun: [RunId: Set<String>] = [:]
        for entry in entries {
            guard case .event(let row) = entry.kind, row.item.type == .subagent, row.item.string("origin") == "app_owned",
                  let run = row.item.runId, let child = row.item.subagentId else { continue }
            childrenByRun[run, default: []].insert(child)
        }
        guard !childrenByRun.isEmpty else { return entries }
        return entries.filter { entry in
            guard let work = entry.work,
                  let item = work.projectedItem?.item ?? work.structuredPayload, item.type == .dynamicTool,
                  let run = item.runId, item.status == .running || item.status == .completed,
                  T3McpTools.definition(item.toolName)?.summaryAction == "delegate",
                  !WorkLog.displayIndicatesFailure(work) else { return true }
            let output = ThreadWebContent.compactOutput(item.output)
            guard !output.failed, let task = output.data?["taskId"]?.stringValue else { return true }
            return childrenByRun[run]?.contains(task) != true
        }
    }

    /// `settleSupersededReasoning`: a later entry ends thinking even without a completion, then
    /// `withoutSubagentDelegationRows`.
    static func rowEntries(_ entries: [TimelineEntry], settleLast: Bool = false) -> [TimelineEntry] {
        withoutSubagentDelegationRows(settledReasoning(entries, settleLast: settleLast))
    }

    static func settledReasoning(_ entries: [TimelineEntry], settleLast: Bool) -> [TimelineEntry] {
        entries.enumerated().map { index, entry in
            guard index < entries.count - 1 || settleLast, var work = entry.work, work.itemType == .reasoning, work.toolLifecycleStatus == .inProgress
            else { return entry }
            work.toolLifecycleStatus = .completed
            var settled = entry
            settled.kind = .work(work)
            return settled
        }
    }

    // MARK: Main pass (L:1326-1937)

    /// Port of `deriveMessagesTimelineRows`.
    public static func derive(_ input: TimelineRowsInput) -> [TimelineRow] {
        derive(input.entries, input, head: false)
    }

    /// The row pass over `entries`. `head` derives the front part of a thread whose later entries
    /// start with a prompt and share no run or attempt with this part (see `prepend`): the live
    /// tail (working header, live activity, thinking row) and the latest response belong to the
    /// later part, and no entry here is the thread's last.
    static func derive(_ entries: [TimelineEntry], _ input: TimelineRowsInput, head: Bool) -> [TimelineRow] {
        let entries = rowEntries(entries, settleLast: head)
        let terminalIds = terminalAssistantMessageIds(entries)
        let unsettled = unsettledRunId(input.latestRun, runningRunId: input.runningRunId)
        let failed = failedRunIds(entries, latestRun: input.latestRun)
        let liveSubagents = liveSubagentCardEntryIds(entries)
        let completeReplies = completeSupersededReplyEntryIds(entries)
        let attemptFolds = supersededAttemptFolds(entries, unfoldedRunIds: failed, liveSubagentEntryIds: liveSubagents,
                                                  completeReplyEntryIds: completeReplies)
        // The runs after the last prompt are in the later part, so only the unsettled run can be here.
        let activeResponseRunIds = head ? Set(unsettled.map { [$0] } ?? [])
            : activeVisualResponseRunIds(entries, unsettledRunId: unsettled, isWorking: input.isWorking)
        let runlessWorkActive = input.isWorking && input.runlessWorkActive
        // Live runless work keeps only the last prompt's runless turn open, and that prompt is later.
        // Only the live response stays unfolded; a failed run folds like the rest (MessagesTimeline.logic.ts:1962 at 6316).
        // `separateSubagentWakeRunIds` (L:1355-1361): the live run's wakes stay their own turn.
        var separateWakeRunIds = activeResponseRunIds
        if let latest = input.latestRun, latest.status != .completed { separateWakeRunIds.insert(latest.runId) }
        let (folds, standaloneTrailing, _) = input.zen ? ([:], [], []) : turnFolds(
            entries, terminalIds: terminalIds, latestRun: input.latestRun, unfoldedRunIds: activeResponseRunIds,
            runlessWorkActive: runlessWorkActive && !head, liveSubagentEntryIds: liveSubagents,
            completeSupersededReplyEntryIds: completeReplies, separateWakeRunIds: separateWakeRunIds)
        var collapsed = Set<String>()
        for fold in folds.values where !input.expandedRunIds.contains(fold.runId) { collapsed.formUnion(fold.hiddenEntryIds) }
        // Anchors a superseded attempt fold loads stay out of the turn fold's list (L:1661 at 4928).
        // The deferred anchors in entry order, found once; a thread without any pays one scan.
        let deferredAnchors: [(entryId: String, itemId: String)] = entries.compactMap { entry in
            guard let row = entry.work?.projectedItem, row.item.hasDeferredWork else { return nil }
            return (entry.id, row.sourceItemId.rawValue)
        }
        let supersededDeferredIds = deferredAnchors.isEmpty ? [] : Set(attemptFolds.values.flatMap(\.deferredWorkItemIds))
        var collapsedSuperseded = Set<String>()
        for fold in attemptFolds.values where !input.expandedAttemptIds.contains(fold.attemptId) {
            collapsedSuperseded.formUnion(fold.hiddenEntryIds)
        }
        let approvals = Dictionary(input.pendingApprovals.map { ($0.requestId, $0) }, uniquingKeysWith: { _, b in b })
        func pendingApproval(_ entry: TimelineEntry) -> PendingApproval? {
            guard let item = entry.work?.projectedItem?.item ?? entry.work?.structuredPayload,
                  item.type == .approvalRequest, let id = item.requestId else { return nil }
            return approvals[id]
        }
        // T3 3814 MessagesTimeline.logic.ts:1432-1443 keeps pending requests out of collapsed groups.
        for entry in entries where pendingApproval(entry) != nil {
            collapsed.remove(entry.id)
            collapsedSuperseded.remove(entry.id)
        }
        func runIsActiveResponse(_ runId: RunId?) -> Bool {
            runId.map { activeResponseRunIds.contains($0) } ?? runlessWorkActive
        }
        // A command that finishes during its turn joins the turn's work instead of a row of its own (#57355).
        func isStandaloneNotification(_ work: WorkLogEntry) -> Bool {
            work.itemType == .notification
                && !(input.isWorking && runIsActiveResponse(work.runId) && WorkLog.isCommandCompletion(work.structuredPayload))
        }

        // Each subagent is its own row in its turn's work (MessagesTimeline.logic.ts:2023-2083 at 6316, #54172): at most
        // three, running first, then "Show N more". Failed, waiting and needs-your-input ones always show, also in a
        // folded turn. The working row folds the live turn's work and agents together, and a fold row counts the live ones.
        let agentTurns = Self.subagentTurns(entries, separateWakeRunIds: separateWakeRunIds)
        collapsed.formUnion(agentTurns.completedWakeIds)
        var agentDisclosures: [String: TimelineRow.AgentDisclosure] = [:]
        var agentsByRun: [RunId: TimelineRow.TurnAgents] = [:]
        var workingAgents: TimelineRow.TurnAgents?
        for turn in agentTurns.turns {
            let active = input.isWorking && !head
                && (turn.runId == unsettled || (runlessWorkActive && turn.runId == agentTurns.runlessKey))
            var running: [String] = [], settled: [String] = []
            var live = 0
            for entry in turn.agents {
                let item = entry.eventItem!.item
                let isLive = isWorkActive(item.status)
                if isLive { live += 1 }
                if item.status == .failed || item.status == .waiting
                    || item.string("childThreadId").map({ input.subagentRequests[ThreadId($0)] != nil }) == true
                {
                    collapsed.remove(entry.id)
                    collapsedSuperseded.remove(entry.id)
                    continue
                }
                if !collapsed.contains(entry.id), !collapsedSuperseded.contains(entry.id) {
                    if isLive { running.append(entry.id) } else { settled.append(entry.id) }
                }
            }
            let groupId = "collapsed-work:\(turn.runId.rawValue)"
            let folded = active && input.expandedWorkGroupIds.contains(groupId)
            if active { workingAgents = TimelineRow.TurnAgents(running: live, groupId: groupId, expanded: !folded) }
            else { agentsByRun[turn.runId] = TimelineRow.TurnAgents(running: live) }
            let count = running.count + settled.count - inlineAgentLimit
            let listId = "agents:\(turn.runId.rawValue)"
            let listExpanded = input.expandedWorkGroupIds.contains(listId)
            if folded || (count > 0 && !listExpanded) {
                collapsed.formUnion((running + settled).dropFirst(folded ? 0 : inlineAgentLimit))
            }
            if !folded, count > 0,
               let last = turn.agents.last(where: { !collapsed.contains($0.id) && !collapsedSuperseded.contains($0.id) }) {
                agentDisclosures[last.id] = TimelineRow.AgentDisclosure(groupId: listId, count: count, expanded: listExpanded)
            }
            if folded {
                // The folded live turn keeps only what needs the user: failures and pending approvals.
                for entry in entries where entry.work != nil && (runId(entry) ?? agentTurns.runlessKey) == turn.runId {
                    let work = entry.work!
                    if pendingApproval(entry) == nil, !shownAsFinalAnswerOnly(entry, pendingApprovalRequestIds: Set(approvals.keys)),
                       !WorkLog.displayIndicatesFailure(work) {
                        collapsed.insert(entry.id)
                    }
                }
            }
        }
        func isInActiveRun(_ entry: WorkLogEntry) -> Bool {
            input.isWorking && entry.toolLifecycleStatus == .inProgress
                && (entry.runId.map { $0 == unsettled } ?? runlessWorkActive)
        }

        // A steer continues the current turn: the elapsed header stays under the initiating prompt.
        let activeTurnHeaderIndex = input.isWorking && !head ? lastResponseBoundaryIndex(entries) + 1 : entries.count

        // Contiguous trailing work of the active run collapses into one live row that survives
        // between actions (#8984).
        var activeToolEntries: [TimelineEntry] = []
        if input.isWorking, !head, workingAgents?.expanded != false, unsettled != nil || runlessWorkActive {
            var tailAttemptId: RunAttemptId??
            var index = entries.count - 1
            while index >= activeTurnHeaderIndex {
                let entry = entries[index]
                guard let w = entry.work, w.tone != .error, w.sourceActivityKind != "runtime.error",
                    w.itemType != .systemNotice, !isStandaloneNotification(w), w.itemType != .todoList, w.questionAnswer == nil, pendingApproval(entry) == nil, runIsActiveResponse(w.runId),
                    w.sourceActivityKind != "context-compaction", !collapsed.contains(entry.id),
                    !collapsedSuperseded.contains(entry.id), folds[entry.id] == nil, attemptFolds[entry.id] == nil
                else { break }
                if let tail = tailAttemptId {
                    if entry.attempt?.id != tail { break }
                } else {
                    tailAttemptId = .some(entry.attempt?.id)
                }
                activeToolEntries.insert(entry, at: 0)
                index -= 1
            }
        }
        let visibleActive = activeToolEntries.filter { WorkLog.isVisibleInGroup($0.work!, expandedToolGroupEntry: true) }
        let activeAnchor = activeToolEntries.first
        let latestVisible = visibleActive.last { $0.work!.itemType != .notification }
        let latestRunning = visibleActive.last { WorkLog.isActiveTurnActivity($0.work!) }
        let keepsActivityLive = latestRunning != nil || ((latestVisible.map { WorkLog.indicatesSuccess($0.work!) } ?? false) && approvals.isEmpty)
        let latestToolFailed = latestRunning == nil && latestVisible.map {
            $0.work!.toolLifecycleStatus != .declined && WorkLog.displayIndicatesFailure($0.work!)
        } == true
        let latestThought = visibleActive.last { $0.work!.itemType == .reasoning && !($0.work!.detail?.jsTrimmed.isEmpty ?? true) }
        var activeWorkRow: TimelineRow?
        if let anchor = activeAnchor, let latestVisible, !latestToolFailed {
            let groupId = workGroupId(anchor.id)
            activeWorkRow = TimelineRow(
                id: keepsActivityLive ? liveActivityRowId : "work-live:\(anchor.id)", createdAt: anchor.createdAt,
                kind: .workLive(
                    entry: (latestRunning ?? latestVisible).work!, groupedEntries: visibleActive.map { $0.work! }, groupId: groupId,
                    expanded: input.expandedWorkGroupIds.contains(groupId), active: keepsActivityLive, thought: latestThought?.work))
        }
        let activeWorkEntryIds = activeWorkRow != nil || latestToolFailed ? Set(activeToolEntries.map(\.id)) : []

        // A bare `/compact` turn is the compaction itself: one compaction row stands in for its prompt and working
        // indicator from the moment the turn starts, and an answered "compact before continuing?" question folds
        // into the compaction it asked for (MessagesTimeline.logic.ts:1551-1655, 0345e852ed).
        var compactionRuns: [RunId: String?] = [:]
        var compactedRunIds = Set<RunId>()
        var pendingResumeAge: [RunId: String] = [:]
        var resumeAgeByEntryId: [String: String] = [:]
        for entry in entries {
            if let m = entry.message, let run = m.runId, IdleCompaction.isCommand(m) {
                compactionRuns[run] = .some(IdleCompaction.reason(m))
            } else if let w = entry.work, let run = w.runId {
                if w.sourceActivityKind == "context-compaction" {
                    compactedRunIds.insert(run)
                    if let age = pendingResumeAge.removeValue(forKey: run) { resumeAgeByEntryId[entry.id] = age }
                }
                if let age = w.questionAnswer.flatMap(IdleCompaction.resumeAge) { pendingResumeAge[run] = age }
            }
        }
        func compactionTitle(_ run: RunId?, _ entryId: String) -> String? {
            guard let run else { return nil }
            if let reason = compactionRuns[run] ?? nil { return IdleCompaction.titles[reason] }
            return resumeAgeByEntryId[entryId].map { "Context compacted after \($0) idle" }
        }
        let activeCompactionEntry = entries.first { $0.work.map { $0.sourceActivityKind == "context-compaction" && isInActiveRun($0) } ?? false }
        let activeRunIsCompaction = input.isWorking && unsettled.map { compactionRuns[$0] != nil } == true
        // The item can finish before its run settles; only other work should keep activity visible.
        let compactionRunFinished = activeRunIsCompaction && unsettled.map { compactedRunIds.contains($0) } == true && activeCompactionEntry == nil
        let compactionOnlyRunFinished = compactionRunFinished && !entries.contains { e in
            runId(e) == unsettled && e.work?.sourceActivityKind != "context-compaction" && !(e.message.map(IdleCompaction.isCommand) ?? false)
        }
        let runningCompactionRunId = activeRunIsCompaction && !compactionRunFinished ? unsettled : nil
        // Compacting on return holds back the message the user just sent, so the working row says why it is
        // waiting. Any other compaction shows only its live divider, never both.
        let activeCompactionRunId: RunId? = runningCompactionRunId.flatMap { (compactionRuns[$0] ?? nil) == "onReturn" ? $0 : nil }
            ?? activeCompactionEntry.flatMap { resumeAgeByEntryId[$0.id] != nil ? $0.work?.runId : nil }
        let compactingLabel: String? = activeCompactionRunId == nil ? nil : "Compacting…"
        // T3 3814 MessagesTimeline.logic.ts:1581-1604 times an answered resume question from its compaction.
        let compactionStartedAt = runningCompactionRunId.flatMap { (compactionRuns[$0] ?? nil) == "onReturn" ? $0 : nil } == nil
            ? activeCompactionEntry.flatMap { resumeAgeByEntryId[$0.id] != nil ? $0.createdAt : nil } : nil
        let hasActiveCompaction = activeCompactionEntry != nil || (activeRunIsCompaction && !compactionRunFinished)

        var rows: [TimelineRow] = []
        var hasActivityRow = false
        func expandedBody(_ groupId: String, _ createdAt: T3Timestamp, _ grouped: [WorkLogEntry]) -> TimelineRow {
            TimelineRow(id: "\(groupId):details", createdAt: createdAt, kind: .work(groupedEntries: grouped, isExpandedToolGroup: true, displayLabel: nil))
        }
        /// `viewedImagesRows`: follows every tool group, folded or open, that viewed an image.
        func appendViewedImages(_ groupId: String, _ createdAt: T3Timestamp?, _ grouped: [WorkLogEntry]) {
            let images = WorkLog.viewedImages(grouped)
            if !images.isEmpty {
                let kind = TimelineRow.Kind.viewedImages(paths: images.map(\.path), pending: Set(images.filter(\.pending).map(\.path)))
                rows.append(TimelineRow(id: "\(groupId):viewed-images", createdAt: createdAt, kind: kind))
            }
        }
        // `zenAnswerLanded` (L:1872-1877): the ended run's answer already shows, so no working row follows it.
        let endedRunId = input.latestRun?.turnEnded == true ? input.latestRun?.runId : nil
        let zenAnswerLanded = input.zen && endedRunId != nil && (entries.lastIndex { runId($0) == endedRunId } ?? -1) >= activeTurnHeaderIndex
        func appendWorkingRow() {
            if compactionOnlyRunFinished || zenAnswerLanded { return }
            if runningCompactionRunId != nil, activeCompactionRunId == nil { return }
            var row = TimelineRow(id: workingRowId, createdAt: compactionStartedAt ?? input.activeTurnStartedAt, kind: .working(compacting: compactingLabel))
            row.agents = workingAgents
            rows.append(row)
        }

        var index = 0
        while index < entries.count {
            defer { index += 1 }
            let entry = entries[index]
            if input.isWorking, index == activeTurnHeaderIndex { appendWorkingRow() }
            if let row = activeWorkRow, entry.id == latestVisible?.id {
                rows.append(row)
                if case .workLive(_, let grouped, let groupId, let expanded, let active, _) = row.kind {
                    hasActivityRow = hasActivityRow || active
                    if expanded { rows.append(expandedBody(groupId, row.createdAt!, grouped)) }
                    appendViewedImages(groupId, row.createdAt, grouped)
                }
            }
            if let fold = folds[entry.id] {
                let deferred = deferredAnchors.isEmpty ? [] : deferredAnchors.filter { fold.entryIds.contains($0.entryId) && !supersededDeferredIds.contains($0.itemId) }.map(\.itemId)
                var foldRow = TimelineRow(
                    id: "turn-fold:\(fold.runId.rawValue)", createdAt: fold.createdAt,
                    kind: .turnFold(runId: fold.runId, label: fold.label, expanded: input.expandedRunIds.contains(fold.runId),
                                    deferredWorkItemIds: deferred))
                foldRow.agents = agentsByRun[fold.runId]
                rows.append(foldRow)
            }
            // The interrupt result is the marker; the request is transient bookkeeping. Both come after the fold row,
            // which can be anchored on either (MessagesTimeline.logic.ts:2335-2346 at 6316).
            if let event = entry.eventItem?.item {
                if event.type == .runInterruptRequest { continue }
                // The stopped compaction already has its own divider.
                if event.type == .runInterruptResult, let run = event.runId,
                   compactionRuns[run] != nil, compactedRunIds.contains(run) { continue }
            }
            if collapsed.contains(entry.id) { continue }
            if let fold = attemptFolds[entry.id] {
                rows.append(TimelineRow(
                    id: "attempt-fold:\(fold.attemptId.rawValue)", createdAt: fold.createdAt,
                    kind: .attemptFold(runId: fold.runId, attemptId: fold.attemptId, label: "Superseded attempt",
                                       expanded: input.expandedAttemptIds.contains(fold.attemptId), deferredWorkItemIds: fold.deferredWorkItemIds)))
            }
            if collapsedSuperseded.contains(entry.id) || activeWorkEntryIds.contains(entry.id) { continue }

            if let approval = pendingApproval(entry) {
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .pendingApproval(approval)))
                continue
            }
            switch entry.kind {
            case .work(let work) where work.sourceActivityKind == "context-compaction":
                let active = isInActiveRun(work)
                if active, let run = activeCompactionRunId, work.runId == run { continue }
                let reason = work.runId.flatMap { compactionRuns[$0] ?? nil }
                let failed = work.structuredPayload?.status == .failed
                let failure = failed ? work.structuredPayload?.string("summary")?.jsTrimmed.nonEmpty : nil
                var label = active ? reason.flatMap { IdleCompaction.compactingLabels[$0] } ?? work.label : work.label
                // The title leads the token counts in place of "Context compacted".
                if let title = compactionTitle(work.runId, entry.id), label.hasPrefix("Context compacted") {
                    label = title + label.dropFirst("Context compacted".count)
                }
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt,
                                        kind: .contextCompaction(label: label, active: active, failed: failed, failure: failure)))

            case .work(let work) where work.runId.map({ compactedRunIds.contains($0) }) == true
                && work.questionAnswer.flatMap(IdleCompaction.resumeAge) != nil:
                continue

            case .work(let work):
                if (work.itemType == .error && work.toolLifecycleStatus == .failed)
                    || work.tone == .error || work.sourceActivityKind == "runtime.error" || work.itemType == .systemNotice
                    || isStandaloneNotification(work) || work.itemType == .todoList || work.questionAnswer != nil
                {
                    rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .work(groupedEntries: [work], isExpandedToolGroup: false, displayLabel: nil)))
                    continue
                }
                var grouped = [work]
                var cursor = index + 1
                // Running or failed work after a folding turn's reply stays on its own (MessagesTimeline.logic.ts:2460-2466).
                while cursor < entries.count, cursor != activeTurnHeaderIndex, !standaloneTrailing.contains(entry.id) {
                    let next = entries[cursor]
                    guard let nextWork = next.work, !standaloneTrailing.contains(next.id),
                        nextWork.sourceActivityKind != "context-compaction", nextWork.tone != .error,
                        nextWork.sourceActivityKind != "runtime.error", nextWork.itemType != .systemNotice,
                        !isStandaloneNotification(nextWork), nextWork.itemType != .todoList, nextWork.questionAnswer == nil, pendingApproval(next) == nil, !activeWorkEntryIds.contains(next.id), !collapsed.contains(next.id),
                        !collapsedSuperseded.contains(next.id), folds[next.id] == nil, attemptFolds[next.id] == nil,
                        nextWork.runId == work.runId, next.attempt?.id == entry.attempt?.id
                    else { break }
                    grouped.append(nextWork)
                    cursor += 1
                }
                index = cursor - 1
                let visible = grouped.filter { WorkLog.isVisibleInGroup($0, expandedToolGroupEntry: isInActiveRun($0)) }
                guard !visible.isEmpty else { continue }
                let groupId = workGroupId(entry.id)
                let expanded = input.expandedWorkGroupIds.contains(groupId)
                let activeInProgress = visible.filter(isInActiveRun)
                if let latestActive = activeInProgress.last {
                    rows.append(TimelineRow(
                        id: "work-live:\(entry.id)", createdAt: entry.createdAt,
                        kind: .workLive(entry: latestActive, groupedEntries: visible, groupId: groupId, expanded: expanded, active: true, thought: nil)))
                    hasActivityRow = true
                    if expanded { rows.append(expandedBody(groupId, entry.createdAt, visible)) }
                } else if visible.count == 1, WorkLog.isToolLike(visible[0]) || visible[0].itemType == .notification {
                    let single = visible[0]
                    // A one-file create or edit reads "Created a.ts" from its own label (#57460).
                    let label = WorkLog.toolGroupAction(single) == .edit && WorkLog.fileAction(single) == nil
                        ? WorkLog.summarizeToolGroup(visible).summary : WorkLog.singleToolCallLabel(single)
                    rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .work(groupedEntries: visible, isExpandedToolGroup: false, displayLabel: label)))
                } else {
                    let primarySource = visible.first { $0.toolSource != nil }
                    let primaryIcon = primarySource?.toolSource.flatMap { source in
                        visible.first { $0.toolSource?.key == source.key && $0.toolIcon != nil }?.toolIcon ?? source.icon
                    }
                    let latestTool = visible.last(where: WorkLog.isToolLike)
                    let single = visible.count == 1 ? visible[0] : nil
                    let usesSingleLabel = single.map { WorkLog.isToolLike($0) && WorkLog.toolGroupAction($0) != .edit } ?? false
                    let summary = usesSingleLabel ? WorkLog.singleToolCallLabel(single!)
                        : single.map { !WorkLog.isToolLike($0) ? $0.label : nil } ?? nil
                    rows.append(TimelineRow(id: "work-toggle:\(entry.id)", createdAt: entry.createdAt, kind: .workToggle(TimelineRow.WorkToggle(
                        runId: work.runId, groupId: groupId, hiddenCount: visible.count, expanded: expanded,
                        summary: summary ?? WorkLog.summarizeToolGroup(visible).summary,
                        summaryKind: WorkLog.toolGroupSummaryKind(visible),
                        toolSurface: primarySource?.toolSurface ?? visible.last { $0.toolSurface != nil }?.toolSurface,
                        toolIcon: primaryIcon ?? visible.last { $0.toolIcon != nil }?.toolIcon,
                        summaryToolIcon: usesSingleLabel ? WorkLog.toolPresentation(single!, fallbackStatus: .completed)?.icon : nil,
                        hasFailure: latestTool.map(WorkLog.displayIndicatesFailure) ?? false))))
                    if expanded { rows.append(expandedBody(groupId, entry.createdAt, visible)) }
                }
                appendViewedImages(groupId, entry.createdAt, visible)

            case .proposedPlan(let plan):
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .proposedPlan(plan)))

            case .htmlRender(let page, _):
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .htmlRender(page)))

            case .mcpApp(let app, _):
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .mcpApp(app)))

            case .sentMessage(let text, let runId):
                // `SentMessageTimelineRow` (TimelineAssistantRows.tsx:154-185 at 6360): the answer's Markdown with no
                // footer or copy button, cited by its item id.
                var message = ChatMessage(id: MessageId(entry.id), role: .assistant, text: text, runId: runId, createdAt: entry.createdAt)
                message.sentToUser = true
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .message(
                    message, projectedItem: nil, showAssistantMeta: false, showAssistantCopyButton: false, assistantCopyStreaming: false)))

            case .event(let row):
                // Adjacent subagent cards from one run and provider turn merge into one row.
                if row.item.type == .subagent, let previous = rows.last, case .event(let prev, let subagents, let summary) = previous.kind,
                    prev.item.type == .subagent, prev.item.runId == row.item.runId, prev.item.providerTurnId == row.item.providerTurnId
                {
                    rows[rows.count - 1].kind = .event(prev, subagents: (subagents ?? [prev]) + [row], resourceSummary: summary)
                    rows[rows.count - 1].agentDisclosure = agentDisclosures[entry.id]
                    continue
                }
                var eventRow = TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .event(row, subagents: nil, resourceSummary: false))
                eventRow.agentDisclosure = agentDisclosures[entry.id]
                rows.append(eventRow)

            case .message(let message, _) where message.runId != nil && IdleCompaction.isCommand(message):
                let run = message.runId!
                guard !compactedRunIds.contains(run), run != activeCompactionRunId else { continue }
                let pending = run == runningCompactionRunId
                let label = pending ? (compactionRuns[run] ?? nil).flatMap { IdleCompaction.compactingLabels[$0] } ?? "Compacting context" : "Context compaction"
                rows.append(TimelineRow(id: "compaction:\(run.rawValue)", createdAt: entry.createdAt, kind: .contextCompaction(label: label, active: pending)))

            case .message(let message, let projected):
                let stillInProgress = message.role == .assistant && runIsActiveResponse(message.runId)
                // While the turn runs, the latest answer is only provisionally terminal.
                let showMeta = message.role == .assistant && terminalIds.contains(message.id) && !stillInProgress
                rows.append(TimelineRow(id: entry.id, createdAt: entry.createdAt, kind: .message(
                    message, projectedItem: projected, showAssistantMeta: showMeta, showAssistantCopyButton: showMeta,
                    assistantCopyStreaming: message.streaming || stillInProgress)))
            }
        }

        if input.isWorking, !head, !rows.contains(where: { $0.id == workingRowId }), activeTurnHeaderIndex == entries.count {
            appendWorkingRow()
        }
        // `compactionAwaitingRow` (MessagesTimeline.tsx:946-952): a `/compact` runs and neither a live compaction
        // row nor a compacting working row shows yet. The header reads "Compacting…" and Thinking keeps its height, blank.
        let compacting = input.isCompacting && !rows.contains { row in
            switch row.kind {
            case .contextCompaction(_, true, _, _), .working(_?): true
            default: false
            }
        }
        if compacting, let i = rows.firstIndex(where: { $0.id == workingRowId }) {
            rows[i].kind = .working(compacting: "Compacting…")
        }
        // `replyIsStreaming` (MessagesTimeline.logic.ts:2386-2390 at 5258, #41060): no Thinking under a reply that streams.
        let replyIsStreaming: Bool = if case .message(let m, _)? = entries.last?.kind { m.role == .assistant && m.streaming } else { false }
        if input.isWorking, input.latestRun?.turnEnded != true, !head, workingAgents?.expanded != false, !replyIsStreaming,
           !hasActiveCompaction, !compactionOnlyRunFinished,
           latestToolFailed || (!hasActivityRow && approvals.isEmpty) {
            // A failed latest tool hands the row back to thinking; its group stays reachable.
            if latestToolFailed, let anchor = activeAnchor {
                let groupId = workGroupId(anchor.id)
                let expanded = input.expandedWorkGroupIds.contains(groupId)
                rows.append(TimelineRow(id: liveActivityRowId, createdAt: input.activeTurnStartedAt,
                                        kind: .thinking(groupId: groupId, expanded: expanded, compacting: compacting,
                                                        label: input.providerStarting?.label ?? input.liveAnswerPreview,
                                                        providerDriver: input.providerStarting?.driver)))
                if expanded { rows.append(expandedBody(groupId, anchor.createdAt, visibleActive.map { $0.work! })) }
                appendViewedImages(groupId, anchor.createdAt, visibleActive.map { $0.work! })
            } else {
                // `runningSubagentsAtRunTail` (MessagesTimeline.logic.ts at 4928, #36334): the run has done nothing since
                // launching children that still run.
                // ponytail: counts the filtered entries, so Zen, which hides subagent cards, keeps Thinking; count before the filter if Zen users ask
                var waitingOn = 0
                if let run = unsettled {
                    for entry in entries.reversed() {
                        // The run's own finished reply is the parent parking on its children (5258 a6c69be8df, #41927).
                        if case .message(let m, _) = entry.kind, m.role == .assistant, !m.streaming, m.runId == run { continue }
                        guard case .event(let row) = entry.kind, row.item.type == .subagent, row.item.runId == run else { break }
                        if isWorkActive(row.item.status) { waitingOn += 1 }
                    }
                }
                rows.append(TimelineRow(id: liveActivityRowId, createdAt: input.activeTurnStartedAt,
                                        kind: .thinking(groupId: nil, expanded: nil, compacting: compacting,
                                                        label: input.providerStarting?.label ?? (waitingOn == 0 ? input.liveAnswerPreview
                                                            : waitingOn == 1 ? "Waiting on a subagent" : "Waiting on \(waitingOn) subagents"),
                                                        providerDriver: input.providerStarting?.driver)))
            }
        }

        if !head {
            let matched = Set(rows.compactMap { row -> String? in
                if case .pendingApproval(let approval) = row.kind { return approval.requestId }
                return nil
            })
            for approval in input.pendingApprovals where !matched.contains(approval.requestId) {
                rows.append(TimelineRow(id: "pending-approval:" + approval.requestId, createdAt: approval.createdAt, kind: .pendingApproval(approval)))
            }
        }
        var collapsedFoldMembers = Set<String>()
        for fold in folds.values where !input.expandedRunIds.contains(fold.runId) { collapsedFoldMembers.formUnion(fold.entryIds) }
        var result = attachTrailingToolGroupsToAssistant(attachCreatedThreadSummaries(rows, entries, collapsedFoldMembers: collapsedFoldMembers))
        for i in result.indices.dropLast() where result[i].isWorkLog && result[i + 1].isWorkLog {
            result[i].continuesWorkLog = true
        }
        markUserMessageBursts(&result)
        return result
    }

    /// Back-to-back messages you typed stack as one burst (MessagesTimeline.logic.ts:2409-2436 at 4928, #27305, #27978).
    static func markUserMessageBursts(_ rows: inout [TimelineRow]) {
        func own(_ i: Int) -> ChatMessage? {
            guard rows.indices.contains(i), case .message(let m, _, _, _, _) = rows[i].kind, UserMessagePresentation.isTypedByUser(m) else { return nil }
            return m
        }
        func steer(_ m: ChatMessage) -> Bool { m.inputIntent == .steer || m.inputIntent == .promotedQueuedToSteer }
        for i in rows.indices {
            guard let m = own(i) else { continue }
            let previous = own(i - 1)
            rows[i].groupedWithNext = own(i + 1) != nil
            rows[i].groupedWithPrevious = previous != nil
            rows[i].continuesSteer = previous.map { steer($0) && steer(m) } ?? false
        }
    }

    // MARK: Updates (L:2010-2165)

    /// The rows of one input and where each message's rows sit, so a streaming update can patch
    /// them in place (`MessagesTimelineRowsProjection`).
    public struct Derived: Sendable {
        public var input: TimelineRowsInput
        public var rows: [TimelineRow]
        /// Message id to its `message` and `assistantMeta` rows, counted back from the last row, so
        /// rows put in front by a history page leave them valid.
        var messageRowsFromEnd: [String: [Int]]
        /// Run and attempt to its last entry, counted back from the last entry. Built on the first
        /// history page, then kept up to date by each page.
        var lastScopeUseFromEnd: [ScopeKey: Int]?

        public init(_ input: TimelineRowsInput) {
            self.input = input
            rows = TimelineRows.derive(input)
            messageRowsFromEnd = [:]
            addMessageRows(0..<rows.count)
        }

        /// The indices of a message's rows.
        func messageRows(_ id: String) -> [Int] {
            (messageRowsFromEnd[id] ?? []).map { rows.count - 1 - $0 }
        }

        private mutating func addMessageRows(_ range: Range<Int>) {
            for index in range {
                if let m = rows[index].message { messageRowsFromEnd[m.id.rawValue, default: []].append(rows.count - 1 - index) }
            }
        }

        /// An older history page put `count` entries in front of the previous ones (`input` holds
        /// all of them; every later entry and the context stayed). Derives only the page and the
        /// old rows up to the first prompt that no run or attempt before it reaches past, and
        /// keeps every row after that prompt. Returns how many leading rows gave way to how many
        /// new ones, or nil, leaving `self` as it was, when the page needs a full pass.
        ///
        /// Cutting there is exact: everything the row pass shares across entries is keyed by run
        /// or attempt (turn and attempt folds, failures, interrupts, final answers, created-chat
        /// summaries), runless turns and work groups end at a prompt, the footer search and
        /// subagent merging stop at a message row, and the live tail sits after the last prompt.
        public mutating func prepend(_ input: TimelineRowsInput, count: Int) -> (replaced: Int, inserted: Int)? {
            let entries = input.entries, old = self.input.entries, n = entries.count
            guard count > 0, n == old.count + count, !rows.isEmpty, input.sameContext(self.input) else { return nil }
            var lastUse = lastScopeUseFromEnd ?? TimelineRows.lastScopeUse(old)
            // Where the last use of any run or attempt seen so far lies.
            var reach = -1
            var cut: Int?
            for i in 0..<n {
                let entry = entries[i]
                if i >= count, i > reach, entry.message?.role == .user, TimelineRows.startsResponse(entry) { cut = i; break }
                TimelineRows.forEachScope(entry) { key in reach = max(reach, lastUse[key].map { n - 1 - $0 } ?? i) }
            }
            guard let cut, let first = messageRows(entries[cut].id).first, rows[first].id == entries[cut].id else { return nil }
            for i in stride(from: count - 1, through: 0, by: -1) {
                TimelineRows.forEachScope(entries[i]) { key in if lastUse[key] == nil { lastUse[key] = n - 1 - i } }
            }
            let head = TimelineRows.derive(Array(entries[..<cut]), input, head: true)
            // Two of your messages meeting at the seam form a burst that spans the cut, so take the full pass.
            if let a = head.last?.message, let b = rows[first].message,
               UserMessagePresentation.isTypedByUser(a), UserMessagePresentation.isTypedByUser(b) { return nil }
            for row in rows[..<first] { if let m = row.message { messageRowsFromEnd[m.id.rawValue] = nil } }
            rows.replaceSubrange(0..<first, with: head)
            addMessageRows(0..<head.count)
            lastScopeUseFromEnd = lastUse
            self.input = input
            return (first, head.count)
        }
    }

    /// A run or an attempt, the scopes the row pass groups entries by.
    enum ScopeKey: Hashable, Sendable {
        case run(RunId)
        case attempt(RunAttemptId)
    }

    /// Every run and attempt an entry belongs to or names.
    static func forEachScope(_ entry: TimelineEntry, _ body: (ScopeKey) -> Void) {
        if let attempt = entry.attempt {
            body(.attempt(attempt.id))
            body(.run(attempt.runId))
        }
        if let id = runId(entry) { body(.run(id)) }
        if let id = entry.message?.runId { body(.run(id)) }
        if let work = entry.work {
            if let id = work.runId { body(.run(id)) }
            if let id = work.projectedItem?.item.runId { body(.run(id)) }
        }
        if let id = entry.eventItem?.item.runId { body(.run(id)) }
    }

    /// Each scope's last entry, counted back from the last entry.
    static func lastScopeUse(_ entries: [TimelineEntry]) -> [ScopeKey: Int] {
        var last: [ScopeKey: Int] = [:]
        for (i, entry) in entries.enumerated().reversed() {
            forEachScope(entry) { key in if last[key] == nil { last[key] = entries.count - 1 - i } }
        }
        return last
    }

    /// Port of `replaceStreamingMessageRows`: when the only change since `previous` is the text of
    /// streaming answers (the entries at `changedEntries`), their rows get the new text and every
    /// other row stays as it was. Returns the new state and the row indices that changed, or nil
    /// when the update needs a full pass.
    public static func patchingStreamingText(_ previous: Derived, input: TimelineRowsInput, changedEntries: [Int]) -> (Derived, [Int])? {
        guard input.entries.count == previous.input.entries.count, input.sameContext(previous.input) else { return nil }
        var next = previous
        next.input = input
        var changedRows: [Int] = []
        for index in changedEntries {
            let entry = input.entries[index], old = previous.input.entries[index]
            guard case .message(let message, let projected) = entry.kind, case .message(let oldMessage, let oldProjected) = old.kind,
                entry.id == old.id, entry.createdAt == old.createdAt, entry.attempt == old.attempt
            else { return nil }
            if projected != oldProjected {
                guard let projected, let oldProjected, isStreamingTextUpdate(oldProjected, projected) else { return nil }
            }
            if message == oldMessage, projected == oldProjected { continue }
            guard isStreamingTextUpdate(oldMessage, message) else { return nil }
            for rowIndex in previous.messageRows(message.id.rawValue) {
                switch next.rows[rowIndex].kind {
                case .message(_, _, let meta, let copy, let copyStreaming):
                    next.rows[rowIndex].kind = .message(
                        message, projectedItem: projected, showAssistantMeta: meta, showAssistantCopyButton: copy,
                        assistantCopyStreaming: copyStreaming)
                case .assistantMeta(_, _, let copy, let copyStreaming):
                    next.rows[rowIndex].kind = .assistantMeta(message, projectedItem: projected, showAssistantCopyButton: copy, assistantCopyStreaming: copyStreaming)
                default:
                    return nil
                }
                changedRows.append(rowIndex)
            }
        }
        return (next, changedRows)
    }

    /// `isStreamingMessageTextUpdate` (session-logic.ts:893-906): text and update time don't
    /// change a streaming answer's rows.
    static func isStreamingTextUpdate(_ previous: ChatMessage, _ next: ChatMessage) -> Bool {
        guard previous.role == .assistant, next.role == .assistant, previous.streaming, next.streaming else { return false }
        var same = previous
        same.text = next.text
        same.updatedAt = next.updatedAt
        return same == next
    }

    /// `isStreamingTurnItemTextUpdate` (session-logic.ts:908-929).
    static func isStreamingTextUpdate(_ previous: ProjectedTurnItem, _ next: ProjectedTurnItem) -> Bool {
        let a = previous.item, b = next.item
        guard a.type == .assistantMessage, b.type == .assistantMessage, a.streaming, b.streaming,
            previous.position == next.position, previous.visibility == next.visibility,
            previous.sourceThreadId == next.sourceThreadId, previous.sourceItemId == next.sourceItemId,
            (a.startedAt ?? a.updatedAt) == (b.startedAt ?? b.updatedAt),
            case .object(var x) = a.raw, case .object(var y) = b.raw
        else { return false }
        for key in ["text", "updatedAt"] {
            x[key] = nil
            y[key] = nil
        }
        return x == y
    }

    // MARK: Post passes (L:1151-1244, 1958-2004)

    /// `attachCreatedThreadSummaries`: created chats re-appear right after the run's final answer
    /// as summary cards, even when the work that created them folded away.
    /// `collapsedFoldMembers`: every entry of a closed fold's segment (a8bb769d65), so a card a steer's segment folds
    /// moves under the answer too.
    static func attachCreatedThreadSummaries(_ rows: [TimelineRow], _ entries: [TimelineEntry], collapsedFoldMembers: Set<String>) -> [TimelineRow] {
        var terminalIndexes: [RunId: Int] = [:]
        for (index, row) in rows.enumerated() {
            if case .message(let m, _, true, _, _) = row.kind, let runId = m.runId { terminalIndexes[runId] = index }
        }
        var createdByRun: [RunId: [TimelineRow]] = [:]
        for entry in entries {
            let projected: ProjectedTurnItem? = switch entry.kind {
            case .work(let w): w.projectedItem
            case .event(let p): p
            default: nil
            }
            guard let projected, projected.item.type == .threadCreated, let runId = projected.item.runId else { continue }
            createdByRun[runId, default: []].append(TimelineRow(
                id: "summary:\(entry.id)", createdAt: entry.createdAt, kind: .event(projected, subagents: nil, resourceSummary: true)))
        }
        guard !createdByRun.isEmpty else { return rows }
        return rows.enumerated().flatMap { index, row -> [TimelineRow] in
            if case .event(let p, _, _) = row.kind, p.item.type == .threadCreated, let runId = p.item.runId,
                let terminal = terminalIndexes[runId], collapsedFoldMembers.contains(row.id) || index > terminal
            {
                return []
            }
            if case .message(let m, _, true, _, _) = row.kind, let runId = m.runId {
                return [row] + (createdByRun[runId] ?? [])
            }
            return [row]
        }
    }

    /// `attachTrailingToolGroupsToAssistant`: when tool rows trail the final answer, the
    /// answer's footer moves below them as an `assistant-meta` row.
    static func attachTrailingToolGroupsToAssistant(_ rows: [TimelineRow]) -> [TimelineRow] {
        var withoutMeta = Set<String>()
        var metaAfterIndex: [Int: TimelineRow] = [:]
        for (messageIndex, row) in rows.enumerated() {
            guard case .message(let message, let projected, true, let copyButton, let copyStreaming) = row.kind,
                message.role == .assistant, let runId = message.runId
            else { continue }
            var lastTrailing = -1
            var hasTrailingToolGroup = false
            for index in rows.indices.dropFirst(messageIndex + 1) {
                let candidate = rows[index]
                switch candidate.kind {
                case .message: break
                case .workToggle(let toggle) where toggle.runId == runId:
                    hasTrailingToolGroup = true
                    lastTrailing = index
                    continue
                // The run's "Run interrupted" line counts too, so the footer sits under it (MessagesTimeline.logic.ts:1582-1590).
                case .event(let p, _, let summary) where (summary || p.item.type == .runInterruptResult) && p.item.runId == runId:
                    hasTrailingToolGroup = true
                    lastTrailing = index
                    continue
                case .work(let grouped, let isExpanded, _) where grouped.contains(where: { $0.runId == runId }):
                    if !isExpanded, grouped.contains(where: {
                        WorkLog.isToolLike($0) || ($0.projectedItem?.item.type == .error && $0.projectedItem?.item.status == .failed)
                    }) {
                        hasTrailingToolGroup = true
                    }
                    if hasTrailingToolGroup { lastTrailing = index }
                    continue
                default:
                    continue
                }
                break
            }
            guard lastTrailing >= 0 else { continue }
            withoutMeta.insert(row.id)
            metaAfterIndex[lastTrailing] = TimelineRow(
                id: "assistant-meta:\(message.id.rawValue)", createdAt: rows[lastTrailing].createdAt ?? message.updatedAt,
                kind: .assistantMeta(message, projectedItem: projected, showAssistantCopyButton: copyButton, assistantCopyStreaming: copyStreaming))
        }
        guard !metaAfterIndex.isEmpty else { return rows }
        var result: [TimelineRow] = []
        for (index, row) in rows.enumerated() {
            if withoutMeta.contains(row.id), case .message(let m, let p, _, _, let streaming) = row.kind {
                var copy = row
                copy.kind = .message(m, projectedItem: p, showAssistantMeta: false, showAssistantCopyButton: false, assistantCopyStreaming: streaming)
                result.append(copy)
            } else {
                result.append(row)
            }
            if let meta = metaAfterIndex[index] { result.append(meta) }
        }
        return result
    }

    /// `resolveAssistantMessageCopyState` (L:695-710): copy shows only for non-empty, settled text.
    ///
    /// // ponytail: copies the raw text; port `renderCodexDirectivesForCopy` when Codex directives
    /// appear in answers.
    public static func copyState(text: String?, showCopyButton: Bool, streaming: Bool) -> (text: String?, visible: Bool) {
        let hasText = !(text?.jsTrimmed.isEmpty ?? true)
        return (hasText ? text : nil, showCopyButton && hasText && !streaming)
    }
}
