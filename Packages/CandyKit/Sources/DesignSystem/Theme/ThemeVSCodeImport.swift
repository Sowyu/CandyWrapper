import Foundation

/// vscodeThemeImport.ts:160-410. Imports only palette data; never installs extension code.
public enum ThemeVSCodeImport {
    /// `parseThemeImport` (vscodeThemeImport.ts, #25375): VS Code themes may carry comments and trailing commas,
    /// theme files stay strict JSON.
    // ponytail: JSON5 accepts a little more than JSONC (unquoted keys, single quotes), a JSONC scanner if that matters
    public static func parseImport(_ data: Data) throws -> ThemeDefinition {
        guard let loose = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) else {
            throw ThemePalette.FileError(message: "That theme file is not valid JSON.")
        }
        if isTheme(loose) { return try parse(loose) }
        return try ThemePalette.parseFile(try JSONSerialization.jsonObject(with: data))
    }

    public static func isTheme(_ value: Any) -> Bool {
        guard let object = value as? [String: Any], object["version"] as? Int != 1 else { return false }
        return (object["colors"] as? [String: Any])?.keys.contains(where: { $0.contains(".") }) == true || object["tokenColors"] is [Any]
    }

    public static func parse(_ value: Any) throws -> ThemeDefinition {
        guard let object = value as? [String: Any] else { throw ThemePalette.FileError(message: "Theme files must contain a JSON object.") }
        let colors = object["colors"] as? [String: String] ?? [:]
        typealias RGB = SIMD3<Double>
        func parsed(_ value: String?) -> (RGB, Double)? {
            guard var value else { return nil }
            if value.range(of: #"^[0-9a-fA-F]{3,8}$"#, options: .regularExpression) != nil { value = "#" + value }
            guard let c = ThemePalette.parse(value) else { return nil }
            return (ThemePalette.rgb(c.color), c.alpha)
        }
        func pick(_ keys: [String]) -> (RGB, Double)? { keys.compactMap { parsed(colors[$0]) }.first }
        guard let source = pick(["editor.background", "editorPane.background"]) else {
            throw ThemePalette.FileError(message: "That VS Code theme has no \"editor.background\" color, so there is nothing to build a palette from.")
        }
        let canvas = source.0, canvasHex = ThemePalette.hex(canvas)
        let type = (object["type"] as? String)?.lowercased()
        let appearance: ThemeAppearance = ["light", "hc-light"].contains(type ?? "") ? .light : ["dark", "hc-black"].contains(type ?? "") ? .dark : ThemePalette.luminance(canvas) < 0.179 ? .dark : .light
        func rgb(_ hex: String) -> RGB { ThemePalette.parseRGB(hex, fallback: .zero) }
        func solid(_ base: RGB, _ keys: [String]) -> String? { pick(keys).map { ThemePalette.hex(ThemePalette.mix(base, $0.0, $0.1)) } }
        func apart(_ a: String, _ b: String) -> Bool { ThemePalette.contrast(rgb(a), rgb(b)) >= 1.1 }
        let raised = solid(canvas, ["editorWidget.background", "dropdown.background"])
        let standard = ThemePalette.standardColors(appearance)
        let accents = ["focusBorder", "button.background", "textLink.foreground", "activityBarBadge.background", "progressBar.background", "badge.background"].compactMap { solid(canvas, [$0]) }
        let accent = (accents + [standard[.accent]!, "#ffffff", "#000000"]).first { apart($0, canvasHex) && (raised == nil || apart($0, raised!)) } ?? standard[.accent]!
        var result = ThemePalette.vividColors(appearance, background: canvasHex, accent: ThemePalette.hex(ThemePalette.mix(canvas, rgb(accent), 0.2)))
        let derived = result
        func readable(_ surface: String, _ fallback: String, _ keys: [String]) -> String {
            let base = rgb(surface)
            if let authored = solid(base, keys), ThemePalette.contrast(rgb(authored), base) >= 4.5 { return authored }
            if ThemePalette.contrast(rgb(fallback), base) >= 4.5 { return fallback }
            return ThemePalette.luminance(base) < 0.179 ? "#ffffff" : "#000000"
        }
        let surface = raised ?? derived[.surfaceRaised]!
        let button = solid(canvas, ["button.background"])
        let action = button.flatMap { apart($0, canvasHex) && apart($0, surface) ? $0 : nil } ?? accent
        let input = (["input.background", "input.border"].compactMap { solid(canvas, [$0]) } + [derived[.input]!, derived[.surfaceRaised]!, standard[.input]!, "#000000", "#ffffff", "#808080"]).first { apart($0, canvasHex) && apart($0, action) } ?? "#808080"
        let sidebar = solid(canvas, ["sideBar.background", "activityBar.background"]) ?? derived[.sidebar]!
        let terminal = solid(canvas, ["terminal.background", "panel.background"]) ?? derived[.terminalBackground]!
        result[.canvas] = canvasHex; result[.surfaceRaised] = surface; result[.input] = input
        result[.sidebar] = sidebar; result[.terminalBackground] = terminal
        result[.accent] = accent; result[.focus] = accent; result[.messageAction] = action
        let mappings: [(ThemeColorRole, [String])] = [
            (.surface, ["editorWidget.background"]), (.surfaceOverlay, ["menu.background", "quickInput.background", "dropdown.background"]),
            (.border, ["panel.border", "editorGroup.border", "contrastBorder"]), (.accentSurface, ["list.activeSelectionBackground", "list.hoverBackground"]),
            (.codeBackground, ["textCodeBlock.background"]), (.searchMatchBackground, ["editor.findMatchHighlightBackground"]), (.searchMatchActiveBackground, ["editor.findMatchBackground"])]
        for (role, keys) in mappings { result[role] = solid(canvas, keys) ?? derived[role] }
        for (role, keys) in [(ThemeColorRole.sidebarBorder, ["sideBar.border"]), (.sidebarRowHover, ["list.hoverBackground"]), (.sidebarRowActive, ["list.inactiveSelectionBackground", "list.hoverBackground"]), (.sidebarRowSelected, ["list.activeSelectionBackground"])] {
            result[role] = solid(rgb(sidebar), keys) ?? derived[role]
        }
        for (role, keys) in [(ThemeColorRole.terminalCursor, ["terminalCursor.foreground", "editorCursor.foreground"]), (.terminalSelection, ["terminal.selectionBackground", "editor.selectionBackground"]), (.terminalScrollbar, ["scrollbarSlider.background"])] {
            result[role] = solid(rgb(terminal), keys) ?? derived[role]
        }
        let texts: [(ThemeColorRole, String, [String])] = [
            (.text, canvasHex, ["editor.foreground", "foreground"]), (.textMuted, canvasHex, ["descriptionForeground", "disabledForeground"]),
            (.placeholder, surface, ["input.placeholderForeground"]), (.error, canvasHex, ["editorError.foreground", "errorForeground"]), (.warning, canvasHex, ["editorWarning.foreground"]),
            (.sidebarForeground, sidebar, ["sideBar.foreground"]), (.terminalForeground, terminal, ["terminal.foreground"]),
            (.messageActionForeground, action, ["button.foreground"]), (.accentForeground, accent, ["button.foreground"]),
            (.searchMatchForeground, result[.searchMatchBackground]!, ["editor.findMatchHighlightForeground", "editor.foreground", "foreground"]),
            (.searchMatchActiveForeground, result[.searchMatchActiveBackground]!, ["editor.findMatchForeground", "editor.foreground", "foreground"])]
        for (role, background, keys) in texts { result[role] = readable(background, derived[role]!, keys) }
        let name = [object["displayName"], object["name"]].compactMap { $0 as? String }.map { raw in
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.contains(where: \.isWhitespace) ? s : s.components(separatedBy: CharacterSet(charactersIn: "-_.")).filter { !$0.isEmpty }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }.first { !$0.isEmpty }.map { String($0.prefix(48)) } ?? "VS Code theme"
        var id = ThemePalette.themeId(fromName: name)
        if ThemePalette.reservedIds.contains(id) { id += "-vscode" }
        var theme = try ThemePalette.parseFile(["version": 1, "id": id, "name": name, "appearance": appearance.rawValue, "colors": Dictionary(uniqueKeysWithValues: result.map { ($0.key.rawValue, $0.value) })])
        let foreground = solid(canvas, ["editor.foreground", "foreground"])
        if let syntax = syntax(object["tokenColors"], over: canvas, foreground: foreground) { theme.syntax = [appearance: syntax] }
        return theme
    }

    /// Highlights token types and the TextMate scopes that stand for them, tried in order (6360 vscodeThemeImport.ts, #46111).
    /// An unmatched subtype such as `keyword.import` takes its parent's style.
    static let syntaxScopes: [(type: String, scopes: [String])] = [
        ("comment", ["comment"]), ("string", ["string"]), ("string.escape", ["constant.character.escape"]), ("string.regex", ["string.regexp"]),
        ("number", ["constant.numeric"]), ("boolean", ["constant.language.boolean", "constant.language"]),
        ("constant", ["variable.other.constant", "constant"]), ("keyword", ["keyword.control", "keyword", "storage"]),
        ("keyword.declaration", ["storage.type", "storage"]), ("keyword.import", ["keyword.control.import"]), ("operator", ["keyword.operator"]),
        ("function", ["entity.name.function", "support.function"]), ("type", ["entity.name.type", "entity.name.class", "support.type"]),
        ("variable", ["variable.other.readwrite", "variable"]), ("variable.parameter", ["variable.parameter"]),
        ("variable.special", ["variable.language"]), ("property", ["variable.other.property", "support.type.property-name"]),
        ("punctuation", ["punctuation"]), ("tag", ["entity.name.tag"]), ("attribute", ["entity.other.attribute-name"]),
        ("namespace", ["entity.name.namespace"]), ("title", ["markup.heading"]), ("emphasis", ["markup.italic"]),
        ("emphasis.strong", ["markup.bold"]), ("link_uri", ["markup.underline.link"]), ("text.literal", ["markup.inline.raw"]), // redesign-weight-exempt: TextMate scope names, not a font
        ("diff.plus", ["markup.inserted"]), ("diff.minus", ["markup.deleted"]),
    ]

    /// `parseTokenColors`: TextMate precedence, the longest matching selector, then the later rule. Colors with alpha
    /// flatten over the editor background.
    static func syntax(_ tokenColors: Any?, over canvas: SIMD3<Double>, foreground: String?) -> ThemeSyntax? {
        guard let list = tokenColors as? [Any] else { return nil }
        // openVsxThemes.ts caps a theme at 2,000 rules.
        let rules: [(selectors: [String], settings: [String: Any])] = list.prefix(2_000).compactMap { raw in
            guard let rule = raw as? [String: Any], let settings = rule["settings"] as? [String: Any] else { return nil }
            let scopes: [Any] = (rule["scope"] as? String).map { $0.components(separatedBy: ",") } ?? (rule["scope"] as? [Any]) ?? []
            // Highlights tokens carry no parent scopes, so descendant and exclusion selectors never match.
            let selectors = scopes.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { $0.wholeMatch(of: #/\w[\w.-]*/#) != nil }
            return (selectors, settings)
        }
        func lookup(_ scope: String, _ key: String) -> Any? {
            var value: Any?, depth = 0
            for rule in rules where rule.settings[key] != nil {
                for selector in rule.selectors where scope == selector || scope.hasPrefix(selector + ".") {
                    let d = selector.split(separator: ".").count
                    if d < depth { continue }
                    depth = d; value = rule.settings[key]
                }
            }
            return value
        }
        var syntax: ThemeSyntax = [:]
        for (type, scopes) in syntaxScopes {
            for scope in scopes {
                var style = ThemeSyntaxStyle()
                if var hex = lookup(scope, "foreground") as? String {
                    if hex.wholeMatch(of: #/[0-9a-fA-F]{3,8}/#) != nil { hex = "#" + hex }
                    if let c = ThemePalette.parse(hex) { style.color = ThemePalette.hex(ThemePalette.mix(canvas, ThemePalette.rgb(c.color), c.alpha)) }
                }
                let fontStyle = lookup(scope, "fontStyle") as? String
                if fontStyle == "" { style.italic = false; style.heavy700 = false }
                let words = fontStyle?.split(whereSeparator: \.isWhitespace) ?? []
                if words.contains("italic") { style.italic = true }
                if words.contains("bold") { style.heavy700 = true }
                guard style != ThemeSyntaxStyle() else { continue }
                syntax[type] = style
                break
            }
        }
        guard !syntax.isEmpty else { return nil }
        // Unscoped code takes the editor's text color, as in VS Code.
        if let foreground { syntax["foreground"] = ThemeSyntaxStyle(color: foreground) }
        return syntax
    }
}
