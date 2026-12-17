import AppKit
import Testing
import T3Protocol
@testable import Features

/// A file search opens to its matched lines by file (FileSearchResults.tsx at 5258, #42429).
@MainActor
struct FileSearchResultsTests {
    static func result(_ file: String, line: Int? = nil, preview: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["fileName": .string(file)]
        if let line { o["line"] = .number(Double(line)) }
        if let preview { o["preview"] = .string(preview) }
        return .object(o)
    }

    @Test func groupsByFileAndMarksThePattern() {
        let found = FileSearchResults(results: [
            Self.result("/repo/src/a.swift", line: 3, preview: "  let token = Token()  "),
            Self.result("/repo/b.md", line: 9, preview: "a TOKEN here"),
            Self.result("/repo/src/a.swift", line: 12, preview: "token()"),
            Self.result("/repo", preview: "(results truncated)"),
        ], pattern: "token", workspaceRoot: "/repo")
        // `formatWorkspaceRelativePath` names the workspace folder, as the work rows do.
        #expect(found.groups.map(\.path) == ["repo/src/a.swift", "repo/b.md", "repo"])
        #expect(found.groups[0].lines.map(\.number) == [3, 12] && found.groups[0].lines[0].text == "let token = Token()")
        #expect(found.groups[2].lines.isEmpty && found.groups[2].inlineNote == "(results truncated)")
        // A row the case-sensitive form misses shows the search ignored case, so every row marks every case (#52936).
        #expect(FileSearchResults.ranges("let token = Token()", found.matcher) == [NSRange(location: 4, length: 5), NSRange(location: 12, length: 5)])
        #expect(FileSearchResults.ranges("a TOKEN here", found.matcher) == [NSRange(location: 2, length: 5)])
        let exact = FileSearchResults(results: [Self.result("a", line: 1, preview: "token Token")], pattern: "token", workspaceRoot: nil)
        #expect(FileSearchResults.ranges("token Token", exact.matcher) == [NSRange(location: 0, length: 5)])
        // Long lines and risky patterns go unmarked.
        #expect(FileSearchResults.ranges(String(repeating: "token ", count: 200), found.matcher).isEmpty)
        // FileSearchResults.test.tsx at 6347 (#55549): anchors see the indentation, which never spends the limit.
        let indented = FileSearchResults.matcher("^ {2}TODO", lines: ["  TODO: check"])
        #expect(FileSearchResults.ranges("  TODO: check", indented) == [NSRange(location: 0, length: 4)])
        let marks = FileSearchResults.ranges(String(repeating: " ", count: 20) + "foo();", try? NSRegularExpression(pattern: #"\W"#))
        #expect(marks == [NSRange(location: 3, length: 1), NSRange(location: 4, length: 1), NSRange(location: 5, length: 1)])
        #expect(FileSearchResults.ranges(String(repeating: " ", count: 990) + String(repeating: "x", count: 20), try? NSRegularExpression(pattern: "x")).count == 20)
        #expect(FileSearchResults.backtracksSafely("foo.*bar"))
        #expect(!FileSearchResults.backtracksSafely("(a+)+b"))
        #expect(!FileSearchResults.backtracksSafely("a*b*"))
        #expect(!FileSearchResults.backtracksSafely("a|b|c|d|e"))
        #expect(FileSearchResults.ranges(String(repeating: "x", count: 30), try? NSRegularExpression(pattern: "x")).count == 20)
    }

    @Test func boxHeightFollowsTheSectionsAndCapsAt384() {
        let one = FileSearchResults(results: [Self.result("a.swift", line: 1, preview: "x")], pattern: "x", workspaceRoot: nil)
        let line = WorkDetailView.lineHeight
        // Border, `py-1.5`, the path line, `mt-0.5`, one matched line.
        #expect(FileSearchResultsView.height(one, width: 400) == 2 + 6 + line + 2 + line + 6)
        let many = FileSearchResults(results: (1...80).map { (n: Int) in Self.result("f\(n).swift", line: n, preview: "x") }, pattern: "x", workspaceRoot: nil)
        #expect(FileSearchResultsView.height(many, width: 400) == FileSearchResultsView.maxHeight)
    }
}
