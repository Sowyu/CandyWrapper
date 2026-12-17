import AppKit
import Testing
@testable import Features

/// T3's file chip rules, cases from packages/shared/src/markdownLinks.test.ts and fileLinks.test.ts.
struct FileLinksTests {
    @Test(arguments: ["線性代數/考試.pdf", "資料/", "cafe\u{301}/re\u{301}sume\u{301}.md:12:3", "épreuves/été.md", "notes/ملف.md"])
    func unicodeFileDestinations(_ href: String) {
        let meta = FileLinks.resolveLink(href, cwd: "/tmp/workspace")
        #expect(meta != nil)
        #expect(meta?.workspaceRelativePath != nil)
    }

    @Test(arguments: [
        ("src\\main.ts", "src/main.ts"), ("conf.d/nginx.conf", "conf.d/nginx.conf"), ("script.pl:10", "script.pl:10"),
        ("node.meta", nil), ("Recorded evidence here: /tmp/image.png", nil), ("origin/main", nil), ("127.0.0.1:3000", nil),
        ("example.com/index.html", nil), ("example.pl/index.html", nil), ("z-ai/glm-5.3", nil), ("z-ai/glm-5.3:12", nil),
        ("python/3.12", nil), ("Qwen/Qwen2.5-Coder", nil), ("meta-llama/Llama-3.1-8B", nil), ("share/man/ls.1", "share/man/ls.1"),
        ("usr/lib/libfoo.so.1", "usr/lib/libfoo.so.1"), ("vendor/jquery-3.6.0.min.js", "vendor/jquery-3.6.0.min.js"),
        ("./models/glm-5.3", "./models/glm-5.3"), ("/tmp/cw-approval-demo", "/tmp/cw-approval-demo"),
        ("patches/", nil), ("src/utils.d/", nil),
    ] as [(String, String?)])
    func inlineCodeCandidates(_ source: String, _ expected: String?) {
        #expect(FileLinks.inlineCodeCandidate(source) == expected)
    }

    /// T3 3669 runs candidates through parseMarkdownFileLink as well (markdown-links.ts:47-54).
    @Test(arguments: [
        ("cancel", nil), ("textcolor", nil), ("tag{2}", nil), ("cases", nil),
        (#"\cancel"#, nil), (#"\textcolor"#, nil), (#"\tag{2}"#, nil), (#"\cases"#, nil),
        ("/cancel", nil), ("/textcolor", nil), ("/tag{2}", nil),
        ("docs/space.md", "/Users/me/repo/docs/space.md"),
        ("App/Sources/Foo.swift", "/Users/me/repo/App/Sources/Foo.swift"),
        ("~/CandyWrapper-research/notes", "/Users/me/CandyWrapper-research/notes"),
        ("space.md", nil), ("./space.md", "/Users/me/repo/./space.md"),
        ("native-math-2026-10-27", nil),
        ("./native-math-2026-10-27", "/Users/me/repo/./native-math-2026-10-27"),
        ("/tmp/native-math-2026-10-27", "/tmp/native-math-2026-10-27"),
    ] as [(String, String?)])
    func inlineCodeLinkValidation(_ source: String, _ expectedPath: String?) {
        #expect(FileLinks.resolveInlineCode(source, cwd: "/Users/me/repo")?.filePath == expectedPath)
    }

    @MainActor @Test func latexCommandsStayCodeBesideFileChips() {
        let doc = MarkdownDocument(parsing: #"`cancel` `textcolor` `tag{2}` `cases` `\cancel` `\textcolor` `\tag{2}` `\cases` `docs/space.md` `~/CandyWrapper-research/notes` `space.md` `./space.md` `native-math-2026-10-27` `./native-math-2026-10-27`"#)
        let layout = MarkdownLayout(document: doc, width: 900, cwd: "/Users/me/repo")
        #expect(layout.fileChips.map(\.meta.filePath) == [
            "/Users/me/repo/docs/space.md", "/Users/me/CandyWrapper-research/notes",
            "/Users/me/repo/./space.md", "/Users/me/repo/./native-math-2026-10-27",
        ])
    }

    @Test(arguments: [
        ("/Users/julius/project/AGENTS.md", "/Users/julius/project/AGENTS.md"), ("/usr/local/bin/tool", "/usr/local/bin/tool"),
        ("/tmp/favicons/", "/tmp/favicons/"), ("file:///Users/julius/project/file%2520name.md", "/Users/julius/project/file%20name.md"),
        ("file://localhost/home/me/notes.md", "/home/me/notes.md"), ("apps/mobile/src/index.ts:10", "apps/mobile/src/index.ts"),
        ("docs/My%20Folder/checklist.xml", "docs/My Folder/checklist.xml"), ("./scripts/deploy", "./scripts/deploy"),
        ("~/notes/today.md", "~/notes/today.md"), ("AGENTS.md", "AGENTS.md"), ("script.ts:10", "script.ts"),
        ("/tmp/clip%23one.mp4#t=2", "/tmp/clip#one.mp4"), ("patches/", "patches/"), ("docs/My%20Folder/", "docs/My Folder/"),
    ])
    func linkDestinations(_ href: String, _ path: String) {
        #expect(FileLinks.parseLink(href)?.path == path)
    }

    @Test(arguments: ["", "#anchor", "//cdn.example.com/clip.mp4", "https://example.com/docs", "mailto:someone@example.com",
                      "/chat/settings", "/chat/settings#L3", "/app#L1", "readme", "TODO:12"])
    func notLinks(_ href: String) {
        #expect(FileLinks.parseLink(href) == nil)
    }

    /// `/repo/../x` starts with the root but escapes it (path.ts:101-109, edce5f0e53).
    @Test func escapingPathsAreNotWorkspaceRelative() {
        #expect(FileLinks.workspaceRelative("/repo/../x.md", root: "/repo") == nil)
        #expect(FileLinks.workspaceRelative("/repo/a/../b.md", root: "/repo") == "a/../b.md")
        #expect(FileLinks.workspaceRelative("/repo/./a.md", root: "/repo") == "./a.md")
    }

    @Test func resolution() throws {
        let folder = try #require(FileLinks.resolveInlineCode("/tmp/cw-approval-demo", cwd: nil))
        #expect(folder.isDirectory && folder.basename == "cw-approval-demo" && folder.workspaceRelativePath == nil)
        #expect(folder.panelPath == "/tmp/cw-approval-demo")
        // Relative paths need a cwd and resolve from the workspace root.
        #expect(FileLinks.resolveInlineCode("src/a.ts:12:3", cwd: nil) == nil)
        let file = try #require(FileLinks.resolveInlineCode("src/a.ts:12:3", cwd: "/repo"))
        #expect(file.targetPath == "/repo/src/a.ts:12:3" && file.workspaceRelativePath == "src/a.ts" && !file.isDirectory)
        #expect(FileLinks.label(file, suffixes: [:]) == "a.ts · L12:C3")
        let home = try #require(FileLinks.resolveInlineCode("~/notes/today.md", cwd: "/Users/me/repo"))
        #expect(home.filePath == "/Users/me/notes/today.md")
        // T3 3814 opens every host file in the file viewer, including media.
        #expect(FileLinks.resolveInlineCode("/tmp/shot.png", cwd: "/repo")?.panelPath == "/tmp/shot.png")
        #expect(FileLinks.parentSuffixes(["/r/a/x/index.ts", "/r/b/x/index.ts", "/r/c.ts"]) == ["/r/a/x/index.ts": "a/x", "/r/b/x/index.ts": "b/x"])
        #expect(FileLinks.isFileLinkLabel("index.ts", href: "src/index.ts") && !FileLinks.isFileLinkLabel("the entry", href: "src/index.ts"))
    }

    /// A chip is one inline box: it never splits across lines, and plain inline code stays code.
    @MainActor @Test func chipLayout() {
        let doc = MarkdownDocument(parsing: "Created `/tmp/cw-approval-demo` and ran `npm test` in `src/some-long-name.ts` today.")
        for width: CGFloat in [120, 200, 640] {
            let layout = MarkdownLayout(document: doc, width: width, cwd: "/repo")
            #expect(layout.fileChips.map(\.label) == ["cw-approval-demo", "some-long-name.ts"])
            for chip in layout.fileChips {
                #expect(chip.frame.height > 16 && chip.frame.height < 18)
                #expect(chip.frame.width < width + 0.5)
            }
        }
        #expect(MarkdownLayout(document: doc, width: 640).fileChips.count == 1)
    }

    /// `resolvePathLinkTarget` (fileLinks.ts:91-108): `~\` is a home path only under a Windows cwd.
    @Test func homeRelativeLinksFollowTheCwdStyle() {
        #expect(FileLinks.resolveAgainst("~\\notes.txt", cwd: "C:\\Users\\alice\\repo") == "C:\\Users\\alice\\notes.txt")
        #expect(FileLinks.resolveAgainst("~/notes.txt", cwd: "/Users/alice/repo") == "/Users/alice/notes.txt")
        #expect(FileLinks.resolveAgainst("~\\notes.txt", cwd: "/Users/alice/repo") == "/Users/alice/repo/~\\notes.txt")
    }

    /// fileLinks.test.ts at 6360 (#56152): a home two levels under /home is not the folder below /home, so the
    /// host's `homeDirectory` wins; an empty one falls back to the inferred home.
    @Test func homePathsUseTheHostHomeFolder() {
        #expect(FileLinks.resolveAgainst("~/.claude/CLAUDE.md:4", cwd: "/home/acme/alice/code/agent", home: "/home/acme/alice")
            == "/home/acme/alice/.claude/CLAUDE.md:4")
        #expect(FileLinks.resolveAgainst("~/notes.md", cwd: "/home/acme/alice/code", home: "") == "/home/acme/notes.md")
        #expect(FileLinks.resolveLink("~/.claude/CLAUDE.md", cwd: "/home/acme/alice/code", home: "/home/acme/alice")?.filePath
            == "/home/acme/alice/.claude/CLAUDE.md")
        #expect(FileLinks.resolveInlineCode("~/notes.md", cwd: "/srv/repo", home: "C:\\Users\\alice")?.filePath == "C:\\Users\\alice\\notes.md")
    }

    /// markdownLinks.test.ts at 6347 (#43525): a sandbox link is an absolute host path, even outside the workspace.
    @Test func sandboxLinksNameHostFiles() {
        let href = "Sandbox:/Users/me/agent-output/example/brief%20%23final.txt#L3C2"
        let parsed = FileLinks.parseLink(href)
        #expect(parsed?.path == "/Users/me/agent-output/example/brief #final.txt" && parsed?.line == 3 && parsed?.column == 2)
        #expect(FileLinks.resolveLink(href, cwd: "/Users/me/repo")?.targetPath == "/Users/me/agent-output/example/brief #final.txt:3:2")
        for bad in ["sandbox://server/share/notes.txt", "sandbox:/%2Fserver/share/notes.txt", "sandbox:/%5Cserver/share/notes.txt",
                    "sandbox:/tmp/bad%00name.txt", "sandbox:relative.txt"] {
            #expect(FileLinks.parseLink(bad) == nil, "\(bad)")
        }
    }
}
