import Foundation
import Testing
@testable import Features

/// Bare absolute file paths in prose link like `[path](path)` (T3 9e9bbb2eef #52923; cases from
/// packages/shared/src/markdownLinks.test.ts:360-416 at 6360).
struct BareFilePathTests {
    func paths(_ text: String) -> [String] { BareFilePaths.matches(in: text).map(\.path) }

    @Test func findsPathsInQuotes() {
        for text in ["see “/tmp/dir/file.ts” now", "see ‘/tmp/dir/file.ts’ now", "see «/tmp/dir/file.ts» now",
                     "see „/tmp/dir/file.ts” now", "see ‚/tmp/dir/file.ts‘ now", "see ‛/tmp/dir/file.ts’ now"] {
            #expect(paths(text) == ["/tmp/dir/file.ts"], "\(text)")
        }
    }

    @Test func endsAtAnEllipsisAndAtADashIntoTheNextWord() {
        #expect(paths("see /tmp/dir/file.ts… and more") == ["/tmp/dir/file.ts"])
        let cases = [
            ("see /tmp/dir/file.ts—the handler", "/tmp/dir/file.ts"),
            ("see /tmp/dir/file.ts:12–that one", "/tmp/dir/file.ts:12"),
            ("see /tmp/dir/file.ts—", "/tmp/dir/file.ts"),
            ("see /tmp/draft—final.md now", "/tmp/draft—final.md"),
            ("see /tmp/a—b/file.ts now", "/tmp/a—b/file.ts"),
            ("see /tmp/v1.2—old/file.ts now", "/tmp/v1.2—old/file.ts"),
            ("see /tmp/a.md—b.md now", "/tmp/a.md—b.md"),
            ("see /tmp/notes.2024—draft.md now", "/tmp/notes.2024—draft.md"),
            ("see /tmp/a.md—b.md:12 now", "/tmp/a.md—b.md:12"),
            ("see /tmp/draft—final.md#L12 now", "/tmp/draft—final.md#L12"),
            ("see (/tmp/draft—final.md) now", "/tmp/draft—final.md"),
        ]
        for (text, path) in cases { #expect(paths(text) == [path], "\(text)") }
    }

    @Test func skipsNamesWithHashOrQuestionMarksAndRoutes() {
        #expect(paths("see /home/u/issue#12/log.txt now") == [])
        #expect(paths("see /Users/me/What?.md now") == [])
        #expect(paths("Did you read /home/u/a.ts?") == ["/home/u/a.ts"])
        #expect(paths("GET /api/users.json returns them") == [])
        #expect(paths("see /tmp/a.md,/tmp/b.md") == ["/tmp/a.md", "/tmp/b.md"])
        #expect(paths("the /Users/me/Library/Application Support/x.json file") == [])
    }

    @Test func linksProseButNotCode() {
        let doc = MarkdownDocument(parsing: "Open /tmp/dir/file.ts now and `/tmp/x.ts` stays code.")
        guard case .paragraph(let runs)? = doc.blocks.first else { Issue.record("no paragraph"); return }
        #expect(runs.contains { $0.text == "/tmp/dir/file.ts" && $0.link?.absoluteString == "/tmp/dir/file.ts" })
        #expect(runs.contains { $0.text == "/tmp/x.ts" && $0.code && $0.link == nil })
    }

    /// Replies are untrusted and long: many candidates and long dash runs stay linear.
    @Test func longRepliesStayFast() {
        let dashes = "see /tmp/" + String(repeating: "a—", count: 20_000) + " end. "
        let many = String(repeating: "and /tmp/dir/file.ts, /api/x/y ", count: 5_000)
        let start = Date()
        #expect(BareFilePaths.matches(in: dashes).isEmpty)
        #expect(BareFilePaths.matches(in: many).count == 5_000)
        let seconds = Date().timeIntervalSince(start)
        print("BareFilePaths: \(dashes.count + many.count) characters in \(Int(seconds * 1000)) ms")
        #expect(seconds < 3)
    }
}
