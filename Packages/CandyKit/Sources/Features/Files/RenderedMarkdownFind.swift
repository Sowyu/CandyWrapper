import Foundation

/// Find in rendered Markdown (RenderedMarkdownFind.logic.ts at 6347). Rows are the pieces of a long file; a row's
/// count comes from its parsed text (`indexed`) until it holds a view, whose own count wins (`measured`).
struct RenderedMarkdownFind: Equatable {
    struct Match: Equatable { var row: Int, occurrence: Int }
    /// Match counts per row from text outside the views; nil until that count ends.
    var indexed: [Int]?
    var measured: [Int: Int] = [:]
    var active: Match?

    private func knownCount(_ row: Int) -> Int? { measured[row] ?? indexed.flatMap { row < $0.count ? $0[row] : nil } }
    func count(_ row: Int) -> Int { knownCount(row) ?? 0 }

    /// The first match at or after `from`, wrapping to the start of the file.
    func firstMatch(from: Match, rows: Int) -> Match? {
        guard rows > 0 else { return nil }
        // `from` can be past the last row, such as in a file that got shorter: that is the first row.
        let start = from.row < rows ? from : Match(row: 0, occurrence: 0)
        for step in 0...rows {
            let row = (start.row + step) % rows
            let occurrence = step == 0 ? start.occurrence : 0
            if occurrence < count(row) { return Match(row: row, occurrence: occurrence) }
        }
        return nil
    }

    func step(_ direction: Int, rows: Int) -> Match? {
        guard let active else { return firstMatch(from: Match(row: 0, occurrence: 0), rows: rows) }
        let occurrence = active.occurrence + direction
        if occurrence >= 0, occurrence < count(active.row) { return Match(row: active.row, occurrence: occurrence) }
        guard rows > 0 else { return nil }
        for step in 1...rows {
            let row = ((active.row + direction * step) % rows + rows) % rows
            let n = count(row)
            if n > 0 { return Match(row: row, occurrence: direction > 0 ? 0 : n - 1) }
        }
        return nil
    }

    /// After counts change: keeps the active match while it is still a match, or picks the first one from `from` once
    /// every row is counted.
    func withActive(from: Match, rows: Int, counted: Bool) -> RenderedMarkdownFind {
        var copy = self
        guard let active else {
            if counted { copy.active = firstMatch(from: from, rows: rows) }
            return copy
        }
        // During a recount a row outside the views has no count yet; its match stays active until it is counted.
        let n = active.row < rows ? knownCount(active.row) : 0
        if n == nil || active.occurrence < n! || (n == 0 && !counted) { return copy }
        copy.active = n! > 0 ? Match(row: active.row, occurrence: n! - 1)
            : firstMatch(from: Match(row: active.row + 1, occurrence: 0), rows: rows)
        return copy
    }

    /// The 0-based index of the active match among all matches, and the total.
    func position(rows: Int) -> (index: Int, total: Int) {
        var total = 0, index = 0
        for row in 0..<rows {
            let n = count(row)
            if let active, row < active.row { index += n }
            total += n
        }
        return (index + (active?.occurrence ?? 0), total)
    }
}

/// What a long file's pieces need from the whole file, worked out once off the main thread: the text find counts in
/// each piece (`renderedMarkdownText`, blocks joined by NUL so a query never spans two) and the heading ids, counted
/// across pieces as the whole document counts them.
struct MarkdownPiecesIndex: Sendable {
    var text: [String] = []
    /// Ids given to headings without one, per piece, in order.
    var headingIDs: [[String]] = []
    /// Every id per piece, raw HTML's and headings', in document order.
    var anchors: [[String]] = []

    /// `links` is what each piece's view resolves file chips with, so a piece below the viewport counts a chip by its
    /// label as the mounted piece does (`renderedMarkdownText` chips, 6360 ChunkedMarkdown.tsx:80-200, #50954, #51470).
    /// `modes` says how each piece shows footnotes, so find and ids see what the piece's view draws.
    static func build(_ pieces: [String], modes: [MarkdownFootnotes.Mode?] = [], math: Bool, links: FileLinkBase = FileLinkBase()) -> MarkdownPiecesIndex {
        var index = MarkdownPiecesIndex()
        let docs = pieces.enumerated().map { i, text in
            let blocks = MarkdownDocument(parsing: text, math: math, headingIDs: false).blocks
            guard i < modes.count, let mode = modes[i] else { return blocks }
            return MarkdownFootnotes.applying(mode, to: blocks)
        }
        var namer = MarkdownFragments.HeadingNamer(taken: docs.flatMap(MarkdownFragments.explicitIDs))
        for blocks in docs {
            var ids: [String] = []
            let named = MarkdownFragments.assignHeadingIDs(blocks) { let id = namer.id(for: $0); ids.append(id); return id }
            index.headingIDs.append(ids)
            index.anchors.append(MarkdownFragments.explicitIDs(named))
            let files = FileChipResolver(document: MarkdownDocument(blocks: named), cwd: links.cwd,
                                         windowsDrivePaths: links.windowsDrivePaths, home: links.home)
            index.text.append(named.map { findText($0, files: files.isEmpty ? nil : files) }.filter { !$0.isEmpty }.joined(separator: "\0"))
        }
        return index
    }

    /// Where a preview's file links resolve: the workspace, the host's home folder and whether it opens `C:\x`.
    struct FileLinkBase: Sendable {
        var cwd: String?
        var home: String?
        var windowsDrivePaths: Bool?
    }

    /// The piece and the id in it that `href` reaches: the first in the document, as `findDocumentFragment` takes it.
    func fragment(_ href: String) -> (piece: Int, id: String)? {
        guard let id = MarkdownFragments.target(href, in: anchors.flatMap { $0 }) else { return nil }
        return anchors.firstIndex { $0.contains(id) }.map { ($0, id) }
    }

    /// The shown text find reads: no list markers, a closed `details` shows its summary only, and the footnotes'
    /// heading is for screen readers only (#52536).
    static func findText(_ block: MarkdownBlock, files: FileChipResolver? = nil) -> String {
        func runs(_ r: [InlineRun]) -> String {
            guard let files else { return r.map { $0.threadLinkText() }.joined() }
            // A file chip reads as its label, after a descriptive link label as MarkdownLayout draws it.
            var out = "", i = 0
            while i < r.count {
                if r[i].code, r[i].link == nil, let meta = files.inlineCode(r[i].text) {
                    out += files.label(meta); i += 1
                } else if let link = r[i].link, let meta = files.link(link) {
                    var end = i
                    while end < r.count, r[end].link == link { end += 1 }
                    let label = r[i..<end].map(\.text).joined()
                    if !FileLinks.isFileLinkLabel(label, href: link.absoluteString) { out += label + " " }
                    out += files.label(meta); i = end
                } else {
                    out += r[i].threadLinkText(); i += 1
                }
            }
            return out
        }
        func text(_ block: MarkdownBlock) -> String { findText(block, files: files) }
        switch block {
        case .paragraph(let r), .heading(_, let r): return runs(r)
        case .list(let list): return list.items.map { $0.blocks.map(text).joined(separator: "\0") }.joined(separator: "\0")
        case .blockquote(let blocks), .alert(_, let blocks): return blocks.map(text).joined(separator: "\0")
        case .code(_, _, let code): return code
        case .table(let t): return ([t.header] + t.rows).flatMap { $0.map(runs) }.joined(separator: "\0")
        case .image(_, let url): return files?.link(url).map { files!.label($0) } ?? ""
        case .rule, .math: return ""
        case .container(let c):
            let inner = c.blocks.map(text).joined(separator: "\0")
            if case .details(let summary, let open) = c.kind { return open ? runs(summary) + "\0" + inner : runs(summary) }
            return inner
        }
    }
}
