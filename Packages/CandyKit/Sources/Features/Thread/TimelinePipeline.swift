import Foundation
import T3Protocol
import T3Store

/// Turns one thread's projection into timeline rows, rebuilding only what changed since the last
/// request. T3 does the same per update (ChatView.tsx:3911-3942, MessagesTimeline.tsx:874-920):
/// entries are reused across streaming updates, a streaming answer's rows are patched in place,
/// and anything else runs the full row pass. Here entries are also reused per row for tool and
/// status updates.
///
/// Requests run one at a time, on the main thread for short threads and off it for long ones;
/// `ThreadViewModel` guarantees that, which is why the class can be `@unchecked Sendable`.
final class TimelinePipeline: @unchecked Sendable {
    struct Request: Sendable {
        var projection: ThreadProjection?
        var projectionChanged: Bool
        var expandedRunIds: Set<RunId>
        var expandedAttemptIds: Set<RunAttemptId>
        var expandedWorkGroupIds: Set<String>
        /// Optimistic user messages, shown after the server's rows.
        var pending: [ChatMessage]
        /// The "Tool calls in chat" setting (`toolCallVisibility`, 4928 #30000).
        var toolCallVisibility = "showAll"
        /// The composer's selected provider instance, for the starting row of a send the server has no run for yet.
        var startingInstanceId: String?
        /// Child threads that wait on the user; their subagent rows always show.
        var subagentRequests: [ThreadId: PendingSubagentRequest] = [:]
    }

    struct Result: Sendable {
        var rows: [TimelineRow]
        /// Which rows differ from the previous result.
        var change: TimelineChange
    }

    private var memo = TimelineRowsInput.Memo()
    /// The projection's entries and run state, before UI state and optimistic messages.
    private var base: TimelineRowsInput?
    /// The rows last handed out and the optimistic messages in them.
    private var shown: TimelineRows.Derived?
    private var shownPending: [ChatMessage] = []
    /// Entries of `base` replaced in place since `shown`; nil once the list changed shape.
    private var changedSinceShown: Set<Int>? = []
    /// Entries an older history page put in front of `shown`'s, with every later entry unchanged.
    private var prependedSinceShown: Int?
    /// Full row passes run so far. Tests read it to check that streaming updates patch rows instead.
    private(set) var fullPasses = 0
    private var shownVisibility = "showAll"

    /// `input` with the composer's unconfirmed sends added. Tests that derive rows from scratch call it too,
    /// so their rows follow the same rules as the pipeline's.
    static func addingPending(_ pending: [ChatMessage], startingInstanceId: String?, to input: TimelineRowsInput?) -> TimelineRowsInput? {
        guard let last = pending.last else { return input }
        var source = input ?? TimelineRowsInput(entries: [])
        source.entries += pending.map { TimelineEntry.message($0.id.rawValue, $0) }
        // The optimistic half of `isCompacting` (ChatView.tsx:3601-3604): a `/compact` on its way
        // already counts as work, with the Compacting header.
        if ComposerCompaction.isCompactCommand(last.text, attachments: last.attachments.count) {
            source.isWorking = true
            source.isCompacting = true
        } else if !source.isWorking,
                  !(source.latestRun.map { [.preparing, .queued, .starting, .running, .waiting].contains($0.status) } ?? false) {
            // `providerStartingRun` (5258 ChatView.tsx:1605-1616, ff6b10e0a0 #41928): until the server has a run, a send
            // shows the provider it is starting instead of nothing. An unconfirmed optimistic message is T3's
            // `isSendBusy`, which counts as work (`deriveTimelineWorking`, 5258 ChatView.logic.ts:1426-1439); it leaves
            // when the stream carries the message or the send fails, so the row cannot outlive it.
            source.isWorking = true
            source.activeTurnStartedAt = last.createdAt
            source.providerStarting = startingInstanceId.map { RunStartup.ProviderStarting(driver: $0) }
        }
        return source
    }

    /// The rows for `request`, or nil when nothing changed.
    func run(_ request: Request) -> Result? {
        if request.projectionChanged {
            if let projection = request.projection {
                let (input, changed) = OpenTiming.measure("timeline entries") { TimelineRowsInput.derive(projection: projection, memo: &memo) }
                prependedSinceShown = changedSinceShown == [] && shown != nil ? memo.prepended : nil
                base = input
                if let changed, let since = changedSinceShown { changedSinceShown = since.union(changed) } else { changedSinceShown = nil }
            } else {
                base = nil
                memo = TimelineRowsInput.Memo()
                changedSinceShown = nil
            }
        }
        var source = base
        source?.expandedRunIds = request.expandedRunIds
        source?.expandedAttemptIds = request.expandedAttemptIds
        source?.expandedWorkGroupIds = request.expandedWorkGroupIds
        source?.subagentRequests = request.subagentRequests
        source = Self.addingPending(request.pending, startingInstanceId: request.startingInstanceId, to: source)
        var changed = changedSinceShown
        changedSinceShown = []
        var prepended = prependedSinceShown
        prependedSinceShown = nil
        // Hidden tool calls shift entry indexes, so the in-place patch and the page splice don't apply:
        // a filtered thread, and the switch back, take the full row pass.
        // ponytail: a full pass per streaming update while tool calls are hidden; filter inside the patch if long threads lag
        if request.toolCallVisibility != "showAll" || shownVisibility != "showAll" {
            if let input = source {
                source?.entries = TimelineRows.filteringToolCalls(input.entries, visibility: request.toolCallVisibility, input: input)
                source?.liveAnswerPreview = input.isWorking && request.toolCallVisibility == "zen" ? TimelineRows.liveAnswerPreview(input.entries) : nil
            }
            source?.zen = request.toolCallVisibility == "zen"
            if request.toolCallVisibility != shownVisibility || request.toolCallVisibility != "showAll" { changed = nil; prepended = nil }
        }
        shownVisibility = request.toolCallVisibility
        guard let source else {
            shown = nil
            shownPending = []
            return Result(rows: [], change: .all)
        }
        if let shown, let changed, request.pending == shownPending,
           let (patched, rows) = OpenTiming.measure("timeline rows", "patch", {
               TimelineRows.patchingStreamingText(shown, input: source, changedEntries: changed.sorted())
           }) {
            self.shown = patched
            return rows.isEmpty ? nil : Result(rows: patched.rows, change: .rows(rows))
        }
        // An older page derives only its own rows and the ones it reaches (`Derived.prepend`).
        if let prepended, var previous = shown, request.pending == shownPending {
            shown = nil  // `previous` holds the only reference, so the splice edits in place
            let splice = OpenTiming.measure("timeline rows", "page of \(prepended)") { previous.prepend(source, count: prepended) }
            shown = previous
            if let splice { return Result(rows: previous.rows, change: .head(replaced: splice.replaced, inserted: splice.inserted)) }
        }
        fullPasses += 1
        let derived = OpenTiming.measure("timeline rows", "\(source.entries.count) entries") { TimelineRows.Derived(source) }
        let previous = shown?.rows
        shown = derived
        shownPending = request.pending
        guard let previous else { return Result(rows: derived.rows, change: .all) }
        // T3 keeps unchanged rows (`computeStableMessagesTimelineRows`); here the diff tells the
        // main thread which rows to touch, so it never walks the whole list.
        let change = Self.diff(previous, derived.rows)
        if case .rows(let changed) = change, changed.isEmpty { return nil }
        return Result(rows: derived.rows, change: change)
    }

    /// The rows that differ: by index when the ids line up, else everything after the common prefix.
    static func diff(_ old: [TimelineRow], _ new: [TimelineRow]) -> TimelineChange {
        if old.count == new.count {
            var changed: [Int] = []
            for i in new.indices {
                guard old[i].id == new[i].id else { return .tail(firstDifference(old, new)) }
                if old[i] != new[i] { changed.append(i) }
            }
            return .rows(changed)
        }
        return .tail(firstDifference(old, new))
    }

    private static func firstDifference(_ old: [TimelineRow], _ new: [TimelineRow]) -> Int {
        var i = 0
        while i < old.count, i < new.count, old[i] == new[i] { i += 1 }
        return i
    }
}
