import Foundation
import Testing
@testable import Features

/// The `extractTerminalLinks` table from T3's apps/web/src/terminal-links.test.ts at Nightly 6316.
/// `collectWrappedTerminalLinkLine` and `resolveTerminalLinkTarget` have no port: SwiftTerm joins wrapped
/// rows itself and TerminalController resolves the target.
struct TerminalLinksTableTests {
    typealias M = TerminalLinks.Match
    static func ex(_ line: String, _ folder: String? = nil, continues: Bool = false) -> [M] {
        TerminalLinks.extract(line, folder: folder, continues: continues)
    }
    static func texts(_ line: String, _ folder: String? = nil) -> [String] { ex(line, folder).map(\.text) }
    static func at(_ line: String, _ sub: String) -> Int { (line as NSString).range(of: sub).location }
    static func n(_ s: String) -> Int { s.utf16.count }
    static func path(_ text: String, _ start: Int, _ end: Int? = nil, fallback: (String, Int)? = nil) -> M {
        M(kind: .path, text: text, start: start, end: end ?? start + n(text), fallback: fallback.map { .init(text: $0.0, end: $0.1) })
    }
    static func url(_ text: String, _ start: Int) -> M { M(kind: .url, text: text, start: start, end: start + n(text)) }
    /// One path link spanning `shown` in the line, opening `text`.
    static func spans(_ line: String, _ shown: String, _ text: String) -> [M] { [path(text, at(line, shown), at(line, shown) + n(shown))] }

    @Test func windowsPaths() {
        for text in [#"src\index.ts:12"#, #"C:\Users\Jane\project\index.ts:12"#] {
            #expect(Self.ex("error at \(text): failed") == [Self.path(text, 9)])
        }
        let text = #"C:\Users\Jane Doe\project\index.ts:12:7"#
        #expect(Self.ex("see \"\(text)\".") == [Self.path(text, 5)])
        let atText = "src/my contact@support.vue:12:3"
        #expect(Self.ex("see \"\(atText)\".") == [Self.path(atText, 5)])
        let line = "see C:/Users/someone/project/src/file.ts:42 for details"
        #expect(Self.ex(line) == Self.spans(line, "C:/Users/someone/project/src/file.ts:42", "C:/Users/someone/project/src/file.ts:42"))
    }

    @Test func pathsUnderASpacedFolder() {
        let cases: [(String, String)] = [
            ("/Users/jane/My App", "/Users/jane/My App/src/index.ts:12:7"),
            (#"C:\Users\Jane Doe\app"#, #"C:\Users\Jane Doe\app\src\index.ts:12"#),
            (#"C:\Work\My App"#, "C:/Work/My App/src/index.ts:12"),
            ("/Users/jane/My [App](v1)", "/Users/jane/My [App](v1)/src/index.ts:12"),
            ("/Users/jane/My App", "/Users/jane/My App/src/foo[bar](baz).ts"),
            ("/Users/jane/My App", "/Users/jane/My App/src/foo](baz).ts"),
        ]
        for (folder, text) in cases {
            for line in [text, "    at run (\(text))", "error at \(text): failed", "**\(text)**", "\(text)。次へ"] {
                #expect(Self.ex(line, folder) == [Self.path(text, Self.at(line, text))], "\(line)")
            }
        }
        #expect(Self.ex("[see /Users/jane/My App/src/index.ts](https://example.com)", "/Users/jane/My App") == [
            Self.path("/Users/jane/My App/src/index.ts", 5, 36), Self.url("https://example.com", 38),
        ])
        #expect(Self.texts("/Users/jane/My Apps/a.ts", "/Users/jane/My App") == ["/Users/jane/My", "Apps/a.ts"])
    }

    @Test func proseAndPunctuation() {
        for line in ["see README.md, Node.js v22 on 127.0.0.1:3000", "  notes.txt 3:10  saved"] {
            #expect(Self.ex(line).isEmpty, "\(line)")
        }
        let p = #"C:\Jane Doe\index.ts:12"#, u = "https://example.com/docs"
        let line = "\"\(p)\" \(u) src/index.ts"
        #expect(Self.ex(line) == [Self.path(p, 1), Self.url(u, Self.n(p) + 3), Self.path("src/index.ts", Self.n(line) - 12)])
        #expect(Self.ex("(https://example.com/docs), ./src/main.ts:12.") == [Self.url("https://example.com/docs", 1), Self.path("./src/main.ts:12", 28)])
        for (line, text) in [
            ("See “https://example.com/docs” for details", "https://example.com/docs"),
            ("see ‘/tmp/dir/notes.md’ now", "/tmp/dir/notes.md"),
            ("voir «https://example.com/docs» ici", "https://example.com/docs"),
            ("More at https://example.com/docs… soon", "https://example.com/docs"),
        ] { #expect(Self.texts(line) == [text], "\(line)") }
    }

    @Test func dashesApostrophesAndJoiners() {
        for (line, text, fallback) in [
            ("Edited /tmp/dir/a.ts—the handler", "/tmp/dir/a.ts—the", "/tmp/dir/a.ts"),
            ("Edited ./src/a.ts–then ran tests", "./src/a.ts–then", "./src/a.ts"),
            ("Failed at /tmp/dir/a.ts:12:5—see above", "/tmp/dir/a.ts:12:5—see", "/tmp/dir/a.ts:12:5"),
        ] {
            let links = Self.ex(line)
            #expect(links.count == 1 && links.first?.text == text && links.first?.fallback?.text == fallback, "\(line)")
        }
        #expect(Self.ex("open /tmp/draft—final.md and /tmp/a—b/c.ts").map { [$0.text, $0.fallback?.text ?? "-"] } == [["/tmp/draft—final.md", "-"], ["/tmp/a—b/c.ts", "-"]])
        for (line, text) in [
            ("see ~/Docs/Theo’s/plan.md:3", "~/Docs/Theo’s/plan.md:3"),
            ("See “https://example.com/Theo’s-page” here", "https://example.com/Theo’s-page"),
            ("see docs/team’s-notes.md:3", "docs/team’s-notes.md:3"),
            ("team’s.sh: line 3: foo: command not found", "team’s.sh:3"),
            ("'team’s plan.md'  readme.md", "team’s plan.md"),
            ("'team’s notes/plan.md'", "team’s notes/plan.md"),
            ("docs/گزارش‌ها.md:3: TODO", "docs/گزارش‌ها.md:3"),
            ("می‌خواهم.sh: line 3: foo: command not found", "می‌خواهم.sh:3"),
            ("'گزارش‌ها نهایی.md'  readme.md", "گزارش‌ها نهایی.md"),
        ] { #expect(Self.texts(line) == [text], "\(line)") }
        #expect(Self.ex("at s3://bucket/Theo’s/key").isEmpty)
    }

    @Test func toolDiagnosticsWithALine() {
        let spanned: [(String, String, String)] = [
            (#"│   on main.tf line 5, in resource "null_resource" "x":"#, "main.tf", "main.tf:5"),
            (#"  on broken.tf line 1, in resource "null_resource" "y":"#, "broken.tf", "broken.tf:1"),
            ("  on vars.tf line 12:", "vars.tf", "vars.tf:12"),
            ("In deploy.sh line 3:", "deploy.sh", "deploy.sh:3"),
            ("In install.bash line 12:", "install.bash", "install.bash:12"),
            ("Died at app.pl line 3.", "app.pl", "app.pl:3"),
            ("Can't call method on undefined value at Helper.pm line 12, <STDIN> line 1.", "Helper.pm", "Helper.pm:12"),
            (#"gawk: prog.awk:3:   print "x"#, "prog.awk:3", "prog.awk:3"),
            (#"mawk: prog.awk: line 3: runaway string constant "x ..."#, "prog.awk", "prog.awk:3"),
            ("Fatal error: Unexpectedly found nil: file App/ContentView.swift, line 42", "App/ContentView.swift", "App/ContentView.swift:42"),
            ("Assertion failed: (x > 0), function main, file src/main.c, line 10.", "src/main.c", "src/main.c:10"),
            ("Assertion failed: (x > 0), function main, file main.c, line 10.", "main.c", "main.c:10"),
            ("Fatal error: Index out of range: file main.swift, line 7", "main.swift", "main.swift:7"),
        ]
        for (line, shown, text) in spanned { #expect(Self.ex(line) == Self.spans(line, shown, text), "\(line)") }
        for (line, text) in [
            ("Makefile:2: *** missing separator.  Stop.", "Makefile:2"),
            ("GNUmakefile:14: *** recipe commences before first target.  Stop.", "GNUmakefile:14"),
            ("rules.mk:7: *** unterminated variable reference.  Stop.", "rules.mk:7"),
            ("test_app.py:12: AssertionError", "test_app.py:12"),
            (#"app.py:12: error: Name "x" is not defined  [name-defined]"#, "app.py:12"),
            ("app.py:12: DeprecationWarning: datetime.utcnow() is deprecated", "app.py:12"),
            ("stubs.pyi:3: note: Revealed type", "stubs.pyi:3"),
            ("Main.java:3: error: incompatible types: String cannot be converted to int", "Main.java:3"),
        ] { #expect(Self.ex(line) == [Self.path(text, 0)], "\(line)") }
        for (line, text) in [
            ("app: main.c:12: main: Assertion `x > 0' failed.", "main.c:12"),
            ("app: vec.cpp:40: int Vec::at(int): Assertion `i < size' failed.", "vec.cpp:40"),
            ("    math_test.go:12: Add(1, 2) = 4; want 3", "math_test.go:12"),
            ("10:00:00 main.go:12: listening on :8080", "main.go:12"),
            ("lua: main.lua:12: attempt to call a nil value (global 'foo')", "main.lua:12"),
            ("\tmain.lua:12: in main chunk", "main.lua:12"),
            ("app.rb:12:in 'Object#greet': undefined local variable or method 'x'", "app.rb:12"),
            ("\tfrom deploy.rake:3:in 'block in <top (required)>'", "deploy.rake:3"),
            ("app.rb:12: warning: assigned but unused variable - x", "app.rb:12"),
            ("./main.go:10:5: undefined: x", "./main.go:10:5"),
        ] { #expect(Self.ex(line) == [Self.path(text, Self.at(line, text))], "\(line)") }
        #expect(Self.ex("sed: file fix.sed line 2: unterminated `s' command") == [Self.path("fix.sed:2", 10, 17)])
    }

    @Test func bareNamesStayUnlinked() {
        for line in [
            "see main.c:12: for details", #"gawk: cmd. line:1: BEGIN { print "x }"#,
            "see app.py:12 for details", "see main.go:12 for details", "see Main.java:3 for details",
            "Makefile:2: warning: overriding recipe", "see Makefile:2: *** missing separator",
            "│   on my main.tf line 5, in resource", "In my deploy.sh line 3:", "  In deploy.sh line 3:",
            "In notes.md line 4, the heading changed", "  on main.tf for details", "  depends on main.tf line 5, in resource",
            "see main.c, line 10.", "Assertion failed: file main.c, line 10 of 20", "app.log: 3: not found in cache",
        ] { #expect(Self.ex(line).isEmpty, "\(line)") }
        #expect(Self.ex("deploy.sh: 3: nosuchcmd: not found", continues: true).isEmpty)
    }

    @Test func closingPositionsAsFallbacks() {
        for p in ["/home/me/game/main.odin", #"C:\game\main.odin"#] {
            let text = "\(p)(12:5)"
            #expect(Self.ex("\(text) Error: Undeclared name: x") == [Self.path(text, 0, fallback: ("\(p):12:5", Self.n(text)))])
        }
        for (text, rest, fallback) in [
            ("Program.cs(12,5)", ": error CS1002: ; expected", "Program.cs:12:5"),
            (#"src\foo.cpp(10)"#, ": error C2065: 'x': undeclared identifier", #"src\foo.cpp:10"#),
            ("src/foo.cpp(10)", ": fatal error C1083: Cannot open include file", "src/foo.cpp:10"),
            ("src/Program.fs(10,5)", ": error FS0039: The value 'x' is not defined.", "src/Program.fs:10:5"),
            ("src/Module.vb(10,5)", ": error BC30451: 'x' is not declared.", "src/Module.vb:10:5"),
            ("/repo/src/Main.hs:(10,5)-(12,3)", ": warning: [-Wincomplete-patterns]", "/repo/src/Main.hs:10:5"),
        ] { #expect(Self.ex(text + rest) == [Self.path(text, 0, fallback: (fallback, Self.n(text)))], "\(text)") }
        let tsc = "src/main.ts(42,7)"
        #expect(Self.ex("\(tsc): error TS2322: Type mismatch") == [Self.path("src/main.ts:42:7", 0, Self.n(tsc))])
        for p in ["src/Main.hs", "Main.hs"] {
            #expect(Self.ex("\(p):(10,5)-(12,3): error:") == [Self.path("\(p):10", 0, Self.n(p))])
        }
    }

    @Test func quotedNames() {
        for (text, line) in [
            ("Theo's notes.md", #"cat: "Theo's notes.md": No such file or directory"#),
            ("Theo's docs/plan.md", #"open "Theo's docs/plan.md""#),
        ] { #expect(Self.ex(line) == [Self.path(text, Self.at(line, text))], "\(line)") }
        let bracketed: [(String, [String])] = [
            ("'Report (1).pdf'  notes.md", ["Report (1).pdf"]),
            ("ls: cannot access 'notes [draft].md': No such file or directory", ["notes [draft].md"]),
            (#"  File "my script (1).py", line 3, in <module>"#, ["my script (1).py:3"]),
            (#"echo "see (src/a.ts:1:2)""#, ["src/a.ts:1:2"]),
            ("'Project (1)/notes.md'", ["Project (1)/notes.md"]),
            ("cat: 'notes [draft]/plan.md': No such file or directory", ["notes [draft]/plan.md"]),
            ("'app (1).test.ts'  'types [draft].d.ts'", ["app (1).test.ts", "types [draft].d.ts"]),
        ]
        for (line, texts) in bracketed { #expect(Self.texts(line) == texts, "\(line)") }
        let inner: [(String, [[String]])] = [
            ("'Smith, John.pdf'  notes.md", [["Smith, John.pdf"]]),
            (#"  File "Launch plan, v2!.py", line 3, in <module>"#, [["Launch plan, v2!.py:3"]]),
            ("'Q&A notes/file.md'", [["Q&A notes/file.md", "notes/file.md"]]),
            (#"raise ValueError("Bad config, config/app.yaml:12 and src/a.ts")"#, [["Bad config, config/app.yaml:12 and src/a.ts", "config/app.yaml:12", "src/a.ts"]]),
            (#"sh -c "cd app && ./run.sh""#, [["cd app && ./run.sh", "./run.sh"]]),
            (#"echo "Bad config, a/b redis://host/0 src/a.ts""#, [["a/b"], ["src/a.ts"]]),
        ]
        for (line, links) in inner {
            #expect(Self.ex(line).map { [$0.text] + ($0.inner ?? []).map(\.text) } == links, "\(line)")
        }
        let pairs: [(String, [String])] = [
            (#"grep -n "TODO" src/app.ts | grep -v "done""#, ["src/app.ts"]),
            ("don't edit src/app.ts — it's generated", ["src/app.ts"]),
            (#"{"msg":"Failed to load \"src/my app.ts:12:4\" from disk"}"#, ["src/my app.ts:12:4"]),
            (#"copy "..\my dir\" "\\server\my share\" "My Folder\child\""#, [#"..\my dir\"#, #"\\server\my share\"#, #"My Folder\child\"#]),
            (#"{"msg":"ENOENT: no such file, open '/tmp/my file.txt'"}"#, ["/tmp/my file.txt"]),
            (#"echo "it's 'src/my file.ts'""#, ["src/my file.ts"]),
            ("print(b'my dir/a.txt')", ["my dir/a.txt"]),
            ("'Program Files/x.txt's", ["Program Files/x.txt"]),
            (#"echo '"' "/my folder/app.ts""#, ["/my folder/app.ts"]),
            (#"end of a wrapped string" then "src/my file.ts""#, ["src/my file.ts"]),
        ]
        for (line, texts) in pairs { #expect(Self.texts(line) == texts, "\(line)") }
        for (line, p) in [
            (#"  File "/home/dev/app/x.py", line 12, in f"#, "/home/dev/app/x.py"),
            ("The error appears to be in '/home/dev/my play/site.yml': line 12, column 8, but may", "/home/dev/my play/site.yml"),
            (#"    (file "/home/dev/app/build.tcl" line 12)"#, "/home/dev/app/build.tcl"),
            (#"    (file "scripts/build.tcl" line 12)"#, "scripts/build.tcl"),
            (#"    (file "build.tcl" line 12)"#, "build.tcl"),
        ] { #expect(Self.ex(line) == Self.spans(line, p, "\(p):12"), "\(line)") }
    }

    @Test func grepMatchesAndContextLines() {
        let noSpace: [(String, M)] = [
            ("src/lib.rs:/// Returns the sum", Self.path("src/lib.rs", 0)),
            ("src/a.js://TODO: fix", Self.path("src/a.js", 0)),
            ("src/my_lib.rs:/// Returns the sum", Self.path("src/my_lib.rs", 0)),
            ("./src/lib.rs:/// Returns the sum", Self.path("./src/lib.rs:///", 0, fallback: ("./src/lib.rs", 12))),
            ("/repo/src/main.rs://! Crate docs", Self.path("/repo/src/main.rs://", 0, fallback: ("/repo/src/main.rs", 17))),
        ]
        for (line, link) in noSpace { #expect(Self.ex(line).first == link, "\(line)") }
        for (line, text, fallback) in [
            ("./src/a.js:1:function inner() {", "./src/a.js:1:function", "./src/a.js:1"),
            ("./src/a.js:function inner() {", "./src/a.js:function", "./src/a.js"),
            ("/repo/src/a.js:function inner() {", "/repo/src/a.js:function", "/repo/src/a.js"),
            (#"C:\repo\a.js:const x = 1"#, #"C:\repo\a.js:const"#, #"C:\repo\a.js"#),
            ("./src/a.js:// TODO: fix", "./src/a.js://", "./src/a.js"),
            ("/repo/src/a.css:/* TODO */", "/repo/src/a.css:/*", "/repo/src/a.css"),
        ] { #expect(Self.ex(line) == [Self.path(text, 0, fallback: (fallback, Self.n(fallback)))], "\(line)") }
        for (line, text, fallback) in [
            ("src/a.ts-12-  const x = 1;", "src/a.ts-12-", "src/a.ts:12"),
            ("./src/a.ts-12-const x = 1;", "./src/a.ts-12-const", "./src/a.ts:12"),
            ("/repo/src/a.ts-3-}", "/repo/src/a.ts-3-", "/repo/src/a.ts:3"),
            ("./src/a.ts-12-// comment", "./src/a.ts-12-//", "./src/a.ts:12"),
            ("./src/a.ts-12-//comment", "./src/a.ts-12-//comment", "./src/a.ts:12"),
        ] { #expect(Self.ex(line) == [Self.path(text, 0, fallback: (fallback, Self.n(text)))], "\(line)") }
        #expect(Self.ex("/repo/build.v1-2-debug/src/a.cs:12:3").first?.fallback == nil)
        #expect(Self.ex("/repo/a.ts-12-backup:hello").first?.fallback == .init(text: "/repo/a.ts-12-backup", end: 20))
        #expect(Self.ex("./src/a.css:.mt-2-5{").first?.fallback == .init(text: "./src/a.css", end: 11))
        for line in ["PATH=/usr/local/bin:/usr/bin", "-v /tmp/app.sock:/run/app.sock:ro", "/opt/node-v20.1.0:/usr/bin"] {
            #expect(Self.ex(line).allSatisfy { $0.fallback == nil }, "\(line)")
        }
    }

    @Test func delimitersAndMarkdown() {
        for (raw, text) in [
            ("https://example.com/wiki/Dune_(2021)", "https://example.com/wiki/Dune_(2021)"),
            ("[(https://example.com/docs).]", "https://example.com/docs"),
            ("(note: (./src/app.ts).)", "./src/app.ts"),
            ("[https://example.com/a)b(c).]", "https://example.com/a)b(c)"),
        ] {
            let line = "see \(raw)", start = Self.at(line, text)
            #expect(Self.ex(line) == [M(kind: TerminalLinks.isURL(text) ? .url : .path, text: text, start: start, end: start + Self.n(text))], "\(line)")
        }
        let label = "https://example.com/?q[0]=1", destination = "https://example.com/wiki/Foo_(bar)"
        #expect(Self.ex("[see \(label)](\(destination))") == [Self.url(label, 5), Self.url(destination, 7 + Self.n(label))])
        #expect(Self.ex("[https://example.com](./src/main.ts:12)") == [Self.url("https://example.com", 1), Self.path("./src/main.ts:12", 22)])
        #expect(Self.ex("**https://example.com/docs**") == [Self.url("https://example.com/docs", 2)])
        for (line, text) in [
            ("GET https://registry.npmjs.org/left-pad: 404", "https://registry.npmjs.org/left-pad"),
            ("see http://localhost:8080/a:b", "http://localhost:8080/a:b"),
        ] { #expect(Self.ex(line) == [Self.url(text, Self.at(line, text))], "\(line)") }
    }

    @Test func nodeESMFrames() {
        for (prefix, frame, suffix, target) in [
            ("    at main (", "file:///tmp/esm/boom.mjs:2:9", ")", "file:///tmp/esm/boom.mjs#L2C9"),
            ("    at main (", "file:///tmp/esm/boom.mjs#v1:2:9", ")", "file:///tmp/esm/boom.mjs#L2C9"),
            ("**", "file:///tmp/esm/boom.mjs:2:9", "**", "file:///tmp/esm/boom.mjs#L2C9"),
            ("render@", "file:///tmp/esm/boom.mjs:2:9", "", "file:///tmp/esm/boom.mjs#L2C9"),
            ("+", "file:///tmp/esm/boom.mjs:2:9", "", "file:///tmp/esm/boom.mjs#L2C9"),
            ("    at main (", "file:///c%3A/my%20app/boom.mjs:10:15", ")", "file:///c:/my%20app/boom.mjs#L10C15"),
        ] { #expect(Self.ex(prefix + frame + suffix) == [Self.path(target, Self.n(prefix), Self.n(prefix) + Self.n(frame))], "\(frame)") }
    }

    @Test func routeFoldersStayWhole() {
        for text in [
            "src/app/[id]/page.tsx:3:10", "node_modules/.pnpm/react@18.3.1/node_modules/react/index.js:12:5", "main.c:1:25",
        ] { #expect(Self.ex("see \(text) for details") == [Self.path(text, 4)], "\(text)") }
        for text in [
            "app/@modal/(.)photo/[id]/page.tsx:3:5", "app/feed/(..)photo/[id]/page.tsx:3:5", "app/(...)photo/page.tsx:3:5",
            "app/a/b/(..)(..)photo/page.tsx:3:5", "src/routes/[id=integer]/+page.ts:3:5",
            "src/routes/[[lang=locale]]/+page.server.ts:3:5", "src/routes/[...rest=path]/+page.ts:3:5",
            "src/routes/{-$locale}/about.tsx:3:5", "src/routes/files/{$}.tsx:3:5",
        ] { #expect(Self.ex("\(text) - error TS2322: Type 'number' is not assignable") == [Self.path(text, 0)], "\(text)") }
    }

    @Test func positionsAfterThePath() {
        for (line, text) in [
            ("./deploy.sh: 3: nosuchcmd: not found", "./deploy.sh:3"),
            (#"./deploy: 12: Syntax error: "fi" unexpected (expecting "then")"#, "./deploy:12"),
            ("./app.log: 3: not found in cache", "./app.log"),
            ("./app.log: 3: started", "./app.log"),
            ("./build.log: 3: compiler: Illegal option --verbose", "./build.log"),
            ("./deploy.sh: 2: set: Illegal option -o pipefail", "./deploy.sh:2"),
            ("./deploy.sh: 4: cd: can't cd to build", "./deploy.sh:4"),
            ("./deploy.sh: 5: exit: Illegal number: abc", "./deploy.sh:5"),
            ("./deploy.sh: 6: shift: can't shift that many", "./deploy.sh:6"),
            (#"./deploy.sh: 7: arithmetic expression: expecting primary: "1+""#, "./deploy.sh:7"),
            ("./deploy.sh: 8: local: not in a function", "./deploy.sh:8"),
            ("./deploy.sh: 9: r: is read only", "./deploy.sh:9"),
            ("./deploy.sh: 10: read: arg count", "./deploy.sh:10"),
            ("./deploy.sh: 11: TOKEN: parameter not set or null", "./deploy.sh:11"),
            ("deploy.sh: 3: nosuchcmd: not found", "deploy.sh:3"),
        ] { #expect(Self.ex(line) == [Self.path(text, 0, Self.at(line, ":"))], "\(line)") }
        let shown: [(String, String, String)] = [
            ("  src/styles/partials/_mix.scss 1:19  m()", "src/styles/partials/_mix.scss", "src/styles/partials/_mix.scss:1:19"),
            ("  /repo/src/styles/main.scss 2:6  root stylesheet", "/repo/src/styles/main.scss", "/repo/src/styles/main.scss:2:6"),
            ("  styles.scss 13:10  root stylesheet", "styles.scss", "styles.scss:13:10"),
            ("  _mix.sass 1:19  m()", "_mix.sass", "_mix.sass:1:19"),
            ("SyntaxError: /repo/src/App.jsx: Unexpected token (10:5)", "/repo/src/App.jsx", "/repo/src/App.jsx:10"),
            ("[plugin:vite:react-babel] /repo/src/App.jsx: Missing semicolon. (3:4)", "/repo/src/App.jsx", "/repo/src/App.jsx:3"),
            ("SyntaxError: /repo/src/App.jsx: Unexpected token (10:5) later", "/repo/src/App.jsx", "/repo/src/App.jsx"),
            ("[error] src/bad.js: SyntaxError: Unexpected token (2:11)", "src/bad.js", "src/bad.js:2:11"),
            ("[error] src/bad.js: SyntaxError: Unexpected token (2:11) later", "src/bad.js", "src/bad.js"),
            ("ERROR in ./src/index.js 5:0-30", "./src/index.js", "./src/index.js:5"),
            ("WARNING in ./src/a.js 3:0-14", "./src/a.js", "./src/a.js:3"),
            ("ERROR in /repo/src/App.tsx 12:4-14:2", "/repo/src/App.tsx", "/repo/src/App.tsx:12"),
            ("ERROR in ./src/index.js 5:0-30 later", "./src/index.js", "./src/index.js"),
            ("compiled src/styles/main.scss 2:6 times", "src/styles/main.scss", "src/styles/main.scss"),
        ]
        for (line, p, text) in shown { #expect(Self.ex(line) == Self.spans(line, p, text), "\(line)") }
        for (line, p, text) in [
            (#"[!] RollupError: src/main.js (1:9): "nope" is not exported by "src/b.js", imported by "src/main.js"."#, "src/main.js", "src/main.js:1"),
            ("src/main.js (1:9)", "src/main.js", "src/main.js:1"),
            ("src/main.js (1:9) later", "src/main.js", "src/main.js"),
        ] { #expect(Self.ex(line).first == Self.spans(line, p, text).first, "\(line)") }
        #expect(Self.ex("src/main.js (1:9)", continues: true) == [Self.path("src/main.js", 0)])
        #expect(Self.ex("ERROR in ./src/index.js 5:0-30", continues: true) == [Self.path("./src/index.js", 9)])
    }

    /// The rows terminal-links.test.ts gained between 6316 and 6347.
    @Test func toolLocationsFrom6347() {
        for (line, text) in [
            ("make: *** [Makefile:2: all] Error 1", "Makefile:2"), ("make: [Makefile:2: all] Error 1 (ignored)", "Makefile:2"),
            ("In file included from main.c:1:", "main.c:1"), ("In file included from b.h:1,", "b.h:1"),
            ("                 from main.c:1:", "main.c:1"), ("#1  0x0000555555555154 in main () at m.c:6", "m.c:6"),
            (#"psql:bad.sql:2: ERROR:  syntax error at or near "selec""#, "bad.sql:2"),
            ("bad.xml:3: parser error : Opening and ending tag mismatch: b line 2 and a", "bad.xml:3"),
            ("ok.xml:2: element b: Schemas validity error : Element 'b': This element is not expected. Expected is ( c ).", "ok.xml:2"),
            ("go.mod:4: unknown directive: bogus", "go.mod:4"), ("go.work:2: unknown directive: bogus", "go.work:2"),
            ("Main.hx:3: characters 5-8 : Unknown identifier : foo", "Main.hx:3"), ("Main.hx:5: hello", "Main.hx:5"),
            ("deploy.sh:2: command not found: foo_missing_cmd", "deploy.sh:2"), ("build.zsh:2: parse error near `\\n'", "build.zsh:2"),
            ("setup.bash:2: command not found: foo_missing_cmd", "setup.bash:2"), ("scanner.l:2: unrecognized rule", "scanner.l:2"),
            ("lexer.ll:3: undefined definition {nodef}", "lexer.ll:3"),
            ("configure.ac:12: error: possibly undefined macro: AC_FOO", "configure.ac:12"),
            ("Makefile.am:3: error: 'foo_SOURCES' is used but 'foo' is undefined", "Makefile.am:3"),
            ("m4:macros.m4:5: Warning: too many arguments to builtin `len'", "macros.m4:5"),
            ("hello.cob:5: error: syntax error, unexpected Identifier", "hello.cob:5"),
            ("PAYROLL.CBL:12: warning: line not terminated by a newline", "PAYROLL.CBL:12"),
        ] { #expect(Self.ex(line) == [Self.path(text, Self.at(line, text))], "\(line)") }
        for text in ["app/(home,search)/[user].tsx:3:5", "(home,search)/[user].tsx:3:5"] {
            #expect(Self.ex("\(text): error TS2322: Type 'number' is not assignable") == [Self.path(text, 0)], "\(text)")
        }
        for (text, rest, fallback) in [
            ("Program.cs(12,5)", ": warning CA1822: Member 'Run' does not access instance data", "Program.cs:12:5"),
            ("src/Foo.cs(3,1)", ": warning IDE0005: Using directive is unnecessary.", "src/Foo.cs:3:1"),
            ("main.d(12,5)", ": Error: undefined identifier `x`", "main.d:12:5"),
            ("source/app.d(3)", ": Deprecation: use `y` instead", "source/app.d:3"),
            ("main.pas(12,5)", #" Error: Identifier not found "x""#, "main.pas:12:5"),
            // Nim's `(12, 5) Error:` (#57433) has no T3 test.
            ("src/app.nim(12, 5)", " Error: undeclared identifier: 'x'", "src/app.nim:12:5"),
        ] { #expect(Self.ex(text + rest) == [Self.path(text, 0, fallback: (fallback, Self.n(text)))], "\(text)") }
        let prettier = "[error] bad.js: SyntaxError: Unexpected token (2:11)"
        #expect(Self.ex(prettier) == Self.spans(prettier, "bad.js", "bad.js:2:11"))
        // 6360: JSHint (#58110), gettext (#57978) and markdownlint (#58069).
        let jshint = "bad.js: line 1, col 10, Missing semicolon."
        #expect(Self.ex(jshint) == Self.spans(jshint, "bad.js", "bad.js:1"))
        for (line, text) in [(#"fr.po:8: keyword "msgi" unknown"#, "fr.po:8"), ("messages.pot:8: duplicate message definition...", "messages.pot:8"),
                             (###"README.md:3 error MD022/blanks-around-headings Headings should be surrounded by blank lines [Expected: 1; Actual: 0; Above] [Context: "## H"]"###,
                              "README.md:3"),
                             (#"guide.markdown:1 MD041/first-line-heading/first-line-h1 First line in a file should be a top-level heading [Context: "Text"]"#,
                              "guide.markdown:1")] {
            #expect(Self.ex(line).first == Self.path(text, 0), "\(line)")
        }
        for line in ["see fr.po:8 for details", "see README.md:3 error in the docs"] { #expect(Self.ex(line).isEmpty, "\(line)") }
        for line in ["copied from notes.md:3,", "failed at notes.md:3", "notes.md:3: parser error in the plan", "see go.mod:4 for details",
                     "make[1]: *** [Makefile:2: all] Error 1"] {
            #expect(Self.ex(line).isEmpty, "\(line)")
        }
        for line in ["In file included from notes.md:3,", "psql:bad.sql:2: ERROR:", "bad.xml:3: parser error : x"] {
            #expect(Self.ex(line, continues: true).isEmpty, "\(line)")
        }
    }

    @Test func detectorPrefersFallbacksAndInnerPaths() {
        #expect(TerminalLinks.detector("./src/a.js:1:function inner() {").map(\.text) == ["./src/a.js:1"])
        #expect(TerminalLinks.detector(#"sh -c "cd app && ./run.sh""#).map(\.text) == ["./run.sh"])
    }
}
