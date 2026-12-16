import Foundation

/// An environment's own MCP servers as settings store them (6316 contracts/agentTools.ts:16-130). A secret comes back
/// empty with `valueRedacted`; sending that back keeps it, so an edit never wipes one.
public struct McpServerVariable: Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    public var sensitive: Bool
    public var valueRedacted: Bool
    /// After a rename: the server and variable the secret was saved under, so the save moves it.
    public var storedAs: (server: String, variable: String)?

    public init(name: String, value: String = "", sensitive: Bool = false, valueRedacted: Bool = false,
                storedAs: (server: String, variable: String)? = nil) {
        self.name = name; self.value = value; self.sensitive = sensitive; self.valueRedacted = valueRedacted; self.storedAs = storedAs
    }

    public init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue else { return nil }
        self.name = name
        value = json["value"]?.stringValue ?? ""
        sensitive = json["sensitive"]?.boolValue ?? false
        valueRedacted = json["valueRedacted"]?.boolValue ?? false
        if let s = json["storedAs"], let server = s["server"]?.stringValue, let variable = s["variable"]?.stringValue {
            storedAs = (server, variable)
        }
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["name": .string(name), "value": .string(value), "sensitive": .bool(sensitive)]
        if valueRedacted { o["valueRedacted"] = .bool(true) }
        if let storedAs { o["storedAs"] = .object(["server": .string(storedAs.server), "variable": .string(storedAs.variable)]) }
        return .object(o)
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.value == b.value && a.sensitive == b.sensitive && a.valueRedacted == b.valueRedacted
            && a.storedAs?.server == b.storedAs?.server && a.storedAs?.variable == b.storedAs?.variable
    }

    public func hash(into h: inout Hasher) { h.combine(name); h.combine(value); h.combine(sensitive) }
}

/// `McpServerOAuth`: a client the user registered with the server's sign-in.
public struct McpServerOAuth: Equatable, Hashable, Sendable {
    public struct Secret: Equatable, Hashable, Sendable {
        public var value: String
        public var sensitive: Bool
        public var valueRedacted: Bool
        public var storedAsServer: String?
        public init(value: String, sensitive: Bool = true, valueRedacted: Bool = false, storedAsServer: String? = nil) {
            self.value = value; self.sensitive = sensitive; self.valueRedacted = valueRedacted; self.storedAsServer = storedAsServer
        }
    }
    public var clientId: String
    public var issuer: String?
    public var tokenEndpoint: String?
    public var clientSecret: Secret?

    public init(clientId: String, issuer: String? = nil, tokenEndpoint: String? = nil, clientSecret: Secret? = nil) {
        self.clientId = clientId; self.issuer = issuer; self.tokenEndpoint = tokenEndpoint; self.clientSecret = clientSecret
    }

    public init?(_ json: JSONValue?) {
        guard let json, let id = json["clientId"]?.stringValue else { return nil }
        clientId = id
        issuer = json["issuer"]?.stringValue
        tokenEndpoint = json["tokenEndpoint"]?.stringValue
        if let s = json["clientSecret"], s.objectValue != nil {
            clientSecret = Secret(value: s["value"]?.stringValue ?? "", sensitive: s["sensitive"]?.boolValue ?? false,
                                  valueRedacted: s["valueRedacted"]?.boolValue ?? false, storedAsServer: s["storedAs"]?["server"]?.stringValue)
        }
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["clientId": .string(clientId)]
        if let issuer { o["issuer"] = .string(issuer) }
        if let tokenEndpoint { o["tokenEndpoint"] = .string(tokenEndpoint) }
        if let s = clientSecret {
            var so: [String: JSONValue] = ["value": .string(s.value), "sensitive": .bool(s.sensitive)]
            if s.valueRedacted { so["valueRedacted"] = .bool(true) }
            if let server = s.storedAsServer { so["storedAs"] = .object(["server": .string(server)]) }
            o["clientSecret"] = .object(so)
        }
        return .object(o)
    }
}

public enum McpServerTransport: Equatable, Hashable, Sendable {
    case stdio(command: String, args: [String], env: [McpServerVariable])
    case http(url: String, headers: [McpServerVariable], oauth: McpServerOAuth?)

    public init?(_ json: JSONValue?) {
        guard let json else { return nil }
        let variables = { (key: String) in (json[key]?.arrayValue ?? []).compactMap(McpServerVariable.init) }
        switch json["type"]?.stringValue {
        case "stdio"?:
            guard let command = json["command"]?.stringValue else { return nil }
            self = .stdio(command: command, args: (json["args"]?.arrayValue ?? []).compactMap(\.stringValue), env: variables("env"))
        case "http"?:
            guard let url = json["url"]?.stringValue else { return nil }
            self = .http(url: url, headers: variables("headers"), oauth: McpServerOAuth(json["oauth"]))
        default: return nil
        }
    }

    public var json: JSONValue {
        switch self {
        case let .stdio(command, args, env):
            .object(["type": .string("stdio"), "command": .string(command), "args": .array(args.map(JSONValue.string)), "env": .array(env.map(\.json))])
        case let .http(url, headers, oauth):
            .object(["type": .string("http"), "url": .string(url), "headers": .array(headers.map(\.json))]
                .merging(oauth.map { ["oauth": $0.json] } ?? [:]) { a, _ in a })
        }
    }

    public var isStdio: Bool { if case .stdio = self { true } else { false } }
    public var url: String? { if case let .http(url, _, _) = self { url } else { nil } }
    public var variables: [McpServerVariable] {
        switch self { case let .stdio(_, _, env): env; case let .http(_, headers, _): headers }
    }

    /// `mcpServerTransportSummary`: its command line or URL, never a secret.
    public var summary: String {
        switch self {
        case let .stdio(command, args, _): ([command] + args).joined(separator: " ")
        case let .http(url, _, _): url
        }
    }
}

public struct McpServerConfig: Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var transport: McpServerTransport
    public init(enabled: Bool = true, transport: McpServerTransport) { self.enabled = enabled; self.transport = transport }

    public init?(_ json: JSONValue?) {
        guard let json, let transport = McpServerTransport(json["transport"]) else { return nil }
        enabled = json["enabled"]?.boolValue ?? true
        self.transport = transport
    }

    public var json: JSONValue { .object(["enabled": .bool(enabled), "transport": transport.json]) }

    /// Settings' `mcpServers`, by name.
    public static func all(_ settings: [String: JSONValue]) -> [String: McpServerConfig] {
        (settings["mcpServers"]?.objectValue ?? [:]).compactMapValues { McpServerConfig($0) }
    }

    /// `projectMcpServerConfigs` (toolsSettings.logic.ts:47-58): a project's own servers; an entry without a transport
    /// only switches the environment's server.
    public static func project(_ settings: [String: JSONValue], projectId: String) -> [String: McpServerConfig] {
        (settings["projectSettingsOverrides"]?[projectId]?["mcpServers"]?.objectValue ?? [:]).compactMapValues { McpServerConfig($0) }
    }
}

/// Names, the agents' own servers, and which of them T3 skips (contracts/agentTools.ts, shared/agentTools.ts).
public enum McpServerNames {
    public static let maxChars = 48
    public static let reserved: Set<String> = ["t3-code", "t3-code-direct"]

    /// `McpServerName`: lowercase letters, digits, `-` and `_`, starting with a letter, at most 48, not reserved.
    public static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= maxChars, !reserved.contains(name), let first = name.unicodeScalars.first,
              ("a"..."z").contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }
    }

    static func base(_ name: String) -> String {
        var out = "", dash = false
        for s in name.lowercased().unicodeScalars {
            if ("a"..."z").contains(s) || ("0"..."9").contains(s) || s == "-" || s == "_" { out.unicodeScalars.append(s); dash = false }
            else if !dash { out += "-"; dash = true }
        }
        while let f = out.unicodeScalars.first, !("a"..."z").contains(f) { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        out = String(out.prefix(maxChars))
        return out.isEmpty ? "server" : out
    }

    static func numbered(_ base: String, _ suffix: Int) -> String {
        "\(base.prefix(maxChars - String(suffix).count - 1))-\(suffix)"
    }

    /// `suggestMcpServerName`: a name T3 accepts for a server an agent named `name`, unused among `taken`.
    public static func suggest(_ name: String, taken: Set<String>) -> String {
        let b = base(name)
        let free = { (c: String) in !taken.contains(c) && !reserved.contains(c) }
        if free(b) { return b }
        var n = 2
        while !free(numbered(b, n)) { n += 1 }
        return numbered(b, n)
    }

    /// `isSuggestedMcpServerName`.
    public static func isSuggested(_ name: String, candidate: String) -> Bool {
        if reserved.contains(candidate) { return false }
        let b = base(name)
        if candidate == b { return true }
        guard let dash = candidate.lastIndex(of: "-"), let n = Int(candidate[candidate.index(after: dash)...]), n >= 2 else { return false }
        return candidate == numbered(b, n)
    }

    /// `isT3McpServer`: T3 gives agents a server of this name, from settings or a project.
    public static func isT3Server(_ settings: [String: JSONValue], _ name: String) -> Bool {
        settings["mcpServers"]?[name] != nil
            || (settings["projectSettingsOverrides"]?.objectValue ?? [:]).values.contains { $0["mcpServers"]?[name]?["transport"] != nil }
    }

    /// `isAgentMcpServerOff`: T3's agent sessions skip the agent's own server `name`.
    public static func isAgentServerOff(_ settings: [String: JSONValue], _ name: String) -> Bool {
        (settings["disabledAgentMcpServers"]?.arrayValue ?? []).contains(.string(name)) && !isT3Server(settings, name)
    }

    /// The patch that turns an agent's own server off or back on: `setAgentMcpServerOff` where the server has the
    /// `agentMcpServerUpdates` capability, else the whole list (`writeAgentMcpServerOff`, client-runtime server.ts:1272-1289).
    public static func offPatch(_ settings: [String: JSONValue], _ name: String, off: Bool, perServer: Bool) -> [String: JSONValue] {
        if perServer { return ["setAgentMcpServerOff": .object(["name": .string(name), "off": .bool(off)])] }
        let others = (settings["disabledAgentMcpServers"]?.arrayValue ?? []).filter { $0 != .string(name) }
        return ["disabledAgentMcpServers": .array(off ? others + [.string(name)] : others)]
    }
}

/// `McpStartupFailure` (contracts/server.ts:272-282): a server that failed to start in a provider.
public struct McpStartupFailure: Equatable, Hashable, Sendable {
    public enum DefinedBy: String, Sendable { case agent, settings, project }
    public var name: String
    public var canDisable: Bool
    public var definedBy: DefinedBy
    public var projectId: String?
    /// An agent's OAuth flow needs the session that reported it.
    public var signIn: (threadId: String, providerThreadId: String)?

    public init(name: String, canDisable: Bool, definedBy: DefinedBy, projectId: String? = nil, signIn: (threadId: String, providerThreadId: String)? = nil) {
        self.name = name; self.canDisable = canDisable; self.definedBy = definedBy; self.projectId = projectId; self.signIn = signIn
    }

    public init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue, let by = json["definedBy"]?.stringValue.flatMap(DefinedBy.init(rawValue:)) else { return nil }
        self.name = name
        canDisable = json["canDisable"]?.boolValue ?? false
        definedBy = by
        projectId = json["projectId"]?.stringValue
        if let s = json["signIn"], let t = s["threadId"]?.stringValue, let p = s["providerThreadId"]?.stringValue { signIn = (t, p) }
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.canDisable == b.canDisable && a.definedBy == b.definedBy && a.projectId == b.projectId
            && a.signIn?.threadId == b.signIn?.threadId && a.signIn?.providerThreadId == b.signIn?.providerThreadId
    }
    public func hash(into h: inout Hasher) { h.combine(name); h.combine(definedBy.rawValue); h.combine(projectId) }

    /// A failure with the provider that reported it.
    public struct Entry: Equatable, Sendable {
        public var failure: McpStartupFailure
        public var instanceId: String
        public var provider: String
    }

    /// `mcpFailuresByEnvironmentAtom` (web state/presentation.ts:33-56): enabled providers' failures, without the agents'
    /// servers T3 already skips.
    public static func entries(providers: [ServerProvider], settings: [String: JSONValue]) -> [Entry] {
        providers.filter(\.enabled).flatMap { p in
            p.mcpStartupFailures.filter { !McpServerNames.isAgentServerOff(settings, $0.name) }
                .map { Entry(failure: $0, instanceId: p.instanceId.rawValue, provider: p.displayName ?? p.driver) }
        }
    }

    /// The sidebar's count: one per server, project and kind (SettingsSidebarNav.tsx:461-467).
    public static func attentionCount(_ entries: [Entry]) -> Int {
        Set(entries.map { "\($0.failure.definedBy.rawValue)\u{0}\($0.failure.projectId ?? "")\u{0}\($0.failure.name)" }).count
    }

    /// `{n} MCP server(s) need(s) attention`.
    public static func attentionText(_ count: Int) -> String {
        count == 1 ? "1 MCP server needs attention" : "\(count) MCP servers need attention"
    }
}

/// `codexMcpToolApprovals`: a tool Codex may call without asking, per project and provider instance.
public struct CodexMcpToolApproval: Equatable, Sendable {
    public var projectId: String, instanceId: String, server: String, tool: String
    public init(projectId: String, instanceId: String, server: String, tool: String) {
        self.projectId = projectId; self.instanceId = instanceId; self.server = server; self.tool = tool
    }
    public init?(_ json: JSONValue) {
        guard let p = json["projectId"]?.stringValue, let i = json["instanceId"]?.stringValue,
              let s = json["server"]?.stringValue, let t = json["tool"]?.stringValue else { return nil }
        self.init(projectId: p, instanceId: i, server: s, tool: t)
    }
    public var json: JSONValue {
        .object(["projectId": .string(projectId), "instanceId": .string(instanceId), "server": .string(server), "tool": .string(tool)])
    }
    public static func all(_ settings: [String: JSONValue]) -> [CodexMcpToolApproval] {
        (settings["codexMcpToolApprovals"]?.arrayValue ?? []).compactMap(CodexMcpToolApproval.init)
    }
}

/// `tools.agentMcpServers`: servers agents load from their own configs (contracts/agentTools.ts:205-245).
public struct AgentMcpServer: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        public var agent: String, driver: String, file: String
        public var project: String?
        public var disabled: Bool
        public init(agent: String, driver: String, file: String, project: String? = nil, disabled: Bool = false) {
            self.agent = agent; self.driver = driver; self.file = file; self.project = project; self.disabled = disabled
        }
    }
    public var name: String
    public var transport: McpServerTransport?
    /// `sse`: a transport T3 can't run.
    public var unsupported: String?
    public var valuesToEnter: [String]
    public var dropped: [String]
    public var sources: [Source]
    public var icon: String?

    public init(name: String, transport: McpServerTransport?, unsupported: String? = nil, valuesToEnter: [String] = [], dropped: [String] = [],
                sources: [Source], icon: String? = nil) {
        self.name = name; self.transport = transport; self.unsupported = unsupported; self.valuesToEnter = valuesToEnter
        self.dropped = dropped; self.sources = sources; self.icon = icon
    }

    public init?(_ json: JSONValue) {
        guard let name = json["name"]?.stringValue else { return nil }
        self.name = name
        transport = McpServerTransport(json["transport"])
        unsupported = json["unsupported"]?.stringValue
        valuesToEnter = (json["valuesToEnter"]?.arrayValue ?? []).compactMap(\.stringValue)
        dropped = (json["dropped"]?.arrayValue ?? []).compactMap(\.stringValue)
        sources = (json["sources"]?.arrayValue ?? []).compactMap { s in
            guard let agent = s["agent"]?.stringValue, let driver = s["driver"]?.stringValue, let file = s["file"]?.stringValue else { return nil }
            return Source(agent: agent, driver: driver, file: file, project: s["project"]?.stringValue, disabled: s["disabled"]?.boolValue ?? false)
        }
        icon = json["icon"]?.stringValue
    }

    public static func list(_ json: JSONValue) -> [AgentMcpServer] { (json["servers"]?.arrayValue ?? []).compactMap(AgentMcpServer.init) }

    // Arguments compare one by one: `["a b"]` and `["a", "b"]` show the same command line.
    static func sameAddress(_ found: McpServerTransport, _ saved: McpServerTransport) -> Bool {
        switch (found, saved) {
        case let (.http(a, _, _), .http(b, _, _)): a == b
        case let (.stdio(c1, a1, _), .stdio(c2, a2, _)): c1 == c2 && a1 == a2
        default: false
        }
    }

    // A written value is re-entered on import, so only `${NAME}` references compare by value.
    static func sameVariables(_ found: McpServerTransport, _ saved: McpServerTransport) -> Bool {
        let ours = saved.variables, theirs = found.variables
        return ours.count == theirs.count
            && theirs.allSatisfy { v in ours.contains { $0.name == v.name && (v.sensitive || $0.value == v.value) } }
    }

    /// `isAgentMcpServerInT3` (toolsSettings.logic.ts:210-227).
    public func isInT3(_ configs: [String: McpServerConfig]) -> Bool {
        guard let transport else { return false }
        return configs.contains { name, config in
            McpServerNames.isSuggested(self.name, candidate: name) && Self.sameAddress(transport, config.transport)
                && Self.sameVariables(transport, config.transport)
        }
    }

    /// `sortAgentMcpServers`: to add first, then added, then unsupported; by name within.
    public static func sorted(_ servers: [AgentMcpServer], _ configs: [String: McpServerConfig]) -> [AgentMcpServer] {
        func rank(_ s: AgentMcpServer) -> Int { s.transport == nil ? 2 : s.isInT3(configs) ? 1 : 0 }
        return servers.enumerated().sorted { l, r in
            let a = rank(l.element), b = rank(r.element)
            if a != b { return a < b }
            let c = l.element.name.localizedCompare(r.element.name)
            return c == .orderedSame ? l.offset < r.offset : c == .orderedAscending
        }.map(\.element)
    }

    /// `formatAgentSourcesCompact`: agents, with a project's folder name, once each.
    public static func sourcesCompact(_ sources: [Source]) -> String {
        var seen: [String] = []
        for s in sources {
            let label = s.project.map { "\(s.agent) · \(($0 as NSString).lastPathComponent)" } ?? s.agent
            if !seen.contains(label) { seen.append(label) }
        }
        return seen.joined(separator: ", ")
    }

    /// `formatAgentSourcesDetail`: one line per source with the full project folder and config file.
    public static func sourcesDetail(_ sources: [Source]) -> String {
        var seen: [String] = []
        for s in sources {
            let line = s.project.map { "\(s.agent) · \($0) (\(s.file))" } ?? "\(s.agent) (\(s.file))"
            if !seen.contains(line) { seen.append(line) }
        }
        return seen.joined(separator: "\n")
    }
}

/// The Add and Edit dialog's form (6316 web/components/settings/mcpServerForm.logic.ts).
public enum McpServerForm {
    public struct Variable: Equatable, Sendable {
        public var id: Int
        public var name: String
        public var value: String
        public var sensitive: Bool
        /// The name the environment saved its secret under; the value never reaches clients.
        public var savedAs: String?
        public init(id: Int, name: String = "", value: String = "", sensitive: Bool = true, savedAs: String? = nil) {
            self.id = id; self.name = name; self.value = value; self.sensitive = sensitive; self.savedAs = savedAs
        }
        /// `keepsSavedValue`: a saved secret the user hasn't replaced.
        public var keepsSavedValue: Bool { savedAs != nil && value.isEmpty }
    }

    public struct OAuth: Equatable, Sendable {
        public var manual = false
        public var clientId = ""
        /// Typed here; empty keeps a saved one.
        public var clientSecret = ""
        public var secretSaved = false
        public var issuer = ""
        public var tokenEndpoint = ""
        public init() {}
    }

    public enum Kind: String, Sendable { case stdio, http }

    public struct Draft: Equatable, Sendable {
        public var name = ""
        public var kind: Kind = .stdio
        public var command = ""
        /// One argument per line, so an argument can hold spaces.
        public var args = ""
        public var savedArgs: [String]?
        public var url = ""
        public var variables: [Variable] = []
        public var oauth = OAuth()
        public var nextId = 0
        public init() {}

        public mutating func addVariable() { variables.append(Variable(id: nextId)); nextId += 1 }
    }

    /// `draftOf`.
    public static func draft(name: String, transport: McpServerTransport?) -> Draft {
        var d = Draft()
        d.name = name
        d.variables = (transport?.variables ?? []).enumerated().map { i, v in
            Variable(id: i, name: v.name, value: v.value, sensitive: v.sensitive, savedAs: v.valueRedacted ? v.name : nil)
        }
        d.nextId = d.variables.count
        switch transport {
        case let .stdio(command, args, _)?:
            d.kind = .stdio; d.command = command; d.args = args.joined(separator: "\n"); d.savedArgs = args
        case let .http(url, _, oauth)?:
            d.kind = .http; d.url = url
            if let oauth {
                d.oauth.manual = true
                d.oauth.clientId = oauth.clientId
                d.oauth.secretSaved = oauth.clientSecret?.valueRedacted == true
                d.oauth.clientSecret = d.oauth.secretSaved ? "" : oauth.clientSecret?.value ?? ""
                d.oauth.issuer = oauth.issuer ?? ""
                d.oauth.tokenEndpoint = oauth.tokenEndpoint ?? ""
            }
        case nil: break
        }
        return d
    }

    public enum Problem: Equatable, Sendable {
        case nameInvalid, nameTaken
        case commandMissing, urlMissing, urlInvalid
        case clientIdMissing, issuerInvalid, tokenEndpointInvalid
        case variableName(Int), variableDuplicate(Int), variableValue(Int)

        /// `ProblemText` (McpServerDialog.tsx:420-455).
        public var message: String {
            switch self {
            case .nameTaken: "T3 Code already has a server with this name."
            case .nameInvalid: "Use lowercase letters, digits, - and _, starting with a letter."
            case .commandMissing: "Enter the command that starts the server."
            case .urlMissing: "Enter the server's URL."
            case .urlInvalid, .issuerInvalid, .tokenEndpointInvalid: "Enter an http:// or https:// URL."
            case .clientIdMissing: "Enter the client ID you registered."
            case .variableName: "Give it a name without spaces."
            case .variableDuplicate: "This name is already used above."
            case .variableValue: "Enter a value, or remove it."
            }
        }
        public var variableId: Int? {
            switch self { case let .variableName(i), let .variableDuplicate(i), let .variableValue(i): i; default: nil }
        }
    }

    /// `isWebUrl`: parses as a URL with an http or https scheme.
    public static func isWebURL(_ s: String) -> Bool {
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty else { return false }
        return true
    }

    // `${NAME}`, `${NAME:-default}` and `${env:NAME}`, which the server expands when a session starts.
    static let reference = try! NSRegularExpression(pattern: #"\$\{(?:env:)?[A-Za-z_][A-Za-z0-9_]*(?::-[^}]*)?\}"#)

    /// `isHttpUrl`: an http(s) URL once expanded. A leading reference can supply the scheme.
    static func isHttpURL(_ url: String) -> Bool {
        let ns = url as NSString
        let matches = reference.matches(in: url, range: NSRange(location: 0, length: ns.length))
        if matches.first?.range.location == 0 { return true }
        var filled = "", last = 0
        for m in matches {
            let before = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            filled += before
            // A port needs digits; any other spot gets a letter, since a numeric last host label parses as a bad IPv4.
            let prefix = ns.substring(to: m.range.location)
            filled += prefix.range(of: #":\d*$"#, options: .regularExpression) != nil ? "0" : "x"
            last = m.range.location + m.range.length
        }
        filled += ns.substring(from: last)
        return isWebURL(filled)
    }

    /// `draftProblem`: the first thing stopping a save. `taken` holds the other servers' names.
    public static func problem(_ d: Draft, taken: Set<String>) -> Problem? {
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !McpServerNames.isValid(name) { return .nameInvalid }
        if taken.contains(name) { return .nameTaken }
        if d.kind == .stdio, d.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .commandMissing }
        if d.kind == .http {
            let url = d.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty { return .urlMissing }
            if !isHttpURL(url) { return .urlInvalid }
            if d.oauth.manual {
                if d.oauth.clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .clientIdMissing }
                let issuer = d.oauth.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !issuer.isEmpty, !isWebURL(issuer) { return .issuerInvalid }
                let token = d.oauth.tokenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty, !isWebURL(token) { return .tokenEndpointInvalid }
            }
        }
        var seen: Set<String> = []
        for v in d.variables {
            let n = v.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if n.isEmpty || n.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "=:"))) != nil {
                return .variableName(v.id)
            }
            let key = d.kind == .http ? n.lowercased() : n
            if !seen.insert(key).inserted { return .variableDuplicate(v.id) }
            if v.value.isEmpty, v.sensitive, !v.keepsSavedValue { return .variableValue(v.id) }
        }
        return nil
    }

    static func variable(server: String, _ v: Variable) -> McpServerVariable {
        let name = v.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let savedAs = v.savedAs, v.value.isEmpty else { return McpServerVariable(name: name, value: v.value, sensitive: v.sensitive) }
        return McpServerVariable(name: name, value: "", sensitive: true, valueRedacted: true,
                                 storedAs: savedAs == name ? nil : (server, savedAs))
    }

    static func oauth(_ o: OAuth) -> McpServerOAuth? {
        let id = o.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.manual, !id.isEmpty else { return nil }
        let secret: McpServerOAuth.Secret? = !o.clientSecret.isEmpty ? .init(value: o.clientSecret)
            : o.secretSaved ? .init(value: "", valueRedacted: true) : nil
        let issuer = o.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = o.tokenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return McpServerOAuth(clientId: id, issuer: issuer.isEmpty ? nil : issuer, tokenEndpoint: token.isEmpty ? nil : token, clientSecret: secret)
    }

    /// `configOf`: the config to save; an edited server keeps its on/off switch.
    public static func config(_ d: Draft, previous: McpServerConfig? = nil) -> McpServerConfig {
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let variables = d.variables.map { variable(server: name, $0) }
        let transport: McpServerTransport
        switch d.kind {
        case .stdio:
            // Lines can't hold an empty argument or a line break, so untouched ones stay as saved.
            let args = d.savedArgs.flatMap { $0.joined(separator: "\n") == d.args ? $0 : nil }
                ?? d.args.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            transport = .stdio(command: d.command.trimmingCharacters(in: .whitespacesAndNewlines), args: args, env: variables)
        case .http:
            transport = .http(url: d.url.trimmingCharacters(in: .whitespacesAndNewlines), headers: variables, oauth: oauth(d.oauth))
        }
        return McpServerConfig(enabled: previous?.enabled ?? true, transport: transport)
    }
}
