import Foundation
import Testing
@testable import T3Client

/// #44448 at 6360: the az, gh and glab config folders come from the login shell when the app's environment lacks them.
struct LoginShellEnvironmentTests {
    /// A fake login shell: prints profile noise, then runs the `-ilc` command with the variables its body exports.
    private func fakeShell(_ body: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cw-login-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "zsh")
        try "#!/bin/sh\necho 'Welcome from a noisy profile'\n\(body)\n[ \"$1\" = -ilc ] && exec /bin/sh -c \"$2\"\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    @Test func readsOnlyTheNamedFolders() async throws {
        let shell = try fakeShell("export GH_CONFIG_DIR=/Users/me/.config/gh-work AZURE_CONFIG_DIR=/Users/me/.local/share/azure SECRET=nope")
        let env = await LoginShellEnvironment.read(shell: shell, inherited: ["PATH": "/usr/bin:/bin"])
        #expect(env == ["GH_CONFIG_DIR": "/Users/me/.config/gh-work", "AZURE_CONFIG_DIR": "/Users/me/.local/share/azure"])
    }

    @Test func theAppsOwnValueWins() async throws {
        let shell = try fakeShell("export GLAB_CONFIG_DIR=/from/shell")
        let env = await LoginShellEnvironment.read(shell: shell, inherited: ["PATH": "/usr/bin:/bin", "GLAB_CONFIG_DIR": "/from/app"])
        #expect(env == ["GLAB_CONFIG_DIR": "/from/app"])
    }

    @Test func aHungShellAddsNothingAfterTheTimeout() async throws {
        let shell = try fakeShell("sleep 3")
        let start = ContinuousClock.now
        let env = await LoginShellEnvironment.read(shell: shell, inherited: ["PATH": "/usr/bin:/bin"], timeout: .milliseconds(300))
        #expect(env.isEmpty)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func parseNeedsBothMarkersAndOneLine() {
        let m = { LoginShellEnvironment.marker("GH_CONFIG_DIR", $0) }
        #expect(LoginShellEnvironment.parse("x\n\(m("START"))\n/a\n\(m("END"))\n", names: ["GH_CONFIG_DIR"]) == ["GH_CONFIG_DIR": "/a"])
        #expect(LoginShellEnvironment.parse("\(m("START"))\n/a\n/b\n\(m("END"))\n", names: ["GH_CONFIG_DIR"]).isEmpty)
        #expect(LoginShellEnvironment.parse("\(m("START"))\n/a\n", names: ["GH_CONFIG_DIR"]).isEmpty)
        #expect(!LoginShellEnvironment.captureCommand(["GH_CONFIG_DIR", "bad;rm"]).contains("bad"))
    }

    /// An interactive shell ignores SIGTERM, so the deadline must SIGKILL it or it stays running.
    @Test func aShellIgnoringSIGTERMIsKilledAtTheDeadline() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appending(path: "cw-login-shell-pid-\(UUID().uuidString)")
        let shell = try fakeShell("trap '' TERM; echo $$ > '\(pidFile.path)'; while :; do sleep 0.1; done")
        _ = await LoginShellEnvironment.read(shell: shell, inherited: ["PATH": "/usr/bin:/bin"], timeout: .milliseconds(500))
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        // Process reaps the killed shell shortly after; until then kill(pid, 0) still finds the zombie.
        var alive = true
        for _ in 0..<40 where alive {
            alive = kill(pid, 0) == 0
            if alive { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(!alive)
        if alive { kill(pid, SIGKILL) }
    }
}
