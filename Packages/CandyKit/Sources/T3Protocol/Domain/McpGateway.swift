import Foundation

/// The MCP gateway's view of an environment's own MCP servers (6316 contracts/provider.ts:90-165, rpc.ts:570-574).
/// Never carries a secret, token or header.
public enum McpGatewayRPC {
    public static let servers = "mcpGateway.servers"
    public static let signInStart = "mcpGateway.signIn.start"
    public static let signInComplete = "mcpGateway.signIn.complete"
    public static let signOut = "mcpGateway.signOut"

    public static func serverInput(_ server: String) -> JSONValue { .object(["server": .string(server)]) }

    public static func completeInput(_ server: String, callbackUrl: String) -> JSONValue {
        .object(["server": .string(server), "callbackUrl": .string(callbackUrl)])
    }
}

public struct McpGatewayServer: Equatable, Sendable {
    /// `turned-off`, `labs-off` (the gateway's Labs switch is off), `runs-locally` (a command agents start themselves),
    /// `insecure-address` (plain HTTP to another machine), or nil when agents reach it through the gateway.
    public enum Unavailable: String, Sendable { case turnedOff = "turned-off", labsOff = "labs-off", runsLocally = "runs-locally", insecureAddress = "insecure-address" }
    /// T3's own sign-in: `noSignIn` when it answers without OAuth (or runs as a command), `unreachable` when nothing answered.
    public enum SignIn: String, Sendable { case signedIn = "signed-in", signedOut = "signed-out", noSignIn = "no-sign-in", unreachable }

    public var name: String
    /// Its URL or command line.
    public var summary: String
    public var unavailable: Unavailable?
    public var signIn: SignIn

    public init(name: String, summary: String, unavailable: Unavailable? = nil, signIn: SignIn) {
        self.name = name; self.summary = summary; self.unavailable = unavailable; self.signIn = signIn
    }

    /// A reason or sign-in state this client doesn't know reads as no reason and `unreachable`.
    public init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue else { return nil }
        self.name = name
        summary = json["summary"]?.stringValue ?? ""
        unavailable = json["unavailable"]?.stringValue.flatMap(Unavailable.init(rawValue:))
        signIn = json["signIn"]?.stringValue.flatMap(SignIn.init(rawValue:)) ?? .unreachable
    }
}

/// `mcpGateway.servers`: whether the Labs gateway is on, and the servers.
public struct McpGatewayServers: Equatable, Sendable {
    public var enabled: Bool
    public var servers: [McpGatewayServer]

    public init(enabled: Bool, servers: [McpGatewayServer]) { self.enabled = enabled; self.servers = servers }

    public init(_ json: JSONValue) {
        enabled = json["enabled"]?.boolValue ?? false
        servers = (json["servers"]?.arrayValue ?? []).compactMap(McpGatewayServer.init)
    }
}

/// web/components/settings/toolsSettings.logic.ts:13-179.
public enum McpServerList {
    public enum Group: String, CaseIterable, Sendable { case signedIn = "signed-in", needsSignIn = "needs-sign-in", other }

    public enum NoteKind: Sendable {
        case signedInTurnedOff, signedInLocal, signedInInsecure, unreachable, headers, noSignIn, local, insecure, turnedOff
    }
    public enum Tone: Sendable { case ready, muted, warning, error }

    /// The gateway being off is stated once for the section, so rows still group by sign-in (`classifyMcpServerGroup`).
    public static func group(_ s: McpGatewayServer) -> Group {
        if s.signIn == .signedIn { return .signedIn }
        let unavailable = s.unavailable == .labsOff ? nil : s.unavailable
        return s.signIn == .signedOut && unavailable == nil ? .needsSignIn : .other
    }

    /// `mcpServerNote`: a short status where the group heading doesn't say it. `usesHeaders`: an HTTP config with headers.
    public static func note(_ s: McpGatewayServer, usesHeaders: Bool = false) -> (kind: NoteKind, tone: Tone)? {
        if s.signIn == .signedIn {
            switch s.unavailable {
            case .turnedOff?: return (.signedInTurnedOff, .warning)
            case .runsLocally?: return (.signedInLocal, .warning)
            case .insecureAddress?: return (.signedInInsecure, .warning)
            case .labsOff?, nil: return nil
            }
        }
        if group(s) == .needsSignIn { return nil }
        switch s.unavailable {
        case .turnedOff?: return (.turnedOff, .muted)
        case .runsLocally?: return (.local, .ready)
        case .insecureAddress?: return (.insecure, .warning)
        case .labsOff?, nil:
            if s.signIn == .unreachable { return (.unreachable, .error) }
            if s.signIn == .noSignIn { return usesHeaders ? (.headers, .ready) : (.noSignIn, .ready) }
            return nil
        }
    }

    /// `mcpServerNoteCopy` (ToolsSettingsPanel.tsx:1004-1063): the badge and its tooltip.
    public static func copy(_ kind: NoteKind) -> (label: String, detail: String) {
        switch kind {
        case .signedInTurnedOff: ("Turned off", "Turned off in settings. T3 Code still holds its sign-in.")
        case .signedInLocal: ("Local", "Runs on this machine. T3 Code still holds its sign-in.")
        case .signedInInsecure: ("Plain HTTP", "Plain HTTP to another machine; T3 Code won't send it a sign-in. T3 Code still holds its sign-in.")
        case .unreachable: ("Unreachable", "Couldn't reach it to check for a sign-in.")
        case .headers: ("Uses headers", "Uses the headers set here. Every agent gets it.")
        case .noSignIn: ("No sign-in", "Needs no sign-in. Every agent gets it.")
        case .local: ("Local", "Runs on this machine; agents start it themselves.")
        case .insecure: ("Plain HTTP", "Plain HTTP to another machine; T3 Code won't send it a sign-in.")
        case .turnedOff: ("Turned off", "Turned off in settings.")
        }
    }

    static func rank(_ s: McpGatewayServer) -> Int {
        if s.signIn == .signedIn { return s.unavailable == nil || s.unavailable == .labsOff ? 0 : 1 }
        switch s.unavailable {
        case .turnedOff?: return 3
        case .insecureAddress?: return 2
        case .runsLocally?: return 1
        case .labsOff?, nil: return s.signIn == .unreachable ? 0 : 1
        }
    }

    /// `groupMcpServers`: groups in order, each sorted by rank then name; headings show unless all fall in "other".
    public static func grouped(_ servers: [McpGatewayServer]) -> (groups: [(group: Group, servers: [McpGatewayServer])], showHeadings: Bool) {
        let groups = Group.allCases.compactMap { g -> (group: Group, servers: [McpGatewayServer])? in
            let list = servers.filter { group($0) == g }
                .sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.name.localizedCompare($1.name) == .orderedAscending }
            return list.isEmpty ? nil : (g, list)
        }
        return (groups, groups.count > 1 || (groups.count == 1 && groups[0].group != .other))
    }

    public enum OffImpact: Sendable { case signInAndUse, signIn, use }

    /// `gatewayOffImpact`: which OAuth servers the Labs switch being off affects.
    public static func offImpact(enabled: Bool, _ servers: [McpGatewayServer]) -> OffImpact? {
        guard !enabled else { return nil }
        let off = servers.filter { $0.unavailable == .labsOff }
        let signedIn = off.contains { $0.signIn == .signedIn }, signedOut = off.contains { $0.signIn == .signedOut }
        return signedIn && signedOut ? .signInAndUse : signedOut ? .signIn : signedIn ? .use : nil
    }

    /// `McpGatewayOffRow` (ToolsSettingsPanel.tsx:586-615).
    public static func offText(_ impact: OffImpact) -> String {
        switch impact {
        case .signIn: "The MCP gateway is off, so you can't sign in here."
        case .use: "The MCP gateway is off, so agents don't use these sign-ins."
        case .signInAndUse: "The MCP gateway is off. Turn it on in Labs to use sign-ins here."
        }
    }

    public static func heading(_ g: Group) -> String {
        switch g {
        case .signedIn: "Signed in"
        case .needsSignIn: "Needs sign-in"
        case .other: "Other servers"
        }
    }

    /// `useHasMcpGatewayEnvironment` (useAvailableSettingsSearchItems.ts:31-45): Tools shows while an environment has the
    /// gateway on or servers of its own, or turned off an agent's server.
    public static func showsTools(_ settings: [String: JSONValue]) -> Bool {
        settings["mcpGatewayEnabled"]?.boolValue == true
            || !(settings["disabledAgentMcpServers"]?.arrayValue ?? []).isEmpty
            || !(settings["mcpServers"]?.objectValue ?? [:]).isEmpty
    }
}
