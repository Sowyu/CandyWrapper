import AppKit
import Foundation
import Network
import Testing
@testable import DesignSystem
@testable import Features
@testable import T3Client
@testable import T3Transport
import T3Protocol

/// The Tools page end to end against the 6316 sandbox server (127.0.0.1:47392) and a fake MCP server on 127.0.0.1:
/// Add server saves the config, the gateway probes the fake server and lists it as having no sign-in, and Remove
/// drops it again. Opt-in: `CW_TOOLS_E2E=1 scripts/test --filter ToolsSandboxIntegrationTests`. Never the live T3.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CW_TOOLS_E2E"] == "1", "set CW_TOOLS_E2E=1 with the 6316 sandbox running"))
struct ToolsSandboxIntegrationTests {
    static let env = ProcessInfo.processInfo.environment
    static let baseURL = URL(string: env["CW_TOOLS_SANDBOX_URL"] ?? "http://127.0.0.1:47392")!
    static let tokenFile = env["CW_TOOLS_SANDBOX_TOKEN"].map { URL(filePath: $0) }
        ?? URL(filePath: NSHomeDirectory()).appending(path: "CandyWrapper-research/sandbox-6316/session.token")

    @Test(.timeLimit(.minutes(3)))
    func addProbeAndRemove() async throws {
        try #require(Self.baseURL.host == "127.0.0.1" || Self.baseURL.host == "localhost", "the sandbox only")
        var http = EnvironmentHTTP(baseURL: Self.baseURL)
        http.timeout = 5
        let descriptor = try await http.descriptor()
        let token = try String(contentsOf: Self.tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let supervisor = ConnectionSupervisor(dependencies: .init(connect: ConnectionSupervisor.directConnector(
            http: http, environmentId: descriptor.environmentId,
            identity: ClientIdentity(appVersion: "0.0.0-candykit-test"), token: { token })))
        await supervisor.connect()
        for _ in 0..<300 where await supervisor.state.phase != .connected { try await Task.sleep(for: .milliseconds(100)) }
        defer { Task { await supervisor.disconnect() } }

        let fake = try await FakeMcpServer.start()
        defer { fake.stop() }
        let name = "cw-e2e-\(UInt32.random(in: 0..<UInt32.max) % 0xFFFFFF)"
        let url = "http://127.0.0.1:\(fake.port)/mcp"

        print("tools e2e: connected, fake MCP server on \(fake.port)")
        // A run cut short by its time limit leaves its entry behind; drop those first.
        let before = try await supervisor.request("server.getConfig")
        let stale = (before["settings"]?["mcpServers"]?.objectValue ?? [:]).keys.filter { $0.hasPrefix("cw-e2e-") }
        if !stale.isEmpty {
            _ = try await supervisor.request("server.updateSettings", payload: .object(["patch": .object([
                "mcpServers": .object(Dictionary(uniqueKeysWithValues: stale.map { ($0, JSONValue.null) }))])]))
            print("tools e2e: removed stale \(stale)")
        }
        let config = try JSONDecoder().decode(ServerProviderConfig.self, from: JSONEncoder().encode(try await supervisor.request("server.getConfig")))
        let id = descriptor.environmentId
        let c = SettingsPageContext()
        func scope(_ raw: [String: JSONValue]) {
            c.scope = SettingsScopeState(environments: [SettingsScopeEnvironment(
                id: id, label: "sandbox", settings: ServerSettingsValues(.object(raw)), capabilities: config.capabilities)], primaryId: id)
        }
        scope(config.settings.raw.objectValue ?? [:])
        c.request = { _, method, params in try await supervisor.request(method, payload: params) }
        var dialogs: [DialogView] = []
        c.presentDialog = { dialog in dialogs.append(dialog); return ModalHost(panel: dialog) }
        let page = ToolsSettingsView(context: c)
        c.applySettings = { [weak page] _, result in scope(ServerSettingsValues(result).raw); page?.refresh() }

        do {
            page.didShow()
            try await Self.until { page.data != nil }
            #expect(!page.rows.contains { $0.server.name == name })

            let add = try #require(page.body.compactMap { $0 as? SettingsSectionView }.compactMap { $0.headerAction as? ButtonView }
                .first { $0.title == "Add server" })
            add.action?()
            let dialog = try #require(dialogs.last as? McpServerDialog)
            dialog.form.edit({ $0.name = name; $0.kind = .http; $0.url = url }, rebuild: true)
            dialog.submit()
            print("tools e2e: page loaded, saving \(name)")

            // The server saves it, then the gateway asks the fake server and finds no sign-in.
            try await Self.until(seconds: 30) {
                if page.rows.first(where: { $0.server.name == name })?.server.signIn != .noSignIn { page.reload(); return false }
                return true
            }
            let row = try #require(page.rows.first { $0.server.name == name })
            #expect(row.server.summary == url)
            #expect(c.scope.representative?.settings?.raw["mcpServers"]?[name]?["transport"]?["url"]?.stringValue == url)
            #expect(fake.requests.contains("HEAD /mcp"))

            let remove = try #require((row.control as? McpControls)?.views.compactMap { $0 as? ButtonView }
                .first { $0.accessibilityLabel() == "Remove \(name) from T3 Code" })
            print("tools e2e: listed as no-sign-in, removing")
            remove.action?()
            let confirm = try #require(dialogs.last?.footerButtons.compactMap { $0 as? ButtonView }.first { $0.title == "Remove" })
            confirm.action?()
            try await Self.until(seconds: 30) {
                c.scope.representative?.settings?.raw["mcpServers"]?[name] == nil && !page.rows.contains { $0.server.name == name }
            }
        } catch {
            Issue.record(error)
        }
        // Whatever happened above, the sandbox keeps no entry.
        _ = try? await supervisor.request("server.updateSettings", payload: .object(["patch": .object(["mcpServers": .object([name: .null])])]))
        let after = try await supervisor.request("server.getConfig")
        #expect(after["settings"]?["mcpServers"]?[name] == nil)
    }

    static func until(seconds: Int = 15, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<(seconds * 20) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out")
    }
}

/// An MCP server that answers without OAuth: 404 for the `.well-known` discovery paths, 200 `{}` for anything else.
/// It records each request line as "METHOD /path".
final class FakeMcpServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var lines: [String] = []
    let port: UInt16

    var requests: [String] { lock.withLock { lines } }

    private init(listener: NWListener, port: UInt16) { self.listener = listener; self.port = port }

    static func start() async throws -> FakeMcpServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "fake-mcp")
        let port: UInt16 = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; done.resume(returning: listener.port?.rawValue ?? 0)
                case let .failed(error): listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: queue)
        }
        let server = FakeMcpServer(listener: listener, port: port)
        listener.newConnectionHandler = { [weak server] connection in server?.serve(connection, queue: queue) }
        return server
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection, queue: DispatchQueue) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            let head = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
            let parts = head.split(separator: " ")
            let line = parts.count >= 2 ? "\(parts[0]) \(parts[1])" : String(head)
            self?.lock.withLock { self?.lines.append(line) }
            let found = !line.contains("/.well-known/")
            let body = found ? "{}" : "not found"
            let response = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\nContent-Type: \(found ? "application/json" : "text/plain")\r\n"
                + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(parts.first == "HEAD" ? "" : body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
