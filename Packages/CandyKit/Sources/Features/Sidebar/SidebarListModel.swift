import Foundation
import DesignSystem
import T3Protocol
import T3Store
import os

/// One row of the thread list, precomputed so the view only copies values into layers.
/// Field meanings follow `SidebarThreadRow` (apps/web/src/components/Sidebar.tsx:1270-2217).
public struct SidebarRowModel: Equatable, Sendable {
    /// `card` for pinned and active threads, `slim` for snoozed and settled (Sidebar.tsx:5258-5265).
    public enum Variant: Sendable { case card, slim }
    /// The row's primary hover action (`variantAction`, Sidebar.tsx:5274-5280).
    public enum Action: Sendable { case settle, unsettle, unsnooze }

    public var id: ThreadId
    public var variant: Variant
    public var action: Action
    public var section: SidebarSection
    public var title: String
    /// `group.displayName` of the thread's logical project.
    public var projectLabel: String?
    /// The project's own title: the monogram and its color derive from it (ProjectFavicon.tsx).
    public var projectTitle: String?
    /// The project's icon inputs (chosen icon, icon file).
    public var projectIcon: ProjectIconSource? = nil
    public var status: SidebarThreadStatus
    public var topStatus: SidebarTopStatus?
    /// `thread.goal?.status === "active"` relabels Working as "Goal".
    public var isGoal: Bool
    /// Worktree setup (`runtime.status === "preparing"`) reads "Setting up" (T3 4928 SidebarThreadRow.tsx:784-791).
    public var isPreparing = false
    public var isUnread: Bool
    public var isWoke: Bool
    /// A settle or snooze made offline waits to sync: the status slot reads "Pending" (#24917,
    /// SidebarThreadRow.tsx:164-176, 1098 at 5258).
    public var isPendingSync = false
    public var isPinned: Bool
    public var recedes: Bool
    public var isActive: Bool
    /// In the multi-selection (`bg-sidebar-row-selected`, Sidebar.tsx:1587-1588).
    public var isSelected = false
    /// The title is the inline rename field (Sidebar.tsx:1650-1663).
    public var isRenaming = false
    public var isRegeneratingTitle: Bool
    /// Relative time, or the settled time on the settled shelf.
    public var timeLabel: String
    /// Rewrite title's typing effect over the title, while it runs.
    public var titleTyping: TitleTyping.Phase?
    /// Redesign's flat Settled: the time joins the meta line after the branch, as in a project section.
    public var timeInMeta = false
    /// Snoozed rows show when they come back (`snoozeWakeLabel`).
    public var snoozeLabel: String?
    /// Start of the work a Working row counts from.
    public var workingStartedMs: Int64?
    /// The drivers the thread ran on, distinct and most recent first: the current one, then `providerInstanceHistory`.
    public var providers: [String]
    /// The thread's environment label, which starts the meta line on every row that has one, primary or not
    /// (`environmentLabelById`, T3 5258 Sidebar.tsx:3384, SidebarThreadRow.tsx:1281-1290, #40736). Redesign drops it
    /// while only one environment is set up, where every row would repeat the same name.
    public var environmentLabel: String? = nil
    /// `EnvironmentMachineKind` drawn before `environmentLabel`, `server` when unknown (Sidebar.tsx:3385-3387).
    public var environmentMachine = "server"
    /// `canSnooze`: the snooze button shows only where the server would accept it (Sidebar.tsx:1540-1545).
    public var canSnooze = true
    /// Terminals of this thread running a subprocess (`useThreadRunningTerminalIds`); above 0 shows
    /// the pulsing terminal glyph.
    public var terminalProcessCount = 0
    /// Dither: the row sits under its project's header, so it leaves the project out.
    public var inProjectSection = false
    /// A folder row on two lines, the title then the meta line (`folder-multiline`, #26463, Labs
    /// "Two-line folder rows"): 54pt with a meta line, 36pt without.
    public var folderMultiline = false
    /// Dither's compact row, from `SidebarListState.dither`.
    public var dither = false
    /// Redesign's one-line row (Settings > Redesign > Sidebar rows): the title, then the status and the age.
    public var oneLine = false
    /// A member row under a thread group's heading (6316 SidebarThreadRow.tsx:1845-2115, variant `outline`).
    public var groupOutline: SidebarGroupOutline? = nil
    /// The thread's checkout branch and whether it runs in a worktree, for the layout's `branch` item.
    public var branch: String? = nil
    public var isWorktree = false
    /// `runningSubagentCount`, for the layout's `subagents` item.
    public var runningSubagents = 0
    /// A default-theme card's lines from Appearance's row layout; nil under Redesign, which keeps its own rows.
    public var cardLines: SidebarCardLines? = nil
    /// The machine load note when this thread's agent is among the heaviest on a strained machine
    /// (SidebarThreadHostPressure.tsx): a warning icon after the pin.
    public var hostPressureNote: String? = nil
    /// Appearance's row layout in the default themes, for folder and outline rows; nil under Redesign.
    public var rowLayout: SidebarRowLayout? = nil

    /// A two-line folder row's or a group member's lines from the row layout; nil for other rows.
    var folderLines: SidebarCardLines.FolderLines? {
        guard let rowLayout, !dither, folderMultiline || groupOutline != nil else { return nil }
        return SidebarCardLines.folder(rowLayout, outline: groupOutline != nil) { hasContent($0) }
    }

    /// The one-line row's title takes 500 and the full text color: the thread waits on the user or has output
    /// they haven't read.
    var needsUser: Bool {
        isUnread || isWoke || topStatus == .input || topStatus == .action || topStatus == .request || topStatus == .approval
    }

    /// What the one-line row shows before the age. Color only where the thread needs the user; a finished thread shows
    /// nothing, its title's weight says it's unread.
    enum QuietStatus: Equatable {
        enum Tone: Equatable { case info, warning, error }
        case none, pending, working, woke
        case glyph(IconName, Tone)
    }

    var quietStatus: QuietStatus {
        if isPendingSync { return .pending }
        switch topStatus {
        case .working, .waiting: return .working
        case .input: return .glyph(.messageCircleQuestion, .info)
        case .action, .request: return .glyph(.userRound, .info)
        case .approval: return .glyph(.shieldQuestion, .warning)
        case .limited: return .glyph(.circleAlert, .warning)
        case .failed: return .glyph(.circleAlert, .error)
        case .woke: return .woke
        case .done, nil: return .none
        }
    }

    /// The linked pull request badge (`ThreadPullRequestBadgeControl`), nil without a link.
    public var pullRequestBadge: SidebarPullRequestBadge? = nil
    /// The linked issue badge beside it, nil without linked issues.
    public var issueBadge: SidebarIssueBadge? = nil
    /// Timestamps behind the labels, for the refresh timer.
    var timeAnchorMs: Int64?
    var snoozeWakeMs: Int64?

    /// `metaLineEmpty` (T3 5258 SidebarThreadRow.tsx:1278-1283): omit an otherwise empty metadata line, whose
    /// providers then move to the title line.
    var hasMetaLine: Bool {
        environmentLabel != nil || pullRequestBadge != nil || issueBadge != nil || terminalProcessCount > 0 || timeInMeta
    }

    /// Whether the thread has something to show for a layout item (the `nodeFor(token) !== null` of
    /// SidebarThreadRow.tsx:1640-1733 at 6316). The time always shows, as the status or the activity time.
    func hasContent(_ token: SidebarRowToken) -> Bool {
        switch token.id {
        case .title, .time, .spacer, .agents: true
        case .projectIcon: projectTitle != nil || projectLabel != nil
        case .projectName: !(projectLabel ?? "").isEmpty
        case .environment: environmentLabel != nil
        case .branch: branch != nil || token.form == .compact && isWorktree
        case .terminals: terminalProcessCount > 0
        case .pullRequest: pullRequestBadge != nil
        case .issues: issueBadge != nil
        case .subagents: runningSubagents > 0
        }
    }

    /// The status slot text as T3 renders it, for tests and accessibility.
    public var statusLabel: String? {
        if isPendingSync { return "Pending" }
        return switch topStatus {
        case .working: isPreparing ? "Setting up" : isGoal ? "Goal" : "Working"
        case .waiting: "Waiting"
        case .approval: "Approval"
        case .input: "Input"
        case .action: "Needs you"
        case .request: "Request"
        case .limited: "Limited"
        case .failed: "Failed"
        case .woke: "Woke"
        case .done: "Done"
        case nil: nil
        }
    }
}

public enum SidebarShelf: String, Sendable { case working, snoozed, settled }

/// Redesign's "when" filter on Settled (the user, 2026-11-21: "group by when"), by when each thread settled: its
/// `settledAt` (T3 orchestrationV2.ts:2268, read first by threadSort.ts:31), else its last activity.
public enum SettledRange: String, CaseIterable, Sendable {
    case any, today, yesterday, thisWeek, thisMonth, older

    public var title: String {
        switch self {
        case .any: "Any time"
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This week"
        case .thisMonth: "This month"
        case .older: "Older"
        }
    }

    /// What an empty range says to VoiceOver: "No settled threads from yesterday".
    public var emptyText: String {
        switch self {
        case .any: "No settled threads"
        case .older: "No settled threads from before this month"
        default: "No settled threads from \(title.lowercased())"
        }
    }

    /// The same under the Settled header, short enough to sit beside Show any time in the sidebar: "None yesterday".
    public var emptyTitle: String { self == .any ? "None" : "None \(title.lowercased())" }

    /// Whether a thread that settled at `ms` falls in the range. This week and this month include today. A thread
    /// with no time counts as older.
    public func contains(_ ms: Int64?, nowMs: Int64, calendar: Calendar = SettledRange.calendar) -> Bool {
        guard self != .any else { return true }
        guard let ms else { return self == .older }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000), now = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let today = calendar.startOfDay(for: now)
        switch self {
        case .any: return true
        case .today: return date >= today
        case .yesterday:
            guard let start = calendar.date(byAdding: .day, value: -1, to: today) else { return false }
            return date >= start && date < today
        case .thisWeek: return date >= (calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today)
        case .thisMonth: return date >= (calendar.dateInterval(of: .month, for: now)?.start ?? today)
        case .older: return date < (calendar.dateInterval(of: .month, for: now)?.start ?? today)
        }
    }

    /// The user's calendar; tests pin one per task.
    public static var calendar: Calendar { calendarOverride ?? .current }
    @TaskLocal public static var calendarOverride: Calendar?

    /// Threads the shell left out (`olderSettled`) settled before every loaded one, so only these ranges can hold them.
    var reachesUnloaded: Bool { self == .any || self == .thisMonth || self == .older }
}

/// A project section's header under Dither: the group's key, name, icon and how many threads it holds.
public struct SidebarProjectHeaderModel: Equatable, Sendable {
    public var key: String
    public var label: String
    public var projectTitle: String
    public var projectIcon: ProjectIconSource?
    public var count: Int
    public var expanded: Bool
    /// The Pinned section, with a pin for its icon.
    public var isPinned = false
    public var folder = false
    /// A folder whose project is pinned shows a pin after its name (6316 SidebarProjectFolderHeader.tsx:165, #55602).
    public var folderPinned = false
    public var dot: FolderDot? = nil
    public enum FolderDot: String, Sendable { case attention, failed, unread, working }
}

/// Where a member row sits in its group: the connector stops at the last one, and brightens while the group holds
/// the open thread. `tint` is the group icon's color while Labs' tint is on.
public struct SidebarGroupOutline: Equatable, Sendable {
    public var groupId: String
    public var last: Bool
    public var active: Bool
    public var tint: String?
    public init(groupId: String, last: Bool, active: Bool, tint: String? = nil) {
        self.groupId = groupId; self.last = last; self.active = active; self.tint = tint
    }
}

/// A thread group's heading (6316 SidebarThreadGroup.tsx:266-571, threadListLayout.ts:646-708).
public struct SidebarGroupHeaderModel: Equatable, Sendable {
    public var groupId: String
    public var section: SidebarSection
    public var group: ThreadGroup
    /// The listed members, in list order, for the menu and a heading drag.
    public var memberIds: [ThreadId]
    /// The shelf shows only some of the group's loaded members, so the count reads "N+".
    public var partial = false
    public var collapsed: Bool
    /// The group holds the open thread.
    public var active: Bool
    /// Collapsed only: the most urgent member's status, which takes the count's place.
    public var status: SidebarTopStatus?
    public var pullRequestCount = 0
    /// In Snoozed, the wake label every member shares; the member rows then drop theirs.
    public var sharedWakeLabel: String?
    /// The group icon's color while Labs' tint is on and the icon has one.
    public var tint: String?
    public var dither = false

    /// `group:<section>:<id>`: a group listed in two sections has a heading in each.
    public var key: String { "group:\(section.rawValue):\(groupId)" }
    public var name: String { group.name }
    public var count: Int { memberIds.count }
    public var countLabel: String { "\(count)\(partial ? "+" : "")" }
    public var icon: ProjectIconSource? {
        ProjectIconSource.override(group.icon).map { ProjectIconSource(title: group.name, workspaceRoot: "", override: $0) }
    }
}

/// The environments the merged shell spans: the primary (this machine), labels and machine kinds
/// (Sidebar.tsx `primaryEnvironmentId`, `environmentLabelById`, `useEnvironmentMachines`). Thread and
/// project ids are scoped (`EnvironmentScope`), so a row's environment is its id's prefix.
public struct SidebarEnvironments: Equatable, Sendable {
    /// Nil when no environment is this machine, which marks every thread as remote, as in T3's hosted app.
    public var primaryId: String?
    public var labels: [String: String]
    /// `resolveEnvironmentMachineKind`: the server's `platform.machine`, else `server`.
    public var machines: [String: String]

    public init(primaryId: String? = nil, labels: [String: String] = [:], machines: [String: String] = [:]) {
        self.primaryId = primaryId
        self.labels = labels
        self.machines = machines
    }

    public func machine(_ environmentId: String) -> String { machines[environmentId] ?? "server" }

    /// `projectGroupsSpanEnvironments` (sidebarProjectGrouping.ts:29-41): badges show only then.
    public static func span(_ groups: [SidebarModel.ProjectGroup]) -> Bool {
        Set(groups.flatMap { $0.members.compactMap(\.id.environmentId) }).count > 1
    }

    /// `ProjectEnvironmentBadge` (ProjectEnvironmentBadge.tsx:15-35): the first remote member's machine and
    /// "On <labels>" or "Also on <labels>". Nil when every member is on the primary environment.
    public func badge(_ group: SidebarModel.ProjectGroup) -> (machine: String, description: String)? {
        let remote = group.members.compactMap(\.id.environmentId).filter { $0 != primaryId }
            .map { (env: $0, label: labels[$0] ?? "Remote") }
            .sorted { $0.label.localizedCompare($1.label) == .orderedAscending }
        guard let first = remote.first else { return nil }
        var seen = Set<String>()
        let names = remote.map(\.label).filter { seen.insert($0).inserted }.joined(separator: ", ")
        return (machine(first.env), "\(remote.count < group.members.count ? "Also on" : "On") \(names)")
    }
}

/// A new-thread draft the composer keeps until its first send (T3's `DraftSessionState` plus its prompt).
public struct SidebarDraft: Equatable, Sendable {
    public var id: String
    public var projectId: ProjectId
    public var prompt: String
    public var createdAt: Date
    public init(id: String, projectId: ProjectId, prompt: String, createdAt: Date) {
        self.id = id
        self.projectId = projectId
        self.prompt = prompt
        self.createdAt = createdAt
    }
}

/// `SidebarDraftRow` (Sidebar.tsx:833-950): the project, then the prompt's first line.
public struct SidebarDraftRowModel: Equatable, Sendable {
    public var id: String
    public var projectLabel: String?
    public var projectTitle: String?
    public var projectIcon: ProjectIconSource? = nil
    public var preview: String
    public var isActive: Bool
    /// The `li`: `py-0.5` around `h-[4.875rem]` by default; the default themes follow the row layout.
    public var height: CGFloat = 82

    /// `draftCardHeightRem` (6316 SidebarDraftBlock.tsx:43-67): a card with every item of the layout showing and a
    /// growing title on one line, never shorter than the draft's own two lines.
    public static func height(_ layout: SidebarRowLayout) -> CGFloat {
        max(64, SidebarCardLines.resolve(layout, titleFitsOneLine: true) { _ in true }.height)
    }
}

/// `SidebarSearchResultRow` (Sidebar.tsx:2229-2380).
public struct SidebarSearchResultModel: Equatable, Sendable {
    public var id: ThreadId
    public var index: Int
    public var title: String
    public var projectTitle: String?
    public var projectIcon: ProjectIconSource? = nil
    public var timeLabel: String
    /// The server's message match, shown as the "You:" or "Agent:" excerpt.
    public var match: ThreadSearchMatch?
    public var query: String
    /// `aria-selected`: the keyboard and pointer highlight.
    public var isHighlighted: Bool
    public var isActive: Bool
}

public enum SidebarItem: Equatable, Sendable {
    case row(SidebarRowModel)
    /// "Settled (N)" collapsed, "Settled" expanded (Sidebar.tsx:5457-5499).
    case shelfHeader(SidebarShelf, label: String, expanded: Bool, count: Int = 0)
    /// "Show N more" under an expanded settled shelf (Sidebar.tsx:5531-5542). Zero reads "Load older": Redesign's
    /// filtered Settled can't know how many of the unloaded threads fall in its range.
    case showMore(count: Int)
    /// Redesign's Settled with a "when" filter that matches nothing, with its Show any time action.
    case settledEmpty(SettledRange)
    case draft(SidebarDraftRowModel)
    /// `sidebar-draft-divider` under the draft rows (Sidebar.tsx:1059-1063).
    case draftDivider
    case searchResult(SidebarSearchResultModel)
    /// The centered status line: "No threads found" while searching (Sidebar.tsx:5202-5209), or the
    /// list's empty state (Sidebar.tsx:5548-5575).
    case emptyText(String, search: Bool)
    /// "No projects yet" with its Add project button (Sidebar.tsx:5556-5569).
    case noProjects
    /// A project filter that hides every active thread, with its Show all projects button (T3 4928 Sidebar.tsx:3307-3358).
    case scopeEmpty(String)
    /// Dither (after Capy): a project's own section over its unpinned threads, collapsible.
    case projectHeader(SidebarProjectHeaderModel)
    /// A thread group's heading over its member rows.
    case groupHeader(SidebarGroupHeaderModel)

    public var key: String {
        switch self {
        case .row(let r): "thread:\(r.id.rawValue)"
        case .shelfHeader(let shelf, _, _, _): "shelf:\(shelf.rawValue)"
        case .showMore: "show-more"
        case .draft(let d): "draft:\(d.id)"
        case .draftDivider: "draft-divider"
        case .searchResult(let r): "search:\(r.id.rawValue)"
        case .emptyText, .noProjects, .scopeEmpty: "empty"
        case .settledEmpty: "settled-empty"
        case .projectHeader(let h): "project:\(h.key)"
        case .groupHeader(let h): h.key
        }
    }

    /// Kind for view recycling.
    var kind: Kind {
        switch self {
        // A group's member rows are T3's one-row `outline` variant, drawn by the slim row.
        case .row(let r): r.variant == .card && (r.groupOutline == nil || r.dither) ? .card : .slim
        case .shelfHeader: .shelf
        case .showMore: .showMore
        case .draft: .draft
        case .draftDivider: .divider
        case .searchResult: .searchResult
        case .emptyText: .emptyText
        case .noProjects, .scopeEmpty: .noProjects
        case .settledEmpty: .settledEmpty
        case .projectHeader: .projectHeader
        case .groupHeader: .groupHeader
        }
    }

    /// Redesign's one rhythm (after Capy): every row 30pt from the next, centre to centre, as the nav rows are. A row
    /// is 29 and the list's 1pt gap makes 30; its 28pt fill sits at the top, so fills stand 2pt apart like the nav rows'.
    static let oneLineHeight: CGFloat = 29
    static let rowFill: CGFloat = 28
    /// A Redesign project section's header: its label `sectionLabelCentre` down, `Space.s` more than a row's pitch below
    /// the row above (14 + 1 + 23 = 38) and one row pitch above its first row (37 - 22 + 1 + 14 = 30).
    static let sectionHeaderHeight: CGFloat = 37
    static let sectionLabelCentre: CGFloat = 22

    enum Kind: CaseIterable { case card, slim, shelf, showMore, draft, divider, searchResult, emptyText, noProjects, projectHeader, groupHeader, settledEmpty }

    /// Rows the keyboard can land on.
    var isFocusable: Bool { kind != .divider && kind != .emptyText }

    /// Layout height including the `py-0.5` of a card `li` (Sidebar.tsx:1955-2217). The list adds `gap-px`.
    var height: CGFloat {
        switch self {
        // Dither (after Capy): a two-line card, title then a small meta line.
        case .row(let r) where r.dither && r.oneLine: SidebarItem.oneLineHeight
        // An outline row always keeps its meta line: `py-1.5`, the 24pt title line, `mt-0.5` and the 16pt line.
        case .row(let r) where r.groupOutline != nil && !r.dither: r.folderLines?.meta == nil ? 36 : 54
        case .row(let r): r.variant == .card ? (r.dither ? 48 : r.cardLines?.height ?? (!r.hasMetaLine ? 64 : 82))
            : r.folderMultiline && (r.folderLines.map { $0.meta != nil } ?? r.hasMetaLine) ? 54 : 36
        case .draft(let d): d.height
        case .showMore: 36
        case .shelfHeader: 32
        case .draftDivider: 13 // `my-1.5 h-px`
        // `min-h-9 py-1`: a 20pt title line, plus a 16pt excerpt line when the server matched a message.
        case .searchResult(let r): r.match == nil ? 36 : 44
        case .emptyText: 64 // `py-6`, one text-xs line
        // `py-6 gap-2`: the line, then the `py-1 text-2xs` bordered button (16 + 8 + 2).
        case .noProjects, .scopeEmpty: 24 + 16 + 8 + 26 + 24
        case .projectHeader(let h): h.folder ? 32 : SidebarItem.sectionHeaderHeight
        // `h-9 pt-1`: a 4pt gap over the 32pt heading. Redesign: one of its project sections' headers.
        case .groupHeader(let h): h.dither ? SidebarItem.sectionHeaderHeight : 36
        // The state view's inline size: a 16pt icon line over its action, 8 above and below.
        case .settledEmpty: 8 + 20 + 8 + 24 + 8
        }
    }
}

/// Client-local list state: selection, shelf expansion (T3 keeps it in localStorage, default collapsed)
/// and the settled paging.
public struct SidebarListState: Equatable, Sendable {
    public var activeThreadId: ThreadId?
    /// Threads this client is renaming itself (Deeper rename): their rows show the regenerating glimmer.
    public var localTitleRegenerations: Set<ThreadId> = []
    /// Rewrite title's typing effect, per thread, while it runs.
    public var titleTypings: [ThreadId: TitleTyping.Phase] = [:]
    public var snoozedExpanded = false
    public var settledExpanded = false
    /// The Working beta shelf (`sidebarWorkingShelfEnabled`) and whether it is open (collapsed by default).
    public var boringSidebarEnabled = false
    public var usesProjectFolders: Bool { boringSidebarEnabled && !dither }
    /// `boringSidebarMultilineRows` (Labs, #26463): folder threads on two lines.
    public var boringSidebarMultilineRows = false
    public var workingShelfEnabled = false
    public var workingExpanded = false
    /// When this client saw threads leave the Working shelf; the inbox orders by it. Not compared.
    public var inboxReturns: SidebarInboxReturnTracker?
    /// `SETTLED_TAIL_INITIAL_COUNT` then `+ SETTLED_TAIL_PAGE_COUNT` per "Show more".
    public var settledVisibleCount = SidebarListBuilder.settledInitialCount
    public var scopedProjectIds: Set<ProjectId>?
    /// `sidebarProjectScopeKey`, a project group key. A key whose group is gone scopes nothing, as
    /// `scopedProjectGroup` resolves to null in T3 (Sidebar.tsx:2657-2674).
    public var projectScopeKeys: [String] = []
    public var projectScopeKey: String? {
        get { projectScopeKeys.first }
        set { projectScopeKeys = newValue.map { [$0] } ?? [] }
    }

    /// uiStateStore.ts:154-156, sidebarProjectGrouping.ts:87-96 (3814).
    public static func normalizedScopeKeys(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted }
    }

    /// An archived project is no filter choice, so its scope reads as all projects (Sidebar.tsx at 4928, #26154).
    func scopeGroups(_ groups: [SidebarModel.ProjectGroup]) -> [SidebarModel.ProjectGroup] {
        groups.filter { projectScopeKeys.contains($0.key) && !$0.archived }
    }
    /// Drafts to show, the open one already frozen (see `SidebarContentView.setDrafts`).
    public var drafts: [SidebarDraft] = []
    public var activeDraftId: String?
    public var capabilities = SidebarModel.Capabilities(threadSettlement: true, threadSnooze: true)
    /// Visits recorded on this device, for servers without `lastVisitedAt`.
    public var localVisits: [ThreadId: T3Timestamp] = [:]
    /// Threads with a settle or snooze waiting to sync (`pendingSyncAtom`).
    public var pendingSync: Set<ThreadId> = []
    public var environments = SidebarEnvironments()
    /// Scoped thread id to its terminals running a subprocess, from `subscribeTerminalMetadata`.
    public var terminalProcesses: [ThreadId: Int] = [:]
    /// Threads a sent draft is launching into, from the send until the server owns it (`usePromotingDraftThreadKeys`,
    /// composerDraftStore.ts:4442-4450 at 4928, #33783). They read as Setting up.
    public var launchingThreadIds: Set<ThreadId> = []
    /// Single linked issues' live states, by `SidebarIssueBadge.stateKey` (the app reads `issues.detail`).
    public var issueStates: [String: IssueState] = [:]
    /// `useThreadSelectionStore.selectedThreadKeys`: Cmd-click and Shift-click selection.
    public var selectedThreadIds: Set<ThreadId> = []
    /// `renamingThreadKey`.
    public var renamingThreadId: ThreadId?
    /// Each environment's scratch folder (`ServerConfig.scratchWorkspaceRoot`), normalized.
    public var scratchRoots: [String: String] = [:]
    /// `selectProjectGroupingSettings` (the Project grouping setting and its per-project overrides).
    public var grouping = SidebarModel.ProjectGrouping.current
    /// `optimisticDrop.order` (Sidebar.tsx:2851-2871): a dropped section keeps the order the drop showed
    /// while its key writes land one by one.
    public var heldOrder: (section: SidebarSection, order: [ThreadId])?
    /// Dither's project sections the user folded, by group key.
    public var collapsedProjects: Set<String> = []
    /// Dither in the sidebar's current appearance: compact rows under project sections.
    public var dither = false
    /// `redesignSidebarRows == "one"`: Redesign's thread rows on one line. The default, Two lines, puts a meta line
    /// under the title (the user, 2026-11-26: "keep 2 lines default").
    public var redesignOneLineRows = false
    /// Redesign's "when" filter on Settled, kept for the session.
    public var settledRange = SettledRange.any
    /// `sidebarProjectSortOrder` and the manual order it reads (`projectOrder`): Dither's project sections follow them.
    public var projectSortOrder = SidebarModel.SortOrder.manual
    public var projectOrder: [String] = []
    /// Per environment, the thread tags it hides while its `hideTaggedThreads` is on (T3 4928 #29053).
    public var hiddenThreadTags: [String: Set<String>] = [:]
    /// Environments whose server has Labs' Thread groups on (`threadGroupsEnabled`, 6316 settings.ts:1608). Threads on
    /// the others list as if ungrouped, as T3's shell reader drops their `group` (cr/state/threadShell.ts:522).
    public var threadGroupEnvironments: Set<String> = []
    /// Group collapse keys toggled away from how their section starts (`ThreadGroups.collapseKey`).
    public var toggledGroupKeys: Set<String> = []
    /// Labs' `sidebarThreadGroupTint`: a group and its rows take its icon color's tint.
    public var groupTint = false
    /// `sidebarRowLayout`, resolved once per change. Redesign's rows don't read it.
    public var rowLayout = SidebarRowLayouts.default
    /// A card row's width, set only while the layout's title grows under Fit, so a resize rebuilds no other layout.
    public var cardWidth: CGFloat = 0
    /// Threads whose agent weighs on a strained, connected machine, with the note their icon reads
    /// (`HostPressureWarning.threadNotes`).
    public var hostPressureNotes: [ThreadId: String] = [:]

    public init(activeThreadId: ThreadId? = nil) { self.activeThreadId = activeThreadId }

    public static func == (a: Self, b: Self) -> Bool {
        a.activeThreadId == b.activeThreadId && a.snoozedExpanded == b.snoozedExpanded
            && a.settledExpanded == b.settledExpanded && a.settledVisibleCount == b.settledVisibleCount
            && a.scopedProjectIds == b.scopedProjectIds && a.localVisits == b.localVisits
            && a.projectScopeKeys == b.projectScopeKeys && a.drafts == b.drafts && a.activeDraftId == b.activeDraftId
            && a.capabilities.threadSettlement == b.capabilities.threadSettlement
            && a.capabilities.threadSnooze == b.capabilities.threadSnooze && a.environments == b.environments
            && a.terminalProcesses == b.terminalProcesses && a.launchingThreadIds == b.launchingThreadIds && a.issueStates == b.issueStates && a.selectedThreadIds == b.selectedThreadIds
            && a.renamingThreadId == b.renamingThreadId && a.scratchRoots == b.scratchRoots && a.grouping == b.grouping
            && a.boringSidebarEnabled == b.boringSidebarEnabled && a.boringSidebarMultilineRows == b.boringSidebarMultilineRows && a.workingShelfEnabled == b.workingShelfEnabled && a.workingExpanded == b.workingExpanded
            && a.heldOrder?.section == b.heldOrder?.section && a.heldOrder?.order == b.heldOrder?.order
            && a.collapsedProjects == b.collapsedProjects && a.dither == b.dither && a.redesignOneLineRows == b.redesignOneLineRows
            && a.settledRange == b.settledRange
            && a.projectSortOrder == b.projectSortOrder && a.projectOrder == b.projectOrder
            && a.hiddenThreadTags == b.hiddenThreadTags && a.titleTypings == b.titleTypings
            && a.pendingSync == b.pendingSync
            && a.threadGroupEnvironments == b.threadGroupEnvironments && a.toggledGroupKeys == b.toggledGroupKeys && a.groupTint == b.groupTint
            && a.rowLayout == b.rowLayout && a.cardWidth == b.cardWidth && a.hostPressureNotes == b.hostPressureNotes
    }
}

public enum SidebarListBuilder {
    static let settledInitialCount = 10
    static let settledPageCount = 25

    /// `sidebarListItems` (Sidebar.tsx:3781-3829) without the drag-only markers and the beta Working shelf.
    /// What the list needs from a snapshot: project lookups, the resolved scope and the shelves.
    struct Context {
        var groups: [SidebarModel.ProjectGroup]
        var groupByProject: [ProjectId: SidebarModel.ProjectGroup] = [:]
        var projectById: [ProjectId: ProjectShell] = [:]
        var scopedGroup: SidebarModel.ProjectGroup?
        var scopedIds: Set<ProjectId>?
        var shelves: SidebarModel.Shelves
        /// The projects and threads Dither's section order reads.
        var projects: [ProjectShell]
        var threadShells: [ThreadShell]
        var olderCuts: [String: OlderSettledThreads] = [:]
        var unscopedOlderCut: OlderSettledThreads?
        /// `SidebarListState.threadGroupEnvironments`.
        var groupEnvironments: Set<String> = []
        /// The thread's group while its machine has groups on.
        func group(_ t: SidebarThread) -> ThreadGroup? {
            t.shell.group == nil ? nil : ThreadGroups.effectiveGroup(t.shell, enabledEnvironments: groupEnvironments)
        }
        var hiddenSettledCount: Int {
            let cuts = olderCuts.isEmpty ? unscopedOlderCut.map { ["": $0] } ?? [:] : olderCuts
            return cuts.reduce(0) { total, entry in
                let (env, cut) = entry
                let remote = cut.counts.filter { scopedIds?.contains($0.projectId) ?? true }.reduce(0) { $0 + $1.count }
                let before = T3Timestamp(cut.before).epochMs ?? 0
                let loaded = threadShells.filter {
                    (env.isEmpty || $0.id.environmentId == env) && (scopedIds?.contains($0.projectId) ?? true)
                        && $0.settledOverride?.rawValue == "settled" && $0.lineage.isListed
                        && ($0.settledAt?.epochMs ?? Int64.max) < before
                }.count
                return total + max(0, remote - loaded)
            }
        }

        init(snapshot: ShellSnapshot, state: SidebarListState, nowMs: Int64) {
            projects = snapshot.projects
            threadShells = snapshot.threads
            olderCuts = snapshot.olderSettledByEnvironment
            unscopedOlderCut = snapshot.olderSettled
            let groups = SidebarModel.buildProjectGroups(snapshot.projects, grouping: state.grouping, preferredEnvironmentId: state.environments.primaryId)
            self.groups = groups
            for group in groups { for id in group.memberProjectIds { groupByProject[id] = group } }
            for p in snapshot.projects { projectById[p.id] = p }
            let scoped = state.scopeGroups(groups)
            scopedGroup = scoped.count == 1 ? scoped.first : nil
            let scopedIds = scoped.isEmpty ? state.scopedProjectIds : Set(scoped.flatMap(\.memberProjectIds))
            self.scopedIds = scopedIds
            let requests = PendingSubagentRequests.byThread(snapshot.threads)
            let threads = snapshot.threads.filter { $0.archivedAt == nil && $0.deletedAt == nil }
                .map { SidebarThread($0, pendingSubagentRequest: requests[$0.id], launching: state.launchingThreadIds.contains($0.id)) }
            let returns = state.inboxReturns
            let groupEnvironments = state.threadGroupEnvironments
            self.groupEnvironments = groupEnvironments
            shelves = SidebarModel.buildShelves(threads, scopedProjectIds: scopedIds, capabilities: state.capabilities, nowMs: nowMs,
                                                workingShelf: state.workingShelfEnabled && !state.usesProjectFolders,
                                                sortActiveBySend: state.usesProjectFolders, returnedAt: { returns?.returnedAt($0) },
                                                isWorking: { returns?.isWorking($0) ?? SidebarModel.isThreadWorking($0) },
                                                grouped: { ThreadGroups.effectiveGroup($0.shell, enabledEnvironments: groupEnvironments) != nil })
        }
    }

    /// The scope popup's projects (`projectGroups`, Sidebar.tsx:2541-2544) in the `sidebarProjectSortOrder` setting's order.
    public static func projectScopeGroups(snapshot: ShellSnapshot?, primaryEnvironmentId: String? = nil,
                                          order: SidebarModel.SortOrder = .updatedAt, preferred: [String] = []) -> [SidebarModel.ProjectGroup] {
        guard let snapshot else { return [] }
        return SidebarModel.sortProjectGroups(
            SidebarModel.buildProjectGroups(snapshot.projects, preferredEnvironmentId: primaryEnvironmentId),
            projects: snapshot.projects, threads: snapshot.threads, order: order, preferred: preferred)
    }

    /// `sidebarListItems` (Sidebar.tsx:3781-3829) without the drag-only markers and the beta Working shelf,
    /// after the draft block (Sidebar.tsx:5393-5402), or the empty state (Sidebar.tsx:5548-5575).
    /// With a `cache`, only what changed since its last build is redone.
    public static func items(snapshot: ShellSnapshot?, state: SidebarListState, nowMs: Int64,
                             cache: SidebarListCache? = nil) -> [SidebarItem] {
        guard let snapshot else { return [] }
        let ctx = cache?.context(snapshot: snapshot, state: state, nowMs: nowMs) ?? Context(snapshot: snapshot, state: state, nowMs: nowMs)
        let drafts = draftRows(ctx, state: state)
        var items = threadItems(ctx, state: state, nowMs: nowMs, cache: cache)
        if !drafts.isEmpty { items = drafts.map(SidebarItem.draft) + [.draftDivider] + items }
        // T3 4928 Sidebar.tsx:3307-3358 (#35426): a filter can hide every active thread; say so even when its project
        // still has settled ones, and offer to clear it.
        let scoped = state.scopeGroups(ctx.groups)
        let noActive = !items.contains { if case .row(let r) = $0 { r.section != .settled } else { false } }
        let hasSettled = !items.isEmpty
        if snapshot.projects.isEmpty, items.isEmpty {
            return [.noProjects]
        } else if drafts.isEmpty, !state.usesProjectFolders, noActive, !hasSettled || !scoped.isEmpty {
            let place = scoped.count > 1 ? "these projects" : scoped.first?.label ?? ctx.scopedGroup?.label
            let text = place.map { "No \(hasSettled ? "active threads" : "threads") in \($0)\(hasSettled ? "" : " yet")" } ?? "No threads yet"
            items = [place == nil ? .emptyText(text, search: false) : .scopeEmpty(text)] + items
        } else if items.isEmpty {
            items = [.emptyText("No threads yet", search: false)]
        }
        cache?.record(items, state: state, nowMs: nowMs)
        return items
    }

    /// `SidebarDraftBlock` (Sidebar.tsx:962-1066): drafts with a prompt in the scoped projects, newest first.
    static func draftRows(_ ctx: Context, state: SidebarListState) -> [SidebarDraftRowModel] {
        state.drafts
            .filter { ctx.scopedIds?.contains($0.projectId) ?? true }
            .compactMap { d -> (SidebarDraftRowModel, Date)? in
                let preview = draftPreview(d.prompt)
                guard !preview.isEmpty else { return nil }
                let project = ctx.projectById[d.projectId]
                return (SidebarDraftRowModel(id: d.id, projectLabel: ctx.groupByProject[d.projectId]?.label ?? project?.title,
                                             projectTitle: project?.title, projectIcon: project.map(ProjectIconSource.init),
                                             preview: preview, isActive: d.id == state.activeDraftId,
                                             height: state.dither ? 82 : SidebarDraftRowModel.height(state.rowLayout)),
                        d.createdAt)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// The prompt's first line, trimmed, with context links by label and file links by name (SidebarDraftBlock.tsx:87-94
    /// at 5258).
    static func draftPreview(_ prompt: String) -> String {
        let trimmed = ComposerInlineTokens.previewText(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    /// Search mode (Sidebar.tsx:2893-2930, 5144-5210): every scoped thread in shelf order, title and PR
    /// matches first, then the server's message matches. No results: "Searching thread messages…" while
    /// the server search is pending, else "No threads found".
    public static func searchItems(snapshot: ShellSnapshot?, state: SidebarListState, query: String, matches: [ThreadSearchMatch],
                                   pending: Bool, failed: Bool = false, highlighted: Int, nowMs: Int64) -> [SidebarItem] {
        guard let snapshot else { return [] }
        let ctx = Context(snapshot: snapshot, state: state, nowMs: nowMs)
        let s = ctx.shelves
        let matchById = Dictionary(matches.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        let found = SidebarModel.searchSidebarThreads(s.pinned + s.active + s.working + s.snoozed + s.settled, query: query,
                                                      contentMatchIds: Set(matchById.keys))
        guard !found.isEmpty else {
            // A search that failed says so (T3 4928 Sidebar.tsx, #38155).
            return [.emptyText(pending ? "Searching thread messages\u{2026}" : failed ? "Couldn't search thread messages" : "No threads found",
                               search: true)]
        }
        return found.enumerated().map { i, t in
            .searchResult(SidebarSearchResultModel(
                id: t.id, index: i, title: t.shell.title, projectTitle: ctx.projectById[t.shell.projectId]?.title,
                projectIcon: ctx.projectById[t.shell.projectId].map(ProjectIconSource.init),
                timeLabel: SidebarModel.threadTimeLabel(t, section: .active, nowMs: nowMs), match: matchById[t.id],
                query: query, isHighlighted: i == highlighted, isActive: t.id == state.activeThreadId))
        }
    }

    static func threadItems(_ ctx: Context, state: SidebarListState, nowMs: Int64, cache: SidebarListCache? = nil) -> [SidebarItem] {
        // Thread groups (6316): one pass over the sorted shelves, so the cache's incremental shelves stay as they are.
        let shelves = ctx.groupEnvironments.isEmpty ? ctx.shelves
            : SidebarModel.groupShelves(ctx.shelves, sortActiveBySend: state.usesProjectFolders, group: ctx.group)
        let groups = !ctx.groupEnvironments.isEmpty
        func row(_ t: SidebarThread, _ section: SidebarSection) -> SidebarItem {
            guard let cache else { return .row(rowModel(t, section: section, ctx: ctx, state: state, nowMs: nowMs)) }
            return .row(cache.row(t, section: section, ctx: ctx, state: state, nowMs: nowMs))
        }
        // `orderItemsByPreferredIds`: the held ids first, in the drop's order, then the rest as sorted.
        func held(_ threads: [SidebarThread], _ section: SidebarSection) -> [SidebarThread] {
            guard let hold = state.heldOrder, hold.section == section else { return threads }
            let byId = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let first = hold.order.compactMap { byId[$0] }
            let placed = Set(first.map(\.id))
            let ordered = first + threads.filter { !placed.contains($0.id) }
            // A pending reorder can split a group, so its members are put back together (threadListLayout.ts:1274-1286).
            return groups ? ThreadGroups.adjacent(ordered, groupsFirst: section == .active, group: ctx.group) : ordered
        }
        func section(_ threads: [SidebarThread], _ section: SidebarSection, loaded: [SidebarThread]? = nil) -> [SidebarItem] {
            groups ? groupedRows(threads, section: section, loaded: loaded, ctx: ctx, state: state, nowMs: nowMs, row: row)
                : threads.map { row($0, section) }
        }
        var items: [SidebarItem] = []
        if state.usesProjectFolders {
            // Folders never show group headings; Pinned still groups (threadListLayout.ts:1312).
            items += section(held(shelves.pinned, .pinned), .pinned)
            items += folderSections(held(shelves.active, .active), ctx: ctx, state: state) { row($0, .active) }
        } else if state.dither {
            // Dither (after Capy): Pinned is a section like the projects, above them.
            let pinned = held(shelves.pinned, .pinned)
            if !pinned.isEmpty {
                let expanded = !state.collapsedProjects.contains(pinnedSectionKey)
                items.append(.projectHeader(SidebarProjectHeaderModel(key: pinnedSectionKey, label: "Pinned", projectTitle: "",
                                                                      projectIcon: nil, count: pinned.count, expanded: expanded, isPinned: true)))
                for item in section(pinned.filter { expanded || $0.id == state.activeThreadId }, .pinned) {
                    guard case .row(var model) = item else { items.append(item); continue }
                    model.inProjectSection = true; model.folderMultiline = state.boringSidebarMultilineRows
                    items.append(.row(model))
                }
            }
            // Redesign lists each Active group as its own section, above the projects.
            let active = held(shelves.active, .active)
            let (groupItems, rest) = groups ? ditherGroupSections(active, ctx: ctx, state: state, nowMs: nowMs, row: row) : ([], active)
            items += groupItems
            items += projectSections(rest, ctx: ctx, state: state) { row($0, .active) }
        } else {
            items += section(held(shelves.pinned, .pinned), .pinned)
            items += section(held(shelves.active, .active), .active)
        }
        if !shelves.working.isEmpty {
            let expanded = state.workingExpanded
            items.append(.shelfHeader(.working, label: expanded ? "Working" : "Working (\(shelves.working.count))", expanded: expanded, count: shelves.working.count))
            // Sending folds the open thread into the shelf; its row stays (Sidebar.tsx:3040-3055).
            items += shelves.working.filter { expanded || $0.id == state.activeThreadId }.map { row($0, .working) }
        }
        if !shelves.snoozed.isEmpty {
            let expanded = state.snoozedExpanded
            items.append(.shelfHeader(.snoozed, label: expanded ? "Snoozed" : "Snoozed (\(shelves.snoozed.count))", expanded: expanded, count: shelves.snoozed.count))
            // A collapsed shelf still renders the open thread (Sidebar.tsx:3027-3032), with no group heading.
            items += expanded ? section(shelves.snoozed, .snoozed)
                : shelves.snoozed.filter { $0.id == state.activeThreadId }.map { row($0, .snoozed) }
        }
        if !items.isEmpty || !shelves.settled.isEmpty || ctx.hiddenSettledCount > 0 {
            let expanded = state.settledExpanded
            items.append(.shelfHeader(.settled, label: expanded ? "Settled" : "Settled (\(shelves.settled.count + ctx.hiddenSettledCount))", expanded: expanded, count: shelves.settled.count + ctx.hiddenSettledCount))
            if expanded, state.dither {
                items += flatSettled(ctx: ctx, state: state, nowMs: nowMs, row: row)
            } else if expanded {
                var shown = Array(shelves.settled.prefix(state.settledVisibleCount))
                if let active = state.activeThreadId, !shown.contains(where: { $0.id == active }),
                   let hidden = shelves.settled.first(where: { $0.id == active }) {
                    shown.append(hidden) // the open route thread is always appended (Sidebar.tsx:2968-2984)
                }
                // A group's shown members list together under one heading, at its newest member's place (threadList.ts:396).
                items += groups ? section(ThreadGroups.adjacent(shown, group: ctx.group), .settled, loaded: shelves.settled)
                    : shown.map { row($0, .settled) }
                let hiddenCount = shelves.settled.count + ctx.hiddenSettledCount - shown.count
                if hiddenCount > 0 { items.append(.showMore(count: min(hiddenCount, settledPageCount))) }
            } else {
                items += shelves.settled.filter { $0.id == state.activeThreadId }.map { row($0, .settled) }
            }
        }
        return items
    }

    /// The settled time a row shows and the "when" filter reads: `settledAt`, nil without one.
    static func settledMs(_ t: SidebarThread) -> Int64? {
        t.shell.settledAt.flatMap { $0.isValid ? $0.epochMs : nil } ?? SidebarModel.resolveThreadActivityTimestamp(t)?.epochMs
    }

    /// Redesign's open Settled: the threads in the "when" range, newest settled first and paged as T3 pages them,
    /// in one flat list. The user had it grouped by project and then said "remove group by project bc its dumb"
    /// (2026-11-21), so each row carries its project's avatar instead. A range that matches nothing says so.
    static func flatSettled(ctx: Context, state: SidebarListState, nowMs: Int64,
                            row: (SidebarThread, SidebarSection) -> SidebarItem) -> [SidebarItem] {
        let range = state.settledRange
        let filtered = range == .any ? ctx.shelves.settled : ctx.shelves.settled.filter { range.contains(settledMs($0), nowMs: nowMs) }
        var shown = Array(filtered.prefix(state.settledVisibleCount))
        if let active = state.activeThreadId, !shown.contains(where: { $0.id == active }),
           let hidden = filtered.first(where: { $0.id == active }) {
            shown.append(hidden)
        }
        let unloaded = range.reachesUnloaded ? ctx.hiddenSettledCount : 0
        if shown.isEmpty && unloaded == 0 {
            return range == .any ? [] : [.settledEmpty(range)]
        }
        var items = shown.map { row($0, .settled) }
        let loadedHidden = filtered.count - shown.count
        if range == .any, loadedHidden + unloaded > 0 {
            items.append(.showMore(count: min(loadedHidden + unloaded, settledPageCount)))
        } else if loadedHidden > 0 || unloaded > 0 {
            // Only the loaded count is known inside a range.
            items.append(.showMore(count: unloaded > 0 ? 0 : min(loadedHidden, settledPageCount)))
        }
        return items
    }

    /// Sidebar.logic.ts:878-958 and Sidebar.tsx:495-514 (3814). A project with no active threads gets a folder only
    /// while you filter to it, so it can start one (T3 3824 #26387, Sidebar.logic.ts:920-948, Sidebar.tsx:1283).
    static func folderSections(_ threads: [SidebarThread], ctx: Context, state: SidebarListState,
                               row: (SidebarThread) -> SidebarItem) -> [SidebarItem] {
        let sorted = SidebarModel.sortProjectGroups(ctx.groups, projects: ctx.projects, threads: ctx.threadShells,
                                                     order: state.projectSortOrder, preferred: state.projectOrder)
        // Pinned projects lead; an archived project keeps a folder for its active threads, below the rest (#26154).
        let groups = ProjectOrganization.pickable(sorted) + sorted.filter(\.archived)
        let byGroup = Dictionary(grouping: threads, by: { ctx.groupByProject[$0.shell.projectId]?.key ?? "" })
        return groups.filter { group in ctx.scopedIds.map { !$0.isDisjoint(with: group.memberProjectIds) } ?? true }.flatMap { group -> [SidebarItem] in
            let list = byGroup[group.key] ?? []
            // A pinned open project keeps its folder so it can start a thread (`keepEmptyFolders`, #26154).
            if list.isEmpty, ctx.scopedIds == nil, !(group.pinned && !group.archived) { return [] }
            let expanded = !state.collapsedProjects.contains(group.key)
            let hidden = expanded ? [] : list.filter { $0.id != state.activeThreadId }
            var header = SidebarProjectHeaderModel(key: group.key, label: group.label,
                projectTitle: group.representative.title, projectIcon: ProjectIconSource(group.representative),
                count: hidden.count, expanded: expanded, folder: true)
            header.dot = folderDot(hidden, visits: state.localVisits)
            header.folderPinned = group.pinned
            return [.projectHeader(header)] + list.filter { expanded || $0.id == state.activeThreadId }.map {
                guard case .row(var model) = row($0) else { return row($0) }
                model.inProjectSection = true; model.folderMultiline = state.boringSidebarMultilineRows
                return .row(model)
            }
        }
    }

    static func folderDot(_ threads: [SidebarThread], visits: [ThreadId: T3Timestamp]) -> SidebarProjectHeaderModel.FolderDot? {
        let statuses = Set(threads.map(SidebarModel.resolveSidebarThreadStatus))
        if !statuses.isDisjoint(with: [.input, .approval, .request, .limited]) { return .attention }
        if statuses.contains(.failed) { return .failed }
        if threads.contains(where: {
            SidebarModel.resolveSidebarThreadStatus($0) == .ready && SidebarModel.hasUnseenCompletion(latestRun: $0.latestRun,
                lastVisitedAt: SidebarModel.resolveThreadLastVisitedAt(server: $0.shell.lastVisitedAt, local: visits[$0.id]),
                quiet: $0.shell.latestRunQuiet == true)
        }) { return .unread }
        return statuses.contains(.working) ? .working : nil
    }

    static let pinnedSectionKey = "pinned"

    /// Dither (after Capy): the unpinned threads under one header per project, in the `sidebarProjectSortOrder` order:
    /// Manual keeps the order the user dragged, so a new turn never moves a section. The open thread stays visible
    /// in a folded section.
    static func projectSections(_ threads: [SidebarThread], ctx: Context, state: SidebarListState,
                                row: (SidebarThread) -> SidebarItem) -> [SidebarItem] {
        var byKey: [String: [SidebarThread]] = [:]
        for t in threads {
            byKey[ctx.groupByProject[t.shell.projectId]?.key ?? "project:\(t.shell.projectId.rawValue)", default: []].append(t)
        }
        var order = SidebarModel.sortProjectGroups(ctx.groups, projects: ctx.projects, threads: ctx.threadShells,
                                                            order: state.projectSortOrder, preferred: state.projectOrder).map(\.key)
        // Threads whose project has no group yet (a snapshot mid-update) follow, in thread order.
        var placed = Set(order)
        for t in threads {
            let key = ctx.groupByProject[t.shell.projectId]?.key ?? "project:\(t.shell.projectId.rawValue)"
            if placed.insert(key).inserted { order.append(key) }
        }
        var items: [SidebarItem] = []
        for key in order {
            let list = byKey[key] ?? []
            guard let first = list.first else { continue }
            let group = ctx.groupByProject[first.shell.projectId]
            let project = ctx.projectById[first.shell.projectId]
            let expanded = !state.collapsedProjects.contains(key)
            items.append(.projectHeader(SidebarProjectHeaderModel(
                key: key, label: group?.label ?? project?.title ?? "Project", projectTitle: project?.title ?? group?.label ?? "",
                projectIcon: (group?.representative ?? project).map(ProjectIconSource.init), count: list.count, expanded: expanded)))
            for t in list where expanded || t.id == state.activeThreadId {
                guard case .row(var model) = row(t) else { continue }
                model.inProjectSection = true; model.folderMultiline = state.boringSidebarMultilineRows
                items.append(.row(model))
            }
        }
        return items
    }

    /// A thread row's model with the context's project lookups.
    static func rowModel(_ t: SidebarThread, section: SidebarSection, ctx: Context, state: SidebarListState, nowMs: Int64) -> SidebarRowModel {
        rowModel(t, section: section, project: ctx.projectById[t.shell.projectId],
                 group: ctx.groupByProject[t.shell.projectId], state: state, nowMs: nowMs)
    }

    /// `isScratchProject`: the project sits at its environment's scratch folder.
    public static func isScratch(_ project: ProjectShell, state: SidebarListState) -> Bool {
        guard let env = project.id.environmentId, let root = state.scratchRoots[env] else { return false }
        return SidebarModel.normalizeProjectPath(project.workspaceRoot) == root
    }

    static func rowModel(_ t: SidebarThread, section: SidebarSection, project: ProjectShell?,
                         group: SidebarModel.ProjectGroup?, state: SidebarListState, nowMs: Int64) -> SidebarRowModel {
        let shell = t.shell
        let lastVisited = SidebarModel.resolveThreadLastVisitedAt(server: shell.lastVisitedAt, local: state.localVisits[shell.id])
        let isActive = shell.id == state.activeThreadId
        let isSelected = state.selectedThreadIds.contains(shell.id)
        // Not gated on the open thread: its visit clears Done (ThreadVisitTracker), while a timer wake and a
        // mark-unread on the open thread stay until the user acts (Sidebar.tsx:1262-1279).
        let isUnread = SidebarModel.hasUnseenCompletion(latestRun: t.latestRun, lastVisitedAt: lastVisited, quiet: shell.latestRunQuiet == true)
        let isWoke = SidebarModel.isWoke(t, lastVisitedAt: lastVisited, nowMs: nowMs)
        let status = SidebarModel.resolveSidebarRowStatus(t, lastVisitedAt: lastVisited)
        let variant: SidebarRowModel.Variant = section == .snoozed || section == .settled || state.usesProjectFolders && section == .active ? .slim : .card
        let action: SidebarRowModel.Action = section == .snoozed ? .unsnooze : section == .settled ? .unsettle : .settle
        let anchor: T3Timestamp? = section == .settled
            ? SidebarModel.resolveSettledThreadTimestamp(t) : SidebarModel.resolveThreadActivityTimestamp(t)
        let wake = section == .snoozed ? shell.snoozedUntil?.epochMs : nil
        let working = status == .working
            ? SidebarModel.resolveWorkingStartedAt(latestRun: t.latestRun, runtime: t.runtime)?.epochMs : status == .waiting ? t.latestRun?.completedAt?.epochMs : nil
        var model = SidebarRowModel(
            id: shell.id, variant: variant, action: action, section: section, title: shell.title,
            projectLabel: group?.label ?? project?.title, projectTitle: project?.title, projectIcon: project.map(ProjectIconSource.init),
            status: status,
            topStatus: SidebarModel.resolveSidebarV2TopStatus(status: status, isUnread: isUnread, isWoke: isWoke,
                                                              waitsOnlyOnUserAction: t.waitsOnlyOnUserAction),
            isGoal: shell.goal?.status == .active,
            isUnread: isUnread, isWoke: isWoke, isPinned: shell.pinnedAt != nil,
            recedes: SidebarModel.shouldRecedeSidebarThread(status: status, isUnread: isUnread, isWoke: isWoke,
                                                            isActive: isActive, isSelected: isSelected),
            isActive: isActive, isSelected: isSelected, isRenaming: state.renamingThreadId == shell.id,
            isRegeneratingTitle: shell.titleRegeneration != nil || state.localTitleRegenerations.contains(shell.id),
            timeLabel: SidebarModel.threadTimeLabel(t, section: section, nowMs: nowMs),
            snoozeLabel: wake.map { snoozeWakeLabel(wakeMs: $0, nowMs: nowMs) },
            workingStartedMs: working,
            providers: providerStack(history: (shell.providerInstanceHistory ?? []).map(\.rawValue), current: shell.runtimeInstanceId),
            environmentLabel: state.dither && state.environments.labels.count < 2
                ? nil : shell.id.environmentId.flatMap { state.environments.labels[$0] },
            environmentMachine: shell.id.environmentId.map(state.environments.machine) ?? "server",
            canSnooze: SidebarModel.canSnooze(t, nowMs: nowMs),
            terminalProcessCount: state.terminalProcesses[shell.id] ?? 0,
            pullRequestBadge: SidebarPullRequestBadge(shell),
            timeAnchorMs: anchor?.epochMs, snoozeWakeMs: wake)
        model.dither = state.dither
        model.oneLine = state.dither && state.redesignOneLineRows
        model.isPendingSync = state.pendingSync.contains(shell.id)
        model.titleTyping = state.titleTypings[shell.id]
        if state.dither, section == .settled {
            // Redesign's Settled shows full rows, a step dimmer than active ones, with when each settled.
            model.variant = .card
            model.recedes = !isActive && !isSelected
            model.timeInMeta = true
            if let settledAt = shell.settledAt, settledAt.isValid {
                let relative = TimestampFormat.formatRelativeTimeLabel(settledAt.raw, nowMs: nowMs)
                // One line has room for the age alone; the Settled header says what it counts from.
                model.timeLabel = model.oneLine ? TimestampFormat.compactSidebarTimeLabel(relative) : "settled " + relative
            } else {
                model.timeLabel = SidebarModel.resolveThreadActivityTimestamp(t)
                    .map { TimestampFormat.compactSidebarTimeLabel(TimestampFormat.formatRelativeTimeLabel($0.raw, nowMs: nowMs)) } ?? ""
            }
        }
        model.isPreparing = t.runtime?.status == .preparing
        let issues = shell.issues?.values ?? []
        model.issueBadge = SidebarIssueBadge(issues, state: SidebarIssueBadge.aggregateState(
            issues.map { state.issueStates[SidebarIssueBadge.stateKey(environmentId: shell.id.environmentId, $0)] }))
        model.branch = shell.branch.flatMap { $0.isEmpty ? nil : $0 }
        model.isWorktree = shell.worktreePath?.contains { !$0.isWhitespace } ?? false
        model.runningSubagents = shell.runningSubagentCount ?? 0
        if !state.dither { model.rowLayout = state.rowLayout }
        model.hostPressureNote = state.hostPressureNotes[shell.id]
        if !state.dither, model.variant == .card {
            let fits = SidebarCardLines.titleGrows(state.rowLayout) && state.cardWidth > 0
                ? SidebarCardLines.titleFitsOneLine(model, layout: state.rowLayout, cardWidth: state.cardWidth) : nil
            let lines = SidebarCardLines.resolve(state.rowLayout, titleFitsOneLine: fits) { model.hasContent($0) }
            model.cardLines = lines
        }
        return model
    }

    /// `snoozeWakeLabel` (packages/client-runtime/src/state/threadSettled.ts:310-319).
    /// Counts clock minutes, so a one-hour snooze reads "1h" rather than "2h" (T3 4928 threadSettled.ts, #36785).
    public static func snoozeWakeLabel(wakeMs: Int64, nowMs: Int64) -> String {
        if SnoozePresets.isIndefinite(wakeMs) { return "∞" }
        if wakeMs <= nowMs { return "now" }
        let minutes = max(1, Int(floorDiv(wakeMs, 60_000) - floorDiv(nowMs, 60_000)))
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 24 * 60 { return "\(Int((Double(minutes) / 60).rounded(.up)))h" }
        return "\(Int((Double(minutes) / (24 * 60)).rounded(.up)))d"
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : -((-a + b - 1) / b) }

    /// The provider glyph for an instance id. T3 resolves the driver from the server's provider list;
    /// the shell only carries instance ids, which default to the driver name.
    // ponytail: guesses the driver from the instance id; read the server config's provider entries when it lands, and draw the account badge (ProviderBadge, Sidebar.tsx:379-401) with them
    static func providerDriver(_ instance: String) -> String {
        // Every row asks for the same handful of ids, and the searches below are the slowest part of a row.
        if let known = drivers.withLock({ $0[instance] }) { return known }
        let driver = guessDriver(instance)
        drivers.withLock { $0[instance] = driver }
        return driver
    }

    private static let drivers = OSAllocatedUnfairLock(initialState: [String: String]())

    private static func guessDriver(_ instance: String) -> String {
        let id = instance.lowercased()
        if id.contains("codex") || id.contains("openai") { return "codex" }
        for driver in ["opencode", "cursor", "grok", "antigravity", "muse"] where id.contains(driver) { return driver }
        return "claudeAgent"
    }

    /// `resolveThreadProviderStack` (client-runtime state/models.ts:360-368) by driver instead of instance: the
    /// history runs oldest to newest and the current instance comes last, so walking it backwards puts the most
    /// recent first. Each driver shows once, at its latest use.
    public static func providerStack(history: [String], current: String) -> [String] {
        var seen = Set<String>()
        return (history + [current]).reversed().map(providerDriver).filter { seen.insert($0).inserted }
    }

    /// The first `limit` drivers and how many the "+N" stands for.
    public static func cappedProviders(_ drivers: [String], limit: Int = 3) -> (shown: [String], overflow: Int) {
        (Array(drivers.prefix(limit)), max(0, drivers.count - limit))
    }

    // MARK: Refresh

    /// The earliest moment after `nowMs` at which any of these rows' labels change, or nil if none can.
    /// Relative times step at the minute, hour and day; Working counts seconds below a minute.
    /// `relative: false` leaves out relative times and snooze countdowns, `working: false` Working durations.
    public static func nextLabelChange(_ rows: [SidebarRowModel], nowMs: Int64, relative: Bool = true, working: Bool = true) -> Int64? {
        var next: Int64?
        func consider(_ t: Int64) { if t > nowMs { next = min(next ?? t, t) } }
        for r in rows {
            if !relative {
                // Working durations only.
            } else if let wake = r.snoozeWakeMs {
                let remaining = wake - nowMs
                if remaining > 0 {
                    let unit: Int64 = remaining <= 3_600_000 ? 60_000 : remaining <= 86_400_000 ? 3_600_000 : 86_400_000
                    consider(nowMs + (remaining - 1) % unit + 1)
                }
            } else if let anchor = r.timeAnchorMs, r.topStatus == nil || r.variant == .slim || r.oneLine {
                consider(nextRelativeStep(anchor: anchor, nowMs: nowMs))
            }
            if working, let start = r.workingStartedMs, r.variant == .card {
                // The timer counts on the host's clock (#36420); the next step converts back to this Mac's.
                let offset = ServerClock.toServerClock(r.id.environmentId, nowMs) - nowMs
                let elapsed = max(0, nowMs + offset - start)
                let unit: Int64 = elapsed < 60_000 ? 1_000 : 60_000
                consider(start + (elapsed / unit + 1) * unit - offset)
            }
        }
        return next
    }

    static func nextRelativeStep(anchor: Int64, nowMs: Int64) -> Int64 {
        let diff = nowMs - anchor
        if diff < 0 { return anchor + 60_000 }
        let unit: Int64 = diff < 3_600_000 ? 60_000 : diff < 86_400_000 ? 3_600_000 : 86_400_000
        return anchor + (diff / unit + 1) * unit
    }
}

extension ThreadShell {
    /// `thread.runtime?.providerInstanceId ?? thread.modelSelection.instanceId` (Sidebar.tsx:1354).
    public var runtimeInstanceId: String { modelSelection.instanceId.rawValue.isEmpty ? providerInstanceId.rawValue : modelSelection.instanceId.rawValue }
}
