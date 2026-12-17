import Foundation
import CryptoKit

/// packages/ssh/src/command.ts:41-117. Only resolved values are persisted, never passwords.
public struct SshEnvironmentTarget: Codable, Equatable, Sendable {
    public var alias: String
    public var hostname: String
    public var username: String?
    public var port: Int?
    public init(alias: String, hostname: String? = nil, username: String? = nil, port: Int? = nil) throws {
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty, !alias.hasPrefix("-"), !alias.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\0" }),
              username.map({ !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains("@") && !$0.contains(where: { $0.isWhitespace || $0 == "\0" }) }) ?? true,
              port.map({ (1...65535).contains($0) }) ?? true else { throw SshEnvironmentError("SSH target is invalid.") }
        self.alias = alias; self.hostname = hostname ?? alias; self.username = username; self.port = port
    }
    /// `parseManualDesktopSshTarget` (ConnectionsSettings.tsx:273-327): `user@host`, `host:port` and
    /// `[v6]:port` in the host field; the Username and Port fields win over them.
    public static func manual(host: String, username: String, port: String) throws -> Self {
        var host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw SshEnvironmentError("SSH host or alias is required.") }
        var user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedPort: Int?
        // `ssh` also takes its URI form, ssh://[user@]host[:port][/], with a percent-encoded user (6360, #58195).
        let uri = host.wholeMatch(of: /(?i)ssh:\/\/(.*?)\/?/)
        if let uri { host = String(uri.1) }
        if let at = host.lastIndex(of: "@"), at > host.startIndex {
            let inline = host[..<at].trimmingCharacters(in: .whitespaces)
            host = host[host.index(after: at)...].trimmingCharacters(in: .whitespaces)
            if user.isEmpty { user = uri == nil ? inline : inline.removingPercentEncoding ?? inline }
        }
        if let m = host.wholeMatch(of: /\[([^\]]+)\](?::(\d+))?/) {
            parsedPort = m.2.flatMap { Int($0) }
            host = m.1.trimmingCharacters(in: .whitespaces)
        } else {
            let parts = host.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy(\.isASCII), let value = Int(parts[1]) {
                host = parts[0].trimmingCharacters(in: .whitespaces); parsedPort = value
            }
        }
        let rawPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawPort.isEmpty {
            // `Number.parseInt` reads the leading digits; anything else is out of range.
            parsedPort = Int(rawPort.prefix { $0.isASCII && $0.isNumber }) ?? 0
        }
        guard !host.isEmpty else { throw SshEnvironmentError("SSH host or alias is required.") }
        if let parsedPort, !(1...65535).contains(parsedPort) { throw SshEnvironmentError("SSH port must be between 1 and 65535.") }
        return try Self(alias: host, username: user.isEmpty ? nil : user, port: parsedPort)
    }
    /// `formatDesktopSshTarget` (EnvironmentRow.tsx:16-19): `user@hostname:port`, an IPv6 host in brackets when a
    /// port follows (6347, #44747).
    public var display: String {
        let host = port != nil && hostname.contains(":") ? "[\(hostname)]" : hostname
        let authority = username.map { "\($0)@\(host)" } ?? host
        return port.map { "\(authority):\($0)" } ?? authority
    }
    /// The route's label (routes.ts:180-185): `SSH user@hostname`.
    public var routeLabel: String { "SSH " + (username.map { "\($0)@" } ?? "") + hostname }
    /// Applies `ssh -G`'s answer the way `ensureEnvironment` does (tunnel.ts:1690-1695): its hostname, and
    /// its user and port unless this target names them.
    public func merging(resolved: Self) -> Self {
        var merged = resolved
        merged.alias = alias
        if let username { merged.username = username }
        if let port { merged.port = port }
        return merged
    }
    /// Whether this resolved target is the one `requested` names: the same alias, and its user and port where it
    /// names them. `ensure` hands back the requested port, so a saved target's state key can differ from the tunnel's.
    public func isResolution(of requested: Self) -> Bool {
        alias == requested.alias && (requested.username == nil || requested.username == username) && (requested.port == nil || requested.port == port)
    }
    public var destination: String { username.map { "\($0)@\(alias)" } ?? alias }
    public var stateKey: String {
        let key = [alias, hostname, username ?? "", port.map(String.init) ?? ""].joined(separator: "\0")
        return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    /// `parseSshConfigOutput` (command.ts:46-60 at 6360): `ssh -G`'s answer, the first value of each key.
    static func configValues(_ output: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count > 1, values[String(words[0])] == nil else { continue }
            values[String(words[0])] = words.dropFirst().joined(separator: " ")
        }
        return values
    }
    public static func resolved(alias: String, output: String) throws -> Self {
        let values = configValues(output)
        return try Self(alias: alias, hostname: values["hostname"], username: values["user"], port: values["port"].flatMap(Int.init))
    }
}

public struct SshEnvironmentError: Error, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ message: String) { description = message }
    public var isAuthenticationFailure: Bool {
        let s = description.lowercased()
        return s.contains("authentication failed") || s.contains("too many authentication failures") ||
            s.range(of: #"permission denied \((?:publickey|password|keyboard-interactive|hostbased|gssapi-with-mic)[^)]*\)"#, options: .regularExpression) != nil
    }
}

public enum SshEnvironmentCommand {
    // Timeouts from tunnel.ts:64-115 (6360), in seconds.
    static let readyTimeout = 60.0, migrationGrace = 120.0, reuseReadyTimeout = 2.0, readyProbeTimeout = 1.0, pidExitWait = 2.0
    static let runtimeRecordWait = 10.0, updateTTL = 60.0 // DESKTOP_UPDATE_IN_PROGRESS_TTL_MS (contracts desktopBootstrap.ts:46)
    static let updateWait = updateTTL + 2 * (reuseReadyTimeout + readyProbeTimeout) + 1
    static let ownerWait = readyTimeout + reuseReadyTimeout + readyProbeTimeout
    /// `REMOTE_LAUNCH_LOCK_WAIT_SECONDS` (tunnel.ts:103-114), 335 s.
    static let launchLockWait = Int((readyTimeout + migrationGrace + 2 * reuseReadyTimeout + 3 * pidExitWait + runtimeRecordWait + 5 * readyProbeTimeout + updateWait + ownerWait).rounded(.up))
    /// The archive launch's ssh budget (tunnel.ts:1411-1413): 900 s for a cold install plus migration grace for the
    /// lock holder and for this launch.
    public static let archiveLaunchTimeout = 900 + 2 * migrationGrace
    /// The pairing command may install the archive too (tunnel.ts:1474).
    public static let archivePairingTimeout = 900.0
    /// `DEFAULT_SSH_COMMAND_TIMEOUT_MS` (command.ts:17).
    public static let defaultTimeout = 60.0

    /// `baseSshArgs` (command.ts:110-129): an alias's own RemoteCommand or RequestTTY must not take over the session.
    public static func base(_ target: SshEnvironmentTarget, interactive: Bool = false) -> [String] {
        ["-o", "BatchMode=\(interactive ? "no" : "yes")", "-o", "ConnectTimeout=10", "-o", "RemoteCommand=none", "-o", "RequestTTY=no"] + (target.port.map { ["-p", String($0)] } ?? [])
    }
    /// `runSshCommand`'s arguments (command.ts:267-280): keepalives so a lost connection fails before a long
    /// budget runs out, and `--` before the destination.
    static func command(_ target: SshEnvironmentTarget, interactive: Bool, preHost: [String] = [], remote: [String] = []) -> [String] {
        base(target, interactive: interactive) + ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"] + preHost + ["--", target.destination] + remote
    }
    /// `resolveSshTarget` (command.ts:420-454).
    public static func resolve(_ alias: String) throws -> [String] {
        command(try SshEnvironmentTarget(alias: alias), interactive: false, preHost: ["-G"])
    }
    /// `launchOrReuseRemoteServer` (tunnel.ts:1405-1416): the state key and, when valid, this install's launcher id.
    public static func launch(_ target: SshEnvironmentTarget, interactive: Bool, launcherId: String? = nil) -> [String] {
        command(target, interactive: interactive, remote: loginShellArgs(validLauncherId(launcherId).map { "\(target.stateKey) \($0)" } ?? target.stateKey))
    }
    /// `issueRemotePairingToken` (tunnel.ts:1471-1473).
    public static func pairing(_ target: SshEnvironmentTarget, interactive: Bool) -> [String] {
        command(target, interactive: interactive, remote: loginShellArgs())
    }
    /// `stopRemoteServer` (tunnel.ts:1524-1530): a plain `sh -s`, no login shell.
    public static func stop(_ target: SshEnvironmentTarget, interactive: Bool) -> [String] {
        command(target, interactive: interactive, remote: ["sh", "-s"])
    }
    /// `remoteLoginShellArgs` (tunnel.ts:1375-1383): shells known to take `-l -c` read their own login profiles,
    /// any other shell keeps `sh -l`. `args` holds only the hex state key and launcher id.
    static func loginShellArgs(_ args: String = "") -> [String] {
        let rest = args.isEmpty ? "" : " -- \(args)"
        return ["sh", "-c", shellSingleQuote(#"case "${SHELL##*/}" in bash|zsh|ksh|fish|nu) exec "$SHELL" -l -c "exec sh -s"# + rest + #"" ;; *) exec sh -l -s"# + rest + " ;; esac")]
    }
    /// `shellSingleQuote` (command.ts:178-180).
    static func shellSingleQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
    /// `validLauncherId` (tunnel.ts:1357-1359): launcher ids reach remote shell commands, so only 32 lowercase hex pass.
    public static func validLauncherId(_ id: String?) -> String? {
        guard let id, id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return id
    }
    /// `startSshTunnel` (tunnel.ts:1706-1729): forwards to the loopback address the remote server bound.
    public static func tunnel(_ target: SshEnvironmentTarget, localPort: Int, remotePort: Int, remoteHost: String = "127.0.0.1", interactive: Bool) throws -> [String] {
        guard (1...65535).contains(localPort), (1...65535).contains(remotePort), remoteHost == "127.0.0.1" || remoteHost == "::1" else { throw SshEnvironmentError("Invalid SSH tunnel port.") }
        let forward = "\(localPort):\(remoteHost == "::1" ? "[::1]" : remoteHost):\(remotePort)"
        return base(target, interactive: interactive) + ["-o", "ExitOnForwardFailure=yes", "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", "-n", "-N", "-L", forward, "--", target.destination]
    }
    /// `controlMasterArgs` (command.ts:131-135 at 6360, #30616): `-F none` keeps the user's configured forwards out
    /// of our requests, and ProxyCommand=false fails closed instead of dialing the host directly once the master is gone.
    static func controlMaster(_ path: String) -> [String] { ["-F", "none", "-o", "ControlPath=\(path)", "-o", "ProxyCommand=false"] }
    /// The bind address is named because the master's own GatewayPorts would otherwise decide it (tunnel.ts:1731-1732).
    static func controlMasterForward(localPort: Int, remotePort: Int, remoteHost: String) -> String {
        "127.0.0.1:\(localPort):\(remoteHost == "::1" ? "[::1]" : remoteHost):\(remotePort)"
    }
    /// The tunnel through a signed-in ControlMaster (tunnel.ts:1738-1753). A mux client with -N exits once the master
    /// takes the forward, so this one holds a session open on stdin: its exit means the tunnel is gone.
    static func controlMasterTunnel(_ target: SshEnvironmentTarget, path: String, forward: String) -> [String] {
        base(target) + controlMaster(path) + ["-o", "ExitOnForwardFailure=yes", "-o", "ControlMaster=no", "-T", "-L", forward,
                                              "--", target.destination, "sh -c 'exec cat >/dev/null'"]
    }
    /// `ASKPASS_POSIX_SCRIPT` (auth.ts:74-84). It holds no secret: ssh runs it with the password in its
    /// environment (`T3_SSH_AUTH_SECRET`), never on a command line or on disk.
    public static let askpassScript = #"""
#!/bin/sh
# Invoked by ssh via SSH_ASKPASS when T3 Code re-runs ssh with a cached password
# from the renderer's in-app prompt. We never expose a native dialog here - if
# T3_SSH_AUTH_SECRET is missing, that's a caller bug and we fail loudly.
if [ "${T3_SSH_AUTH_SECRET+x}" = "x" ]; then
  printf "%s\n" "$T3_SSH_AUTH_SECRET"
  exit 0
fi
printf 'T3 Code ssh-askpass invoked without T3_SSH_AUTH_SECRET.\n' >&2
exit 1

"""#
    /// `buildSshChildEnvironment` (auth.ts:166-198). Drops the live service's `T3_*` and `T3CODE_*` variables
    /// (CLAUDE.md) and any inherited askpass setting.
    public static func childEnvironment(base: [String: String], helper: String?, password: String?) -> [String: String] {
        var env = base.filter { !$0.key.hasPrefix("T3_") && !$0.key.hasPrefix("T3CODE_") && !$0.key.hasPrefix("SSH_ASKPASS") }
        if let helper, let password {
            env["SSH_ASKPASS"] = helper; env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = env["DISPLAY"] ?? "t3code"; env["T3_SSH_AUTH_SECRET"] = password
        }
        return env
    }
    /// `EXACT_ARCHIVE_VERSION` (tunnel.ts:1273-1274): one SemVer segment, safe as a directory name and in quotes.
    static var exactVersion: Regex<Substring> { #/(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/# }
    /// The launch, pairing and stop scripts in archive mode (tunnel.ts:1286-1370): the remote downloads the
    /// pinned release and uses the helpers inside it, so it needs no Node.
    public static func scripts(version: String, stateKey: String, launcherId: String? = nil) throws -> (launch: String, pairing: String, stop: String) {
        guard version.wholeMatch(of: exactVersion) != nil,
              stateKey.range(of: #"^[a-f0-9]{16}$"#, options: .regularExpression) != nil else { throw SshEnvironmentError("Invalid SSH runtime version or state key.") }
        // `applyScriptPlaceholders` (tunnel.ts:233-243) replaces in the listed order: a nested script brings
        // placeholders that later entries fill.
        func replace(_ text: String, _ values: KeyValuePairs<String, String>) -> String {
            values.reduce(text) { $0.replacingOccurrences(of: "@@\($1.key)@@", with: $1.value) }
        }
        // `stripTrailingNewlines` (tunnel.ts:229-231) on every nested script.
        func strip(_ text: String) -> String { String(text.reversed().drop { $0 == "\n" }.reversed()) }
        // ponytail: the archive runner leaves out T3's node-env prelude (only a dev-mode node runner calls it, and its
        // engine check is a serialized JS function), so the remote run-t3.sh differs from the official app's and a
        // managed server one app started restarts once when the other connects. Port the prelude if that matters.
        let releaseBase = "'https://github.com/pingdotgg/t3code/releases/download'"
        let runner = strip(replace(SshRemoteScripts.REMOTE_RUNNER_SCRIPT, [
            "T3_NODE_SCRIPT_PATH": "''", "T3_ARCHIVE_VERSION": "'\(version)'",
            // `redactConfiguredUrl` leaves the default URL as it is: it has no query or credentials.
            "T3_RELEASE_BASE_URL": releaseBase, "T3_RELEASE_BASE_URL_SHOWN": releaseBase,
            "T3_ARCHIVE_LOCK_WAIT_SECONDS": "360", "T3_ARCHIVE_DOWNLOAD_SECONDS": "240", "T3_ARCHIVE_CHECKSUMS_SECONDS": "30",
            "T3_NODE_ENV_SCRIPT": ""]))
        let ms = { (seconds: Double) in String(Int(seconds * 1000)) }
        // `buildRemoteLaunchScript` (tunnel.ts:1324-1348).
        let launch = replace(SshRemoteScripts.REMOTE_LAUNCH_SCRIPT, [
            "T3_UPDATE_MARKER_FILE": "desktop-update-in-progress", "T3_UPDATE_TTL_MS": ms(updateTTL), "T3_UPDATE_TTL_SECONDS": String(Int(updateTTL)),
            "T3_ARCHIVE_MODE": "1", "T3_NODE_ENV_SCRIPT": "", "T3_RUNNER_SCRIPT": runner,
            "T3_PICK_PORT_SCRIPT": strip(SshRemoteScripts.REMOTE_PICK_PORT_SCRIPT), "T3_WAIT_READY_SCRIPT": strip(SshRemoteScripts.REMOTE_WAIT_READY_SCRIPT),
            "T3_MANAGED_SERVER_RUNNING_SCRIPT": SshRemoteScripts.REMOTE_MANAGED_SERVER_RUNNING_SCRIPT,
            "T3_ENSURE_T3_HOME_SCRIPT": SshRemoteScripts.REMOTE_ENSURE_T3_HOME_SCRIPT,
            "T3_DEFAULT_REMOTE_PORT": "3773", "T3_REMOTE_PORT_SCAN_WINDOW": "200", "T3_READY_TIMEOUT_MS": ms(readyTimeout),
            "T3_MIGRATION_GRACE_MS": ms(migrationGrace), "T3_READY_TIMEOUT_SECONDS": String(Int(readyTimeout)),
            "T3_REUSE_READY_TIMEOUT_MS": ms(reuseReadyTimeout), "T3_READY_PROBE_TIMEOUT_MS": ms(readyProbeTimeout),
            "T3_PID_EXIT_WAIT_TICKS": String(Int(pidExitWait * 10)), "T3_LAUNCH_LOCK_WAIT_SECONDS": String(launchLockWait),
            "T3_RUNTIME_RECORD_WAIT_SECONDS": String(Int(runtimeRecordWait))])
        let pairing = replace(SshRemoteScripts.REMOTE_PAIRING_SCRIPT, [
            "T3_STATE_KEY": stateKey, "T3_ENSURE_T3_HOME_SCRIPT": SshRemoteScripts.REMOTE_ENSURE_T3_HOME_SCRIPT, "T3_RUNNER_SCRIPT": runner])
        let stop = replace(SshRemoteScripts.REMOTE_STOP_SCRIPT, [
            "T3_STATE_KEY": stateKey, "T3_LAUNCHER_ID": validLauncherId(launcherId) ?? "",
            "T3_MANAGED_SERVER_RUNNING_SCRIPT": SshRemoteScripts.REMOTE_MANAGED_SERVER_RUNNING_SCRIPT])
        return (launch, pairing, stop)
    }
    /// `isSshAgentSigningFailure` (auth.ts:290-296): a password can't fix a local agent that refused to sign.
    static func isAgentSigningFailure(_ message: String) -> Bool {
        message.range(of: #"sign_and_send_pubkey: signing failed(?: for [^\n]* from agent:|: (?:agent refused operation|communication with agent failed))"#, options: .regularExpression) != nil
    }
    /// `decodeRemoteJsonOutput` (tunnel.ts:228-246) with `extractJsonObject` (schemaJson.ts:87-115): the output as JSON,
    /// else the first object in it that decodes, since login banners come first and the pairing answer spans lines.
    public static func decodeJSON<T: Decodable>(_ output: String, as: T.Type) throws -> T {
        let bytes = Array(output.utf8)
        func decode(_ part: ArraySlice<UInt8>) -> T? { try? JSONDecoder().decode(T.self, from: Data(part)) }
        if let value = decode(bytes[...]) { return value }
        // A brace quoted in a banner can shift the string state, so each opener gets its own scan.
        // ponytail: 200 openers at most, raise it if a host's banner holds more.
        for start in bytes.indices.lazy.filter({ bytes[$0] == UInt8(ascii: "{") }).prefix(200) {
            var depth = 0, inString = false, escaping = false
            scan: for index in start..<bytes.count {
                let byte = bytes[index]
                if inString {
                    if escaping { escaping = false } else if byte == UInt8(ascii: "\\") { escaping = true } else if byte == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "}"):
                    depth -= 1
                    if depth == 0 {
                        if let value = decode(bytes[start...index]) { return value }
                        break scan
                    }
                default: break
                }
            }
        }
        throw SshEnvironmentError("SSH returned unparseable output.")
    }
    /// `redactSshErrorOutput` (command.ts:139-147).
    public static func diagnostic(_ text: String) -> String {
        let redacted = text.replacingOccurrences(of: #"("(?:access_token|bearerToken|credential|pairingToken|token)"\s*:\s*")[^"]+(")"#, with: "$1[redacted]$2", options: [.regularExpression, .caseInsensitive])
        return redacted.count > 4000 ? redacted.prefix(4000) + "\n[truncated]" : redacted
    }
    /// `normalizeSshErrorMessage` (command.ts:149-160): stderr, else redacted stdout, else a fallback.
    public static func failureMessage(stdout: String, stderr: String, destination: String, status: Int32, port: Int? = nil) -> String {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        // `hostKeyVerificationMessage` (command.ts:190-211): the app never answers host key prompts, so it tells the
        // user the command to check the fingerprint with.
        if stderr.contains("Host key verification failed") {
            let command = (["ssh"] + (port.map { ["-p", String($0)] } ?? []) + (destination.hasPrefix("-") ? ["--"] : []) + [destination])
                .map { $0.range(of: #"^[A-Za-z0-9_@%+=:,./-]+$"#, options: .regularExpression) != nil ? $0 : shellSingleQuote($0) }.joined(separator: " ")
            let guidance = stderr.contains("REMOTE HOST IDENTIFICATION HAS CHANGED")
                ? "The host key for \(destination) has changed since it was trusted. Only if you expect this change, remove the old key with the `ssh-keygen -R` command in the output below, run `\(command)` in a terminal, check that the new host key fingerprint is the one you expect, then try again."
                : "SSH could not verify the host key for \(destination). Run `\(command)` in a terminal, check that the host key fingerprint is the one you expect, then try again."
            return guidance + "\n\n" + err
        }
        if !err.isEmpty { return err }
        let out = diagnostic(stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "SSH command failed for \(destination) (exit \(status))." : out
    }
}
