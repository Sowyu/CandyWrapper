import Foundation
import T3Protocol

/// "New thread in group" (6316 sidebar/SidebarThreadGroup.tsx:471-503): where the group can start a thread,
/// and the group the draft's first send joins.
public enum ThreadGroupNewThread {
    public struct Destination: Equatable, Sendable {
        public var projectId: ProjectId
        public var projectLabel: String
        /// The machine's name, when the destinations sit on more than one machine.
        public var environmentLabel: String?
    }

    /// `threadGroupDestinations` (Sidebar.logic.ts:1521-1550): each project that holds a member, in member
    /// order, once. `projectLabel` returns nil where a thread can't start.
    public static func destinations(members: [ThreadShell], projectLabel: (ProjectId) -> String?,
                                    environmentLabel: (String) -> String?) -> [Destination] {
        var seen = Set<ProjectId>()
        var out: [Destination] = []
        for t in members where seen.insert(t.projectId).inserted {
            if let label = projectLabel(t.projectId) { out.append(Destination(projectId: t.projectId, projectLabel: label)) }
        }
        let machines = Set(out.map { $0.projectId.environmentId ?? "" })
        guard machines.count > 1 else { return out }
        return out.map { var d = $0; d.environmentLabel = environmentLabel(d.projectId.environmentId ?? ""); return d }
    }

    /// `draftSendGroup` (lib/draftThreadGroup.ts:9-18): the group under its current name, preferring a copy
    /// with an icon. Nil when the machine has Thread groups off.
    public static func sendGroup(_ group: ThreadGroup?, groupsEnabled: Bool, threads: [ThreadShell]) -> ThreadGroup? {
        guard let group, groupsEnabled else { return nil }
        let copies = threads.compactMap { $0.group?.id == group.id ? $0.group : nil }
        return copies.first { $0.icon != nil } ?? copies.first ?? group
    }
}
