import Foundation
import T3Protocol

/// One binding on the Keybindings page (KeybindingsSettings.logic.ts `KeybindingRow`).
public struct KeybindingRow: Equatable, Sendable {
    public enum Source: String, Sendable { case `default` = "Default", custom = "Custom", project = "Project" }
    public let id: String
    public let command: String
    /// The config-file form, such as `mod+shift+k`.
    public let key: String
    public let when: String
    public let source: Source
    public let defaultKey: String?
    public let defaultWhen: String
    /// Nil for a command with no shortcut at all, listed so search finds it (6347 #56164).
    public let binding: ResolvedKeybindingRule?
    public var conflicts: [String]
    /// A default shortcut turned off with `when: "false"` (4928 KeybindingsSettings.logic.ts:275-278, #28687),
    /// or a command with no shortcut.
    public var isUnassigned: Bool { binding == nil || (when == "false" && defaultKey != nil && key == defaultKey) }
}

public struct KeybindingGroup: Equatable, Sendable {
    public let id: String
    public let title: String
    public let rows: [KeybindingRow]
}

/// `server.upsertKeybinding` and `server.removeKeybinding` inputs (contracts server.ts:740-758).
public struct KeybindingTarget: Equatable, Sendable {
    public var command: String
    public var key: String
    public var when: String?
    public init(command: String, key: String, when: String? = nil) { self.command = command; self.key = key; self.when = when }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["command": .string(command), "key": .string(key)]
        if let when { o["when"] = .string(when) }
        return .object(o)
    }
}

/// T3's Keybindings page logic (apps/web/src/components/settings/KeybindingsSettings.logic.ts).
public enum KeybindingsLogic {
    /// `STATIC_KEYBINDING_COMMANDS` (contracts keybindings.ts:59-116), in contract order.
    public static let staticCommands: [String] = [
        "workspace.focusNext", "workspace.focusPrevious", "sidebar.toggle", "navigation.back", "navigation.forward", "terminal.toggle", "terminal.split", "terminal.splitVertical",
        "terminal.new", "terminal.close", "rightPanel.toggle", "rightPanel.new", "threadPanel.toggle", "rightPanel.toggleMaximized",
        "rightPanel.close", "view.reopenClosed", "pullRequest.copyNumber", "diff.toggle", "preview.toggle", "preview.refresh",
        "preview.focusUrl", "preview.zoomIn", "preview.zoomOut", "preview.resetZoom", "preview.find", "commandPalette.toggle", "filePicker.toggle",
        "projectSearch.toggle", "usage.open", "theme.select", "appearance.cycle", "themeEditor.toggle", "composer.stash",
        "composer.sendAlternate", "composer.sendBackground", "composer.sendAndNewThread", "composer.sendAndNextThread", "composer.dictation", "composer.host", "composer.cycleHost",
        "composer.effort", "composer.increaseEffort", "composer.decreaseEffort", "composer.mode", "composer.workspace",
        "composer.previousWorktree", "composer.branch", "chat.new",
        "chat.newLocal", "chat.newWithoutProject", "chat.find", "editor.openFavorite", "usage.cost", "usage.tokens", "usage.limits",
        "usage.period.day", "usage.period.week", "usage.period.month", "usage.period.quarter",
        "modelPicker.toggle", "modelPicker.previousProvider", "modelPicker.nextProvider",
    ] + Keymap.modelPickerJumpCommands + [
        "thread.stop", "thread.steerQueuedMessage", "thread.editQueuedMessage", "thread.previous", "thread.next",
        "thread.previousTurn", "thread.nextTurn", // 6347 #57270
        "thread.recent.next", "thread.recent.previous",
        "thread.copyReference", "thread.settle", "thread.pin", "thread.popout", "thread.regenerateTitle", "thread.undo",  // 6316 keybindings.ts:38-51
    ] + Keymap.threadJumpCommands

    /// `keybindingSearchAnchorId`.
    public static func anchorId(_ command: String) -> String { "keybinding-\(command)" }

    /// Usage page commands sort as one block in page order (`METRIC_OPTIONS`, `WINDOW_OPTIONS`).
    static let usageOrder: [String: Int] = Dictionary(uniqueKeysWithValues: [
        "usage.open", "usage.cost", "usage.tokens", "usage.limits", "usage.period.day", "usage.period.week", "usage.period.month", "usage.period.quarter",
    ].enumerated().map { ($1, $0) })
    static let usageMetrics: [String: String] = ["usage.cost": "Cost", "usage.tokens": "Tokens", "usage.limits": "Limits"]
    static let usagePeriods: [String: String] = ["usage.period.day": "Past 24h", "usage.period.week": "7 days",
                                                 "usage.period.month": "30 days", "usage.period.quarter": "90 days"]

    /// `localeCompare` for ASCII command names and labels.
    static func compareStrings(_ l: String, _ r: String) -> Int {
        switch l.localizedCompare(r) { case .orderedAscending: -1; case .orderedDescending: 1; case .orderedSame: 0 }
    }

    /// `compareCommands`.
    static func compareCommands(_ l: String, _ r: String, key: (String) -> String) -> Int {
        let lr = usageOrder[l], rr = usageOrder[r]
        if let lr, let rr { return lr - rr }
        return compareStrings(key(lr == nil ? l : "usage.cost"), key(rr == nil ? r : "usage.cost"))
    }

    /// `commandLabel`.
    public static func commandLabel(_ command: String) -> String {
        switch command {
        case "composer.sendAlternate": return "Composer: Opposite Queue or Steer Action"
        case "composer.sendBackground": return "Composer: Start in Background"
        case "composer.sendAndNewThread": return "Composer: Send and Start New Thread"
        // KeybindingsSettings.logic.ts:553-622 at 6316.
        case "composer.sendAndNextThread": return "Composer: Send and Go to Next Thread"
        case "composer.dictation": return "Composer: Start or Finish Dictation"
        case "workspace.focusNext": return "Focus Next Workspace Area"
        case "workspace.focusPrevious": return "Focus Previous Workspace Area"
        case "thread.steerQueuedMessage": return "Queue: Send First Queued Message"
        case "thread.editQueuedMessage": return "Queue: Edit Last Queued Message"
        case "thread.copyReference": return "Copy Link: Right Panel or Thread"
        case "thread.recent.next": return "Recent Threads: Next"
        case "thread.recent.previous": return "Recent Threads: Previous"
        case "chat.citeSelection": return "Chat: Cite Selection"
        case "thread.previousTurn": return "Thread: Previous Turn"
        case "thread.nextTurn": return "Thread: Next Turn"
        case "preview.focusUrl": return "Preview: Focus URL"
        case "preview.find": return "Preview: Find on Page"
        case "view.reopenClosed": return "Reopen Closed Tab"
        // KeybindingsSettings.logic.ts at 5258 (#30459): the shortcut also closes Usage.
        case "usage.open": return "Usage: Toggle"
        default: break
        }
        if let metric = usageMetrics[command] { return "Usage: \(metric)" }
        if let period = usagePeriods[command] { return "Usage: Period: \(period)" }
        if command.hasPrefix("script."), command.hasSuffix(".run") {
            return "Run Script: " + titleCase(String(command.dropFirst("script.".count).dropLast(".run".count)))
        }
        return command.split(separator: ".", omittingEmptySubsequences: false).map { titleCase(String($0)) }.joined(separator: ": ")
    }

    /// The label Redesign shows: `threadPanel.toggle` opens the header's actions menu there (GitController's handler),
    /// not the details card T3's label names.
    public static func commandLabel(_ command: String, redesign: Bool) -> String {
        redesign && command == "threadPanel.toggle" ? "Thread: Actions Menu" : commandLabel(command)
    }

    /// Redesign's key caps: Mac glyphs for named keys where T3 prints the token (`arrowup`).
    static let keyGlyphs: [String: String] = [
        "arrowup": "↑", "arrowdown": "↓", "arrowleft": "←", "arrowright": "→", "enter": "↩", "tab": "⇥", "esc": "⎋",
        "backspace": "⌫", "delete": "⌦", "pageup": "⇞", "pagedown": "⇟", "home": "↖", "end": "↘", "space": "Space",
    ]

    /// Plain words for the default rules' conditions, positive and negated. Redesign shows these on the When line.
    static let whenPhrases: [String: (String, String)] = [
        "terminalFocus": ("in the terminal", "outside the terminal"),
        "terminalOpen": ("terminal open", "terminal closed"),
        "previewFocus": ("in the browser", "outside the browser"),
        "previewOpen": ("browser open", "browser closed"),
        "editableFocus": ("in a text field", "outside text fields"),
        "composerFocus": ("in the composer", "outside the composer"),
        "composerEmpty": ("composer empty", "composer has text"),
        "draftThreadRoute": ("on a new thread", "on an existing thread"),
        "turnRunning": ("while the agent works", "while the agent is idle"),
        "rightPanelOpen": ("right panel open", "right panel closed"),
        "usagePageOpen": ("on the Usage page", "off the Usage page"),
        "modelPickerOpen": ("model picker open", "model picker closed"),
        "isDesktop": ("in the app", "on the web"),
        "isWeb": ("on the web", "in the app"),
    ]

    /// A When expression in plain words ("Outside the terminal and the browser"), or nil when it has a group or a
    /// condition without a phrase, which then shows as typed. An empty expression is "Always".
    public static func whenSummary(_ expression: String) -> String? {
        guard case .ok(let node) = parseWhen(expression) else { return nil }
        guard let node else { return "Always" }
        func terms(_ n: KeybindingWhenNode) -> [String]? {
            switch n {
            case .identifier("true"): return []
            case .identifier(let name): return whenPhrases[name].map { [$0.0] }
            case .not(.identifier(let name)): return whenPhrases[name].map { [$0.1] }
            case .and(let l, let r): guard let a = terms(l), let b = terms(r) else { return nil }; return a + b
            default: return nil
            }
        }
        if case .identifier("false") = node { return "Never" }
        guard var parts = terms(node) else { return nil }
        if parts.isEmpty { return "Always" }
        // "outside the terminal and outside the browser" reads as "outside the terminal and the browser".
        for i in parts.indices.dropFirst() where parts[i].hasPrefix("outside ") && parts[i - 1].hasPrefix("outside ") {
            parts[i] = String(parts[i].dropFirst("outside ".count))
        }
        let text = parts.count > 2 ? parts.dropLast().joined(separator: ", ") + " and " + parts.last! : parts.joined(separator: " and ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// `titleCaseCommandSegment`.
    static func titleCase(_ segment: String) -> String {
        let spaced = segment.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        return spaced.split(whereSeparator: { $0 == "-" || $0 == "_" || $0.isWhitespace })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// `shortcutToKeybindingInput`.
    public static func input(_ s: KeybindingShortcut) -> String {
        var parts: [String] = []
        if s.modKey { parts.append("mod") }
        if s.metaKey { parts.append("meta") }
        if s.ctrlKey { parts.append("ctrl") }
        if s.altKey { parts.append("alt") }
        if s.shiftKey { parts.append("shift") }
        parts.append(s.key == " " ? "space" : s.key == "escape" ? "esc" : s.key)
        return parts.joined(separator: "+")
    }

    /// `whenAstToExpression`.
    public static func expression(_ node: KeybindingWhenNode?) -> String {
        guard let node else { return "" }
        func wrap(_ n: KeybindingWhenNode) -> String {
            switch n { case .identifier, .not: expression(n); default: "(\(expression(n)))" }
        }
        switch node {
        case .identifier(let name): return name
        case .not(let n): return "!" + wrap(n)
        case .and(let l, let r): return "\(wrap(l)) && \(wrap(r))"
        case .or(let l, let r): return "\(wrap(l)) || \(wrap(r))"
        }
    }

    public enum WhenDraft: Equatable { case ok(KeybindingWhenNode?), invalid(String) }

    /// `parseWhenExpressionDraft`.
    public static func parseWhen(_ text: String) -> WhenDraft {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .ok(nil) }
        guard let ast = KeybindingWhenNode.parse(trimmed) else { return .invalid("Use variables with !, &&, ||, and parentheses.") }
        return .ok(ast)
    }

    static let defaultRows = Keymap.defaultRules.map { (rule: $0, key: input($0.shortcut), when: expression($0.whenAst)) }

    static func source(_ b: ResolvedKeybindingRule) -> KeybindingRow.Source {
        if b.command.hasPrefix("script.") { return .project }
        let key = input(b.shortcut), when = expression(b.whenAst)
        return defaultRows.contains { $0.rule.command == b.command && $0.key == key && $0.when == when } ? .default : .custom
    }

    /// `defaultBindingForBinding`: same keys and when, else same when, else any default of the command.
    static func defaultBinding(_ b: ResolvedKeybindingRule, in keybindings: [ResolvedKeybindingRule] = []) -> (rule: ResolvedKeybindingRule, key: String, when: String)? {
        let key = input(b.shortcut), when = expression(b.whenAst)
        // An edited row does not record which default it replaced; a default the command still has, or that is
        // unassigned, cannot be it (`defaultBindingForBinding`, KeybindingsSettings.logic.ts:174-212, T3 5258, #41630).
        func isBound(_ d: (rule: ResolvedKeybindingRule, key: String, when: String)) -> Bool {
            keybindings.contains { $0.command == d.rule.command && input($0.shortcut) == d.key && [d.when, "false"].contains(expression($0.whenAst)) }
        }
        func findDefault(_ matches: ((rule: ResolvedKeybindingRule, key: String, when: String)) -> Bool) -> (rule: ResolvedKeybindingRule, key: String, when: String)? {
            defaultRows.first { matches($0) && !isBound($0) } ?? defaultRows.first(where: matches)
        }
        return defaultRows.first { $0.rule.command == b.command && $0.key == key && $0.when == when }
            // An unassigned default keeps its keys under `when: "false"` (logic.ts:167-173).
            ?? (when == "false" ? defaultRows.first { $0.rule.command == b.command && $0.key == key } : nil)
            ?? findDefault { $0.rule.command == b.command && $0.when == when }
            ?? findDefault { $0.rule.command == b.command }
    }

    static func conflictsWithWhen(_ l: String, _ r: String) -> Bool {
        if l == "false" || r == "false" { return false }  // an unassigned shortcut never fires (logic.ts:187)
        // An empty condition and "true" are both always active (#43316).
        return l.isEmpty || r.isEmpty || l == "true" || r == "true" || l == r
    }

    /// `keybindingConflictLabels`: commands on the same keys whose conditions can both hold.
    public static func conflictLabels(_ rows: [KeybindingRow], rowId: String, key: String, when: String) -> [String] {
        guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let labels = rows.filter { $0.id != rowId && $0.binding != nil && $0.key == key && conflictsWithWhen($0.when, when) }.map { commandLabel($0.command) }
        return Array(Set(labels)).sorted()
    }

    /// `buildKeybindingRows`: one row per rule, conflicts marked, sorted by command then keys, filtered by `query`.
    public static func rows(_ keybindings: [ResolvedKeybindingRule], query: String = "") -> [KeybindingRow] {
        var rows = keybindings.enumerated().map { index, b -> KeybindingRow in
            let key = input(b.shortcut), when = expression(b.whenAst)
            let d = defaultBinding(b, in: keybindings)
            return KeybindingRow(id: "\(b.command)\u{0}\(key)\u{0}\(when)\u{0}\(index)", command: b.command, key: key, when: when,
                                 source: source(b), defaultKey: d?.key, defaultWhen: d?.when ?? "", binding: b, conflicts: [])
        }
        // Commands with no shortcut get a row, so search finds them and they can be assigned in place.
        let bound = Set(keybindings.map(\.command))
        for command in staticCommands where !bound.contains(command) {
            rows.append(KeybindingRow(id: "\(command)\u{0}\u{0}\u{0}unbound", command: command, key: "", when: "", source: .default,
                                      defaultKey: nil, defaultWhen: "", binding: nil, conflicts: []))
        }
        let snapshot = rows
        for i in rows.indices { rows[i].conflicts = conflictLabels(snapshot, rowId: rows[i].id, key: rows[i].key, when: rows[i].when) }
        rows.sort { l, r in
            let c = compareCommands(l.command, r.command) { $0 }
            return c != 0 ? c < 0 : compareStrings(l.key, r.key) < 0
        }
        return filter(rows, query: query)
    }

    /// Searching does not rebuild rows or scan their shortcut conflicts.
    /// `filterKeybindingRows` (6347 KeybindingsSettings.logic.ts:420-491): accents folded, the shown label
    /// (`⌘⇧K`) and modifier words in any order (`shift cmd k`, `⌘+k`) find a shortcut (#56382, #51665, #44066).
    public static func filter(_ rows: [KeybindingRow], query: String) -> [KeybindingRow] {
        let q = SettingsScopeAxis.fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return rows }
        if q == "+" { return rows.filter { $0.binding?.shortcut.key == "+" } }
        var tokens = q.replacing(/[⌘⌃⌥⇧]/) { " \($0.output) " }.split(whereSeparator: { $0 == "+" || $0.isWhitespace })
            .map { shortcutSearchToken(String($0)) }
        // A leading +, a doubled separator (cmd++) or a trailing + in ⌘+ names the key itself.
        if q.contains(/^\+|\+\s*\+|[⌘⌃⌥⇧]\s*\+$/) { tokens.append("+") }
        let matches = { (text: String) in SettingsScopeAxis.fold(text).contains(q) }
        return rows.filter { row in
            if matches(row.command) || matches(commandLabel(row.command)) || matches(row.key) { return true }
            if let s = row.binding?.shortcut, matches(s.label) || shortcutMatches(s, tokens: tokens) { return true }
            return matches(row.when) || matches(row.source.rawValue)
        }
    }

    static let shortcutSearchAliases = ["cmd": "meta", "command": "meta", "⌘": "meta", "control": "ctrl", "⌃": "ctrl",
                                        "option": "alt", "⌥": "alt", "⇧": "shift", "escape": "esc"]

    static func shortcutSearchToken(_ part: String) -> String {
        let token = SettingsScopeAxis.fold(part)
        return shortcutSearchAliases[token] ?? token
    }

    /// `shortcutMatchesQuery`: every query token names a part of the config form or the shown label.
    static func shortcutMatches(_ s: KeybindingShortcut, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        var parts: [String] = []
        if s.modKey { parts.append("mod") }
        if s.metaKey { parts.append("meta") }
        if s.ctrlKey { parts.append("ctrl") }
        if s.altKey { parts.append("alt") }
        if s.shiftKey { parts.append("shift") }
        parts.append(s.key == " " ? "space" : s.key == "escape" ? "esc" : s.key)
        if s.ctrlKey { parts.append("⌃") }
        if s.altKey { parts.append("⌥") }
        if s.shiftKey { parts.append("⇧") }
        if s.meta { parts.append("⌘") }
        parts.append(KeybindingShortcut.keyLabel(s.key))
        let folded = Set(parts.map(shortcutSearchToken))
        return tokens.allSatisfy(folded.contains)
    }

    /// `KEYBINDING_GROUPS`: a command joins the first group listing its prefix.
    static let groups: [(id: String, title: String, prefixes: [String])] = [
        // 6316 KeybindingsSettings.logic.ts:270-282 leads with `navigation`, so Back and Forward leave Other.
        ("navigation", "Navigation", ["navigation", "sidebar", "rightPanel", "commandPalette", "filePicker", "projectSearch", "editor"]),
        ("threads", "Threads", ["thread", "chat", "pullRequest"]),
        ("composer", "Composer", ["composer", "modelPicker"]),
        ("terminal", "Terminal", ["terminal"]),
        ("preview", "Preview & diff", ["preview", "diff"]),
        ("appearance", "Appearance", ["theme", "appearance", "themeEditor"]),
        ("scripts", "Project scripts", ["script"]),
    ]

    /// `groupKeybindingRows`: page sections in order, empty ones dropped, the rest under Other.
    public static func group(_ rows: [KeybindingRow]) -> [KeybindingGroup] {
        var buckets: [String: [KeybindingRow]] = [:]
        for row in rows {
            let prefix = String(row.command.split(separator: ".").first ?? "")
            let id = groups.first { $0.prefixes.contains(prefix) }?.id ?? "other"
            buckets[id, default: []].append(row)
        }
        return (groups.map { ($0.id, $0.title) } + [("other", "Other")]).compactMap { id, title in
            buckets[id].map { KeybindingGroup(id: id, title: title, rows: $0) }
        }
    }

    /// `buildKeybindingCommandOptions`: every static command plus the config's, sorted by label.
    public static func commandOptions(_ keybindings: [ResolvedKeybindingRule]) -> [String] {
        var seen = Set<String>(), commands: [String] = []
        for c in staticCommands + keybindings.map(\.command) where seen.insert(c).inserted { commands.append(c) }
        return commands.sorted { compareCommands($0, $1, key: commandLabel) < 0 }
    }

    /// `previewLabels` (KeybindingsSettings.logic.ts:307-326, T3 5258): each row's shortcut unless a later
    /// binding of the same keys under the same or no condition shadows it. Turned-off rows show none. With the
    /// multiline send mode a send shortcut can be pressed either way, so a row may list two.
    public static func previewLabels(_ rows: [KeybindingRow], sendShortcut: String = "enter") -> [String: [String]] {
        var out: [String: [String]] = [:]
        let modes = sendShortcut == "mod-enter-multiline" ? [false, true] : [sendShortcut == "mod-enter"]
        // Rows are sorted for display; shadowing follows the config order, the index ending each row id.
        let order = { (r: KeybindingRow) in Int(r.id.split(separator: "\u{0}", omittingEmptySubsequences: false).last ?? "") ?? 0 }
        let ordered = rows.sorted(by: { order($0) < order($1) }).reversed()
        for requiresModifier in modes {
            var later = Set<String>()
            for row in ordered where row.when != "false" {
                guard let binding = row.binding else { continue }
                let key = Keymap.shortcut(binding, KeybindingContext(["composerRequiresModifier": requiresModifier])).label
                let condition = "\(key):\(row.when == "true" ? "" : row.when)"
                if !later.contains("\(key):"), !later.contains(condition), out[row.id]?.contains(key) != true {
                    out[row.id, default: []].append(key)
                }
                later.insert(condition)
            }
        }
        return out
    }

    /// The add-keybinding command search (KeybindingsSettings.tsx:1273-1276): the id or the label contains the query.
    public static func commandMatches(_ command: String, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || "\(command) \(commandLabel(command))".lowercased().contains(q)
    }

    static let coreWhenVariables = ["terminalFocus", "terminalOpen", "previewOpen", "composerEmpty", "isWeb", "isDesktop", "true", "false"]

    static func identifiers(_ node: KeybindingWhenNode?, into set: inout [String]) {
        guard let node else { return }
        switch node {
        case .identifier(let name): if !set.contains(name) { set.append(name) }
        case .not(let n): identifiers(n, into: &set)
        case .and(let l, let r), .or(let l, let r): identifiers(l, into: &set); identifiers(r, into: &set)
        }
    }

    /// `KNOWN_WHEN_VARIABLES`: the core names plus every name the defaults use.
    static let knownWhenVariables: [String] = {
        var names = coreWhenVariables
        for rule in Keymap.defaultRules { identifiers(rule.whenAst, into: &names) }
        return names
    }()

    /// `buildWhenVariableOptions`: core names first in their order, then the rest by name.
    public static let whenVariableOptions: [String] = knownWhenVariables.sorted { l, r in
        let li = coreWhenVariables.firstIndex(of: l), ri = coreWhenVariables.firstIndex(of: r)
        if li != nil || ri != nil { return (li ?? .max) < (ri ?? .max) }
        return l < r
    }

    /// `DEFAULT_WHEN_VARIABLE`.
    public static let defaultWhenVariable = knownWhenVariables.first { $0 != "true" && $0 != "false" } ?? "terminalFocus"

    /// `unknownWhenVariables`.
    public static func unknownVariables(_ node: KeybindingWhenNode?) -> [String] {
        var names: [String] = []
        identifiers(node, into: &names)
        return names.filter { !knownWhenVariables.contains($0) }.sorted()
    }

    /// `normalizeShortcutKeyToken`: modifiers alone record nothing.
    static func keyToken(_ key: String) -> String? {
        let k = key.lowercased()
        if ["meta", "control", "ctrl", "shift", "alt", "option"].contains(k) { return nil }
        if k == " " { return "space" }
        if k == "escape" { return "esc" }
        if k.count == 1 { return k }
        if k.range(of: "^f\\d{1,2}$", options: .regularExpression) != nil { return k }
        let named: Set<String> = ["arrowup", "arrowdown", "arrowleft", "arrowright", "enter", "tab", "backspace", "delete", "home", "end", "insert", "pageup", "pagedown"]
        return named.contains(k) ? k : nil
    }

    /// `keybindingFromKeyboardEvent` on macOS with `layoutCharacter` (KeybindingsSettings.logic.ts:393-458):
    /// Command records as `mod`, Control as `ctrl`.
    public static func binding(from stroke: KeyStroke) -> String? {
        guard let token = keyToken(recordedLayoutKey(stroke)) else { return nil }
        var parts: [String] = []
        if stroke.meta { parts.append("mod") }
        if stroke.ctrl { parts.append("ctrl") }
        if stroke.alt { parts.append("alt") }
        if stroke.shift { parts.append("shift") }
        parts.append(token)
        return parts.joined(separator: "+")
    }

    /// `recordedLayoutShortcutKey` (#15972): the layout character (`?`, `ä`), except Option and named keys use the
    /// physical key, and a US shifted glyph at its US position records that key (`{` on `[` stays `[`).
    static func recordedLayoutKey(_ stroke: KeyStroke) -> String {
        let isLetter = stroke.key.count == 1 && stroke.key.first!.isASCII && stroke.key.first!.isLetter
        // `shortcutKeyFromEvent`: a layout letter, else the physical digit or punctuation key, else the layout key.
        let physical = isLetter ? stroke.key : stroke.physicalKey.flatMap { $0.count == 1 && $0.first!.isLetter ? nil : $0 } ?? stroke.key
        let layout = stroke.key.lowercased()
        if stroke.alt || layout.count != 1 { return physical }
        // A non-Latin letter (Cyrillic, Greek) stops matching once the user switches to a Latin layout, so it
        // records the key's letter (6347 KeybindingsSettings.logic.ts:690-692).
        if layout.wholeMatch(of: /\p{L}/) != nil, layout.wholeMatch(of: /\p{Script=Latin}/) == nil {
            return stroke.physicalKey.flatMap { $0.first!.isLetter ? $0 : nil } ?? physical
        }
        let unshifted = stroke.shift ? usShiftedToUnshifted[layout] : nil
        return unshifted == physical ? physical : layout
    }

    /// `US_SHIFTED_TO_UNSHIFTED_KEYS` (packages/shared/src/keybindings.ts:56-78).
    static let usShiftedToUnshifted: [String: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "~": "`", "_": "-",
        "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
    ]

    /// `KeybindingPill` part labels on macOS: the modifiers, then the key (KeybindingsSettings.tsx:105-135,
    /// T3 5258). A literal "+" key shows as a plus keycap, not empty pills (#40808).
    public static func pillParts(_ value: String, glyphs: Bool) -> [String] {
        let parts = pillParts(value)
        guard glyphs, let last = parts.last, let glyph = keyGlyphs[last] else { return parts }
        return parts.dropLast() + [glyph]
    }

    public static func pillParts(_ value: String) -> [String] {
        let plusKey = value == "+" || value.hasSuffix("++")
        let rest = plusKey ? String(value.dropLast(value == "+" ? 1 : 2)) : value
        var parts = rest.isEmpty ? [] : rest.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if plusKey { parts.append("+") }
        guard let key = parts.popLast() else { return [] }
        // `formatShortcutKeyParts` (keybindings.ts:369-385): ⌃ ⌥ ⇧ ⌘ whatever order the config file used.
        let rank = ["ctrl": 0, "alt": 1, "shift": 2, "mod": 3]
        let glyph = ["ctrl": "⌃", "alt": "⌥", "shift": "⇧", "mod": "⌘"]
        let mods = parts.sorted { (rank[$0] ?? 4) < (rank[$1] ?? 4) }.map { glyph[$0] ?? $0 }
        return mods + [key.count == 1 ? key.uppercased() : key]
    }

    /// `KeybindingConflictWarning`'s text.
    public static func conflictDescription(_ labels: [String]) -> String? {
        guard !labels.isEmpty else { return nil }
        if labels.count == 1 { return "Conflicts with \(labels[0])." }
        return "Conflicts with \(labels.prefix(3).joined(separator: ", "))\(labels.count > 3 ? ", and more" : "")."
    }

    /// The upsert that saves a row's draft (`useKeybindingRowEditor.save`).
    public static func saveInput(row: KeybindingRow, key: String, when: String) -> (KeybindingTarget, replace: KeybindingTarget?) {
        let trimmed = when.trimmingCharacters(in: .whitespaces)
        return (KeybindingTarget(command: row.command, key: key.trimmingCharacters(in: .whitespaces), when: trimmed.isEmpty ? nil : trimmed),
                row.binding == nil ? nil : removeInput(row))
    }

    /// `rowKeybindingTarget`.
    public static func removeInput(_ row: KeybindingRow) -> KeybindingTarget {
        KeybindingTarget(command: row.command, key: row.key, when: row.when.trimmingCharacters(in: .whitespaces).isEmpty ? nil : row.when)
    }

    /// `unassignKeybinding` (KeybindingsSettings.tsx, #28687): the default's keys under `when: "false"`.
    public static func unassignInput(_ row: KeybindingRow) -> (KeybindingTarget, replace: KeybindingTarget?)? {
        guard row.source == .default, row.binding != nil else { return nil }
        return (KeybindingTarget(command: row.command, key: row.key, when: "false"), removeInput(row))
    }

    /// `resetKeybinding`: the default keys and when, replacing the row.
    public static func resetInput(_ row: KeybindingRow) -> (KeybindingTarget, replace: KeybindingTarget?)? {
        guard let key = row.defaultKey else { return nil }
        return (KeybindingTarget(command: row.command, key: key, when: row.defaultWhen.isEmpty ? nil : row.defaultWhen), removeInput(row))
    }

    /// The `server.upsertKeybinding` payload.
    public static func upsertPayload(_ target: KeybindingTarget, replace: KeybindingTarget?) -> JSONValue {
        guard case .object(var o) = target.json else { return target.json }
        if let replace { o["replace"] = replace.json }
        return .object(o)
    }
}

/// Keeps conflict detection and sorting outside the search keystroke path.
@MainActor
final class KeybindingsCatalog {
    private var rules: [ResolvedKeybindingRule]?
    private(set) var rows: [KeybindingRow] = []
    private let build: ([ResolvedKeybindingRule]) -> [KeybindingRow]

    init(build: @escaping ([ResolvedKeybindingRule]) -> [KeybindingRow] = { KeybindingsLogic.rows($0) }) {
        self.build = build
    }

    func update(_ next: [ResolvedKeybindingRule]) {
        guard rules != next else { return }
        rules = next
        rows = build(Keymap.merged(withServer: next).rules)
    }
}
