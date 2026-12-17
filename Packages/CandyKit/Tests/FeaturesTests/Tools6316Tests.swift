import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// 6316 Settings > Tools, step 1 (docs/research/nightly-diff-6316-settings-panels.md S1).
@MainActor
struct Tools6316Tests {
    static func server(_ name: String, _ signIn: McpGatewayServer.SignIn, _ unavailable: McpGatewayServer.Unavailable? = nil) -> McpGatewayServer {
        McpGatewayServer(name: name, summary: "https://\(name).example/mcp", unavailable: unavailable, signIn: signIn)
    }

    /// A list that shows every group, a note of each tone, and the gateway-off banner.
    static let sample = McpGatewayServers(enabled: false, servers: [
        server("linear", .signedIn, .labsOff),
        server("notion", .signedOut, .labsOff),
        server("sentry", .signedOut),
        server("tracker", .unreachable),
        McpGatewayServer(name: "filesystem", summary: "npx -y @modelcontextprotocol/server-filesystem ~/sandbox", unavailable: .runsLocally, signIn: .noSignIn),
        server("old", .noSignIn, .turnedOff),
    ])

    /// toolsSettings.logic.ts:64-179.
    @Test func groupsNotesAndOrder() {
        #expect(McpServerList.group(Self.server("a", .signedIn, .turnedOff)) == .signedIn)
        #expect(McpServerList.group(Self.server("a", .signedOut, .labsOff)) == .needsSignIn)
        #expect(McpServerList.group(Self.server("a", .signedOut, .insecureAddress)) == .other)
        #expect(McpServerList.note(Self.server("a", .signedIn))?.kind == nil)
        #expect(McpServerList.note(Self.server("a", .signedIn, .runsLocally))?.kind == .signedInLocal)
        #expect(McpServerList.note(Self.server("a", .noSignIn), usesHeaders: true)?.kind == .headers)
        #expect(McpServerList.note(Self.server("a", .unreachable))?.tone == .error)
        let (groups, headed) = McpServerList.grouped(Self.sample.servers)
        #expect(headed)
        #expect(groups.map(\.group) == [.signedIn, .needsSignIn, .other])
        #expect(groups[1].servers.map(\.name) == ["notion", "sentry"])
        // Unreachable first, then local, then turned off (`serverSortRank`).
        #expect(groups[2].servers.map(\.name) == ["tracker", "filesystem", "old"])
        #expect(!McpServerList.grouped([Self.server("a", .noSignIn)]).showHeadings)
        #expect(McpServerList.offImpact(enabled: false, Self.sample.servers) == .signInAndUse)
        #expect(McpServerList.offImpact(enabled: true, Self.sample.servers) == nil)
        #expect(McpServerList.offImpact(enabled: false, [Self.server("a", .signedOut, .labsOff)]) == .signIn)
    }

    /// `useHasMcpGatewayEnvironment` and the wire decoding of `mcpGateway.servers`.
    @Test func visibilityAndDecoding() {
        #expect(!McpServerList.showsTools([:]))
        #expect(McpServerList.showsTools(["mcpGatewayEnabled": .bool(true)]))
        #expect(McpServerList.showsTools(["mcpServers": .object(["a": .object([:])])]))
        #expect(McpServerList.showsTools(["disabledAgentMcpServers": .array([.string("a")])]))
        let decoded = McpGatewayServers(.object(["enabled": .bool(true), "servers": .array([
            .object(["name": .string("a"), "summary": .string("https://a"), "signIn": .string("signed-out")]),
            .object(["name": .string("b"), "summary": .string("cmd"), "unavailable": .string("runs-locally"), "signIn": .string("no-sign-in")]),
            .object(["summary": .string("nameless")]),
        ])]))
        #expect(decoded.enabled)
        #expect(decoded.servers == [Self.server("a", .signedOut).with(summary: "https://a"),
                                    McpGatewayServer(name: "b", summary: "cmd", unavailable: .runsLocally, signIn: .noSignIn)])
    }

    static func context() -> SettingsPageContext {
        let c = SettingsPageContext()
        c.scope = SettingsScopeState(environments: [SettingsScopeEnvironment(id: "a", label: "host", settings: ServerSettingsValues(.object([:])))],
                                     primaryId: "a")
        return c
    }

    /// The page asks the scope's environment for its servers, lists them by group, and Sign out names the server.
    @Test func pageLoadsAndSignsOut() async throws {
        let c = Self.context()
        var calls: [(String, JSONValue)] = []
        c.request = { _, method, params in
            calls.append((method, params))
            return method == McpGatewayRPC.servers
                ? .object(["enabled": .bool(true), "servers": .array([.object(["name": .string("linear"), "summary": .string("https://linear.example/mcp"),
                                                                              "signIn": .string("signed-in")])])])
                : .object([:])
        }
        let page = ToolsSettingsView(context: c)
        page.didShow()
        for _ in 0..<100 where page.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(calls.first?.0 == McpGatewayRPC.servers)
        #expect(page.headings == ["Signed in"])
        let row = try #require(page.rows.first)
        #expect(row.server.name == "linear")
        let signOut = try #require((row.control as? McpControls)?.views.first as? ButtonView)
        #expect(signOut.title == "Sign out")
        signOut.action?()
        for _ in 0..<100 where !calls.contains(where: { $0.0 == McpGatewayRPC.signOut }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(calls.first { $0.0 == McpGatewayRPC.signOut }?.1["server"]?.stringValue == "linear")
    }

    /// A failed check says so with Try again; an empty list says there are none.
    @Test func errorAndEmptyStates() {
        let page = ToolsSettingsView(context: Self.context())
        page.preview(nil, error: "The environment request failed.")
        // Found in your agents follows, still reading the configs.
        #expect(page.titles == ["Couldn't check your MCP servers", "Reading your agents' configs…"])
        page.preview(McpGatewayServers(enabled: true, servers: []), agents: [])
        #expect(page.titles == ["No MCP servers", "No MCP servers found"])
        page.preview(Self.sample)
        #expect(page.headings == ["Signed in", "Needs sign-in", "Other servers"])
        #expect(page.body.flatMap { Self.find(McpGatewayOffRow.self, in: $0) }.first?.text.text == McpServerList.offText(.signInAndUse))
    }

    // MARK: Step 2: the form, agents' servers, removal and failures

    static let savedHTTP = McpServerConfig(enabled: false, transport: .http(
        url: "https://tracker.example/mcp",
        headers: [McpServerVariable(name: "Authorization", value: "", sensitive: true, valueRedacted: true)],
        oauth: McpServerOAuth(clientId: "t3")))

    /// mcpServerForm.logic.test.ts:14-32: a saved secret comes back as `valueRedacted`, a rename moves it.
    @Test func formKeepsSavedSecrets() throws {
        let draft = McpServerForm.draft(name: "tracker", transport: Self.savedHTTP.transport)
        #expect(McpServerForm.config(draft, previous: Self.savedHTTP) == Self.savedHTTP)
        // Round trip through the wire shape too.
        #expect(McpServerConfig(Self.savedHTTP.json) == Self.savedHTTP)
        var renamed = draft
        renamed.variables[0].name = "X-Api-Key"
        let header = try #require(McpServerForm.config(renamed, previous: Self.savedHTTP).transport.variables.first)
        #expect(header.name == "X-Api-Key" && header.valueRedacted && header.value.isEmpty)
        #expect(header.storedAs?.server == "tracker" && header.storedAs?.variable == "Authorization")
        // The saved secret never reaches the form's value.
        #expect(draft.variables[0].value.isEmpty && draft.variables[0].keepsSavedValue)
    }

    /// mcpServerForm.logic.test.ts:33-41.
    @Test func formKeepsArgumentsUnlessEdited() {
        let args = ["--label", "", "two\nlines"]
        var draft = McpServerForm.draft(name: "notes", transport: .stdio(command: "notes-mcp", args: args, env: []))
        if case let .stdio(_, saved, _) = McpServerForm.config(draft).transport { #expect(saved == args) } else { Issue.record("not stdio") }
        draft.args = "--label\nnew"
        if case let .stdio(_, edited, _) = McpServerForm.config(draft).transport { #expect(edited == ["--label", "new"]) } else { Issue.record("not stdio") }
    }

    /// mcpServerForm.logic.test.ts:42-62: a registered client keeps its saved secret; Automatic drops it.
    @Test func formSavesRegisteredClient() {
        let withClient = McpServerConfig(transport: .http(url: "https://gmailmcp.googleapis.com/mcp/v1", headers: [],
            oauth: McpServerOAuth(clientId: "1234.apps.googleusercontent.com", clientSecret: .init(value: "", valueRedacted: true))))
        var draft = McpServerForm.draft(name: "gmail", transport: withClient.transport)
        #expect(McpServerForm.config(draft, previous: withClient) == withClient)
        draft.oauth.manual = false
        if case let .http(_, _, oauth) = McpServerForm.config(draft).transport { #expect(oauth == nil) } else { Issue.record("not http") }
    }

    /// mcpServerForm.logic.test.ts:63-100 and the dialog's other problems.
    @Test func formProblems() {
        let imported = McpServerForm.draft(name: "tracker", transport: .http(url: "https://tracker.example/mcp",
            headers: [McpServerVariable(name: "Authorization", value: "", sensitive: true)], oauth: nil))
        #expect(McpServerForm.problem(imported, taken: []) == .variableValue(0))
        var d = McpServerForm.draft(name: "tracker", transport: .http(url: "${MCP_URL:-https://tracker.example/mcp}", headers: [], oauth: nil))
        #expect(McpServerForm.problem(d, taken: []) == nil)
        d.url = "https://mcp.${MCP_DOMAIN}:${MCP_PORT}/mcp"
        #expect(McpServerForm.problem(d, taken: []) == nil)
        d.url = "https://mcp.1${MCP_DOMAIN}:8${MCP_PORT}/mcp"
        #expect(McpServerForm.problem(d, taken: []) == nil)
        d.url = "tracker.example/mcp?token=${MCP_TOKEN}"
        #expect(McpServerForm.problem(d, taken: []) == .urlInvalid)
        d.url = "https://tracker.example/mcp"
        d.oauth.manual = true
        #expect(McpServerForm.problem(d, taken: []) == .clientIdMissing)
        d.oauth.clientId = "t3"; d.oauth.issuer = "ftp://issuer.example"
        #expect(McpServerForm.problem(d, taken: []) == .issuerInvalid)
        #expect(McpServerForm.problem(d, taken: ["tracker"]) == .nameTaken)
        d.name = "Tracker"
        #expect(McpServerForm.problem(d, taken: []) == .nameInvalid)
        d.name = "t3-code"
        #expect(McpServerForm.problem(d, taken: []) == .nameInvalid)
        var s = McpServerForm.Draft()
        s.name = "notes"
        #expect(McpServerForm.problem(s, taken: []) == .commandMissing)
        s.command = "npx"; s.addVariable(); s.addVariable()
        s.variables[0].name = "API KEY"
        #expect(McpServerForm.problem(s, taken: []) == .variableName(0))
        s.variables[0].name = "KEY"; s.variables[0].value = "1"; s.variables[1].name = "KEY"; s.variables[1].value = "2"
        #expect(McpServerForm.problem(s, taken: []) == .variableDuplicate(1))
    }

    /// toolsSettings.logic.test.ts: the numbered name an import picks still reads as added; another address doesn't.
    @Test func agentServerAlreadyAdded() {
        let transport = McpServerTransport.http(url: "https://tracker.example/mcp", headers: [], oauth: nil)
        for (name, taken) in [(String(repeating: "a", count: 60), Set([String(repeating: "a", count: 48)])), ("t3-code", Set(["t3-code-2"]))] {
            let server = AgentMcpServer(name: name, transport: transport, sources: [])
            let imported = McpServerNames.suggest(name, taken: taken)
            #expect(!taken.contains(imported) && McpServerNames.isValid(imported))
            #expect(server.isInT3([imported: McpServerConfig(transport: transport)]))
            #expect(!server.isInT3([imported: McpServerConfig(transport: .http(url: "https://other.example/mcp", headers: [], oauth: nil))]))
        }
        #expect(McpServerNames.suggest("My Server!", taken: []) == "my-server")
        #expect(McpServerNames.suggest("123", taken: []) == "server")
        let sources = [AgentMcpServer.Source(agent: "Claude", driver: "claudeAgent", file: "~/.claude.json"),
                       AgentMcpServer.Source(agent: "Codex", driver: "codex", file: "~/.codex/config.toml", project: "/work/app")]
        #expect(AgentMcpServer.sourcesCompact(sources) == "Claude, Codex · app")
        #expect(AgentMcpServer.sourcesDetail(sources) == "Claude (~/.claude.json)\nCodex · /work/app (~/.codex/config.toml)")
    }

    /// `RemoveMcpServer`: an HTTP server signs out first, keeping grants other configs share; a command doesn't.
    @Test func removalSteps() {
        let http = McpRemoval.steps("tracker", source: .settings(Self.savedHTTP.transport), settings: [:], perServer: true)
        #expect(http == [.signOut(.object(["server": .string("tracker"), "removingFrom": .null])),
                         .patch(["mcpServers": .object(["tracker": .null])])])
        let local = McpRemoval.steps("notes", source: .project("p1", label: "/w", .stdio(command: "x", args: [], env: [])), settings: [:], perServer: true)
        #expect(local == [.patch(["removeProjectMcpServer": .object(["projectId": .string("p1"), "name": .string("notes")])])])
        let settings: [String: JSONValue] = ["disabledAgentMcpServers": .array([.string("a")])]
        #expect(McpRemoval.steps("b", source: .agent, settings: settings, perServer: false)
                == [.patch(["disabledAgentMcpServers": .array([.string("a"), .string("b")])])])
        #expect(McpRemoval.steps("b", source: .agent, settings: settings, perServer: true)
                == [.patch(["setAgentMcpServerOff": .object(["name": .string("b"), "off": .bool(true)])])])
        #expect(McpServerNames.offPatch(settings, "a", off: false, perServer: false) == ["disabledAgentMcpServers": .array([])])
    }

    /// `mcpFailuresByEnvironmentAtom` and the sidebar's count: a turned-off agent server and a disabled provider drop out.
    @Test func startupFailures() throws {
        func provider(_ failures: [JSONValue], enabled: Bool = true) throws -> ServerProvider {
            let json = JSONValue.object(["instanceId": .string("claude"), "driver": .string("claudeAgent"), "displayName": .string("Claude"),
                                         "enabled": .bool(enabled), "status": .string("ready"), "mcpStartupFailures": .array(failures)])
            return try JSONDecoder().decode(ServerProvider.self, from: JSONEncoder().encode(json))
        }
        let failures: [JSONValue] = [
            .object(["name": .string("linear"), "canDisable": .bool(true), "definedBy": .string("agent"), "projectId": .null,
                     "signIn": .object(["threadId": .string("t1"), "providerThreadId": .string("p1")])]),
            .object(["name": .string("off"), "canDisable": .bool(true), "definedBy": .string("agent"), "projectId": .null]),
            .object(["name": .string("notes"), "canDisable": .bool(false), "definedBy": .string("settings"), "projectId": .null]),
        ]
        let settings: [String: JSONValue] = ["disabledAgentMcpServers": .array([.string("off")])]
        let entries = McpStartupFailure.entries(providers: [try provider(failures), try provider(failures, enabled: false)], settings: settings)
        #expect(entries.map(\.failure.name) == ["linear", "notes"])
        #expect(entries[0].provider == "Claude" && entries[0].failure.signIn?.threadId == "t1")
        #expect(McpStartupFailure.attentionCount(entries + entries) == 2)
        #expect(McpStartupFailure.attentionText(2) == "2 MCP servers need attention")
        #expect(McpStartupFailure.attentionText(1) == "1 MCP server needs attention")
    }

    static func richContext() -> SettingsPageContext {
        let c = SettingsPageContext()
        let raw: JSONValue = .object([
            "mcpServers": .object(["sentry": Self.savedHTTP.json,
                                   "filesystem": McpServerConfig(transport: .stdio(command: "npx", args: ["-y", "server-filesystem"], env: [])).json]),
            "disabledAgentMcpServers": .array([.string("legacy")]),
            "codexMcpToolApprovals": .array([CodexMcpToolApproval(projectId: "p1", instanceId: "codex", server: "t3-code", tool: "browser_open").json]),
        ])
        c.scope = SettingsScopeState(environments: [SettingsScopeEnvironment(id: "a", label: "host", settings: ServerSettingsValues(raw))], primaryId: "a")
        return c
    }

    static let agentServers = [
        AgentMcpServer(name: "github", transport: .http(url: "https://api.githubcopilot.com/mcp", headers: [], oauth: nil),
                       sources: [AgentMcpServer.Source(agent: "Claude", driver: "claudeAgent", file: "~/.claude.json")]),
        AgentMcpServer(name: "sentry", transport: Self.savedHTTP.transport,
                       sources: [AgentMcpServer.Source(agent: "Codex", driver: "codex", file: "~/.codex/config.toml")]),
        AgentMcpServer(name: "events", transport: nil, unsupported: "sse",
                       sources: [AgentMcpServer.Source(agent: "Claude", driver: "claudeAgent", file: "~/.claude.json")]),
    ]

    /// Every section: servers with Edit and Remove, the agents' servers with Add, Added, Unsupported and Turn on, and
    /// the folded approvals with Revoke once open.
    @Test func pageSections() throws {
        let page = ToolsSettingsView(context: Self.richContext())
        page.preview(McpGatewayServers(enabled: true, servers: [
            McpGatewayServer(name: "sentry", summary: "https://tracker.example/mcp", signIn: .signedOut),
            McpGatewayServer(name: "filesystem", summary: "npx -y server-filesystem", unavailable: .runsLocally, signIn: .noSignIn),
        ]), agents: Self.agentServers)
        let sections = page.body.compactMap { $0 as? SettingsSectionView }.map(\.title)
        #expect(sections == ["MCP servers", "Found in your agents"])
        let add = try #require(page.body.compactMap { $0 as? SettingsSectionView }.first?.headerAction as? ButtonView)
        #expect(add.title == "Add server")
        let row = try #require(page.rows.first { $0.server.name == "sentry" })
        let labels = Self.find(ButtonView.self, in: try #require(row.control)).map { $0.accessibilityLabel() }
        // Switched off here, so 6360 offers Turn on before Edit.
        #expect(labels == ["Sign in to sentry", "Turn sentry back on for agents in T3 Code", "Edit sentry", "Remove sentry from T3 Code"])
        let agentRows = page.body.flatMap { Self.find(McpAgentServerRowView.self, in: $0) }
        #expect(agentRows.map(\.server.name) == ["github", "sentry", "events", "legacy"])
        #expect((agentRows[0].control as? ButtonView)?.title == "Add")
        #expect(agentRows[1].control is McpStatusLabel)
        #expect(agentRows[2].control is McpStatusLabel)
        #expect((agentRows[3].control as? ButtonView)?.title == "Turn on")
        let fold = try #require(page.body.flatMap { Self.find(McpFoldHeader.self, in: $0) }.first)
        #expect(fold.summary.text == "1 always allowed")
        #expect(!page.titles.contains("browser_open"))
        fold.action?()
        #expect(page.titles.contains("browser_open"))
    }

    /// The Add dialog checks the name and address and sends the config; Edit sends a redacted secret back untouched.
    @Test func dialogSavesConfig() async throws {
        let add = McpServerDialog(mode: .add, names: ["sentry"])
        var saved: (String, McpServerConfig)?
        add.save = { name, config, _ in saved = (name, config); return nil }
        add.submit()
        #expect(saved == nil)
        #expect(add.form.draft.name.isEmpty)
        let edit = McpServerDialog(mode: .edit(name: "sentry", config: Self.savedHTTP), names: ["sentry"])
        edit.save = { name, config, _ in saved = (name, config); return nil }
        edit.submit()
        for _ in 0..<100 where saved == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saved?.0 == "sentry")
        #expect(saved?.1 == Self.savedHTTP)
        // Another client removed it while open: Save stays off.
        edit.namesChanged([])
        #expect(edit.removed)
    }

    /// Every new state at once: Needs attention (a sign-in and a failure), the servers with actions, the agents' servers,
    /// and the open tool approvals.
    static func fullPage() -> ToolsSettingsView {
        let c = richContext()
        let failures: JSONValue = .array([
            .object(["name": .string("linear"), "canDisable": .bool(true), "definedBy": .string("agent"), "projectId": .null,
                     "signIn": .object(["threadId": .string("t1"), "providerThreadId": .string("p1")])]),
            .object(["name": .string("sentry"), "canDisable": .bool(false), "definedBy": .string("settings"), "projectId": .null]),
        ])
        let provider: JSONValue = .object(["instanceId": .string("claude"), "driver": .string("claudeAgent"), "displayName": .string("Claude"),
                                           "enabled": .bool(true), "status": .string("ready"), "mcpStartupFailures": failures])
        let config: JSONValue = .object(["providers": .array([provider]), "settings": .object([:]), "keybindings": .array([])])
        c.configs = ["a": try! JSONDecoder().decode(ServerProviderConfig.self, from: JSONEncoder().encode(config))]
        let page = ToolsSettingsView(context: c)
        page.preview(McpGatewayServers(enabled: true, servers: [
            McpGatewayServer(name: "sentry", summary: "https://tracker.example/mcp", signIn: .signedOut),
            McpGatewayServer(name: "filesystem", summary: "npx -y server-filesystem", unavailable: .runsLocally, signIn: .noSignIn),
        ]), agents: agentServers)
        page.body.flatMap { find(McpFoldHeader.self, in: $0) }.first?.action?()
        return page
    }

    /// Add after a Save with nothing filled in: the name's problem shows.
    static func addDialog() -> McpServerDialog {
        let d = McpServerDialog(mode: .add, names: [])
        d.form.attempted = true
        d.form.rebuild()
        return d
    }

    /// Edit of an HTTP server with a saved header secret and a registered client.
    static func editDialog() -> McpServerDialog {
        McpServerDialog(mode: .edit(name: "tracker", config: McpServerConfig(transport: .http(
            url: "https://tracker.example/mcp",
            headers: [McpServerVariable(name: "Authorization", value: "", sensitive: true, valueRedacted: true)],
            oauth: McpServerOAuth(clientId: "t3", clientSecret: .init(value: "", valueRedacted: true))))), names: ["tracker"])
    }

    /// Renders for review into `CANDY_MCP_SHOTS` in the default theme, light and dark. Skipped without it.
    @Test func renderShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["CANDY_MCP_SHOTS"] else { return }
        let views: [(String, NSView, NSSize)] = {
            let tools = Self.fullPage()
            let card = RedesignBaselineTests.settingsCard(.tools, context: tools.context, page: tools)
            let add = Self.addDialog(), edit = Self.editDialog()
            for d in [add, edit] { d.frame = NSRect(x: 0, y: 0, width: 576, height: 2000); d.layoutSubtreeIfNeeded() }
            let nav = SettingsSidebarView()
            nav.selected = .appearance
            nav.showsTools = true
            nav.mcpIssues = [.init(environmentId: "a", label: "Studio Mac", count: 2), .init(environmentId: "b", label: "Build box", count: 1)]
            return [("tools", card, card.frame.size),
                    ("dialog-add", add, NSSize(width: 576, height: add.height(forWidth: 576).rounded(.up))),
                    ("dialog-edit", edit, NSSize(width: 576, height: edit.height(forWidth: 576).rounded(.up))),
                    ("nav", nav, NSSize(width: 260, height: 520))]
        }()
        for (name, view, size) in views {
            for dark in [false, true] {
                let image = RedesignBaselineTests.image(view, size: size, dark: dark)
                try Snapshot.writePNG(image, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).default.\(dark ? "dark" : "light").png"))
            }
        }
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var out: [T] = []
        func walk(_ v: NSView) { if let t = v as? T { out.append(t) }; v.subviews.forEach(walk) }
        walk(view)
        return out
    }
}

extension McpGatewayServer {
    func with(summary: String) -> McpGatewayServer { var s = self; s.summary = summary; return s }
}

@MainActor
extension ToolsSettingsView {
    var rows: [McpServerRowView] { body.flatMap { Tools6316Tests.find(McpServerRowView.self, in: $0) } }
    var headings: [String] { body.flatMap { Tools6316Tests.find(McpServerGroupHeading.self, in: $0) }.map(\.label.text) }
    var titles: [String] { body.flatMap { Tools6316Tests.find(SettingsRowView.self, in: $0) }.map(\.title) }
}
