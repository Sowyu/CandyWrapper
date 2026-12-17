import Foundation
import Testing
import T3Protocol
@testable import T3Client

struct DesktopManagedEnvironmentTests {
    @Test func discoversOnlyConcreteNames() {
        #expect(SshEnvironmentDiscovery.aliases(config: "Host * !bad devbox web?\nHost=server # comment\nHost devbox") == ["devbox", "server"])
        #expect(SshEnvironmentDiscovery.knownHosts("|1|hashed key\n@cert-authority [host]:2222,other key\n*.wild key\n# comment") == ["host", "other"])
    }
    @Test func targetAndCommandSafety() throws {
        let target = try SshEnvironmentTarget.manual(host: " alice@[::1]:2222 ", username: "bob", port: "2200")
        #expect(target.alias == "::1" && target.username == "bob" && target.port == 2200)
        #expect(throws: (any Error).self) { try SshEnvironmentTarget(alias: "-oProxyCommand=evil") }
        #expect(throws: (any Error).self) { try SshEnvironmentTarget(alias: "host", username: "-oProxyCommand=evil") }
        #expect(throws: (any Error).self) { try SshEnvironmentTarget(alias: "two hosts") }
        let resolved = try SshEnvironmentTarget.resolved(alias: "devbox", output: "hostname example.invalid\nuser first\nuser ignored\nport 2222\n")
        #expect(resolved.hostname == "example.invalid" && resolved.username == "first" && resolved.port == 2222)
        let args = try SshEnvironmentCommand.tunnel(resolved, localPort: 54321, remotePort: 3773, interactive: true)
        #expect(args.suffix(6) == ["-n", "-N", "-L", "54321:127.0.0.1:3773", "--", "first@devbox"])
        #expect(args.contains("ControlPath=none") && args.contains("ExitOnForwardFailure=yes") && args.contains("BatchMode=no"))
        #expect(args.contains("RemoteCommand=none") && args.contains("RequestTTY=no"))
        #expect(try SshEnvironmentCommand.resolve("devbox").suffix(3) == ["-G", "--", "devbox"])
    }
    /// tunnel.ts:1375-1383 and 1405-1416, command.ts:267-280, and the forward host from tunnel.ts:1706.
    @Test func sshArgumentsMatchT3() throws {
        let target = try SshEnvironmentTarget(alias: "devbox", username: "alice", port: 2222)
        let key = target.stateKey
        func login(_ args: String) -> String {
            let rest = args.isEmpty ? "" : " -- \(args)"
            return "'case \"${SHELL##*/}\" in bash|zsh|ksh|fish|nu) exec \"$SHELL\" -l -c \"exec sh -s\(rest)\" ;; *) exec sh -l -s\(rest) ;; esac'"
        }
        let id = String(repeating: "a", count: 32)
        let cases: [(name: String, args: [String], tail: [String])] = [
            ("launch", SshEnvironmentCommand.launch(target, interactive: false), ["--", "alice@devbox", "sh", "-c", login(key)]),
            ("launch with id", SshEnvironmentCommand.launch(target, interactive: false, launcherId: id), ["--", "alice@devbox", "sh", "-c", login("\(key) \(id)")]),
            ("launch with bad id", SshEnvironmentCommand.launch(target, interactive: false, launcherId: "x;rm -rf ~"), ["--", "alice@devbox", "sh", "-c", login(key)]),
            ("pairing", SshEnvironmentCommand.pairing(target, interactive: true), ["--", "alice@devbox", "sh", "-c", login("")]),
            ("stop", SshEnvironmentCommand.stop(target, interactive: false), ["--", "alice@devbox", "sh", "-s"]),
        ]
        for c in cases {
            #expect(Array(c.args.suffix(c.tail.count)) == c.tail, "\(c.name)")
            #expect(Array(c.args.prefix(14)) == ["-o", "BatchMode=\(c.name == "pairing" ? "no" : "yes")", "-o", "ConnectTimeout=10", "-o", "RemoteCommand=none",
                                                 "-o", "RequestTTY=no", "-p", "2222", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"], "\(c.name)")
        }
        let hosts: [(remoteHost: String, forward: String?)] = [("127.0.0.1", "41773:127.0.0.1:3774"), ("::1", "41773:[::1]:3774"), ("localhost", nil), ("0.0.0.0", nil)]
        for h in hosts {
            let args = try? SshEnvironmentCommand.tunnel(target, localPort: 41773, remotePort: 3774, remoteHost: h.remoteHost, interactive: false)
            #expect(args.map { $0[$0.firstIndex(of: "-L")! + 1] } == h.forward, "\(h.remoteHost)")
        }
    }
    /// `validLauncherId` (tunnel.ts:1357-1359) and `readOrCreateLauncherId` (desktop DesktopSshEnvironment.ts:103-123).
    @Test func launcherIdIsHexAndPersists() throws {
        let ids: [(String?, Bool)] = [(String(repeating: "0123456789abcdef", count: 2), true), (String(repeating: "A", count: 32), false),
                                      (String(repeating: "a", count: 31), false), (String(repeating: "a", count: 33), false), ("", false), (nil, false),
                                      ("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;", false), ("ａ" + String(repeating: "a", count: 31), false)]
        for (id, valid) in ids { #expect((SshEnvironmentCommand.validLauncherId(id) != nil) == valid, "\(id ?? "nil")") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cw-launcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("state/ssh-launcher-id")
        let first = try #require(SshEnvironmentLauncher.readOrCreateLauncherId(at: file))
        #expect(SshEnvironmentCommand.validLauncherId(first) == first)
        #expect(try String(contentsOf: file, encoding: .utf8) == first + "\n")
        #expect(SshEnvironmentLauncher.readOrCreateLauncherId(at: file) == first)
        try "not an id\n".write(to: file, atomically: true, encoding: .utf8)
        let second = try #require(SshEnvironmentLauncher.readOrCreateLauncherId(at: file))
        #expect(second != first && SshEnvironmentCommand.validLauncherId(second) == second)
        // A file it can't read as text keeps its contents.
        try FileManager.default.removeItem(at: file); try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        #expect(SshEnvironmentLauncher.readOrCreateLauncherId(at: file) == nil)
    }
    /// The timeouts tunnel.ts:64-115 computes, and the archive launch budget of tunnel.ts:1411-1413.
    @Test func launchBudgetsMatchT3() {
        #expect(SshEnvironmentCommand.launchLockWait == 335)
        #expect(SshEnvironmentCommand.archiveLaunchTimeout == 1140)
        #expect(SshEnvironmentCommand.archivePairingTimeout == 900)
        #expect(SshEnvironmentLauncher.tunnelProbeTimeout == 5 && SshEnvironmentLauncher.forwardBindTimeout == 90)
    }
    @Test func scriptsFillEveryPlaceholderAndParse() throws {
        let target = try SshEnvironmentTarget(alias: "fixture")
        let scripts = try SshEnvironmentCommand.scripts(version: "0.1.17-nightly.20261217.6360", stateKey: target.stateKey, launcherId: String(repeating: "b", count: 32))
        let launch = scripts.launch
        for (name, text) in [("launch", launch), ("pairing", scripts.pairing), ("stop", scripts.stop)] {
            #expect(!text.contains("@@"), "\(name)")
            // `sh -n` accepts a JavaScript `${call(x)}` left in the text, and the shell then stops on it at run time.
            #expect(text.firstMatch(of: /\$\{\w+\(/) == nil, "\(name)")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("cw-ssh-\(UUID().uuidString).sh")
            try text.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            let check = Process(); check.executableURL = URL(fileURLWithPath: "/bin/sh"); check.arguments = ["-n", file.path]
            try check.run(); check.waitUntilExit()
            #expect(check.terminationStatus == 0, "\(name) does not parse")
        }
        // The 2 minute grace a migrating server gets (#57950), the lock wait and the exit wait ticks.
        for value in [#"server_migrating && wait_ready "120000""#, #"-ge 335 ]"#, #"-lt 20 ]"#, "desktop-update-in-progress", "pid_ours()", #"[ -L "$HOME/.t3" ]"#] { #expect(launch.contains(value), "\(value)") }
        #expect(scripts.pairing.contains(#"[ -L "$HOME/.t3" ]"#))
        #expect(scripts.stop.contains(#"LAUNCHER_ID="\#(String(repeating: "b", count: 32))""#) && scripts.stop.contains("managed_server_running()"))
    }
    /// T3's "another desktop with the same connection details neither owns nor stops the server" (tunnel.test.ts:1225-1260),
    /// against the stop script alone in an empty HOME.
    @Test func stopScriptLeavesAnotherLaunchersServer() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cw-ssh-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let target = try SshEnvironmentTarget(alias: "fixture")
        let state = home.appendingPathComponent(".t3/ssh-launch/\(target.stateKey)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try (String(repeating: "a", count: 32) + "\n").write(to: state.appendingPathComponent("launcher"), atomically: true, encoding: .utf8)
        try "12345\n".write(to: state.appendingPathComponent("port"), atomically: true, encoding: .utf8)
        func stop(_ id: String?) throws -> String {
            let script = try SshEnvironmentCommand.scripts(version: "1.2.3", stateKey: target.stateKey, launcherId: id).stop
            let p = Process(), out = Pipe(), input = Pipe()
            p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-s"]
            p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            p.standardInput = input; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run()
            try input.fileHandleForWriting.write(contentsOf: Data(script.utf8)); try input.fileHandleForWriting.close()
            p.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        #expect(try stop(String(repeating: "b", count: 32)) == "{\"stopped\":false}\n")
        #expect(FileManager.default.fileExists(atPath: state.appendingPathComponent("port").path))
        #expect(try stop(String(repeating: "a", count: 32)) == "{\"stopped\":true}\n")
        #expect(!FileManager.default.fileExists(atPath: state.appendingPathComponent("port").path))
    }
    @Test func hostKeyAndAgentFailures() {
        let unknown = SshEnvironmentCommand.failureMessage(stdout: "", stderr: "Host key verification failed.\n", destination: "alice@devbox", status: 255, port: 2222)
        #expect(unknown.hasPrefix("SSH could not verify the host key for alice@devbox. Run `ssh -p 2222 alice@devbox` in a terminal"))
        #expect(unknown.hasSuffix("\n\nHost key verification failed."))
        let changed = SshEnvironmentCommand.failureMessage(stdout: "", stderr: "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed.", destination: "odd host", status: 255)
        #expect(changed.hasPrefix("The host key for odd host has changed") && changed.contains("run `ssh 'odd host'` in a terminal"))
        #expect(SshEnvironmentCommand.isAgentSigningFailure("sign_and_send_pubkey: signing failed for ED25519 \"key\" from agent: agent refused operation\nalice@devbox: Permission denied (publickey)."))
        #expect(!SshEnvironmentCommand.isAgentSigningFailure("alice@devbox: Permission denied (publickey,password)."))
    }
    /// "when the tunnel cannot sign in again" (tunnel.test.ts, #30616), against a stand-in ssh: only the signed-in
    /// master passes the host's one-time-code prompt.
    @Test(arguments: [true, false]) @MainActor func tunnelRidesALiveControlMaster(masterLive: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cw-ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        if masterLive { try Data().write(to: dir.appending(path: "cm")) }
        let ssh = dir.appending(path: "ssh"), log = dir.appending(path: "log")
        let script = #"""
        #!/usr/bin/perl
        use IO::Socket::INET; use IO::Select; use File::Basename;
        $SIG{PIPE} = 'IGNORE';
        my $dir = dirname($0); my $a = join(' ', @ARGV);
        open(my $log, '>>', "$dir/log"); print $log "$a\n"; close $log;
        if ($a =~ / -G /) { print "hostname devbox\ncontrolpath $dir/cm\n"; exit 0 }
        if ($a =~ / -O check /) { exit(-e "$dir/cm" ? 0 : 255) }
        if ($a =~ / -O cancel /) { exit 0 }
        if ($a =~ / -L (\S+)/) {
            my ($port) = $1 =~ /^127\.0\.0\.1:(\d+):/;
            if ($a =~ /ControlPath=none/ || !-e "$dir/cm") { print STDERR "me\@devbox: Permission denied (publickey,keyboard-interactive).\n"; exit 255 }
            exit 1 if IO::Select->new(\*STDIN)->can_read(0.2);
            my $s = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => $port, Listen => 5, ReuseAddr => 1) or exit 1;
            while (my $c = $s->accept) { sysread($c, my $b, 4096); print $c "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"; close $c }
        }
        my $in = join('', <STDIN>);
        if ($in =~ /"stopped":true/) { select(undef, undef, undef, 0.3); open(my $l, '>>', "$dir/log"); print $l "server stopped\n"; close $l }
        print "{\n  \"remotePort\": 3773,\n  \"credential\": \"pair\"\n}\n";
        """#
        try Data(script.utf8).write(to: ssh)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
        func lines(_ part: String) -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.contains(part) }
        }
        func forward(_ line: String) -> Substring? { line.firstMatch(of: /-L (\S+)/)?.1 }

        let launcher = SshEnvironmentLauncher(version: "0.0.41", ssh: ssh)
        let target = try SshEnvironmentTarget(alias: "devbox")
        guard masterLive else {
            await #expect { try await launcher.ensure(target) } throws: { "\($0)".contains("Permission denied") }
            #expect(lines("ProxyCommand=false -o ExitOnForwardFailure").isEmpty)
            return
        }
        let bootstrap = try await launcher.ensure(target)
        #expect(bootstrap.credential == "pair")
        let opened = lines("ProxyCommand=false -o ExitOnForwardFailure")
        #expect(opened.count == 1)
        launcher.disconnect(bootstrap.target)
        for _ in 0..<100 where lines("-O cancel").isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(lines("-O cancel").map(forward) == opened.map(forward))

        // Quitting returns once the host has stopped its server, without any main-actor task running meanwhile.
        for _ in 0..<100 where lines("server stopped").isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        _ = try await launcher.ensure(target)
        launcher.shutdown()
        #expect(lines("server stopped").count == 2)
    }

    @Test func preferredLocalPortIsReusedWhileFree() throws {
        let port = try SshEnvironmentLauncher.reservePort()
        #expect(try SshEnvironmentLauncher.reservePort(preferred: port) == port)
        #expect(!SshEnvironmentLauncher.listening(on: port))
    }
    @Test func scriptsArePinnedQuotedAndNotExecuted() throws {
        let target = try SshEnvironmentTarget(alias: "fixture")
        let scripts = try SshEnvironmentCommand.scripts(version: "0.0.46-nightly.20261009.2861", stateKey: target.stateKey)
        for text in [scripts.launch, scripts.pairing, scripts.stop] { #expect(!text.contains("@@T3_")) }
        #expect(scripts.launch.contains("__ssh-helper wait-ready"))
        #expect(scripts.launch.contains("SHA256SUMS"))
        #expect(scripts.launch.contains("T3_ARCHIVE_VERSION='0.0.46-nightly.20261009.2861'"))
        // Nested scripts lose their trailing newlines, so each heredoc body ends right before its terminator.
        #expect(!scripts.launch.contains("\n\nSH\n"))
        #expect(!scripts.pairing.contains("\n\nSH\n"))
        #expect(scripts.pairing.contains("auth pairing create --base-dir"))
        #expect(scripts.stop.contains("external"))
        #expect(throws: (any Error).self) { try SshEnvironmentCommand.scripts(version: "x';touch evil", stateKey: target.stateKey) }
        #expect(throws: (any Error).self) { try SshEnvironmentCommand.scripts(version: "1.2.3", stateKey: "../../bad") }
        #expect(throws: (any Error).self) { try SshEnvironmentCommand.scripts(version: "01.2.3", stateKey: target.stateKey) }
    }
    @Test func askpassDoesNotPersistSecretOrInheritLiveContext() {
        let env = SshEnvironmentCommand.childEnvironment(base: ["T3CODE_HOME": "live", "T3_SERVICE_LAUNCHER_CONTEXT": "live", "SSH_AUTH_SOCK": "agent", "SSH_ASKPASS": "wrong", "HOME": "/fixture"], helper: "/fixture/helper", password: "fixture-secret")
        #expect(env["T3CODE_HOME"] == nil && env["T3_SERVICE_LAUNCHER_CONTEXT"] == nil)
        #expect(env["SSH_AUTH_SOCK"] == "agent")
        #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
        #expect(env["T3_SSH_AUTH_SECRET"] == "fixture-secret")
        #expect(!SshEnvironmentCommand.askpassScript.contains("fixture-secret"))
        #expect(!SshEnvironmentCommand.diagnostic(#"{"credential":"secret","token":"secret"}"#).contains("secret"))
        #expect(SshEnvironmentError("Permission denied (publickey,password).").isAuthenticationFailure)
        #expect(!SshEnvironmentError("Host key verification failed.").isAuthenticationFailure)
    }
    @Test func bootstrapParsingAndErrors() throws {
        struct Pair: Decodable { let credential: String }
        #expect(try SshEnvironmentCommand.decodeJSON("login banner\n{\"credential\":\"fixture\"}\n", as: Pair.self).credential == "fixture")
        // `auth pairing create --json` prints over several lines, after whatever the login shell says.
        #expect(try SshEnvironmentCommand.decodeJSON("{\n  \"id\": \"a\",\n  \"credential\": \"}\\\"{\",\n  \"scopes\": [\n    \"relay:read\"\n  ]\n}\n", as: Pair.self).credential == "}\"{")
        #expect(try SshEnvironmentCommand.decodeJSON("Use the \"{\" key {}\n{\n  \"credential\": \"fixture\"\n}\nbye\n", as: Pair.self).credential == "fixture")
        #expect(throws: (any Error).self) { try SshEnvironmentCommand.decodeJSON("banner only", as: Pair.self) }
        #expect(SshEnvironmentCommand.failureMessage(stdout: "", stderr: " denied \n", destination: "a@b", status: 255) == "denied")
        #expect(SshEnvironmentCommand.failureMessage(stdout: #"{"token":"s3cret"}"#, stderr: "", destination: "a@b", status: 1) == #"{"token":"[redacted]"}"#)
        #expect(SshEnvironmentCommand.failureMessage(stdout: "", stderr: "", destination: "a@b", status: 7) == "SSH command failed for a@b (exit 7).")
    }
    /// parseManualDesktopSshTarget, formatDesktopSshTarget and the `ssh -G` merge.
    @Test func manualTargetsLabelsAndMerge() throws {
        let inline = try SshEnvironmentTarget.manual(host: "alice@devbox:2222", username: "", port: "")
        #expect(inline.alias == "devbox" && inline.username == "alice" && inline.port == 2222)
        #expect(try SshEnvironmentTarget.manual(host: "[fe80::1]", username: "", port: "").alias == "fe80::1")
        // ssh:// URIs keep their user and host, the user percent-decoded (6360, #58195).
        let uri = try SshEnvironmentTarget.manual(host: "SSH://j%2Edoe@devbox:2222/", username: "", port: "")
        #expect(uri.alias == "devbox" && uri.username == "j.doe" && uri.port == 2222)
        #expect(try SshEnvironmentTarget.manual(host: "ssh://box", username: "", port: "").alias == "box")
        #expect(try SshEnvironmentTarget.manual(host: "j%2Edoe@box", username: "", port: "").username == "j%2Edoe")
        #expect(try SshEnvironmentTarget.manual(host: "box", username: "", port: "22junk").port == 22)
        #expect(throws: (any Error).self) { try SshEnvironmentTarget.manual(host: "  ", username: "", port: "") }
        #expect(throws: (any Error).self) { try SshEnvironmentTarget.manual(host: "box", username: "", port: "70000") }
        #expect(throws: (any Error).self) { try SshEnvironmentTarget.manual(host: "box", username: "", port: "x") }
        // A leading `@` is not a user separator (atIndex > 0).
        #expect(try SshEnvironmentTarget.manual(host: "@box", username: "", port: "").alias == "@box")
        let resolved = try SshEnvironmentTarget.resolved(alias: "devbox", output: "hostname 10.0.0.5\nuser mrm\nport 22\n")
        let merged = inline.merging(resolved: resolved)
        #expect(merged.alias == "devbox" && merged.hostname == "10.0.0.5" && merged.username == "alice" && merged.port == 2222)
        #expect(merged.display == "alice@10.0.0.5:2222" && merged.routeLabel == "SSH alice@10.0.0.5")
        #expect(try SshEnvironmentTarget(alias: "box").merging(resolved: resolved).username == "mrm")
        #expect(try SshEnvironmentTarget(alias: "v6", hostname: "fe80::1", username: "alice", port: 2222).display == "alice@[fe80::1]:2222")
        #expect(try SshEnvironmentTarget(alias: "v6", hostname: "fe80::1").display == "fe80::1")
        // remoteStateKey: SHA-256 of `alias\0hostname\0user\0port`, first 16 hex characters.
        #expect(try SshEnvironmentTarget(alias: "devbox", hostname: "devbox").stateKey == "6a175896758606e2")
    }
    @Test func relayStatusMessages() throws {
        let status = try JSONDecoder().decode(RelayClientInstallStatus.self, from: Data(#"{"status":"unsupported","platform":"linux","arch":"riscv64","version":"1"}"#.utf8))
        #expect(status.unsupportedMessage == "T3 Code cannot install the relay client automatically on linux-riscv64.")
        let event = try JSONDecoder().decode(RelayClientInstallEvent.self, from: Data(#"{"type":"progress","stage":"waiting_for_lock"}"#.utf8))
        #expect(event.stage == .waitingForLock && event.stage?.step == 2)
    }
}
