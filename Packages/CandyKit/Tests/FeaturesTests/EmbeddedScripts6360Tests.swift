import AppKit
import Testing
@testable import Features

/// Scripts inside shell commands, as 6360's embeddedScripts.test.ts finds them (#58054, #53613).
struct EmbeddedScripts6360Tests {
    /// Each script's language, text, and the command text its spans cover.
    static func scripts(_ command: String) -> [[String]] {
        let ns = command as NSString
        return EmbeddedScripts.scripts(command).map { script in
            for (i, start) in script.starts.enumerated() {
                #expect(start < script.ends[i])
                if i > 0 { #expect(start >= script.ends[i - 1]) }
            }
            let first = script.starts.first ?? 0, last = script.ends.last ?? 0
            return [script.language, script.text, ns.substring(with: NSRange(location: first, length: last - first))]
        }
    }

    static let python = """
    from pathlib import Path
    import json

    # print every package.json name and version
    for p in sorted(Path('.').glob('**/package.json')):
        data = json.loads(p.read_text())
        print(f"{data['name']:16} {data.get('version', '?')}")

    """

    @Test func nestedLoginShell() {
        let inner = "console.log('interrupt fixture tool started'); setTimeout(() => {}, 30000)"
        let command = "/bin/bash -lc \"node -e \\\"\(inner)\\\"\""
        #expect(Self.scripts(command) == [
            ["shellscript", "node -e \"\(inner)\"", "node -e \\\"\(inner)\\\""],
            ["javascript", inner, inner],
        ])
    }

    @Test func heredocToAnInterpreter() {
        #expect(Self.scripts("python3 - <<'PY'\n\(Self.python)PY") == [["python", Self.python, Self.python]])
    }

    @Test(arguments: [
        ("bash -euo pipefail -c 'echo hi'", "shellscript", "echo hi"),
        ("python3 -c 'print(1)'", "python", "print(1)"),
        ("node --eval \"process.exit(0)\"", "javascript", "process.exit(0)"),
        ("sqlite3 app.db \"select * from users\"", "sql", "select * from users"),
        ("env FOO=1 sudo -u bob python3 -c 'print(1)'", "python", "print(1)"),
        ("timeout 30 python3 -c 'print(1)'", "python", "print(1)"),
        ("arch -arch x86_64 node -e 'console.log(1)'", "javascript", "console.log(1)"),
        ("bun --cwd dir -e 'console.log(1)'", "typescript", "console.log(1)"),
        ("bun -d FOO:3 -l .js:jsx -e 'console.log(FOO)'", "typescript", "console.log(FOO)"),
        ("zsh +bc 'echo hi'", "shellscript", "echo hi"),
        ("FOO=$(python3 -c 'print(1)')", "python", "print(1)"),
        ("export FOO=$(node -e 'console.log(1)')", "javascript", "console.log(1)"),
        ("ARR=($(python3 -c 'print(1)'))", "python", "print(1)"),
        ("a[$(python3 -c 'print(1)')]=2", "python", "print(1)"),
        ("(( x = $(python3 -c 'print(1)') ))", "python", "print(1)"),
        ("for (( i = $(python3 -c 'print(0)'); i < 1; i++ )); do :; done", "python", "print(0)"),
        ("psql -Atc 'select 1' db", "sql", "select 1"),
        ("deno eval 'console.log(1)'", "typescript", "console.log(1)"),
        ("osascript -l JavaScript -e 'Application(\"Finder\")'", "javascript", "Application(\"Finder\")"),
    ])
    func inlineScripts(command: String, language: String, script: String) {
        #expect(Self.scripts(command) == [[language, script, script]])
    }

    @Test func heredocLanguages() {
        // `UnifiedDiff.language(forPath:)` names TypeScript `ts`, which CodeHighlighter reads as TypeScript.
        #expect(Self.scripts("cat > src/app.ts <<'EOF'\nconst a = 1;\nEOF").map { $0[0] } == ["ts"])
        #expect(Self.scripts("kubectl apply -f - <<'YAML'\nkind: Pod\nYAML").map { $0[0] } == ["yaml"])
        #expect(Self.scripts("cat <<EOF | python3\nprint(1)\nEOF").map { $0[0] } == [])
        #expect(Self.scripts("python3 <<-PY\n\tprint(1)\n\tPY\necho after").map { $0[1] } == ["\tprint(1)\n"])
    }

    @Test func crlfKeepsSourceSpans() {
        let command = "cat <<'EOF' > x.ts\r\nconst a = 1;\r\nEOF\r\npython3 -c 'print(1)'\r\necho done"
        #expect(Self.scripts(command) == [["ts", "const a = 1;\n", "const a = 1;\r\n"], ["python", "print(1)", "print(1)"]])
    }

    @Test(arguments: [
        "python3 build.py <<EOF\ndata\nEOF",
        "rg -n \"foo\" src && git status",
        "bun run dev -p 3000",
        "zsh -b -c 'echo hi'",
        "echo $(( $(python3 -c 'print(1)' | ) ))",
        "python3 -c 'unclosed",
    ])
    func findsNothing(command: String) {
        #expect(Self.scripts(command).isEmpty)
    }

    @Test func colorsEachScriptInItsLanguage() {
        let plain = NSColor.textColor
        let s = NSMutableAttributedString(string: "bash -lc \"python3 -c 'print(1)'\"", attributes: [.foregroundColor: plain])
        EmbeddedScripts.color(s, plain: plain)
        let printRange = (s.string as NSString).range(of: "print")
        let pythonColors = CodeHighlighter.tokens("print(1)", language: "python").map(\.kind.color)
        #expect(s.attribute(.foregroundColor, at: printRange.location, effectiveRange: nil) as? NSColor == pythonColors.first)
    }

    /// Substitutions thousands deep neither overflow the stack nor hang, and a few still read.
    @Test func deepSubstitutionsAreBounded() {
        for (open, close) in [("$(", ")"), ("<(", ")"), ("$((1+", "))"), ("\"$(", ")\"")] {
            #expect(EmbeddedScripts.scripts(String(repeating: open, count: 4_000) + "x" + String(repeating: close, count: 4_000)).isEmpty)
        }
        #expect(Self.scripts("echo $(echo $(echo $(node -e 'a()')))").map { $0[1] } == ["a()"])
    }

    /// The scan runs on the main thread while a command box lays out. 450 lines of heredoc, near the cap, stay well under a frame.
    @Test func longCommandsStayFast() {
        let body = String(repeating: "print('x' * 80)  # \(String(repeating: "y", count: 40))\n", count: 450)
        let command = "python3 - <<'PY'\n\(body)PY\necho \"$(node -e 'console.log(1)')\""
        let clock = ContinuousClock()
        var count = 0
        let elapsed = clock.measure { for _ in 0..<10 { count += EmbeddedScripts.scripts(command).count } }
        #expect(count == 20)
        print("EmbeddedScripts: \(command.utf16.count) units, \(elapsed / 10) per scan")
        #expect(elapsed / 10 < .milliseconds(50))
        #expect(EmbeddedScripts.scripts(String(repeating: "x", count: EmbeddedScripts.limit + 1)).isEmpty)
    }
}
