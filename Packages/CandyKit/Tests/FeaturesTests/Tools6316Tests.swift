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
        let signOut = try #require(row.control as? ButtonView)
        #expect(signOut.title == "Sign out")
        signOut.action?()
        for _ in 0..<100 where calls.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(calls[1].0 == McpGatewayRPC.signOut)
        #expect(calls[1].1["server"]?.stringValue == "linear")
    }

    /// A failed check says so with Try again; an empty list says there are none.
    @Test func errorAndEmptyStates() {
        let page = ToolsSettingsView(context: Self.context())
        page.preview(nil, error: "The environment request failed.")
        #expect(page.titles == ["Couldn't check your MCP servers"])
        page.preview(McpGatewayServers(enabled: true, servers: []))
        #expect(page.titles == ["No MCP servers"])
        page.preview(Self.sample)
        #expect(page.headings == ["Signed in", "Needs sign-in", "Other servers"])
        #expect(page.body.flatMap { Self.find(McpGatewayOffRow.self, in: $0) }.first?.text.text == McpServerList.offText(.signInAndUse))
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
