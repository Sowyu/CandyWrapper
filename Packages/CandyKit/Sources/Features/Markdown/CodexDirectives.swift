import Foundation

/// Codex's Markdown directives (6360 shared/src/codexMarkdownDirectives.ts, codexFileCitations.ts and
/// codexArtifactTemplates.ts, web/src/markdown/markdownText.ts): `:codex-file-citation{path=… line_range_start=…}`
/// shows as a link to the file, `:codex-followup[label]{prompt=…}` as its label, and a `::artifact-template{…}` line
/// as a template card. A directive that doesn't resolve stays as written, and code keeps its text.
// ponytail: a line scan, not T3's parser: indented code blocks and links around a citation aren't seen, and attribute
// values keep their character references. Port `codexDirectiveSources`' tree walk if a reply shows one of those wrong.
public enum CodexDirectives {
    /// `CodexArtifactTemplate`.
    public struct Template: Equatable, Sendable {
        public var kind: String
        public var displayName: String
        public var galleryKind: String?
        public var skillDirectory: String
        public var skillName: String

        /// `codexArtifactTemplatePresentationLabel`.
        public var presentationLabel: String { CodexDirectives.kinds[kind]?.label ?? "" }
        /// `codexArtifactTemplateUsePrompt`.
        public var usePrompt: String { CodexDirectives.kinds[kind]?.prompt.replacingOccurrences(of: "{skill}", with: "$\(skillName)") ?? "" }
        /// What copying the card writes (`data-markdown-copy`, ChatMarkdown.tsx).
        public var copyText: String { "\(displayName) (\(presentationLabel))" }
    }

    static let templateScheme = "t3-artifact-template"

    static let kinds: [String: (label: String, prompt: String)] = [
        "document": ("Document template", "Create a document using this {skill} about…"),
        "presentation": ("Presentation template", "Create a presentation using the {skill} template about…"),
        "spreadsheet": ("Spreadsheet template", "Create a spreadsheet using this {skill} about…"),
        "site": ("Site template", "Create a Site using this {skill} about…"),
        "google-docs": ("Google Doc template", "Create a Google Doc using this {skill} about…"),
        "google-slides": ("Google Slides template", "Create a Google Slides presentation using this {skill} about…"),
        "google-sheets": ("Google Sheet template", "Create a Google Sheet using this {skill} about…"),
        "image": ("Image template", "Create an image using this {skill} of…"),
        "email": ("Email template", "Draft an email using this {skill} about…"),
        "slack": ("Slack template", "Draft a Slack message using this {skill} about…"),
    ]

    /// How the chat parses them: citations as links, follow-ups as their label, a template as a lone link the layout
    /// draws as its card.
    static func rendering(_ text: Substring) -> Substring {
        guard mayHave(text) else { return text }
        return rewrite(text, labelEscapes: true) { "[\(markdownLabel($0.displayName))](<\(templateURL($0))>)" }
    }

    /// `renderCodexDirectivesForCopy`: what copying a message and the minimap read, a template as its name and kind.
    public static func forCopy(_ text: String) -> String {
        guard mayHave(Substring(text)) else { return text }
        return String(rewrite(Substring(text), labelEscapes: false) { $0.copyText })
    }

    static func mayHave(_ text: Substring) -> Bool {
        text.utf8.firstRange(of: ":codex-".utf8) != nil || text.utf8.firstRange(of: "::artifact-template".utf8) != nil
    }

    /// The template a card's link names.
    public static func template(_ url: URL?) -> Template? {
        guard let url, url.scheme == templateScheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var attributes: [String: String] = [:]
        for item in items { attributes[item.name] = item.value }
        return resolveTemplate(attributes)
    }

    static func templateURL(_ template: Template) -> String {
        var components = URLComponents()
        components.scheme = templateScheme
        components.queryItems = [URLQueryItem(name: "artifact_kind", value: template.kind),
                                 URLQueryItem(name: "display_name", value: template.displayName),
                                 URLQueryItem(name: "skill_directory", value: template.skillDirectory),
                                 URLQueryItem(name: "skill_name", value: template.skillName)]
            + (template.galleryKind.map { [URLQueryItem(name: "gallery_kind", value: $0)] } ?? [])
        // Parentheses and spaces stay out of the destination, which sits in `<>`.
        return (components.string ?? "").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: ">", with: "%3E").replacingOccurrences(of: "<", with: "%3C")
    }

    // MARK: Scanning

    private static let citationName = Array("codex-file-citation".utf8)
    private static let followUpName = Array("codex-followup".utf8)
    private static let templateName = Array(":artifact-template".utf8)

    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

    /// Rewrites each directive outside code; `template` gives a template line's text.
    private static func rewrite(_ text: Substring, labelEscapes: Bool, depth: Int = 0, template: (Template) -> String) -> Substring {
        let b = Array(text.utf8)
        var out: [UInt8] = []
        var copied = 0, i = 0
        var fence: (char: UInt8, count: Int)?
        var lineStart = true
        func run(_ at: Int, _ c: UInt8) -> Int { var j = at; while j < b.count, b[j] == c { j += 1 }; return j - at }
        func emit(_ upTo: Int, _ replacement: String) {
            if out.isEmpty { out.reserveCapacity(b.count + 64) }
            out += b[copied..<upTo]; out += replacement.utf8
        }
        while i < b.count {
            if lineStart {
                lineStart = false
                let lineEnd = b[i...].firstIndex(of: 10) ?? b.count
                // Fences may sit in a quote or a list item, so any indent and `>` markers come before them.
                var j = i
                while j < lineEnd, b[j] == 32 || b[j] == 9 || b[j] == 62 { j += 1 }
                let c = j < lineEnd ? b[j] : 0
                if c == 96 || c == 126, case let n = run(j, c), n >= 3 {
                    if let open = fence {
                        if c == open.char, n >= open.count, b[(j + n)..<lineEnd].allSatisfy(isSpace) { fence = nil }
                    } else if !(c == 96 && b[(j + n)..<lineEnd].contains(96)) {
                        fence = (c, n)
                    }
                    i = lineEnd; continue
                }
                if fence != nil { i = lineEnd; continue }
                // `::artifact-template{…}`, a leaf directive: the whole line.
                if c == 58, lineEnd - j > templateName.count + 1, b[j + 1..<j + 1 + templateName.count].elementsEqual(templateName) {
                    let afterName = j + 1 + templateName.count
                    if let parsed = directiveTail(b, afterName, end: lineEnd), b[parsed.end..<lineEnd].allSatisfy(isSpace),
                       let resolved = resolveTemplate(parsed.attributes) {
                        emit(j, template(resolved))
                        copied = parsed.end; i = lineEnd; continue
                    }
                }
            }
            let c = b[i]
            switch c {
            case 10:
                lineStart = true; i += 1
            case 92:
                // A backslash before the line's end is a hard break; the next line may open a fence.
                i += i + 1 < b.count && b[i + 1] == 10 ? 1 : 2
            case 96:
                let n = run(i, 96)
                i = closingBackticks(b, from: i + n, count: n) ?? i + n
            case 58 where i == 0 || b[i - 1] != 58:
                guard let found = textDirective(b, at: i) else { i += 1; continue }
                let parsed = found.tail
                if let parsed, let replacement = inline(name: found.name, label: found.label.map { String(decoding: b[$0], as: UTF8.self) },
                                                         attributes: parsed.attributes, labelEscapes: labelEscapes, depth: depth, template: template) {
                    emit(i, replacement)
                    copied = parsed.end
                }
                // A follow-up left as written keeps the citations in its label as written too (#47967).
                if parsed == nil, found.name == followUpName, let label = found.label { i = label.upperBound + 1; continue }
                i = parsed?.end ?? i + 1
            default:
                i += 1
            }
        }
        guard !out.isEmpty else { return text }
        out += b[copied...]
        return Substring(String(decoding: out, as: UTF8.self))
    }

    /// The end of a code span opened by `count` backticks, or nil when none closes it before a blank line.
    private static func closingBackticks(_ b: [UInt8], from: Int, count: Int) -> Int? {
        var k = from
        while k < b.count {
            if b[k] == 96 {
                var m = k; while m < b.count, b[m] == 96 { m += 1 }
                if m - k == count { return m }
                k = m
            } else if b[k] == 10 {
                var m = k + 1; while m < b.count, b[m] == 32 || b[m] == 9 || b[m] == 13 { m += 1 }
                if m >= b.count || b[m] == 10 { return nil }
                k += 1
            } else {
                k += 1
            }
        }
        return nil
    }

    /// A `:codex-file-citation` or `:codex-followup` at `at`: its name, label and attributes. Nil when the name isn't
    /// one of them; nil attributes when the directive has none.
    private static func textDirective(_ b: [UInt8], at: Int) -> (name: [UInt8], label: Range<Int>?, tail: (attributes: [String: String], end: Int)?)? {
        for name in [citationName, followUpName] where at + 1 + name.count <= b.count && b[at + 1..<at + 1 + name.count].elementsEqual(name) {
            let after = at + 1 + name.count
            // `directiveNameEnds`: the end, whitespace, or punctuation other than `-` and `_`.
            if after < b.count {
                let c = b[after]
                let punctuation = (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
                guard isSpace(c) || (punctuation && c != 45 && c != 95) else { return nil }
            }
            let tail = directiveTail(b, after, end: b.count)
            // A label without attributes is still a directive, one that never resolves.
            let label = tail?.label ?? (after < b.count && b[after] == 91 ? labelEnd(b, open: after).map { (after + 1)..<$0 } : nil)
            return (name, label, tail.map { ($0.attributes, $0.end) })
        }
        return nil
    }

    /// The optional `[label]` then `{attributes}` after a name. Nil without attributes.
    private static func directiveTail(_ b: [UInt8], _ start: Int, end: Int) -> (label: Range<Int>?, attributes: [String: String], end: Int)? {
        var k = start
        var label: Range<Int>?
        if k < end, b[k] == 91 {
            guard let close = labelEnd(b, open: k), close < end else { return nil }
            label = (k + 1)..<close
            k = close + 1
        }
        guard k < end, b[k] == 123, let attributes = parseAttributes(b, open: k, end: end) else { return nil }
        return (label, attributes.values, attributes.end)
    }

    /// Whether a label shows any text once parsed (`textOf` in wordsHast.ts): comments and citations without a label
    /// of their own show none.
    private static func showsText(_ label: String) -> Bool {
        let b = Array(label.replacing(#/<!--[\s\S]*?-->/#, with: "").utf8)
        var i = 0
        while i < b.count {
            if b[i] == 58, let found = textDirective(b, at: i), found.name == citationName, found.label == nil, let tail = found.tail {
                i = tail.end
                continue
            }
            if !isSpace(b[i]) { return true }
            i += 1
        }
        return false
    }

    /// The `]` that closes the label at `open`: brackets nest and `\` escapes; a blank line ends it unclosed. So does
    /// 4 KB, so a text full of open labels isn't read to its end for each. A nested link's `(destination)` is skipped
    /// whole, since it may hold a `]` (#46155).
    private static func labelEnd(_ b: [UInt8], open: Int) -> Int? {
        var depth = 0, k = open
        let end = min(b.count, open + 4_096)
        while k < end {
            switch b[k] {
            case 92: k += 1
            case 91: depth += 1
            case 93:
                depth -= 1
                if depth == 0 { return k }
                if k + 1 < end, b[k + 1] == 40, let close = destinationEnd(b, open: k + 1, end: end) { k = close }
            case 10:
                var m = k + 1; while m < b.count, b[m] == 32 || b[m] == 9 || b[m] == 13 { m += 1 }
                if m >= b.count || b[m] == 10 { return nil }
            default: break
            }
            k += 1
        }
        return nil
    }

    /// The `)` that closes an inline link's `(destination "title")` at `open`, nil when none does before `end` or a
    /// line break: parentheses nest, `\` escapes, and `<…>` and quoted titles hold anything.
    private static func destinationEnd(_ b: [UInt8], open: Int, end: Int) -> Int? {
        var depth = 0, k = open + 1
        while k < end {
            switch b[k] {
            case 92: k += 1
            case 10: return nil
            // `<destination>` right after the parenthesis, or a title after a space.
            case 60 where k == open + 1, 34 where b[k - 1] == 32 || b[k - 1] == 9, 39 where b[k - 1] == 32 || b[k - 1] == 9:
                let close: UInt8 = b[k] == 60 ? 62 : b[k]
                var m = k + 1
                while m < end, b[m] != close, b[m] != 10 { if b[m] == 92 { m += 1 }; m += 1 }
                guard m < end, b[m] == close else { return nil }
                k = m
            case 40: depth += 1
            case 41:
                if depth == 0 { return k }
                depth -= 1
            default: break
            }
            k += 1
        }
        return nil
    }

    /// `{key=value key="value" key='value' #id .class}` (micromark-extension-directive). The last of a key wins.
    private static func parseAttributes(_ b: [UInt8], open: Int, end: Int) -> (values: [String: String], end: Int)? {
        var values: [String: String] = [:]
        var k = open + 1
        func isNameStart(_ c: UInt8) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 58 }
        func isName(_ c: UInt8) -> Bool { isNameStart(c) || (c >= 48 && c <= 57) || c == 45 || c == 46 }
        func isUnquoted(_ c: UInt8) -> Bool { !isSpace(c) && c != 34 && c != 39 && c != 60 && c != 61 && c != 62 && c != 96 && c != 125 }
        while true {
            while k < end, isSpace(b[k]) { k += 1 }
            guard k < end else { return nil }
            if b[k] == 125 { return (values, k + 1) }
            if b[k] == 35 || b[k] == 46 {
                k += 1
                let start = k
                while k < end, isUnquoted(b[k]), b[k] != 35, b[k] != 46 { k += 1 }
                if k == start { return nil }
            } else {
                guard isNameStart(b[k]) else { return nil }
                let start = k
                while k < end, isName(b[k]) { k += 1 }
                let key = String(decoding: b[start..<k], as: UTF8.self)
                var j = k
                while j < end, b[j] == 32 || b[j] == 9 { j += 1 }
                var value = ""
                if j < end, b[j] == 61 {
                    k = j + 1
                    while k < end, b[k] == 32 || b[k] == 9 { k += 1 }
                    guard k < end else { return nil }
                    if b[k] == 34 || b[k] == 39 {
                        let quote = b[k]
                        guard let close = b[(k + 1)..<end].firstIndex(of: quote) else { return nil }
                        value = String(decoding: b[(k + 1)..<close], as: UTF8.self)
                        k = close + 1
                    } else {
                        let start = k
                        while k < end, isUnquoted(b[k]) { k += 1 }
                        if k == start { return nil }
                        value = String(decoding: b[start..<k], as: UTF8.self)
                    }
                }
                values[key] = value
            }
            guard k < end, isSpace(b[k]) || b[k] == 125 else { return nil }
        }
    }

    private static func inline(name: [UInt8], label: String?, attributes: [String: String], labelEscapes: Bool,
                               depth: Int, template: (Template) -> String) -> String? {
        if name == citationName { return citationMarkdown(attributes) }
        // A follow-up shows its label, which may hold citations of its own.
        guard let label, attributes["prompt"].map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) == true,
              // A label that shows nothing, like a lone HTML comment or a citation without a label, keeps the
              // directive as written (#43471).
              showsText(label) else { return nil }
        let shown = depth < 8 ? String(rewrite(Substring(label), labelEscapes: labelEscapes, depth: depth + 1, template: template)) : label
        return labelEscapes ? escapingBlockStart(shown) : shown
    }

    /// `renderCodexInlineDirectivesAsMarkdown`'s label escapes: a label that would open a heading or a rule doesn't.
    static func escapingBlockStart(_ label: String) -> String {
        let chars = Array(label)
        var indent = 0
        while indent < chars.count, indent < 3, chars[indent] == " " { indent += 1 }
        guard indent < chars.count else { return label }
        let first = chars[indent]
        if first == "#" {
            var hashes = indent; while hashes < chars.count, chars[hashes] == "#" { hashes += 1 }
            if hashes - indent <= 6, hashes == chars.count || " \t\r\n".contains(chars[hashes]) {
                return String(chars[..<indent]) + "\\" + String(chars[indent...])
            }
        } else if first == "-" || first == "*" || first == "_" {
            let rest = chars[indent...]
            if rest.allSatisfy({ $0 == first || $0 == " " || $0 == "\t" }), rest.filter({ $0 == first }).count >= 3 {
                return String(chars[..<indent]) + "\\" + String(chars[indent...])
            }
        }
        return label
    }

    // MARK: File citations

    nonisolated(unsafe) private static let absoluteOrURI = /^(?:[a-z]:[\\\/]|[\\\/]|[a-z][a-z\d+.\-]*:\/\/|file:\/|sandbox:(?:\/|[a-z]:(?:[\\\/]|%(?:5c|2f))))/.ignoresCase()
    nonisolated(unsafe) private static let uncPath = /^\/\/[^\/\\]+[\\\/][^\/\\]/
    nonisolated(unsafe) private static let webURL = /^https?:\/\//.ignoresCase()
    nonisolated(unsafe) private static let entity = /&(?=#?[a-z\d]+;)/.ignoresCase()

    /// `resolveCodexFileCitationLink` then `codexFileCitationMarkdown`: `[name](<path#L12>)`.
    static func citationMarkdown(_ attributes: [String: String]) -> String? {
        guard let path = attributes["path"], !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // `positiveInteger`: a safe integer above zero; anything else means no line.
        let line = attributes["line_range_start"].flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.flatMap { $0 > 0 ? $0 : nil }
        // File URIs are percent-encoded already; every other path is literal.
        let decoded = path.lowercased().hasPrefix("file:/") ? path.removingPercentEncoding : nil
        let destination = destinationPath(path, encoded: decoded != nil)
        let href = line == nil || destination.contains("#") ? destination : "\(destination)#L\(line!)"
        return "[\(markdownLabel(label(decoded ?? path)))](<\(markdownDestination(href))>)"
    }

    /// `citationLabel`: the last path component.
    static func label(_ path: String) -> String {
        var normalized = path.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasSuffix("/") { normalized.removeLast() }
        let name = normalized.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? normalized
        return name.isEmpty ? (normalized.isEmpty ? "File" : normalized) : name
    }

    /// `markdownDestinationPath`.
    private static func destinationPath(_ path: String, encoded: Bool) -> String {
        if path.prefixMatch(of: webURL) != nil { return path }
        var destination = (encoded ? path : path.replacingOccurrences(of: "%", with: "%25"))
            .replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "?", with: "%3F")
        func encodeEdges(_ s: String) -> String {
            let leading = s.prefix { $0.isWhitespace }, trailing = s.dropFirst(leading.count).reversed().prefix { $0.isWhitespace }
            func enc(_ w: some Sequence<Character>) -> String {
                String(w).addingPercentEncoding(withAllowedCharacters: CharacterSet()) ?? ""
            }
            let middle = s.dropFirst(leading.count).dropLast(trailing.count)
            return enc(leading) + middle + enc(trailing.reversed())
        }
        destination = encodeEdges(destination)
        if path.prefixMatch(of: uncPath) != nil {
            return "\\\\" + destination.dropFirst(2).replacingOccurrences(of: "/", with: "\\")
        }
        if path.prefixMatch(of: absoluteOrURI) != nil {
            // A citation always names a file, so a POSIX path the link reading wouldn't take gets `file://`.
            return path.hasPrefix("/") && !path.hasPrefix("//") && FileLinks.parseLink(destination) == nil ? "file://\(destination)" : destination
        }
        // A colon before the first slash reads as a URI scheme.
        let beforeSlash = path.prefix { $0 != "/" }
        return beforeSlash.contains(":") || FileLinks.parseLink(destination) == nil ? "./\(destination)" : destination
    }

    private static func markdownLabel(_ value: String) -> String {
        var out = ""
        for c in value {
            switch c {
            case "\\", "[", "]", "*", "_", "`", "~", "<", "&", "|", "$", "^": out += "\\\(c)"
            case "\r": out += "&#13;"
            case "\n": out += "&#10;"
            case "\r\n": out += "&#13;&#10;"
            default: out.append(c)
            }
        }
        return out
    }

    private static func markdownDestination(_ value: String) -> String {
        var v = value.replacingOccurrences(of: "\\", with: "%5C")
        v = value.prefixMatch(of: webURL) != nil ? v.replacing(entity, with: "%26") : v.replacingOccurrences(of: "&", with: "%26")
        return v.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E").replacingOccurrences(of: "|", with: "%7C")
            .replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }

    // MARK: Templates

    /// `resolveCodexArtifactTemplate`.
    static func resolveTemplate(_ attributes: [String: String]) -> Template? {
        guard let kind = attributes["artifact_kind"], kinds[kind] != nil,
              let displayName = attributes["display_name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty,
              let directory = attributes["skill_directory"], isAbsoluteSkillDirectory(directory),
              let skill = attributes["skill_name"], skill.hasPrefix("artifact-template-") else { return nil }
        let gallery = attributes["gallery_kind"]
        if let gallery, gallery != "imagegen", gallery != "product-design" { return nil }
        return Template(kind: kind, displayName: displayName, galleryKind: gallery, skillDirectory: directory, skillName: skill)
    }

    nonisolated(unsafe) private static let windowsDrive = /^[A-Za-z]:[\\\/]/
    nonisolated(unsafe) private static let windowsUNC = /^(?:\\\\[^\\]+\\[^\\]+|\/\/[^\/]+\/[^\/]+)/

    private static func isAbsoluteSkillDirectory(_ value: String) -> Bool {
        (value.hasPrefix("/") && !value.hasPrefix("//")) || value.prefixMatch(of: windowsDrive) != nil || value.prefixMatch(of: windowsUNC) != nil
    }

    /// `codexArtifactTemplatePromptToAppend`: the prompt, unless the draft already ends with it.
    public static func promptToAppend(_ draft: String, _ template: Template) -> String? {
        let prompt = template.usePrompt
        let trimmed = draft.replacing(/\s+$/, with: "")
        guard trimmed.hasSuffix(prompt) else { return prompt }
        let before = trimmed.dropLast(prompt.count).last
        return before == nil || before!.isWhitespace ? nil : prompt
    }
}
