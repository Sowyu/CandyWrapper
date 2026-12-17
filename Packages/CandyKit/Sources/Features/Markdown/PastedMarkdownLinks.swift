import Foundation

/// `restorePastedMarkdownLinks` (6347 markdown-clipboard.ts:331-420, #46513, #57278, #57709): text pasted from a
/// page keeps its links. The clipboard's HTML names each link's destination, and the plain text owns the
/// characters, line breaks and spacing; a link is written into the plain text only when both describe the same
/// visible characters in order. The HTML is untrusted: Foundation's HTML parser reads it into a tree that is only
/// walked, never rendered, and HTML over `maxHTMLBytes` or `maxTags` pastes as plain text.
public enum PastedMarkdownLinks {
    static let maxHTMLBytes = 4_000_000
    /// The parser recurses per level and overflows the stack somewhere past 20,000 nested tags.
    // ponytail: counts every tag, nested or not; measure the nesting if long pages lose their links.
    static let maxTags = 10_000

    /// One run of visible text in document order: an anchor's whole text with its destination, or a text node.
    private struct Run {
        var text: String
        var href: String?
        /// The `li` the run sits in (`closest("li")`).
        var item: ObjectIdentifier?
    }

    public static func restore(plain: String, html: String) -> String {
        guard !plain.isEmpty, html.utf8.count <= maxHTMLBytes,
              html.range(of: "<a[\\s>]", options: [.regularExpression, .caseInsensitive]) != nil,
              html.utf8.lazy.filter({ $0 == 0x3C }).count <= maxTags,
              let root = (try? XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]))?.rootElement() else { return plain }
        var runs: [Run] = []
        collect(root, depth: 0, hidden: false, item: nil, inCode: false, into: &runs)
        guard runs.contains(where: { $0.href != nil }) else { return plain }
        return restore(plain: plain, runs: runs) ?? plain
    }

    // MARK: The tree

    private static func style(_ element: XMLElement, _ property: String) -> String? {
        guard let css = element.attribute(forName: "style")?.stringValue else { return nil }
        var value: String?
        for declaration in css.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == property else { continue }
            value = parts[1].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "!important", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    /// Walks visible text: scripts, styles, `[hidden]` and `display: none` drop out, and `visibility` inherits
    /// unless a descendant sets it back to `visible`.
    private static func collect(_ node: XMLNode, depth: Int, hidden: Bool, item: ObjectIdentifier?, inCode: Bool, into runs: inout [Run]) {
        // Text this deep goes missing, so the match fails and the plain text pastes.
        guard depth < 500 else { return }
        switch node.kind {
        case .text:
            if !hidden, let text = node.stringValue, !text.isEmpty { runs.append(Run(text: text, item: item)) }
        case .element:
            guard let element = node as? XMLElement else { return }
            let name = element.localName?.lowercased() ?? element.name?.lowercased() ?? ""
            if ["head", "script", "style", "template"].contains(name) || element.attribute(forName: "hidden") != nil
                || style(element, "display") == "none" { return }
            var hidden = hidden
            switch style(element, "visibility") {
            case "hidden", "collapse": hidden = true
            case "visible", "initial": hidden = false
            default: break
            }
            let code = inCode || name == "pre" || name == "code"
            // Linked identifiers in code samples stay literal code.
            if name == "a", !code, let href = destination(element.attribute(forName: "href")?.stringValue) {
                var inner: [Run] = []
                for child in element.children ?? [] { collect(child, depth: depth + 1, hidden: hidden, item: item, inCode: code, into: &inner) }
                runs.append(Run(text: inner.map(\.text).joined(), href: href, item: item))
                return
            }
            let item = name == "li" ? ObjectIdentifier(element) : item
            for child in element.children ?? [] { collect(child, depth: depth + 1, hidden: hidden, item: item, inCode: code, into: &runs) }
        default:
            for child in node.children ?? [] { collect(child, depth: depth + 1, hidden: hidden, item: item, inCode: inCode, into: &runs) }
        }
    }

    /// `new URL(href).href` for the destinations kept: web addresses and `mailto:`. Nil skips the link.
    static func destination(_ raw: String?) -> String? {
        guard let href = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              href.range(of: "^(?:https?://|mailto:)", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        if href.lowercased().hasPrefix("mailto:") {
            // The HTML parser percent-encodes spaces, angle brackets and quotes, which a mailto URL keeps as written.
            var address = String(href.dropFirst(7))
            for (code, char) in [("%20", " "), ("%3C", "<"), ("%3E", ">"), ("%22", "\"")] {
                address = address.replacingOccurrences(of: code, with: char, options: .caseInsensitive)
            }
            return "mailto:" + address
        }
        return webHref(href)
    }

    /// A WHATWG-style spelling of a web address: lowercase scheme and host, no default port, `/` for an empty
    /// path, other characters percent-encoded.
    static func webHref(_ link: String) -> String? {
        guard let c = URLComponents(string: link), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.percentEncodedHost, !host.isEmpty else { return nil }
        var out = scheme + "://"
        if let user = c.percentEncodedUser {
            out += user + (c.percentEncodedPassword.map { ":" + $0 } ?? "") + "@"
        }
        out += host.lowercased()
        if let port = c.port, port != (scheme == "http" ? 80 : 443) { out += ":\(port)" }
        out += c.percentEncodedPath.isEmpty ? "/" : c.percentEncodedPath
        if let q = c.percentEncodedQuery { out += "?" + q }
        if let f = c.percentEncodedFragment { out += "#" + f }
        return out
    }

    // MARK: Matching

    /// JavaScript's `\s`.
    static func isSpace(_ u: UInt16) -> Bool {
        switch u {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    /// `LIST_MARKER` read at `i`: a number of up to nine digits with `.` or `)`, or a bullet, before a space.
    static func listMarkerEnd(_ p: [UInt16], at i: Int) -> Int? {
        var j = i
        while j < p.count, j - i < 9, (0x30...0x39).contains(p[j]) { j += 1 }
        if j > i {
            guard j < p.count, p[j] == 0x2E || p[j] == 0x29 else { return nil }
            j += 1
        } else {
            guard i < p.count, [0x2022, 0x25E6, 0x25AA, 0x2023, 0xB7, 0x2A, 0x2B, 0x2D].contains(p[i]) else { return nil }
            j = i + 1
        }
        return j < p.count && isSpace(p[j]) ? j : nil
    }

    private static func restore(plain: String, runs: [Run]) -> String? {
        let p = Array(plain.utf16)
        func slice(_ a: Int, _ b: Int) -> String { String(decoding: p[a..<b], as: UTF16.self) }
        var cursor = 0
        func next() -> Int? {
            while cursor < p.count, isSpace(p[cursor]) { cursor += 1 }
            guard cursor < p.count else { return nil }
            defer { cursor += 1 }
            return cursor
        }
        var marked = Set<ObjectIdentifier>()
        var parts: [String] = []
        var resultEnd = 0
        for run in runs {
            var start: Int?
            var end = 0
            for u in run.text.utf16 where !isSpace(u) {
                var match = next()
                // List markers are not HTML text, but some apps write them into the plain text.
                if let m = match, p[m] != u, let item = run.item, !marked.contains(item), let after = listMarkerEnd(p, at: m) {
                    cursor = after
                    match = next()
                }
                if let item = run.item { marked.insert(item) }
                guard let m = match, p[m] == u else { return nil }
                if start == nil { start = m }
                end = m + 1
            }
            guard let href = run.href, let start else { continue }
            let label = slice(start, end)
            // `autolinksBare` reads up to the next space, `<` or `/`.
            let stop = p[end...].firstIndex { [0x20, 0x09, 0x0A, 0x0D, 0x3C, 0x2F].contains($0) }.map { $0 + 1 } ?? p.count
            if autolinksBare(label, href: href, following: slice(end, stop)) { continue }
            parts.append(escapeTrailingBang(slice(resultEnd, start)))
            parts.append(label.replacing(#/\S(?:[^\n]*\S)?/#) { MarkdownSelectionCopy.anchor(MarkdownSelectionCopy.escapeProse(String($0.output)), href: href) })
            resultEnd = end
        }
        if next() != nil || parts.isEmpty { return nil }
        return parts.joined() + slice(resultEnd, p.count)
    }

    /// An unescaped `!` or `\` just before a label would make an image or escape its bracket.
    static func escapeTrailingBang(_ prefix: String) -> String {
        guard let last = prefix.last, last == "!" || last == "\\" else { return prefix }
        let backslashes = prefix.dropLast().reversed().prefix { $0 == "\\" }.count
        return backslashes % 2 == 0 ? String(prefix.dropLast()) + "\\" + String(last) : prefix
    }

    /// `sameWebUrl`: the label is a web address that parses to the destination.
    static func sameWebUrl(_ label: String, _ href: String) -> Bool {
        guard label.range(of: #"^https?://[^\s\p{C}<>`"\\]+$"#, options: [.regularExpression, .caseInsensitive]) != nil,
              !"?!.,:*_~';)".contains(label.last ?? " ") else { return false }
        return webHref(label).map { $0 == webHref(href) } ?? false
    }

    /// `autolinksBare`: GFM would link the label again on its own, ending where the label ends, so it stays bare.
    static func autolinksBare(_ label: String, href: String, following: String) -> Bool {
        guard href.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]) != nil else { return label == href }
        guard sameWebUrl(label, href) else { return false }
        // Where GFM's link ends: a trailing "?" stays outside, but "?q" joins the URL.
        let stop = " \t\r\n</"
        var suffix = String(following.prefix { !stop.contains($0) })
        if following.dropFirst(suffix.count).first == "/" { suffix += "/" }
        guard !suffix.isEmpty else { return true }
        return gfmAutolinkEnd(Array(label + suffix)) == label.count
    }

    /// The end of a GFM extended autolink over `chars`: trailing punctuation, an unbalanced `)` and a trailing
    /// entity reference fall outside.
    static func gfmAutolinkEnd(_ chars: [Character]) -> Int {
        var end = chars.count
        var unclosed = chars.reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
        while end > 0 {
            let c = chars[end - 1]
            if "?!.,:*_~'\"".contains(c) {
                end -= 1
            } else if c == ")", unclosed > 0 {
                end -= 1
                unclosed -= 1
            } else if c == ";", let amp = chars[..<(end - 1)].lastIndex(of: "&"), amp < end - 2,
                      chars[(amp + 1)..<(end - 1)].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                end = amp
            } else {
                break
            }
        }
        return end
    }
}
