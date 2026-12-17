import Foundation
import T3Protocol
import Testing
@testable import T3Store

/// Scoped refs, the merged shell and project groups across environments (L-multi-environment.md 3.1-3.3).
struct EnvironmentScopeTests {
    @Test func keysSplitAtTheFirstColon() {
        #expect(EnvironmentScope.key("env-a", "thread:1") == "env-a:thread:1")
        #expect(EnvironmentScope.split("env-a:thread:1")! == ("env-a", "thread:1"))
        #expect(EnvironmentScope.split("plain") == nil)
        #expect(EnvironmentScope.localId(of: "plain") == "plain")
        let id = ThreadId("t1").scoped(to: "env-a")
        #expect(id.rawValue == "env-a:t1")
        #expect(id.environmentId == "env-a")
        #expect(id.localId == ThreadId("t1"))
    }

    @Test func scopingRewritesEveryReference() {
        let child = thread("child") {
            $0.projectId = "p1"
            $0.lineage = ThreadLineage(parentThreadId: "parent", relationshipToParent: nil, rootThreadId: "parent")
            $0.forkedFrom = ForkedFrom(type: "thread", threadId: "parent")
            $0.pendingBackgroundTasks = [PendingBackgroundTask(taskId: "t", kind: .subagent, childThreadId: "grandchild")]
        }
        let scoped = EnvironmentScope.scope(ShellSnapshot(schemaVersion: 1, snapshotSequence: 9, threads: [child],
                                                          archivedThreads: [thread("old")], projects: [project("p1")]),
                                            environmentId: "env-b")
        let t = scoped.threads[0]
        #expect(t.id == "env-b:child")
        #expect(t.projectId == "env-b:p1")
        #expect(t.lineage.parentThreadId == "env-b:parent")
        #expect(t.lineage.rootThreadId == "env-b:parent")
        #expect(t.forkedFrom?.threadId == "env-b:parent")
        #expect(t.backgroundTasks.first?.childThreadId == "env-b:grandchild")
        #expect(scoped.archivedThreads[0].id == "env-b:old")
        #expect(scoped.projects[0].id == "env-b:p1")
        #expect(scoped.snapshotSequence == 9)
        let match = EnvironmentScope.scope(ThreadSearchMatch(threadId: "child", projectId: "p1", source: "message", snippet: "x"), "env-b")
        #expect(match.threadId == "env-b:child" && match.projectId == "env-b:p1")
    }

    @Test func mergeConcatenatesInOrderAndForgetsRemoved() {
        var shells = MergedShell()
        #expect(shells.merged(order: ["a"]) == nil)
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 3, threads: [thread("t")], projects: [project("p")]), environmentId: "a")
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 7, threads: [thread("t")], projects: [project("p")]), environmentId: "b")
        // The same local ids on two servers stay apart.
        let merged = shells.merged(order: ["a", "b"])!
        #expect(merged.threads.map(\.id) == ["a:t", "b:t"])
        #expect(merged.projects.map(\.id) == ["a:p", "b:p"])
        #expect(shells.merged(order: ["b", "a"])!.threads.map(\.id) == ["b:t", "a:t"])
        // A newer shell for one environment replaces only its part.
        shells.set(ShellSnapshot(schemaVersion: 1, snapshotSequence: 8, threads: [thread("u")]), environmentId: "b")
        #expect(shells.merged(order: ["a", "b"])!.threads.map(\.id) == ["a:t", "b:u"])
        shells.remove("b")
        #expect(shells.merged(order: ["a", "b"])!.threads.map(\.id) == ["a:t"])
        shells.remove("a")
        #expect(shells.merged(order: ["a", "b"]) == nil)
    }

    /// A shell update with 1,000 threads rescopes only what changed, and the result equals a full rescope.
    @Test func anUpdateRescopesOnlyChangedThreads() {
        var shells = MergedShell()
        var snapshot = ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: (0..<1_000).map { thread("t\($0)") },
                                     projects: [project("p")])
        shells.set(snapshot, environmentId: "a")
        #expect(shells.lastRescoped == 1_001)
        snapshot.threads[500].title = "renamed"
        shells.set(snapshot, environmentId: "a")
        #expect(shells.lastRescoped == 1)
        #expect(shells.lastChangedThreadIds == [EnvironmentScope.scope(snapshot.threads[500], "a").id])
        #expect(shells.merged(order: ["a"])?.threads == EnvironmentScope.scope(snapshot, environmentId: "a").threads)
        // A new thread first shifts every other one; they are still reused.
        snapshot.threads.insert(thread("new"), at: 0)
        shells.set(snapshot, environmentId: "a")
        #expect(shells.lastRescoped == 1)
        #expect(shells.merged(order: ["a"])?.threads == EnvironmentScope.scope(snapshot, environmentId: "a").threads)
        snapshot.threads.removeLast()
        shells.set(snapshot, environmentId: "a")
        #expect(shells.lastRescoped == 0)
    }

    /// The remembered groups never outlive a change of projects or primary.
    @Test func cachedProjectGroupsFollowEveryChange() {
        let a = [EnvironmentScope.scope(project("p1") { $0.workspaceRoot = "/w/a" }, "local"),
                 EnvironmentScope.scope(project("p2") { $0.workspaceRoot = "/w/b" }, "remote")]
        var b = a
        b[1].workspaceRoot = "/w/a"
        b[1].repositoryIdentity = identity("github.com/x/a")
        b[0].repositoryIdentity = identity("github.com/x/a")
        for (projects, primary) in [(a, "local"), (a, "local"), (b, "local"), (b, "remote"), (a, "remote")] {
            #expect(SidebarModel.buildProjectGroups(projects, preferredEnvironmentId: primary)
                == SidebarModel.computeProjectGroups(projects, grouping: .init(mode: .repository), preferredEnvironmentId: primary))
        }
    }

    @Test func sameRepositoryMergesAcrossEnvironmentsWithThePrimaryAsRepresentative() {
        let remote = EnvironmentScope.scope(project("p1") { $0.title = "repo"; $0.workspaceRoot = "/srv/repo"; $0.repositoryIdentity = identity("github.com/x/repo") }, "remote")
        let local = EnvironmentScope.scope(project("p9") { $0.title = "repo"; $0.workspaceRoot = "/Users/me/repo"; $0.repositoryIdentity = identity("github.com/x/repo") }, "local")
        let groups = SidebarModel.buildProjectGroups([remote, local], preferredEnvironmentId: "local")
        #expect(groups.count == 1)
        #expect(groups[0].representative.id == "local:p9")
        #expect(Set(groups[0].memberProjectIds) == ["remote:p1", "local:p9"])
        // Without a primary member the first one represents the group.
        #expect(SidebarModel.buildProjectGroups([remote, local]).first?.representative.id == "remote:p1")
    }

    /// projectGrouping.test.ts "represents a repository group by its root checkout, even when it was added last" (#37191).
    @Test func repositoryRootCheckoutRepresentsItsGroup() {
        func p(_ id: String, _ root: String, _ env: String, repoRoot: String) -> ProjectShell {
            EnvironmentScope.scope(project(id) { $0.workspaceRoot = root; $0.repositoryIdentity = identity("github.com/x/workspace"); $0.repositoryIdentity?.rootPath = repoRoot }, env)
        }
        let tool = p("old-tool", "/work/workspace/_archive/old-tool", "local", repoRoot: "/work/workspace")
        let app = p("app-a", "/work/workspace/app-a", "local", repoRoot: "/work/workspace")
        let remoteApp = p("remote-app", "/srv/workspace/app-a", "remote", repoRoot: "/srv/workspace")
        let remoteRoot = p("remote-root", "/srv/workspace", "remote", repoRoot: "/srv/workspace")
        let root = p("workspace", "/work/workspace", "local", repoRoot: "/work/workspace")
        func rep(_ projects: [ProjectShell], _ env: String? = "local") -> String? {
            SidebarModel.buildProjectGroups(projects, preferredEnvironmentId: env).first?.representative.id.rawValue
        }
        #expect(rep([tool, app, root]) == "local:workspace")
        #expect(rep([tool, app, remoteApp, remoteRoot, root]) == "local:workspace")
        #expect(rep([tool, app, remoteApp, remoteRoot, root], "remote") == "remote:remote-root")
        #expect(rep([tool, root, remoteApp], "remote") == "remote:remote-app")
        #expect(rep([tool, app]) == "local:old-tool")
    }

    /// projectGrouping.test.ts "labels a group by its repository when clones disagree on its casing" (#35614).
    @Test func repositoryGroupsTakeTheRepositoryName() {
        var id = identity("github.com/pingdotgg/t3code")
        id.name = "t3code"; id.displayName = "T3 Code"; id.rootPath = "/work/NewCo"
        var lowered = id
        lowered.name = "T3CODE"; lowered.displayName = "t3 code"; lowered.rootPath = "/remote/NewCo"
        let sub = EnvironmentScope.scope(project("p1") { $0.title = "design-study"; $0.workspaceRoot = "/work/NewCo/reference/design-study"; $0.repositoryIdentity = id }, "local")
        let root = EnvironmentScope.scope(project("p2") { $0.title = "NewCo"; $0.workspaceRoot = "/work/NewCo"; $0.repositoryIdentity = id }, "local")
        let clone = EnvironmentScope.scope(project("p3") { $0.title = "NewCo"; $0.workspaceRoot = "/remote/NewCo"; $0.repositoryIdentity = lowered }, "remote")
        let groups = SidebarModel.buildProjectGroups([sub, root, clone], grouping: .init(mode: .repository), preferredEnvironmentId: "local")
        #expect(groups.map(\.label) == ["T3 Code"])
        // A subfolder group in repository_path mode keeps its own title.
        var localId = id
        localId.rootPath = "/work/t3code"
        var remoteId = lowered
        remoteId.rootPath = "/remote/t3code"
        let design = EnvironmentScope.scope(project("d1") { $0.title = "Design docs"; $0.workspaceRoot = "/work/t3code/design"; $0.repositoryIdentity = localId }, "local")
        let remoteDesign = EnvironmentScope.scope(project("d2") { $0.title = "design"; $0.workspaceRoot = "/remote/t3code/design"; $0.repositoryIdentity = remoteId }, "remote")
        let top = EnvironmentScope.scope(project("d3") { $0.title = "t3code"; $0.workspaceRoot = "/work/t3code"; $0.repositoryIdentity = localId }, "local")
        let paths = SidebarModel.buildProjectGroups([design, remoteDesign, top], grouping: .init(mode: .repositoryPath), preferredEnvironmentId: "local")
        #expect(paths.map(\.label) == ["Design docs", "t3code"])
    }

    /// projectGrouping.test.ts "labels a renamed group by its rename after a checkout with a folder title joins it" (#44281)
    /// and `resolveProjectDisplayTitle` (#49026), at 6347.
    @Test func aRenameNamesTheGroupAndLaterCheckouts() {
        typealias ProjectGrouping = SidebarModel.ProjectGrouping
        var repo = identity("github.com/pingdotgg/t3code")
        repo.name = "t3code"; repo.displayName = "T3 Code"
        func rooted(_ root: String) -> RepositoryIdentity { var r = repo; r.rootPath = root; return r }
        func checkout(_ id: String, _ root: String, env: String = "local", _ edit: (inout ProjectShell) -> Void = { _ in }) -> ProjectShell {
            EnvironmentScope.scope(project(id) { $0.title = "t3code"; $0.workspaceRoot = root; $0.repositoryIdentity = rooted(root); edit(&$0) }, env)
        }
        let renamed = checkout("renamed", "/work/t3code") { $0.title = "T3"; $0.hasCustomTitle = true }
        let otherRename = checkout("other-rename", "/work/t3code-other") { $0.title = "Other"; $0.hasCustomTitle = true }
        let joined = checkout("joined", "/remote/t3code", env: "remote")
        let renamedSubfolder = checkout("web", "/remote/t3code/apps/web", env: "remote") {
            $0.title = "Web"; $0.hasCustomTitle = true; $0.repositoryIdentity = rooted("/remote/t3code")
        }
        let joinedSubfolder = checkout("web", "/work/t3code/apps/web") { $0.title = "web"; $0.repositoryIdentity = rooted("/work/t3code") }
        let repository = ProjectGrouping(mode: .repository), paths = ProjectGrouping(mode: .repositoryPath)
        func label(_ projects: [ProjectShell], _ grouping: ProjectGrouping = .init(mode: .repository)) -> String? {
            SidebarModel.buildProjectGroups(projects, grouping: grouping).first?.label
        }
        #expect(label([renamed, joined]) == "T3")
        #expect(label([joined, renamedSubfolder]) == "T3 Code")
        // An older server may not send the repository root; like grouping, read that as the root.
        var rootless = renamed
        rootless.repositoryIdentity = repo
        #expect(label([rootless, joined]) == "T3")
        #expect(label([renamedSubfolder, joinedSubfolder], paths) == "Web")

        func title(_ p: ProjectShell, _ projects: [ProjectShell], _ grouping: ProjectGrouping) -> String {
            SidebarModel.resolveProjectDisplayTitle(p, projects: projects, grouping: grouping)
        }
        #expect(title(joined, [renamed, joined], repository) == "T3")
        #expect(title(joinedSubfolder, [renamedSubfolder, joinedSubfolder], paths) == "Web")
        let unrenamed = checkout("unrenamed", "/work/alt-folder") { $0.title = "alt-folder" }
        #expect(title(joined, [unrenamed, joined], repository) == "t3code")
        let identitylessSubfolder = checkout("web-newer", "/work/t3code/apps/web") {
            $0.title = "web"; $0.repositoryIdentity = nil; $0.updatedAt = "2026-07-02T00:00:00.000Z"
        }
        #expect(title(identitylessSubfolder, [renamed, joinedSubfolder, identitylessSubfolder], repository) == "web")
        let identitylessRenamedSubfolder = checkout("web-renamed-newer", "/remote/t3code/apps/web", env: "remote") {
            $0.title = "Web"; $0.hasCustomTitle = true; $0.repositoryIdentity = nil; $0.updatedAt = "2026-07-02T00:00:00.000Z"
        }
        let subfolderRenameGroup = [joined, renamedSubfolder, identitylessRenamedSubfolder]
        #expect(title(joined, subfolderRenameGroup, repository) == "t3code")
        #expect(label(subfolderRenameGroup) == "T3 Code")
        let staleDuplicate = checkout("stale", "/work/t3code") { $0.updatedAt = "2025-12-31T00:00:00.000Z" }
        #expect(title(staleDuplicate, [staleDuplicate, renamed], ProjectGrouping(mode: .separate)) == "t3code")
        #expect(title(joined, [renamed, otherRename, joined], repository) == "t3code")
    }

    @Test func samePathOnTwoEnvironmentsDoesNotCollapse() {
        // No repository identity: the physical key `env:path` decides, so two machines stay two groups.
        let a = EnvironmentScope.scope(project("p") { $0.workspaceRoot = "/w/demo" }, "a")
        let b = EnvironmentScope.scope(project("p") { $0.workspaceRoot = "/w/demo/" }, "b")
        let groups = SidebarModel.buildProjectGroups([a, b])
        #expect(groups.map(\.key) == ["a:/w/demo", "b:/w/demo"])
        // Within one environment the same path still collapses to the freshest project.
        let a2 = EnvironmentScope.scope(project("q") { $0.workspaceRoot = "/w/demo"; $0.updatedAt = "2030-01-01T00:00:00.000Z" }, "a")
        let one = SidebarModel.buildProjectGroups([a, a2])
        #expect(one.count == 1 && one[0].representative.id == "a:q" && one[0].memberProjectIds == ["a:p", "a:q"])
    }

    @Test func threadsFromAllEnvironmentsSortByTimeOnly() {
        // threadSort.ts: environment is not a sort key.
        let older = EnvironmentScope.scope(thread("x") { $0.updatedAt = "2026-01-01T00:00:00.000Z"; $0.latestUserMessageAt = nil }, "a")
        let newer = EnvironmentScope.scope(thread("y") { $0.updatedAt = "2026-02-01T00:00:00.000Z"; $0.latestUserMessageAt = nil }, "b")
        #expect(SidebarModel.getThreadSortTimestamp(newer, .updatedAt) > SidebarModel.getThreadSortTimestamp(older, .updatedAt))
    }
}
