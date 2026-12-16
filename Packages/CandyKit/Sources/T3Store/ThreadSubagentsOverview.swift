import Foundation
import T3Protocol

/// The Subagents side panel's tree (`deriveThreadSubagentsOverview`, client-runtime state/threadSubagents.ts:604-1266 at
/// 6316, #49751): one row per child, each child's own subagents nested under it, live subtrees first, then the newest.
///
/// // ponytail: no earlier-history paging, rolled-back filter or hidden-thread filter (threadSubagents.ts:479-560); every
/// record of the projection shows, which T3 also does with `includeEarlier` and no limit
public struct ThreadSubagentsOverview: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        /// `thread:<id>`, `remote:<environment>:<thread>` or `agent:<record>`.
        public let key: String
        public var id: String { key }
        public let depth: Int
        /// The subagent record behind a direct row; nested rows come from shells and have none.
        public let recordId: String?
        public let childThreadId: ThreadId?
        public let title: String
        /// A turn item status: `pending`, `running`, `waiting`, `idle`, `completed`, `failed`, `cancelled`, `interrupted`.
        public let status: String
        public let active: Bool
        public let subtreeActive: Bool
        public let childCount: Int
        public let driver: String
        public let providerInstanceId: String
        public let model: String?
        public let branch: String?
        /// One line of progress, result or prompt, plain.
        public let preview: String?
        public let remote: RemoteTaskChild?
        public let workflow: SubagentWorkflowGroup?
        /// What it waits on the user for, while it runs.
        public let request: PendingSubagentRequest?
        public let canStop: Bool
        public let startedAt: T3Timestamp?
        public let completedAt: T3Timestamp?
        public let updatedAt: T3Timestamp?
        let sortTimeMs: Int64
    }

    public var rows: [Row] = []
    /// Every row's status, for the footer.
    public var statuses: [String] { rows.map(\.status) }
    public var totalCount: Int { rows.count }
    public var liveCount: Int { rows.filter(\.active).count }
    public init() {}

    /// The Subagents tab's dot (`subagentsTabStatus`, 6316 ChatView.tsx:2441-2447): an approval wins over a question,
    /// which wins over a running subagent.
    public var tabState: SideChats.TabState? {
        let requests = rows.compactMap(\.request)
        if requests.contains(.approval) { return .needsApproval }
        if !requests.isEmpty { return .needsInput }
        return rows.contains(where: \.active) ? .running : nil
    }

    /// The row for a child thread, a subagent tab's header data (`selectLatestSubagentsByChildThread`).
    public func row(child: ThreadId) -> Row? { rows.first { $0.childThreadId == child } }

    /// `normalizeSubagentStatus` (threadSubagents.ts:252-263).
    public static func normalize(_ status: String?) -> String {
        switch status {
        case "preparing", "starting", "queued": "pending"
        case "in_progress": "running"
        case "blocked": "waiting"
        case "error": "failed"
        case "rolled_back": "interrupted"
        case let s? where ["pending", "running", "waiting", "idle", "completed", "failed", "cancelled", "interrupted"].contains(s): s
        default: "idle"
        }
    }

    /// `shellSubagentStatus` (:265-271).
    static func shellStatus(_ shell: ThreadShell) -> String {
        normalize(shell.activityRunStatus?.rawValue ?? (shell.status == .queued ? "pending" : shell.status.rawValue))
    }

    /// `summarizeSubagentStatuses` (subagentDisplay.ts:48-72): "2 working · 1 done".
    public static func summarize(_ statuses: [String]) -> String {
        var counts: [(String, Int)] = [("working", 0), ("done", 0), ("failed", 0), ("stopped", 0), ("idle", 0)]
        for status in statuses {
            let i = switch status {
            case "pending", "running", "waiting": 0
            case "completed": 1
            case "failed": 2
            case "idle": 4
            default: 3
            }
            counts[i].1 += 1
        }
        return counts.filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }.joined(separator: " · ")
    }

    /// The footer: the status summary and the total.
    public var footer: String {
        let total = totalCount == 1 ? "1 subagent" : "\(totalCount) subagents"
        let summary = Self.summarize(statuses)
        return summary.isEmpty ? total : "\(summary) · \(total)"
    }

    /// `subagents` is the projection's records in creation order, `shells` the environment's shells with local ids.
    public static func make(currentThreadId: ThreadId, subagents: [JSONValue], shells: [ThreadShell]) -> ThreadSubagentsOverview {
        var shellsById: [ThreadId: ThreadShell] = [:]
        var childShells: [ThreadId: [ThreadShell]] = [:]
        for shell in shells where shellsById[shell.id] == nil {
            shellsById[shell.id] = shell
            guard shell.lineage.relationshipToParent == .subagent, shell.lineage.sideChat != true,
                  let parent = shell.lineage.parentThreadId, parent != shell.id else { continue }
            childShells[parent, default: []].append(shell)
        }
        let requests = PendingSubagentRequests.byThread(shells)
            .merging(shells.compactMap { s in PendingSubagentRequests.request(s).map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })

        // One record per child thread or remote child: a live one outranks a settled one, else the newest wins.
        var order: [String] = []
        var latest: [String: (ProjectedSubagent, JSONValue)] = [:]
        for json in subagents {
            guard let record = ProjectedSubagent(json) else { continue }
            let key = record.childThreadId.map { "thread:" + $0.rawValue }
                ?? record.remoteChild.map { "remote:\($0.environmentId):\($0.threadId)" } ?? "agent:" + record.id
            if let old = latest[key] {
                if ThreadRelationships.isWorkActive(old.0.status) && !ThreadRelationships.isWorkActive(record.status) { continue }
            } else {
                order.append(key)
            }
            latest[key] = (record, json)
        }

        struct Node { var row: Row; var children: [Node] }
        func ms(_ t: T3Timestamp?) -> Int64 { t?.epochMs ?? 0 }
        func sorted(_ nodes: [Node]) -> [Node] {
            nodes.sorted { a, b in
                if a.row.subtreeActive != b.row.subtreeActive { return a.row.subtreeActive }
                if a.row.sortTimeMs != b.row.sortTimeMs { return a.row.sortTimeMs > b.row.sortTimeMs }
                return a.row.key < b.row.key
            }
        }
        // A child thread's own subagents, from the shells, as deep as they go.
        func nested(_ parent: ThreadId, depth: Int, seen: Set<ThreadId>) -> [Node] {
            sorted((childShells[parent] ?? []).filter { !seen.contains($0.id) }.map { shell in
                let children = nested(shell.id, depth: depth + 1, seen: seen.union([shell.id]))
                let status = shellStatus(shell)
                let active = ThreadRelationships.isWorkActive(status)
                let started = shell.activityRunStartedAt.value ?? shell.latestRunStartedAt
                let completed = active ? nil : shell.latestRunCompletedAt.value
                let row = Row(
                    key: "thread:" + shell.id.rawValue, depth: depth, recordId: nil, childThreadId: shell.id,
                    title: ThreadRelationships.subagentDisplayTitle(shell.title), status: status, active: active,
                    subtreeActive: active || children.contains { $0.row.subtreeActive }, childCount: children.count,
                    // A default instance's id is its driver; the view resolves others through the provider list.
                    driver: shell.providerInstanceId.rawValue,
                    providerInstanceId: shell.providerInstanceId.rawValue, model: shell.modelSelection.model, branch: shell.branch,
                    preview: nil, remote: nil, workflow: nil, request: active ? requests[shell.id] : nil, canStop: false,
                    startedAt: started, completedAt: completed, updatedAt: shell.updatedAt,
                    sortTimeMs: max(ms(started), ms(shell.updatedAt)))
                return Node(row: row, children: children)
            })
        }

        var nodes: [Node] = []
        for key in order {
            guard let (record, json) = latest[key] else { continue }
            let shell = record.childThreadId.flatMap { shellsById[$0] }
            let agent = record.following(shell)
            let children = record.childThreadId.map { nested($0, depth: 1, seen: [currentThreadId, $0]) } ?? []
            let active = ThreadRelationships.isWorkActive(agent.status)
            let settled = !active
            let raw = (settled ? agent.result ?? record.result ?? agent.progress : agent.progress ?? agent.result)
                ?? json["prompt"]?.stringValue
            let row = Row(
                key: key, depth: 0, recordId: record.id, childThreadId: record.childThreadId,
                title: ThreadRelationships.subagentDisplayTitle(json["workflow"]?["name"]?.stringValue ?? shell?.title ?? record.title),
                status: normalize(agent.status), active: active, subtreeActive: active || children.contains { $0.row.subtreeActive },
                childCount: children.count, driver: record.driver, providerInstanceId: record.providerInstanceId,
                model: record.ranModel ?? record.model, branch: shell?.branch, preview: raw.flatMap(Self.preview),
                remote: record.remoteChild, workflow: SubagentWorkflowGroup(coordinator: json),
                request: active ? record.childThreadId.flatMap { requests[$0] } : nil, canStop: SubagentStrip.canStop(agent),
                startedAt: agent.startedAt, completedAt: agent.completedAt,
                updatedAt: json["updatedAt"]?.stringValue.map { T3Timestamp($0) } ?? agent.completedAt ?? agent.startedAt,
                sortTimeMs: max(ms(agent.startedAt), ms(json["updatedAt"]?.stringValue.map { T3Timestamp($0) })))
            nodes.append(Node(row: row, children: children))
        }
        var overview = ThreadSubagentsOverview()
        func visit(_ node: Node) {
            overview.rows.append(node.row)
            node.children.forEach(visit)
        }
        sorted(nodes).forEach(visit)
        return overview
    }

    /// `subagentCardDetail` as one line: links keep their text, marks and runs of space go.
    static func preview(_ text: String) -> String? {
        let plain = text.replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"(?m)^[ \t]*[-*#>][ \t]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, plain.range(of: #"^Child task ended with status\b"#, options: [.regularExpression, .caseInsensitive]) == nil
        else { return nil }
        return plain.count > 200 ? String(plain.prefix(200)) + "…" : plain
    }

    /// The keys of the subagents that run now, for opening the panel by itself (`deriveProactiveSubagentsKey`,
    /// threadSubagentsPanel.logic.ts:131-195 at 6316): a child's records share one key.
    public var activeKeys: Set<String> { Set(rows.filter { $0.depth == 0 && $0.subtreeActive }.map(\.key)) }
}
