import Foundation
import Testing
@testable import Features

/// File links at 6316: cases from packages/shared/src/markdownLinks.test.ts.
struct FileLinks6316Tests {
    @Test(arguments: [
        ("~/", nil), ("./", nil), ("../", nil), ("/", nil),
        ("api/Pipfile", "api/Pipfile"), ("!dist/index.js", nil), ("src/a.ts,src/b.ts", nil), ("make&&./run.sh", nil),
        ("docs/R&D/notes.md", nil), ("odd/C%23.md", nil), ("~\\$235/mo", nil), ("\\$0.50", nil),
        ("~/src/C#/Program.cs", nil), ("/Users/me/What?.md", nil), ("/home/u/a.ts#L12", "/home/u/a.ts#L12"),
        ("src/a.ts#L12C5-L14C2", "src/a.ts#L12C5-L14C2"), ("$HOME/.zshrc", nil), ("$XDG_CONFIG_HOME/app/config.toml", nil),
        ("routes/$threadId.tsx", "routes/$threadId.tsx"),
    ] as [(String, String?)])
    func inlineCodeCandidates(_ source: String, _ expected: String?) {
        #expect(FileLinks.inlineCodeCandidate(source) == expected)
    }

    @Test func bareRootIsNoChip() {
        #expect(FileLinks.resolveInlineCode("~/", cwd: "/Users/me/repo") == nil)
    }

    @Test(arguments: [
        ("docs/R&D/notes.md", "docs/R&D/notes.md"), ("it's.md", "it's.md"), ("a,b.md", "a,b.md"), ("hi!.md", "hi!.md"),
        ("odd/C%23.md", "odd/C#.md"), (".gitignore:3", ".gitignore"), ("Pipfile", "Pipfile"),
    ])
    func linkDestinations(_ href: String, _ path: String) {
        #expect(FileLinks.parseLink(href)?.path == path)
    }

    @Test(arguments: ["Q&A", "foo&bar", "${dir}/file.ts", "${$locale}/file.ts", "${dir}.ts:3", "${$locale}.ts:3", "a=b/c.ts"])
    func notLinks(_ href: String) {
        #expect(FileLinks.parseLink(href) == nil)
    }

    @Test(arguments: [
        "src/routes/[id=integer]/+page.svelte", "src/routes/[id=integer]/+page.ts:3:5", "src/routes/[[lang=locale]]/+page.server.ts:3:5",
        "src/routes/[...rest=path]/+page.ts", "src/routes/{-$locale}/about.tsx", "src/routes/{-$locale}.about.tsx:3:5",
        "src/routes/files/{$}.tsx", "posts.{-$category}.tsx:3",
    ])
    func paramRoutes(_ route: String) {
        #expect(FileLinks.parseLink(route) != nil)
        #expect(FileLinks.resolveInlineCode(route, cwd: "/repo") != nil)
    }

    /// markdownLinks.test.ts: file URLs with a literal percent (#46262) and extensionless files outside known roots (#45786).
    @Test func fileURLPercentsAndExtensionlessFiles() {
        let percent = FileLinks.parseLink("file:///C:/My%20Folder/100%/notes.md#L10-L20")
        #expect(percent?.path == "C:/My Folder/100%/notes.md" && percent?.line == 10)
        #expect(FileLinks.parseLink("file:///tmp/My%20Folder/100%25%/a%2520b.md")?.path == "/tmp/My Folder/100%%/a%20b.md")
        let invalid = FileLinks.parseLink("file:///tmp/100%/notes%FF.md#L10")
        #expect(invalid?.path == "/tmp/100%/notes%FF.md" && invalid?.line == 10)
        let tool = FileLinks.parseLink("file:///nix/store/test/bin/tool#L10-L20")
        #expect(tool?.path == "/nix/store/test/bin/tool" && tool?.line == 10)
        #expect(FileLinks.parseLink("/nix/store/test/bin/tool") == nil)
    }

    @Test func repeatedMatchersFailFast() {
        let text = String(repeating: "[[a=b]]", count: 30) + "/x="
        #expect(FileLinks.parseLink(text) == nil)
    }
}
