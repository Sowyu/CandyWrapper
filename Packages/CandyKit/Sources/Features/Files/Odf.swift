import Foundation

/// An XML element or text as T3's `parseXml` gives it (6360 documentPreviewXml.ts): names carry T3's prefix for a
/// known namespace URI whatever prefix the file used, and a file with a DTD, over 8 MB, deeper than 100 levels or
/// with more than 100,000 nodes is refused.
struct XNode {
    var name: String
    var attrs: [String: String]
    var children: [XNode]
    var text: String

    enum Failure: Error, Equatable { case invalid, tooDeep, tooMuchContent }

    static let prefixes: [String: String] = [
        "urn:oasis:names:tc:opendocument:xmlns:office:1.0": "office", "urn:oasis:names:tc:opendocument:xmlns:style:1.0": "style",
        "urn:oasis:names:tc:opendocument:xmlns:table:1.0": "table", "urn:oasis:names:tc:opendocument:xmlns:text:1.0": "text",
        "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0": "draw", "urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0": "fo",
        "urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0": "svg",
        "urn:oasis:names:tc:opendocument:xmlns:presentation:1.0": "presentation", "http://openoffice.org/2010/draw": "drawooo",
        "urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0": "loext", "http://www.w3.org/1999/xlink": "xlink",
        "http://www.w3.org/1999/xhtml": "", "http://www.idpf.org/2007/opf": "", "http://www.daisy.org/z3986/2005/ncx/": "",
        "http://www.w3.org/2000/svg": "svg", "http://www.w3.org/1998/Math/MathML": "math", "http://www.w3.org/ns/SMIL": "smil",
        "http://www.w3.org/ns/ttml": "ttml", "http://www.w3.org/2006/04/ttaf1": "ttml", "http://www.w3.org/2006/10/ttaf1": "ttml",
        "http://www.idpf.org/2007/ops": "epub", "http://www.w3.org/XML/1998/namespace": "xml",
        "urn:oasis:names:tc:opendocument:xmlns:container": "",
        "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0": "manifest",
    ]

    static func parse(_ data: Data) throws(Failure) -> XNode {
        guard data.count <= 8 * 1024 * 1024,
              let document = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]),
              (document.dtd?.childCount ?? 0) == 0, let root = document.rootElement() else { throw .invalid }
        var count = 0
        func expanded(_ node: XMLNode, attribute: Bool) -> String {
            let name = node.name ?? ""
            guard let uri = node.uri, !uri.isEmpty else { return name }
            if attribute, !name.contains(":"), uri != "http://www.w3.org/XML/1998/namespace" { return name }
            let local = node.localName ?? name
            guard let prefix = prefixes[uri] else { return "{\(uri)}\(local)" }
            return prefix.isEmpty ? local : "\(prefix):\(local)"
        }
        func convert(_ node: XMLNode, depth: Int) throws(Failure) -> XNode? {
            guard depth <= 100 else { throw .tooDeep }
            count += 1
            guard count <= 100_000 else { throw .tooMuchContent }
            switch node.kind {
            case .text: return XNode(name: "#text", attrs: [:], children: [], text: node.stringValue ?? "")
            case .element:
                guard let element = node as? XMLElement else { return nil }
                var attrs: [String: String] = [:]
                for attribute in element.attributes ?? [] { attrs[expanded(attribute, attribute: true)] = attribute.stringValue ?? "" }
                var children: [XNode] = []
                for child in element.children ?? [] { if let c = try convert(child, depth: depth + 1) { children.append(c) } }
                return XNode(name: expanded(element, attribute: false), attrs: attrs, children: children, text: "")
            default: return nil
            }
        }
        let converted = try convert(root, depth: 0)
        return XNode(name: "root", attrs: [:], children: converted.map { [$0] } ?? [], text: "")
    }

    /// `find`: elements named `name` under this one in document order, not looking inside them or inside `skip`.
    func find(_ name: String, skip: String? = nil) -> [XNode] {
        var found: [XNode] = []
        var stack = Array(children.reversed())
        while let node = stack.popLast() {
            if node.name == skip { continue }
            if node.name == name { found.append(node); continue }
            stack.append(contentsOf: node.children.reversed())
        }
        return found
    }

    /// `text` in documentPreviewXml.ts.
    var plainText: String {
        switch name {
        case "office:annotation": return ""
        case "text:s": return String(repeating: " ", count: (try? Odf.repeatCount(attrs["text:c"], max: 100, min: 0)) ?? 0)
        case "text:tab": return "\t"
        case "text:line-break", "br": return "\n"
        case "text:ruby-text":
            let reading = children.map(\.plainText).joined()
            return reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "(\(reading))"
        case "#text": return text
        default: return children.map(\.plainText).joined()
        }
    }
}

/// `openDocument` for ODT and ODP and `odfHtml` (6360 apps/web/src/components/files/extendedDocumentPreview.ts:70-489,
/// 661-714): each text document or slide as HTML for `DocumentPagesView`, with T3's list numbering, hidden text, styles'
/// bold, italic, underline, strike and super/subscript, frames outside the marks of their paragraph, footnotes after
/// the page, images as data URLs and at most 16 MB of markup.
enum Odf {
    enum Failure: Error, Equatable {
        case archive(Archive.Failure), encryption(OdfEncryption.Failure), noContent, pageCount, xmlInvalid, xmlTooDeep, xmlTooMuchContent
        case repeatedInvalid, renderedTooLarge

        var message: String {
            switch self {
            case .archive(let failure): failure.message
            case .encryption(let failure): failure.message
            case .noContent: "This OpenDocument file has no readable content."
            case .pageCount: "This document has no pages or too many pages to preview."
            case .xmlInvalid: "This document contains invalid or unsupported XML."
            case .xmlTooDeep: "This document is nested too deeply to preview."
            case .xmlTooMuchContent: "This document has too much content to preview."
            case .repeatedInvalid: "This document contains invalid repeated content."
            case .renderedTooLarge: "The rendered document is too large to preview."
            }
        }

        init(_ xml: XNode.Failure) {
            switch xml {
            case .invalid: self = .xmlInvalid
            case .tooDeep: self = .xmlTooDeep
            case .tooMuchContent: self = .xmlTooMuchContent
            }
        }
    }

    /// `password` unlocks an encrypted file for this call only.
    static func open(_ data: Data, slides: Bool, allowLarge: Bool = false, password: String? = nil) throws(Failure) -> DocumentPages {
        let archive: Archive
        do throws(Archive.Failure) { archive = try Archive.open(data, name: "document.zip", allowLarge: allowLarge) } catch { throw .archive(error) }
        let unlocked = try OdfEncryption.unlock(archive, password: password)
        return try open(slides: slides) { path in unlocked[path] ?? (try? archive.entry(path)) }
    }

    /// `repeat` in documentPreviewXml.ts.
    static func repeatCount(_ value: String?, max: Int, min: Int = 1) throws(Failure) -> Int {
        guard let value else { return 1 }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let n = Double(trimmed), n.rounded() == n, abs(n) <= 9_007_199_254_740_991, n >= Double(min) else {
            throw .repeatedInvalid
        }
        return Swift.min(Int(n), max)
    }

    /// A whole number in JavaScript's `Number.isSafeInteger` range, or nil.
    static func safeInteger(_ value: String?) -> Int? {
        guard let value, let n = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)), n.rounded() == n,
              abs(n) <= 9_007_199_254_740_991 else { return nil }
        return Int(n)
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// `archivePath`: `href` resolved beside `base`, or nil for a URL, an absolute path or one that leaves the archive.
    static func archivePath(_ base: String, _ href: String) -> String? {
        if href.hasPrefix("/") || href.hasPrefix("\\") { return nil }
        if let colon = href.firstIndex(of: ":"), href[..<colon].range(of: #"^[a-zA-Z][a-zA-Z\d+.-]*$"#, options: .regularExpression) != nil {
            return nil
        }
        var parts = base.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)
        let path = String(href.prefix { $0 != "?" && $0 != "#" })
        guard let decoded = path.removingPercentEncoding else { return nil }
        for part in decoded.split(separator: "/", omittingEmptySubsequences: false) {
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else if !part.isEmpty, part != "." { parts.append(String(part)) }
        }
        return parts.joined(separator: "/")
    }

    /// `read` gives a part of the archive by path, decrypted when the file was encrypted.
    static func open(slides: Bool, read: @escaping (String) -> Data?) throws(Failure) -> DocumentPages {
        guard let content = read("content.xml"), !content.isEmpty else { throw .noContent }
        let root: XNode
        do throws(XNode.Failure) { root = try XNode.parse(content) } catch { throw Failure(error) }
        let pages = slides ? root.find("draw:page") : root.find("office:text")
        guard !pages.isEmpty, pages.count <= 500 else { throw .pageCount }
        // Named styles live in styles.xml; it only decides numbering, marks and hidden text, so a bad part loses them.
        var named: [XNode] = []
        var hiddenLayers = Set<String>()
        if let styles = read("styles.xml"), !styles.isEmpty, let stylesRoot = try? XNode.parse(styles) {
            named = stylesRoot.find("office:styles")
            if slides {
                for layer in stylesRoot.find("draw:layer") {
                    if let name = layer.attrs["draw:name"], !name.isEmpty,
                       ["none", "printer"].contains(layer.attrs["draw:display"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") {
                        hiddenLayers.insert(name)
                    }
                }
            }
        }
        var styles: [String: XNode] = [:]
        for part in named + [root] {
            for style in part.find("text:list-style", skip: "office:body") {
                if let name = style.attrs["style:name"], !name.isEmpty { styles[name] = style }
            }
        }
        for (prefix, part) in named.map({ ("common", $0) }) + [("auto", root)] {
            for style in part.find("style:style", skip: "office:body") {
                if let family = style.attrs["style:family"], ["text", "paragraph", "graphic", "presentation"].contains(family),
                   let name = style.attrs["style:name"], !name.isEmpty {
                    styles["\(prefix)\n\(family)\n\(name)"] = style
                }
            }
        }
        let renderer = Renderer(read: read, styles: styles, hiddenLayers: hiddenLayers)
        var rendered: [(title: String?, html: String)] = []
        for page in pages {
            renderer.slide = slides ? rendered.count + 1 : 0
            let name = page.attrs["draw:name"]
            renderer.pageName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var html = try renderer.html(page, depth: 0)
            if !renderer.notes.isEmpty {
                html += try renderer.bounded("<hr>") + renderer.notes.joined()
                renderer.notes = []
            }
            rendered.append((renderer.pageName.isEmpty ? nil : name, html))
        }
        return DocumentPages(navigation: slides ? .slide : .page, pages: rendered)
    }

    /// Style marks from `odfStyleMarks`.
    struct Marks {
        var marks: [String] = []
        /// nil: the style sets no position; `.some(nil)`: back to the baseline.
        var script: String??
        var normalWeight = false, normalStyle = false
        var off: [String] = []
    }

    final class Ends { var values: [String: Int] = [:] }

    final class Renderer {
        let read: (String) -> Data?
        let styles: [String: XNode]
        let hiddenLayers: Set<String>
        var slide = 0
        var pageName = ""
        var notes: [String] = []
        private var markupBytes = 0

        init(read: @escaping (String) -> Data?, styles: [String: XNode], hiddenLayers: Set<String>) {
            self.read = read
            self.styles = styles
            self.hiddenLayers = hiddenLayers
        }

        func reserve(_ size: Int) throws(Failure) {
            markupBytes += size
            guard markupBytes <= 16 * 1024 * 1024 else { throw .renderedTooLarge }
        }
        func bounded(_ value: String) throws(Failure) -> String {
            try reserve(value.utf16.count)
            return value
        }

        func imageData(_ path: String?) throws(Failure) -> String {
            guard let path else { return "" }
            let ext = path.split(separator: ".").last.map { $0.lowercased() } ?? ""
            guard let mime = ["png": "png", "jpg": "jpeg", "jpeg": "jpeg", "gif": "gif", "webp": "webp"][ext],
                  let bytes = read(path), bytes.count <= 4 * 1024 * 1024, Notebook.imageFits(bytes) else { return "" }
            try reserve(4 * ((bytes.count + 2) / 3) + 100)
            return "data:image/\(mime);base64,\(bytes.base64EncodedString())"
        }

        static func listStart(_ node: XNode?) -> Int? {
            guard let start = node?.attrs["text:start-value"]?.trimmingCharacters(in: .whitespacesAndNewlines), !start.isEmpty,
                  start.range(of: #"^[+-]?\d+$"#, options: .regularExpression) != nil else { return nil }
            let digits = start.drop { $0 == "+" || $0 == "-" }.drop { $0 == "0" }
            guard !start.hasPrefix("-") || digits.isEmpty else { return nil }
            guard digits.count <= 10, let value = Int(digits.isEmpty ? "0" : String(digits)), value <= 2_147_483_647 else { return nil }
            return value
        }

        static func markerless(_ item: XNode) -> Bool {
            item.name == "text:list-item" && item.children.contains { $0.name == "text:list" }
                && !item.children.contains { $0.name == "text:p" || $0.name == "text:h" }
        }

        private func style(_ family: String, _ name: String) -> XNode? {
            styles["auto\n\(family)\n\(name)"] ?? styles["common\n\(family)\n\(name)"]
        }

        /// `odfStyleHidden`: Writer hides text whose style chain sets `text:display="none"`.
        func styleHidden(_ family: String, _ name: String) -> Bool? {
            let key = "\(family)\n\(name)"
            if let known = hiddenCache[key] { return known }
            let hidden = walkHidden(family, name)
            hiddenCache[key] = .some(hidden)
            return hidden
        }
        /// Each styled span asks again; the answers are kept per family and name.
        private var hiddenCache: [String: Bool?] = [:]
        private var marksCache: [String: Marks] = [:]

        private func walkHidden(_ family: String, _ name: String) -> Bool? {
            var current = style(family, name)
            var seen = 0
            while let s = current, seen < 64 {
                seen += 1
                if let display = s.find("style:text-properties").first?.attrs["text:display"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !display.isEmpty {
                    return display == "none"
                }
                current = styles["common\n\(family)\n\(s.attrs["style:parent-style-name"] ?? "")"]
            }
            return nil
        }

        /// `odfStyleMarks`. The parent chain stops after 64 styles, which also ends a loop T3 stops by identity.
        func styleMarks(_ family: String, _ name: String) -> Marks {
            let key = "\(family)\n\(name)"
            if let known = marksCache[key] { return known }
            let marks = walkMarks(family, name)
            marksCache[key] = marks
            return marks
        }

        private func walkMarks(_ family: String, _ name: String) -> Marks {
            let keys = ["fo:font-weight", "fo:font-style", "style:text-underline-style", "style:text-line-through-style", "style:text-position"]
            var found: [String: String] = [:]
            var current = style(family, name)
            var seen = 0
            while let s = current, seen < 64 {
                seen += 1
                let properties = s.find("style:text-properties", skip: "text:list-style").first?.attrs ?? [:]
                for key in keys where found[key] == nil {
                    if let value = properties[key] { found[key] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                current = styles["common\n\(family)\n\(s.attrs["style:parent-style-name"] ?? "")"]
            }
            var marks = Marks()
            if let position = found["style:text-position"] {
                let raised = position.hasPrefix("super") ? 1 : position.hasPrefix("sub") ? -1 : Self.leadingNumberSign(position)
                marks.script = .some(raised > 0 ? "sup" : raised < 0 ? "sub" : nil)
            }
            func on(_ key: String) -> Bool { guard let v = found[key], !v.isEmpty else { return false }; return v != "none" && v != "normal" }
            let weight = found["fo:font-weight"] ?? ""
            if ["bold", "600", "700", "800", "900"].contains(weight) { marks.marks.append("strong") }
            if on("fo:font-style") { marks.marks.append("em") }
            if on("style:text-underline-style") { marks.marks.append("u") }
            if on("style:text-line-through-style") { marks.marks.append("s") }
            marks.normalWeight = weight == "normal" || weight == "400"
            marks.normalStyle = found["fo:font-style"] == "normal"
            if found["style:text-underline-style"] == "none" { marks.off.append("u") }
            if found["style:text-line-through-style"] == "none" { marks.off.append("s") }
            return marks
        }

        /// The sign of `parseFloat(value) || 0`.
        static func leadingNumberSign(_ value: String) -> Int {
            let s = value.drop { $0 == " " || $0 == "\t" || $0 == "\n" }
            var digits = s.drop { $0 == "+" || $0 == "-" }
            let negative = s.first == "-"
            digits = digits.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
            guard digits.contains(where: { $0 != "0" && $0 != "." }) else { return 0 }
            return negative ? -1 : 1
        }

        /// `odfFieldHidden`: only a literal condition decides; Writer recomputes the rest on load.
        static func fieldHidden(_ field: XNode) -> Bool? {
            var condition = (field.attrs["text:condition"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if condition.hasPrefix("ooow:") { condition = String(condition.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines) }
            if condition.isEmpty || condition.lowercased() == "false" { return false }
            if condition.lowercased() == "true" { return true }
            guard condition.range(of: #"^[+-]?(?:\d+\.?\d*|\.\d+)$"#, options: .regularExpression) != nil, let n = Double(condition) else { return nil }
            return n != 0
        }

        static let dropped: Set<String> = [
            "office:annotation", "presentation:notes", "svg:title", "svg:desc", "text:tracked-changes", "office:scripts", "draw:object",
            "draw:object-ole", "text:table-of-content-source", "text:illustration-index-source", "text:table-index-source",
            "text:object-index-source", "text:user-index-source", "text:alphabetical-index-source", "text:bibliography-source",
            "table:covered-table-cell",
        ]
        static let tags: [String: String] = [
            "text:p": "p", "text:h": "h2", "text:span": "span", "text:list-item": "li", "table:table": "table", "table:table-row": "tr",
            "table:table-cell": "td", "text:ruby": "ruby", "text:ruby-text": "rt",
        ]

        // swiftlint:disable:next function_body_length cyclomatic_complexity
        func html(_ node: XNode, imageAlt: String = "", inRepeatedRow: Bool = false, list: (String, Int) = ("", 0), orderedLevel: XNode? = nil,
                  listEnds: Ends = Ends(), hidden: Bool = false, script: String? = nil, decorations: [String] = [], depth: Int) throws(Failure) -> String {
            // The tree is at most 100 deep; this guards the recursion on its own.
            guard depth <= 128 else { throw .xmlTooDeep }
            func decorate(_ value: String) -> String { decorations.reversed().reduce(value) { "<\($1)>\($0)</\($1)>" } }
            let name = node.name
            // Impress saves slide fields as placeholders and shows an unnamed slide's "pageN" as "Slide N".
            var slideField: String?
            if slide > 0 {
                if name == "text:page-number", node.plainText == "<number>" { slideField = String(slide) }
                else if name == "loext:page-name" || name == "text:page-name", node.plainText == "<slide-name>" {
                    slideField = !pageName.isEmpty && pageName != "page\(slide)" ? pageName : "Slide \(slide)"
                }
            }
            if hidden, slideField != nil || ["#text", "text:s", "text:tab", "text:line-break", "text:note", "draw:image"].contains(name) { return "" }
            if name == "#text" || slideField != nil {
                var value = Odf.escape(slideField ?? node.plainText)
                if !value.isEmpty { value = decorate(value) }
                if let script, !value.isEmpty { value = "<\(script)>\(value)</\(script)>" }
                return try bounded(value)
            }
            if name == "text:s" || name == "text:tab" {
                let space = name == "text:tab" ? "&#9;" : String(repeating: " ", count: try Odf.repeatCount(node.attrs["text:c"], max: 100, min: 0))
                return space.isEmpty ? "" : try bounded(decorate("<span data-odf-whitespace>\(space)</span>"))
            }
            if name == "text:line-break" { return try bounded("<br>") }
            if name == "text:hidden-text" {
                let fieldHidden = Self.fieldHidden(node)
                if fieldHidden == true { return "" }
                if fieldHidden == false, let value = node.attrs["text:string-value"] {
                    return hidden ? "" : try bounded(decorate(Odf.escape(value)))
                }
            }
            if name == "text:p" || name == "text:h" {
                // A frame or note anchored here holds its own paragraphs, whose fields do not hide this one.
                func ownFields(_ parent: XNode, _ level: Int) -> [XNode] {
                    guard level < 128 else { return [] }
                    return parent.children.flatMap { child -> [XNode] in
                        child.name == "text:hidden-paragraph" ? [child]
                            : child.name == "text:p" || child.name == "text:h" ? [] : ownFields(child, level + 1)
                    }
                }
                let fields = ownFields(node, 0)
                if !fields.isEmpty, fields.allSatisfy({ Self.fieldHidden($0) == true }) { return "" }
            }
            if name == "text:note" {
                let mark = "<sup>\(Odf.escape(node.find("text:note-citation", skip: "text:note-body").map(\.plainText).joined()))</sup>"
                var body = ""
                if let note = node.find("text:note-body").first {
                    body = String(try html(note, depth: depth + 1).drop { $0.isWhitespace })
                }
                if let open = body.range(of: #"^<p(?:\s[^>]*)?>"#, options: .regularExpression) {
                    notes.append(String(body[open]) + (try bounded(mark)) + body[open.upperBound...])
                } else {
                    notes.append(try bounded("<p>\(mark)</p>") + body)
                }
                return try bounded(decorate(mark))
            }
            if name == "draw:image" {
                let src = try imageData(Odf.archivePath("content.xml", node.attrs["xlink:href"] ?? ""))
                return src.isEmpty ? "" : "<img src=\"\(src)\" alt=\"\(try bounded(Odf.escape(imageAlt)))\">"
            }
            func trimmed(_ key: String) -> String { node.attrs[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            if Self.dropped.contains(name) || (name == "text:section" && trimmed("text:display") == "none")
                // LibreOffice marks objects hidden on screen "none", or "printer" when they still print.
                || ["none", "printer"].contains(trimmed("drawooo:display")) || hiddenLayers.contains(node.attrs["draw:layer"] ?? "") {
                return ""
            }
            let childImageAlt = name == "draw:frame"
                ? ["svg:title", "svg:desc"].compactMap { n in node.children.first { $0.name == n } }
                    .map { $0.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
                : ""
            let paragraph = name == "text:p" || name == "text:h"
            let childHidden = name == "text:span" || paragraph
                ? styleHidden(paragraph ? "paragraph" : "text", node.attrs["text:style-name"] ?? "") ?? hidden
                : hidden
            let repeatedRow = name == "table:table-row"
                ? (node.attrs["table:number-rows-repeated"].flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0) > 1
                : inRepeatedRow
            // Sub-lists nest directly in list items; a list in a table cell, frame or note restarts at level 1.
            let nextList: (String, Int) = name == "text:list"
                ? ((node.attrs["text:style-name"].flatMap { $0.isEmpty ? nil : $0 }) ?? list.0, list.1 + 1)
                : name == "text:list-item" || name == "text:list-header" ? list : ("", 0)
            let numberStyle = name == "text:list"
                ? styles[nextList.0]?.children.first {
                    $0.name == "text:list-level-style-number" && $0.attrs["text:level"] == String(nextList.1) && $0.attrs["style:num-format"] != nil
                }
                : nil
            let numberingLevel = numberStyle?.attrs["style:num-format"]?.isEmpty == false ? numberStyle : nil
            let style: Marks? = name == "text:span" || paragraph
                ? styleMarks(paragraph ? "paragraph" : "text", node.attrs["text:style-name"] ?? "")
                : name.hasPrefix("draw:") && node.attrs["draw:style-name"]?.isEmpty == false
                ? styleMarks("graphic", node.attrs["draw:style-name"]!)
                : name.hasPrefix("draw:") && node.attrs["presentation:style-name"]?.isEmpty == false
                ? styleMarks("presentation", node.attrs["presentation:style-name"]!)
                : nil
            // A drawing drops the formatting of the text it is anchored in; its paragraphs inherit the shape's.
            let drawing = name.hasPrefix("draw:") && name != "draw:text-box"
            let childScript: String? = if let s = style?.script { s } else if drawing { nil } else { script }
            let inherited = drawing ? [] : decorations
            let childDecorations = style.map { style in
                ["u", "s"].filter { !style.off.contains($0) && (style.marks.contains($0) || inherited.contains($0)) }
            } ?? inherited
            let inline = paragraph || name == "text:span"
            // Impress counts a shape's or table cell's numbered lists as one run, over plain paragraphs, until a bullet
            // list or another number format or start value breaks it.
            let odpRun = "\nodp"
            func endOdpRun() { listEnds.values = listEnds.values.filter { !$0.key.hasPrefix(odpRun) } }
            if slide > 0, name.hasPrefix("draw:") || name == "table:table-cell" { endOdpRun() }
            var children = ""
            var runs: [(String, Bool)] = []
            // Links render as their contents, so a frame inside one is still split out of these marks.
            let items = inline ? node.children.flatMap { $0.name == "text:a" ? $0.children : [$0] } : node.children
            for child in items {
                let part = try html(child, imageAlt: childImageAlt, inRepeatedRow: repeatedRow, list: nextList, orderedLevel: numberingLevel,
                                    listEnds: listEnds, hidden: childHidden, script: childScript, decorations: childDecorations, depth: depth + 1)
                children += part
                // A frame's paragraphs keep their own style, as in Writer: frames sit outside the marks of the paragraph or
                // span they are anchored in.
                let frame = inline && (child.name.hasPrefix("draw:")
                    || (child.name == "text:span" && !child.children.isEmpty && child.children.allSatisfy { $0.name.hasPrefix("draw:") }))
                if let last = runs.last, last.1 == frame { runs[runs.count - 1].0 += part } else if !part.isEmpty { runs.append((part, frame)) }
            }
            if paragraph, childHidden, children.isEmpty { return "" }
            if Self.markerless(node) { return children }
            let level = name == "text:h" ? Odf.safeInteger(node.attrs["text:outline-level"]) : nil
            let tag: String? = if let level, level >= 1 { "h\(min(level, 6))" }
                else if name == "text:list" { numberingLevel != nil ? "ol" : "ul" } else { Self.tags[name] }
            if tag == "span", childHidden || children.isEmpty { return children }
            let marks = style?.marks ?? []
            // Writer's heading styles are bold; a <strong> inside an already bold heading would render heavier.
            func wrap(_ inner: String) -> String {
                marks.filter { $0 == "em" || ($0 == "strong" && name != "text:h") }.reversed().reduce(inner) { "<\($1)>\($0)</\($1)>" }
            }
            let content = runs.isEmpty ? wrap(children) : runs.map { $0.1 ? $0.0 : wrap($0.0) }.joined()
            guard let tag else {
                try reserve(content.utf16.count - children.utf16.count)
                return content
            }
            let count = tag == "tr" ? try Odf.repeatCount(node.attrs["table:number-rows-repeated"], max: 500)
                : tag == "td" ? try Odf.repeatCount(node.attrs["table:number-columns-repeated"], max: 50) : 1
            // A list split by a paragraph continues the one it names, or the last one in its style and level.
            let styleKey = "\(nextList.0)\n\(nextList.1)"
            let odpList = slide > 0 && name == "text:list" && nextList.1 == 1
            let odpKey = odpRun + ["style:num-format", "style:num-prefix", "style:num-suffix"].map { numberStyle?.attrs[$0] ?? "" }
                .joined(separator: "\n") + "\n\(Self.listStart(numberStyle) ?? 1)"
            let continueNumbering = node.attrs["text:continue-numbering"]
            let continueKey = node.attrs["text:continue-list"]
                ?? (continueNumbering == "true" ? styleKey : odpList && continueNumbering == nil ? odpKey : nil)
            let continuedFrom = numberingLevel != nil ? continueKey.flatMap { listEnds.values[$0] } : nil
            var start = continuedFrom.map { $0 + 1 } ?? Self.listStart(tag == "li" && orderedLevel != nil ? node : numberingLevel)
            if numberingLevel != nil {
                var seen = continuedFrom != nil
                var last = (start ?? 1) - 1
                for item in node.children where item.name == "text:list-item" {
                    if !Self.markerless(item) { last = Self.listStart(item) ?? last + 1 }
                    else if !seen { last += 1; start = last + 1 }
                    seen = true
                }
                listEnds.values[styleKey] = last
                if odpList {
                    endOdpRun()
                    listEnds.values[odpKey] = last
                }
                if let id = node.attrs["xml:id"], !id.isEmpty { listEnds.values[id] = last }
            }
            if odpList, numberingLevel == nil { endOdpRun() }
            var attributes = start.map { " \(tag == "ol" ? "start" : "value")=\"\($0)\"" } ?? ""
            if style?.normalWeight == true { attributes += " data-odf-normal-weight" }
            if style?.normalStyle == true { attributes += " data-odf-normal-style" }
            if numberStyle?.attrs["style:num-format"] == "" { attributes += " data-odf-unmarked" }
            let format = numberingLevel?.attrs["style:num-format"] ?? ""
            if ["a", "A", "i", "I"].contains(format) { attributes += " type=\"\(format)\"" }
            // Writer draws a level's own prefix and suffix around each number, as in "(i)" or "1)".
            let prefix = orderedLevel?.attrs["style:num-prefix"] ?? "", suffix = orderedLevel?.attrs["style:num-suffix"]
            if tag == "li", let orderedLevel, !prefix.isEmpty || (suffix ?? ".") != "." {
                attributes += " data-odf-prefix=\"\(Odf.escape(prefix))\" data-odf-suffix=\"\(Odf.escape(suffix ?? ""))\" data-odf-format=\"\(Odf.escape(orderedLevel.attrs["style:num-format"] ?? ""))\""
            }
            // Spans on repeated cells or rows would multiply past the preview's table limits.
            if tag == "td", count == 1 {
                for (attr, key, max) in [("colspan", "table:number-columns-spanned", 50), ("rowspan", "table:number-rows-spanned", repeatedRow ? 1 : 500)] {
                    if max > 1, let span = Odf.safeInteger(node.attrs[key]), span > 1 { attributes += " \(attr)=\"\(min(span, max))\"" }
                }
            }
            // Writer shows a paragraph with no text as a blank line, but hides one whose text is all hidden.
            let blank = paragraph && children.isEmpty && node.plainText.isEmpty
            let markup = "<\(tag)\(attributes)>\(blank ? "<br>" : content)</\(tag)>"
            try reserve(count * markup.utf16.count - children.utf16.count)
            return String(repeating: markup, count: count)
        }
    }
}
