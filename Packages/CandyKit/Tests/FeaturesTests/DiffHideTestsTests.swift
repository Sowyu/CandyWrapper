import AppKit
import Testing
import DesignSystem
@testable import Features

/// #26730 and #29083: the test classifier, the file tree order, and the PR Code tab hiding tests.
@MainActor
struct DiffHideTestsTests {
    @Test func classifiesLikeT3() {
        // Cases from 4928 packages/shared/src/changedFileKind.test.ts.
        #expect(ChangedFileKind(path: "src/a.test.ts") == .tests)
        #expect(ChangedFileKind(path: "src/Button.stories.tsx") == .tests)
        #expect(ChangedFileKind(path: "Tests/FooTests.swift") == .tests)
        #expect(ChangedFileKind(path: "src/Latest.java") == .code)
        #expect(ChangedFileKind(path: "src/__snapshots__/a.snap") == .mocks)
        #expect(ChangedFileKind(path: "bun.lock") == .generated)
        #expect(ChangedFileKind(path: "README.md") == .docs)
        #expect(ChangedFileKind(path: "requirements.txt") == .code)
        #expect(ChangedFileKind.isTest("fixtures/a.json"))
        #expect(!ChangedFileKind.isTest("src/app.ts"))
    }

    /// `formatCompactDiffCount` rounds an exact half step up (#49915).
    @Test func compactDiffCounts() {
        let cases: [(Int, String)] = [(999, "999"), (1_000, "1k"), (1_150, "1.2k"), (1_250, "1.3k"), (9_950, "10k"),
                                      (21_400, "21k"), (999_499, "999k"), (999_500, "1m"), (1_250_000, "1.3m")]
        for (value, text) in cases { #expect(DiffStatView.compact(value) == text, "\(value)") }
        // Thread details totals stay exact below 100,000 (6360, #58156).
        let totals: [(Int, String)] = [(999, "999"), (99_999, 99_999.formatted()), (100_000, "100k"), (123_456, "123k"), (2_345_678, "2.3m")]
        for (value, text) in totals { #expect(DiffStatView.total(value) == text, "\(value)") }
    }

    /// 6347 packages/shared/src/changedFileKind.test.ts, plus the cases from the commits that built it.
    @Test(arguments: [
        ("App.xcworkspace/xcshareddata/swiftpm/Package.resolved", ChangedFileKind.generated), ("go.work.sum", .generated),
        ("MODULE.bazel.lock", .generated), ("pixi.lock", .generated), ("pdm.lock", .generated), (".terraform.lock.hcl", .generated),
        ("gen/user_pb.d.ts", .generated), ("proto/user_pb2_grpc.pyi", .generated), ("lib/models/user.freezed.dart", .generated),
        ("Sources/Proto/user.pb.swift", .generated), ("Sources/Proto/user.grpc.swift", .generated), ("lib/src/user.pbgrpc.dart", .generated),
        ("api/user.pb.gw.go", .generated), ("api/v1/zz_generated.deepcopy.go", .generated), ("Forms/MainForm.Designer.cs", .generated),
        ("Models/User.g.cs", .generated), ("obj/MainWindow.g.i.cs", .generated), ("Program.cs", .code),
        ("Sources/App/GrpcClient.swift", .code), ("src/types.pyi", .code), ("src/contest.py", .code), ("polls/Tests.py", .tests),
        ("polls/contests.py", .code), ("test/fixtures/pr.json", .mocks), ("src/MockTransport.ts", .mocks), ("src/Mockup.ts", .code),
        ("pnpm-lock.yaml", .generated), ("convex/_generated/api.d.ts", .generated), ("src/agent.eval.ts", .tests),
        ("__mocks__/Button.stories.tsx", .mocks), ("README.md", .docs), ("APP.MIN.JS", .generated),
        ("cypress/e2e/login.cy.ts", .tests), ("src/login.cy.tsx", .tests), ("src/types.test-d.ts", .tests),
        ("crates/core/src/parser_tests.rs", .tests), ("src\\test\\a.ts", .code), ("requirements/dev.txt", .code),
        ("dev-requirements.txt", .code), ("test-requirements.txt", .code), ("docs/notes.txt", .docs),
    ])
    func classifiesLike6347(_ path: String, _ kind: ChangedFileKind) {
        #expect(ChangedFileKind(path: path) == kind)
    }

    @Test func treeOrderKeepsDirectoriesTogether() {
        let paths = ["src/b.ts", "README.md", "src/a/x.ts", "src/c.ts"]
        #expect(orderDiffPathsLikeTree(paths).map { paths[$0] } == ["src/b.ts", "src/a/x.ts", "src/c.ts", "README.md"])
    }

    @Test func codeTabHidesTests() {
        let saved = DiffHideTestFiles.value
        defer { DiffHideTestFiles.value = saved }
        DiffHideTestFiles.value = true
        let patch = ["app.ts", "app.test.ts"].map { "diff --git a/\($0) b/\($0)\n--- a/\($0)\n+++ b/\($0)\n@@ -1 +1 @@\n-a\n+b\n" }.joined()
        let view = PullRequestCodeView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        view.set(patches: [patch], loading: false, error: nil, nextCursor: nil, moreLoading: false, moreError: nil, commit: nil, commits: [])
        view.layout()
        let list = view.subviews.compactMap { $0 as? ScrollAreaView }.compactMap { $0.scrollView.documentView as? DiffListView }.first
        #expect(list?.diff.files.map(\.path) == ["app.ts"])
        let link = view.subviews.compactMap { $0 as? LinkLabel }.first { !$0.isHidden && $0.text.contains("hidden") }
        #expect(link?.text == "1 test file hidden")
        link?.onClick?()
        #expect(list?.diff.files.count == 2)
        #expect(!DiffHideTestFiles.value)
    }

    /// #42573 (PullRequestCodeTab.tsx:1462-1505, 1768-1777 at 5258): the link shows from the 42rem toolbar
    /// width only, and a diff of only hidden tests says so with "Show test files".
    @Test func narrowCodeToolbarAndOnlyHiddenTests() {
        let saved = DiffHideTestFiles.value
        defer { DiffHideTestFiles.value = saved }
        DiffHideTestFiles.value = true
        func patch(_ files: [String]) -> String {
            files.map { "diff --git a/\($0) b/\($0)\n--- a/\($0)\n+++ b/\($0)\n@@ -1 +1 @@\n-a\n+b\n" }.joined()
        }
        let narrow = PullRequestCodeView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        narrow.set(patches: [patch(["app.ts", "app.test.ts"])], loading: false, error: nil, nextCursor: nil, moreLoading: false, moreError: nil, commit: nil, commits: [])
        narrow.layout()
        #expect(!narrow.subviews.contains { ($0 as? LinkLabel)?.isHidden == false && ($0 as? LinkLabel)?.text.contains("hidden") == true })
        let only = PullRequestCodeView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        only.set(patches: [patch(["app.test.ts"])], loading: false, error: nil, nextCursor: nil, moreLoading: false, moreError: nil, commit: nil, commits: [])
        only.layout()
        #expect(only.subviews.contains { ($0 as? LabelView)?.isHidden == false && ($0 as? LabelView)?.text == "1 test file hidden" })
        let show = only.subviews.compactMap { $0 as? DiffInlineButton }.first { !$0.isHidden }
        show?.action?()
        #expect(!DiffHideTestFiles.value)
    }

    /// 5258 DiffPanel.tsx:1679-1690 (e3f7eb5085 #42851): a diff of only hidden test files says so.
    @Test func panelExplainsOnlyHiddenTests() {
        let saved = DiffHideTestFiles.value
        defer { DiffHideTestFiles.value = saved }
        DiffHideTestFiles.value = true
        let panel = DiffPanelView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        panel.showPatch("diff --git a/math.test.ts b/math.test.ts\n--- a/math.test.ts\n+++ b/math.test.ts\n@@ -1 +1 @@\n-a\n+b\n")
        #expect(!panel.hiddenTestsLabel.isHidden && panel.hiddenTestsLabel.text == "1 test file hidden")
        #expect(!panel.showTestsButton.isHidden)
        panel.showTestsButton.action?()
        #expect(!DiffHideTestFiles.value && panel.hiddenTestsLabel.isHidden)
    }
}
