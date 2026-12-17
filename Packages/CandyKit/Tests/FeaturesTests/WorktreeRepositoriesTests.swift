import Foundation
import Testing
import T3Protocol
@testable import Features

/// `WorktreeRepositoriesControl` and client-runtime threadRepositories.ts at 6360, with the cases of T3's
/// threadRepositories.test.ts "worktree repository selection".
@MainActor
struct WorktreeRepositoriesTests {
    typealias W = WorktreeRepositories

    static let folders = [
        WorkspaceFolder(name: "web", path: "/work/wrapper/web", state: "git"),
        WorkspaceFolder(name: "api", path: "/work/wrapper/services/api", state: "git"),
        WorkspaceFolder(name: "notes", path: "/work/wrapper/notes", state: "plain"),
        WorkspaceFolder(name: "scratch", path: "/work/wrapper/scratch", state: "git", hasCommits: false),
        WorkspaceFolder(name: "shared", path: "/work/shared", state: "git"),
    ]
    static let choices = W.choices(folders: folders, projectRoot: "/work/wrapper")

    @Test func offersTrackedGitFoldersWithTheirPlace() {
        #expect(Self.choices == [
            .init(repositoryPath: "/work/wrapper/web", name: "web", relativePath: "web"),
            .init(repositoryPath: "/work/wrapper/services/api", name: "api", relativePath: "services/api"),
            .init(repositoryPath: "/work/shared", name: "shared"),
        ])
    }

    @Test func selections() {
        let all = ["/work/wrapper/web", "/work/wrapper/services/api", "/work/shared"]
        let cases: [(chosen: [String]?, selected: [String], label: String, strategy: [String]?)] = [
            (nil, all, "All repositories", nil),
            (["/work/shared", "/work/untracked", "/work/wrapper/web"], ["/work/wrapper/web", "/work/shared"], "2 repositories",
             ["/work/wrapper/web", "/work/shared"]),
            ([], [], "No repositories", []),
            (["/work/shared"], ["/work/shared"], "1 repository", ["/work/shared"]),
        ]
        for c in cases {
            let s = W.selection(choices: Self.choices, chosen: c.chosen)
            #expect(s.selected == c.selected && s.label == c.label && s.strategyRepositories == c.strategy && !s.needsChoice)
        }
        // While the folders load, the choice passes through and the label stays generic.
        #expect(W.selection(choices: nil, chosen: ["/a"]) == .init(selected: ["/a"], label: "Repositories", needsChoice: false, strategyRepositories: ["/a"]))
    }

    @Test func aboveTheDefaultMaximumTheUserChooses() {
        let many = (0..<9).map { W.Choice(repositoryPath: "/r/\($0)", name: "r\($0)") }
        let s = W.selection(choices: many, chosen: nil)
        #expect(s.selected.isEmpty && s.needsChoice && s.label == "Choose repositories" && s.strategyRepositories == nil)
    }

    /// #52027: a filter typed without accents finds the repository; the path counts too.
    @Test func filterFoldsAccentsAndCase() {
        let cafe = W.Choice(repositoryPath: "/w/Café", name: "Café", relativePath: "apps/Café")
        let cases: [(String, Bool)] = [("cafe", true), ("CAF", true), ("apps/", true), (" café ", true), ("tea", false), ("", true)]
        for (filter, hit) in cases { #expect(W.matches(cafe, filter: filter) == hit, "\(filter)") }
    }

    @Test func toggleKeepsTheChoicesOrder() {
        #expect(W.toggled("/work/wrapper/web", on: true, selected: ["/work/shared"], choices: Self.choices) == ["/work/wrapper/web", "/work/shared"])
        #expect(W.toggled("/work/shared", on: false, selected: ["/work/wrapper/web", "/work/shared"], choices: Self.choices) == ["/work/wrapper/web"])
    }

    /// The launch keeps today's payload until the user chooses, and only a new worktree takes repositories.
    @Test func launchPayload() {
        let worktree: JSONValue = .object(["type": .string("worktree"), "baseRef": .string("main")])
        #expect(W.applying(nil, to: worktree) == worktree)
        #expect(W.applying(["/a"], to: worktree) == .object(["type": .string("worktree"), "baseRef": .string("main"),
                                                             "repositories": .array([.object(["path": .string("/a")])])]))
        let root: JSONValue = .object(["type": .string("root")])
        #expect(W.applying(["/a"], to: root) == root)
        #expect(W.plainProjectBaseRef("") == "HEAD" && W.plainProjectBaseRef("develop") == "develop")
    }

    @Test func plainFolderTrackingRepositoriesOffersWorktrees() {
        #expect(BranchToolbarLogic.offersWorkspaceModes(isScratchProject: false, isGitRepo: false, tracksGitRepositories: true))
        #expect(!BranchToolbarLogic.offersWorkspaceModes(isScratchProject: true, isGitRepo: true, tracksGitRepositories: true))
        #expect(!BranchToolbarLogic.offersWorkspaceModes(isScratchProject: false, isGitRepo: false, tracksGitRepositories: false))
    }

    @Test func storeRemembersPerProject() {
        let defaults = UserDefaults(suiteName: "WorktreeRepositoriesTests")!
        defaults.removePersistentDomain(forName: "WorktreeRepositoriesTests")
        let store = WorktreeRepositoryChoiceStore(defaults: defaults)
        let project = ProjectId("env:p1")
        #expect(store.remembered(project) == nil && store.baseBranch(project) == "")
        store.remember(["/a"], for: project)
        store.setBaseBranch("main", for: project)
        let reread = WorktreeRepositoryChoiceStore(defaults: defaults)
        #expect(reread.remembered(project) == ["/a"] && reread.baseBranch(project) == "main" && reread.remembered(ProjectId("env:p2")) == nil)
    }

    /// A draft moved to another project drops its picked repositories (composerDraftStore.ts:1892).
    @Test func movedDraftDropsItsRepositories() {
        var draft = DraftSession(draftId: "d", threadId: "env:t", projectId: "env:p1", createdAt: Date())
        draft.worktreeRepositories = ["/a"]
        #expect(DraftProjectMove.move(draft, to: ProjectId("env:p2"), key: "k", in: [:], keep: { _ in false }).moved.worktreeRepositories == nil)
        #expect(DraftProjectMove.move(draft, to: ProjectId("env:p1"), key: "k", in: [:], keep: { _ in false }).moved.worktreeRepositories == ["/a"])
    }
}
