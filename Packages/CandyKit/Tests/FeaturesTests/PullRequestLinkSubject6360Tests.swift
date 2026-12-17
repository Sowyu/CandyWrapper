import Foundation
import Testing
import T3Protocol
@testable import Features

/// T3 6360 pullRequestDetail.logic.test.ts, `pullRequestLinkSubject` and `markdownExcerpt`.
@Suite struct PullRequestLinkSubject6360Tests {
    func excerpt(_ body: String, emoji: Bool = true) -> String? { PullRequestLinkSubject.excerpt(body, githubEmoji: emoji).text }

    @Test func excerptKeepsWordsAndDropsMarkup() {
        #expect(excerpt("Looks good :tada: but keep `:tada:` in code.") == "Looks good 🎉 but keep :tada: in code.")
        #expect(excerpt("Looks good :tada:", emoji: false) == "Looks good :tada:")
        #expect(excerpt("Patch looks fine.<br>Needs a rebase.") == "Patch looks fine. Needs a rebase.")
        #expect(excerpt("Linux<img src=\"a.png\">Windows") == "Linux Windows")
        #expect(excerpt("<details><summary>Logs</summary>Build failed</details>") == "Logs Build failed")
        #expect(excerpt("Please re**start** the job.") == "Please restart the job.")
        #expect(excerpt("Run `make`.\n\nThen check CI.") == "Run make. Then check CI.")
        #expect(excerpt("Linux![passing](https://example.com/a.svg)Windows") == "Linux Windows")
        #expect(excerpt("# Plan\n- **one**\n- two  \nthree\n\n| a | b |\n|---|---|") == "Plan one two three a b")
        #expect(excerpt("```swift\nlet x = 1\n```\nAfter") == "After")
        #expect(excerpt("   \n<!-- x -->") == nil)
    }

    @Test func alertMarkersGoOnlyFromRealAlerts() {
        #expect(excerpt("Keep `[!NOTE]` in the file.") == "Keep [!NOTE] in the file.")
        #expect(excerpt("> [!NOTE]\n> Real alert.") == "Real alert.")
        #expect(excerpt("Keep [!WARNING] in prose.") == "Keep [!WARNING] in prose.")
    }

    @Test func deepHTMLAndFootnotes() {
        let deep = String(repeating: "<div>", count: 10_000) + "deep" + String(repeating: "</div>", count: 10_000)
        #expect(excerpt(deep) == "deep")
        #expect(excerpt("Fixed it.[^1]\n\n[^1]: The note.") == "Fixed it.")
    }

    @Test func cutsOnWholeCharacters() {
        let long = String(repeating: "a", count: 278) + "🇺🇸 tail"
        let cut = excerpt(long)!
        #expect(cut == String(repeating: "a", count: 278) + "…")
        let words = String(repeating: "word ", count: 80)
        let e = excerpt(words)!
        #expect(e.hasSuffix("…") && !e.hasSuffix(" …") && e.utf16.count <= 280)
        #expect(excerpt("e\u{301}" + String(repeating: "b", count: 300))!.hasPrefix("e\u{301}"))
    }

    @Test func direction() {
        #expect(PullRequestLinkSubject.excerpt(":tada: تم!", githubEmoji: true).rightToLeft)
        #expect(!PullRequestLinkSubject.excerpt("Looks good", githubEmoji: true).rightToLeft)
        // Code reads as no letters, so one Arabic word outvotes the English identifiers.
        #expect(PullRequestLinkSubject.excerpt("`some long identifier` تم", githubEmoji: true).rightToLeft)
    }

    func activity(comments: [PullRequestComment] = [], threads: [PullRequestReviewThread] = [], commits: [PullRequestCommit] = []) throws -> PullRequestActivity {
        var json: [String: Any] = ["commentCount": comments.count, "commentsTruncated": false, "comments": [], "reviewThreads": [], "commits": []]
        json["comments"] = try comments.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        json["reviewThreads"] = try threads.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        json["commits"] = try commits.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        return try JSONDecoder().decode(PullRequestActivity.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func resolvesCommentsAndCommits() throws {
        let pr = "https://github.com/o/r/pull/7"
        let c = PullRequestComment(id: "1", kind: "review", author: nil, body: "Ship it :rocket:", createdAt: "2026-12-01T00:00:00Z",
                                   url: pr + "#pullrequestreview-5", reviewState: "APPROVED")
        let oid = String(repeating: "ab", count: 20)
        let a = try activity(comments: [c], commits: [PullRequestCommit(oid: oid, messageHeadline: "Fix", committedDate: "2026-12-01T00:00:00Z")])
        #expect(PullRequestLinkSubject.resolve(pr + "#pullrequestreview-5", activity: a)
                == .comment(author: nil, createdAt: c.createdAt, reviewState: "APPROVED", excerpt: "Ship it 🚀", rightToLeft: false))
        if case .commit(let found)? = PullRequestLinkSubject.resolve(pr + "/commits/" + oid, activity: a) { #expect(found.messageHeadline == "Fix") } else { Issue.record("no commit") }
        #expect(PullRequestLinkSubject.resolve(pr, activity: a) == nil)
        #expect(PullRequestLinkSubject.resolve(pr + "#issuecomment-9", activity: a) == nil)
    }
}
