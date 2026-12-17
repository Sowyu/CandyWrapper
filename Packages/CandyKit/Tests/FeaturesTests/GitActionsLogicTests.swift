import Foundation
import Testing
import T3Protocol
@testable import Features

/// GitActionsControl.logic.ts and BranchToolbar.logic.ts ports, checked against the cases in T3's
/// GitActionsControl.logic.test.ts and BranchToolbar.logic.test.ts.
struct GitActionsLogicTests {
    typealias L = GitActionsLogic

    static func status(ref: String? = "feature/x", changes: Bool = false, upstream: Bool = true, ahead: Int = 0, behind: Int = 0,
                       aheadOfDefault: Int? = nil, pr: String? = nil, isDefault: Bool = false, remote: Bool = true,
                       provider: String? = nil) -> VcsStatus {
        VcsStatus(sourceControlProvider: provider.map { SourceControlProviderInfo(kind: $0) }, hasPrimaryRemote: remote,
                  isDefaultRef: isDefault, refName: ref, hasWorkingTreeChanges: changes,
                  workingTree: VcsStatus.WorkingTree(files: changes ? [.init(path: "a.swift", insertions: 2, deletions: 1)] : []),
                  hasUpstream: upstream, aheadCount: ahead, behindCount: behind, aheadOfDefaultCount: aheadOfDefault,
                  pr: pr.map { VcsStatus.ChangeRequest(number: 1, title: "t", url: "u", baseRef: "main", headRef: "x", state: $0) })
    }

    @Test func createdPullRequestSuccessIsConciseAndOlderResultsKeepTheirCopy() throws {
        var fields: [String: JSONValue] = [
            "action": .string("create_pr"), "branch": .object(["status": .string("unchanged")]),
            "toast": .object(["title": .string("Server title"), "description": .string("Repeated PR title"),
                              "cta": .object(["kind": .string("none")])])
        ]
        let old = try JSONValue.object(fields).decode(as: GitRunStackedActionResult.self)
        #expect(L.inlineSuccess(old).title == "Server title")
        #expect(L.inlineSuccess(old).description == "Repeated PR title")
        fields["pr"] = .object(["status": .string("created")])
        let created = try JSONValue.object(fields).decode(as: GitRunStackedActionResult.self)
        #expect(L.inlineSuccess(created).title == "Created PR")
        #expect(L.inlineSuccess(created).description == nil)
        #expect(L.inlineSuccess(created, terminology: .of(SourceControlProviderInfo(kind: "gitlab"))).title == "Created MR")
        fields["pr"] = .object(["status": .string("existing")])
        let existing = try JSONValue.object(fields).decode(as: GitRunStackedActionResult.self)
        #expect(L.inlineSuccess(existing).title == "Server title")
        #expect(L.inlineSuccess(existing).description == "Repeated PR title")
    }

    @Test func quickActions() {
        func q(_ s: VcsStatus?, busy: Bool = false, isDefault: Bool = false, remote: Bool = true) -> (String, L.QuickAction.Kind, GitStackedAction?, Bool) {
            let a = L.quickAction(s, busy: busy, isDefaultRef: isDefault, hasPrimaryRemote: remote)
            return (a.label, a.kind, a.action, a.disabled)
        }
        #expect(q(nil) == ("Commit", .showHint, nil, true))
        #expect(q(Self.status(), busy: true) == ("Commit", .showHint, nil, true))
        #expect(q(Self.status(ref: nil)).0 == "Commit")
        #expect(q(Self.status(changes: true)) == ("Commit, push & PR", .runAction, .commitPushPr, false))
        #expect(q(Self.status(changes: true, provider: "gitlab")).0 == "Commit, push & MR")
        #expect(q(Self.status(changes: true), isDefault: true) == ("Commit & push", .runAction, .commitPush, false))
        #expect(q(Self.status(changes: true, pr: "open")) == ("Commit & push", .runAction, .commitPush, false))
        #expect(q(Self.status(changes: true, upstream: false), remote: false) == ("Commit", .runAction, .commit, false))
        // #24117: changes on a branch behind upstream commit without pushing.
        #expect(q(Self.status(changes: true, behind: 1)) == ("Commit", .runAction, .commit, false))
        #expect(q(Self.status(upstream: false), remote: false) == ("Publish repository", .openPublish, nil, false))
        #expect(q(Self.status(upstream: false)) == ("Push", .showHint, nil, true))
        #expect(q(Self.status(upstream: false, ahead: 1)) == ("Push & create PR", .runAction, .createPr, false))
        // 5258 pushes without committing on a clean default branch (GitActionsControl.logic.ts, a5d86e6382 #41844).
        #expect(q(Self.status(upstream: false, ahead: 1), isDefault: true) == ("Push", .runAction, .push, false))
        #expect(q(Self.status(ahead: 1), isDefault: true) == ("Push", .runAction, .push, false))
        #expect(q(Self.status(ahead: 1, behind: 1)) == ("Sync ref", .showHint, nil, true))
        #expect(q(Self.status(behind: 2)) == ("Pull", .runPull, nil, false))
        #expect(q(Self.status(ahead: 1, pr: "open")) == ("Push", .runAction, .push, false))
        #expect(q(Self.status(pr: "open")) == ("Commit", .showHint, nil, true))
        #expect(q(Self.status(aheadOfDefault: 2)) == ("Create PR", .runAction, .createPr, false))
        #expect(q(Self.status(aheadOfDefault: 2), isDefault: true) == ("Commit", .showHint, nil, true))
        #expect(L.quickAction(Self.status(), busy: false).hint == "Branch is up to date. No action needed.")
    }

    @Test func menuItemsAndReasons() {
        let clean = Self.status(ahead: 1)
        let items = L.menuItems(clean, busy: false)
        #expect(items.map(\.label) == ["Commit", "Push", "Create PR"])
        #expect(items.map(\.disabled) == [true, false, false])
        #expect(L.disabledReason(items[0], status: clean, busy: false, hasPrimaryRemote: true) == "Worktree is clean. Make changes before committing.")
        #expect(L.disabledReason(items[1], status: clean, busy: false, hasPrimaryRemote: true) == nil)
        // No primary remote: commit only. An open PR drops the PR entry.
        #expect(L.menuItems(clean, busy: false, hasPrimaryRemote: false).map(\.id) == [.commit])
        #expect(L.menuItems(Self.status(ahead: 1, pr: "open"), busy: false).map(\.id) == [.commit, .push])
        // Behind: push and PR are off with their reasons.
        let behind = Self.status(ahead: 1, behind: 1)
        let b = L.menuItems(behind, busy: false)
        #expect(b[1].disabled && b[2].disabled)
        #expect(L.disabledReason(b[1], status: behind, busy: false, hasPrimaryRemote: true) == "Branch is behind upstream. Pull/rebase before pushing.")
        #expect(L.disabledReason(b[2], status: behind, busy: false, hasPrimaryRemote: true) == "Branch is behind upstream. Pull/rebase before creating a pull request.")
        // Changes block push and PR creation.
        let dirty = Self.status(changes: true, ahead: 1)
        let d = L.menuItems(dirty, busy: false)
        #expect(!d[0].disabled && !d[1].disabled && d[2].disabled)
        #expect(L.disabledReason(d[2], status: dirty, busy: false, hasPrimaryRemote: true) == "Create pull request is currently unavailable.")
        // #36786: a dirty branch with nothing to push says so.
        let dirtyFeature = Self.status(changes: true)
        #expect(L.disabledReason(L.menuItems(dirtyFeature, busy: false)[1], status: dirtyFeature, busy: false, hasPrimaryRemote: true) == "No local commits to push.")
        #expect(L.disabledReason(L.menuItems(clean, busy: true)[1], status: clean, busy: true, hasPrimaryRemote: true) == "Git action in progress.")
        // Footnotes.
        #expect(L.menuNotes(Self.status(ref: nil)).first?.hasPrefix("Detached HEAD") == true)
        #expect(L.menuNotes(Self.status(behind: 1)) == ["Behind upstream. Pull/rebase first."])
        #expect(L.menuNotes(Self.status(ahead: 1, behind: 1)).isEmpty)
    }

    @Test func defaultBranchDialog() {
        #expect(L.requiresDefaultBranchConfirmation(.push, isDefaultRef: true))
        #expect(!L.requiresDefaultBranchConfirmation(.commit, isDefaultRef: true))
        #expect(!L.requiresDefaultBranchConfirmation(.push, isDefaultRef: false))
        let copy = L.defaultBranchDialogCopy(action: .commitPush, branchName: "main", includesCommit: true)
        #expect(copy.title == "Commit & push to default ref?")
        #expect(copy.continueLabel == "Commit & push to main")
        #expect(copy.description.hasPrefix("This action will commit and push changes on \"main\"."))
        #expect(L.defaultBranchDialogCopy(action: .createPr, branchName: "main", includesCommit: false).title == "Push & create PR from default ref?")
        #expect(L.includesCommit(.commitPush, status: Self.status(changes: true), featureBranch: false))
        #expect(!L.includesCommit(.commitPush, status: Self.status(), featureBranch: false))
        #expect(L.includesCommit(.commitPush, status: Self.status(), featureBranch: true))
        #expect(L.featureBranchUnavailableReason(branchName: "main", hasWorkingTreeChanges: true) == nil)
        // #29845: Push and Create PR don't commit, so they can't name a feature branch.
        #expect(L.featureBranchUnavailableReason(branchName: "main", hasWorkingTreeChanges: true, action: .push)?.hasPrefix("This action doesn't commit") == true)
        #expect(L.featureBranchUnavailableReason(branchName: "main", hasWorkingTreeChanges: true, action: .commitPush) == nil)
        #expect(L.featureBranchUnavailableReason(branchName: "main", hasWorkingTreeChanges: false)?.hasSuffix("continue on main.") == true)
    }

    @Test func progressAndCopy() {
        #expect(L.progressStatus(isPull: true, currentLabel: nil) == "Pulling latest changes...")
        #expect(L.progressStatus(isPull: false, currentLabel: "Running source control action") == "Starting source control action...")
        #expect(L.progressStatus(isPull: false, currentLabel: " Committing... ") == "Committing...")
        #expect(L.elapsed(59.9) == "59s")
        #expect(L.elapsed(125) == "2m 5s")
        #expect(L.pullSuccess(VcsPullResultFixture.make("pulled", "main", "origin/main")) == ("Pulled", "Updated main from origin/main"))
        #expect(L.pullSuccess(VcsPullResultFixture.make("skipped_up_to_date", "main", nil)).title == "Already up to date")
    }

    @Test func commitSelection() {
        var s = L.CommitSelection(files: [.init(path: "a", insertions: 1, deletions: 2), .init(path: "b", insertions: 3, deletions: 0)])
        #expect(s.allSelected && s.filePaths == nil)
        s.toggle("b")
        #expect(s.filePaths == ["a"] && s.totals.insertions == 1 && s.totals.deletions == 2)
        s.toggleAll() // partial: all back in
        #expect(s.allSelected)
        s.toggleAll() // all in: all out
        #expect(s.noneSelected && s.filePaths == [])
    }

    @Test func publishReadiness() {
        let ready = SourceControlProviderDiscovery(kind: "github", label: "GitHub", status: "available", installHint: "", authStatus: "authenticated", account: "me")
        let missing = SourceControlProviderDiscovery(kind: "gitlab", label: "GitLab", status: "missing", installHint: "Install glab", authStatus: "unknown")
        let signedOut = SourceControlProviderDiscovery(kind: "forgejo", label: "Forgejo", status: "available", installHint: "", authStatus: "unauthenticated")
        let all = [ready, missing, signedOut]
        #expect(L.publishReadiness("github", discovered: all).ready)
        #expect(L.publishReadiness("gitlab", discovered: all).hint == "Install glab")
        #expect(L.publishReadiness("forgejo", discovered: all).hint == "Forgejo is not authenticated. Open Settings -> Source Control for setup guidance.")
        #expect(L.publishReadiness("bitbucket", discovered: all).hint == "Provider status unavailable. Open Settings -> Source Control and rescan.")
        #expect(L.sortedPublishProviders(all).first?.kind == "github")
        #expect(L.sortedPublishProviders([]).map(\.label) == ["Azure DevOps", "Bitbucket", "Forgejo / Gitea", "GitHub", "GitLab"])
        #expect(L.isPublishPathValid("me/repo") && L.isPublishPathValid("group/sub/project"))
        #expect(!L.isPublishPathValid("me/") && !L.isPublishPathValid("/repo") && !L.isPublishPathValid("repo"))
    }
}

enum VcsPullResultFixture {
    static func make(_ status: String, _ ref: String, _ upstream: String?) -> VcsPullResult {
        var o: [String: JSONValue] = ["status": .string(status), "refName": .string(ref)]
        o["upstreamRef"] = upstream.map(JSONValue.string) ?? .null
        return try! JSONValue.object(o).decode(as: VcsPullResult.self)
    }
}

struct BranchToolbarLogicTests {
    typealias B = BranchToolbarLogic

    /// A branch switch started on thread A that finishes after the user opened thread B (or a draft) still
    /// writes to A, and a draft's result goes to that draft by id even after another one opened.
    @Test func branchResultStaysWithItsOrigin() {
        #expect(B.resultTarget(startedThreadId: "thread-a", startedDraftId: nil) == .thread("thread-a"))
        #expect(B.resultTarget(startedThreadId: nil, startedDraftId: "draft-a") == .draft("draft-a"))
        #expect(B.resultTarget(startedThreadId: nil, startedDraftId: nil) == .none)
    }

    @Test func labels() {
        #expect(B.workspaceLabel(mode: .local, worktreePath: nil, modeLocked: false) == "Current checkout")
        #expect(B.workspaceLabel(mode: .local, worktreePath: "/wt", modeLocked: false) == "Current worktree")
        #expect(B.workspaceLabel(mode: .worktree, worktreePath: nil, modeLocked: false) == "New worktree")
        #expect(B.workspaceLabel(mode: .worktree, worktreePath: "/wt", modeLocked: true) == "wt") // #28459 names the folder
        #expect(B.workspaceLabel(mode: .local, worktreePath: nil, modeLocked: true) == "Local checkout")
        #expect(B.workspaceLabel(mode: .local, worktreePath: nil, modeLocked: false, forceNewWorktree: true) == "New worktree")
        #expect(B.triggerLabel(worktreePath: nil, mode: .worktree, branch: "main", branchIsRemote: false, startFromOrigin: true) == "From main (remote)")
        #expect(B.triggerLabel(worktreePath: nil, mode: .worktree, branch: "origin/x", branchIsRemote: true, startFromOrigin: true) == "From origin/x")
        #expect(B.triggerLabel(worktreePath: nil, mode: .local, branch: "main", branchIsRemote: nil, startFromOrigin: true) == "main")
        #expect(B.triggerLabel(worktreePath: nil, mode: .local, branch: nil, branchIsRemote: nil, startFromOrigin: false) == "Select ref")
        #expect(B.toolbarValue(mode: .worktree, worktreePath: nil, threadBranch: "base", currentGitBranch: "main") == "base")
        #expect(B.toolbarValue(mode: .local, worktreePath: nil, threadBranch: "base", currentGitBranch: "main") == "main")
        // #47434: a detached HEAD shows no branch; an unknown status falls back to the thread's.
        #expect(B.toolbarValue(mode: .local, worktreePath: nil, threadBranch: "base", currentGitBranch: .some(nil)) == nil)
        #expect(B.toolbarValue(mode: .local, worktreePath: nil, threadBranch: "base", currentGitBranch: nil) == "base")
        #expect(B.toolbarValue(mode: .worktree, worktreePath: nil, threadBranch: nil, currentGitBranch: .some(nil)) == nil)
        // #46205: only ASCII whitespace is trimmed from branch names and queries.
        #expect(B.trimAsciiWhitespace("\u{3000}feature\u{00A0} \t") == "\u{3000}feature\u{00A0}")
        #expect(B.sanitizeNewRefName(" new\u{00A0}name ") == "new\u{00A0}name")
        #expect(B.trimAsciiWhitespace(" \n ").isEmpty)
        #expect(B.pickerItems(refs: [], query: "x\u{3000}", canCreate: true) == [B.createRefPrefix + "x\u{3000}"])
    }

    @Test func previousWorktree() {
        let d = { (s: Double) in Date(timeIntervalSince1970: s) }
        let threads = [
            B.ThreadWorkspace(branch: "a", worktreePath: "/wt/a", updatedAt: d(10)),
            B.ThreadWorkspace(branch: "b", worktreePath: "/wt/b", updatedAt: d(30), archived: true),
            B.ThreadWorkspace(branch: "c", worktreePath: "/wt/c", updatedAt: d(20)),
            B.ThreadWorkspace(branch: "root", worktreePath: nil, updatedAt: d(40)),
        ]
        #expect(B.previousWorktree(threads, currentWorktreePath: nil) == .init(branch: "c", worktreePath: "/wt/c"))
        #expect(B.previousWorktree(threads, currentWorktreePath: "/wt/c") == .init(branch: "a", worktreePath: "/wt/a"))
        #expect(B.previousWorktreeLabel(.init(branch: "c", worktreePath: "/wt/c")) == "Previous worktree (c)")
    }

    @Test func refsAndFiltering() {
        #expect(B.sanitizeNewRefName("  new  branch\tname ") == "new-branch-name")
        #expect(B.localBranchName(fromRemote: "origin/feature/x") == "feature/x")
        #expect(B.localBranchName(fromRemote: "main") == "main")
        #expect(B.localBranchName(fromRemote: "team/origin/feature", remoteName: "team/origin") == "feature")
        #expect(B.isTemporaryWorktreeBranch("t3/734bbabe") && B.isTemporaryWorktreeBranch("t3code-0123abcd"))
        #expect(!B.isTemporaryWorktreeBranch("t3/feature") && !B.isTemporaryWorktreeBranch("main"))
        let refs = [VcsRef(name: "main", current: true, isDefault: true), VcsRef(name: "new-branch"), VcsRef(name: "feature/x")]
        // "new branch" still finds new-branch through its sanitized name, and offers no create row for it.
        #expect(B.pickerItems(refs: refs, query: "new branch", canCreate: true) == ["new-branch"])
        #expect(B.pickerItems(refs: refs, query: "fea", canCreate: true) == ["feature/x", B.createRefPrefix + "fea"])
        #expect(B.pickerItems(refs: refs, query: "fea", canCreate: false) == ["feature/x"])
        #expect(B.pickerItems(refs: refs, query: "", canCreate: true) == ["main", "new-branch", "feature/x"])
        #expect(B.refBadge(VcsRef(name: "x", worktreePath: "/wt"), projectCwd: "/repo") == "worktree")
        #expect(B.refBadge(VcsRef(name: "x", isDefault: true, worktreePath: "/repo"), projectCwd: "/repo") == "default")
        #expect(B.refBadge(VcsRef(name: "origin/x", isRemote: true), projectCwd: "/repo") == "remote")
        #expect(B.statusText(loading: false, loadingMore: false, hasNextPage: true, shown: 100, total: 240) == "Showing 100 of 240 refs")
    }

    @Test func selectionTargets() {
        let reuse = B.selectionTarget(projectCwd: "/repo", worktreePath: nil, ref: VcsRef(name: "x", worktreePath: "/wt/x"))
        #expect(reuse == .init(checkoutCwd: "/wt/x", nextWorktreePath: "/wt/x", reuseExistingWorktree: true))
        let root = B.selectionTarget(projectCwd: "/repo", worktreePath: nil, ref: VcsRef(name: "main", worktreePath: "/repo"))
        #expect(root.nextWorktreePath == nil && root.reuseExistingWorktree)
        let back = B.selectionTarget(projectCwd: "/repo", worktreePath: "/wt/y", ref: VcsRef(name: "main", isDefault: true))
        #expect(back == .init(checkoutCwd: "/repo", nextWorktreePath: nil, reuseExistingWorktree: false))
        #expect(B.envModeAfterBranchChange(nextWorktreePath: "/wt", currentWorktreePath: nil, mode: .local) == .worktree)
        #expect(B.envModeAfterBranchChange(nextWorktreePath: nil, currentWorktreePath: nil, mode: .worktree) == .worktree)
        #expect(B.envModeAfterBranchChange(nextWorktreePath: nil, currentWorktreePath: "/wt", mode: .worktree) == .local)
    }

    /// The `launchThread` workspace strategies (client-runtime commands.ts:646-669).
    @Test func workspaceStrategies() {
        #expect(B.workspaceStrategy(mode: .local, branch: nil, worktreePath: nil, startFromOrigin: false) == .object(["type": .string("root")]))
        #expect(B.workspaceStrategy(mode: .local, branch: "dev", worktreePath: nil, startFromOrigin: false)
                == .object(["type": .string("root"), "branch": .string("dev")]))
        #expect(B.workspaceStrategy(mode: .worktree, branch: "main", worktreePath: nil, startFromOrigin: true)
                == .object(["type": .string("worktree"), "baseRef": .string("main"), "startFromOrigin": .bool(true)]))
        #expect(B.workspaceStrategy(mode: .worktree, branch: "t3/1", worktreePath: "/wt", startFromOrigin: false)
                == .object(["type": .string("existing_worktree"), "worktreePath": .string("/wt"), "branch": .string("t3/1")]))
        // While Git status loads, a server with `worktreeLaunchWithoutBaseRef` picks the base itself (6347 #54929).
        #expect(B.workspaceStrategy(mode: .worktree, branch: nil, worktreePath: nil, startFromOrigin: true, withoutBaseRef: true)
                == .object(["type": .string("worktree"), "startFromOrigin": .bool(true)]))
        #expect(B.workspaceStrategy(mode: .worktree, branch: nil, worktreePath: nil, startFromOrigin: false)
                == .object(["type": .string("root")]))
        // A known base still goes along.
        #expect(B.workspaceStrategy(mode: .worktree, branch: "main", worktreePath: nil, startFromOrigin: false, withoutBaseRef: true)
                == .object(["type": .string("worktree"), "baseRef": .string("main")]))
    }
}

/// Nightly 4928 Changes row totals (GitActionsControl.logic.ts:657-699).
struct ChangesTotals4928Tests {
    @Test func zeroBranchTotalsFallBackToTheWorkingTree() {
        var s = GitActionsLogicTests.status(changes: true)
        s.workingTree.insertions = 2
        s.branchChanges = VcsStatus.BranchChanges(baseRef: "main", insertions: 0, deletions: 0)
        #expect(GitActionsLogic.changesTotals(s)?.insertions == 2)
        #expect(GitActionsLogic.changesBaseLabel(s) == "Uncommitted")
        s.branchChanges = VcsStatus.BranchChanges(baseRef: "main", insertions: 5, deletions: 1)
        #expect(GitActionsLogic.changesTotals(s)?.insertions == 5)
        #expect(GitActionsLogic.changesBaseLabel(s) == "vs main")
        #expect(GitActionsLogic.changesBaseLabel(nil) == nil)
    }

    /// #44916, #43865: a checkout that lands after its draft moved project, mode or worktree is dropped;
    /// a branch or prompt change in between is not a move.
    @Test func lateCheckoutSkipsAMovedDraft() {
        var d = DraftSession(draftId: "d", threadId: "e:t", projectId: "e:p1", createdAt: Date(timeIntervalSince1970: 0), envMode: .local)
        let started = BranchToolbarLogic.DraftWorkspace(d)
        d.branch = "feature"
        #expect(BranchToolbarLogic.DraftWorkspace(d) == started)
        var moved = d
        moved.projectId = "e:p2"
        #expect(BranchToolbarLogic.DraftWorkspace(moved) != started)
        var worktree = d
        worktree.envMode = .worktree
        #expect(BranchToolbarLogic.DraftWorkspace(worktree) != started)
    }
}
