import Foundation

/// Raw HTML in an assistant reply, as T3 renders it: Words parses the Markdown with its raw HTML as an HTML parser
/// would, then `sanitizeChatHast` keeps hast-util-sanitize 5's GitHub schema (6316 markdown/wordsHast.ts:1563-1625,
/// shared/src/markdownHast.ts:225-266). Here the Markdown's blocks become elements in one HTML tree, so a raw
/// `<details>` holds the Markdown paragraphs after it and a list item's end closes the `<div>` left open inside it.
/// User messages never come here: T3 escapes their HTML (`parseRawHtml={false}`, TimelineUserMessageRow.tsx:1503).
enum MarkdownHTML {
    /// Elements nest at most this deep; deeper start tags are dropped and their text joins the parent.
    static let maxDepth = 32
    /// Tokens past this many render as nothing more, so a hostile reply can't grow the tree without end.
    static let maxTokens = 40_000

    // MARK: Tree

    final class Element {
        let name: String
        var attributes: [String: String]
        /// The Markdown node this element stands for (an index into the caller's list), nil for raw HTML.
        let markdown: Int?
        var children: [Child] = []
        init(_ name: String, attributes: [String: String] = [:], markdown: Int? = nil) {
            self.name = name; self.attributes = attributes; self.markdown = markdown
        }
    }

    enum Child {
        case element(Element)
        /// Text: a Markdown run with its styles, or raw HTML text (`raw`), whose white space collapses.
        case text(InlineRun, raw: Bool)
        /// A Markdown block that holds no raw HTML (code, a formula, a rule), placed whole.
        case block(MarkdownBlock)
    }

    enum Token {
        /// `source` is the tag as written, kept for a bare `<a>` that may show as text.
        case start(String, [String: String], markdown: Int?, source: String = "")
        case end(String)
        case text(InlineRun, raw: Bool)
        case block(MarkdownBlock)
    }

    // MARK: Tokenizer

    /// The elements whose content is text up to their end tag (the tokenizer's RAWTEXT, RCDATA and PLAINTEXT states).
    static let rawTextElements: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "plaintext"]

    /// Splits raw HTML into tokens. `rawText` carries an open `<style>` or `<script>` from one raw run to the next.
    /// Comments, doctypes and processing instructions make no token.
    static func tokenize(_ html: String, rawText: inout String?, into out: inout [Token]) {
        let b = Array(html.utf8)
        var i = 0
        var textStart = 0
        func flushText(_ end: Int) {
            guard end > textStart, let s = String(bytes: b[textStart..<end], encoding: .utf8) else { return }
            out.append(.text(InlineRun(text: decodeReferences(s)), raw: true))
        }
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
        func isAlpha(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }
        func lower(_ s: ArraySlice<UInt8>) -> String { String(decoding: s.map { $0 >= 0x41 && $0 <= 0x5A ? $0 | 0x20 : $0 }, as: UTF8.self) }
        while i < b.count {
            if let open = rawText {
                // Text up to `</name` followed by a space, `/` or `>`; PLAINTEXT never ends.
                var j = i
                var found = -1
                if open != "plaintext" {
                    let name = Array(open.utf8)
                    while j + 1 < b.count {
                        if b[j] == 0x3C, b[j + 1] == 0x2F, j + 2 + name.count <= b.count,
                           lower(b[(j + 2)..<(j + 2 + name.count)]) == open,
                           j + 2 + name.count == b.count || isSpace(b[j + 2 + name.count]) || b[j + 2 + name.count] == 0x2F || b[j + 2 + name.count] == 0x3E {
                            found = j; break
                        }
                        j += 1
                    }
                }
                let end = found < 0 ? b.count : found
                textStart = i
                flushText(end)
                if found < 0 { return }
                rawText = nil
                i = found
                textStart = i
                continue
            }
            guard b[i] == 0x3C, i + 1 < b.count else { i += 1; continue }
            let next = b[i + 1]
            if next == 0x21 || next == 0x3F {
                // `<!--…-->`, `<!doctype …>`, `<!…>` and `<?…>`: nothing renders.
                flushText(i)
                if next == 0x21, i + 3 < b.count, b[i + 2] == 0x2D, b[i + 3] == 0x2D {
                    var j = i + 4
                    // `<!-->` and `<!--->` end at once.
                    if j < b.count, b[j] == 0x3E { i = j + 1; textStart = i; continue }
                    if j + 1 < b.count, b[j] == 0x2D, b[j + 1] == 0x3E { i = j + 2; textStart = i; continue }
                    var end = b.count
                    while j + 2 < b.count {
                        if b[j] == 0x2D, b[j + 1] == 0x2D, b[j + 2] == 0x3E { end = j + 3; break }
                        if j + 3 < b.count, b[j] == 0x2D, b[j + 1] == 0x2D, b[j + 2] == 0x21, b[j + 3] == 0x3E { end = j + 4; break }
                        j += 1
                    }
                    i = end
                } else {
                    var j = i + 2
                    while j < b.count, b[j] != 0x3E { j += 1 }
                    i = min(b.count, j + 1)
                }
                textStart = i
                continue
            }
            let closing = next == 0x2F
            let nameStart = closing ? i + 2 : i + 1
            guard nameStart < b.count, isAlpha(b[nameStart]) else { i += 1; continue }
            flushText(i)
            var j = nameStart
            while j < b.count, !isSpace(b[j]), b[j] != 0x2F, b[j] != 0x3E { j += 1 }
            let name = lower(b[nameStart..<j])
            var attributes: [String: String] = [:]
            // Attributes as the tokenizer reads them: a `/` or a quote's end separates them as a space does, and an
            // unquoted value runs to a space or `>`, `=` included.
            while j < b.count, b[j] != 0x3E {
                if isSpace(b[j]) || b[j] == 0x2F { j += 1; continue }
                let attrStart = j
                j += 1
                while j < b.count, !isSpace(b[j]), b[j] != 0x2F, b[j] != 0x3E, b[j] != 0x3D { j += 1 }
                let attr = lower(b[attrStart..<j])
                var k = j
                while k < b.count, isSpace(b[k]) { k += 1 }
                var value = ""
                if k < b.count, b[k] == 0x3D {
                    k += 1
                    while k < b.count, isSpace(b[k]) { k += 1 }
                    if k < b.count, b[k] == 0x22 || b[k] == 0x27 {
                        let quote = b[k]
                        let valueStart = k + 1
                        k = valueStart
                        while k < b.count, b[k] != quote { k += 1 }
                        value = String(decoding: b[valueStart..<min(k, b.count)], as: UTF8.self)
                        if k < b.count { k += 1 }
                    } else {
                        let valueStart = k
                        while k < b.count, !isSpace(b[k]), b[k] != 0x3E { k += 1 }
                        value = String(decoding: b[valueStart..<k], as: UTF8.self)
                    }
                    j = k
                }
                if attributes[attr] == nil { attributes[attr] = decodeReferences(value) }
            }
            // A tag cut off by the end of the text is dropped, as at the end of a document.
            guard j < b.count else { i = b.count; textStart = i; break }
            let tagStart = i
            i = j + 1
            textStart = i
            if closing {
                out.append(.end(name))
            } else {
                let source = name == "a" && attributes.isEmpty ? String(decoding: b[tagStart..<i], as: UTF8.self) : ""
                out.append(.start(name, attributes, markdown: nil, source: source))
                if rawTextElements.contains(name) { rawText = name }
            }
        }
        flushText(b.count)
    }

    static let namedReferences: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®",
        "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "times": "×", "divide": "÷", "deg": "°", "plusmn": "±", "larr": "←", "rarr": "→",
        "uarr": "↑", "darr": "↓", "harr": "↔", "laquo": "«", "raquo": "»", "sect": "§", "para": "¶", "euro": "€",
        "pound": "£", "yen": "¥", "cent": "¢", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}",
        "zwj": "\u{200D}", "zwnj": "\u{200C}", "shy": "\u{00AD}", "check": "✓", "star": "☆", "hearts": "♥",
    ]

    /// `&amp;`, `&#123;` and `&#x1F600;`; an unknown name stays as written.
    // ponytail: about 50 common named references, not HTML's 2,231; add the table if replies use rarer ones
    static func decodeReferences(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            let body = after.prefix { $0.isLetter || $0.isNumber || $0 == "#" }
            var replaced: String?
            if body.count <= 32, body.hasPrefix("#") {
                let digits = body.dropFirst()
                let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                if let value {
                    replaced = value == 0 || value > 0x10FFFF ? "\u{FFFD}" : String(Unicode.Scalar(value).map(Character.init) ?? "\u{FFFD}")
                }
            } else if let named = namedReferences[String(body)] {
                replaced = named
            }
            if let replaced {
                out += replaced
                var end = after.index(after.startIndex, offsetBy: body.count)
                if end < after.endIndex, after[end] == ";" { end = after.index(after: end) }
                rest = after[end...]
            } else {
                out += "&"
                rest = after
            }
        }
        return out + rest
    }

    // MARK: Tree construction

    /// HTML's special elements, which stop the "any other end tag" search.
    static let special: Set<String> = Set("""
        address applet area article aside base basefont bgsound blockquote body br button caption center col colgroup dd details dir div dl \
        dt embed fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html iframe img input keygen li \
        link listing main marquee menu meta nav noembed noframes noscript object ol p param plaintext pre script search section select source \
        style summary table tbody td template textarea tfoot th thead title tr track ul wbr xmp
        """.split(separator: " ").map(String.init))
    static let scopeBoundary: Set<String> = ["applet", "caption", "html", "table", "td", "th", "marquee", "object", "template", "#root"]
    static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "param", "keygen"]
    static let impliedEnd: Set<String> = ["dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc"]
    /// Start tags that close an open `<p>` (markdownPipeline.ts:178-183).
    static let closesParagraph: Set<String> = Set("""
        address article aside blockquote center details dialog dir div dl fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header \
        hgroup hr li listing main menu nav ol p plaintext pre search section summary table ul xmp dd dt
        """.split(separator: " ").map(String.init))
    static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    static let tableParts: Set<String> = ["tbody", "thead", "tfoot", "tr", "td", "th", "caption", "colgroup", "col"]
    static let blockEnds: Set<String> = Set("""
        address article aside blockquote button center details dialog dir div dl fieldset figcaption figure footer header hgroup listing \
        main menu nav ol pre search section summary ul
        """.split(separator: " ").map(String.init))

    /// HTML's "in body" insertion mode, cut down to what a sanitized reply can show: implied end tags for `p`, `li`,
    /// `dt`, `dd`, headings, ruby and table parts, stray table tags outside a table ignored, and end tags that match
    /// nothing open ignored. Misnested formatting closes at its end tag instead of running the adoption agency.
    // ponytail: no adoption agency or formatting reconstruction; `<b>a<p>b</b>c` keeps c bold. Port it if replies misnest formatting
    struct TreeBuilder {
        let root = Element("#root")
        private(set) var stack: [Element]
        private var tokens = 0

        init() { stack = [root] }

        private var current: Element { stack[stack.count - 1] }

        private func inScope(_ names: Set<String>, extra: Set<String> = []) -> Bool {
            for element in stack.reversed() {
                if names.contains(element.name) { return true }
                if MarkdownHTML.scopeBoundary.contains(element.name) || extra.contains(element.name) { return false }
            }
            return false
        }
        private func inTableScope(_ names: Set<String>) -> Bool {
            for element in stack.reversed() {
                if names.contains(element.name) { return true }
                if ["html", "table", "template", "#root"].contains(element.name) { return false }
            }
            return false
        }
        private mutating func generateImpliedEnds(except: String? = nil) {
            while stack.count > 1, MarkdownHTML.impliedEnd.contains(current.name), current.name != except { stack.removeLast() }
        }
        private mutating func popUntil(_ names: Set<String>) {
            while stack.count > 1 {
                let popped = stack.removeLast()
                if names.contains(popped.name) { return }
            }
        }
        private mutating func closeParagraph() {
            guard inScope(["p"], extra: ["button"]) else { return }
            generateImpliedEnds(except: "p")
            popUntil(["p"])
        }
        private mutating func append(_ child: Child) { current.children.append(child) }
        private mutating func push(_ element: Element) {
            append(.element(element))
            if stack.count <= MarkdownHTML.maxDepth { stack.append(element) }
        }

        mutating func feed(_ token: Token) {
            tokens += 1
            guard tokens <= MarkdownHTML.maxTokens else { return }
            switch token {
            case .text(let run, let raw):
                // Text straight inside a table's frame belongs in no cell: white space drops, the rest shows before the table.
                if ["table", "tbody", "thead", "tfoot", "tr", "colgroup"].contains(current.name) {
                    guard !run.text.allSatisfy(\.isWhitespace) else { return }
                    // ponytail: shows inside the table's frame, which `tableBlock` skips; foster-parent it before the table if replies need it
                }
                append(.text(run, raw: raw))
            case .block(let block):
                closeParagraph()
                append(.block(block))
            case .start(let name, let attributes, let markdown, let source):
                start(name, attributes, markdown: markdown, source: source)
            case .end("a"):
                endAnchor()
            case .end(let name):
                end(name)
            }
        }

        // MARK: Anchors (rehypePreserveBareAnchorPlaceholders, 6360 wordsHast.ts:205-410)
        // A bare `<a>` that never closes shows its tag as text. One that does close also closes the attributed
        // anchor it opened in (`nested`). An attributed `<a>` closes the attributed one opened before it, and the
        // bare anchors opened inside that one stay text.

        private struct OpenAnchor {
            let element: Element
            let parent: Element
            let source: String
            let nested: Bool
        }
        /// Open anchors in order; nil for an attributed one.
        private var anchors: [OpenAnchor?] = []
        /// Where `anchors` holds attributed ones, so finding the last isn't a scan.
        private var links: [Int] = []
        /// The attributed anchor opened last.
        private var link: Element?
        private var unclosed: [OpenAnchor] = []
        private var unclosedSource: [ObjectIdentifier: String] = [:]

        private mutating func popAnchor() -> OpenAnchor? {
            guard let anchor = anchors.popLast() else { return nil }
            if links.last == anchors.count { links.removeLast() }
            return anchor
        }

        private mutating func markUnclosed(_ anchor: OpenAnchor) {
            unclosed.append(anchor)
            unclosedSource[ObjectIdentifier(anchor.element)] = anchor.source
        }

        /// What an attributed anchor's start does first: the attributed anchor open before it ends, with the bare
        /// anchors inside it. A Markdown link, which renders as an anchor, does the same.
        mutating func closeLink() {
            guard let outer = links.popLast() else { return }
            for anchor in anchors[outer...] { if let anchor { markUnclosed(anchor) } }
            anchors.removeSubrange(outer...)
            if let link, let at = stack.firstIndex(where: { $0 === link }), at > 0 { stack.removeSubrange(at...) }
        }

        private mutating func endAnchor() {
            let anchor = popAnchor()
            end("a")
            guard let anchor, anchor.nested else { return }
            _ = popAnchor()
            guard let outer = stack.lastIndex(where: { $0.name == "a" }), outer > 0 else { return }
            stack.removeSubrange(outer...)
            if let at = anchor.parent.children.firstIndex(where: { if case .element(let e) = $0 { e === anchor.element } else { false } }) {
                anchor.parent.children.remove(at: at)
            }
            current.children.append(.element(anchor.element))
        }

        /// Turns the bare anchors that never closed into their tag's text followed by their content. One pass per
        /// outermost one, so a long chain moves each child once.
        mutating func finish() {
            for anchor in anchors { if let anchor { markUnclosed(anchor) } }
            anchors.removeAll()
            links.removeAll()
            for anchor in unclosed where unclosedSource[ObjectIdentifier(anchor.parent)] == nil {
                var flat: [Child] = [.text(InlineRun(text: anchor.source), raw: true)]
                var pending = Array(anchor.element.children.reversed())
                anchor.element.children = []
                while let node = pending.popLast() {
                    if case .element(let e) = node, let source = unclosedSource[ObjectIdentifier(e)] {
                        flat.append(.text(InlineRun(text: source), raw: true))
                        pending.append(contentsOf: e.children.reversed())
                        e.children = []
                    } else {
                        flat.append(node)
                    }
                }
                let siblings = anchor.parent.children
                guard let at = siblings.firstIndex(where: { if case .element(let e) = $0 { e === anchor.element } else { false } }) else { continue }
                anchor.parent.children = Array(siblings[..<at]) + flat + Array(siblings[(at + 1)...])
            }
            unclosed.removeAll()
            unclosedSource.removeAll()
        }

        private mutating func start(_ rawName: String, _ attributes: [String: String], markdown: Int?, source: String) {
            let name = rawName == "image" ? "img" : rawName
            let element = Element(name, attributes: attributes, markdown: markdown)
            switch name {
            case "html", "head", "body", "frameset":
                return
            case "td", "th":
                guard inTableScope(["table"]) else { return }
                popUntilTableContext(["tr"])
                if current.name != "tr" {
                    popUntilTableContext(["tbody", "thead", "tfoot"])
                    push(Element("tr"))
                }
                push(element)
            case "tr":
                guard inTableScope(["table"]) else { return }
                popUntilTableContext(["tbody", "thead", "tfoot"])
                push(element)
            case "tbody", "thead", "tfoot", "caption", "colgroup":
                guard inTableScope(["table"]) else { return }
                popUntilTableContext([])
                push(element)
            case "col":
                guard inTableScope(["table"]) else { return }
                if current.name != "colgroup" { popUntilTableContext([]) }
                append(.element(element))
            case "li":
                for open in stack.reversed() {
                    if open.name == "li" { generateImpliedEnds(except: "li"); popUntil(["li"]); break }
                    if MarkdownHTML.special.contains(open.name), !["address", "div", "p"].contains(open.name) { break }
                }
                closeParagraph()
                push(element)
            case "dd", "dt":
                for open in stack.reversed() {
                    if open.name == "dd" || open.name == "dt" { generateImpliedEnds(except: open.name); popUntil([open.name]); break }
                    if MarkdownHTML.special.contains(open.name), !["address", "div", "p"].contains(open.name) { break }
                }
                closeParagraph()
                push(element)
            case "a":
                let attributed = !attributes.isEmpty
                if attributed { closeLink() }
                let parent = current
                push(element)
                if attributed {
                    link = element
                    links.append(anchors.count)
                    anchors.append(nil)
                } else {
                    let nested = if case .some(.none) = anchors.last { true } else { false }
                    anchors.append(OpenAnchor(element: element, parent: parent, source: source, nested: nested))
                }
            case "rb", "rtc":
                if inScope(["ruby"]) { generateImpliedEnds() }
                push(element)
            case "rp", "rt":
                if inScope(["ruby"]) { generateImpliedEnds(except: "rtc") }
                push(element)
            case "table":
                closeParagraph()
                push(element)
            default:
                if MarkdownHTML.closesParagraph.contains(name) { closeParagraph() }
                if MarkdownHTML.headings.contains(name), MarkdownHTML.headings.contains(current.name) { stack.removeLast() }
                if MarkdownHTML.voidElements.contains(name) {
                    append(.element(element))
                } else {
                    push(element)
                }
            }
        }

        /// Pops cells, rows and sections until the current node is one of `names` or a table.
        private mutating func popUntilTableContext(_ names: Set<String>) {
            while stack.count > 1, !names.contains(current.name), current.name != "table" { stack.removeLast() }
        }

        private mutating func end(_ name: String) {
            switch name {
            case "p":
                if inScope(["p"], extra: ["button"]) { closeParagraph() } else { append(.element(Element("p"))) }
            case "br":
                append(.element(Element("br")))
            case "li":
                guard inScope(["li"], extra: ["ol", "ul"]) else { return }
                generateImpliedEnds(except: "li")
                popUntil(["li"])
            case "dd", "dt":
                guard inScope([name]) else { return }
                generateImpliedEnds(except: name)
                popUntil([name])
            case _ where MarkdownHTML.headings.contains(name):
                guard inScope(MarkdownHTML.headings) else { return }
                generateImpliedEnds()
                popUntil(MarkdownHTML.headings)
            case "table", "tbody", "thead", "tfoot", "tr", "td", "th", "caption", "colgroup":
                guard inTableScope([name]) else { return }
                generateImpliedEnds()
                popUntil([name])
            case "html", "body", "head":
                return
            case _ where MarkdownHTML.blockEnds.contains(name):
                guard inScope([name]) else { return }
                generateImpliedEnds()
                popUntil([name])
            default:
                for (index, open) in stack.enumerated().reversed() where index > 0 {
                    if open.name == name {
                        generateImpliedEnds(except: name)
                        stack.removeSubrange(index...)
                        return
                    }
                    if MarkdownHTML.special.contains(open.name) { return }
                }
            }
        }
    }

    // MARK: Sanitizing

    /// hast-util-sanitize 5's `defaultSchema.tagNames`. Other elements give way to their children; `script` goes whole.
    static let allowedTags: Set<String> = Set("""
        a b blockquote br code dd del details div dl dt em h1 h2 h3 h4 h5 h6 hr i img input ins kbd li ol p picture pre q rp rt \
        ruby s samp section source span strike strong sub summary sup table tbody td tfoot th thead tr tt ul var
        """.split(separator: " ").map(String.init))

    /// `href` schemes the chat keeps: the default schema's and T3's own (markdownHast.ts:250-262). Relative links stay.
    static let hrefSchemes: Set<String> = ["http", "https", "irc", "ircs", "mailto", "xmpp", "file", "sandbox", "t3-citation", "t3-context", "t3-thread"]
    /// `src` schemes (`IMAGE_SRC_PROTOCOLS`, markdownHast.ts:174).
    static let srcSchemes: Set<String> = ["http", "https", "file", "t3-context"]

    /// The URL an attribute keeps after the sanitizer's protocol check, nil when it drops it. A value without a
    /// scheme before its first `/`, `?` or `#` is relative and stays.
    static func safeURL(_ value: String?, schemes: Set<String>) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let colon = value.firstIndex(of: ":") {
            let before = value[..<colon]
            if !before.contains(where: { "/?#".contains($0) }), !schemes.contains(before.lowercased()) { return nil }
        }
        return URL(string: value) ?? value.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(.urlPathAllowed)).flatMap(URL.init(string:))
    }

    /// The sanitizer's `clobberPrefix`, which every `id` and `name` gets.
    static func clobbered(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return "user-content-" + id
    }
}
