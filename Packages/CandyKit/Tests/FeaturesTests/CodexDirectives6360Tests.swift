import Foundation
import Testing
@testable import Features

/// Codex directives as 6360's codexMarkdownDirectives.test.ts, codexFileCitations.test.ts and
/// timelineMinimapItems.test.ts (#43726, #53407) read them.
struct CodexDirectives6360Tests {
    static let citation = #":codex-file-citation{path="outputs/report.xlsx" purpose="output"}"#
    static let followUp = #":codex-followup[Prepare print version]{prompt="Prepare the document for printing."}"#
    static let template = #"::artifact-template{skill_name="artifact-template-hello-world" skill_directory="/Users/test/.codex/skills/artifact-template-hello-world" display_name="Hello World" artifact_kind="document"}"#

    static func links(_ markdown: String) -> [String] {
        var out: [String] = []
        func visit(_ block: MarkdownBlock) {
            switch block {
            case .paragraph(let r), .heading(_, let r): out += r.compactMap { $0.link?.absoluteString }
            case .list(let l): l.items.forEach { $0.blocks.forEach(visit) }
            case .blockquote(let c), .alert(_, let c): c.forEach(visit)
            default: break
            }
        }
        MarkdownDocument(parsing: markdown).blocks.forEach(visit)
        return out
    }

    @Test(arguments: [
        // path, line, Markdown
        ("/workspace/outputs/issue-2387-sparse-diagonal.xlsx", nil, "[issue-2387-sparse-diagonal.xlsx](</workspace/outputs/issue-2387-sparse-diagonal.xlsx>)"),
        ("src/main.ts", "42", "[main.ts](<src/main.ts#L42>)"),
        ("reports/100% #1? draft.md", "7", "[100% #1? draft.md](<reports/100%25 %231%3F draft.md#L7>)"),
        ("https://example.com/report.pdf", nil, "[report.pdf](<https://example.com/report.pdf>)"),
        ("https://example.com/main.ts#L10", "20", "[main.ts#L10](<https://example.com/main.ts#L10>)"),
        (#"C:\Users\test\report.md"#, nil, #"[report.md](<C:%5CUsers%5Ctest%5Creport.md>)"#),
        ("outputs/report.xlsx", "0", "[report.xlsx](<outputs/report.xlsx>)"),
        ("a:b/c.ts", nil, "[c.ts](<./a:b/c.ts>)"),
        ("notes_[draft].md", nil, #"[notes\_\[draft\].md](<notes_[draft].md>)"#),
    ] as [(String, String?, String)])
    func citations(path: String, line: String?, expected: String) {
        var attributes = ["path": path]
        if let line { attributes["line_range_start"] = line }
        #expect(CodexDirectives.citationMarkdown(attributes) == expected)
    }

    @Test func blankPathsStayText() {
        #expect(CodexDirectives.citationMarkdown(["path": "  "]) == nil)
        #expect(CodexDirectives.forCopy(#":codex-file-citation{path=""}"#) == #":codex-file-citation{path=""}"#)
    }

    @Test(arguments: [
        ("Created \(citation).\n\n\(template)\n\n- \(followUp)",
         "Created [report.xlsx](<outputs/report.xlsx>).\n\nHello World (Document template)\n\n- Prepare print version"),
        ("- \(followUp)\n- :codex-followup[Review **document**]{prompt=\"Review it.\"}", "- Prepare print version\n- Review **document**"),
        // Code keeps its text, in spans and fences.
        ("`\(citation)` and ``a ` \(citation)``", "`\(citation)` and ``a ` \(citation)``"),
        ("```\n\(citation)\n```\n\(citation)", "```\n\(citation)\n```\n[report.xlsx](<outputs/report.xlsx>)"),
        // Not the names, an escaped colon, a follow-up without a prompt or label, `::` before a text name.
        ("Meeting at 10:30 :codex-file-citations{path=a.ts}", "Meeting at 10:30 :codex-file-citations{path=a.ts}"),
        (#"\:codex-file-citation{path=a.ts}"#, #"\:codex-file-citation{path=a.ts}"#),
        (":codex-followup[Go]{other=x} :codex-followup[ ]{prompt=x}", ":codex-followup[Go]{other=x} :codex-followup[ ]{prompt=x}"),
        ("::codex-file-citation{path=a.ts}", "::codex-file-citation{path=a.ts}"),
        // Over-indented list items still render them (#43726).
        ("1. Item\n\n      \(followUp)", "1. Item\n\n      Prepare print version"),
        // Unquoted and single-quoted values; a citation inside a follow-up's label.
        (":codex-file-citation{path=src/a.ts line_range_start='3'}", "[a.ts](<src/a.ts#L3>)"),
        (":codex-followup[Open \(citation)]{prompt=go}", "Open [report.xlsx](<outputs/report.xlsx>)"),
        // An invalid template stays as written.
        (#"::artifact-template{skill_name="x" skill_directory="/s" display_name="X" artifact_kind="document"}"#,
         #"::artifact-template{skill_name="x" skill_directory="/s" display_name="X" artifact_kind="document"}"#),
    ])
    func copies(markdown: String, expected: String) {
        #expect(CodexDirectives.forCopy(markdown) == expected)
    }

    @Test func chatEscapesLabelsThatWouldOpenABlock() {
        #expect(String(CodexDirectives.rendering(":codex-followup[# Not a heading]{prompt=x}")) == "\\# Not a heading")
        #expect(String(CodexDirectives.rendering(":codex-followup[* * *]{prompt=x}")) == "\\* * *")
        #expect(String(CodexDirectives.rendering(":codex-followup[#tag]{prompt=x}")) == "#tag")
    }

    @Test func chatShowsCitationsAsFileLinksAndTemplatesAsCards() {
        #expect(Self.links("See :codex-file-citation{path=\"/repo/src/app.ts\" line_range_start=\"12\"}.") == ["/repo/src/app.ts#L12"])
        let blocks = MarkdownDocument(parsing: "Before\n\n\(Self.template)\n\nAfter").blocks
        #expect(blocks.count == 3)
        guard case .paragraph(let runs) = blocks[1], let url = runs.first?.link else { Issue.record("no card paragraph"); return }
        let template = CodexDirectives.template(url)
        #expect(template == CodexDirectives.Template(kind: "document", displayName: "Hello World", galleryKind: nil,
                                                     skillDirectory: "/Users/test/.codex/skills/artifact-template-hello-world",
                                                     skillName: "artifact-template-hello-world"))
        #expect(template?.usePrompt == "Create a document using this $artifact-template-hello-world about…")
    }

    @Test func useTemplateAppendsItsPromptOnce() throws {
        let template = try #require(CodexDirectives.resolveTemplate(["artifact_kind": "slack", "display_name": " Standup ", "skill_directory": "C:\\skills",
                                                                     "skill_name": "artifact-template-standup"]))
        let prompt = "Draft a Slack message using this $artifact-template-standup about…"
        #expect(template.displayName == "Standup")
        #expect(CodexDirectives.promptToAppend("", template) == prompt)
        #expect(CodexDirectives.promptToAppend("Hi \(prompt)  ", template) == nil)
        #expect(CodexDirectives.promptToAppend("x\(prompt)", template) == prompt)
    }

    /// Follow-ups inside follow-ups, and labels nobody closes, stay bounded.
    @Test func hostileDirectivesAreBounded() {
        let nested = String(repeating: ":codex-followup[", count: 120) + "x" + String(repeating: "]{prompt=a}", count: 120)
        #expect(String(CodexDirectives.rendering(Substring(nested))).contains("x"))
        let open = String(repeating: ":codex-followup[", count: 20_000)
        let start = Date()
        #expect(CodexDirectives.rendering(Substring(open)) == open)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    /// A fence after a hard break is still a fence.
    @Test func directivesInAFenceAfterAHardBreakStay() {
        let text = "a\\\n```\n\(Self.citation)\n```"
        #expect(CodexDirectives.rendering(Substring(text)) == text)
    }

    /// timelineMinimapItems.test.ts (#53407): citations and follow-ups read as the chat shows them, a template as its name.
    @Test func minimapReadsDirectivesAsShown() {
        let item = ThreadMinimapItem(id: "turn-1", rowIndex: 0,
                                     userText: #"Is <div class="x"> in :codex-file-citation{path="/repo/src/app.ts" line_range_start="12"} or `:codex-file-citation{path="/a.ts"}`?"#,
                                     assistantText: #"See :codex-file-citation{path="/repo/src/app.ts" line_range_start="12"} and :codex-followup[**run** `vp test`]{prompt="Run the tests"}."#
                                         + "\n\n" + #"::artifact-template{skill_name="artifact-template-hello-world" skill_directory="/skills/hello" display_name="Hello World" artifact_kind="document"}"#)
        #expect(item.resolvedPreview.assistant == "See app.ts and run vp test. Hello World (Document template)")
        #expect(item.resolvedPreview.user?.hasSuffix(#"in app.ts or :codex-file-citation{path="/a.ts"}?"#) == true)
    }
}
