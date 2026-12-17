import AppKit
import Testing
@testable import Features

/// GFM footnotes as 6316's Words renders them: mdast-util-to-hast's numbered calls and back links, with the ids
/// wordsHast.ts:928-950 prefixes, the section at the end in citation order, and index.css:2344-2370's look.
struct MarkdownFootnotes6316Tests {
    static func html(_ markdown: String) -> String { MarkdownHTML6316Tests.html(markdown) }

    @Test func callsNumberInCitationOrderAndTheListFollows() {
        #expect(Self.html("Text[^b] and[^a].\n\n[^a]: First.\n[^b]: Two words here.")
            == "p(Text[<sup>#user-content-user-content-fnref-b#1</sup>](#user-content-fn-b) and[<sup>#user-content-user-content-fnref-a#2</sup>](#user-content-fn-a).) "
            + "footnotes{ol[li(p(#user-content-user-content-fn-b#Two words here. [↩](#user-content-fnref-b))) "
            + "li(p(#user-content-user-content-fn-a#First. [↩](#user-content-fnref-a)))]}")
    }

    @Test func aSecondCallGetsItsOwnBackLink() {
        #expect(Self.html("One[^x], two[^x].\n\n[^x]: Note.")
            == "p(One[<sup>#user-content-user-content-fnref-x#1</sup>](#user-content-fn-x), two[<sup>#user-content-user-content-fnref-x-2#1</sup>](#user-content-fn-x).) "
            + "footnotes{ol[li(p(#user-content-user-content-fn-x#Note. [↩](#user-content-fnref-x) [↩²](#user-content-fnref-x-2)))]}")
    }

    /// `[^1]: Note.` alone on its line is also a link reference definition to CommonMark; GFM reads a footnote.
    @Test func aOneWordDefinitionStaysAFootnote() {
        #expect(Self.html("See[^1].\n\n[^1]: Note.")
            == "p(See[<sup>#user-content-user-content-fnref-1#1</sup>](#user-content-fn-1).) footnotes{ol[li(p(#user-content-user-content-fn-1#Note. [↩](#user-content-fnref-1)))]}")
    }

    @Test func labelsMatchWithoutCase() {
        #expect(Self.html("A[^Note].\n\n[^note]: Text.").contains("footnotes{ol[li(p(#user-content-user-content-fn-note#Text."))
    }

    @Test func undefinedCallsAndUnusedDefinitions() {
        // A call with no definition stays text; a definition nobody cites shows nowhere.
        #expect(Self.html("A[^missing].\n\n[^other]: Unused.") == "p(A[^missing].)")
        #expect(Self.html("Plain [^ x] text.") == "p(Plain [^ x] text.)")
    }

    @Test func definitionsInCodeStayCode() {
        #expect(Self.html("```\n[^1]: code\n```\n\nA[^1].") == "code[text]([^1]: code) p(A[^1].)")
        #expect(Self.html("Use `[^1]` here.\n\n[^1]: Def.") == "p(Use `[^1]` here.)")
    }

    @Test func callsInListsAndTablesLink() {
        let html = Self.html("- item[^1]\n\n| a |\n|---|\n| cell[^2] |\n\n[^1]: One.\n[^2]: Two.")
        #expect(html.hasPrefix("ul[li(p(item[<sup>#user-content-user-content-fnref-1#1</sup>](#user-content-fn-1)))] table[a;cell[<sup>#user-content-user-content-fnref-2#2</sup>](#user-content-fn-2)]"))
        #expect(html.hasSuffix("footnotes{ol[li(p(#user-content-user-content-fn-1#One. [↩](#user-content-fnref-1))) li(p(#user-content-user-content-fn-2#Two. [↩](#user-content-fnref-2)))]}"))
    }

    /// Sent messages read footnotes too, while their HTML stays text.
    @Test func sentMessagesNumberFootnotes() {
        let blocks = MarkdownDocument(parsing: "Hi[^1]\n\n[^1]: There", preservesLineBreaks: true).blocks
        #expect(MarkdownHTML6316Tests.describe(blocks).hasSuffix("footnotes{ol[li(p(#user-content-user-content-fn-1#There [↩](#user-content-fnref-1)))]}"))
    }

    /// The section sits 20pt under the text with a rule, in 12pt muted text.
    @MainActor @Test func theSectionLaysOutUnderARule() {
        let plain = MarkdownLayout(document: MarkdownDocument(parsing: "Text."), width: 500)
        let noted = MarkdownLayout(document: MarkdownDocument(parsing: "Text[^1].\n\n[^1]: Note."), width: 500)
        #expect(noted.height > plain.height + 20 + 13)
        #expect(noted.blockTops.count == 2)
    }
}
