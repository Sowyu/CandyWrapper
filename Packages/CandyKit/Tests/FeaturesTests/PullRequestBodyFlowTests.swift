import Testing
@testable import Features

/// client-runtime pullRequestMarkdown.test.ts at 6360: fences and code spans the CommonMark flow settles, and
/// web wordsHast.test.ts's quoted definitions with wrapped labels (63c11eaa96).
struct PullRequestBodyFlowTests {
    typealias S = PullRequestBodySegments.Segment
    let video = S.attachment(url: "https://example.com/demo.mp4", media: .video, label: nil)

    /// A ``` four columns in is code under a top-level fence, but in a list item it closes a block when within three
    /// columns of the item's content, and further in it is code.
    @Test(arguments: [
        "  ```md\n\t```\nhttps://example.com/sample.mp4\n  ```",
        "- List\n\n  ```md\n  https://example.com/sample.mp4\n\t```",
        "- List\n\n  ```md\n  https://example.com/sample.mp4\n    ```",
        "- List\n\n  ```md\n\t\t```\n  https://example.com/sample.mp4\n  ```",
        "- List\n\n  ```md\n  https://example.com/sample.mp4\n\t\t```",
        "10. List\n\n    ```md\n\t\t```\n\t```",
        "- List\n\n\t\t```md\n\t\thttps://example.com/sample.mp4\n\t\t```\n\t\tmore code",
        "- ```md\n  x\n    ```\n  text\n  ```",
    ])
    func neverLiftsALinkInsideFencedCode(code: String) {
        #expect(PullRequestBodySegments.split("\(code)\n\nhttps://example.com/demo.mp4") == [.markdown(code), video])
    }

    @Test func closesACRLFFence() {
        let code = "```html\r\n<video src=\"https://example.com/example.mp4\"></video>\r\n```"
        #expect(PullRequestBodySegments.split("\(code)\r\n\r\nhttps://example.com/demo.mp4\r\n") == [.markdown(code), video])
    }

    @Test func noFenceWhoseInfoHoldsABacktick() {
        let upload = "https://github.com/user-attachments/assets/2f8c1a90-1b2c-4d5e-8f90-abcdef123456"
        let prose = "``` and ` are handled differently now."
        let code = "```\nhttps://example.com/demo.mp4\n```"
        #expect(PullRequestBodySegments.split("\(prose)\n\n\(upload)\n\n\(code)")
            == [.markdown(prose), .attachment(url: upload, media: .unknown, label: nil), .markdown(code)])
        for literal in ["```foo`\nhttps://example.com/demo.mp4\nbar```", "~~~ `ts`\nhttps://example.com/demo.mp4\n~~~"] {
            #expect(PullRequestBodySegments.split(literal) == [.markdown(literal)])
        }
    }

    @Test func keepsInlineLinksAndMediaExamplesInCode() {
        let body = "See [recording](https://drop.example.com/a.mp4) for context.\n\n```md\nhttps://drop.example.com/a.png\n```"
        #expect(PullRequestBodySegments.split(body) == [.markdown(body)])
    }

    /// Media in a code span that opened on an earlier line is part of the example; after a closed span it lifts.
    @Test func keepsMediaInACodeSpanFromAnEarlierLine() {
        let body = "Run ``\nhttps://example.com/demo.mp4\n`` to see it."
        #expect(PullRequestBodySegments.split(body) == [.markdown(body)])
        #expect(PullRequestBodySegments.split("Run `a`\nhttps://example.com/demo.mp4") == [.markdown("Run `a`"), video])
    }

    @Test(arguments: ["> [user\n> guide]: https://x.dev", "> > [user\r\n>   > guide]: https://x.dev"])
    func wrappedQuotedDefinitionsLeadEachRun(definition: String) {
        let s = PullRequestBodySegments.split("See [user guide].\n\nhttps://example.com/demo.mp4\n\nAgain [user guide].\n\n\(definition)")
        guard case .markdown(let first)? = s.first else { Issue.record("expected prose first"); return }
        #expect(first.hasPrefix("[user guide]: <https://x.dev>\n\n"))
    }
}
