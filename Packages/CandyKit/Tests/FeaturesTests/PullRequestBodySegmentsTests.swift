import Foundation
import Testing
@testable import Features

/// `splitPullRequestBody` and `gitHubMediaUrl` (6360 pullRequestMarkdown.test.ts, gitHubMedia.ts, #44042).
struct PullRequestBodySegmentsTests {
    typealias S = PullRequestBodySegments.Segment
    static let upload = "https://github.com/user-attachments/assets/2f8c1a90-1b2c-4d5e-8f90-abcdef123456"

    static let cases: [(String, [S])] = [
        // A GitHub upload lifts out untyped, with the prose around it kept.
        ("Before\n\n\(upload)\n\nAfter", [S.markdown("Before"), .attachment(url: upload, media: .unknown, label: nil), .markdown("After")]),
        // A labelled link keeps its label.
        ("[Demo clip](\(upload))", [.attachment(url: upload, media: .unknown, label: "Demo clip")]),
        ("[shot](https://example.com/a/shot.PNG)", [.attachment(url: "https://example.com/a/shot.PNG", media: .image, label: "shot")]),
        // A multi-line video tag.
        ("<video controls>\n  <source src=\"https://example.com/a.webm\">\n</video>", [.attachment(url: "https://example.com/a.webm", media: .video, label: nil)]),
        ("<video data-src=\"https://example.org/wrong.mp4\" src=\"https://example.org/right.mp4\"></video>",
         [.attachment(url: "https://example.org/right.mp4", media: .video, label: nil)]),
        ("<video src=https://example.org/demo.mp4?token=abc></video>", [.attachment(url: "https://example.org/demo.mp4?token=abc", media: .video, label: nil)]),
        ("<video src=\"https://example.org/a.mp4?x=1&amp;y=2\"></video>", [.attachment(url: "https://example.org/a.mp4?x=1&y=2", media: .video, label: nil)]),
        ("<video><source src=\"https://example.org/a.mp4?x=1&#38;y=2&#x26;z=3\"></video>", [.attachment(url: "https://example.org/a.mp4?x=1&y=2&z=3", media: .video, label: nil)]),
        ("<video data-src=\"https://example.org/wrong.mp4\"></video>", [.markdown("<video data-src=\"https://example.org/wrong.mp4\"></video>")]),
        // Commented-out sources never win.
        ("<video controls><!-- <source src=\"https://example.org/before.mp4\"> --><source src=\"https://example.org/after.mp4\"></video>",
         [.attachment(url: "https://example.org/after.mp4", media: .video, label: nil)]),
        // GitHub's img tag and ordinary links stay Markdown.
        ("<img width=\"1414\" alt=\"image\" src=\"\(upload)\" />", [.markdown("<img width=\"1414\" alt=\"image\" src=\"\(upload)\" />")]),
        ("https://example.com/page\n\n[the docs](https://example.com/docs)", [.markdown("https://example.com/page\n\n[the docs](https://example.com/docs)")]),
        // Code keeps its links.
        ("```\nhttps://example.com/demo.mp4\n```", [.markdown("```\nhttps://example.com/demo.mp4\n```")]),
        ("```html\r\n<video src=\"https://example.com/example.mp4\"></video>\r\n```\r\n\r\nhttps://example.com/demo.mp4\r\n",
         [.markdown("```html\r\n<video src=\"https://example.com/example.mp4\"></video>\r\n```"), .attachment(url: "https://example.com/demo.mp4", media: .video, label: nil)]),
        ("``` and ` are handled differently now.\n\n\(upload)", [.markdown("``` and ` are handled differently now."), .attachment(url: upload, media: .unknown, label: nil)]),
        ("~~~ `ts`\nhttps://example.com/demo.mp4\n~~~", [.markdown("~~~ `ts`\nhttps://example.com/demo.mp4\n~~~")]),
        ("    https://example.com/demo.mp4", [.markdown("    https://example.com/demo.mp4")]),
        // Comments hide media, even a fence inside them.
        ("<!--\nhttps://example.org/hidden.mp4\n```\n-->\n\nhttps://example.org/visible.mp4",
         [.markdown("<!--\nhttps://example.org/hidden.mp4\n```\n-->"), .attachment(url: "https://example.org/visible.mp4", media: .video, label: nil)]),
        // Only http(s) sources, and only the path names the file.
        ("<video src=\"javascript:alert(1)\"></video>", [.markdown("<video src=\"javascript:alert(1)\"></video>")]),
        ("https://example.com/report?file=demo.mp4", [.markdown("https://example.com/report?file=demo.mp4")]),
    ]

    @Test(arguments: cases)
    func split(body: String, expected: [S]) {
        #expect(PullRequestBodySegments.split(body) == expected)
    }

    /// A combining mark after a list item's fence once made the marker's column unreadable and crashed.
    @Test func combiningMarkAfterAFenceStaysText() {
        let body = "- ```\u{301}\n  https://example.com/demo.mp4\n  ```\n\nhttps://example.com/after.mp4"
        let s = PullRequestBodySegments.split(body)
        #expect(s.last == .attachment(url: "https://example.com/after.mp4", media: .video, label: nil))
        #expect(s.count == 2)
    }

    /// A video after a tab-indented example lifts, in short and long bodies (1fb3b52090, #45776).
    static let long = String(repeating: "a", count: 17_000)
    static let indentedExamples: [String] = [
        "Intro\n\n\t- ~~~\n\t  https://example.com/a.mp4\n\t  ~~~",
        "\u{FEFF}\t~~~\n\t\(long)",
        "<!--\n\(long)\n-->\n\t~~~",
        String(repeating: "Release notes.\n\n", count: 1100) + "\t~~~",
        "```\n\(long)\n```\n\t~~~",
        String(repeating: "100. Item\n", count: 1700) + "\n\t~~~",
    ]

    @Test(arguments: indentedExamples)
    func videoAfterAnIndentedExampleLifts(code: String) {
        let s = PullRequestBodySegments.split(code + "\n\nhttps://example.com/demo.mp4")
        #expect(s.count == 2)
        #expect(s.last == .attachment(url: "https://example.com/demo.mp4", media: .video, label: nil))
    }

    @Test func onlyAListStartingAtOneOpensAFenceInsideProse() {
        let body = "Intro\n2. ~~~\n   https://example.com/demo.mp4"
        for b in [body, String(repeating: "Release notes.\n\n", count: 1100) + body] {
            #expect(PullRequestBodySegments.split(b).last == .attachment(url: "https://example.com/demo.mp4", media: .video, label: nil))
        }
        for code in [body.replacingOccurrences(of: "2.", with: "1."), body.replacingOccurrences(of: "Intro\n", with: "Intro\n\n")] {
            #expect(PullRequestBodySegments.split(code) == [.markdown(code)])
        }
    }

    /// `<video "` repeated over a 64 KB line, and a 1 MB run of spaces, split in one quick pass.
    @Test func longLinesSplitQuickly() {
        let video = "<video " + String(repeating: "<video \"", count: 8 * 1024) + "></video>"
        let spaces = "a" + String(repeating: " ", count: 1_000_000) + "b"
        let clock = ContinuousClock()
        for body in [video, spaces, String(video.prefix(8 * 1024 - 16)) + "></video>"] {
            let took = clock.measure { #expect(PullRequestBodySegments.split(body) == [.markdown(body)]) }
            #expect(took < .seconds(1), "took \(took)")
        }
    }

    /// Reference definitions lead each prose run once media splits the body.
    @Test func definitionsFollowEachRun() {
        let body = "See [docs][1].\n\n\(Self.upload)\n\nAnd [again][1].\n\n[1]: https://example.com/docs"
        let s = PullRequestBodySegments.split(body)
        #expect(s.count == 3)
        #expect(s[0] == .markdown("[1]: https://example.com/docs\n\nSee [docs][1]."))
    }

    @Test(arguments: [
        (upload, upload, PullRequestBodySegments.Media?.some(.unknown)),
        ("https://www.github.com/o/r/assets/123/abc-def", "https://github.com/o/r/assets/123/abc-def", nil),
        ("https://github.com/o/r/blob/main/docs/shot.png", "https://raw.githubusercontent.com/o/r/main/docs/shot.png", nil),
        ("https://raw.githubusercontent.com/o/r/abc/x.mp4?raw=1", "https://raw.githubusercontent.com/o/r/abc/x.mp4?raw=1", nil),
    ])
    func gitHubMedia(url: String, fetch: String, kind: PullRequestBodySegments.Media?) {
        #expect(GitHubMedia.url(url) == GitHubMedia.Media(fetchURL: fetch, kind: kind))
    }

    @Test(arguments: ["http://github.com/user-attachments/assets/x", "https://objects.githubusercontent.com/a.png", "https://github.com/o/r/pull/1"])
    func notGitHubMedia(url: String) {
        #expect(GitHubMedia.url(url) == nil)
    }

    @Test(arguments: [("image/png", PullRequestBodySegments.Media?.some(.image)), (" Video/MP4 ", .video), ("text/html", nil), (nil, nil)])
    func contentKind(type: String?, kind: PullRequestBodySegments.Media?) {
        #expect(PullRequestHostMediaView.kind(contentType: type) == kind)
    }
}

/// Media tables (6360 pullRequestMarkdown.test.ts:387-466, #25988).
struct PullRequestBodyTableTests {
    typealias S = PullRequestBodySegments.Segment
    typealias C = PullRequestBodySegments.Cell
    static let before = "https://github.com/user-attachments/assets/c69c7c1c-ef2f-47dd-97e8-fe42e40712eb"
    static let after = "https://github.com/user-attachments/assets/1867b6ec-4f88-4248-b2df-6b0f9808105b"
    static let video = "https://example.com/a.mp4"

    @Test func beforeAfterTableStaysTogether() {
        let body = "Intro\n\n<table>\n<tr><th>Before</th><th>After</th></tr>\n<tr>\n<td>\n\n\(Self.before)\n\n</td>\n<td>\n\n\(Self.after)\n\n</td>\n</tr>\n</table>\n\nOutro"
        #expect(PullRequestBodySegments.split(body) == [
            .markdown("Intro"),
            .table([
                [C(header: true, segments: [.markdown("Before")]), C(header: true, segments: [.markdown("After")])],
                [C(header: false, segments: [.attachment(url: Self.before, media: .unknown, label: nil)]),
                 C(header: false, segments: [.attachment(url: Self.after, media: .unknown, label: nil)])],
            ]),
            .markdown("Outro"),
        ])
    }

    @Test func quotedGreaterThanStaysOutOfTheCell() {
        let s = PullRequestBodySegments.split("<table>\n<tr><td title=\"Before > after\">Caption</td><td>\n\n\(Self.video)\n\n</td></tr>\n</table>")
        guard case .table(let rows) = s.first else { Issue.record("expected a table"); return }
        #expect(rows[0][0].segments == [.markdown("Caption")])
    }

    @Test func tableWithoutMediaStaysMarkdown() {
        let body = "<table>\n<tr><td>a</td><td>b</td></tr>\n</table>"
        #expect(PullRequestBodySegments.split(body) == [.markdown(body)])
    }

    /// Anything but rows and cells: the table splits line by line, as before.
    static let unusable: [(String, String)] = [
        ("<table>\n<caption>Before upgrading</caption>\n<tr><td>", "</td></tr>\n</table>"),
        ("<table>\nBefore upgrading\n<tr><td>", "</td></tr>\n</table>"),
        ("<table>\n<tr>Before upgrading<td>", "</td></tr>\n</table>"),
        ("<table>\n<tr><td>\n<table>\n<tr><td>", "</td></tr>\n</table>\n</td></tr>\n</table>"),
        ("<table>\n<tr><td>", ""),
        ("<table>\n<tr><td colspan=\"2\">", "</td></tr>\n</table>"),
        ("<table>\n  <tr>\n    <th>\n      Before\n    </th>\n  </tr>\n  <tr><td>", "</td></tr>\n</table>"),
        ("<table>\n<tr><td>\n \tBefore\n</td><td>", "</td></tr>\n</table>"),
    ]

    @Test(arguments: unusable)
    func unusableTableSplitsLineByLine(open: String, close: String) {
        let expected: [S] = [.markdown(open), .attachment(url: Self.video, media: .video, label: nil)] + (close.isEmpty ? [] : [.markdown(close)])
        #expect(PullRequestBodySegments.split("\(open)\n\n\(Self.video)\n\n\(close)") == expected)
    }

    /// CRLF cells, as GitHub's web editor saves them (pullRequestMarkdown.test.ts:58-75).
    @Test func crlfTableCells() {
        let body = "- [x] After\n\r\n<table>\r\n<tr><td>\r\n\r\n- [ ] In a cell\r\n\r\n</td><td>\r\n\r\nhttps://example.com/b.mp4\r\n\r\n</td></tr>\r\n</table>\r\n- [ ] Last\n"
        #expect(PullRequestBodySegments.split(body) == [
            .markdown("- [x] After"),
            .table([[C(header: false, segments: [.markdown("- [ ] In a cell")]),
                     C(header: false, segments: [.attachment(url: "https://example.com/b.mp4", media: .video, label: nil)])]]),
            .markdown("- [ ] Last"),
        ])
    }

    /// The body's definitions reach prose inside a cell.
    @Test func definitionsReachCells() {
        let body = "<table>\n<tr><td>See [docs][1]</td><td>\n\n\(Self.video)\n\n</td></tr>\n</table>\n\n[1]: https://example.com/docs"
        guard case .table(let rows) = PullRequestBodySegments.split(body).first else { Issue.record("expected a table"); return }
        #expect(rows[0][0].segments == [.markdown("[1]: https://example.com/docs\n\nSee [docs][1]")])
    }

    /// Many tables and lines stay linear: each line is read for a table once.
    @Test func manyUnclosedTablesStayFast() {
        let body = String(repeating: "<table>\n<tr><td>\n", count: 20_000)
        let start = Date()
        #expect(PullRequestBodySegments.split(body).count == 1)
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
