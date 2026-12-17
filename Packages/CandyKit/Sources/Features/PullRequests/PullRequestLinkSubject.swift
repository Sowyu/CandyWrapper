import Foundation
import T3Protocol

/// The comment or commit a pull request link names, for its hover card (`PullRequestLinkSubject`,
/// 6360 pullRequestDetail.logic.ts:740-883).
public enum PullRequestLinkSubject: Equatable, Sendable {
    case comment(author: PullRequestActor?, createdAt: String, reviewState: String?, excerpt: String?, rightToLeft: Bool)
    case commit(PullRequestCommit)

    /// `pullRequestLinkSubject`: nil for the pull request itself or a comment the activity doesn't hold.
    public static func resolve(_ url: String, activity: PullRequestActivity) -> PullRequestLinkSubject? {
        if let oid = PullRequestAnchor.linkCommit(url) {
            return activity.commits.first { $0.oid.lowercased() == oid }.map { .commit($0) }
        }
        guard case .timeline(let raw) = PullRequestAnchor.parse(url) else { return nil }
        let threadComments = activity.reviewThreads.flatMap(\.comments)
        let anchor = PullRequestAnchor.resolveReview(raw, commentURLs: activity.comments.map(\.url),
                                                     threadComments: threadComments.map { ($0.url, $0.createdAt, $0.reviewUrl) })
        let comment = activity.comments.first { PullRequestAnchor.matches(anchor, url: $0.url) }
        let found = comment.map { ($0.author, $0.createdAt, $0.body) }
            ?? threadComments.first { PullRequestAnchor.matches(anchor, url: $0.url) }.map { ($0.author, $0.createdAt, $0.body) }
        guard let (author, createdAt, body) = found else { return nil }
        // The comment renders GitHub's emoji shortcodes, so its excerpt does too.
        let github = URL(string: url)?.host?.lowercased().hasSuffix("github.com") == true
        let e = excerpt(body, githubEmoji: github)
        return .comment(author: author, createdAt: createdAt, reviewState: comment?.reviewState, excerpt: e.text, rightToLeft: e.rightToLeft)
    }

    static let excerptLength = 280

    /// `markdownExcerpt`: the words of a body without markup, HTML tags, images, code blocks or footnotes, cut
    /// at 279 UTF-16 units on a whole character. The direction is read from the prose with inline code masked.
    public static func excerpt(_ body: String, githubEmoji: Bool) -> (text: String?, rightToLeft: Bool) {
        // ponytail: the body is parsed whole, cap it if a giant comment makes hovering slow.
        let blocks = MarkdownDocument(parsing: String(body.prefix(100_000)), preservesLineBreaks: false).blocks
        var words = "", prose = ""
        func add(_ s: String, masked: String? = nil) { words += s; prose += masked ?? s }
        func runs(_ r: [InlineRun]) {
            for run in r {
                if run.isBreak || run.image != nil { add(" "); continue }
                if run.extras?.footnote == true { continue }
                if run.code { add(run.text, masked: String(run.text.map { $0.isWhitespace ? $0 : "·" })); continue }
                add(githubEmoji ? GitHubEmoji.expand(run.text) : run.text)
            }
        }
        // A list of blocks, not recursion: raw HTML can nest deeper than the stack.
        var pending: [MarkdownBlock?] = blocks.reversed().flatMap { [nil, $0] }
        while let next = pending.popLast() {
            guard let block = next else { add(" "); continue }
            var children: [MarkdownBlock] = []
            switch block {
            case .paragraph(let r), .heading(_, let r): runs(r)
            case .list(let list): children = list.items.flatMap(\.blocks)
            case .blockquote(let b), .alert(_, let b): children = b
            case .table(let t): for row in [t.header] + t.rows { for cell in row { runs(cell); add(" ") } }
            case .container(let c):
                if case .footnotes = c.kind { continue }
                runs(c.summaryRuns); add(" "); children = c.blocks
            case .code, .rule, .image, .math: add(" ")
            }
            pending += children.reversed().flatMap { [nil, $0] }
        }
        func squeeze(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let text = squeeze(words), shown = squeeze(prose)
        if text.isEmpty { return (nil, false) }
        if text.utf16.count <= excerptLength { return (text, rightToLeft(shown)) }
        // Swift's Character is a grapheme cluster, so the cut never splits a flag or joined emoji.
        var units = 0, end = text.startIndex
        for i in text.indices {
            units += text[i].utf16.count
            if units > excerptLength - 1 { break }
            end = text.index(after: i)
        }
        let kept = String(text[..<end]).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        return (kept + "…", rightToLeft(String(shown.prefix(kept.count))))
    }

    static let rtlLetter = #"[\x{0590}-\x{08FF}\x{FB1D}-\x{FDFF}\x{FE70}-\x{FEFC}\x{10800}-\x{10FFF}\x{1E800}-\x{1EFFF}]"#

    /// `textDirection` (shared/src/textDirection.ts:42-64): each sentence follows its main language by word count,
    /// the text follows most of its sentences; ties go to the whole-text word count, then the first word.
    static func rightToLeft(_ prose: String) -> Bool {
        // `markdownProseDirection` leaves URLs out.
        let text = prose.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: [.regularExpression, .caseInsensitive])
        guard text.range(of: rtlLetter, options: .regularExpression) != nil else { return false }
        func word(_ w: Substring) -> Bool? {
            guard let letter = w.first(where: \.isLetter) else { return nil }
            return String(letter).range(of: rtlLetter, options: .regularExpression) != nil
        }
        func majority(_ units: [Bool?], tie: (() -> Bool?)? = nil) -> Bool? {
            let known = units.compactMap { $0 }
            let rtl = known.filter { $0 }.count, ltr = known.count - rtl
            if rtl == ltr { return tie.map { $0() } ?? known.first }
            return rtl > ltr
        }
        func words(_ s: String) -> [Substring] {
            s.replacingOccurrences(of: "(?<=\(rtlLetter))/(?=\(rtlLetter))", with: " ", options: .regularExpression)
                .split(whereSeparator: { $0.isWhitespace || $0 == "\u{200B}" || $0 == "\u{2013}" || $0 == "\u{2014}" })
        }
        let sentences = text.replacingOccurrences(of: #"(?<=[.!?؟．！？])(?<!\b(?:e[.．]g|i[.．]e)[.．])[\s​]+|\n+"#, with: "\n",
                                                  options: [.regularExpression, .caseInsensitive]).split(separator: "\n")
        return majority(sentences.map { majority(words(String($0)).map(word)) }, tie: { majority(words(text).map(word)) }) == true
    }
}
