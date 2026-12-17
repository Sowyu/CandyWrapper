import AppKit
import Foundation
import Testing
@testable import Features

/// The files panel's ported logic: preview modes, CSV parsing, picker matches, breadcrumbs, the
/// tree and the save coordinator.
struct FilesLogicTests {
    @Test func previewKinds() {
        #expect(LargeTextFileView.gutterWidth(rows: 99_999) == 56 && LargeTextFileView.gutterWidth(rows: 1_000_000) == 72)
        #expect(FilePreviewKind.of("a/b.PNG") == .image)
        #expect(FilePreviewKind.of("x.mp3") == .audio)
        #expect(FilePreviewKind.of("x.mov") == .video)
        #expect(FilePreviewKind.of("doc.pdf") == .pdf)
        #expect(FilePreviewKind.of("index.htm") == .html)
        #expect(FilePreviewKind.of("README.md") == .markdown)
        #expect(FilePreviewKind.of("data.tsv") == .table(delimiter: "\t"))
        #expect(FilePreviewKind.of("main.swift") == .text)
        #expect(FilePreviewKind.of("Book.EPUB") == .epub)
        #expect(["a.docx", "a.xlsx", "a.pptx", "a.odt", "a.ods", "a.odp"].allSatisfy { FilePreviewKind.of($0) == .office && FilePreviewKind.of($0).isAsset })
        #expect(FilePreviewKind.of("a.doc") == .text)
    }

    /// delimitedPreview.test.ts at 6347, "detects semicolon-separated CSV".
    @Test func semicolonCSV() {
        let cases: [(String, Character, [[String]])] = [
            ("Mass, kg;Count\n5;2", ",", [["Mass, kg", "Count"], ["5", "2"]]),
            ("a;b\r\n1;2,5", ",", [["a", "b"], ["1", "2,5"]]),
            ("name,notes\nAlice,\"a;b;c\"", ",", [["name", "notes"], ["Alice", "a;b;c"]]),
            ("\"a, b\";notes\nAlice;\"say \"\"hi\"\"\nagain\"", ",", [["a, b", "notes"], ["Alice", "say \"hi\"\nagain"]]),
            ("Item;Price, EUR;Notes\nBolt;12,50;\"Blue; large\"\nNut;9,90;\"Red\nMedium\"", ",",
             [["Item", "Price, EUR", "Notes"], ["Bolt", "12,50", "Blue; large"], ["Nut", "9,90", "Red\nMedium"]]),
            ("1,5;2,5;\"Blue\"", ",", [["1,5", "2,5", "Blue"]]),
            ("a,b;c", ",", [["a", "b;c"]]),
            ("id,notes;more;extra\n1,plain\n2,ordinary", ",", [["id", "notes;more;extra"], ["1", "plain"], ["2", "ordinary"]]),
            ("id,notes;more;extra\n1,plain;other;last\n2,ordinary;next;end", ",",
             [["id", "notes;more;extra"], ["1", "plain;other;last"], ["2", "ordinary;next;end"]]),
            ("12\",name\n24\",a;b;c", ",", [["12\"", "name"], ["24\"", "a;b;c"]]),
            ("a;b\tvalue", "\t", [["a;b", "value"]]),
            ("\u{FEFF}\r\n\r\nItem;Price\r\nBolt;3,5\r\n", ",", [["Item", "Price"], ["Bolt", "3,5"]]),
            ("\n\nA\tB\n\n1\t2\n", "\t", [["A", "B"], [""], ["1", "2"]]),
        ]
        for (text, delimiter, rows) in cases {
            #expect(DelimitedTable.parse(text, delimiter: delimiter).rows == rows, "\(text.debugDescription)")
        }
    }

    @Test func delimitedParsing() {
        let r = DelimitedTable.parse("\u{FEFF}a,\"b,c\",\"say \"\"hi\"\"\"\r\n1,\"two\nlines\",3\n", delimiter: ",")
        #expect(r.rows == [["a", "b,c", "say \"hi\""], ["1", "two\nlines", "3"]])
        #expect(!r.truncated)
        let wide = (0..<35).map(String.init).joined(separator: ",")
        #expect(DelimitedTable.parse(wide, delimiter: ",").rows[0].count == 30)
        #expect(DelimitedTable.parse(wide, delimiter: ",").truncated)
        let tall = (0..<150).map(String.init).joined(separator: "\n")
        let t = DelimitedTable.parse(tall, delimiter: ",")
        #expect(t.rows.count == 100 && t.truncated)
        #expect(DelimitedTable.parse("\"open", delimiter: ",").truncated)
    }

    @Test func pickerMatchesKeepServerOrder() {
        let entries = [ProjectEntry(path: "src", isDirectory: true), ProjectEntry(path: "src/answer.ts", isDirectory: false),
                       ProjectEntry(path: "README.md", isDirectory: false)]
        let m = FilePicker.matches(entries, query: "  ./ans ts ")
        #expect(m.map(\.path) == ["src/answer.ts", "README.md"])
        #expect(m[0].nameMatches == [0, 1, 2, 7, 8])
        #expect(m[0].pathMatches == [4, 5, 6, 11, 12])
        // No subsequence: shown without highlights.
        #expect(m[1].nameMatches.isEmpty)
        #expect(FilePicker.matches(entries, query: "", limit: 1).count == 1)
    }

    /// #47797: `Add to chat` shows only when the owner offers it and stays disabled until the file is added.
    @MainActor @Test func attachmentAddToChatWaitsForTheFile() async {
        let surface = FileSurfaceView(frame: NSRect(x: 0, y: 0, width: 460, height: 120))
        surface.attachment = .init(name: "a.ts", sizeBytes: 1, inline: true, onSave: {})
        #expect(surface.attachButton.isHidden)
        var open = false, added = 0
        surface.attachment = .init(name: "a.ts", sizeBytes: 1, inline: true, onSave: {}, onAttach: {
            while !open { await Task.yield() }
            added += 1
        })
        #expect(!surface.attachButton.isHidden && surface.attachButton.isEnabled)
        surface.attachButton.action?()
        #expect(!surface.attachButton.isEnabled)
        surface.attachButton.action?()
        open = true
        while !surface.attachButton.isEnabled { await Task.yield() }
        #expect(added == 1)
    }

    /// #43018: one click opens a chain of single folders, which the tree shows as one row.
    @Test func clickOpensAChainOfSingleFolders() {
        var m = FileTreeModel()
        m.setChildren([ProjectEntry(path: "a", isDirectory: true), ProjectEntry(path: "b.txt", isDirectory: false)], of: "")
        #expect(m.toggle("a") == "a")
        #expect(m.setChildren([ProjectEntry(path: "a/b", isDirectory: true)], of: "a") == "a/b")
        #expect(m.setChildren([ProjectEntry(path: "a/b/c.ts", isDirectory: false), ProjectEntry(path: "a/b/d.ts", isDirectory: false)], of: "a/b") == nil)
        #expect(m.rows.map(\.label) == ["a / b", "c.ts", "d.ts", "b.txt"])
        #expect(m.rows.first?.isExpanded == true)
        // A refresh of a folder nobody clicked opens nothing.
        var r = FileTreeModel()
        #expect(r.setChildren([ProjectEntry(path: "x/y", isDirectory: true)], of: "x") == nil)
        #expect(!r.expanded.contains("x/y"))
    }

    @Test func breadcrumbs() {
        let c = FileBreadcrumbs.crumbs(projectName: "demo", path: "src/lib/a.ts")
        #expect(c.map(\.label) == ["demo", "src", "lib", "a.ts"])
        #expect(c.map(\.path) == ["", "src", "src/lib", "src/lib/a.ts"])
        #expect(FileBreadcrumbs.crumbs(projectName: "demo", path: "/etc/hosts").map(\.path) == ["/", "/etc", "/etc/hosts"])
        let kids = FileBreadcrumbs.children([ProjectEntry(path: "f10", isDirectory: false), ProjectEntry(path: "f9", isDirectory: false),
                                             ProjectEntry(path: "z", isDirectory: true), ProjectEntry(path: "z/q", isDirectory: false)], of: "")
        #expect(kids.map(\.path) == ["z", "f9", "f10"])
        #expect(FileBreadcrumbs.parent("a/b") == "a" && FileBreadcrumbs.parent("a") == "" && FileBreadcrumbs.parent("") == nil)
    }

    @Test func lineClamp() {
        #expect(clampFileLine("a\r\nb\rc\n", 99) == 4)
        #expect(clampFileLine("", 0) == 1)
    }

    @Test func treeRowsFlattenSortAndSearch() {
        var t = FileTreeModel()
        t.setChildren([ProjectEntry(path: "b.txt", isDirectory: false), ProjectEntry(path: "src", isDirectory: true),
                       ProjectEntry(path: "a10", isDirectory: false), ProjectEntry(path: "a9", isDirectory: false)], of: "")
        #expect(t.rows.map(\.label) == ["src", "a9", "a10", "b.txt"])
        #expect(t.toggle("src") == "src")
        // `src` holds only `lib`: one row, acting on the deeper folder, which the same click opens (#43018).
        #expect(t.setChildren([ProjectEntry(path: "src/lib", isDirectory: true)], of: "src") == "src/lib")
        #expect(t.rows.first == FileTreeModel.Row(path: "src/lib", label: "src / lib", depth: 0, isDirectory: true,
                                                   isExpanded: true, ignored: false, isLoading: false, isSearchMatch: false))
        t.setChildren([ProjectEntry(path: "src/lib/x.ts", isDirectory: false)], of: "src/lib")
        #expect(t.rows[1].path == "src/lib/x.ts" && t.rows[1].depth == 1)
        #expect(t.allExpanded)
        _ = t.setAllExpanded(false)
        #expect(t.rows.count == 4)
        t.setSearch("y", entries: [ProjectEntry(path: "deep/y.ts", isDirectory: false)])
        #expect(t.rows.map(\.path) == ["deep", "deep/y.ts"])
        #expect(t.rows[1].isSearchMatch)
        t.setSearch("", entries: nil)
        #expect(t.reveal("src/lib/x.ts").isEmpty)
        #expect(t.expanded.contains("src/lib"))
    }

    /// Expand all skips ignored folders, collapse all closes them too (FileBrowserPanel.tsx:134-137).
    @Test func expandAllSkipsIgnoredFolders() {
        var t = FileTreeModel()
        t.setChildren([ProjectEntry(path: "src", isDirectory: true), ProjectEntry(path: "node_modules", isDirectory: true, ignored: true)], of: "")
        #expect(t.setAllExpanded(true) == ["src"])
        #expect(t.allExpanded && !t.expanded.contains("node_modules"))
        _ = t.toggle("node_modules")
        _ = t.setAllExpanded(false)
        #expect(t.expanded.isEmpty)
        t.setSearch("zz", entries: [])
        #expect(t.hasNoSearchMatches)
        t.setSearch("zz", entries: [ProjectEntry(path: "src/zz.ts", isDirectory: false)])
        #expect(!t.hasNoSearchMatches)
    }

    /// Waits for a write the coordinator will make. The 10 ms debounce runs on the real clock, so
    /// the cap is long enough for a busy machine.
    @MainActor static func waitUntil(_ condition: () -> Bool) async throws {
        try #require(await eventually { condition() })
    }

    @MainActor @Test func saveCoordinatorNewestWins() async throws {
        var writes: [String] = []
        var pending: [Bool] = []
        var gate: CheckedContinuation<Void, Never>?
        let c = FileSaveCoordinator(debounce: 0.01, persist: { text in
            writes.append(text)
            if writes.count == 1 { await withCheckedContinuation { gate = $0 } }
            return true
        }, onPendingChange: { pending.append($0) })
        c.change("a")
        try await Self.waitUntil { gate != nil }
        #expect(writes == ["a"])
        // An edit while the first write is in flight: the first confirm must not clear pending.
        c.change("ab")
        gate?.resume()
        try await Self.waitUntil { pending.last == false }
        #expect(writes == ["a", "ab"])
        #expect(pending.first == true && pending.last == false)
        #expect(pending.filter { !$0 }.count == 1)
        #expect(!c.hasUnsaved)
    }

    /// Closing and reopening the editor flushes through the same writer, so an edit made while the old
    /// write is in flight is saved after it and stays the file's final contents (codebase audit finding 3).
    @MainActor @Test func saveCoordinatorFlushKeepsNewestLast() async throws {
        var writes: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        let c = FileSaveCoordinator(debounce: 0.01, persist: { text in
            writes.append(text)
            if writes.count == 1 { await withCheckedContinuation { gate = $0 } }
            return true
        }, onPendingChange: { _ in })
        c.change("edit-1")
        try await Self.waitUntil { gate != nil }
        c.change("edit-2")
        c.flush()
        c.change("edit-3-newest")
        c.flush()
        gate?.resume()
        try await Self.waitUntil { !c.hasUnsaved }
        #expect(writes.first == "edit-1")
        #expect(writes.last == "edit-3-newest")
        #expect(!writes.dropFirst().contains("edit-2") || writes.firstIndex(of: "edit-2")! < writes.lastIndex(of: "edit-3-newest")!)
    }

    /// #58094 (6360): an edit right after a flush waits for the debounce instead of writing as soon as the
    /// flushed write lands.
    @MainActor @Test func saveCoordinatorDebouncesEditsAfterAFlush() async throws {
        var writes: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        let c = FileSaveCoordinator(debounce: 0.4, persist: { text in
            writes.append(text)
            if writes.count == 1 { await withCheckedContinuation { gate = $0 } }
            return true
        }, onPendingChange: { _ in })
        c.change("first")
        try await Self.waitUntil { gate != nil }
        c.flush()
        c.change("typed after flush")
        gate?.resume()
        try await Task.sleep(for: .milliseconds(100))
        #expect(writes == ["first"])
        try await Self.waitUntil { writes.count == 2 }
        #expect(writes.last == "typed after flush")
    }

    /// Closing during a failing write retries the newest draft once, even when an older write finishes first
    /// (6347 fileSaveCoordinator.ts, #46896, #48140).
    @MainActor @Test func saveCoordinatorRetriesNewestDraftOnClose() async throws {
        var writes: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        let c = FileSaveCoordinator(debounce: 3600, persist: { text in
            writes.append(text)
            if writes.count == 1 { await withCheckedContinuation { gate = $0 } }
            return writes.count > 1
        }, onPendingChange: { _ in })
        c.change("draft")
        let first = Task { await c.persistLatest() }
        try await Self.waitUntil { gate != nil }
        c.dispose()
        gate?.resume()
        await first.value
        #expect(writes == ["draft", "draft"])
        #expect(!c.hasUnsaved)
        #expect(FullFileText.lineCount(Data("a\rb\r\nc\nd".utf8)) == 4)
    }

    @MainActor @Test func saveCoordinatorKeepsPendingWhenNotConfirmed() async throws {
        var pending: [Bool] = []
        var writes = 0
        // The debounce never fires here; the test runs the write the timer would run.
        let c = FileSaveCoordinator(debounce: 3600, persist: { _ in writes += 1; return false }, onPendingChange: { pending.append($0) })
        c.change("x")
        await c.persistLatest()
        #expect(writes == 1)
        #expect(pending == [true])
        #expect(c.hasUnsaved)
    }

    /// 5258 fullFileText.ts caps (fb4558d77d #40631).
    @Test func fullFileTextCaps() {
        #expect(FullFileText.lineCount(Data("a\nb\n".utf8)) == 3)
        #expect(FullFileText.lineCount(Data()) == 1)
        #expect(FullFileText.maxBytes == 67_108_864 && FullFileText.maxLines == 1_200_000)
    }

    /// Copy contents shows on a whole file, and on a large file while its whole text downloads (LargeFileActions at 5258).
    @Test @MainActor func copyButtonFollowsTheLoadedText() {
        let part = FileSurfaceView.Content.text("a", truncated: true, byteLength: 2_000_000, editable: false)
        let whole = FileSurfaceView.Content.text("a", truncated: false, byteLength: 1, editable: false)
        #expect(FileSurfaceView.copyAction(part, attachment: false, fullTextLoading: false, copied: false) == nil)
        #expect(FileSurfaceView.copyAction(part, attachment: false, fullTextLoading: true, copied: false) == "Copy contents")
        #expect(FileSurfaceView.copyAction(part, attachment: true, fullTextLoading: false, copied: false) == "Copy preview")
        #expect(FileSurfaceView.copyAction(whole, attachment: false, fullTextLoading: false, copied: true) == "Copied")
        #expect(FileSurfaceView.copyAction(.text("", truncated: false, byteLength: 0, editable: true), attachment: false, fullTextLoading: false, copied: false) == nil)
        #expect(FileSurfaceView.copyAction(.loading, attachment: false, fullTextLoading: true, copied: false) == nil)
    }
}

/// 5258 ProjectFilePicker.logic.test.ts (#41216, #42805): highlights stay on the typed letters
/// after "İ" and never split an emoji.
struct FilePickerHighlightTests {
    private func indices(_ path: String, _ query: String) -> [[Int]] {
        let m = FilePicker.matches([ProjectEntry(path: path, isDirectory: false)], query: query)[0]
        return [m.nameMatches, m.pathMatches]
    }
    @Test func dottedCapitalI() {
        #expect(indices("icons/İ-logo.svg", "logo") == [[2, 3, 4, 5], [8, 9, 10, 11]])
        // The path bolds the name's match, not the first letter it finds in a folder name (#57924).
        #expect(indices("icons/İ-logo.svg", "İ") == [[0], [6]])
    }

    /// 6347 ProjectFilePicker.logic.ts and its test (#55652, #57923, #57924).
    static let cases6347: [(String, String, [[Int]])] = [
        ("src/TestFlags.tsx", "tsfl", [[0, 2, 4, 5], [4, 6, 8, 9]]),
        ("src/s/x/s.ts", "s", [[0], [8]]),
        ("docs/ΣΟΦΙΑΣ.md", "σοφιας", [[0, 1, 2, 3, 4, 5], [5, 6, 7, 8, 9, 10]]),
        ("docs/ΣΟΦΙΑΣ.md", "σοφιασ", [[0, 1, 2, 3, 4, 5], [5, 6, 7, 8, 9, 10]]),
        ("a/👍🏽.md", "👍", [[0, 1, 2, 3], [2, 3, 4, 5]]),
        ("a/किताबें.txt", "क", [[0, 1], [2, 3]]),
        ("a/café.md", "cafe", [[0, 1, 2, 3], [2, 3, 4, 5]]),
        ("a/cafe\u{301}.md", "cafe", [[0, 1, 2, 3, 4], [2, 3, 4, 5, 6]]),
        ("a/cafe.md", "café", [[0, 1, 2, 3], [2, 3, 4, 5]]),
    ]
    @Test(arguments: cases6347)
    func highlightsLike6347(_ path: String, _ query: String, _ expected: [[Int]]) {
        #expect(indices(path, query) == expected)
    }
    @Test func emojiStayWhole() {
        #expect(indices("notes/📁-🔥.md", "🔥") == [[3, 4], [9, 10]])
        #expect(indices("notes/İ-📁-🔥.md", "🔥") == [[5, 6], [11, 12]])
    }
}

/// 5258 FileMarkdownPreview.tsx:18-25 (#41505): relative images resolve in the file's own folder,
/// timestamped and root folders included.
@MainActor
struct MarkdownImageBaseTests {
    @Test func theFilesFolder() {
        #expect(FileSurfaceView.markdownImageBase(path: "README.md", cwd: "/repo") == "/repo")
        #expect(FileSurfaceView.markdownImageBase(path: "docs/a.md", cwd: "/repo") == "/repo/docs/")
        #expect(FileSurfaceView.markdownImageBase(path: "notes/2026-11-25T10:00/a.md", cwd: "/repo") == "/repo/notes/2026-11-25T10:00/")
        #expect(FileSurfaceView.markdownImageBase(path: "/a.md", cwd: "/repo") == "/")
    }

    /// A refresh reads the root and leaves other listed folders stale until a row of theirs shows (#42870).
    @MainActor @Test func refreshReadsOnlyFoldersOnScreen() {
        var model = FileTreeModel()
        model.setChildren([ProjectEntry(path: "a", isDirectory: true), ProjectEntry(path: "z", isDirectory: true)], of: "")
        _ = model.toggle("a")
        model.setChildren([ProjectEntry(path: "a/b", isDirectory: true), ProjectEntry(path: "a/f.ts", isDirectory: false)], of: "a")
        _ = model.toggle("a/b")
        model.setChildren([ProjectEntry(path: "a/b/c.ts", isDirectory: false)], of: "a/b")
        model.stale = ["a", "a/b", "z"]
        let deep = model.rows.first { $0.path == "a/b/c.ts" }!
        #expect(model.staleFolders(for: deep) == ["a/b", "a"])
        let closed = model.rows.first { $0.path == "z" }!
        #expect(model.staleFolders(for: closed).isEmpty)
        model.setChildren([], of: "a/b")
        #expect(!model.stale.contains("a/b"))

        let tree = FileTreeView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
        scroll.documentView = tree
        var asked: [[String]] = []
        tree.onLoad = { asked.append($0) }
        tree.model = model
        #expect(asked == [["a"]])
        #expect(tree.model.stale == ["z"])
        tree.tile()
        #expect(asked.count == 1)
    }
}

/// #45177: Select All then Copy in a CSV preview copies every row, also those off screen.
@MainActor
struct DelimitedTableCopyTests {
    @Test func selectAllCopiesTheWholeFile() {
        let text = "a,b\n" + (0..<2000).map { "\($0),x" }.joined(separator: "\n")
        let table = DelimitedTableView(text: text, delimiter: ",")
        table.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        table.layoutSubtreeIfNeeded()
        let copy = NSMenuItem(title: "Copy", action: #selector(DelimitedTableView.copy(_:)), keyEquivalent: "")
        #expect(!table.validateMenuItem(copy))
        table.selectAll(nil)
        #expect(table.validateMenuItem(copy))
        let board = NSPasteboard.general
        let before = board.string(forType: .string)
        table.copy(nil)
        #expect(board.string(forType: .string) == text)
        if let before { board.clearContents(); board.setString(before, forType: .string) }
        // A SQLite table has no file text to copy.
        #expect(!DelimitedTableView(rows: [["a"], ["1"]]).acceptsFirstResponder)
    }

    /// `filePreviewKind`'s generic branch at 6360: a binary file of another name has no preview, only where to open it.
    @Test @MainActor func binaryFilesOfNoTextKindAreUnsupported() {
        for path in ["a/notes.TXT", "src/main.swift", "Makefile", "go.mod", ".zshrc", "Dockerfile.dev", ".gitignore", "LICENSE-MIT", "x.csv"] {
            #expect(FilePreviewKind.namesText(path), "\(path)")
        }
        for path in ["a.bin", "app.exe", "blob", "data.parquet", "photo.heic.bak"] { #expect(!FilePreviewKind.namesText(path), "\(path)") }
        #expect(FileNoPreviewView.unsupported("dir/a.bin").detail.stringValue == "Save it to open in an app that supports bin files.")
        #expect(FileNoPreviewView.unsupported("blob").detail.stringValue == "Save it to open in an app that supports this format.")
        #expect(FileNoPreviewView.unsupported(".hidden").detail.stringValue == "Save it to open in an app that supports this format.")
    }

    /// AttachmentFilePreview.tsx:521-526 at 6360: a host that can reveal the file offers its file manager under the text.
    @Test @MainActor func unsupportedFileOffersTheFileManager() throws {
        #expect(FileNoPreviewView.unsupported("a.bin").reveal == nil)
        var revealed = 0
        let view = FileNoPreviewView.unsupported("a.bin", reveal: "Show in Finder") { revealed += 1 }
        let button = try #require(view.reveal)
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        view.layout()
        #expect(button.frame.minY >= view.detail.frame.maxY + 16 || button.frame.maxY <= view.detail.frame.minY - 16)
        button.action?()
        #expect(revealed == 1)
    }
}
