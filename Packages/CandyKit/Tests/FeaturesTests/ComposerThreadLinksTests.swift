import Foundation
import Testing
import T3Protocol
@testable import Features

/// `replaceThreadLinks` and `threadLinkContextReferences` at T3 6347. The table's expected values come from running
/// T3's threadLinks.ts in node on these inputs, from the tests of #43563, #43547, #43552, #48482, #48123, #48091,
/// #48059 and #44812. The callback writes `{environment|thread|label}` for each link.
struct ComposerThreadLinksTests {
    static let oracle: [(String, String)] = [
        ("Live [old](t3-thread://v1/t1), literal `[old](t3-thread://v1/t1)`.\n```md\n<t3-thread://v2/local/t1>\n```\nAfter <t3-thread://v2/local/t1>",
         "Live {|t1|old}, literal `[old](t3-thread://v1/t1)`.\n```md\n<t3-thread://v2/local/t1>\n```\nAfter {local|t1|-}"), // 0
        ("> > ```md\n>> <t3-thread://v2/local/t1>\n>>```\n> > <t3-thread://v2/local/t1>",
         "> > ```md\n>> <t3-thread://v2/local/t1>\n>>```\n> > {local|t1|-}"), // 1
        ("> > > > > ```\n> > > > > <t3-thread://v2/local/t1> ```",
         "> > > > > ```\n> > > > > <t3-thread://v2/local/t1> ```"), // 2
        ("[Label\u{2028}> > example](t3-thread://v1/t1)",
         "{|t1|Label\u{2028}> > example}"), // 3
        ("\\``<t3-thread://v2/env-1/t1>`",
         "\\``<t3-thread://v2/env-1/t1>`"), // 4
        ("\\```<t3-thread://v2/env-1/t1>``",
         "\\```<t3-thread://v2/env-1/t1>``"), // 5
        ("See [label `](t3-thread://v2/local/t1)`",
         "See [label `](t3-thread://v2/local/t1)`"), // 6
        ("[see <https://example.com/a](t3-thread://v2/local/t1)>",
         "[see <https://example.com/a](t3-thread://v2/local/t1)>"), // 7
        ("Note [x `a](b)` see <t3-thread://v2/local/t1> in `src/app.ts`",
         "Note [x `a](b)` see {local|t1|-} in `src/app.ts`"), // 8
        (">> ```md\n> > <t3-thread://v2/local/hidden>\n>> ```\n> <t3-thread://v2/env-1/t1>",
         ">> ```md\n> > <t3-thread://v2/local/hidden>\n>> ```\n> {env-1|t1|-}"), // 9
        ("> > ~~~\n>> <t3-thread://v2/local/hidden>\n>> ~~~\n<t3-thread://v2/env-1/t1>",
         "> > ~~~\n>> <t3-thread://v2/local/hidden>\n>> ~~~\n{env-1|t1|-}"), // 10
        ("~~~\r<t3-thread://v2/local/t>\r~~~",
         "~~~\r<t3-thread://v2/local/t>\r~~~"), // 11
        ("~~~\r<t3-thread://v2/local/t>\r~~~\r<t3-thread://v2/local/after>",
         "~~~\r<t3-thread://v2/local/t>\r~~~\r{local|after|-}"), // 12
        ("```\r<t3-thread://v2/local/t>\r```",
         "```\r<t3-thread://v2/local/t>\r```"), // 13
        ("```\r<t3-thread://v2/local/t>\r```\r<t3-thread://v2/local/after>",
         "```\r<t3-thread://v2/local/t>\r```\r{local|after|-}"), // 14
        ("~~~\r\n<t3-thread://v2/local/t>\r\n~~~",
         "~~~\r\n<t3-thread://v2/local/t>\r\n~~~"), // 15
        ("~~~\r\n<t3-thread://v2/local/t>\r\n~~~\r\n<t3-thread://v2/local/after>",
         "~~~\r\n<t3-thread://v2/local/t>\r\n~~~\r\n{local|after|-}"), // 16
        ("```\r\n<t3-thread://v2/local/t>\r\n```",
         "```\r\n<t3-thread://v2/local/t>\r\n```"), // 17
        ("```\r\n<t3-thread://v2/local/t>\r\n```\r\n<t3-thread://v2/local/after>",
         "```\r\n<t3-thread://v2/local/t>\r\n```\r\n{local|after|-}"), // 18
        ("~~~\n<t3-thread://v2/local/t>\n~~~",
         "~~~\n<t3-thread://v2/local/t>\n~~~"), // 19
        ("~~~\n<t3-thread://v2/local/t>\n~~~\n<t3-thread://v2/local/after>",
         "~~~\n<t3-thread://v2/local/t>\n~~~\n{local|after|-}"), // 20
        ("```\n<t3-thread://v2/local/t>\n```",
         "```\n<t3-thread://v2/local/t>\n```"), // 21
        ("```\n<t3-thread://v2/local/t>\n```\n<t3-thread://v2/local/after>",
         "```\n<t3-thread://v2/local/t>\n```\n{local|after|-}"), // 22
        ("Stray ` tick\n> <t3-thread://v2/env-1/t1> and `code`",
         "Stray ` tick\n> {env-1|t1|-} and `code`"), // 23
        ("> Stray ` tick\n> > <t3-thread://v2/env-1/t1> and `code`",
         "> Stray ` tick\n> > {env-1|t1|-} and `code`"), // 24
        ("- Stray ` tick\n  > <t3-thread://v2/env-1/t1> and `code`",
         "- Stray ` tick\n  > {env-1|t1|-} and `code`"), // 25
        ("> Use `example\n> <t3-thread://v2/local/hidden> end`\n> <t3-thread://v2/env-1/t1>",
         "> Use `example\n> <t3-thread://v2/local/hidden> end`\n> {env-1|t1|-}"), // 26
        ("> > Use `example\n> > <t3-thread://v2/local/hidden> end`\n> > <t3-thread://v2/env-1/t1>",
         "> > Use `example\n> > <t3-thread://v2/local/hidden> end`\n> > {env-1|t1|-}"), // 27
        ("> Use `example\n<t3-thread://v2/local/hidden> end`\n<t3-thread://v2/env-1/t1>",
         "> Use `example\n<t3-thread://v2/local/hidden> end`\n{env-1|t1|-}"), // 28
        ("> Intro\nUse `example\n> <t3-thread://v2/local/hidden> end`\n> <t3-thread://v2/env-1/t1>",
         "> Intro\nUse `example\n> <t3-thread://v2/local/hidden> end`\n> {env-1|t1|-}"), // 29
        ("> > Intro\n> Use `example\n> > <t3-thread://v2/local/hidden> end`\n> > <t3-thread://v2/env-1/t1>",
         "> > Intro\n> Use `example\n> > <t3-thread://v2/local/hidden> end`\n> > {env-1|t1|-}"), // 30
        ("[https://app.t3.codes/threads/there/t1]( https://example.com \"Example\")",
         "[https://app.t3.codes/threads/there/t1]( https://example.com \"Example\")"), // 31
        ("[https://app.t3.codes/threads/there/t1](\n<https://example.com>)",
         "[https://app.t3.codes/threads/there/t1](\n<https://example.com>)"), // 32
        ("[https://app.t3.codes/threads/there/t1]( \"two words\")",
         "[https://app.t3.codes/threads/there/t1]( \"two words\")"), // 33
        ("[https://app.t3.codes/threads/there/t1](<https://example.com/a\\>b>)",
         "[https://app.t3.codes/threads/there/t1](<https://example.com/a\\>b>)"), // 34
        ("[https://app.t3.codes/threads/there/t1]( https://example.com/a(b(c))) https://app.t3.codes/threads/there/t1",
         "[https://app.t3.codes/threads/there/t1]( https://example.com/a(b(c))) {there|t1|-}"), // 35
        ("[https://app.t3.codes/threads/there/t1](https://example.com/a\\(b) https://app.t3.codes/threads/there/t1",
         "[https://app.t3.codes/threads/there/t1](https://example.com/a\\(b) {there|t1|-}"), // 36
        ("[https://app.t3.codes/threads/there/t1](https://example.com/a(b https://app.t3.codes/threads/there/t1)",
         "[{there|t1|-}](https://example.com/a(b {there|t1|-})"), // 37
        ("[https://app.t3.codes/threads/there/t1]( https://example.com) https://app.t3.codes/threads/there/t1",
         "[https://app.t3.codes/threads/there/t1]( https://example.com) {there|t1|-}"), // 38
        ("[https://app.t3.codes/threads/there/t1](t3-thread://v2/local/id \"Title\")",
         "[https://app.t3.codes/threads/there/t1](t3-thread://v2/local/id \"Title\")"), // 39
        ("[Example](https://app.t3.codes/threads/there/t1 \"say \\\"hi\\\"\")",
         "[Example](https://app.t3.codes/threads/there/t1 \"say \\\"hi\\\"\")"), // 40
        ("[https://app.t3.codes/threads/there/t1](https://example.com 'a \\'b')",
         "[https://app.t3.codes/threads/there/t1](https://example.com 'a \\'b')"), // 41
        ("[https://app.t3.codes/threads/there/t1](t3-thread://v2/there/t2 (My Title))",
         "[https://app.t3.codes/threads/there/t1](t3-thread://v2/there/t2 (My Title))"), // 42
        ("[https://app.t3.codes/threads/there/t1](t3-thread://v2/there/t2 (first\nsecond))",
         "[https://app.t3.codes/threads/there/t1](t3-thread://v2/there/t2 (first\nsecond))"), // 43
        ("[Example](https://app.t3.codes/threads/there/t1 \"first\r\nsecond\")",
         "[Example](https://app.t3.codes/threads/there/t1 \"first\r\nsecond\")"), // 44
        ("[x](https://example.com (a\r\rhttps://app.t3.codes/threads/there/t1))",
         "[x](https://example.com (a\r\r{there|t1|-}))"), // 45
        ("[x](https://example.com (a\n\nhttps://app.t3.codes/threads/there/t1))",
         "[x](https://example.com (a\n\n{there|t1|-}))"), // 46
        ("[x](https://example.com (a\n \t\nhttps://app.t3.codes/threads/there/t1))",
         "[x](https://example.com (a\n \t\n{there|t1|-}))"), // 47
        ("[x](https://example.com (a\r\n\r\nhttps://app.t3.codes/threads/there/t1))",
         "[x](https://example.com (a\r\n\r\n{there|t1|-}))"), // 48
        ("[x](https://example.com \"a\r\rhttps://app.t3.codes/threads/there/t1\")",
         "[x](https://example.com \"a\r\r{there|t1|-}\")"), // 49
        ("[x](https://example.com \"a\n\nhttps://app.t3.codes/threads/there/t1\")",
         "[x](https://example.com \"a\n\n{there|t1|-}\")"), // 50
        ("[x](https://example.com \"a\n \t\nhttps://app.t3.codes/threads/there/t1\")",
         "[x](https://example.com \"a\n \t\n{there|t1|-}\")"), // 51
        ("[x](https://example.com \"a\r\n\r\nhttps://app.t3.codes/threads/there/t1\")",
         "[x](https://example.com \"a\r\n\r\n{there|t1|-}\")"), // 52
        ("[x](https://example.com 'a\r\rhttps://app.t3.codes/threads/there/t1')",
         "[x](https://example.com 'a\r\r{there|t1|-}')"), // 53
        ("[x](https://example.com 'a\n\nhttps://app.t3.codes/threads/there/t1')",
         "[x](https://example.com 'a\n\n{there|t1|-}')"), // 54
        ("[x](https://example.com 'a\n \t\nhttps://app.t3.codes/threads/there/t1')",
         "[x](https://example.com 'a\n \t\n{there|t1|-}')"), // 55
        ("[x](https://example.com 'a\r\n\r\nhttps://app.t3.codes/threads/there/t1')",
         "[x](https://example.com 'a\r\n\r\n{there|t1|-}')"), // 56
        ("Example: <span title=\"https://app.t3.codes/threads/env/id\">Reference</span>; real: https://app.t3.codes/threads/env/id",
         "Example: <span title=\"https://app.t3.codes/threads/env/id\">Reference</span>; real: {env|id|-}"), // 57
        ("Example: <span title=\"<t3-thread://v2/env/id>\">Reference</span>; real: <t3-thread://v2/env/id>",
         "Example: <span title=\"<t3-thread://v2/env/id>\">Reference</span>; real: {env|id|-}"), // 58
        ("https://app.t3.codes/threads/env/id<span title=\"https://app.t3.codes/threads/env/id\">https://app.t3.codes/threads/env/id</span>",
         "{env|id|-}<span title=\"https://app.t3.codes/threads/env/id\">{env|id|-}</span>"), // 59
        ("[Target](https://app.t3.codes/threads/env/id)",
         "{env|id|Target}"), // 60
        ("[Target]( https://app.t3.codes/threads/env/id )",
         "{env|id|Target}"), // 61
        ("[Target](\thttps://app.t3.codes/threads/env/id\t)",
         "{env|id|Target}"), // 62
        ("[Target](\nhttps://app.t3.codes/threads/env/id\n)",
         "{env|id|Target}"), // 63
        ("[Target](\r\nhttps://app.t3.codes/threads/env/id\r\n)",
         "{env|id|Target}"), // 64
        ("[Target](\n \t\nhttps://app.t3.codes/threads/env/id)",
         "[Target](\n \t\n{env|id|-})"), // 65
        ("[Target](https://app.t3.codes/threads/env/id\n \t\n)",
         "[Target]({env|id|-}\n \t\n)"), // 66
        ("[Target](<https://app.t3.codes/threads/env/id>)",
         "{env|id|Target}"), // 67
        ("[Target]( <https://app.t3.codes/threads/env/id> )",
         "{env|id|Target}"), // 68
        ("[Target](\t<https://app.t3.codes/threads/env/id>\t)",
         "{env|id|Target}"), // 69
        ("[Target](\n<https://app.t3.codes/threads/env/id>\n)",
         "{env|id|Target}"), // 70
        ("[Target](\r\n<https://app.t3.codes/threads/env/id>\r\n)",
         "{env|id|Target}"), // 71
        ("[Target](\n \t\n<https://app.t3.codes/threads/env/id>)",
         "[Target](\n \t\n{env|id|-})"), // 72
        ("[Target](<https://app.t3.codes/threads/env/id>\n \t\n)",
         "[Target]({env|id|-}\n \t\n)"), // 73
        ("[Target](t3-thread://v2/env/id)",
         "{env|id|Target}"), // 74
        ("[Target]( t3-thread://v2/env/id )",
         "{env|id|Target}"), // 75
        ("[Target](\tt3-thread://v2/env/id\t)",
         "{env|id|Target}"), // 76
        ("[Target](\nt3-thread://v2/env/id\n)",
         "{env|id|Target}"), // 77
        ("[Target](\r\nt3-thread://v2/env/id\r\n)",
         "{env|id|Target}"), // 78
        ("[Target](\n \t\nt3-thread://v2/env/id)",
         "[Target](\n \t\nt3-thread://v2/env/id)"), // 79
        ("[Target](t3-thread://v2/env/id\n \t\n)",
         "[Target](t3-thread://v2/env/id\n \t\n)"), // 80
        ("[Target](<t3-thread://v2/env/id>)",
         "{env|id|Target}"), // 81
        ("[Target]( <t3-thread://v2/env/id> )",
         "{env|id|Target}"), // 82
        ("[Target](\t<t3-thread://v2/env/id>\t)",
         "{env|id|Target}"), // 83
        ("[Target](\n<t3-thread://v2/env/id>\n)",
         "{env|id|Target}"), // 84
        ("[Target](\r\n<t3-thread://v2/env/id>\r\n)",
         "{env|id|Target}"), // 85
        ("[Target](\n \t\n<t3-thread://v2/env/id>)",
         "[Target](\n \t\n{env|id|-})"), // 86
        ("[Target](<t3-thread://v2/env/id>\n \t\n)",
         "[Target]({env|id|-}\n \t\n)"), // 87
        ("[Original](t3-thread://v2/there/mcp:launch:qa(1))",
         "{there|mcp:launch:qa(1)|Original}"), // 88
        ("[Original](t3-thread://v2/there/feature(a(b)))",
         "{there|feature(a(b))|Original}"), // 89
        ("[Original](t3-thread://v2/there/feature\\(test\\))",
         "{there|feature(test)|Original}"), // 90
        ("[Original](t3-thread://v2/there/feature(test)",
         "[Original](t3-thread://v2/there/feature(test)"), // 91
        ("See https://app.t3.codes/threads/env/id. And https://app.t3.codes/threads/env/id/more and x=https://app.t3.codes/threads/env/id",
         "See {env|id|-}. And https://app.t3.codes/threads/env/id/more and x=https://app.t3.codes/threads/env/id"), // 92
        ("Plain v1 <t3-thread://v1/abc> and [named](t3-thread://v1/abc)",
         "Plain v1 {|abc|-} and {|abc|named}"), // 93
        ("\u{FEFF}```\n<t3-thread://v2/local/t>\n```\n<t3-thread://v2/local/u>",
         "\u{FEFF}```\n<t3-thread://v2/local/t>\n```\n{local|u|-}"), // 94
    ]

    @Test("finds thread links outside code as T3 6347 does", arguments: Array(oracle.enumerated()))
    func matchesT3(_ item: (offset: Int, element: (String, String))) {
        let (input, expected) = item.element
        let got = ComposerThreadLinks.replace(input) { link, label in "{\(link.environmentId ?? "")|\(link.threadId)|\(label ?? "-")}" }
        #expect(got == expected, "case \(item.offset)")
    }

    private func chip(_ env: String, _ id: String, _ title: String) -> String {
        ComposerContext.reference(.init(kind: "thread", contextId: ComposerContext.kindScopedId("thread", id), label: title))
    }

    @Test("pasted thread links become chips, titled from the copy, this app, then the link")
    func chips() {
        let url = "https://app.t3.codes/threads/env/id"
        let tag = "<span title=\"\(url)\">"
        let pasted = ComposerThreadLinks.contextReferences("\(url)\(tag)\(url)</span>", copied: [], title: { _, _ in "Target" })
        #expect(pasted.text == "\(chip("env", "id", "Target"))\(tag)\(chip("env", "id", "Target"))</span>")
        #expect(pasted.records == [ComposerContext.threadRecord(threadId: "id", title: "Target", environmentId: "env")])
        for padding in [" ", "\t", "\n", "\r\n"] {
            #expect(ComposerThreadLinks.contextReferences("[Target](\(padding)\(url)\(padding))", copied: [], title: { _, _ in "Target" }).text
                    == chip("env", "id", "Target"))
        }
        // A v1 link names no machine, so it stays a link.
        #expect(ComposerThreadLinks.contextReferences("<t3-thread://v1/id>", copied: [], title: { _, _ in "Target" }).records.isEmpty)
        let copied = ComposerContext.threadRecord(threadId: "id", title: "Copied", environmentId: "env")
        #expect(ComposerThreadLinks.contextReferences("<t3-thread://v2/env/id>", copied: [copied], title: { _, _ in "Here" }).text
                == chip("env", "id", "Copied"))
        #expect(ComposerThreadLinks.contextReferences("[Old \\[1\\]](t3-thread://v2/env/id)", copied: [], title: { _, _ in nil }).text
                == chip("env", "id", "Old 1"))
        // Threads on two machines can share an id; the second gets its own chip.
        let two = ComposerThreadLinks.contextReferences("<t3-thread://v2/a/id> <t3-thread://v2/b/id>", copied: [], title: { _, _ in "T" })
        #expect(two.records.count == 2)
        #expect(Set(two.records.compactMap { $0["contextId"]?.stringValue }).count == 2)
        // A link the import refuses stays as written.
        #expect(ComposerThreadLinks.contextReferences("<t3-thread://v2/env/id>", copied: [], title: { _, _ in "T" }, accept: { _ in nil }).text
                == "<t3-thread://v2/env/id>")
    }
}
