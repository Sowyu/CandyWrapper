import AppKit
import DesignSystem
import T3Protocol

/// The naming, pairing and highlighting behind "Add a theme" (ThemeImportDialog.tsx and vscodeThemeImport.ts:245-616
/// at 6360).
enum ThemeImport {
    /// `MAX_THEME_FILE_BYTES`: checked before a file is read.
    static let maxFileBytes = 256 * 1024
    /// `MAX_HIGHLIGHTED_JSON_LENGTH`: past this the editor shows plain text.
    static let maxHighlightedLength = 20_000

    /// `describeOversizedThemeFile`.
    static func oversized(_ bytes: Int) -> String? {
        guard bytes > maxFileBytes else { return nil }
        let size = StorageCleanupReport.formatBytes(Double(bytes)), limit = StorageCleanupReport.formatBytes(Double(maxFileBytes))
        return "That file is \(size). Theme files are only a few KB, so this one was not read (limit \(limit))."
    }

    /// Reads and parses one theme file's text: T3 theme files, or VS Code themes with comments and trailing commas.
    static func parse(_ text: String) throws -> ThemeDefinition {
        try ThemeVSCodeImport.parseImport(Data(text.utf8))
    }

    // MARK: Names

    /// `humanizeThemeName`: `tokyo-night_storm` reads "Tokyo Night Storm"; a name with spaces stays.
    static func humanize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), trimmed.contains(where: { "-_.".contains($0) }) else { return trimmed }
        return trimmed.split(whereSeparator: { "-_.".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// `truncateThemeName`: whole graphemes up to 48 UTF-16 units.
    static func truncate(_ value: String) -> String {
        var end = value.startIndex, units = 0
        for ch in value.indices {
            units += value[ch].utf16.count
            if units > 48 { return String(value[..<end]) }
            end = value.index(after: ch)
        }
        return value
    }

    /// `numberedThemeName`: the label with `suffix`, shortened by whole graphemes until it fits 48 units and its id
    /// still ends in the suffix's own id.
    static func numbered(_ label: String, suffix: String) -> String {
        let suffixId = ThemePalette.themeId(fromName: suffix)
        var base = label.map(String.init)
        while !base.isEmpty {
            let stem = String(base.joined().reversed().drop(while: \.isWhitespace).reversed())
            let name = stem + suffix
            let id = ThemePalette.themeId(fromName: name)
            if name.utf16.count <= 48, id.split(separator: "-").last.map(String.init) == suffixId,
               id != ThemePalette.themeId(fromName: stem) { return name }
            base.removeLast()
        }
        return String(suffix.drop(while: \.isWhitespace))
    }

    /// `renameTheme`: the same colors under a new name and the id it derives. The collection stays behind.
    static func rename(_ theme: ThemeDefinition, _ name: String) throws -> ThemeDefinition {
        var file = ThemePalette.storedObject(theme)
        file["name"] = name
        file["version"] = 1
        file.removeValue(forKey: "id")
        file.removeValue(forKey: "label")
        file.removeValue(forKey: "collection")
        file.removeValue(forKey: "sidebarArtwork")
        return try ThemePalette.parseFile(file)
    }

    /// `resolveThemeLabelCollisions`: themes of one batch that share an id take their file's name, then a number.
    static func resolveCollisions(_ entries: [(theme: ThemeDefinition, sourceName: String?)]) -> [ThemeDefinition] {
        func rename(_ theme: ThemeDefinition, _ name: String) -> ThemeDefinition? { try? Self.rename(theme, truncate(name)) }
        var counts: [String: Int] = [:]
        for entry in entries { counts[entry.theme.id, default: 0] += 1 }
        let relabelled = entries.map { entry -> ThemeDefinition in
            guard counts[entry.theme.id, default: 0] >= 2 else { return entry.theme }
            let stem = entry.sourceName.map { ($0 as NSString).deletingPathExtension }
            let fromFile = stem.map(humanize)
            if let fromFile, fromFile.lowercased() != entry.theme.label.lowercased(), let renamed = rename(entry.theme, fromFile) {
                return renamed
            }
            return entry.theme
        }
        let inputIds = Set(relabelled.map(\.id))
        var seen = Set<String>()
        return relabelled.map { theme in
            if seen.insert(theme.id).inserted { return theme }
            for n in 2..<100 {
                if let candidate = rename(theme, numbered(theme.label, suffix: " \(n)")),
                   !inputIds.contains(candidate.id), !seen.contains(candidate.id) {
                    seen.insert(candidate.id)
                    return candidate
                }
            }
            return theme
        }
    }

    /// `pairVsCodeThemes`: "Nord Light" and "Nord Dark" from one batch become one "Nord" with both appearances.
    static func pair(_ themes: [ThemeDefinition], pairedId: ((ThemeDefinition, ThemeDefinition) -> String)? = nil) -> [ThemeDefinition] {
        func strip(_ label: String) -> String {
            label.replacing(#/(?i)\b(?:light|dark)\b/#, with: " ").replacing(#/\s+/#, with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        struct Group { var light: [ThemeDefinition] = []; var dark: [ThemeDefinition] = []; var order: Int }
        var groups: [String: Group] = [:], keys: [String] = []
        var out: [(theme: ThemeDefinition, order: Int)] = []
        for (order, theme) in themes.enumerated() {
            let key = strip(theme.label)
            guard theme.modes.count == 1, key != theme.label, key.contains(where: { $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                out.append((theme, order)); continue
            }
            if groups[key] == nil { groups[key] = Group(order: order); keys.append(key) }
            if theme.appearance == .light { groups[key]!.light.append(theme) } else { groups[key]!.dark.append(theme) }
        }
        for key in keys {
            let g = groups[key]!
            if g.light.count == 1, g.dark.count == 1, let light = g.light.first, let dark = g.dark.first {
                var file: [String: Any] = ["version": 1, "name": key, "appearance": "light",
                                           "colors": ThemePalette.storedObject(light)["colors"] ?? [:],
                                           "variants": ["dark": ThemePalette.storedObject(dark)["colors"] ?? [:]]]
                if let pairedId { file["id"] = pairedId(light, dark) }
                if let paired = try? ThemePalette.parseFile(file) { out.append((paired, g.order)); continue }
            }
            for theme in g.light + g.dark { out.append((theme, g.order)) }
        }
        return out.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element.theme)
    }

    /// `versionedCopy` for "Keep both": the file's own name when it differs, else "Name (1)", "Name (2)" and on.
    static func versionedCopy(_ theme: ThemeDefinition, preferredName: String?, installed: [ThemeDefinition]) throws -> ThemeDefinition {
        func taken(_ copy: ThemeDefinition) -> Bool {
            let id = ThemePalette.withInstalledThemeId(copy, installed: installed).id
            return installed.contains { $0.id == id }
        }
        if let preferredName {
            let name = String(truncate(preferredName).reversed().drop(while: \.isWhitespace).reversed())
            if !name.isEmpty, name.lowercased() != theme.label.lowercased(),
               !ThemePalette.reservedIds.contains(ThemePalette.themeId(fromName: name)),
               let candidate = try? rename(theme, name), !taken(candidate) { return candidate }
        }
        for copy in 1..<100 {
            let candidate = try rename(theme, numbered(theme.label, suffix: " (\(copy))"))
            if !taken(candidate) { return candidate }
        }
        throw ThemePalette.FileError(message: "Too many copies of \"\(theme.label)\".")
    }

    // MARK: Highlighting

    enum Token: Equatable { case key, string, number, literal }
    private static let tokenPattern = try! NSRegularExpression(
        pattern: #""(?:\\.|[^"\\])*"|//[^\r\n]*|/\*[\s\S]*?(?:\*/|$)|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null"#)
    private static let colonAhead = try! NSRegularExpression(pattern: #"^\s*:"#)

    /// `highlightJson`'s tokens. Comments are matched so a quote inside one can't open a string, and stay unstyled.
    static func tokens(_ json: String) -> [(range: NSRange, token: Token)] {
        let ns = json as NSString
        guard ns.length <= maxHighlightedLength else { return [] }
        return tokenPattern.matches(in: json, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let text = ns.substring(with: m.range)
            if text.hasPrefix("/") { return nil }
            if text.hasPrefix("\"") {
                let after = NSRange(location: NSMaxRange(m.range), length: ns.length - NSMaxRange(m.range))
                return (m.range, colonAhead.firstMatch(in: json, range: after) != nil ? .key : .string)
            }
            return (m.range, ["true", "false", "null"].contains(text) ? .literal : .number)
        }
    }

    /// The token colors: the theme's own roles, else Tailwind's 600 shades as T3 falls back to.
    @MainActor static func color(_ token: Token) -> NSColor {
        switch token {
        case .key: role(.accent, "oklch(54.6% .245 262.881)")
        case .string: role(.messageAction, "oklch(59.6% .145 163.225)")
        case .literal: role(.accentSurfaceForeground, "oklch(54.1% .281 293.009)")
        case .number: role(.secondaryForeground, "oklch(66.6% .179 58.318)")
        }
    }

    @MainActor private static var roleColors: [ThemeColorRole: NSColor] = [:]
    @MainActor private static func role(_ role: ThemeColorRole, _ fallback: String) -> NSColor {
        if let c = roleColors[role] { return c }
        let c = Themed.role(role, fallback: fallback)
        roleColors[role] = c
        return c
    }
}
