import Foundation

/// `sanitizeDocumentHtml` and the frame page of `DocumentPages` (6360 apps/web/src/components/files/DocumentPages.tsx):
/// T3's DOMPurify allow list, with every other tag dropped but its text kept, and the contents of scripts, styles and
/// other raw-text or foreign elements dropped whole. Images stay only as PNG, JPEG, GIF or WebP base64 data URLs.
/// The scan is linear and keeps no stack, so a deeply nested file can't exhaust a thread's stack.
enum DocumentHTML {
    static let allowedTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "div", "span", "strong", "b", "em", "i", "u", "s", "ul", "ol", "li",
        "blockquote", "pre", "code", "table", "thead", "tbody", "tr", "th", "td", "caption", "figure", "figcaption",
        "br", "hr", "sub", "sup", "dl", "dt", "dd", "img", "ruby", "rt", "rp",
    ]
    static let allowedAttributes: Set<String> = [
        "src", "alt", "colspan", "rowspan", "start", "reversed", "value", "data-odf-whitespace", "data-odf-normal-weight",
        "data-odf-normal-style", "data-odf-unmarked", "data-odf-prefix", "data-odf-suffix", "data-odf-format", "data-rtf-whitespace",
    ]
    /// DOMPurify's FORBID_CONTENTS default: a removed element whose text goes with it.
    static let droppedWithContent: Set<String> = [
        "annotation-xml", "audio", "colgroup", "desc", "foreignobject", "head", "iframe", "math", "mi", "mn", "mo", "ms",
        "mtext", "noembed", "noframes", "noscript", "plaintext", "script", "style", "svg", "template", "title", "video", "xmp",
    ]
    static let void: Set<String> = ["br", "hr", "img"]
    private static let image = try! NSRegularExpression(
        pattern: #"^data:image/(png|jpe?g|gif|webp);base64,[a-z\d+/\t\n\f\r ]*(?:=[\t\n\f\r ]*){0,2}$"#, options: .caseInsensitive)

    static func sanitize(_ source: String) -> String {
        let s = Array(source.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(s.count)
        var i = 0
        func lower(_ c: UInt16) -> UInt16 { c >= 65 && c <= 90 ? c + 32 : c }
        func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
        func isNameStart(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        func find(_ needle: String, from: Int) -> Int? {
            let n = Array(needle.utf16).map(lower)
            guard !n.isEmpty, s.count >= n.count else { return nil }
            var j = from
            while j + n.count <= s.count {
                if lower(s[j]) == n[0], (1..<n.count).allSatisfy({ lower(s[j + $0]) == n[$0] }) { return j }
                j += 1
            }
            return nil
        }
        func append(_ text: String) { out.append(contentsOf: text.utf16) }
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        while i < s.count {
            let c = s[i]
            guard c == 60 /* < */ else { out.append(c); i += 1; continue }
            let next = i + 1 < s.count ? s[i + 1] : 0
            if next == 33 /* ! */ {
                // A comment ends at -->, a doctype or CDATA section at the next >.
                let commentStart = i + 3 < s.count && s[i + 2] == 45 && s[i + 3] == 45
                if commentStart, let end = find("-->", from: i + 4) { i = end + 3 } else if commentStart { i = s.count }
                else { i = (s[i...].firstIndex(of: 62) ?? s.count - 1) + 1 }
                continue
            }
            if next == 63 /* ? */ { i = (s[i...].firstIndex(of: 62) ?? s.count - 1) + 1; continue }
            let closing = next == 47 /* / */
            var j = i + (closing ? 2 : 1)
            guard j < s.count, isNameStart(s[j]) else { append("&lt;"); i += 1; continue }
            let nameStart = j
            while j < s.count, !isSpace(s[j]), s[j] != 47, s[j] != 62 { j += 1 }
            let name = String(decoding: s[nameStart..<j].map(lower), as: UTF16.self)
            // Attributes up to the tag's >, quotes respected.
            var attributes: [(String, String)] = []
            while j < s.count, s[j] != 62 {
                if isSpace(s[j]) || s[j] == 47 { j += 1; continue }
                let a = j
                while j < s.count, !isSpace(s[j]), s[j] != 61, s[j] != 62, s[j] != 47 { j += 1 }
                let attribute = String(decoding: s[a..<j].map(lower), as: UTF16.self)
                while j < s.count, isSpace(s[j]) { j += 1 }
                var value = ""
                if j < s.count, s[j] == 61 /* = */ {
                    j += 1
                    while j < s.count, isSpace(s[j]) { j += 1 }
                    if j < s.count, s[j] == 34 || s[j] == 39 {
                        let quote = s[j]
                        let v = j + 1
                        j = s[v...].firstIndex(of: quote) ?? s.count
                        value = String(decoding: s[v..<j], as: UTF16.self)
                        j = min(s.count, j + 1)
                    } else {
                        let v = j
                        while j < s.count, !isSpace(s[j]), s[j] != 62 { j += 1 }
                        value = String(decoding: s[v..<j], as: UTF16.self)
                    }
                }
                // DOMPurify trims each value.
                if !attribute.isEmpty { attributes.append((attribute, Notebook.decodeEntities(value).trimmingCharacters(in: .whitespacesAndNewlines))) }
            }
            i = min(s.count, j + 1)
            if closing {
                if allowedTags.contains(name), !void.contains(name) { append("</\(name)>") }
                continue
            }
            if droppedWithContent.contains(name) {
                i = find("</" + name, from: i).map { end in (s[end...].firstIndex(of: 62) ?? s.count - 1) + 1 } ?? s.count
                continue
            }
            guard allowedTags.contains(name) else { continue }
            var kept = attributes.filter { allowedAttributes.contains($0.0) || ($0.0 == "type" && name == "ol") }
            var seen = Set<String>()
            kept = kept.filter { seen.insert($0.0).inserted }
            if name == "img" {
                guard let src = kept.first(where: { $0.0 == "src" })?.1,
                      image.firstMatch(in: src, range: NSRange(src.startIndex..., in: src)) != nil else { continue }
            } else {
                kept.removeAll { $0.0 == "src" }
            }
            append("<" + name + kept.map { " \($0.0)=\"\(escape($0.1))\"" }.joined() + ">")
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// The frame's page (`DocumentPages` srcDoc): no scripts, no loads but data URL images, the app's colors as
    /// `background`, `foreground`, `card` and `border` CSS colors. `output` is a notebook output's compact frame.
    static func page(_ html: String, colors: [String], dark: Bool, output: Bool, zoom: Double = 1) -> String {
        page(sanitized: sanitize(html), colors: colors, dark: dark, output: output, zoom: zoom)
    }

    /// `page` for markup `sanitize` already cleaned, off the main thread.
    static func page(sanitized html: String, colors: [String], dark: Bool, output: Bool, zoom: Double = 1) -> String {
        let c = colors + Array(repeating: "transparent", count: max(0, 4 - colors.count))
        let px = { (x: Double) in String(format: "%g", x * zoom) }
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"><style>:root{color-scheme:\(dark ? "dark" : "light")}html{background:\(c[0]);color:\(c[1]);font:\(px(15))px/1.65 system-ui,sans-serif}body{box-sizing:border-box;margin:\(output ? "0" : "20px auto");padding:\(output ? "16px" : "32px");width:\(output ? "100%" : "calc(100% - 40px)");max-width:\(px(860))px;min-height:\(output ? "0" : "calc(100vh - 40px)");display:flow-root;background:\(c[2]);overflow-wrap:anywhere}h1,h2,h3{line-height:1.25}img{max-width:100%;height:auto}table{border-collapse:collapse;min-width:100%;max-width:100%}td,th{border:1px solid \(c[3]);padding:6px 12px;text-align:left}th{background:\(c[0])}tr:nth-child(even){background:\(c[0])}pre,span[data-odf-whitespace],p[data-rtf-whitespace]{white-space:pre-wrap}[data-odf-normal-weight]{font-weight:400}[data-odf-normal-style]{font-style:normal}ul[data-odf-unmarked]>li{list-style:none}li[data-odf-suffix]::marker{content:attr(data-odf-prefix) counter(list-item,var(--odf-counter,decimal)) attr(data-odf-suffix) " "}li[data-odf-format]{--odf-counter:decimal}li[data-odf-format=a]{--odf-counter:lower-alpha}li[data-odf-format=A]{--odf-counter:upper-alpha}li[data-odf-format=i]{--odf-counter:lower-roman}li[data-odf-format=I]{--odf-counter:upper-roman}*{scrollbar-width:thin}\(output ? "" : "@media(max-width:420px){body{padding:20px;width:calc(100% - 24px);margin:12px auto}}")</style></head><body>\(html)</body></html>
        """
    }
}
