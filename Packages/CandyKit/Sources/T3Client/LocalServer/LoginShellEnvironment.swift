import Darwin
import Foundation

/// The few variables T3's desktop copies from the login shell into a backend's environment when its own lacks them
/// (6360 DesktopShellEnvironment.ts:104-138, :586-622, #44448). CandyWrapper's launcher keeps its clean environment and
/// adds only these, read once per launch.
public enum LoginShellEnvironment {
    /// Where the source control CLIs keep their login: `az`, `gh` and `glab`.
    public static let configDirNames = ["AZURE_CONFIG_DIR", "GH_CONFIG_DIR", "GLAB_CONFIG_DIR"]
    /// `LOGIN_SHELL_TIMEOUT` (DesktopShellEnvironment.ts:150).
    public static let timeout: Duration = .seconds(5)

    /// Each name this app's own environment has, else what `shell -ilc` prints for it. A shell that fails, hangs past
    /// `timeout` or prints nothing usable adds nothing.
    public static func read(names: [String] = configDirNames, shell: String = ProcessTools.loginShell,
                            inherited: [String: String] = ProcessInfo.processInfo.environment,
                            timeout: Duration = timeout) async -> [String: String] {
        var out: [String: String] = [:]
        var missing: [String] = []
        for name in names {
            if let v = inherited[name], !v.isEmpty { out[name] = v } else { missing.append(name) }
        }
        guard !missing.isEmpty, !URL(filePath: shell).lastPathComponent.lowercased().hasPrefix("nu") else { return out }
        let output = await run(shell: shell, command: captureCommand(missing), environment: inherited, timeout: timeout)
        return out.merging(parse(output, names: missing)) { old, _ in old }
    }

    /// `buildEnvironmentCaptureCommand` for POSIX shells and fish: each value between its own markers.
    static func captureCommand(_ names: [String]) -> String {
        names.filter { $0.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) != nil }.map { name in
            "printf '%s\\n' '\(marker(name, "START"))'; printenv \(name) || true; printf '%s\\n' '\(marker(name, "END"))'"
        }.joined(separator: "; ")
    }

    static func marker(_ name: String, _ edge: String) -> String { "__T3CODE_ENV_\(name)_\(edge)__" }

    /// The text between each name's markers, trimmed. Profiles may print around them; a value must be one line.
    static func parse(_ output: String, names: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for name in names {
            guard let start = output.range(of: marker(name, "START") + "\n"),
                  let end = output.range(of: marker(name, "END"), range: start.upperBound..<output.endIndex) else { continue }
            let value = output[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, value.count <= 4096, !value.contains(where: \.isNewline) { out[name] = value }
        }
        return out
    }

    private static func run(shell: String, command: String, environment: [String: String], timeout: Duration) async -> String {
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-ilc", command]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let box = Collected()
        pipe.fileHandleForReading.readabilityHandler = { h in box.append(h.availableData) }
        return await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
            // The shell's exit or the deadline ends the read, whichever comes first. A child a profile left running
            // may keep the pipe open, so the read never waits for its end.
            let finish: @Sendable () -> Void = {
                guard box.finish() else { return }
                pipe.fileHandleForReading.readabilityHandler = nil
                // SIGKILL, because an interactive shell ignores SIGTERM.
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                done.resume(returning: box.text)
            }
            process.terminationHandler = { _ in
                // The last chunk may still sit in the pipe when the exit arrives.
                pipe.fileHandleForReading.readabilityHandler = nil
                box.append(pipe.fileHandleForReading.readAvailableNow())
                finish()
            }
            do { try process.run() } catch { return finish() }
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: finish)
        }
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var done = false
        func append(_ d: Data) { lock.withLock { if !done, data.count < 64 * 1024 { data.append(d.prefix(64 * 1024 - data.count)) } } }
        /// True the first time only.
        func finish() -> Bool { lock.withLock { defer { done = true }; return !done } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }
}

private extension FileHandle {
    /// What the pipe holds right now, without waiting for more.
    func readAvailableNow() -> Data {
        let fd = fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while out.count < 64 * 1024 {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }
}
