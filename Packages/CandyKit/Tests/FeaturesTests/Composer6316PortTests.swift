import AppKit
import Testing
@testable import Features

/// The composer fixes of the 6316 catch-up, against T3's composerTrigger.test.ts and composerInlineTokens.test.ts.
@MainActor
struct Composer6316PortTests {
    private func end(_ s: String) -> Int { (s as NSString).length }
    private func detect(_ s: String) -> ComposerTrigger? { ComposerTriggers.detect(s, cursor: end(s)) }
    private func sources(_ s: String) -> [String] { ComposerInlineTokens.collect(s).map(\.source) }

    @Test func pricesDoNotOpenTheSkillMenu() {
        for text in ["budget $9.99", "*about $20/month*", "**Total: $5**", "~~was $10~~", "it costs \"around $5k\"",
                     "it costs “around $5k”", "budget $5k…", "es kostet „rund €50“", "es kostet »rund €50«", "a £1.2bn",
                     "about $40mn", "worth $3tn.", "only $5+tax", "£20+VAT/month", "$5-10", "$1,000+", "$3/1M",
                     "$8/user/month", "$5-", "$20/", "($5)", "价格，$5"] {
            #expect(detect(text) == nil, "\(text)")
        }
        #expect(detect("$")?.kind == .skill)
        #expect(detect("use $ui") == ComposerTrigger(kind: .skill, query: "ui", rangeStart: 4, rangeEnd: 7))
    }

    @Test func menusOpenAfterUnicodeSpacesAndFullWidthPunctuation() {
        for space in ["\u{3000}", "\u{00A0}", "\u{2003}"] {
            let prefix = "日本語\(space)"
            for (token, kind, query) in [("@src", ComposerTriggerKind.path, "src"), ("#123", .pullRequest, "123"),
                                         ("$review", .skill, "review"), ("/model", .slashCommand, "model")] {
                let text = prefix + token
                #expect(detect(text) == ComposerTrigger(kind: kind, query: query, rangeStart: end(prefix), rangeEnd: end(text)), "\(text)")
            }
        }
        #expect(detect("请用，$review") == ComposerTrigger(kind: .skill, query: "review", rangeStart: 3, rangeEnd: 10))
        #expect(detect("请看，@src") == ComposerTrigger(kind: .path, query: "src", rangeStart: 3, rangeEnd: 7))
        let second = "请看，@src/a.ts，@b"
        #expect(detect(second) == ComposerTrigger(kind: .path, query: "b", rangeStart: end("请看，@src/a.ts，"), rangeEnd: end(second)))
        #expect(detect("@docs/说明，草稿")?.query == "docs/说明，草稿")
        // `#` after an opening bracket, ASCII or full-width.
        #expect(detect("(#12") == ComposerTrigger(kind: .pullRequest, query: "12", rangeStart: 1, rangeEnd: 4))
        #expect(detect("（#12") == ComposerTrigger(kind: .pullRequest, query: "12", rangeStart: 1, rangeEnd: 4))
        #expect(detect("https://example.com/#123") == nil)
        #expect(detect("# Heading") == nil)
        // Emoji before the sigil keep their UTF-16 width in the range.
        let emoji = "👍🏽\u{3000}@a"
        #expect(detect(emoji) == ComposerTrigger(kind: .path, query: "a", rangeStart: end("👍🏽\u{3000}"), rangeEnd: end(emoji)))
    }

    @Test func lineReferencesOpenNoFileSearch() {
        for text in ["@app/_components/table.tsx:266-271???", "Check @terminal-1:12", "See @app.ts:42.", "@file.swift:12"] {
            #expect(detect(text) == nil, "\(text)")
        }
        #expect(detect("@file.swift:")?.kind == .path)
        #expect(detect("@C:")?.kind == .path)
    }

    @Test func mentionsDropTrailingPunctuation() {
        func one(_ text: String) -> ComposerInlineToken? { ComposerInlineTokens.collect(text).first }
        #expect(one("Read @AGENTS.md. Thanks")?.range == NSRange(location: 5, length: 10))
        #expect(one("see @AGENTS.md, please")?.kind == .mention(path: "AGENTS.md"))
        #expect(one("(see @AGENTS.md). Next")?.source == "@AGENTS.md")
        #expect(one("Check @dir/file(1). Next")?.kind == .mention(path: "dir/file(1)"))
        #expect(one("Read @\"AGENTS.md.\" Thanks")?.kind == .mention(path: "AGENTS.md."))
        #expect(ComposerInlineTokens.collect("Ignore @... and @expo/ui, next").isEmpty)
        for (text, value, start) in [("看 @AGENTS.md。 谢谢", "AGENTS.md", 2), ("（看 @AGENTS.md）。 谢谢", "AGENTS.md", 3),
                                     ("See @AGENTS.md… then", "AGENTS.md", 4), ("看 @文档（旧）。 谢谢", "文档（旧）", 2),
                                     ("(see @foo（1) next", "foo（1", 5)] {
            let t = one(text)
            #expect(t?.kind == .mention(path: value), "\(text)")
            #expect(t?.range == NSRange(location: start, length: 1 + end(value)), "\(text)")
        }
    }

    @Test func fileLinksKeepTheirChipNextToPunctuation() {
        #expect(sources("Check [a.md](a.md). Thanks") == ["[a.md](a.md)"])
        #expect(ComposerInlineTokens.collect("(see [a.md](a.md)), next").first?.range == NSRange(location: 5, length: 12))
        #expect(sources("Check [a.md](a.md).x next").isEmpty)
        #expect(ComposerInlineTokens.collect("看 [a.md](a.md)。谢谢").first?.range == NSRange(location: 2, length: 12))
        #expect(ComposerInlineTokens.collect("看（[a.md](a.md)）谢谢").first?.range == NSRange(location: 2, length: 12))
        for mark in ["…", "’", "”", "»"] { #expect(sources("See [a.md](a.md)\(mark) then") == ["[a.md](a.md)"]) }
        for quotes in ["\"", "'", "“”", "‘’", "«»", "»«", "„“", "‚‘", "‹›", "›‹"] {
            let open = String(quotes.first!), close = String(quotes.last!)
            #expect(ComposerInlineTokens.collect("See \(open)[a.md](a.md)\(close) ").first?.range == NSRange(location: 5, length: 12), "\(quotes)")
        }
        #expect(ComposerInlineTokens.collect("[a.md](資料（[旧]/a.md) ").first?.kind == .mention(path: "資料（[旧]/a.md"))
        #expect(ComposerInlineTokens.collect("Look **at [a.md](a.md)** now").first?.range == NSRange(location: 10, length: 12))
        #expect(ComposerInlineTokens.collect("~~[a.md](a.md)~~ now").first?.range == NSRange(location: 2, length: 12))
        #expect(ComposerInlineTokens.collect("[a&#91;b&#93;.md](a[b].md) ").first?.kind == .mention(path: "a[b].md"))
        let unclosed = String(repeating: "（[a.md](aaaaaaaa", count: 3_000)
        #expect(ComposerInlineTokens.collect("\(unclosed) （[b.md](b.md)）").first?.range == NSRange(location: end(unclosed) + 2, length: 12))
    }

    @Test func skillsAcceptPunctuationAndEmphasis() {
        #expect(sources("请用 $review，$council ") == ["$review", "$council"])
        #expect(sources("请用（$review）和（$council） ") == ["$review", "$council"])
        #expect(sources("预算$100，$review ") == ["$review"])
        #expect(sources("请用 $review\u{3000}$council ") == ["$review", "$council"])
        #expect(sources("Use $review, then $council. ") == ["$review", "$council"])
        #expect(sources("Use $review.") == ["$review"])
        #expect(sources("Use $review:") == [])
        #expect(ComposerInlineTokens.collect("Look **at $review** now").first?.range == NSRange(location: 10, length: 7))
        #expect(ComposerInlineTokens.collect("~~$review~~ now").first?.range == NSRange(location: 2, length: 7))
        #expect(ComposerInlineTokens.collect("Use $plugin:skill now").first?.kind == .skill(name: "plugin:skill"))
        for money in ["Raised $40mn and €40mn, then £1bn and $3tn now", "Budget is $50-100k, or $5k-10k now"] {
            #expect(ComposerInlineTokens.collect(money).isEmpty, "\(money)")
        }
    }
}
