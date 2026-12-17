import Foundation

/// GFM footnotes as 6316's Words renders them (markdown/wordsHast.ts:928-950, mdast-util-to-hast's footnote markup):
/// a call `[^label]` becomes a superscript number linking to `#user-content-fn-label`, every definition that some call
/// cites moves into a `section[data-footnotes]` list at the end in the order of first citation, and each item ends in a
/// back link per call. Foundation's parser knows no footnotes, so definitions arrive as paragraph lines.
// ponytail: a definition is its line and the lines that continue its paragraph; indented paragraphs or code after it stay where they are
enum MarkdownFootnotes {
    /// Whether `text` may hold a footnote call, before any work.
    static func mayHaveFootnotes(_ text: Substring) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { bytes in
            memmem(bytes.baseAddress, bytes.count, "[^", 2) != nil
        } ?? text.contains("[^")
    }

    /// Escapes the `[` of each definition line outside fences, so Foundation keeps `[^1]: Note.` as text instead of
    /// reading it as a link reference definition, which would drop it and turn every `[^1]` into a link to "Note.".
    static func escapingDefinitions(_ text: Substring) -> Substring {
        var out = ""
        out.reserveCapacity(text.utf8.count + 16)
        var fence: Substring?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let body = line.drop { $0 == " " }
            let indent = line.count - body.count
            if indent < 4, let marker = body.first, marker == "`" || marker == "~" {
                let run = body.prefix { $0 == marker }
                if run.count >= 3 {
                    if let open = fence {
                        if open.first == marker, run.count >= open.count, body.dropFirst(run.count).allSatisfy(\.isWhitespace) { fence = nil }
                    } else {
                        fence = run
                    }
                }
            }
            if !out.isEmpty || line.startIndex != text.startIndex { out += "\n" }
            if fence == nil, indent < 4, definitionStart(String(body)) != nil {
                out += line.prefix(indent) + "\\" + body
            } else {
                out += line
            }
        }
        return Substring(out)
    }

    /// mdast-util-to-hast's id: the label lowercased and URI-normalized.
    static func id(_ label: String) -> String {
        label.lowercased().addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.subtracting(CharacterSet(charactersIn: "#%"))) ?? label.lowercased()
    }

    static func apply(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        var definitions: [String: [InlineRun]] = [:]
        var order: [String] = []
        let stripped = blocks.flatMap { extractDefinitions($0, into: &definitions, order: &order) }
        guard !definitions.isEmpty else { return blocks }
        var numbers: [String: Int] = [:]
        var calls: [String: Int] = [:]
        var cited: [String] = []
        let linked = stripped.map { mapRuns($0) { citing($0, definitions: definitions, numbers: &numbers, calls: &calls, cited: &cited) } }
        guard !cited.isEmpty else { return linked }
        let items = cited.map { key -> MarkdownListItem in
            var runs = definitions[key] ?? []
            var first = InlineRun(text: "")
            // The sanitizer prefixes Words' already prefixed ids once more (wordsHast.test.ts:48).
            var e = InlineExtras(); e.anchor = "user-content-user-content-fn-\(id(key))"
            first.extras = e
            runs.insert(first, at: 0)
            for n in 1...max(1, calls[key] ?? 1) {
                runs.append(InlineRun(text: " "))
                var back = InlineRun(text: n == 1 ? "\u{21A9}" : "\u{21A9}\(superscript(n))",
                                     link: URL(string: "#user-content-fnref-\(id(key))" + (n == 1 ? "" : "-\(n)")))
                var b = InlineExtras(); b.footnote = true
                back.extras = b
                runs.append(back)
            }
            return MarkdownListItem(task: nil, blocks: [.paragraph(runs)], number: numbers[key])
        }
        let section = MarkdownContainer(kind: .footnotes, blocks: [.list(MarkdownList(ordered: true, start: 1, items: items))])
        return linked + [.container(section)]
    }

    /// How a piece of a long file shows footnotes (`MarkdownExtensions.footnotes`, 6360 wordsHast.ts:57-63): `omit` drops
    /// the piece's own section, `omitSeeded` also drops the leading paragraph of earlier calls that numbers this
    /// piece's calls as the whole file does, and `only` keeps just the section, for the one at the file's end.
    enum Mode: Sendable, Equatable { case omit, omitSeeded, only }

    /// `applyFootnoteMode` (6360 wordsHast.ts:1540-1560).
    static func applying(_ mode: Mode, to blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        func isSection(_ block: MarkdownBlock) -> Bool {
            if case .container(let c) = block, c.kind == .footnotes { return true }
            return false
        }
        if mode == .only { return blocks.filter(isSection) }
        var droppedSeed = mode != .omitSeeded
        return blocks.filter { block in
            if isSection(block) { return false }
            if !droppedSeed, case .paragraph(let runs) = block, isSeed(runs) { droppedSeed = true; return false }
            return true
        }
    }

    /// The footnote labels `markdown` defines, first spelling of each (`markdownFootnoteLabels`, 6360
    /// wordsHast.ts:1792): each candidate is cited in its own paragraph ahead of the text, and kept when that links.
    static func labels(_ markdown: String) -> [String] {
        guard markdown.contains("[^") else { return [] }
        var seen = Set<String>(), labels: [String] = []
        let ns = markdown as NSString
        for m in labelCandidate.matches(in: markdown, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: m.range(at: 1))
            if seen.insert(label.lowercased()).inserted { labels.append(label) }
        }
        guard !labels.isEmpty else { return [] }
        let probe = labels.map { "[^\($0)]" }.joined(separator: "\n\n") + "\n\n"
        let body = markdown.hasPrefix("\u{FEFF}") ? String(markdown.dropFirst()) : markdown
        let paragraphs = MarkdownDocument(parsing: probe + body, headingIDs: false).blocks.compactMap { block -> [InlineRun]? in
            if case .paragraph(let runs) = block { return runs }
            return nil
        }.prefix(labels.count)
        return labels.enumerated().filter { i, _ in
            i < paragraphs.count && paragraphs[paragraphs.startIndex + i].contains { $0.extras?.sup == true && $0.extras?.footnote == true }
        }.map(\.element)
    }
    private static let labelCandidate = try! NSRegularExpression(pattern: #"\[\^((?:[^\s\\\[\]]|\\.)+)\]:"#)

    /// The labels `markdown` cites among `labels`, in order and once per call (`markdownFootnoteCitations`,
    /// 6360 wordsHast.ts:1815): each label gets a stub definition ahead of the text, and the parse says which calls link.
    static func citations(_ markdown: String, labels: [String]) -> [String] {
        guard !labels.isEmpty, markdown.contains("[^") else { return [] }
        let stubs = labels.enumerated().map { "[^\($0.element)]: \($0.offset)" }.joined(separator: "\n")
        var byID: [String: String] = [:]
        for label in labels where byID["#user-content-fn-\(id(label))"] == nil { byID["#user-content-fn-\(id(label))"] = label }
        var out: [String] = []
        for block in MarkdownDocument(parsing: "\(stubs)\n\n<!-- -->\n\n\(markdown)", headingIDs: false).blocks {
            // Calls inside the notes themselves are not the text's.
            if case .container(let c) = block, c.kind == .footnotes { continue }
            _ = mapRuns(block) { runs in
                for run in runs where run.extras?.sup == true && run.extras?.footnote == true {
                    if let href = run.link?.absoluteString, let label = byID[href] { out.append(label) }
                }
                return runs
            }
        }
        return out
    }

    /// A paragraph of footnote calls and spaces only.
    private static func isSeed(_ runs: [InlineRun]) -> Bool {
        var hasCall = false
        for run in runs {
            if run.extras?.footnote == true { hasCall = true } else if !run.text.allSatisfy(\.isWhitespace) { return false }
        }
        return hasCall
    }

    /// mdast-util-to-hast writes `↩<sup>2</sup>` for a second call.
    private static func superscript(_ n: Int) -> String {
        let digits = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")
        return String(String(n).compactMap { $0.wholeNumberValue.map { digits[$0] } })
    }

    /// `[^label]:` at a line's start: the label and the text after the colon.
    private static func definitionStart(_ text: String) -> (label: String, rest: Substring)? {
        guard text.hasPrefix("[^"), let close = text.firstIndex(of: "]") else { return nil }
        let label = text[text.index(text.startIndex, offsetBy: 2)..<close]
        let after = text[text.index(after: close)...]
        guard !label.isEmpty, !label.contains(where: \.isWhitespace), after.hasPrefix(":") else { return nil }
        return (String(label), after.dropFirst().drop { $0 == " " || $0 == "\t" })
    }

    /// Removes definition lines from paragraphs anywhere in the tree, collecting them by lowercased label. The first
    /// definition of a label wins, as in GFM.
    private static func extractDefinitions(_ block: MarkdownBlock, into definitions: inout [String: [InlineRun]], order: inout [String]) -> [MarkdownBlock] {
        switch block {
        case .paragraph(let runs):
            guard runs.contains(where: { !$0.code && $0.text.contains("[^") }) else { return [block] }
            // Lines, split at soft and hard breaks.
            var lines: [[InlineRun]] = [[]]
            var breaks: [InlineRun] = []
            for run in runs {
                if run.isBreak { breaks.append(run); lines.append([]) } else { lines[lines.count - 1].append(run) }
            }
            var kept: [InlineRun] = []
            var current: String?
            for (i, line) in lines.enumerated() {
                if let first = line.first, !first.code, first.link == nil, let start = definitionStart(first.text) {
                    let key = start.label.lowercased()
                    var body = line
                    body[0].text = String(start.rest)
                    if body[0].text.isEmpty { body.removeFirst() }
                    if definitions[key] == nil { definitions[key] = body; order.append(key); current = key } else { current = nil }
                    continue
                }
                if let key = current {
                    definitions[key]! += [InlineRun(text: " ", isBreak: true)] + line
                    continue
                }
                if !kept.isEmpty, i > 0 { kept.append(breaks[i - 1]) }
                kept += line
            }
            return kept.isEmpty ? [] : [.paragraph(kept)]
        case .blockquote(let children):
            return [.blockquote(children.flatMap { extractDefinitions($0, into: &definitions, order: &order) })]
        case .alert(let kind, let children):
            return [.alert(kind, children.flatMap { extractDefinitions($0, into: &definitions, order: &order) })]
        case .list(var list):
            list.items = list.items.map { item in
                var item = item
                item.blocks = item.blocks.flatMap { extractDefinitions($0, into: &definitions, order: &order) }
                return item
            }
            return [.list(list)]
        case .container(var c):
            c.blocks = c.blocks.flatMap { extractDefinitions($0, into: &definitions, order: &order) }
            return [.container(c)]
        default:
            return [block]
        }
    }

    /// Every run of every block through `transform`.
    private static func mapRuns(_ block: MarkdownBlock, _ transform: ([InlineRun]) -> [InlineRun]) -> MarkdownBlock {
        switch block {
        case .paragraph(let r): return .paragraph(transform(r))
        case .heading(let level, let r): return .heading(level: level, transform(r))
        case .blockquote(let c): return .blockquote(c.map { mapRuns($0, transform) })
        case .alert(let kind, let c): return .alert(kind, c.map { mapRuns($0, transform) })
        case .list(var list):
            list.items = list.items.map { var item = $0; item.blocks = item.blocks.map { mapRuns($0, transform) }; return item }
            return .list(list)
        case .table(var t):
            t.header = t.header.map(transform)
            t.rows = t.rows.map { $0.map(transform) }
            return .table(t)
        case .container(let c): return .container(c.mapping(runs: transform, blocks: { mapRuns($0, transform) }))
        default: return block
        }
    }

    /// Calls in plain text runs become numbered superscript links; a call with no definition stays text.
    private static func citing(_ runs: [InlineRun], definitions: [String: [InlineRun]], numbers: inout [String: Int],
                               calls: inout [String: Int], cited: inout [String]) -> [InlineRun] {
        guard runs.contains(where: { !$0.code && $0.link == nil && $0.text.contains("[^") }) else { return runs }
        var out: [InlineRun] = []
        for run in runs {
            guard !run.code, run.link == nil, run.math == nil, run.image == nil, run.text.contains("[^") else { out.append(run); continue }
            var rest = Substring(run.text)
            while let open = rest.range(of: "[^") {
                let after = rest[open.upperBound...]
                // A label holds no bracket or space and stops at 999 characters, so each `[^` looks no further and
                // "[^[^[^…" stays linear.
                guard let close = after.utf8.prefix(1000).firstIndex(where: { $0 == 0x5D || $0 == 0x5B || $0 == 0x20 || $0 == 0x0A || $0 == 0x09 }),
                      after.utf8[close] == 0x5D else {
                    var piece = run; piece.text = String(rest[..<after.startIndex]); out.append(piece)
                    rest = after
                    continue
                }
                let label = String(after[..<close])
                let key = label.lowercased()
                guard !label.isEmpty, !label.contains(where: \.isWhitespace), definitions[key] != nil else {
                    var piece = run; piece.text = String(rest[..<after.startIndex]); out.append(piece)
                    rest = after
                    continue
                }
                if open.lowerBound > rest.startIndex { var piece = run; piece.text = String(rest[..<open.lowerBound]); out.append(piece) }
                if numbers[key] == nil { cited.append(key); numbers[key] = cited.count }
                let n = (calls[key] ?? 0) + 1
                calls[key] = n
                var ref = InlineRun(text: "\(numbers[key]!)", link: URL(string: "#user-content-fn-\(id(label))"))
                var e = InlineExtras()
                e.sup = true
                e.footnote = true
                e.anchor = "user-content-user-content-fnref-\(id(label))" + (n == 1 ? "" : "-\(n)")
                ref.extras = e
                out.append(ref)
                rest = after[after.index(after: close)...]
            }
            if !rest.isEmpty { var piece = run; piece.text = String(rest); out.append(piece) }
        }
        return out
    }
}
