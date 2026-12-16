import Foundation
import T3Protocol

// Sidebar thread row layouts, ported as is from T3 6316 packages/shared/src/sidebarRowLayout.ts and
// packages/client-runtime/src/threadRowLayout.ts (#42576, #45791, #44794). Lines hold items left to right;
// stored items read "id" or "id:form".

public enum SidebarRowLine: String, CaseIterable, Sendable {
    case top, middle, bottom, hidden
}

/// Ids are stored in client settings, so never rename one (sidebarRowLayout.ts:5-19).
public enum SidebarRowItemId: String, CaseIterable, Sendable {
    case title, projectIcon, projectName, environment, branch, terminals, pullRequest, issues
    /// Stored as "agents" from before it was named; it is the provider running the thread.
    case agents
    case subagents, time, spacer

    /// threadRowLayout.ts:23-50.
    public var label: String {
        switch self {
        case .title: "Thread title"
        case .projectIcon: "Project icon"
        case .projectName: "Project name"
        case .environment: "Environment"
        case .branch: "Branch and worktree"
        case .terminals: "Running terminals"
        case .pullRequest: "Pull request"
        case .issues: "Linked issues"
        case .agents: "Provider"
        case .subagents: "Running subagents"
        case .time: "Time and status"
        case .spacer: "Spacer"
        }
    }

    /// The forms an item can take, default first; empty for items with one look (sidebarRowLayout.ts:28-32).
    public var forms: [SidebarRowItemForm] {
        switch self {
        case .environment, .branch: [.wide, .compact]
        case .title: [.truncate, .wrap]
        default: []
        }
    }
}

public enum SidebarRowItemForm: String, Sendable { case wide, compact, truncate, wrap }

public struct SidebarRowToken: Hashable, Sendable {
    public let id: SidebarRowItemId
    public var form: SidebarRowItemForm?
    /// Unique within a layout, so several spacers can be told apart while dragging.
    public let key: String

    public init(_ id: SidebarRowItemId, form: SidebarRowItemForm? = nil, key: String? = nil) {
        self.id = id; self.form = form; self.key = key ?? id.rawValue
    }

    var stored: String { form.map { "\(id.rawValue):\($0.rawValue)" } ?? id.rawValue }
}

/// Stored under client setting `sidebarRowLayout`: line name (or "keep") to items.
public typealias StoredSidebarRowLayout = [String: [String]]

public struct SidebarRowLayout: Equatable, Sendable {
    public var top: [SidebarRowToken] = []
    public var middle: [SidebarRowToken] = []
    public var bottom: [SidebarRowToken] = []
    public var hidden: [SidebarRowToken] = []
    /// Lines kept even when empty, so every card has the same height: [] or ["middle", "bottom"].
    public var keepLines: [SidebarRowLine] = []

    public init() {}

    public subscript(line: SidebarRowLine) -> [SidebarRowToken] {
        get { switch line { case .top: top; case .middle: middle; case .bottom: bottom; case .hidden: hidden } }
        set { switch line { case .top: top = newValue; case .middle: middle = newValue; case .bottom: bottom = newValue; case .hidden: hidden = newValue } }
    }

    public var keepsHeight: Bool { !keepLines.isEmpty }

    /// The visible line holding the title.
    public var titleLine: SidebarRowLine {
        [.top, .middle, .bottom].first { self[$0].contains { $0.id == .title } } ?? .middle
    }

    public func token(_ id: SidebarRowItemId) -> SidebarRowToken? {
        SidebarRowLine.allCases.lazy.compactMap { self[$0].first { $0.id == id } }.first
    }

    public func line(of id: SidebarRowItemId) -> SidebarRowLine? {
        SidebarRowLine.allCases.first { self[$0].contains { $0.id == id } }
    }
}

public enum SidebarRowLayouts {
    /// The card as it looked before rows could be arranged, plus running subagents (sidebarRowLayout.ts:49-63).
    public static let defaultStored: StoredSidebarRowLayout = [
        "top": ["projectIcon", "projectName", "spacer", "time"],
        "middle": ["title"],
        "bottom": ["environment:wide", "spacer", "terminals", "subagents", "pullRequest", "issues", "agents"],
        "hidden": ["branch:wide"],
    ]

    /// Mobile's thread list default (threadRowLayout.ts:83-90), kept for the shared tests.
    public static let mobileDefaultStored: StoredSidebarRowLayout = [
        "top": ["projectIcon", "title:wrap", "time"],
        "middle": [],
        "bottom": ["environment:wide", "spacer", "pullRequest", "agents"],
        "hidden": ["projectName", "branch:wide", "terminals", "subagents", "issues"],
        "keep": ["middle", "bottom"],
    ]

    static let maxSpacers = 6

    public static let `default` = resolve([:])

    // MARK: Stored values

    /// The client setting's JSON as a stored layout; anything that isn't a string array drops.
    public static func stored(_ json: JSONValue?) -> StoredSidebarRowLayout {
        guard case .object(let object)? = json else { return [:] }
        var out: StoredSidebarRowLayout = [:]
        for (line, value) in object {
            guard case .array(let items) = value else { continue }
            out[line] = items.compactMap(\.stringValue)
        }
        return out
    }

    public static func json(_ stored: StoredSidebarRowLayout) -> JSONValue {
        .object(stored.mapValues { .array($0.map(JSONValue.string)) })
    }

    static func parseToken(_ stored: String) -> SidebarRowToken? {
        let parts = stored.split(separator: ":", omittingEmptySubsequences: false)
        guard let first = parts.first, let id = SidebarRowItemId(rawValue: String(first)) else { return nil }
        let form = parts.count > 1 ? SidebarRowItemForm(rawValue: String(parts[1])) : nil
        let forms = id.forms
        return SidebarRowToken(id, form: forms.isEmpty ? nil : (form.flatMap { forms.contains($0) ? $0 : nil } ?? forms[0]))
    }

    /// threadRowLayout.ts:92-135: stored empty means the defaults; duplicates drop; a hidden title goes to the
    /// middle; items a saved layout never mentions take their default line.
    public static func resolve(_ stored: StoredSidebarRowLayout, defaults: StoredSidebarRowLayout = defaultStored) -> SidebarRowLayout {
        var placed: Set<SidebarRowItemId> = []
        var spacers = 0
        var layout = SidebarRowLayout()
        func place(_ line: SidebarRowLine, _ token: SidebarRowToken) {
            if token.id == .spacer {
                if line != .hidden { layout[line].append(SidebarRowToken(.spacer, key: "spacer-\(spacers)")); spacers += 1 }
                return
            }
            guard placed.insert(token.id).inserted else { return }
            layout[token.id == .title && line == .hidden ? .middle : line].append(token)
        }
        let hasStored = SidebarRowLine.allCases.contains { !(stored[$0.rawValue] ?? []).isEmpty }
        let keep = hasStored ? stored["keep"] : defaults["keep"]
        // Height is all-or-nothing: an older layout that kept one line keeps both.
        layout.keepLines = (keep ?? []).contains { $0 == "middle" || $0 == "bottom" } ? [.middle, .bottom] : []
        for line in SidebarRowLine.allCases {
            for value in (hasStored ? stored[line.rawValue] : defaults[line.rawValue]) ?? [] {
                if let token = parseToken(value) { place(line, token) }
            }
        }
        for line in SidebarRowLine.allCases {
            for value in defaults[line.rawValue] ?? [] {
                if let token = parseToken(value), token.id != .spacer { place(line, token) }
            }
        }
        return layout
    }

    static func storedLines(_ layout: SidebarRowLayout) -> StoredSidebarRowLayout {
        var out: StoredSidebarRowLayout = [:]
        for line in SidebarRowLine.allCases { out[line.rawValue] = layout[line].map(\.stored) }
        out["keep"] = layout.keepLines.map(\.rawValue)
        return out
    }

    /// Compared resolved, so a default written without its form ("title") equals "title:truncate".
    public static func isDefault(_ layout: SidebarRowLayout, defaults: StoredSidebarRowLayout = defaultStored) -> Bool {
        storedLines(layout) == storedLines(resolve([:], defaults: defaults))
    }

    /// A layout equal to the default saves as `{}`, so later default changes still reach it.
    public static func stored(_ layout: SidebarRowLayout, defaults: StoredSidebarRowLayout = defaultStored) -> StoredSidebarRowLayout {
        isDefault(layout, defaults: defaults) ? [:] : storedLines(layout)
    }

    // MARK: Edits

    public static func find(_ layout: SidebarRowLayout, key: String) -> (line: SidebarRowLine, index: Int, token: SidebarRowToken)? {
        for line in SidebarRowLine.allCases {
            if let index = layout[line].firstIndex(where: { $0.key == key }) { return (line, index, layout[line][index]) }
        }
        return nil
    }

    static func without(_ layout: SidebarRowLayout, key: String) -> SidebarRowLayout {
        var next = layout
        for line in SidebarRowLine.allCases { next[line].removeAll { $0.key == key } }
        return next
    }

    /// Moves a token to `index` of `line`; an index past the end appends. A spacer moved to hidden is
    /// removed, and the title cannot be hidden (threadRowLayout.ts:186-203).
    public static func move(_ layout: SidebarRowLayout, key: String, to line: SidebarRowLine, at index: Int) -> SidebarRowLayout {
        guard let found = find(layout, key: key), !(found.token.id == .title && line == .hidden) else { return layout }
        var next = without(layout, key: key)
        if found.token.id == .spacer && line == .hidden { return next }
        next[line].insert(found.token, at: max(0, min(index, next[line].count)))
        return next
    }

    public static func setForm(_ layout: SidebarRowLayout, key: String, _ form: SidebarRowItemForm) -> SidebarRowLayout {
        var next = layout
        for line in SidebarRowLine.allCases {
            next[line] = next[line].map { token in
                var token = token
                if token.key == key && token.id.forms.contains(form) { token.form = form }
                return token
            }
        }
        return next
    }

    public static func setLineKept(_ layout: SidebarRowLayout, _ line: SidebarRowLine, kept: Bool) -> SidebarRowLayout {
        var next = layout
        next.keepLines.removeAll { $0 == line }
        if kept { next.keepLines.append(line) }
        return next
    }

    /// "Same height" keeps both lines, "Fit each thread" neither.
    public static func setSameHeight(_ layout: SidebarRowLayout, _ on: Bool) -> SidebarRowLayout {
        setLineKept(setLineKept(layout, .middle, kept: on), .bottom, kept: on)
    }

    public static func insertSpacer(_ layout: SidebarRowLayout, line: SidebarRowLine, at index: Int) -> (layout: SidebarRowLayout, key: String) {
        let used = Set(SidebarRowLine.allCases.flatMap { layout[$0].map(\.key) })
        var n = 0
        while used.contains("spacer-\(n)") { n += 1 }
        let key = "spacer-\(n)"
        guard line != .hidden else { return (layout, key) }
        var next = layout
        next[line].insert(SidebarRowToken(.spacer, key: key), at: max(0, min(index, next[line].count)))
        return (next, key)
    }

    /// Hides an item without saving.
    public static func hiding(_ layout: SidebarRowLayout, _ id: SidebarRowItemId) -> SidebarRowLayout {
        move(layout, key: id.rawValue, to: .hidden, at: .max)
    }

    // MARK: Lines per thread

    public struct VisibleLines: Equatable, Sendable {
        public var top: [SidebarRowToken]
        public var middle: [SidebarRowToken]?
        public var bottom: [SidebarRowToken]?
    }

    /// threadRowLayout.ts:262-292: a line with nothing but providers and spacers folds unless it holds the title
    /// or is kept, and its provider joins the title's line. A kept line with no items at all still folds.
    public static func resolveLines(_ layout: SidebarRowLayout, hasContent: (SidebarRowToken) -> Bool) -> VisibleLines {
        let titleLine = layout.titleLine
        func folds(_ line: SidebarRowLine) -> Bool {
            let tokens = layout[line]
            let kept = line != .top && layout.keepLines.contains(line) && !tokens.isEmpty
            return line != .top && line != titleLine && !kept
                && !tokens.contains { $0.id != .agents && $0.id != .spacer && hasContent($0) }
        }
        let folded = [SidebarRowLine.middle, .bottom].filter(folds)
        let foldedAgents = folded.flatMap { layout[$0].filter { $0.id == .agents } }
        func lineTokens(_ line: SidebarRowLine) -> [SidebarRowToken]? {
            folded.contains(line) ? nil : line == titleLine ? layout[line] + foldedAgents : layout[line]
        }
        return VisibleLines(top: lineTokens(.top) ?? [], middle: lineTokens(.middle), bottom: lineTokens(.bottom))
    }

    // MARK: Agent sets

    /// sidebarRowLayout.ts:72-115: why an agent's layout cannot be set, or nil when it can.
    public static func problem(_ layout: StoredSidebarRowLayout) -> String? {
        if layout.isEmpty { return nil }
        var placed: Set<SidebarRowItemId> = []
        var spacers = 0
        for (line, values) in layout.sorted(by: { $0.key < $1.key }) {
            if line == "keep" {
                let both = values.count == 2 && values.contains("middle") && values.contains("bottom")
                if !values.isEmpty && !both { return "`keep` must be [] or [\"middle\", \"bottom\"]." }
                continue
            }
            guard SidebarRowLine(rawValue: line) != nil else {
                return "\"\(line)\" is not a line. Use top, middle, bottom, hidden, keep."
            }
            for value in values {
                let parts = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard let id = SidebarRowItemId(rawValue: parts[0]), parts.count <= 2 else {
                    return "\"\(value)\" is not an item. Use \(SidebarRowItemId.allCases.map(\.rawValue).joined(separator: ", "))."
                }
                if parts.count == 2, !id.forms.map(\.rawValue).contains(parts[1]) {
                    return id.forms.isEmpty ? "\"\(id.rawValue)\" has no forms."
                        : "\"\(id.rawValue)\" takes the forms \(id.forms.map(\.rawValue).joined(separator: ", ")), not \"\(parts[1])\"."
                }
                if id == .spacer {
                    if line == "hidden" { return "A spacer cannot be hidden. Leave it out." }
                    spacers += 1
                    if spacers > maxSpacers { return "Use at most \(maxSpacers) spacers." }
                    continue
                }
                if id == .title && line == "hidden" { return "The title cannot be hidden." }
                guard placed.insert(id).inserted else { return "\"\(id.rawValue)\" appears more than once." }
            }
        }
        let missing = SidebarRowItemId.allCases.filter { $0 != .spacer && !placed.contains($0) }
        return missing.isEmpty ? nil
            : "Place every item. Missing: \(missing.map(\.rawValue).joined(separator: ", ")). Put ones to hide in \"hidden\"."
    }

    /// The newest layout an agent set on any connected server after `localSetAt` (threadRowLayout.ts:299-318).
    /// Each client applies it once, so later edits in Settings win.
    public static func newestAgentLayout(_ servers: [(layout: StoredSidebarRowLayout, setAt: String)], localSetAt: String)
        -> (layout: StoredSidebarRowLayout, setAt: String)? {
        var newest: (layout: StoredSidebarRowLayout, setAt: String)?
        for server in servers where server.setAt > (newest?.setAt ?? localSetAt) { newest = server }
        return newest
    }

    /// When a local edit happened, never older than the last set time (threadRowLayout.ts:325-327).
    public static func editedAt(localSetAt: String, now: String) -> String { localSetAt > now ? localSetAt : now }
}
