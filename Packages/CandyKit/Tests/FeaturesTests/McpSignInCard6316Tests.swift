import AppKit
import Testing
@testable import DesignSystem
@testable import Features
import T3Protocol

/// 6316's MCP sign-in card and the Turn off offer (McpSignInCard.tsx, McpSignInAction.tsx:44-112).
@MainActor
@Suite struct McpSignInCard6316Tests {
    static let linear = McpGatewayServer(name: "linear", summary: "https://mcp.linear.app/mcp", signIn: .signedOut)

    @Test func aRequestedNoticeIsACardWithTheGatewaysAddress() {
        let s = McpNoticeState.make(server: "linear", requested: true, listed: Self.linear, settings: nil, canWrite: true)
        #expect(s.card)
        #expect(s.summary == "https://mcp.linear.app/mcp")
        #expect(s.offer == nil)
    }

    @Test func offersFollowWhoDefinesTheServer() {
        let none: [String: JSONValue] = [:]
        #expect(McpNoticeState.make(server: "linear", requested: false, listed: nil, settings: none, canWrite: true).offer == .turnOff)
        // Codex splits override keys on dots, so a dotted name can't be turned off.
        #expect(McpNoticeState.make(server: "my.server", requested: false, listed: nil, settings: none, canWrite: true).offer == nil)
        #expect(McpNoticeState.make(server: "linear", requested: false, listed: nil, settings: none, canWrite: false).offer == nil)
        let t3 = jv(["mcpServers": ["linear": ["transport": ["type": "http", "url": "https://mcp.linear.app/mcp"]]],
                     "dismissedMcpSignIns": [String]()]).objectValue!
        #expect(McpNoticeState.make(server: "linear", requested: false, listed: nil, settings: t3, canWrite: true).offer == .dontAsk)
        var dismissed = t3
        dismissed["dismissedMcpSignIns"] = jv(["linear"])
        #expect(McpNoticeState.make(server: "linear", requested: false, listed: nil, settings: dismissed, canWrite: true).offer == nil)
        let off = jv(["disabledAgentMcpServers": ["linear"]]).objectValue!
        let state = McpNoticeState.make(server: "linear", requested: false, listed: nil, settings: off, canWrite: true)
        #expect(state.turnedOff && state.offer == nil)
    }

    @Test func turnOffPatchesPerServerOrTheWholeList() {
        let settings = jv(["disabledAgentMcpServers": ["github"]]).objectValue!
        #expect(JSONValue.object(McpServerNames.offPatch(settings, "linear", off: true, perServer: true))
                == jv(["setAgentMcpServerOff": ["name": "linear", "off": true]]))
        #expect(McpServerNames.offPatch(settings, "linear", off: true, perServer: false)["disabledAgentMcpServers"]?.arrayValue?
                    .contains(.string("linear")) == true)
    }

    @Test func theLineShowsTurnOffThenTurnedOff() {
        let line = WorkLineView(frame: NSRect(x: 0, y: 0, width: 600, height: 24))
        line.configure(icon: .circleAlert, text: "linear needs you to sign in", style: .plain, time: nil, expanded: false, now: Date())
        line.setSignIn(false, server: "linear") {}
        var chosen: McpNoticeState.Offer?
        line.setMcpOffer(.turnOff, turnedOff: false, server: "linear") { chosen = $0 }
        line.layoutSubtreeIfNeeded()
        let actions = line.subviews.compactMap { $0 as? ThreadStatusLineAction }.filter { !$0.isHidden }
        #expect(actions.map(\.label.text) == ["Sign in", "Turn off"])
        if actions.count == 2 { #expect(actions[1].frame.minX > actions[0].frame.maxX) }
        actions.last?.action?()
        #expect(chosen == .turnOff)
        line.setMcpOffer(nil, turnedOff: true, server: "linear") { _ in }
        line.layoutSubtreeIfNeeded()
        let anyShown = line.subviews.contains { $0 is ThreadStatusLineAction && !$0.isHidden }
        #expect(!anyShown)
        #expect(line.subviews.contains { ($0 as? LabelView)?.text == "Turned off" && !$0.isHidden })
    }

    @Test func theCardCallsSignIn() {
        let card = Self.card()
        var clicked = false
        card.configure(server: "linear", icon: nil, summary: "https://mcp.linear.app/mcp") { clicked = true }
        card.button.action?()
        #expect(clicked)
        #expect(card.height(forWidth: 520) > 36 + 32)
    }

    static func card(width: CGFloat = 520) -> McpSignInCardView {
        let card = McpSignInCardView(frame: .zero)
        card.configure(server: "linear", icon: nil, summary: "https://mcp.linear.app/mcp") {}
        card.frame = NSRect(x: 0, y: 0, width: width, height: card.height(forWidth: width))
        card.layoutSubtreeIfNeeded()
        return card
    }

    /// Pictures of the card and the Turn off line, default theme. Opt in with `CANDY_MCP_SHOTS`.
    @Test func renderShots() throws {
        guard let out = ProcessInfo.processInfo.environment["CANDY_MCP_SHOTS"] else { return }
        let dir = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let appearance = NSApp?.appearance
        defer { NSApp?.appearance = appearance }
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let suffix = "default.\(dark ? "dark" : "light")"
            let card = Self.card()
            try Snapshot.writePNG(RedesignBaselineTests.image(card, size: card.frame.size, dark: dark), to: dir.appendingPathComponent("card.\(suffix).png"))
            let line = Self.offerLine()
            try Snapshot.writePNG(RedesignBaselineTests.image(line, size: line.frame.size, dark: dark), to: dir.appendingPathComponent("turn-off.\(suffix).png"))
        }
    }

    static func offerLine() -> WorkLineView {
        let line = WorkLineView(frame: NSRect(x: 0, y: 0, width: 520, height: 24))
        line.configure(icon: .circleAlert, text: "linear needs you to sign in", style: .plain, time: nil, expanded: false, now: Date())
        line.setSignIn(false, server: "linear") {}
        line.setMcpOffer(.turnOff, turnedOff: false, server: "linear") { _ in }
        line.layoutSubtreeIfNeeded()
        return line
    }
}
