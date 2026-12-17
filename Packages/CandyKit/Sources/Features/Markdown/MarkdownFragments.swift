import Foundation

/// `[text](#heading)` links inside a message, as 6316 resolves them (components/chat/markdownFragments.ts): headings
/// get GitHub's slug with the sanitizer's `user-content-` prefix and a `-n` suffix past ids already taken
/// (`rehypeHeadingIds`), and a click scrolls to the first element whose id matches (`findMarkdownFragmentTarget`).
enum MarkdownFragments {
    static let prefix = "user-content-"

    /// Whether `text` may hold a link to a fragment: `](#`, `="#`, `='#` or a reference definition's `]: #`. Replies
    /// without one skip the heading pass.
    static func mayLinkFragments(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { b in
            // `memchr`, since every streamed delta asks this about the whole reply.
            guard let base = b.baseAddress else { return false }
            var from = 1
            while from < b.count, let hit = memchr(base + from, Int32(UInt8(ascii: "#")), b.count - from) {
                let i = UnsafeRawPointer(hit) - UnsafeRawPointer(base)
                from = i + 1
                let c = b[i - 1]
                if c == UInt8(ascii: "(") || c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") { return true }
                if c == UInt8(ascii: " "), i >= 2, b[i - 2] == UInt8(ascii: ":") { return true }
            }
            return false
        } ?? text.contains("#")
    }

    /// GitHub keeps Ruby's `\p{Word}`, spaces and hyphens (`githubHeadingSlug`).
    static func slug(_ text: String) -> String {
        var out = ""
        for scalar in text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars {
            let p = scalar.properties
            let keep = scalar == " " || scalar == "-" || p.isAlphabetic || p.isJoinControl
                || [.nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation].contains(p.generalCategory)
            if keep { out.unicodeScalars.append(scalar == " " ? "-" : scalar) }
        }
        return out
    }

    /// Gives every heading without an id an empty anchor run carrying its generated id.
    static func applyHeadingIDs(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        var namer = HeadingNamer(taken: explicitIDs(blocks))
        return assignHeadingIDs(blocks) { namer.id(for: $0) }
    }

    /// Every id raw HTML sets in `blocks`, in document order.
    static func explicitIDs(_ blocks: [MarkdownBlock]) -> [String] {
        var ids: [String] = []
        blocks.forEach { visitRuns($0) { runs in for run in runs { if let id = run.extras?.anchor { ids.append(id) } } } }
        return ids
    }

    /// `rehypeHeadingIds`' counter, kept across the pieces of a long file so a repeated heading in a later piece gets
    /// the suffix it gets in the whole document (#52927), and an id raw HTML sets anywhere is taken (#53186).
    struct HeadingNamer {
        var taken: Set<String>
        var next: [String: Int] = [:]
        init(taken: some Sequence<String>) { self.taken = Set(taken) }
        mutating func id(for slug: String) -> String {
            var count = next[slug] ?? 0
            var id = MarkdownFragments.prefix + slug
            while taken.contains(id) { count += 1; id = "\(MarkdownFragments.prefix)\(slug)-\(count)" }
            next[slug] = count
            taken.insert(id)
            return id
        }
    }

    /// Gives each heading without an id the id `name` returns for its slug, in document order; nil leaves it bare.
    static func assignHeadingIDs(_ blocks: [MarkdownBlock], _ name: (String) -> String?) -> [MarkdownBlock] {
        func ids(_ block: MarkdownBlock) -> MarkdownBlock {
            switch block {
            case .heading(let level, var runs):
                guard runs.first?.extras?.anchor == nil else { return block }
                let slug = slug(runs.map { $0.isBreak ? " " : $0.text }.joined())
                guard !slug.isEmpty, let id = name(slug) else { return block }
                var marker = InlineRun(text: "")
                var e = InlineExtras(); e.anchor = id
                marker.extras = e
                runs.insert(marker, at: 0)
                return .heading(level: level, runs)
            case .blockquote(let c): return .blockquote(c.map(ids))
            case .alert(let kind, let c): return .alert(kind, c.map(ids))
            case .list(var list):
                list.items = list.items.map { var item = $0; item.blocks = item.blocks.map(ids); return item }
                return .list(list)
            case .container(var c):
                c.blocks = c.blocks.map(ids)
                return .container(c)
            default: return block
            }
        }
        return blocks.map(ids)
    }

    /// The id `href` (`#…`) scrolls to among `ids`, in document order: the sanitized id first, then the id as written,
    /// then one that matches with every `user-content-` prefix dropped from both.
    static func target(_ href: String, in ids: [String]) -> String? {
        let encoded = href.hasPrefix("#") ? String(href.dropFirst()) : href
        let decoded = encoded.removingPercentEncoding ?? encoded
        let normalized = legacy(decoded)
        if ids.contains(prefix + decoded) { return prefix + decoded }
        return ids.first { $0 == decoded || legacy($0) == normalized }
    }

    private static func legacy(_ id: String) -> String {
        var id = Substring(id)
        while id.hasPrefix(prefix) { id = id.dropFirst(prefix.count) }
        return String(id)
    }

    private static func visitRuns(_ block: MarkdownBlock, _ body: ([InlineRun]) -> Void) {
        switch block {
        case .paragraph(let r), .heading(_, let r): body(r)
        case .blockquote(let c), .alert(_, let c): c.forEach { visitRuns($0, body) }
        case .list(let list): list.items.forEach { $0.blocks.forEach { visitRuns($0, body) } }
        case .table(let t): (t.header + t.rows.flatMap { $0 }).forEach(body)
        case .container(let c):
            if case .details(let summary, _) = c.kind { body(summary) }
            c.blocks.forEach { visitRuns($0, body) }
        default: break
        }
    }
}
