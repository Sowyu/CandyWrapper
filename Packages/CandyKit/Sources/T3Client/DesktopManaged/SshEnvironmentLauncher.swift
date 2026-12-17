import Foundation
import Darwin

/// T3's `SshEnvironmentManager` (packages/ssh/src/tunnel.ts:1330-1765) on the system `/usr/bin/ssh`.
/// It launches or reuses a T3 server on the host, forwards a local port to it, and issues a pairing
/// credential. It owns only the processes it starts, and nothing runs until `ensure` is called.
/// Every argument goes to `Process` as an array, never through a shell. A password lives in memory
/// for this run of the app and reaches ssh only through the askpass helper's environment.
@MainActor
public final class SshEnvironmentLauncher {
    /// `DesktopSshEnvironmentBootstrap` with the pairing token issued (platform.ts:191-196).
    public struct Bootstrap: Sendable {
        public let target: SshEnvironmentTarget
        public let baseURL: URL
        public let credential: String
    }
    /// Asks for a password (`SshPasswordPrompt`): the target and the attempt, 1 or 2. Throws to cancel.
    public typealias PasswordPrompt = @MainActor (SshEnvironmentTarget, Int) async throws -> String
    public var passwordPrompt: PasswordPrompt?
    /// A tunnel that was ready exited on its own (network drop, host reboot).
    public var onTunnelExit: ((SshEnvironmentTarget) -> Void)?

    private struct Tunnel { let target: SshEnvironmentTarget; let process: Process; let baseURL: URL; let localPort: Int; var ready: Bool; var unverified = false }
    private var tunnels: [String: Tunnel] = [:]
    /// `preferredPorts` (tunnel.ts:1979): a rebuilt tunnel takes its old local port, so saved loopback URLs stay valid.
    private var preferredPorts: [String: Int] = [:]
    /// `authSecrets` (tunnel.ts:1336): the password that worked, per target, for later commands and the stop.
    private var authSecrets: [String: String] = [:]
    private var cleanups: [String: Task<Void, Never>] = [:]
    private var cleanupIds: [String: UUID] = [:]
    /// Tunnels that ride the user's ControlMaster: the stdin that keeps each one open, and the ssh command that
    /// cancels its forward. The master keeps a forward after the client that asked for it exits (tunnel.ts:1758-1781).
    private var masterForwards: [ObjectIdentifier: (stdin: Pipe, cancel: [String])] = [:]
    private var operations: [String: Task<Bootstrap, Error>] = [:]
    private let version: String
    private let ssh: URL
    /// This install's id, which the remote records as the launcher of a server it starts, so another app with the
    /// same connection details neither owns nor stops it (tunnel.ts:1356-1370). Never logged.
    private let launcherId: String?

    /// `version` is the T3 release the host downloads (`archiveVersion`, desktop main.ts:117). `launcherId` is 32
    /// lowercase hex characters from `readOrCreateLauncherId`, or nil.
    public init(version: String, ssh: URL = URL(fileURLWithPath: "/usr/bin/ssh"), launcherId: String? = nil) {
        self.version = version; self.ssh = ssh; self.launcherId = SshEnvironmentCommand.validLauncherId(launcherId)
    }

    /// `readOrCreateLauncherId` (desktop DesktopSshEnvironment.ts:103-123): the stored id, else a new one written to
    /// `file`. Nil when the file can't be read for another reason than being absent, so a stored id is never replaced.
    public nonisolated static func readOrCreateLauncherId(at file: URL) -> String? {
        let stored: String
        do { stored = try String(contentsOf: file, encoding: .utf8) } catch CocoaError.fileReadNoSuchFile {
            stored = ""
        } catch { return nil }
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = SshEnvironmentCommand.validLauncherId(trimmed) { return id }
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((id + "\n").utf8).write(to: file, options: .atomic)
        } catch { return nil }
        return id
    }

    /// `markTunnelsUnverified` (tunnel.ts:2034-2037): after a system sleep an open tunnel's ssh may hold a dead
    /// connection, so each one must answer a probe again before a slow answer is trusted.
    public func markTunnelsUnverified() {
        for key in tunnels.keys { tunnels[key]?.unverified = true }
    }

    /// `resolveSshTarget` (command.ts:327-367): `ssh -G` without connecting; the alias alone when that fails.
    public func resolve(alias: String) async throws -> SshEnvironmentTarget {
        let fallback = try SshEnvironmentTarget(alias: alias)
        guard let output = try? await run(SshEnvironmentCommand.resolve(fallback.alias), destination: fallback.alias, input: nil, password: nil, timeout: SshEnvironmentCommand.defaultTimeout),
              let resolved = try? SshEnvironmentTarget.resolved(alias: fallback.alias, output: output) else { return fallback }
        return resolved
    }

    /// `ensureEnvironment` with `issuePairingToken` (tunnel.ts:1681-1736). One run per target at a time.
    public func ensure(_ target: SshEnvironmentTarget) async throws -> Bootstrap {
        // Revalidate decoded or edited registrations before any executable sees them.
        let target = try SshEnvironmentTarget(alias: target.alias, hostname: target.hostname, username: target.username, port: target.port)
        let resolved = target.merging(resolved: try await resolve(alias: target.alias))
        let key = resolved.stateKey
        // Callers save this target; a port ssh -G resolved would pin the alias's current Port (tunnel.ts:2460-2461).
        func requested(_ bootstrap: Bootstrap) -> Bootstrap {
            var saved = bootstrap.target; saved.port = target.port
            return Bootstrap(target: saved, baseURL: bootstrap.baseURL, credential: bootstrap.credential)
        }
        if let task = operations[key] { return requested(try await task.value) }
        let task = Task { try await self.start(resolved) }
        operations[key] = task
        defer { if operations[key] == task { operations[key] = nil } }
        return requested(try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() })
    }

    private func start(_ target: SshEnvironmentTarget) async throws -> Bootstrap {
        let key = target.stateKey
        if let cleanup = cleanups[key] { await cleanup.value }
        let scripts = try SshEnvironmentCommand.scripts(version: version, stateKey: key, launcherId: launcherId)
        let baseURL = try await tunnel(target, scripts: scripts)
        // `issueRemotePairingToken` (tunnel.ts:1454-1504); it may install the archive on a cold host.
        struct Pair: Decodable { let credential: String }
        let output = try await withAuth(target) { password in
            try await self.run(SshEnvironmentCommand.pairing(target, interactive: password != nil), destination: target.destination,
                               input: scripts.pairing, password: password, timeout: SshEnvironmentCommand.archivePairingTimeout, port: target.port)
        }
        let pair: Pair
        do { pair = try SshEnvironmentCommand.decodeJSON(output, as: Pair.self) } catch { throw SshEnvironmentError("SSH pairing returned unparseable output.") }
        guard !pair.credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SshEnvironmentError("SSH pairing command returned an invalid credential.") }
        return Bootstrap(target: target, baseURL: baseURL, credential: pair.credential)
    }

    /// `ensureTunnelEntry` (tunnel.ts:2302-2378): reuses a tunnel that answers within 5 s, or one whose forward is up
    /// but whose server is only slow. Otherwise it closes the stale forward, without the remote stop, then
    /// launches or reuses a server and forwards a local port.
    private func tunnel(_ target: SshEnvironmentTarget, scripts: (launch: String, pairing: String, stop: String)) async throws -> URL {
        let key = target.stateKey
        if let entry = tunnels[key] {
            // Once ssh exits, another account may listen on its port, so a forward whose ssh is gone is never probed.
            let probe: Probe = entry.process.isRunning ? await Self.probe(entry.baseURL, within: Self.tunnelProbeTimeout) : .failed
            if probe == .ready { tunnels[key]?.unverified = false; return entry.baseURL }
            // ssh closes the channel when nothing listens remotely, so a silent forward leads to a live, slow server.
            if probe == .silent, !entry.unverified, Self.listening(on: entry.localPort) { return entry.baseURL }
            tunnels[key] = nil
            cancelMasterForward(entry.process)
            Self.stop(entry.process)
        }
        // `launchOrReuseRemoteServer` (tunnel.ts:1385-1452).
        struct Launch: Decodable { let remotePort: Int; let remoteHost: String?; let serverKind: String? }
        let output = try await withAuth(target) { password in
            try await self.run(SshEnvironmentCommand.launch(target, interactive: password != nil, launcherId: self.launcherId), destination: target.destination,
                               input: scripts.launch, password: password, timeout: SshEnvironmentCommand.archiveLaunchTimeout, port: target.port)
        }
        let launch: Launch
        do { launch = try SshEnvironmentCommand.decodeJSON(output, as: Launch.self) } catch { throw SshEnvironmentError("SSH launch returned unparseable output.") }
        let remoteHost = launch.remoteHost ?? "127.0.0.1"
        guard remoteHost == "127.0.0.1" || remoteHost == "::1" else { throw SshEnvironmentError("SSH launch returned unparseable output.") }
        let localPort = try Self.reservePort(preferred: preferredPorts[key])
        let url = try await withAuth(target) { password in
            do {
                return try await self.forward(target, localPort: localPort, remotePort: launch.remotePort, remoteHost: remoteHost, password: password)
            } catch let error as SshEnvironmentError where error.isAuthenticationFailure {
                // A fresh login can't answer a second factor such as Duo, but the user's signed-in ControlMaster
                // already has. Without one, the failure goes on to the password prompt (tunnel.ts:2207-2217, #30616).
                guard let path = await self.liveControlPath(target) else { throw error }
                return try await self.forward(target, localPort: localPort, remotePort: launch.remotePort, remoteHost: remoteHost, password: nil, controlPath: path)
            }
        }
        preferredPorts[key] = localPort
        return url
    }

    /// `findLiveControlPath` (command.ts:457-478 at 6360): the control path of the user's signed-in ControlMaster for
    /// `target`, nil when none is live.
    private func liveControlPath(_ target: SshEnvironmentTarget) async -> String? {
        func ask(_ preHost: [String]) async -> String? {
            try? await run(SshEnvironmentCommand.command(target, interactive: false, preHost: preHost), destination: target.destination,
                           input: nil, password: nil, timeout: SshEnvironmentCommand.defaultTimeout)
        }
        guard let config = await ask(["-G"]), let path = SshEnvironmentTarget.configValues(config)["controlpath"], path != "none",
              await ask(SshEnvironmentCommand.controlMaster(path) + ["-O", "check"]) != nil else { return nil }
        return path
    }

    /// Takes a closed tunnel's forward out of the user's master, once. It doesn't wait, so it also goes out at quit.
    private func cancelMasterForward(_ process: Process) {
        guard let forward = masterForwards.removeValue(forKey: ObjectIdentifier(process)) else { return }
        let cancel = Process()
        cancel.executableURL = ssh; cancel.arguments = forward.cancel
        cancel.environment = SshEnvironmentCommand.childEnvironment(base: ProcessInfo.processInfo.environment, helper: nil, password: nil)
        cancel.standardInput = FileHandle.nullDevice; cancel.standardOutput = FileHandle.nullDevice; cancel.standardError = FileHandle.nullDevice
        try? cancel.run()
    }

    /// `startSshTunnel` (tunnel.ts:1662-1971): `ssh -N -L`, up to 90 s for ssh to bind the forward, then 20 s for
    /// the server to answer through it.
    private func forward(_ target: SshEnvironmentTarget, localPort: Int, remotePort: Int, remoteHost: String, password: String?, controlPath: String? = nil) async throws -> URL {
        let key = target.stateKey
        // Also refuses a bad port or host before the ControlMaster's forward is built from them.
        var arguments = try SshEnvironmentCommand.tunnel(target, localPort: localPort, remotePort: remotePort, remoteHost: remoteHost, interactive: password != nil)
        let helper = try Self.makeHelper(password: password)
        defer { Self.removeHelper(helper) }
        let process = Process()
        process.standardInput = FileHandle.nullDevice
        if let controlPath {
            let forward = SshEnvironmentCommand.controlMasterForward(localPort: localPort, remotePort: remotePort, remoteHost: remoteHost)
            arguments = SshEnvironmentCommand.controlMasterTunnel(target, path: controlPath, forward: forward)
            let stdin = Pipe()
            process.standardInput = stdin
            masterForwards[ObjectIdentifier(process)] = (stdin, SshEnvironmentCommand.command(
                target, interactive: false, preHost: SshEnvironmentCommand.controlMaster(controlPath) + ["-O", "cancel", "-L", forward]))
        }
        process.executableURL = ssh
        process.arguments = arguments
        process.environment = SshEnvironmentCommand.childEnvironment(base: ProcessInfo.processInfo.environment, helper: helper?.path, password: password)
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe(); process.standardError = errors
        // Keep the last 64 KB of stderr while the tunnel runs, for the failure message.
        let diagnostic = SshEnvironmentOutput()
        errors.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil } else { diagnostic.append(bytes) }
        }
        process.terminationHandler = { [weak self] ended in
            errors.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self?.cancelMasterForward(ended)
                guard let self, let entry = self.tunnels[key], entry.process === ended else { return }
                self.tunnels[key] = nil
                if entry.ready { self.onTunnelExit?(entry.target) }
            }
        }
        do { try process.run() } catch { masterForwards[ObjectIdentifier(process)] = nil; throw error }
        let baseURL = URL(string: "http://127.0.0.1:\(localPort)")!
        // From here `disconnect` also stops the server this launch may have started (the entry scope's finalizer).
        tunnels[key] = Tunnel(target: target, process: process, baseURL: baseURL, localPort: localPort, ready: false)
        func exited() -> SshEnvironmentError {
            tunnels[key] = nil
            let fallback = "SSH tunnel exited unexpectedly for \(target.alias) (exit \(process.terminationStatus))."
            let stderr = diagnostic.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return SshEnvironmentError(stderr.isEmpty ? fallback : stderr)
        }
        // `waitForTunnelForward` (tunnel.ts:1641-1660): ssh binds the forward only after it connects, which can take
        // ConnectTimeout per dead address.
        let bindDeadline = Date().addingTimeInterval(Self.forwardBindTimeout)
        while !Self.listening(on: localPort) {
            if Task.isCancelled { disconnect(target); throw CancellationError() }
            guard process.isRunning else { throw exited() }
            guard Date() < bindDeadline else {
                disconnect(target)
                throw SshEnvironmentError("SSH connection to \(target.alias) did not come up within \(Int(Self.forwardBindTimeout * 1000))ms.")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // `waitForHttpReady` (tunnel.ts:1880-1886, httpReadiness.ts): probes of 5 s every 100 ms for 20 s.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if Task.isCancelled { disconnect(target); throw CancellationError() }
            guard process.isRunning else { throw exited() }
            if await Self.probe(baseURL, within: Self.tunnelProbeTimeout) == .ready {
                tunnels[key]?.ready = true
                return baseURL
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        disconnect(target)
        throw SshEnvironmentError("Timed out waiting 20000ms for backend readiness at \(baseURL.absoluteString).")
    }

    /// `runWithSshAuth` (tunnel.ts:1421-1489): batch mode first; on an auth failure, ask (twice at most)
    /// and retry with the answer through askpass.
    private func withAuth<T>(_ target: SshEnvironmentTarget, _ operation: (String?) async throws -> T) async throws -> T {
        let key = target.stateKey
        var password = authSecrets[key], prompts = 0
        while true {
            do { return try await operation(password) } catch let error as SshEnvironmentError where error.isAuthenticationFailure {
                if password != nil { authSecrets[key] = nil }
                guard let passwordPrompt, prompts < 2, !SshEnvironmentCommand.isAgentSigningFailure(error.description) else { throw error }
                prompts += 1
                password = try await passwordPrompt(target, prompts)
                authSecrets[key] = password
            }
        }
    }

    /// Closes the tunnel and runs T3's stop script (tunnel.ts:1506-1534), which stops only a server this install
    /// launched; a server that was already running, or that another app launched, stays up. Best effort, in the
    /// background. `target` may be the resolved target or the one `ensure` returned.
    public func disconnect(_ target: SshEnvironmentTarget) {
        guard let key = tunnels[target.stateKey] != nil ? target.stateKey : tunnels.first(where: { $0.value.target.isResolution(of: target) })?.key,
              let entry = tunnels.removeValue(forKey: key) else { return }
        preferredPorts[key] = nil
        cancelMasterForward(entry.process)
        Self.stop(entry.process)
        let password = authSecrets[key], version = self.version, launcherId = self.launcherId
        let id = UUID()
        cleanupIds[key] = id
        cleanups[key] = Task {
            defer { if cleanupIds[key] == id { cleanups[key] = nil; cleanupIds[key] = nil } }
            guard let scripts = try? SshEnvironmentCommand.scripts(version: version, stateKey: key, launcherId: launcherId) else { return }
            _ = try? await run(SshEnvironmentCommand.stop(entry.target, interactive: password != nil), destination: entry.target.destination,
                               input: scripts.stop, password: password, timeout: SshEnvironmentCommand.defaultTimeout)
        }
    }

    /// Whether `shutdown` has hosts to wait for.
    public var hasTunnels: Bool { !tunnels.isEmpty }

    /// Quit: closes every tunnel and waits until each host has stopped the server it launched (`closeAllTunnels`,
    /// tunnel.ts:2026-2033). It blocks instead of awaiting, since a quit can start inside a main-queue block and no
    /// main-actor task runs until that returns.
    // ponytail: `timeout` at most, so an unreachable host can't hold up quitting; its server then runs on.
    public func shutdown(timeout: Double = 5) {
        operations.values.forEach { $0.cancel() }; operations.removeAll()
        let entries = tunnels
        tunnels.removeAll()
        var stops: [(process: Process, helper: URL?)] = []
        for (key, entry) in entries {
            cancelMasterForward(entry.process)
            if entry.process.isRunning { entry.process.terminate() }
            let password = authSecrets[key]
            guard let scripts = try? SshEnvironmentCommand.scripts(version: version, stateKey: key, launcherId: launcherId),
                  let helper = try? Self.makeHelper(password: password) as URL?? else { continue }
            let stop = Process(), input = Pipe()
            stop.executableURL = ssh
            stop.arguments = SshEnvironmentCommand.stop(entry.target, interactive: password != nil)
            stop.environment = SshEnvironmentCommand.childEnvironment(base: ProcessInfo.processInfo.environment, helper: helper?.path, password: password)
            stop.standardInput = input; stop.standardOutput = FileHandle.nullDevice; stop.standardError = FileHandle.nullDevice
            guard (try? stop.run()) != nil else { Self.removeHelper(helper); continue }
            // The script is far below the 64 KB a pipe holds, so this can't block.
            try? input.fileHandleForWriting.write(contentsOf: Data(scripts.stop.utf8))
            try? input.fileHandleForWriting.close()
            stops.append((stop, helper))
        }
        authSecrets.removeAll()
        let deadline = Date(timeIntervalSinceNow: timeout)
        while stops.contains(where: { $0.process.isRunning }), Date() < deadline { usleep(20_000) }
        stops.forEach { Self.removeHelper($0.helper) }
    }

    // MARK: Processes

    /// `SSH_TUNNEL_READY_PROBE_TIMEOUT_MS` (tunnel.ts:68-69): probes through the forward pay several round trips.
    nonisolated static let tunnelProbeTimeout = 5.0
    /// `SSH_TUNNEL_CONNECT_TIMEOUT_MS` (tunnel.ts:76).
    nonisolated static let forwardBindTimeout = 90.0

    /// `ready` is a 2xx, `failed` any other answer or a refused connection, `silent` no answer in time.
    enum Probe { case ready, failed, silent }
    private static let probeSession = URLSession(configuration: .ephemeral)
    /// `waitForHttpReady`'s probe (httpReadiness.ts:56-110): GET `/` with `filterStatusOk`.
    private static func probe(_ baseURL: URL, within seconds: Double) async -> Probe {
        var request = URLRequest(url: baseURL.appending(path: "/"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: seconds)
        request.httpMethod = "GET"
        do {
            let (_, response) = try await probeSession.data(for: request)
            return ((response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false) ? .ready : .failed
        } catch let error as URLError where error.code == .timedOut {
            return .silent
        } catch { return .failed }
    }

    /// `hasListenerOnHost(port, "127.0.0.1")`: something accepts a TCP connection on the loopback port.
    nonisolated static func listening(on port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = loopback(port)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    private nonisolated static func loopback(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = UInt16(port).bigEndian
        return address
    }

    /// SIGTERM, then SIGKILL after `grace` (`TUNNEL_SHUTDOWN_TIMEOUT_MS`, 2 s; ssh commands use 1 s, command.ts:294).
    private static func stop(_ process: Process, grace: Double = 2) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(grace))
            if process.isRunning, process.processIdentifier == pid { kill(pid, SIGKILL) }
        }
    }

    /// Writes the askpass script to a fresh 0700 directory in the user's temp folder (`ensureSshAskpassHelpers`,
    /// auth.ts:144-164). Only when a password is in play.
    private static func makeHelper(password: String?) throws -> URL? {
        guard password != nil else { return nil }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("t3code-ssh-runtime-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("ssh-askpass.sh")
        guard fm.createFile(atPath: file.path, contents: Data(SshEnvironmentCommand.askpassScript.utf8), attributes: [.posixPermissions: 0o700]) else {
            try? fm.removeItem(at: directory)
            throw SshEnvironmentError("Failed to prepare SSH authentication helpers.")
        }
        return file
    }
    private static func removeHelper(_ helper: URL?) {
        if let helper { try? FileManager.default.removeItem(at: helper.deletingLastPathComponent()) }
    }

    /// `runSshCommand` (command.ts:162-325): stdin in, stdout back; a non-zero exit throws stderr.
    private func run(_ arguments: [String], destination: String, input: String?, password: String?, timeout: Double, port: Int? = nil) async throws -> String {
        try Task.checkCancellation()
        let helper = try Self.makeHelper(password: password)
        defer { Self.removeHelper(helper) }
        let process = Process(), stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.executableURL = ssh; process.arguments = arguments
        process.environment = SshEnvironmentCommand.childEnvironment(base: ProcessInfo.processInfo.environment, helper: helper?.path, password: password)
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        process.standardOutput = stdout; process.standardError = stderr
        let outReader = Task.detached(priority: .utility) { () -> String in
            let sink = SshEnvironmentOutput()
            while let bytes = try? stdout.fileHandleForReading.read(upToCount: 8192), !bytes.isEmpty { sink.append(bytes) }
            return sink.text
        }
        let errReader = Task.detached(priority: .utility) { () -> String in
            let sink = SshEnvironmentOutput()
            while let bytes = try? stderr.fileHandleForReading.read(upToCount: 8192), !bytes.isEmpty { sink.append(bytes) }
            return sink.text
        }
        let timedOut = SshEnvironmentFlag()
        let expiry = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(timeout)); timedOut.set(); Self.stop(process, grace: 1) } catch {}
        }
        defer { expiry.cancel() }
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
                do { try process.run() } catch {
                    try? stdout.fileHandleForWriting.close(); try? stderr.fileHandleForWriting.close()
                    continuation.resume(throwing: SshEnvironmentError("Failed to spawn SSH command for \(destination)."))
                    return
                }
                if let input {
                    // A script can exceed the pipe buffer; write it off the main actor.
                    DispatchQueue.global(qos: .utility).async {
                        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                        try? stdin.fileHandleForWriting.close()
                    }
                }
            }
        } onCancel: { Task { @MainActor in Self.stop(process, grace: 1) } }
        let out = await outReader.value, err = await errReader.value
        try Task.checkCancellation()
        if timedOut.value { throw SshEnvironmentError("SSH command timed out after \(Int(timeout * 1000))ms.") }
        guard status == 0 else {
            var message = SshEnvironmentCommand.failureMessage(stdout: out, stderr: err, destination: destination, status: status, port: port)
            if let password, !password.isEmpty { message = message.replacingOccurrences(of: password, with: "[redacted]") }
            throw SshEnvironmentError(message)
        }
        return out
    }

    /// `reserveLocalTunnelPort` (tunnel.ts:1627-1638): `preferred` while it is free, else a free loopback port from
    /// the kernel.
    nonisolated static func reservePort(preferred: Int? = nil) throws -> Int {
        if let preferred, (1...65535).contains(preferred), let port = bindLoopback(preferred) { return port }
        guard let port = bindLoopback(0) else { throw SshEnvironmentError("Could not reserve a local SSH port.") }
        return port
    }

    /// Binds a loopback socket to `port` (0 lets the kernel pick), closes it and returns the port it got.
    private nonisolated static func bindLoopback(_ port: Int) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // Node's listen and ssh's forward both set SO_REUSEADDR, so a port whose old connections sit in TIME_WAIT counts as free.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = loopback(port)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { return nil }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } }
        guard got == 0 else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}

/// The last 64 KB of a process stream.
private final class SshEnvironmentOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ bytes: Data) { lock.lock(); defer { lock.unlock() }; data.append(bytes); if data.count > 65536 { data.removeFirst(data.count - 65536) } }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

private final class SshEnvironmentFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.lock(); on = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
}
