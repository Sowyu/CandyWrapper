import AppKit
import Testing
@testable import Features

/// RenderedMarkdownFind.logic.test.ts and the long-preview cases of ChunkedMarkdown.browser.test.tsx at 6347.
struct RenderedMarkdownFindTests {
    typealias Match = RenderedMarkdownFind.Match
    let start = Match(row: 0, occurrence: 0)

    @Test func stepsThroughRowsInBothDirectionsAndWraps() {
        var search = RenderedMarkdownFind(indexed: [2, 0, 3000], active: Match(row: 0, occurrence: 1))
        #expect(search.step(1, rows: 3) == Match(row: 2, occurrence: 0))
        #expect(search.step(-1, rows: 3) == Match(row: 0, occurrence: 0))
        search.active = start
        #expect(search.step(-1, rows: 3) == Match(row: 2, occurrence: 2999))
        search.active = Match(row: 2, occurrence: 2999)
        #expect(search.step(1, rows: 3) == start)
        #expect(RenderedMarkdownFind(indexed: [0, 0]).step(1, rows: 2) == nil)
        #expect(RenderedMarkdownFind().step(1, rows: 0) == nil)
    }

    @Test func keepsTheActiveMatchOutsideTheViewsDuringARecount() {
        let recount = RenderedMarkdownFind(measured: [2: 1, 3: 1], active: Match(row: 1, occurrence: 0))
        #expect(recount.withActive(from: Match(row: 2, occurrence: 0), rows: 5, counted: false).active == Match(row: 1, occurrence: 0))
        var counted = recount
        counted.indexed = [1, 1, 1, 1, 1]
        #expect(counted.withActive(from: start, rows: 5, counted: true).active == Match(row: 1, occurrence: 0))
    }

    @Test func movesTheActiveMatchWhenItsRowLostTheMatchOrIsGone() {
        let active = Match(row: 1, occurrence: 0)
        let cases: [(RenderedMarkdownFind, Int, Match?)] = [
            (RenderedMarkdownFind(indexed: [1, 0, 1], active: active), 3, Match(row: 2, occurrence: 0)),
            (RenderedMarkdownFind(indexed: [1], active: active), 1, start),
            (RenderedMarkdownFind(indexed: [1, 1], active: Match(row: 2, occurrence: 0)), 2, start),
        ]
        for (search, rows, expected) in cases {
            #expect(search.withActive(from: start, rows: rows, counted: true).active == expected)
        }
        var recount = RenderedMarkdownFind(measured: [0: 1, 1: 0], active: active)
        recount = recount.withActive(from: start, rows: 5, counted: false)
        #expect(recount.active == active)
        recount.indexed = [1, 0, 0, 1, 0]
        #expect(recount.withActive(from: start, rows: 5, counted: true).active == Match(row: 3, occurrence: 0))
    }

    @Test func positionCountsMatchesBeforeTheActiveOne() {
        let search = RenderedMarkdownFind(indexed: [2, 0, 3], measured: [1: 1], active: Match(row: 2, occurrence: 1))
        #expect(search.position(rows: 3) == (4, 6))
    }

    /// #52927, #53186, #56562: ids count the whole file, not one piece.
    @Test func headingIDsCountAcrossPieces() {
        let index = MarkdownPiecesIndex.build([
            "# Intro\n\nText\n\n## User Content",
            "# Intro\n\n<h2 id=\"intro-2\">Taken</h2>",
            "# Intro\n\n# Intro",
        ], math: false)
        #expect(index.headingIDs == [
            ["user-content-intro", "user-content-user-content"],
            ["user-content-intro-1"],
            ["user-content-intro-3", "user-content-intro-4"],
        ])
        #expect(index.fragment("#intro-1")! == (1, "user-content-intro-1"))
        #expect(index.fragment("#intro-4")! == (2, "user-content-intro-4"))
        #expect(index.fragment("#user-content")! == (0, "user-content-user-content"))
        #expect(index.fragment("#missing") == nil)
    }

    /// #52536: the footnotes' heading is for screen readers, so find skips it; list markers are CSS.
    @Test func findTextSkipsHiddenText() {
        let index = MarkdownPiecesIndex.build(["1. First\n2. Second[^1]\n\n[^1]: Note"], math: false)
        let text = index.text[0]
        #expect(!text.contains("Footnotes"))
        #expect(!text.contains("1. "))
        #expect(text.contains("First"))
        #expect(text.contains("Note"))
    }

    /// ChunkedMarkdown.test.ts at 6360 (#50954, #51470, #56323): a piece below the viewport counts file chips by their
    /// labels, and inline drive paths stay code on a host that can't open them.
    @Test func findTextCountsFileChipLabels() {
        let markdown = "See `C:\\ci\\src\\app.ts`, `c:\\x\\app.ts` and `src/app.ts`."
        for (drivePaths, expected) in [(false, "See C:\\ci\\src\\app.ts, c:\\x\\app.ts and app.ts."),
                                       (true, "See app.ts · ci/src, app.ts · c:/x and app.ts · repo/src.")] {
            let index = MarkdownPiecesIndex.build([markdown], math: false,
                                                  links: .init(cwd: "/repo", windowsDrivePaths: drivePaths))
            #expect(index.text[0] == expected)
        }
        let home = MarkdownPiecesIndex.build(["Open [~/notes.md](~/notes.md)"], math: false,
                                             links: .init(cwd: "/home/acme/alice/repo", home: "/home/acme/alice"))
        #expect(home.text[0] == "Open notes.md")
    }
}

@MainActor
struct ChunkedMarkdownFindTests {
    func longFile() -> String {
        (0..<4000).map { "## Section \($0)\n\nSome *text* about needle\($0 % 7 == 0 ? " and needle" : "") with more words here.\n" }
            .joined(separator: "\n")
    }

    func ready(_ view: ChunkedMarkdownFileView) async {
        let indexed = AsyncStream<Void> { continuation in view.onIndexed = { continuation.yield(); continuation.finish() } }
        for await _ in indexed { break }
    }

    @Test func findCountsPiecesOutsideTheViewportAndStepsToThem() async throws {
        let text = longFile()
        let expected = 4000 + (0..<4000).filter { $0 % 7 == 0 }.count
        let view = ChunkedMarkdownFileView(markdown: text, cwd: "/repo")
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        await ready(view)
        view.layoutSubtreeIfNeeded()
        view.showFind()
        view.queryChanged("needle")
        for _ in 0..<200 where view.find.indexed == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.find.position(rows: view.chunks.count).total == expected)
        #expect(view.find.active == .init(row: 0, occurrence: 0))
        // Stepping back from the first match wraps to the last, in a piece that holds no view yet.
        view.findBar?.onStep?(-1)
        let last = view.chunks.count - 1
        #expect(view.find.active?.row == last)
        #expect(view.live[last] != nil)
        let position = view.find.position(rows: view.chunks.count)
        #expect(position.index == position.total - 1)
        view.closeFind()
        #expect(view.findBar == nil && view.findQuery.isEmpty)
    }

    @Test func smallFileFindsInItsOneView() async throws {
        let view = ChunkedMarkdownFileView(markdown: "# Title\n\nalpha beta alpha\n\n- alpha", cwd: "/repo", whole: true)
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        view.layoutSubtreeIfNeeded()
        view.showFind()
        view.queryChanged("alpha")
        #expect(view.find.position(rows: 1) == (0, 3))
        view.findBar?.onStep?(1)
        #expect(view.find.active == .init(row: 0, occurrence: 1))
    }

    /// #57019: Select All, then Copy, copies the whole file although most pieces hold no view.
    @Test func selectAllCopiesTheWholeFile() async throws {
        let text = longFile()
        let view = ChunkedMarkdownFileView(markdown: text, cwd: "/repo")
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        await ready(view)
        view.layoutSubtreeIfNeeded()
        let copy = NSMenuItem(title: "Copy", action: #selector(ChunkedMarkdownFileView.copy(_:)), keyEquivalent: "c")
        #expect(!view.validateMenuItem(copy))
        view.selectAll(nil)
        #expect(view.validateMenuItem(copy))
        let board = NSPasteboard.general
        let saved = board.string(forType: .string)
        view.copy(nil)
        #expect(board.string(forType: .string) == text)
        board.clearContents()
        if let saved { board.setString(saved, forType: .string) }
    }

    /// #52819, #52927: a heading link reaches a repeated heading in a piece far below.
    @Test func headingLinksReachHeadingsInOtherPieces() async throws {
        let text = "[last](#section-1)\n\n" + longFile() + "\n## Section 1\n\nThe end.\n"
        let view = ChunkedMarkdownFileView(markdown: text, cwd: "/repo")
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        await ready(view)
        view.layoutSubtreeIfNeeded()
        view.followFragment("#section-1-1")
        let last = view.chunks.count - 1
        #expect(view.live[last] != nil)
        #expect(view.scroll.contentView.bounds.minY > 100_000)
    }

    /// 6360 ChunkedMarkdown.tsx: footnotes number across the file and show once, in a section after the last piece,
    /// and call and back links reach the piece that holds their target.
    @Test func footnotesNumberAcrossPiecesAndLinkBetweenThem() async throws {
        let text = "Intro[^a]\n\n" + longFile() + "\nEnd[^b] and again[^a]\n\n[^a]: Note A.\n[^b]: Note B.\n"
        let view = ChunkedMarkdownFileView(markdown: text, cwd: "/repo")
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        await ready(view)
        let index = try #require(view.index)
        let pieces = view.chunks.count
        #expect(pieces > 2 && view.rowCount == pieces + 1)
        #expect(index.text[pieces].contains("Note A") && index.text[pieces].contains("Note B"))
        #expect(!index.text[..<pieces].contains { $0.contains("Note A") })
        #expect(index.text[0].hasPrefix("Intro1"))
        // Without the seed of earlier calls the last piece would number b first.
        #expect(index.text[pieces - 1].contains("End2 and again1"))
        #expect(index.fragment("#user-content-fn-b")?.piece == pieces)
        #expect(index.fragment("#user-content-fnref-a")?.piece == 0)
        #expect(index.fragment("#user-content-fnref-a-2")?.piece == pieces - 1)
        view.layoutSubtreeIfNeeded()
        view.followFragment("#user-content-fn-a")
        #expect(view.live[pieces] != nil)
        view.followFragment("#user-content-fnref-a")
        #expect(view.scroll.contentView.bounds.minY < 600)
    }
}
