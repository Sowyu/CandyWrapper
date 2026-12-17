import Foundation
import T3Protocol

/// A parsed chat message: the block tree T3's ChatMarkdown renders (react-markdown with remark-gfm and
/// T3's GitHub alert plugin), built from Foundation's Markdown parser with the full syntax.
/// Task list and alert markers reach us as literal text and are recognized here.
/// Pure value; parse once per message text and reuse it for every width.
public struct MarkdownDocument: Sendable, Equatable {
    public var blocks: [MarkdownBlock]

    public init(blocks: [MarkdownBlock]) { self.blocks = blocks }

    /// `preservesLineBreaks`: soft breaks become line breaks, as T3 does for user messages (`remark-breaks`).
    /// `escapesHTML`: raw HTML shows as text (`parseRawHtml={false}`), as in a sent message, which also keeps single
    /// tildes and the numbers written on its list items. Comments and replies that keep line breaks still draw their HTML.
    /// `math`: read TeX formulas as T3 does with "Render math" on (`remark-math`, ChatMarkdown.tsx); off, they stay text.
    /// `headingIDs` false leaves headings bare, for a piece of a long file whose ids count the whole file.
    public init(parsing markdown: String, preservesLineBreaks: Bool = false, escapesHTML: Bool = false, math: Bool = false, headingIDs: Bool = true) {
        blocks = Self.parseBlocks(Substring(markdown), preservesLineBreaks: preservesLineBreaks, escapesHTML: escapesHTML, math: math)
        if headingIDs, MarkdownFragments.mayLinkFragments(markdown) { blocks = MarkdownFragments.applyHeadingIDs(blocks) }
    }

    private static func parseBlocks(_ source: Substring, preservesLineBreaks: Bool, escapesHTML: Bool = false, math: Bool) -> [MarkdownBlock] {
        let sent = preservesLineBreaks && escapesHTML
        // `remarkCodexDirectives` (6360 markdownPipeline.ts) runs in the parser, before math reads the text.
        let source = CodexDirectives.rendering(source)
        // Formulas leave the text before the Windows path pass, which then never touches their TeX: T3's
        // `remarkKeepWindowsPaths` rewrites character escapes only, and a formula holds none.
        let hidden = math ? MarkdownMathScanner.hiding(source) : nil
        var markdown = endingBareURLsAtCJKPunctuation(keepingWindowsPathEscapes(hidden?.text ?? source))
        if sent { markdown = keepingSingleTildes(markdown) }
        let footnotes = MarkdownFootnotes.mayHaveFootnotes(markdown)
        if footnotes { markdown = MarkdownFootnotes.escapingDefinitions(markdown) }
        // Source positions cost about 15% of the parse (a 1,000-line reply on the huge thread's cached open),
        // and only loose lists need them.
        // Sent messages keep the numbers written on list items (#33820), which only source positions show.
        let keepsNumbers = sent && mayHaveOrderedList(markdown)
        // A table delimiter with a colon in it may say `:---`, which only the source line tells apart from `---`.
        let alignedTable = markdown.contains(":-") && markdown.contains("|")
        // Apple's parser keeps only the alt text of a picture inside a link, so the link's own source is read again.
        let linkedPictures = markdown.contains("![")
        let positions = keepsNumbers || alignedTable || linkedPictures || mayHaveLooseList(markdown)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible,
            appliesSourcePositionAttributes: positions)
        guard let parsed = try? AttributedString(markdown: String(markdown), options: options) else {
            return markdown.isEmpty ? [] : [.paragraph([InlineRun(text: String(hidden == nil ? markdown : source))])]
        }
        var builder = TreeBuilder(math: hidden?.placeholders)
        let sourceLines = linkedPictures ? markdown.split(separator: "\n", omittingEmptySubsequences: false) : []
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            if linkedPictures, run.link != nil, run.imageURL == nil, let label = linkLabel(run, text: text, lines: sourceLines) {
                for part in label.runs {
                    builder.append(text: String(label[part.range].characters), run: part, in: run, preservesLineBreaks: preservesLineBreaks)
                }
                continue
            }
            builder.append(text: text, run: run, preservesLineBreaks: preservesLineBreaks)
        }
        if positions {
            // Source lines that hold only whitespace, 1-based like the parser's source positions.
            var blank = Set<Int>()
            for (index, line) in markdown.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) { blank.insert(index + 1) }
            builder.root.markLooseLists(blank: blank)
        }
        if markdown.contains("|") {
            builder.root.markUnalignedColumns(lines: alignedTable ? markdown.split(separator: "\n", omittingEmptySubsequences: false) : nil)
        }
        var blocks: [MarkdownBlock]
        if keepsNumbers {
            let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
            builder.root.keepWrittenNumbers(lines: lines)
            blocks = containedBlocks(builder.root).map(decimalLists)
        } else if builder.sawHTML, !escapesHTML {
            blocks = htmlBlocks(builder.root)
        } else {
            blocks = containedBlocks(builder.root)
        }
        // Words parses GFM footnotes in replies and sent messages alike.
        if footnotes { blocks = MarkdownFootnotes.apply(blocks) }
        return blocks
    }

    /// A link's label parsed on its own, when it holds a picture the whole parse dropped (`[![build](badge.svg)](url)`).
    /// Nil when it holds none or reads differently alone.
    private static func linkLabel(_ run: AttributedString.Runs.Run, text: String, lines: [Substring]) -> AttributedString? {
        guard let p = run.markdownSourcePosition, p.startLine >= 1, p.endLine >= p.startLine, p.endLine <= lines.count,
              lines[(p.startLine - 1)..<p.endLine].contains(where: { $0.contains("![") }) else { return nil }
        // 1-based UTF-8 columns, the last one included.
        var bytes: [UInt8] = []
        for n in p.startLine...p.endLine {
            let line = Array(lines[n - 1].utf8)
            let from = n == p.startLine ? min(line.count, max(0, p.startColumn - 1)) : 0
            let to = n == p.endLine ? min(line.count, max(0, p.endColumn)) : line.count
            if n > p.startLine { bytes.append(10) }
            if from < to { bytes += line[from..<to] }
        }
        var label = String(decoding: bytes, as: UTF8.self)
        guard label.contains("![") else { return nil }
        // `![build][badge]` needs the definitions, which usually end the document.
        if !label.contains("](") {
            label += "\n\n" + lines.filter { $0.contains("]:") && $0.drop { $0 == " " }.first == "[" }.joined(separator: "\n")
        }
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: label, options: options), parsed.runs.contains(where: { $0.imageURL != nil }) else { return nil }
        func words(_ s: some StringProtocol) -> String { String(s.filter { !$0.isWhitespace }) }
        return words(String(parsed.characters)) == words(text) ? parsed : nil
    }

    // MARK: Raw HTML

    /// The tree with its raw HTML parsed: Markdown nodes become elements of one HTML tree, so raw tags around them
    /// hold them, and the tree comes back as blocks with what the sanitizer keeps.
    private static func htmlBlocks(_ root: Node) -> [MarkdownBlock] {
        var stubs: [Node] = []
        var tree = MarkdownHTML.TreeBuilder()
        var rawText: String?
        var tokens: [MarkdownHTML.Token] = []
        func emit(_ node: Node) {
            for child in node.children {
                switch child {
                case .run(let run) where run.html:
                    tokens.removeAll(keepingCapacity: true)
                    MarkdownHTML.tokenize(run.text, rawText: &rawText, into: &tokens)
                    for token in tokens { tree.feed(token) }
                case .run(let run):
                    // A Markdown link renders as an anchor, so it closes a raw `<a>` left open before it
                    // (markdownPipeline.ts:88-110 at 6360).
                    if run.link != nil, rawText == nil { tree.closeLink() }
                    tree.feed(.text(run, raw: false))
                case .blocks(let blocks):
                    for block in blocks { tree.feed(.block(block)) }
                case .node(let n):
                    switch n.kind {
                    case .codeBlock, .math, .mathFence, .thematicBreak:
                        for block in blocks(from: n) { tree.feed(.block(block)) }
                    default:
                        var stub = n
                        stub.children = []
                        stubs.append(stub)
                        let name = htmlName(n.kind)
                        tree.feed(.start(name, [:], markdown: stubs.count - 1))
                        emit(n)
                        tree.feed(.end(name))
                    }
                }
            }
        }
        emit(root)
        tree.finish()
        let converter = HTMLConverter(stubs: stubs)
        return converter.group(converter.pieces(tree.root.children, style: .init(), depth: 0), mode: .anonymous)
    }

    private static func htmlName(_ kind: Node.Kind) -> String {
        switch kind {
        case .paragraph: "p"
        case .header(let level): "h\(min(max(level, 1), 6))"
        case .orderedList: "ol"
        case .unorderedList: "ul"
        case .listItem: "li"
        case .blockQuote: "blockquote"
        case .table: "table"
        case .tableHeaderRow, .tableRow: "tr"
        case .tableCell: "td"
        default: "div"
        }
    }

    /// The styles raw HTML elements put on the text inside them.
    struct HTMLStyle {
        var bold = false, italic = false, strike = false, code = false
        var extras = InlineExtras()
        var link: URL?

        func apply(_ run: InlineRun) -> InlineRun {
            var run = run
            if bold { run.bold = true }
            if italic { run.italic = true }
            if strike { run.strikethrough = true }
            if code, !run.isBreak { run.code = true }
            if run.link == nil, let link { run.link = link }
            if extras != InlineExtras() {
                var e = run.extras ?? InlineExtras()
                e.sub = e.sub || extras.sub
                e.sup = e.sup || extras.sup
                e.kbd = e.kbd || extras.kbd
                e.underline = e.underline || extras.underline
                e.inAnchor = e.inAnchor || extras.inAnchor
                run.extras = e
            }
            return run
        }
    }

    private enum Piece { case run(InlineRun), block(MarkdownBlock), node(Node) }

    private struct HTMLConverter {
        let stubs: [Node]
        typealias Element = MarkdownHTML.Element

        enum GroupMode { case anonymous, paragraph }

        func pieces(_ children: [MarkdownHTML.Child], style: HTMLStyle, depth: Int) -> [Piece] {
            var out: [Piece] = []
            for child in children {
                switch child {
                case .text(let run, let raw):
                    var run = run
                    if raw { run.text = run.text.replacing(/[ \t\n\r\f]+/, with: " ") }
                    if !run.text.isEmpty { out.append(.run(style.apply(run))) }
                case .block(let block):
                    out.append(.block(block))
                case .element(let element):
                    guard depth < MarkdownHTML.maxDepth + 4 else { continue }
                    if let index = element.markdown { out.append(.node(node(element, stub: stubs[index], style: style, depth: depth))) }
                    else { out += raw(element, style: style, depth: depth + 1) }
                }
            }
            return out
        }

        /// A Markdown element rebuilt as its node, so `blocks(from:)` reads its list numbers, tasks and alerts as before.
        private func node(_ element: Element, stub: Node, style: HTMLStyle, depth: Int) -> Node {
            var node = stub
            let inner = pieces(element.children, style: style, depth: depth + 1)
            switch stub.kind {
            case .paragraph, .header, .tableCell:
                for piece in inner {
                    switch piece {
                    case .run(let run): node.children.append(.run(run))
                    case .block(let block): node.children.append(.blocks([block]))
                    case .node(let n): node.children.append(.node(n))
                    }
                }
                if case .paragraph = stub.kind { node.children = Self.trimmed(node.children) }
            default:
                var runs: [InlineRun] = []
                func flush() {
                    if !runs.isEmpty { node.children.append(.blocks(group(runs.map(Piece.run), mode: .anonymous))) }
                    runs = []
                }
                for piece in inner {
                    switch piece {
                    case .run(let run): runs.append(run)
                    case .block(let block): flush(); node.children.append(.blocks([block]))
                    case .node(let n): flush(); node.children.append(.node(n))
                    }
                }
                flush()
            }
            return node
        }

        /// Blocks from pieces: Markdown nodes as `blocks(from:)` makes them, and each stretch of inline content as
        /// an anonymous block, or a paragraph in a list item.
        func group(_ pieces: [Piece], mode: GroupMode) -> [MarkdownBlock] {
            var out: [MarkdownBlock] = []
            var runs: [InlineRun] = []
            func flush() {
                let line = MarkdownDocument.trimmedRuns(runs)
                runs = []
                guard !line.isEmpty else { return }
                let block = Self.standalone(line) ?? .paragraph(line)
                out.append(mode == .paragraph ? block : .container(MarkdownContainer(kind: .plain, blocks: [block])))
            }
            for piece in pieces {
                switch piece {
                case .run(let run): runs.append(run)
                case .block(let block): flush(); out.append(block)
                case .node(let n): flush(); out += MarkdownDocument.blocks(from: n)
                }
            }
            flush()
            return out
        }

        /// Inline content only: blocks inside it (a list in a table cell) join it with line breaks.
        func inline(_ pieces: [Piece]) -> [InlineRun] {
            var out: [InlineRun] = []
            func lineBreak() { if let last = out.last, !last.isBreak { out.append(InlineRun(text: "\n", isBreak: true)) } }
            for piece in pieces {
                switch piece {
                case .run(let run): out.append(run)
                case .block(let block): lineBreak(); out += Self.runs(of: block); lineBreak()
                case .node(let n): for block in MarkdownDocument.blocks(from: n) { lineBreak(); out += Self.runs(of: block); lineBreak() }
                }
            }
            return MarkdownDocument.trimmedRuns(out)
        }

        /// An image alone on its line as a block, with a raw `<img>`'s size and color scheme sources around it.
        static func standalone(_ line: [InlineRun]) -> MarkdownBlock? {
            guard let block = MarkdownDocument.standaloneImage(line) else { return nil }
            guard let e = line.first(where: { $0.image != nil })?.extras,
                  e.imageWidth != nil || e.imageHeight != nil || e.darkImage != nil || e.lightImage != nil else { return block }
            return .container(MarkdownContainer(kind: .image(width: e.imageWidth, height: e.imageHeight, dark: e.darkImage, light: e.lightImage), blocks: [block]))
        }

        static func runs(of block: MarkdownBlock) -> [InlineRun] {
            switch block {
            case .paragraph(let r), .heading(_, let r): return r
            case .image(let alt, let url): return [InlineRun(text: alt, image: url)]
            default:
                let text = block.plainText
                return text.isEmpty ? [] : [InlineRun(text: text)]
            }
        }

        private static func trimmed(_ children: [Node.Child]) -> [Node.Child] {
            var children = children
            func edit(_ index: Int, _ change: (inout String) -> Void) {
                guard case .run(var run) = children[index], !run.code, !run.isBreak else { return }
                change(&run.text)
                children[index] = .run(run)
            }
            if !children.isEmpty { edit(0) { $0 = String($0.drop { $0 == " " }) } }
            if !children.isEmpty { edit(children.count - 1) { while $0.last == " " { $0.removeLast() } } }
            // Text on both sides of a dropped tag or comment: HTML shows one space where both had one.
            for index in children.indices.dropFirst() {
                guard case .run(let previous) = children[index - 1], !previous.code, previous.text.hasSuffix(" ") else { continue }
                edit(index) { $0 = String($0.drop { $0 == " " }) }
            }
            return children
        }

        // MARK: Raw elements

        /// Each tag's work sits in its own small function: the conversion recurses once per nesting level, and one
        /// function holding every case had a frame big enough to overflow a 512 KB thread stack at 48 levels in Debug.
        private func raw(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            let name = element.name
            if name == "script" { return [] }
            // What the schema doesn't list gives way to its content; `style` and `textarea` text shows as text, as in T3.
            guard MarkdownHTML.allowedTags.contains(name) else { return pieces(element.children, style: style, depth: depth) }
            if let inner = Self.inlineStyle(name, style) { return pieces(element.children, style: inner, depth: depth) }
            switch name {
            case "br": return [.run(InlineRun(text: "\n", isBreak: true))]
            case "rp", "source": return []
            case "hr": return [.block(.rule)]
            case "span", "ruby": return Self.anchored(element, pieces(element.children, style: style, depth: depth))
            case "q": return quoted(element, style: style, depth: depth, open: "\u{201C}", close: "\u{201D}")
            // ponytail: a ruby reading shows after its base in parentheses, not above it; draw it above if replies use ruby
            case "rt": return quoted(element, style: style, depth: depth, open: "(", close: ")")
            case "a": return anchor(element, style: style, depth: depth)
            case "img": return image(element, style: style).map { [.run($0)] } ?? []
            case "picture": return picture(element, style: style, depth: depth)
            case "input": return [.run(Self.checkbox(element, style: style))]
            case "p": return paragraph(element, style: style, depth: depth)
            case "h1", "h2", "h3", "h4", "h5", "h6": return heading(element, style: style, depth: depth)
            case "blockquote": return [.block(.blockquote(group(pieces(element.children, style: style, depth: depth), mode: .anonymous)))]
            case "ul", "ol": return [.block(list(element, ordered: name == "ol", style: style, depth: depth))]
            case "details": return [.block(details(element, style: style, depth: depth))]
            case "table": return tableWithCaption(element, style: style, depth: depth)
            case "pre": return [.block(pre(element))]
            case "div", "section", "dl", "dt", "dd", "summary", "li": return division(element, style: style, depth: depth)
            // Table parts outside a table never reach here (the tree builder drops them); other listed tags show their content.
            default: return pieces(element.children, style: style, depth: depth)
            }
        }

        /// The style a formatting tag puts on its text, nil for other tags.
        private static func inlineStyle(_ name: String, _ style: HTMLStyle) -> HTMLStyle? {
            var s = style
            switch name {
            case "b", "strong": s.bold = true
            case "i", "em", "var": s.italic = true
            case "s", "strike", "del": s.strike = true
            case "ins": s.extras.underline = true
            case "code": s.code = true
            case "kbd", "samp", "tt": s.extras.kbd = true
            case "sub": s.extras.sub = true
            case "sup": s.extras.sup = true
            default: return nil
            }
            return s
        }

        /// An `id` (or an `a`'s `name`) as an empty run ahead of the content, which a `#fragment` link finds.
        private static func anchored(_ element: Element, _ out: [Piece]) -> [Piece] {
            guard let marker = anchorRun(element) else { return out }
            return [.run(marker)] + out
        }
        private static func anchorRun(_ element: Element) -> InlineRun? {
            let a = element.attributes
            guard let id = MarkdownHTML.clobbered(a["id"] ?? (element.name == "a" ? a["name"] : nil)) else { return nil }
            var marker = InlineRun(text: "")
            var e = InlineExtras(); e.anchor = id
            marker.extras = e
            return marker
        }
        private static func aligned(_ element: Element, _ blocks: [MarkdownBlock]) -> [Piece] {
            let alignment: MarkdownTable.Alignment? = switch element.attributes["align"]?.lowercased() {
            case "center", "middle": .center
            case "right": .right
            case "left", "justify": .left
            default: nil
            }
            guard let alignment, !blocks.isEmpty else { return blocks.map(Piece.block) }
            return [.block(.container(MarkdownContainer(kind: .align(alignment), blocks: blocks)))]
        }
        private static func checkbox(_ element: Element, style: HTMLStyle) -> InlineRun {
            let checked = element.attributes["checked"] != nil
            var run = style.apply(InlineRun(text: checked ? "\u{2611}" : "\u{2610}"))
            var e = run.extras ?? InlineExtras()
            e.checkbox = checked
            run.extras = e
            return run
        }
        private func quoted(_ element: Element, style: HTMLStyle, depth: Int, open: String, close: String) -> [Piece] {
            [.run(style.apply(InlineRun(text: open)))] + pieces(element.children, style: style, depth: depth) + [.run(style.apply(InlineRun(text: close)))]
        }
        private func anchor(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            var s = style
            if let url = MarkdownHTML.safeURL(element.attributes["href"], schemes: MarkdownHTML.hrefSchemes) { s.link = url }
            s.extras.inAnchor = true
            return Self.anchored(element, pieces(element.children, style: s, depth: depth))
        }
        private func paragraph(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            var line = inline(pieces(element.children, style: style, depth: depth))
            if let marker = Self.anchorRun(element) { line.insert(marker, at: 0) }
            return line.isEmpty ? [] : Self.aligned(element, [Self.standalone(line) ?? .paragraph(line)])
        }
        private func heading(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            var line = inline(pieces(element.children, style: style, depth: depth))
            if let marker = Self.anchorRun(element) { line.insert(marker, at: 0) }
            return Self.aligned(element, [.heading(level: Int(String(element.name.last!)) ?? 1, line)])
        }
        private func division(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            Self.anchored(element, []) + Self.aligned(element, group(pieces(element.children, style: style, depth: depth), mode: .anonymous))
        }
        /// A caption isn't in the schema, so its text shows before the table's rows.
        private func tableWithCaption(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            var out: [Piece] = []
            for case .element(let caption) in element.children where caption.name == "caption" {
                out += group(pieces(caption.children, style: style, depth: depth + 1), mode: .anonymous).map(Piece.block)
            }
            return out + (table(element, style: style, depth: depth).map { [.block($0)] } ?? [])
        }

        private func image(_ element: Element, style: HTMLStyle) -> InlineRun? {
            let a = element.attributes
            let alt = a["alt"] ?? ""
            guard let src = MarkdownHTML.safeURL(a["src"], schemes: MarkdownHTML.srcSchemes) else {
                return alt.isEmpty ? nil : style.apply(InlineRun(text: alt))
            }
            var run = style.apply(InlineRun(text: alt, image: src))
            var e = run.extras ?? InlineExtras()
            func pixels(_ value: String?) -> Double? {
                guard let value = value?.trimmingCharacters(in: .whitespaces), !value.hasSuffix("%") else { return nil }
                // 400 digits parse as infinity, which would reach the layout as NaN.
                return Double(value.prefix { $0.isNumber || $0 == "." }).flatMap { $0 > 0 ? min($0, 10_000) : nil }
            }
            e.imageWidth = pixels(a["width"])
            e.imageHeight = pixels(a["height"])
            if e != InlineExtras() { run.extras = e }
            return run
        }

        /// The `img` inside, with the first `source` for each color scheme as its dark or light image (markdownHast.ts:122-145).
        private func picture(_ element: Element, style: HTMLStyle, depth: Int) -> [Piece] {
            var dark: URL?, light: URL?
            for case .element(let source) in element.children where source.name == "source" {
                guard let media = source.attributes["media"]?.lowercased(),
                      let set = source.attributes["srcset"]?.split(whereSeparator: { " \t\n\r\u{0C}".contains($0) }).first,
                      let url = MarkdownHTML.safeURL(String(set).replacing(/,+$/, with: ""), schemes: MarkdownHTML.srcSchemes) else { continue }
                if media.contains("prefers-color-scheme") && media.contains("dark") { if dark == nil { dark = url } }
                else if media.contains("prefers-color-scheme") && media.contains("light") { if light == nil { light = url } }
            }
            return pieces(element.children, style: style, depth: depth).map { piece in
                guard case .run(var run) = piece, run.image != nil, dark != nil || light != nil else { return piece }
                var e = run.extras ?? InlineExtras()
                e.darkImage = dark
                e.lightImage = light
                run.extras = e
                return .run(run)
            }
        }

        private func list(_ element: Element, ordered: Bool, style: HTMLStyle, depth: Int) -> MarkdownBlock {
            var items: [MarkdownListItem] = []
            // Clamped so `start + items.count` can't overflow.
            let written = Int(element.attributes["start"]?.trimmingCharacters(in: .whitespaces) ?? "") ?? 1
            let start = ordered ? min(max(written, Int(Int32.min)), Int(Int32.max)) : 1
            for child in element.children {
                if case .element(let item) = child, item.name == "li", item.markdown == nil {
                    let blocks = group(pieces(item.children, style: style, depth: depth + 1), mode: .paragraph)
                    items.append(MarkdownListItem(task: nil, blocks: blocks, number: ordered ? start + items.count : nil))
                } else {
                    let blocks = group(pieces([child], style: style, depth: depth + 1), mode: .paragraph)
                    guard !blocks.isEmpty else { continue }
                    if items.isEmpty { items.append(MarkdownListItem(task: nil, blocks: blocks, number: ordered ? start : nil)) }
                    else { items[items.count - 1].blocks += blocks }
                }
            }
            return .list(MarkdownList(ordered: ordered, start: start, items: items))
        }

        private func details(_ element: Element, style: HTMLStyle, depth: Int) -> MarkdownBlock {
            var summary: [InlineRun]?
            var rest: [MarkdownHTML.Child] = []
            for child in element.children {
                if summary == nil, case .element(let e) = child, e.name == "summary", e.markdown == nil {
                    summary = inline(pieces(e.children, style: style, depth: depth + 1))
                } else {
                    rest.append(child)
                }
            }
            // T3's fallback title (MarkdownDetails.tsx:44-47).
            let title = summary.flatMap { $0.isEmpty ? nil : $0 } ?? [InlineRun(text: "Details")]
            let blocks = group(pieces(rest, style: style, depth: depth + 1), mode: .anonymous)
            return .container(MarkdownContainer(kind: .details(summary: title, open: element.attributes["open"] != nil), blocks: blocks))
        }

        private func table(_ element: Element, style: HTMLStyle, depth: Int) -> MarkdownBlock? {
            typealias Cell = (runs: [InlineRun], align: MarkdownTable.Alignment, header: Bool)
            // Rows by section: thead, tbody and implicit rows, tfoot. A browser draws the footer last wherever it is written (#44731).
            var sections: [[[Cell]]] = [[], [], []]
            // A merged cell fills the columns and rows it spans with empty cells, so values stay under their headers
            // as T3's copy puts them (#52427, #45056).
            // ponytail: spans are copied, not drawn merged; draw them merged if a reply's table looks wrong
            var spanned: [Int: Int] = [:]
            func row(_ tr: Element) -> [Cell] {
                var out: [Cell] = []
                func fill() {
                    while let left = spanned[out.count], left > 0 {
                        spanned[out.count] = left - 1
                        out.append(([], .none, false))
                    }
                }
                for case .element(let cell) in tr.children where cell.name == "td" || cell.name == "th" {
                    fill()
                    guard out.count < 100 else { break }
                    let align: MarkdownTable.Alignment = switch cell.attributes["align"]?.lowercased() {
                    case "center": .center
                    case "right": .right
                    case "left": .left
                    default: .none
                    }
                    func span(_ name: String, _ most: Int) -> Int {
                        min(most, max(1, cell.attributes[name].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1))
                    }
                    let columns = span("colspan", 100 - out.count), rows = span("rowspan", 1000)
                    out.append((inline(pieces(cell.children, style: style, depth: depth + 2)), align, cell.name == "th"))
                    out += Array(repeating: ([], .none, false), count: columns - 1)
                    if rows > 1 { for c in out.count - columns..<out.count { spanned[c] = rows - 1 } }
                }
                fill()
                return out
            }
            func collect(_ parent: Element, section: Int) {
                for case .element(let child) in parent.children {
                    switch child.name {
                    case "tr": sections[section].append(row(child))
                    case "thead": spanned = [:]; collect(child, section: 0)
                    case "tbody": spanned = [:]; collect(child, section: 1)
                    case "tfoot": spanned = [:]; collect(child, section: 2)
                    default: break
                    }
                }
            }
            collect(element, section: 1)
            // ponytail: a table without a header row draws its first row as the header; add a headerless table if replies need it
            var rows = sections.flatMap { $0 }
            guard !rows.isEmpty else { return nil }
            let header = rows.removeFirst()
            // ponytail: 100 columns, so one wide row and many short ones can't pad out to millions of cells; raise it if a reply needs more
            let columns = min(100, max(1, ([header] + rows).map(\.count).max() ?? 1))
            let alignments = (0..<columns).map { c in c < header.count ? header[c].align : .none }
            func cells(_ r: [(runs: [InlineRun], align: MarkdownTable.Alignment, header: Bool)]) -> [[InlineRun]] {
                (0..<columns).map { c in c < r.count ? r[c].runs : [] }
            }
            return .table(MarkdownTable(alignments: alignments, header: cells(header), rows: rows.map(cells)))
        }

        private func pre(_ element: Element) -> MarkdownBlock {
            var language = "text"
            func text(_ children: [MarkdownHTML.Child]) -> String {
                children.map { child -> String in
                    switch child {
                    case .text(let run, _): return run.text
                    case .element(let e):
                        if e.name == "code", let cls = e.attributes["class"], let lang = cls.split(separator: " ").first(where: { $0.hasPrefix("language-") && $0.count > 9 }) {
                            language = String(lang.dropFirst(9))
                        }
                        if e.name == "br" { return "\n" }
                        return e.name == "script" ? "" : text(e.children)
                    case .block(let b): return b.plainText
                    }
                }.joined()
            }
            var code = text(element.children)
            // The parser drops a newline right after `<pre>`.
            if code.hasPrefix("\n") { code.removeFirst() }
            if code.hasSuffix("\n") { code.removeLast() }
            return .code(language: language, title: nil, code: code)
        }
    }

    /// Runs without the white space a block's start and end, and a line's ends, drop.
    static func trimmedRuns(_ runs: [InlineRun]) -> [InlineRun] {
        var out: [InlineRun] = []
        for var run in runs {
            let atLineStart = out.last.map { $0.isBreak && $0.text == "\n" } ?? true
            if !run.code, !run.isBreak, run.math == nil, run.image == nil {
                if atLineStart || out.last.map({ !$0.code && $0.text.hasSuffix(" ") }) == true {
                    run.text = String(run.text.drop { $0 == " " })
                }
                if run.text.isEmpty, run.extras?.anchor == nil { continue }
            }
            if run.isBreak, run.text == "\n", let last = out.last, !last.code, last.math == nil, last.image == nil, last.text.hasSuffix(" ") {
                out[out.count - 1].text = String(last.text.dropLast())
            }
            out.append(run)
        }
        // A trailing `<br>` adds no line, as in Blink.
        while let last = out.last, last.isBreak || (!last.code && last.math == nil && last.image == nil && last.extras?.anchor == nil && last.text.allSatisfy { $0 == " " }) {
            out.removeLast()
        }
        if let last = out.last, !last.code, last.math == nil, last.image == nil, !last.isBreak, last.text.hasSuffix(" ") {
            out[out.count - 1].text = String(last.text.dropLast())
        }
        return out
    }

    /// A line starting with up to nine digits and `.` or `)`, after indentation and quote markers.
    static func mayHaveOrderedList(_ text: Substring) -> Bool {
        var atLineStart = true, digits = 0
        for c in text.utf8 {
            if c == UInt8(ascii: "\n") { atLineStart = true; digits = 0; continue }
            guard atLineStart else { continue }
            if c >= 48 && c <= 57 { digits += 1; if digits > 9 { atLineStart = false }; continue }
            if digits > 0 { if c == UInt8(ascii: ".") || c == UInt8(ascii: ")") { return true }; atLineStart = false; continue }
            if c != UInt8(ascii: " ") && c != UInt8(ascii: "\t") && c != UInt8(ascii: ">") { atLineStart = false }
        }
        return false
    }

    /// `.user-message-markdown ol { list-style-type: decimal }` (4928 index.css): nested lists count in digits too.
    private static func decimalLists(_ block: MarkdownBlock) -> MarkdownBlock {
        switch block {
        case .list(var list):
            if list.ordered { list.decimal = true }
            list.items = list.items.map { var item = $0; item.blocks = item.blocks.map(decimalLists); return item }
            return .list(list)
        case .blockquote(let children): return .blockquote(children.map(decimalLists))
        case .alert(let kind, let children): return .alert(kind, children.map(decimalLists))
        default: return block
        }
    }

    /// `remarkKeepWindowsPaths` (834f0e3a1b, shared/src/markdownPipeline.ts:258-300): CommonMark reads the `\.` in
    /// `C:\me\.t3` as an escape, but every backslash in a drive path is a separator. An escape whose text since the
    /// last whitespace ends in an unfinished drive path (`C:`, `C:\Users\me`, `C:/work`) gets an escaped backslash in
    /// front, so it renders as written. Code spans and fences keep their text.
    // ponytail: indented code blocks are scanned like prose, so `C:\x\.y` in one shows a doubled backslash; skip them
    // here too if an agent's indented code shows it.
    static func keepingWindowsPathEscapes(_ text: Substring) -> Substring {
        // Only a drive letter after a non-word character, followed by `:\` or `:/`, can make the pass change
        // anything. Most replies hold none, so one byte scan skips the copy and the pass (URLs like `https://` don't count).
        func isWord(_ c: UInt8) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
        func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        var w0: UInt8 = 32, w1: UInt8 = 32, w2: UInt8 = 32
        var drive = false
        for c in text.utf8 {
            if w2 == UInt8(ascii: ":"), c == UInt8(ascii: "\\") || c == UInt8(ascii: "/"), isLetter(w1), !isWord(w0) { drive = true; break }
            w0 = w1; w1 = w2; w2 = c
        }
        guard drive else { return text }
        let b = Array(text.utf8)
        func isPunct(_ c: UInt8) -> Bool { (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126) }
        // `UNFINISHED_DRIVE_PATH`, /(?:^|\W)[A-Za-z]:(?:[\\/]\S*)?$/, over a run with no whitespace.
        func unfinishedDrive(_ from: Int, _ to: Int) -> Bool {
            var p = from
            while p + 1 < to {
                if isLetter(b[p]), b[p + 1] == UInt8(ascii: ":"), p == from || !isWord(b[p - 1]),
                   p + 2 == to || b[p + 2] == UInt8(ascii: "\\") || b[p + 2] == UInt8(ascii: "/") { return true }
                p += 1
            }
            return false
        }
        func run(_ i: Int, _ c: UInt8) -> Int { var j = i; while j < b.count, b[j] == c { j += 1 }; return j - i }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + 8)
        var i = 0, token = 0, lineStart = true, changed = false
        var fence: (char: UInt8, length: Int)?
        while i < b.count {
            if lineStart {
                let lineEnd = b[i...].firstIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? b.count
                var j = i
                while j < lineEnd, j - i < 3, b[j] == UInt8(ascii: " ") { j += 1 }
                let c = j < lineEnd ? b[j] : 0
                let marker = c == UInt8(ascii: "`") || c == UInt8(ascii: "~") ? run(j, c) : 0
                if let open = fence {
                    if c == open.char, marker >= open.length,
                       b[(j + marker)..<lineEnd].allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { fence = nil }
                    out += b[i..<lineEnd]; i = lineEnd; token = i; continue
                }
                if marker >= 3 {
                    fence = (c, marker)
                    out += b[i..<lineEnd]; i = lineEnd; token = i; continue
                }
                lineStart = false
            }
            let c = b[i]
            if c == UInt8(ascii: "\n") { out.append(c); i += 1; token = i; lineStart = true; continue }
            if c == 32 || c == 9 || c == 13 { out.append(c); i += 1; token = i; continue }
            if c == UInt8(ascii: "`") {
                // A code span runs to the next backtick run of the same length; it starts a new text node after it.
                let r = run(i, c)
                var k = i + r
                var close: Int?
                while k < b.count {
                    if b[k] == c { let n = run(k, c); if n == r { close = k; break }; k += n } else { k += 1 }
                }
                let end = close.map { $0 + r } ?? i + r
                out += b[i..<end]; i = end; token = i
                continue
            }
            if c == UInt8(ascii: "\\"), i + 1 < b.count, isPunct(b[i + 1]) {
                if unfinishedDrive(token, i) { out += [UInt8(ascii: "\\"), UInt8(ascii: "\\")]; changed = true }
                out += [c, b[i + 1]]; i += 2
                continue
            }
            out.append(c); i += 1
        }
        return changed ? Substring(decoding: out, as: UTF8.self) : text
    }

    /// `remarkEndAutolinksAtScriptPunctuation` (4928 shared/src/markdownPipeline.ts:467-657, #35267, #36779): a bare URL
    /// that is ASCII up to a Chinese, Japanese or Arabic punctuation mark ends there, with any emphasis delimiters before the mark
    /// closing around it. Foundation's parser would run the URL on or not link it at all, so the URL is written as an
    /// explicit autolink (`<http://…>`, or `[www.…](http://www.…)`) before parsing. Code spans, fences, link labels and
    /// destinations stay as typed, and Unicode earlier in the URL keeps the mark in it, as T3 does.
    static func endingBareURLsAtCJKPunctuation(_ text: Substring) -> Substring {
        // A mark's first bytes (CJK E3 80 or EF BC to BF, Arabic D8 8C, D8 9B, D8 9F or DB 94) and a scheme or `www.`
        // must both be there; most text skips here.
        var lead = false, previous: UInt8 = 0
        for c in text.utf8 {
            if (previous == 0xE3 && c == 0x80) || (previous == 0xEF && c >= 0xBC)
                || (previous == 0xD8 && (c == 0x8C || c == 0x9B || c == 0x9F)) || (previous == 0xDB && c == 0x94) { lead = true; break }
            previous = c
        }
        guard lead, text.contains("://") || text.contains("www.") else { return text }
        let b = Array(text.utf8)
        func run(_ i: Int, _ c: UInt8) -> Int { var j = i; while j < b.count, b[j] == c { j += 1 }; return j - i }
        func isWord(_ c: UInt8) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c >= 0x80 }
        func isLetter(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func starts(_ i: Int, _ prefix: String) -> Bool {
            let p = Array(prefix.utf8)
            guard i + p.count <= b.count else { return false }
            for k in 0..<p.count where b[i + k] | 0x20 != p[k] { return false }
            return true
        }
        /// The length of a CJK punctuation mark or symbol, or an Arabic comma, semicolon, question mark or full stop at `i`, or 0.
        func cjkMark(_ i: Int) -> Int {
            if i >= 0, i + 1 < b.count, (b[i] == 0xD8 && [0x8C, 0x9B, 0x9F].contains(b[i + 1])) || (b[i] == 0xDB && b[i + 1] == 0x94) { return 2 }
            guard i >= 0, i + 2 < b.count, (b[i] == 0xE3 && b[i + 1] == 0x80) || (b[i] == 0xEF && b[i + 1] >= 0xBC) else { return 0 }
            let value = (UInt32(b[i] & 0x0F) << 12) | (UInt32(b[i + 1] & 0x3F) << 6) | UInt32(b[i + 2] & 0x3F)
            guard let scalar = Unicode.Scalar(value) else { return 0 }
            switch scalar.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
                 .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: return 3
            default: return 0
            }
        }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + 16)
        var i = 0, lineStart = true, depth = 0, changed = false
        var fence: (char: UInt8, length: Int)?
        while i < b.count {
            if lineStart {
                let lineEnd = b[i...].firstIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? b.count
                var j = i
                while j < lineEnd, j - i < 3, b[j] == UInt8(ascii: " ") { j += 1 }
                let c = j < lineEnd ? b[j] : 0
                let marker = c == UInt8(ascii: "`") || c == UInt8(ascii: "~") ? run(j, c) : 0
                if let open = fence {
                    if c == open.char, marker >= open.length,
                       b[(j + marker)..<lineEnd].allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { fence = nil }
                    out += b[i..<lineEnd]; i = lineEnd; continue
                }
                if marker >= 3 { fence = (c, marker); out += b[i..<lineEnd]; i = lineEnd; continue }
                // Four spaces of indent outside a list read as code; the URL inside stays.
                if lineEnd - i >= 4, b[i..<(i + 4)].allSatisfy({ $0 == 32 }) { out += b[i..<lineEnd]; i = lineEnd; continue }
                lineStart = false
            }
            let c = b[i]
            if c == UInt8(ascii: "\n") { out.append(c); i += 1; lineStart = true; continue }
            if c == UInt8(ascii: "\\"), i + 1 < b.count { out += [c, b[i + 1]]; i += 2; continue }
            if c == UInt8(ascii: "`") {
                let r = run(i, c)
                var k = i + r
                var close: Int?
                while k < b.count {
                    if b[k] == c { let n = run(k, c); if n == r { close = k; break }; k += n } else { k += 1 }
                }
                let end = close.map { $0 + r } ?? i + r
                out += b[i..<end]; i = end
                continue
            }
            if c == UInt8(ascii: "<"), let close = b[i...].firstIndex(where: { $0 == UInt8(ascii: ">") || $0 == 32 || $0 == 10 }),
               b[close] == UInt8(ascii: ">") {
                out += b[i...close]; i = close + 1; continue
            }
            if c == UInt8(ascii: "[") { depth += 1 }
            if c == UInt8(ascii: "]") {
                depth = max(0, depth - 1)
                if i + 1 < b.count, b[i + 1] == UInt8(ascii: "(") {
                    // A link destination runs to its balanced `)`.
                    var k = i + 2, parens = 1
                    while k < b.count, parens > 0 {
                        if b[k] == UInt8(ascii: "\\") { k += 2; continue }
                        if b[k] == UInt8(ascii: "(") { parens += 1 } else if b[k] == UInt8(ascii: ")") { parens -= 1 }
                        k += 1
                    }
                    let end = min(k, b.count)
                    out += b[i..<end]; i = end; continue
                }
            }
            let www = starts(i, "www.")
            // micromark's `previousProtocol` blocks only an ASCII letter before a scheme, so `见https://` links;
            // `www.` needs a word boundary (`previousWww`).
            let hasScheme = !www && (starts(i, "http://") || starts(i, "https://"))
            let opens = i == 0 || (hasScheme ? !isLetter(b[i - 1]) : !isWord(b[i - 1]) || cjkMark(i - 3) == 3 || cjkMark(i - 2) == 2)
            if depth == 0, www || hasScheme, opens {
                var j = i
                while j < b.count, b[j] >= 0x21, b[j] <= 0x7E, b[j] != UInt8(ascii: "<"), b[j] != UInt8(ascii: ">") { j += 1 }
                if cjkMark(j) > 0 {
                    // GFM's trailing punctuation leaves the link; `_` and `~` only when they close emphasis opened
                    // just before the URL (`~~url~~。`), since remark keeps them otherwise (#27794).
                    var opener = Set<UInt8>()
                    var o = i - 1
                    while o >= 0, [UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~")].contains(b[o]) { opener.insert(b[o]); o -= 1 }
                    var end = j
                    while end > i {
                        let last = b[end - 1]
                        if "?!.,:;*'\"".utf8.contains(last) || ((last == UInt8(ascii: "_") || last == UInt8(ascii: "~")) && opener.contains(last)) {
                            end -= 1
                        } else if last == UInt8(ascii: ")"),
                                  b[i..<end].filter({ $0 == UInt8(ascii: ")") }).count > b[i..<end].filter({ $0 == UInt8(ascii: "(") }).count {
                            end -= 1
                        } else { break }
                    }
                    let url = b[i..<end]
                    let scheme = www ? 4 : (b[i + 4] == UInt8(ascii: ":") ? 7 : 8)
                    if url.count > scheme, !url[(i + scheme)...].contains(where: { $0 == UInt8(ascii: "\\") }) {
                        if www {
                            out.append(UInt8(ascii: "["))
                            for byte in url {
                                if "*_~[]".utf8.contains(byte) { out.append(UInt8(ascii: "\\")) }
                                out.append(byte)
                            }
                            out += Array("](http://".utf8) + url + [UInt8(ascii: ")")]
                        } else {
                            out += [UInt8(ascii: "<")] + url + [UInt8(ascii: ">")]
                        }
                        changed = true
                        out += b[end..<j]; i = j
                        continue
                    }
                }
                out += b[i..<j]; i = j
                continue
            }
            out.append(c); i += 1
        }
        return changed ? Substring(decoding: out, as: UTF8.self) : text
    }

    /// `CHAT_USER_MARKDOWN_REMARK_PLUGINS` (4928 shared/src/markdownPipeline.ts, #35859): sent messages turn GFM's
    /// single-tilde strikethrough off, since people type paths like `~/a` and `(~/b`; `~~double~~` still strikes.
    /// A lone `~` outside code is escaped before parsing. Text without one skips after a byte scan.
    static func keepingSingleTildes(_ text: Substring) -> Substring {
        let tilde = UInt8(ascii: "~")
        var previous: UInt8 = 0, lone = false
        var it = text.utf8.makeIterator()
        var current = it.next()
        while let c = current {
            let next = it.next()
            if c == tilde, previous != tilde, next != tilde, previous != UInt8(ascii: "\\") { lone = true; break }
            previous = c; current = next
        }
        guard lone else { return text }
        let b = Array(text.utf8)
        func run(_ i: Int, _ c: UInt8) -> Int { var j = i; while j < b.count, b[j] == c { j += 1 }; return j - i }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + 8)
        var i = 0, lineStart = true, changed = false
        var fence: (char: UInt8, length: Int)?
        while i < b.count {
            if lineStart {
                let lineEnd = b[i...].firstIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? b.count
                var j = i
                while j < lineEnd, j - i < 3, b[j] == UInt8(ascii: " ") { j += 1 }
                let c = j < lineEnd ? b[j] : 0
                let marker = c == UInt8(ascii: "`") || c == tilde ? run(j, c) : 0
                if let open = fence {
                    if c == open.char, marker >= open.length,
                       b[(j + marker)..<lineEnd].allSatisfy({ $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) { fence = nil }
                    out += b[i..<lineEnd]; i = lineEnd; continue
                }
                if marker >= 3 { fence = (c, marker); out += b[i..<lineEnd]; i = lineEnd; continue }
                if lineEnd - i >= 4, b[i..<(i + 4)].allSatisfy({ $0 == 32 }) { out += b[i..<lineEnd]; i = lineEnd; continue }
                lineStart = false
            }
            let c = b[i]
            if c == UInt8(ascii: "\n") { out.append(c); i += 1; lineStart = true; continue }
            if c == UInt8(ascii: "\\"), i + 1 < b.count { out += [c, b[i + 1]]; i += 2; continue }
            if c == UInt8(ascii: "`") {
                let r = run(i, c)
                var k = i + r
                var close: Int?
                while k < b.count {
                    if b[k] == c { let n = run(k, c); if n == r { close = k; break }; k += n } else { k += 1 }
                }
                let end = close.map { $0 + r } ?? i + r
                out += b[i..<end]; i = end
                continue
            }
            if c == tilde {
                let r = run(i, c)
                if r == 1 { out += [UInt8(ascii: "\\"), tilde]; changed = true } else { out += b[i..<(i + r)] }
                i += r
                continue
            }
            out.append(c); i += 1
        }
        return changed ? Substring(decoding: out, as: UTF8.self) : text
    }

    /// False only when no list can be loose: no blank line follows a list marker line and comes before
    /// another marker or an indented line. A blank line followed by anything else ends the list (CommonMark).
    /// True for some text that has no loose list (a fenced `- ` line, `* * *`), which only costs the slower parse.
    static func mayHaveLooseList(_ text: Substring) -> Bool {
        var inList = false, blankInList = false
        var lineStart = text.utf8.startIndex
        let end = text.utf8.endIndex
        while lineStart < end {
            let newline = text.utf8[lineStart...].firstIndex(of: UInt8(ascii: "\n")) ?? end
            let line = text.utf8[lineStart..<newline]
            // Blockquote markers count as indentation, so a loose list inside a quote is still caught.
            let body = line.drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: ">") }
            if body.allSatisfy({ $0 == UInt8(ascii: "\r") }) {
                if inList { blankInList = true }
            } else {
                let marker = isListMarker(body)
                if blankInList {
                    if marker || body.startIndex != line.startIndex { return true }
                    inList = false
                    blankInList = false
                }
                if marker { inList = true }
            }
            lineStart = newline < end ? text.utf8.index(after: newline) : end
        }
        return false
    }

    /// `-`, `+`, `*` or 1 to 9 digits and `.` or `)`, then whitespace or the line's end.
    private static func isListMarker(_ body: Substring.UTF8View.SubSequence) -> Bool {
        var i = body.startIndex
        guard i < body.endIndex else { return false }
        let first = body[i]
        if first == UInt8(ascii: "-") || first == UInt8(ascii: "+") || first == UInt8(ascii: "*") {
            i = body.index(after: i)
        } else {
            var digits = 0
            while i < body.endIndex, body[i] >= UInt8(ascii: "0"), body[i] <= UInt8(ascii: "9") { digits += 1; i = body.index(after: i) }
            guard (1...9).contains(digits), i < body.endIndex, body[i] == UInt8(ascii: ".") || body[i] == UInt8(ascii: ")") else { return false }
            i = body.index(after: i)
        }
        return i == body.endIndex || [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r")].contains(body[i])
    }

    // MARK: Streaming

    /// A parse that the next, longer text of a streaming answer extends instead of starting over.
    /// `stable` is the start of `text` whose blocks (`stableBlocks`) no later text can change.
    public struct Incremental: Sendable {
        public let text: String
        public let document: MarkdownDocument
        let preservesLineBreaks: Bool
        let math: Bool
        let stable: Substring
        let stableBlocks: [MarkdownBlock]
    }

    /// Parses `markdown` like `init(parsing:)`, reusing `previous` when `markdown` starts with its
    /// stable part: only the text after it is parsed, so a token costs the size of the last few
    /// blocks, not the whole answer. The result always equals a full parse (`MarkdownIncrementalTests`).
    public static func parse(_ markdown: String, preservesLineBreaks: Bool = false, math: Bool = false, extending previous: Incremental?) -> Incremental {
        guard canSplit(markdown) else {
            let document = MarkdownDocument(parsing: markdown, preservesLineBreaks: preservesLineBreaks, math: math)
            return Incremental(text: markdown, document: document, preservesLineBreaks: preservesLineBreaks, math: math, stable: "", stableBlocks: [])
        }
        var start = markdown.startIndex
        var stableBlocks: [MarkdownBlock] = []
        if let previous, previous.preservesLineBreaks == preservesLineBreaks, previous.math == math, !previous.stable.isEmpty,
           markdown.utf8.starts(with: previous.stable.utf8) {
            start = markdown.utf8.index(markdown.startIndex, offsetBy: previous.stable.utf8.count)
            stableBlocks = previous.stableBlocks
        }
        if let cut = stableCut(markdown[start...], math: math), cut > start {
            stableBlocks += parseBlocks(markdown[start..<cut], preservesLineBreaks: preservesLineBreaks, math: math)
            start = cut
        }
        let tail = parseBlocks(markdown[start...], preservesLineBreaks: preservesLineBreaks, math: math)
        // Heading ids count the headings before them, so they go on the whole reply, not the cached stable blocks.
        var blocks = stableBlocks + tail
        if MarkdownFragments.mayLinkFragments(markdown) { blocks = MarkdownFragments.applyHeadingIDs(blocks) }
        return Incremental(text: markdown, document: MarkdownDocument(blocks: blocks), preservesLineBreaks: preservesLineBreaks, math: math,
                           stable: markdown[..<start], stableBlocks: stableBlocks)
    }

    private static let containerTags = ["details", "div", "table", "dl", "ul", "ol", "blockquote", "section", "center", "summary", "p",
                                        "h1", "h2", "h3", "h4", "h5", "h6", "li", "dd", "dt", "tr", "td", "th", "picture", "ruby"]
    private static func isNameByte(_ c: UInt8) -> Bool { (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x2D }

    /// Link reference definitions and footnotes resolve across blocks, and HTML blocks of CommonMark
    /// types 1 to 5 run over blank lines: text with any of them always parses whole.
    static func canSplit(_ text: String) -> Bool {
        // One pass over the bytes: Foundation's case-insensitive search cost more than the parse it saves.
        let bytes = Array(text.utf8)
        func lower(_ i: Int) -> UInt8 { i < bytes.count ? bytes[i] | 0x20 : 0 }
        func word(_ i: Int, _ w: String) -> Bool { w.utf8.enumerated().allSatisfy { lower(i + $0.offset) == $0.element } }
        for i in bytes.indices {
            switch bytes[i] {
            case UInt8(ascii: "]"):
                if i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: ":") { return false }
            case UInt8(ascii: "<"):
                guard i + 1 < bytes.count else { break }
                let next = bytes[i + 1]
                if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") { return false }
                if word(i + 1, "pre") || word(i + 1, "script") || word(i + 1, "style") || word(i + 1, "textarea") { return false }
                // A raw container opened in one block holds the blocks after it (`<details>` around Markdown), so a stable
                // block before its end isn't final. Other tags (`Vec<T>`, `<br>`) close within their block.
                if Self.containerTags.contains(where: { tag in word(i + 1, tag) && !isNameByte(lower(i + 1 + tag.utf8.count)) }) { return false }
            default: break
            }
        }
        return true
    }

    /// The start of the last line in `text` before which the blocks are final: it follows a blank
    /// line outside any fenced code, and starts at column 0 with a character that opens a new
    /// top-level block and can't continue a list or a quote (no list marker, digit, `>` or indent).
    /// Fences follow CommonMark, as the full parse does: an opener indented 0 to 3 spaces, a closer of the same
    /// character, at least as long, indented 0 to 3 spaces, alone on its line. A line indented 4 or more is content.
    /// With `math`, a `$$` or `\[` display block runs over blank lines too, so no cut falls inside an open one.
    static func stableCut(_ text: Substring, math: Bool = false) -> String.Index? {
        var cut: String.Index?
        var openFence: (marker: Character, length: Int, indent: Int)?
        var openMath: MarkdownMathScanner.OpenFlow?
        var previousBlank = false
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let newline = text[lineStart...].firstIndex(of: "\n")
            let line = text[lineStart..<(newline ?? text.endIndex)]
            // A line left of an indented fence may end the list item holding it, which isn't tracked, so nothing
            // after it is final (markdownStreamBlocks.ts:22-23 at 4928, #28285).
            if let open = openFence, open.indent > 0, line.prefix(open.indent).contains(where: { $0 != " " && $0 != "\t" }) { break }
            if openFence == nil, openMath == nil, previousBlank, lineStart > text.startIndex, let first = line.first, startsTopLevelBlock(first, line) {
                cut = lineStart
            }
            guard let newline else { break }
            if math, openFence == nil, let flow = openMath ?? MarkdownMathScanner.flowOpener(line) {
                openMath = openMath == nil || MarkdownMathScanner.flowContinues(line, flow) ? flow : nil
                previousBlank = false
                lineStart = text.index(after: newline)
                continue
            }
            let indent = line.prefix { $0 == " " }.count
            let body = line.dropFirst(indent)
            if indent <= 3, let mark = body.first, mark == "`" || mark == "~" {
                let length = body.prefix { $0 == mark }.count
                if length >= 3 {
                    if let open = openFence {
                        if mark == open.marker, length >= open.length,
                           body.dropFirst(length).allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) {
                            openFence = nil
                        }
                    } else if mark == "~" || !body.dropFirst(length).contains("`") {
                        openFence = (mark, length, indent)
                    }
                }
            }
            previousBlank = openFence == nil && line.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
            lineStart = text.index(after: newline)
        }
        return cut
    }

    private static func startsTopLevelBlock(_ first: Character, _ line: Substring) -> Bool {
        if first.isLetter || "#`~|![".contains(first) { return true }
        // `**Bold**` or `__x__` opens a paragraph; `* ` and `*x` may be a list item or a rule.
        if first == "*" || first == "_" { return line.dropFirst().first == first && line.dropFirst(2).first.map { $0 != first && $0 != " " } == true }
        return false
    }

    // MARK: Tree to blocks

    private static func blocks(from node: Node) -> [MarkdownBlock] {
        switch node.kind {
        case .paragraph:
            let runs = breakingAroundImageLines(BareFilePaths.linking(keepingBareLinkTails(node.runs)))
            if runs.contains(where: { $0.math?.display == true }) { return splittingDisplayMath(runs) }
            if let image = standaloneImage(runs) { return [image] }
            return runs.isEmpty ? [] : [.paragraph(runs)]
        case .header(let level):
            return [.heading(level: level, BareFilePaths.linking(keepingBareLinkTails(node.runs)))]
        case .orderedList, .unorderedList:
            var items = node.children.compactMap(\.node).map(listItem(from:))
            if case .orderedList = node.kind {
                for (i, child) in node.children.compactMap(\.node).enumerated() {
                    if case .listItem(let ordinal) = child.kind { items[i].number = ordinal }
                }
            }
            let start = node.children.compactMap(\.node).first.flatMap { item -> Int? in
                if case .listItem(let ordinal) = item.kind { return ordinal }
                return nil
            } ?? 1
            let ordered: Bool = { if case .orderedList = node.kind { return true }; return false }()
            return [.list(MarkdownList(ordered: ordered, start: start, items: items, loose: node.loose))]
        case .blockQuote:
            var children = containedBlocks(node)
            if let kind = alertKind(&children) { return [.alert(kind, children)] }
            return [.blockquote(children)]
        case .codeBlock(let info):
            var code = node.runs.map(\.text).joined()
            if code.hasSuffix("\n") { code.removeLast() }
            let (language, title) = parseFenceInfo(info)
            return [.code(language: language, title: title, code: code)]
        case .math(let formula):
            return [.math(formula)]
        case .mathFence:
            var tex = node.runs.map(\.text).joined()
            if tex.hasSuffix("\n") { tex.removeLast() }
            return [.math(MarkdownMath(tex: tex, display: true))]
        case .thematicBreak:
            return [.rule]
        case .table(let alignments):
            var header: [[InlineRun]] = Array(repeating: [], count: alignments.count)
            var rows: [[[InlineRun]]] = []
            for row in node.children.compactMap(\.node) {
                var cells: [[InlineRun]] = Array(repeating: [], count: alignments.count)
                for cell in row.children.compactMap(\.node) {
                    if case .tableCell(let column) = cell.kind, column < cells.count { cells[column] = BareFilePaths.linking(cell.runs) }
                }
                if case .tableHeaderRow = row.kind { header = cells } else { rows.append(cells) }
            }
            return [.table(MarkdownTable(alignments: alignments, header: header, rows: rows))]
        case .listItem, .tableHeaderRow, .tableRow, .tableCell, .root, .other:
            return containedBlocks(node)
        }
    }

    /// A container's blocks in source order. Text straight under a container has no block of its own:
    /// Foundation hands over a raw HTML block that way (`.blockHTML`, no paragraph), and dropping it left a
    /// subagent prompt that opens with `<task>` as an empty bubble. T3 shows raw HTML as text (react-markdown's
    /// `skipHtml={false}`, ChatMarkdown.tsx:3372, and user messages never parse it, MessagesTimeline.tsx:4593)
    /// with HTML's whitespace collapsing, so the loose text becomes one paragraph.
    private static func containedBlocks(_ node: Node) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var loose = String.UnicodeScalarView()
        var gap = false
        func flush() {
            if !loose.isEmpty { out.append(.paragraph([InlineRun(text: String(loose))])) }
            loose = String.UnicodeScalarView()
            gap = false
        }
        for child in node.children {
            switch child {
            case .node(let n):
                flush()
                out += blocks(from: n)
            case .blocks(let b):
                flush()
                out += b
            case .run(let run):
                for scalar in run.text.unicodeScalars {
                    if [" ", "\t", "\n", "\r", "\u{0C}"].contains(scalar) { gap = !loose.isEmpty; continue }
                    if gap { loose.append(" "); gap = false }
                    loose.append(scalar)
                }
                gap = !loose.isEmpty
            }
        }
        flush()
        return out
    }

    /// GFM's literal autolink drops trailing `_` and `~` (`https://x.com/name_` links `name`); remark keeps them since
    /// 4928 (shared/markdownPipeline.ts, #27794). A bare link whose next text starts with them before a space, an end
    /// or closing punctuation takes them back.
    static func keepingBareLinkTails(_ runs: [InlineRun]) -> [InlineRun] {
        guard runs.count > 1, runs.contains(where: { $0.link != nil }) else { return runs }
        var out = runs
        var i = 0
        while i + 1 < out.count {
            defer { i += 1 }
            guard let url = out[i].link, out[i].text == url.absoluteString, !out[i].code,
                  out[i + 1].link == nil, !out[i + 1].code, out[i + 1].image == nil else { continue }
            let next = out[i + 1].text
            let tail = next.prefix { $0 == "_" || $0 == "~" }
            guard !tail.isEmpty else { continue }
            let after = next.dropFirst(tail.count).first
            guard after == nil || after!.isWhitespace || ".,;:!?)".contains(after!),
                  let extended = URL(string: url.absoluteString + tail) else { continue }
            out[i].text += tail
            out[i].link = extended
            out[i + 1].text.removeFirst(tail.count)
            if out[i + 1].text.isEmpty { out.remove(at: i + 1) }
        }
        return out
    }

    private static func listItem(from node: Node) -> MarkdownListItem {
        var blocks = containedBlocks(node)
        // GFM task item: the first paragraph starts with "[ ] " or "[x] ".
        var task: Bool?
        if case .paragraph(var runs)? = blocks.first, let first = runs.first, !first.code {
            for (marker, checked) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where first.text.hasPrefix(marker) {
                runs[0].text.removeFirst(marker.count)
                if runs[0].text.isEmpty { runs.removeFirst() }
                blocks[0] = .paragraph(runs)
                task = checked
                break
            }
        }
        return MarkdownListItem(task: task, blocks: blocks)
    }

    /// `remarkAssistantInsights` (4928 shared/src/markdownPipeline.ts:759-835, #22239): an assistant's
    /// `★ Insight ───` line opens a quote that a `───` line at the same indent closes. The quote is marked as an
    /// insight alert. Code fences inside or outside never open or close one, and quotes outside never open one.
    /// Text without the marker comes back as is after one byte search.
    /// Lists protect an opening line too, as T3's parsed list ranges do: a marker line, its indented or lazy lines,
    /// and blank lines until an unindented line follows one.
    // ponytail: a code span over several lines (`` `a`` then ``b` ``) does not protect its lines; track paragraph backticks if one ever holds a marker
    public static func rewritingInsights(_ text: String) -> String {
        let found = text.utf8.withContiguousStorageIfAvailable { bytes in
            insightMarker.withUnsafeBufferPointer { memmem(bytes.baseAddress, bytes.count, $0.baseAddress, $0.count) != nil }
        } ?? text.contains("★ Insight")
        guard found else { return text }
        var out: [Substring] = []
        var indent: Substring?
        var fence: (char: Character, count: Int)?
        var opened = false
        var inList = false, afterBlank = false, comment = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let value = line.hasSuffix("\r") ? line.dropLast() : line
            let lead = value.prefix { $0 == " " }
            var body = value.dropFirst(lead.count)
            if indent == nil, fence == nil {
                let blank = body.allSatisfy { $0 == " " || $0 == "\t" }
                let item = lead.count <= 3 ? listItemContent(body) : nil
                if let item { inList = true; body = item }
                else if inList, !blank, lead.isEmpty, afterBlank { inList = false }
                afterBlank = blank
            }
            // An HTML comment block hides an opener with it, so it opens nothing (6360 wordsHast.ts, #46710).
            if comment || (indent == nil && fence == nil && lead.count <= 3 && body.hasPrefix("<!--")) {
                comment = !(comment ? body : body.dropFirst(4)).contains("-->")
                out.append(line)
                continue
            }
            let blocked = fence != nil || (indent == nil && (inList || lead.count <= 3 && body.hasPrefix(">")))
            if lead.count <= 3, let mark = body.first, mark == "`" || mark == "~" {
                let run = body.prefix { $0 == mark }.count
                if let open = fence {
                    if mark == open.char, run >= open.count, body.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                } else if run >= 3, !(mark == "`" && body.dropFirst(run).contains("`")) {
                    fence = (mark, run)
                }
            }
            if indent == nil, !blocked, lead.count <= 3, body.first == "★" || body.first == "`",
               let match = value.wholeMatch(of: insightOpening) {
                indent = match.output.1
                opened = true
                out.append("> [!\(MarkdownAlertKind.insight.rawValue)]")
            } else if let open = indent, !blocked, lead.count <= 3, body.first == "─" || body.first == "`",
                      let match = value.wholeMatch(of: insightClosing), match.output.1 == open {
                indent = nil
                inList = false
                out.append("")
            } else if indent != nil {
                out.append("> " + line)
            } else {
                out.append(line)
            }
        }
        return opened ? out.joined(separator: "\n") : text
    }
    /// The text after a list item's marker (`-`, `*`, `+`, `1.` or `1)` and a space or the line's end), or nil.
    private static func listItemContent(_ body: Substring) -> Substring? {
        var rest = body
        if let first = rest.first, "-*+".contains(first) { rest = rest.dropFirst() }
        else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let mark = rest.dropFirst(digits.count).first, mark == "." || mark == ")" else { return nil }
            rest = rest.dropFirst(digits.count + 1)
        }
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        return rest.drop { $0 == " " || $0 == "\t" }
    }
    private static let insightMarker = Array("★ Insight".utf8)
    nonisolated(unsafe) private static let insightOpening = /( {0,3})(`?)★ Insight[ \t]+─{3,}\2[ \t]*/
    nonisolated(unsafe) private static let insightClosing = /( {0,3})(`?)─{3,}\2[ \t]*/

    /// T3's remark plugin: a quote whose first line is exactly `[!KIND]` (case-insensitive), one of GitHub's five.
    private static func alertKind(_ children: inout [MarkdownBlock]) -> MarkdownAlertKind? {
        guard case .paragraph(var runs)? = children.first, let first = runs.first, !first.code else { return nil }
        let trimmed = first.text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"), trimmed.hasSuffix("]"),
              let kind = MarkdownAlertKind(rawValue: trimmed.dropFirst(2).dropLast().lowercased()) else { return nil }
        // The marker must end its line: alone in the paragraph, or followed by a line break.
        runs.removeFirst()
        if let next = runs.first {
            guard next.text == "\n" || next.text == " " && next.isBreak else { return nil }
            runs.removeFirst()
        }
        if runs.isEmpty { children.removeFirst() } else { children[0] = .paragraph(runs) }
        return kind
    }

    /// `remarkBreakAroundImageLines` (e27a03e94d, shared/src/markdownPipeline.ts): an image alone on its source line
    /// keeps that line, so a `**Palette**` label above a screenshot no longer puts the image beside it. The soft
    /// breaks around it become line breaks; prose and inline badges still wrap.
    static func breakingAroundImageLines(_ runs: [InlineRun]) -> [InlineRun] {
        guard runs.contains(where: { $0.image != nil }) else { return runs }
        var out = runs
        var i = 0
        while i < runs.count {
            guard let image = runs[i].image else { i += 1; continue }
            // An alt with markup arrives as several runs of one image.
            var end = i + 1
            while end < runs.count, runs[end].image == image, !runs[end].isBreak { end += 1 }
            let before = i > 0 ? runs[i - 1] : nil, after = end < runs.count ? runs[end] : nil
            if before?.isBreak ?? true, after?.isBreak ?? true {
                if before != nil { out[i - 1].text = "\n" }
                if after != nil { out[end].text = "\n" }
            }
            i = end
        }
        return out
    }

    /// T3 renders `$$…$$` and `\[…\]` in display style even mid-sentence (`markdownMathRanges`); here such a
    /// formula takes a block of its own between the paragraph's text before and after it.
    private static func splittingDisplayMath(_ runs: [InlineRun]) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var piece: [InlineRun] = []
        func trimmable(_ run: InlineRun) -> Bool { run.math == nil && run.image == nil && !run.code }
        func flush() {
            while let first = piece.first, trimmable(first) {
                let text = first.text.drop(while: \.isWhitespace)
                if text.isEmpty { piece.removeFirst() } else { piece[0].text = String(text); break }
            }
            while let last = piece.last, trimmable(last) {
                var text = Substring(last.text)
                while text.last?.isWhitespace == true { text.removeLast() }
                if text.isEmpty { piece.removeLast() } else { piece[piece.count - 1].text = String(text); break }
            }
            if !piece.isEmpty { out.append(standaloneImage(piece) ?? .paragraph(piece)) }
            piece = []
        }
        for run in runs {
            if let math = run.math, math.display { flush(); out.append(.math(math)) } else { piece.append(run) }
        }
        flush()
        return out
    }

    private static func standaloneImage(_ runs: [InlineRun]) -> MarkdownBlock? {
        let content = runs.filter { !$0.text.allSatisfy(\.isWhitespace) || $0.image != nil }
        // A linked picture stays in the line, which keeps its link.
        guard content.count == 1, content[0].link == nil, let image = content[0].image else { return nil }
        return .image(alt: content[0].text, url: image)
    }

    /// `python title="x.py"` gives ("python", "x.py"). T3 also takes `file=` and `filename=`.
    static func parseFenceInfo(_ info: String?) -> (language: String, title: String?) {
        let info = (info ?? "").trimmingCharacters(in: .whitespaces)
        let language = info.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        var title: String?
        // The regex compiles on every call; most fences carry no attribute.
        if info.contains("="), let match = info.firstMatch(of: /(?:^|\s)(?:title|file(?:name)?)=(?:"([^"]+)"|'([^']+)'|(\S+))/.ignoresCase()) {
            title = (match.1 ?? match.2 ?? match.3).map(String.init)
        }
        // T3 renders `gitignore` with the ini grammar; plain fences are `text`.
        let resolved = language.isEmpty ? "text" : language
        return (resolved, title)
    }
}

extension MarkdownBlock {
    /// What a screen reader reads: the text without markup, one line per block.
    var plainText: String {
        func runs(_ r: [InlineRun]) -> String { r.map { $0.image != nil && $0.text.isEmpty ? "image" : $0.threadLinkText() }.joined() }
        switch self {
        case .paragraph(let r), .heading(_, let r): return runs(r)
        case .list(let list):
            return list.items.enumerated().map { i, item in
                let mark = item.task.map { $0 ? "checked, " : "unchecked, " } ?? (list.ordered ? "\(item.number ?? list.start + i). " : "")
                return mark + item.blocks.map(\.plainText).joined(separator: "\n")
            }.joined(separator: "\n")
        case .blockquote(let blocks), .alert(_, let blocks): return blocks.map(\.plainText).joined(separator: "\n")
        case .code(_, let title, let code): return [title, code].compactMap { $0 }.joined(separator: "\n")
        case .table(let t): return ([t.header] + t.rows).map { $0.map(runs).joined(separator: ", ") }.joined(separator: "\n")
        case .rule: return ""
        case .image(let alt, _): return alt.isEmpty ? "image" : alt
        // 5258's formula is an SVG with role img labelled with its TeX (wordsHast.ts:873-892).
        case .math(let math): return math.tex.trimmingCharacters(in: .whitespacesAndNewlines)
        case .container(let c):
            let inner = c.blocks.map(\.plainText).filter { !$0.isEmpty }
            switch c.kind {
            // A closed `details` reads its summary only; the hidden heading names the footnotes.
            case .details(let summary, let open): return ([runs(summary)] + (open ? inner : [])).joined(separator: "\n")
            case .footnotes: return (["Footnotes"] + inner).joined(separator: "\n")
            case .align, .plain, .image: return inner.joined(separator: "\n")
            }
        }
    }
}

public indirect enum MarkdownBlock: Sendable, Equatable {
    case paragraph([InlineRun])
    case heading(level: Int, [InlineRun])
    case list(MarkdownList)
    case blockquote([MarkdownBlock])
    case alert(MarkdownAlertKind, [MarkdownBlock])
    case code(language: String, title: String?, code: String)
    case table(MarkdownTable)
    case rule
    /// A paragraph holding only an image. Inline images stay in the paragraph as alt text.
    case image(alt: String, url: URL)
    /// A display formula: `$$…$$` or `\[…\]` (alone or split out of its paragraph) or a closed ```` ```math ```` fence,
    /// parsed only while "Render math" is on (T3's `mathRenderingEnabled`).
    case math(MarkdownMath)
    /// Raw HTML's `details`, aligned `div`s, inline content outside a paragraph, and the footnotes section.
    case container(MarkdownContainer)
}

/// One TeX formula, as T3's `remark-math` reads it (shared/src/markdownMath.ts).
public struct MarkdownMath: Sendable, Equatable, Hashable {
    /// The TeX between the delimiters, as `node.value`.
    public var tex: String
    /// Display style: `$$…$$`, `\[…\]` or a math fence. Inline `$…$` and `\(…\)` are not.
    public var display: Bool

    public init(tex: String, display: Bool) { self.tex = tex; self.display = display }

    /// What copying the formula puts on the pasteboard, as T3's `data-markdown-copy` (wordsHast.ts:873-892 at 5258).
    public var copySource: String {
        let t = tex.trimmingCharacters(in: .whitespacesAndNewlines)
        return display ? "\\[\n\(t)\n\\]" : "\\(\(t)\\)"
    }
}

public struct MarkdownList: Sendable, Equatable {
    public var ordered: Bool
    public var start: Int
    public var items: [MarkdownListItem]
    /// Sent messages draw every ordered level in digits.
    public var decimal = false
    /// CommonMark's loose list: a blank line between two items or between two blocks of one item.
    /// react-markdown then wraps every item's text in a `<p>` with its margins.
    public var loose = false
}

public struct MarkdownListItem: Sendable, Equatable {
    /// nil for a plain item, else whether the task box is checked.
    public var task: Bool?
    public var blocks: [MarkdownBlock]
    /// An ordered item's number: CommonMark's count from the first marker, or in a sent message the number written on it.
    public var number: Int?
    public init(task: Bool?, blocks: [MarkdownBlock], number: Int? = nil) { self.task = task; self.blocks = blocks; self.number = number }
}

public struct MarkdownTable: Sendable, Equatable {
    public enum Alignment: Sendable, Equatable { case none, left, center, right }
    public var alignments: [Alignment]
    public var header: [[InlineRun]]
    public var rows: [[[InlineRun]]]
}

public enum MarkdownAlertKind: String, Sendable, CaseIterable {
    case note, tip, important, warning, caution
    /// A Claude `★ Insight` block (`remarkAssistantInsights`). Its marker holds a private-use character, so no
    /// written `[!...]` quote turns into one; only `MarkdownDocument.rewritingInsights` writes it.
    case insight = "\u{F8FF}insight"
}

/// A run of text with one inline style.
public struct InlineRun: Sendable, Equatable {
    /// Autolinks carry ids, never a stale title (shared/src/threadLinks.ts:110-150, 3814).
    func threadLinkText(title: (String) -> String? = { _ in nil }) -> String {
        guard let link, let ref = ThreadLink(href: link.absoluteString) else { return text }
        if let live = title(ref.lookupKey), !live.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return live }
        return text.hasPrefix("t3-thread://") ? "Thread no longer available" : text
    }
    public var text: String
    public var bold = false
    public var italic = false
    public var strikethrough = false
    public var skillLabel: String?
    public var skill: ServerProviderSkill?
    public var code = false
    public var link: URL?
    public var image: URL?
    /// A soft or hard break; `text` is a space or "\n".
    public var isBreak = false
    /// An inline formula; `text` holds its copy source.
    public var math: MarkdownMath?
    /// Raw HTML as the parser handed it over (`inlineHTML` or `blockHTML`): `text` is markup, read by `MarkdownHTML`.
    var html = false
    /// What raw HTML and footnotes add. Plain Markdown leaves it nil, so a run stays as small as before.
    public var extras: InlineExtras? {
        get { extrasRef?.value }
        set { extrasRef = newValue.map(InlineExtrasRef.init) }
    }
    private var extrasRef: InlineExtrasRef?

    public init(text: String, bold: Bool = false, italic: Bool = false, strikethrough: Bool = false, code: Bool = false,
                link: URL? = nil, image: URL? = nil, isBreak: Bool = false) {
        self.text = text; self.bold = bold; self.italic = italic; self.strikethrough = strikethrough
        self.code = code; self.link = link; self.image = image; self.isBreak = isBreak
    }
}

/// Inline styles only raw HTML and footnotes give (Tailwind preflight's `sub`, `sup`, `kbd` and `ins`).
public struct InlineExtras: Sendable, Hashable {
    public var sub = false
    public var sup = false
    /// `kbd`, `samp` and `tt`: the monospace font at the text's size, without inline code's box.
    public var kbd = false
    public var underline = false
    /// An element id here (`user-content-…`), which a `#fragment` link scrolls to.
    public var anchor: String?
    /// A footnote call or back link (`a[data-footnote-ref]`, index.css:2360-2370).
    public var footnote = false
    /// Text inside a raw `<a>`, which already belongs to a link, so a bare path in it stays text (markdownPipeline.ts, 09f27413eb).
    var inAnchor = false
    /// An HTML checkbox (`<input type=checkbox>`, always disabled), checked or not.
    public var checkbox: Bool?
    /// An `<img>`'s `width` and `height` in CSS pixels.
    public var imageWidth: Double?
    public var imageHeight: Double?
    /// A `<picture>`'s `prefers-color-scheme` sources (markdownHast.ts:122-145).
    public var darkImage: URL?
    public var lightImage: URL?
    public init() {}
}

final class InlineExtrasRef: Sendable, Equatable {
    let value: InlineExtras
    init(_ value: InlineExtras) { self.value = value }
    static func == (a: InlineExtrasRef, b: InlineExtrasRef) -> Bool { a === b || a.value == b.value }
}

/// A raw HTML container with no Markdown equivalent.
public struct MarkdownContainer: Sendable, Equatable {
    /// The same container with `runs` applied to its summary and `blocks` to its content, for passes that rewrite runs.
    public func mapping(runs: ([InlineRun]) -> [InlineRun], blocks: (MarkdownBlock) -> MarkdownBlock) -> MarkdownContainer {
        var copy = self
        if case .details(let summary, let open) = kind { copy.kind = .details(summary: runs(summary), open: open) }
        copy.blocks = self.blocks.map(blocks)
        return copy
    }
    /// The summary's runs, then every block's, for passes that only read.
    public var summaryRuns: [InlineRun] { if case .details(let summary, _) = kind { return summary }; return [] }

    public enum Kind: Sendable, Equatable {
        /// `<details>` (MarkdownDetails.tsx): the summary row, then the blocks while open.
        case details(summary: [InlineRun], open: Bool)
        /// `align` on a `div` or `p` (Chromium's `text-align: -webkit-center` and friends).
        case align(MarkdownTable.Alignment)
        /// Inline content outside any `<p>` (an anonymous block box): no paragraph margins.
        case plain
        /// GFM's `<section data-footnotes>` with its hidden "Footnotes" heading.
        case footnotes
        /// A raw `<img>` alone on its line with a `width` or `height`, or a `<picture>`'s color scheme sources, around its `.image`.
        case image(width: Double?, height: Double?, dark: URL?, light: URL?)
    }
    public var kind: Kind
    public var blocks: [MarkdownBlock]
    public init(kind: Kind, blocks: [MarkdownBlock]) { self.kind = kind; self.blocks = blocks }
}

// MARK: - Presentation intents to a tree

/// Rebuilds the block tree from the flat runs: each run lists its enclosing blocks innermost first,
/// with an identity per block, so a run joins the open block with the same identity or opens a new one.
private struct TreeBuilder {
    var root = Node(kind: .root, identity: -1)
    /// The formulas `MarkdownMathScanner` hid from the parser.
    var math: MarkdownMathScanner.Placeholders?
    /// A run was raw HTML: the tree goes through `MarkdownHTML`, as T3 parses HTML only when present (`rehypeRawWhenPresent`).
    var sawHTML = false

    /// Apple's parser passes thousands of nested quotes on, and every pass over the tree recurses. Text nested deeper than
    /// `MarkdownHTML.maxDepth` quotes and lists stays in the deepest one kept.
    private static func capped(_ path: [(Node.Kind, Int)]) -> [(Node.Kind, Int)] {
        guard path.count > MarkdownHTML.maxDepth else { return path }
        let containers = path.prefix { if case .blockQuote = $0.0 { return true }; return $0.0.isList || $0.0.isListItem }.count
        var kept = min(containers, MarkdownHTML.maxDepth)
        // A list holds only items, so one cut off from its item goes too.
        if kept < containers, path[kept - 1].0.isList { kept -= 1 }
        return Array(path[..<kept] + path[containers...])
    }

    /// `link`: the run of the link whose label `run` was parsed from; it has the place in the document and the address.
    mutating func append(text: String, run: AttributedString.Runs.Run, in link: AttributedString.Runs.Run? = nil, preservesLineBreaks: Bool) {
        let path = Self.capped(((link ?? run).presentationIntent?.components ?? []).reversed().map { (Node.kind($0.kind, math: math), $0.identity) })
        var inline = InlineRun(text: text)
        let lines = (link ?? run).markdownSourcePosition.map { $0.startLine...max($0.startLine, $0.endLine) }
        if let i = run.inlinePresentationIntent {
            inline.bold = i.contains(.stronglyEmphasized)
            inline.italic = i.contains(.emphasized)
            inline.strikethrough = i.contains(.strikethrough)
            inline.code = i.contains(.code)
            if i.contains(.lineBreak) { inline.text = "\n"; inline.isBreak = true }
            if i.contains(.softBreak) { inline.text = preservesLineBreaks ? "\n" : " "; inline.isBreak = true }
            if i.contains(.inlineHTML) || i.contains(.blockHTML) { inline.html = true; sawHTML = true }
        }
        inline.link = (link ?? run).link
        inline.image = run.imageURL
        if let pieces = math?.pieces(of: text) {
            // An inline formula keeps no style of the text around it.
            for piece in pieces {
                var part = piece.math == nil ? inline : InlineRun(text: piece.text)
                part.text = piece.text
                part.math = piece.math
                root.insert(part, lines: lines, along: path[...])
            }
            return
        }
        root.insert(inline, lines: lines, along: path[...])
    }
}

private struct Node {
    enum Kind {
        case root, paragraph, header(Int), orderedList, unorderedList, listItem(Int), blockQuote
        case codeBlock(String?), thematicBreak, table([MarkdownTable.Alignment]), tableHeaderRow, tableRow, tableCell(Int), other
        /// A display formula's placeholder fence, and a closed ```` ```math ```` fence whose code is the TeX.
        case math(MarkdownMath), mathFence
        var isList: Bool { switch self { case .orderedList, .unorderedList: true; default: false } }
        var isListItem: Bool { if case .listItem = self { return true }; return false }
    }
    /// `blocks`: what raw HTML inside the node became.
    enum Child { case node(Node), run(InlineRun), blocks([MarkdownBlock]); var node: Node? { if case .node(let n) = self { return n }; return nil } }

    var kind: Kind
    var identity: Int
    var children: [Child] = []
    /// The source lines the node's text spans, nil when it has none.
    var lines: ClosedRange<Int>?
    var loose = false

    /// Sets `loose` on every list with a blank source line between two items or between two blocks of one item.
    /// `keepOrderedListNumbers` (4928 shared/markdownOrderedListNumbers.ts:22-41): an ordered item keeps the number
    /// written on its first line, and the next item counts on from it.
    mutating func keepWrittenNumbers(lines: [Substring]) {
        if case .orderedList = kind {
            for index in children.indices {
                guard case .node(var item) = children[index], case .listItem = item.kind,
                      let line = item.lines?.lowerBound, line >= 1, line <= lines.count else { continue }
                let body = lines[line - 1].drop { $0 == " " || $0 == "\t" || $0 == ">" }
                let digits = body.prefix { $0.isASCII && $0.isNumber }
                if (1...9).contains(digits.count), let mark = body.dropFirst(digits.count).first, mark == "." || mark == ")", let n = Int(digits) {
                    item.kind = .listItem(n)
                    children[index] = .node(item)
                }
            }
        }
        for index in children.indices {
            if case .node(var child) = children[index] {
                child.keepWrittenNumbers(lines: lines)
                children[index] = .node(child)
            }
        }
    }

    /// Apple's parser reads GFM's `---` as left, as `:---` is. A column whose delimiter starts without a colon is
    /// unaligned, so Copy as Markdown writes an explicit `:---` back as written (markdown-clipboard.ts, #53316).
    /// `lines` nil means no delimiter row has a colon.
    mutating func markUnalignedColumns(lines: [Substring]?) {
        if case .table(var alignments) = kind {
            if let lines {
                // The header row is the table's first line (1-based), so the delimiter row sits at that index 0-based.
                if let delimiter = self.lines?.lowerBound, lines.indices.contains(delimiter) {
                    var row = lines[delimiter].drop { $0 == " " || $0 == "\t" || $0 == ">" }
                    if row.first == "|" { row = row.dropFirst() }
                    for (column, cell) in row.split(separator: "|", omittingEmptySubsequences: false).enumerated() where column < alignments.count {
                        if alignments[column] == .left, cell.first(where: { $0 != " " && $0 != "\t" }) != ":" { alignments[column] = .none }
                    }
                }
            } else {
                alignments = alignments.map { $0 == .left ? .none : $0 }
            }
            kind = .table(alignments)
        }
        for index in children.indices {
            if case .node(var child) = children[index] {
                child.markUnalignedColumns(lines: lines)
                children[index] = .node(child)
            }
        }
    }

    mutating func markLooseLists(blank: Set<Int>) {
        func gap(_ a: ClosedRange<Int>?, _ b: ClosedRange<Int>?) -> Bool {
            guard let a, let b, b.lowerBound > a.upperBound + 1 else { return false }
            return (a.upperBound + 1..<b.lowerBound).contains { blank.contains($0) }
        }
        func blankBetween(_ nodes: [Node]) -> Bool { zip(nodes, nodes.dropFirst()).contains { gap($0.lines, $1.lines) } }
        switch kind {
        case .orderedList, .unorderedList:
            let items = children.compactMap(\.node)
            loose = blankBetween(items) || items.contains { blankBetween($0.children.compactMap(\.node)) }
        default: break
        }
        for index in children.indices {
            if case .node(var child) = children[index] {
                child.markLooseLists(blank: blank)
                children[index] = .node(child)
            }
        }
    }

    var runs: [InlineRun] {
        children.flatMap { child -> [InlineRun] in
            switch child {
            case .run(let r): [r]
            case .node(let n): n.runs
            case .blocks: []
            }
        }
    }

    mutating func insert(_ run: InlineRun, lines l: ClosedRange<Int>?, along path: ArraySlice<(Kind, Int)>) {
        if let l { lines = lines.map { min($0.lowerBound, l.lowerBound)...max($0.upperBound, l.upperBound) } ?? l }
        // The last child comes out of the array before it changes, so its text and children are
        // uniquely referenced and grow in place. Changing a copy while the array still held the
        // original copied them on every run: quadratic, 67 ms for a 22 KB reply of short lines.
        guard let (kind, identity) = path.first else {
            // Merge with the previous run when the style matches, so a paragraph is a few runs, not one per token.
            if case .run(var last)? = children.last, last.sameStyle(as: run), !run.isBreak, !last.isBreak {
                children.removeLast()
                last.text += run.text
                children.append(.run(last))
            } else {
                children.append(.run(run))
            }
            return
        }
        if case .node(var last)? = children.last, last.identity == identity {
            children.removeLast()
            last.insert(run, lines: l, along: path.dropFirst())
            children.append(.node(last))
        } else {
            var node = Node(kind: kind, identity: identity)
            node.insert(run, lines: l, along: path.dropFirst())
            children.append(.node(node))
        }
    }

    static func kind(_ k: PresentationIntent.Kind, math: MarkdownMathScanner.Placeholders?) -> Kind {
        if case .codeBlock(let hint) = k, let fence = math?.fence(hint) { return fence.map { .math($0) } ?? .mathFence }
        return switch k {
        case .paragraph: .paragraph
        case .header(let level): .header(level)
        case .orderedList: .orderedList
        case .unorderedList: .unorderedList
        case .listItem(let ordinal): .listItem(ordinal)
        case .blockQuote: .blockQuote
        case .codeBlock(let hint): .codeBlock(hint)
        case .thematicBreak: .thematicBreak
        case .table(let columns): .table(columns.map {
            switch $0.alignment {
            case .left: .left
            case .center: .center
            case .right: .right
            @unknown default: .none
            }
        })
        case .tableHeaderRow: .tableHeaderRow
        case .tableRow: .tableRow
        case .tableCell(let column): .tableCell(column)
        @unknown default: .other
        }
    }
}

private extension InlineRun {
    func sameStyle(as other: InlineRun) -> Bool {
        bold == other.bold && italic == other.italic && strikethrough == other.strikethrough && code == other.code
            && link == other.link && image == other.image && math == nil && other.math == nil && html == other.html && extras == other.extras
    }
}
