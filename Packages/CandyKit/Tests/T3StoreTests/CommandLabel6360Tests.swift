import Foundation
import Testing
@testable import T3Store

/// commandLabel.test.ts at 6360 (#57562 and before), as tables.
@Suite struct CommandLabel6360Tests {
    @Test func programNames() {
        let cases: [(String, String?)] = [
            // unwraps shell scripts without executing them
            (#"bash -euo pipefail -c "ls -la""#, "ls"),
            ("zsh -lc 'CI=1 env -u DEBUG sudo -u root vp test run'", "vp"),
            ("/bin/zsh -lc 'git status\nsed -n '\"'1,20p' apps/web/src/components/DiffPanel.tsx\"", "git"),
            (#"powershell -NoP -exec bypass -c "git status""#, "git"),
            (#"powershell -Command ".venv\Scripts\python.exe -m pytest""#, "python.exe"),
            (#"cmd /c "node_modules\.bin\vitest run""#, "vitest"),
            (#"cmd /c node_modules\.bin\vitest.cmd run"#, "vitest.cmd"),
            (#"cmd /s /c ""C:\Program Files\Git\cmd\git.exe" status""#, "git.exe"),
            (#"cmd /c "C:\Python312\python scripts\build.bat""#, "python"),
            (#"cmd /c"npm test""#, "npm"),
            ("cmd.exe /s /Kgit status", "git"),
            (#"bash -c 'my\tool --version'"#, "mytool"),
            ("fish -C 'set -x CI 1' -c 'git status'", "git"),
            ("fish -dcomplete -lc 'git status'", "git"),
            ("fish --debug-output fish.log -c 'git status'", "git"),
            ("bash -O extglob -c 'git status'", "git"),
            ("zsh -O -c 'git status'", "git"),
            ("zsh --emulate sh -c 'git status'", "git"),
            // preserves ordinary programs and actual shell launches
            ("sudo -u root pnpm test", "pnpm"),
            ("zsh script.sh -c 'git status'", "zsh"),
            (#"my\tool --version"#, "mytool"),
            (#"a\b\c --version"#, "abc"),
            (#"&"C:\Program Files\Git\cmd\git.exe" status"#, "git.exe"),
            (#"&'C:\tools\run.exe' -Release"#, "run.exe"),
            (#"&'C:\tools\my`tool.exe' -Release"#, "my`tool.exe"),
            // PowerShell stdin markers
            ("pwsh -NoProfile -Command -", nil),
            ("powershell -c -", nil),
            ("powershell.exe -File -", nil),
            // skips shell setup unless an assignment runs a command
            ("vp test && git status", "vp"),
            ("cd packages/client-runtime && vp test run", "vp"),
            ("# first comment\n  # second comment\ngit status", "git"),
            ("source ~/.nvm/nvm.sh && nvm use", "nvm"),
            (#"DIR="$(python3 -c "import sys; print(sys.version)")" && pnpm test"#, nil),
            // process-launch wrappers
            ("timeout 10s python3 script.py", "python3"),
            (#"script -qec "cd /app && pytest -q" /dev/null"#, "pytest"),
            ("script -q -a /dev/null git status", "git"),
            (#"script --quiet --return -c "git status" /dev/null"#, "git"),
            (#"script -qc"npm test" /dev/null"#, "npm"),
            ("nice make -j8", "make"),
            (#"nice -n -5 python3 -c "print(1)""#, "python3"),
            ("nice --adjustment=10 cargo test", "cargo"),
            ("nice -10 cargo test", "cargo"),
            ("nice -n 10 -- git status", "git"),
            ("time -p -- git status", "git"),
            ("nice -n 10", "nice"),
            ("nice -n invalid cargo", "nice"),
            // negation
            ("! git diff --quiet", "git"),
            ("bash -c '! grep -q x f && npm test'", "grep"),
            ("! true || npm test", nil),
            // shell syntax, lookups and commandless wrappers
            ("command -v git", nil),
            ("command -v rg || exit 1", nil),
            ("if test -f package.json; then vp test; fi", nil),
            // redirections before the program
            (#">"" git status"#, "git"),
            ("2>'' git status", "git"),
            (#"nohup >"" git status"#, "git"),
            (#"command sudo >"" git status"#, "git"),
            ("command nohup 2>err git status", "git"),
            ("command nohup > out git status", "git"),
            (#"command <<<"" -p git status"#, "git"),
            (#"builtin <<<"" -- echo hi"#, "echo"),
            // the command after a lookup guard
            ("command -v pnpm >/dev/null && pnpm install", "pnpm"),
            ("command -pv node && node build.js", "node"),
            ("command -V rg >/dev/null 2>&1 || exit 1; rg TODO", "rg"),
            // the command after a heredoc
            ("cd repo <<$'E\\x4fF'\nbody\nEOF\ngit status", "git"),
            ("cd repo <<$$'x'\nbody\n$$x\ngit status", "git"),
            // ANSI-C byte escapes
            (#"bash -c $'caf\xc3\xa9 --version'"#, "café"),
            (#"bash -c $'caf\303\251 --version'"#, "café"),
            (#"bash -c $'echo \xef\xbb\xbfhi'"#, "echo"),
            // fish payloads
            ("fish -c'git status'", "git"),
            ("fish -lc'git status'", "git"),
            ("fish --command='git status'", "git"),
            ("fish -c\"echo a\ngit status\"", "echo"),
            ("fish -dcomplete -c'git status'", "git"),
            ("fish -c'git status' extra", "git"),
            ("fish -c'echo a' -c'echo b'", "echo"),
            ("fish --command=", nil),
            // CandyWrapper's own: a delay before work stays generic, and an embedded script names its interpreter
            ("sleep 5 && npm test", nil),
            ("python3 - <<'EOF'\nprint(1)\nEOF", "python3"),
        ]
        for (command, program) in cases { #expect(commandProgramName(command) == program, "\(command)") }
    }

    @Test func windowsHostReadsBareBackslashPaths() {
        let cases: [(String, String)] = [
            (#".venv\Scripts\python.exe -m pytest"#, "python.exe"),
            (#"node_modules\.bin\vitest run"#, "vitest"),
            (#"bash -c 'my\tool --version'"#, "mytool"),
        ]
        for (command, program) in cases { #expect(commandProgramName(command, windowsHost: true) == program, "\(command)") }
    }

    @Test func displayText() {
        let cases: [(String, String)] = [
            (#"bash -eo pipefail -c "printf ok""#, "printf ok"),
            ("zsh --emulate sh -c 'printf ok'", "printf ok"),
            (#"bash -c $'caf\xc3\xa9 --version'"#, "café --version"),
            (#"bash -c $'caf\303\251 --version'"#, "café --version"),
            (#"bash -c $'echo \xef\xbb\xbfhi'"#, "echo \u{FEFF}hi"),
            ("fish -c'git status'", "git status"),
            ("fish -lc'git status'", "git status"),
            ("fish --command='git status'", "git status"),
            ("fish -c\"echo a\ngit status\"", "echo a\ngit status"),
            ("fish -dcomplete -c'git status'", "git status"),
            ("fish -c'git status' extra", "fish -c'git status' extra"),
            ("fish -c'echo a' -c'echo b'", "fish -c'echo a' -c'echo b'"),
            ("fish --command=", "fish --command="),
            (#"/bin/zsh -lc 'curl -H "Authorization: Bearer [REDACTED_SECRET]" https://example.com'"#,
             #"curl -H "Authorization: Bearer [REDACTED_SECRET]" https://example.com"#),
            (#""C:\Program Files\PowerShell\7\pwsh.exe" -Command "Get-Date -Format 'yyyy-MM-dd HH:mm:ss'""#,
             "Get-Date -Format 'yyyy-MM-dd HH:mm:ss'"),
            (#"cmd.exe /c "npm test""#, "npm test"),
            (#"cmd.exe /c"npm test""#, "npm test"),
            ("pwsh -NoProfile -Command -", "pwsh -NoProfile -Command -"),
        ]
        for (input, display) in cases { #expect(commandDisplayText(input) == display, "\(input)") }
    }

    /// Commands are untrusted: deep nesting and huge scripts end quickly instead of recursing or going quadratic.
    @Test func hostileCommandsStayBounded() {
        let nested = String(repeating: "bash -c \"", count: 400) + "git status" + String(repeating: "\"", count: 400)
        _ = commandProgramName(nested)
        let substitutions = String(repeating: "\"$(", count: 2_000) + String(repeating: ")\"", count: 2_000)
        _ = commandProgramName("echo " + substitutions)
        _ = commandDisplayText("echo " + substitutions)
        let chain = Array(repeating: "true", count: 5_000).joined(separator: " && ") + " && git status"
        let started = Date()
        _ = commandProgramName(chain)
        let continuation = "cat <<EOF\n" + String(repeating: "x\\\n", count: 20_000) + "EOF\ngit status"
        _ = commandProgramName(continuation)
        #expect(commandProgramName(String(repeating: "a", count: 200_000)) == String(repeating: "a", count: CommandLabel.labelScanLimit))
        #expect(Date().timeIntervalSince(started) < 5)
    }

    /// Timeline rows are built on background threads, whose stacks are 512 KB, and the command box reads all of a command.
    @Test(arguments: ["\"$(", "$(", "${a:-", "`", "(", "{ ", "bash -c \"", "bash -c '", "\"${a:-", "<(", "if true; then "])
    func deepNestingFitsABackgroundStack(open: String) {
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            for prefix in ["echo ", "bash -c ", "bash -lc '"] {
                let command = prefix + String(repeating: open, count: 100_000)
                _ = commandDisplayText(command)
                _ = commandProgramName(command)
            }
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        #expect(done.wait(timeout: .now() + 30) == .success)
    }
}
