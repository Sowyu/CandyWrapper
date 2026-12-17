import AppKit
import Testing
@testable import Features

/// `[text](#heading)` links, as 6316's markdownFragments.ts gives headings ids and resolves a click; the cases follow
/// ChunkedMarkdown.test.ts (#52927, #53186, #56562) inside one message.
struct MarkdownFragments6316Tests {
    static func anchors(_ markdown: String) -> [String] {
        var out: [String] = []
        func visit(_ block: MarkdownBlock) {
            switch block {
            case .paragraph(let r), .heading(_, let r): out += r.compactMap { $0.extras?.anchor }
            case .blockquote(let c), .alert(_, let c): c.forEach(visit)
            case .list(let l): l.items.forEach { $0.blocks.forEach(visit) }
            case .container(let c): c.blocks.forEach(visit)
            default: break
            }
        }
        MarkdownDocument(parsing: markdown).blocks.forEach(visit)
        return out
    }

    @Test func slugsFollowGitHub() {
        #expect(MarkdownFragments.slug("Hello World!") == "hello-world")
        #expect(MarkdownFragments.slug("  Café & Ünïcode 2 ") == "café--ünïcode-2")
        #expect(MarkdownFragments.slug("snake_case-ok (v2.1)") == "snake_case-ok-v21")
        #expect(MarkdownFragments.slug("日本語の見出し") == "日本語の見出し")
    }

    @Test func repeatedHeadingsCount() {
        #expect(Self.anchors("# Deployment\n\n## Deployment\n\n# Other\n\n[x](#deployment-1)")
            == ["user-content-deployment", "user-content-deployment-1", "user-content-other"])
    }

    /// An authored id keeps its name, and the heading after it numbers past it (#53186).
    @Test func authoredIDsAreReserved() {
        #expect(Self.anchors("# Deployment\n\n<a id=\"deployment-1\">Custom</a>\n\n# Deployment\n\n[x](#deployment-1)")
            == ["user-content-deployment", "user-content-deployment-1", "user-content-deployment-2"])
        // A heading with its own id gets no slug.
        #expect(Self.anchors("<h2 id=\"setup\">Install it</h2>\n\n[x](#setup)") == ["user-content-setup"])
    }

    /// Without a fragment link the reply pays nothing.
    @Test func noLinkNoIDs() {
        #expect(Self.anchors("# Deployment\n\nText with # signs and (#) and [a](https://x.dev/#frag)").isEmpty == false)
        #expect(Self.anchors("# Deployment\n\nText with # signs.").isEmpty)
        #expect(!MarkdownFragments.mayLinkFragments("# Deployment\n\nIssue #12 and C# code"))
        #expect(MarkdownFragments.mayLinkFragments("[a](#b)"))
        #expect(MarkdownFragments.mayLinkFragments("<a href=\"#b\">a</a>"))
        #expect(MarkdownFragments.mayLinkFragments("[a]\n\n[a]: #b"))
    }

    /// The sanitized id wins over an alias (#56562), then the id as written, then one equal without prefixes.
    @Test func targetsResolveAsT3Does() {
        let ids = ["user-content-deployment", "user-content-user-content-deployment"]
        #expect(MarkdownFragments.target("#deployment", in: ids) == "user-content-deployment")
        #expect(MarkdownFragments.target("#user-content-deployment", in: ids) == "user-content-user-content-deployment")
        #expect(MarkdownFragments.target("#user-content-deployment", in: ["user-content-deployment"]) == "user-content-deployment")
        #expect(MarkdownFragments.target("#missing", in: ids) == nil)
        #expect(MarkdownFragments.target("#caf%C3%A9", in: ["user-content-café"]) == "user-content-café")
        // Footnote calls and back links (wordsHast.test.ts:48).
        let notes = ["user-content-user-content-fnref-1", "user-content-user-content-fn-1"]
        #expect(MarkdownFragments.target("#user-content-fn-1", in: notes) == "user-content-user-content-fn-1")
        #expect(MarkdownFragments.target("#user-content-fnref-1", in: notes) == "user-content-user-content-fnref-1")
    }

    /// A click scrolls the heading to the top of the scroll view.
    @MainActor @Test func aClickScrollsToTheHeading() throws {
        let filler = (1...40).map { "Paragraph \($0) of filler text." }.joined(separator: "\n\n")
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
        view.setMarkdown("[Jump](#later)\n\n\(filler)\n\n## Later\n\nEnd.[^1]\n\n\(filler)\n\n[^1]: Note.")
        let height = view.layout(forWidth: 500).height
        view.frame.size.height = height
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        scroll.documentView = view
        let top = try #require(view.fragmentTop("#later"))
        #expect(top > 1000)
        #expect(view.followInternalLink(URL(string: "#later")!))
        #expect(abs(scroll.contentView.bounds.minY - top) < 1)
        // The footnote's back link reaches its call, and its call the note.
        let note = try #require(view.fragmentTop("#user-content-fn-1"))
        let call = try #require(view.fragmentTop("#user-content-fnref-1"))
        #expect(note > call && call > top)
        // A link to nothing does nothing, but stays in the message.
        #expect(view.followInternalLink(URL(string: "#nowhere")!))
        #expect(abs(scroll.contentView.bounds.minY - top) < 1)
    }
}
