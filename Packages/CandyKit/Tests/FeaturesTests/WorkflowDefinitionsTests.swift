import AppKit
import Testing
import T3Protocol
import T3Store
@testable import Features

/// The definitions editor (6316 WorkflowDefinitionEditor.tsx and its logic.test.ts).
@Suite struct WorkflowDefinitionsTests {
    static func files(_ source: String, problems: String = "[]", single: Bool = false) -> WorkflowDefinitionFiles {
        let escaped = source.replacingOccurrences(of: "\n", with: "\\n")
        return WorkflowsPageLogicTests.decode("""
        {"directory":"/home/w","single":\(single),"files":[{"name":"release.ts","source":"\(escaped)","workflows":["release@2","nightly@1"],"problems":\(problems)}],
         "problems":[],"revision":1,"problem":null}
        """)
    }

    /// logic.test.ts: a change on disk follows a clean editor, warns over a draft, and a save's own echo is ignored.
    @Test func diskChanges() {
        #expect(WorkflowDefinitions.diskChange(source: "b", baseline: "a", dirty: false, saving: nil) == .follow)
        #expect(WorkflowDefinitions.diskChange(source: "b", baseline: "a", dirty: true, saving: nil) == .stale)
        #expect(WorkflowDefinitions.diskChange(source: "a", baseline: "a", dirty: true, saving: nil) == .settle)
        #expect(WorkflowDefinitions.diskChange(source: "a", baseline: "a", dirty: false, saving: nil) == .ignore)
        #expect(WorkflowDefinitions.diskChange(source: "s", baseline: "a", dirty: true, saving: "s") == .ignore)
        #expect(WorkflowDefinitions.diskChange(source: "x", baseline: "a", dirty: true, saving: "s") == .stale)
        let first = WorkflowDefinitions.Stale(source: "x", id: 1), later = WorkflowDefinitions.Stale(source: "x", id: 2)
        #expect(WorkflowDefinitions.staleAfterSave(first, overwrote: first) == nil)
        #expect(WorkflowDefinitions.staleAfterSave(later, overwrote: first) == later)
    }

    @Test func namesAndLines() {
        #expect(WorkflowDefinitions.fileName("  release ") == "release.ts")
        #expect(WorkflowDefinitions.fileName("ship.mjs") == "ship.mjs")
        #expect(WorkflowDefinitions.fileName("   ") == nil)
        #expect(WorkflowDefinitions.workflowsLine(Self.files("x").files[0]) == "release, nightly")
        #expect(WorkflowDefinitions.status(offline: false, saving: false, dirty: true, savedOnce: false, problems: 0, onDisk: 0, failed: false) == "Unsaved changes")
        #expect(WorkflowDefinitions.status(offline: false, saving: false, dirty: false, savedOnce: true, problems: 0, onDisk: 0, failed: false) == "Saved and running")
    }

    /// An edit makes a draft; a change on disk under it warns instead of replacing it; leaving with it asks.
    @MainActor @Test func aDraftSurvivesAChangeOnDisk() {
        let page = WorkflowsPageView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        page.content = .runs(WorkflowsPageLogicTests.snapshot)
        page.onOpenDefinitions = {}
        page.go(.definitions(file: nil))
        page.definitionsView.files = Self.files("one")
        page.go(.definitions(file: "release.ts"))
        page.layoutSubtreeIfNeeded()
        let editor = try! #require(page.definitionsView.editor)
        #expect(editor.code.text == "one")
        editor.code.textView.insertText("!", replacementRange: NSRange(location: 3, length: 0))
        #expect(page.definitionsView.hasDraft)
        page.definitionsView.files = Self.files("two")
        // The draft stays; the person is told the file moved.
        #expect(editor.code.text == "one!")
        #expect(page.definitionsView.hasDraft)
        // Without a window the confirm can't show, so leaving goes through: the page only guards where it can ask.
        var saved: (String, String)?
        page.definitionsView.onSave = { name, source, done in saved = (name, source); done(.success(.init(changed: true, problems: []))) }
        editor.saveNow()
        #expect(saved?.0 == "release.ts" && saved?.1 == "one!")
        #expect(!page.definitionsView.hasDraft)
    }

    /// A file the folder does not have yet starts as T3's template and is a draft from the start.
    @MainActor @Test func aNewFileIsADraft() {
        let view = WorkflowDefinitionsView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.files = Self.files("one")
        view.show(file: "ship.ts")
        #expect(view.editor?.code.text == WorkflowDefinitions.newFile)
        #expect(view.hasDraft)
    }

    /// WorkflowRunsAbout.tsx and server.ts:2012-2032: every environment's runs in order, a child under its parent,
    /// a question on its run; nothing shows and nothing takes room while no run is about the item.
    @MainActor @Test func runsAboutAnItem() {
        typealias L = WorkflowsPageLogicTests
        let a: WorkflowRunsAbout = L.decode(#"{"runs":[\#(L.run("p")),\#(L.run("c", parent: "p"))],"questions":[\#(L.question("p"))]}"#)
        let b: WorkflowRunsAbout = L.decode(#"{"runs":[\#(L.run("q", status: "completed", ended: true))],"questions":[]}"#)
        let rows = WorkflowRunsAboutView.rows([("one", a), ("two", b)])
        #expect(rows.map(\.environmentId) == ["one", "one", "two"])
        #expect(rows.map(\.node.run.runId) == ["p", "c", "q"])
        #expect(rows[0].node.questions.count == 1)
        let view = WorkflowRunsAboutView()
        #expect(view.height(forWidth: 400) == 0)
        view.rows = rows
        // `mt-3`, the heading, `space-y-1`, three 24pt rows with 2pt between.
        let expected: CGFloat = 12 + 16 + 4 + 72 + 4
        #expect(view.height(forWidth: 400) == expected)
        var opened: (String, String)?
        view.onOpen = { opened = ($0, $1) }
        view.layoutSubtreeIfNeeded()
        (view.subviews.last as? WorkflowRunAboutRowView)?.accessibilityPerformPress()
        #expect(opened?.0 == "two" && opened?.1 == "q")
    }

    /// WorkflowReferences.tsx:27-46: a mark in its state's ink, muted while the state is unknown.
    @MainActor @Test func referenceMarks() {
        let pr = WorkflowRunSubject(kind: "pullRequest", key: "1", address: .object(["projectId": .string("p"), "repository": .string("o/r"), "number": .number(7)]), title: "Fix", url: nil)
        let issue = WorkflowRunSubject(kind: "issue", key: "2", address: .object(["projectId": .string("p"), "tracker": .string("github"), "scope": .string("o/r"), "key": .string("12")]), title: "Bug", url: nil)
        let page = WorkflowRunSubject(kind: "page", key: "3", address: .object([:]), title: "", url: "https://example.com/x")
        #expect(WorkflowReferenceChipView.glyph(pr, state: "merged").icon == .gitMerge)
        #expect(WorkflowReferenceChipView.glyph(issue, state: "closed").icon == .circleCheck)
        #expect(WorkflowReferenceChipView.glyph(issue, state: nil).icon == .circleDot)
        #expect(WorkflowReferenceChipView.glyph(page, state: nil).icon == .link)
        #expect(WorkflowInboxLogic.label(pr) == "#7")
        #expect(WorkflowInboxLogic.label(issue) == "#12")
        #expect(WorkflowInboxLogic.label(page) == "example.com")
    }
}
