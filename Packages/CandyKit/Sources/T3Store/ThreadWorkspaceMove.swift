import Foundation
import T3Protocol

/// Move a thread to another project or to No project (6316 #47234, cb1ea9a213).
public enum ThreadWorkspaceMove {
    /// `threads.moveWorkspace` (6316 contracts rpc.ts:1858-1873), answering `{projectId, cwd}`.
    public static let method = "threads.moveWorkspace"
    /// `threadWorkspaceMoves` in `ExecutionEnvironmentCapabilities` (environment.ts). A 5258 server lacks it.
    public static let capability = "threadWorkspaceMoves"

    /// `ThreadWorkspaceDestination` (rpc.ts:1858-1863). The folder kinds come from the missing workspace warning,
    /// which the thread view owns.
    public enum Destination: Equatable, Sendable {
        case project(ProjectId)
        case scratch
    }

    public static func input(threadId: ThreadId, target: Destination) -> JSONValue {
        let target: JSONValue = switch target {
        case .project(let id): .object(["type": .string("project"), "projectId": .string(id.rawValue)])
        case .scratch: .object(["type": .string("scratch")])
        }
        return .object(["threadId": .string(threadId.rawValue), "target": target])
    }

    /// `canMoveThreadWorkspace` (6316 web/state/threadWorkspace.ts:22-29, 91-99): not a subagent, no move to another
    /// machine under way, a server with the capability and a session that may operate there. The thread menu's
    /// "Move to project…" and a drop on a project folder share it.
    public static func canMove(_ thread: ThreadShell, capabilities: Set<String>, canOperate: Bool) -> Bool {
        thread.lineage.relationshipToParent != .subagent && ThreadHandoff.canStart(thread.handoff)
            && capabilities.contains(capability) && canOperate
    }

    /// The dialog's destination list (ThreadWorkspaceDialog.tsx `projects`): the thread's machine, not archived, not
    /// the No project project, and not the thread's own project unless it runs in its own worktree. `query` matches
    /// the title or the folder, folded for case and accents.
    public static func destinations(_ projects: [ProjectShell], thread: ThreadShell, scratchRoot: String?, query: String) -> [ProjectShell] {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        return projects.filter { project in
            project.archivedAt == nil && !isScratch(project, scratchRoot: scratchRoot)
                && (project.id != thread.projectId || thread.worktreePath != nil)
                && (q.isEmpty || fold(project.title).contains(q) || fold(project.workspaceRoot).contains(q))
        }
    }

    /// `showScratch`: No project is offered while the search is empty and the thread isn't already there.
    public static func offersScratch(currentIsScratch: Bool, query: String) -> Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !currentIsScratch
    }

    public static func isScratch(_ project: ProjectShell, scratchRoot: String?) -> Bool {
        guard let scratchRoot else { return false }
        return SidebarModel.normalizeProjectPath(project.workspaceRoot) == SidebarModel.normalizeProjectPath(scratchRoot)
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
