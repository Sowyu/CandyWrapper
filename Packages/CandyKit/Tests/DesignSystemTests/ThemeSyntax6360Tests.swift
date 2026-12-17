import AppKit
import Testing
@testable import DesignSystem

/// Imported VS Code themes keep their own code colors (6360 vscodeThemeImport.test.ts, #46111).
struct ThemeSyntax6360Tests {
    static func imported() throws -> ThemeDefinition {
        try ThemeVSCodeImport.parse([
            "type": "dark",
            "colors": ["editor.background": "#101820", "editor.foreground": "#aabbcc"],
            "tokenColors": [
                ["scope": "keyword", "settings": ["foreground": "#ff00ff"]],
                ["scope": "keyword.control", "settings": ["foreground": "#ff0000"]],
                ["scope": ["string", "source.ts comment"], "settings": ["foreground": "#00ff00"]],
                ["scope": "comment", "settings": ["foreground": "#ffff0080", "fontStyle": "italic bold"]],
                ["scope": "markup.heading", "settings": ["fontStyle": "bold"]],
                ["scope": "variable", "settings": ["fontStyle": "italic bold"]],
                ["scope": "variable.parameter", "settings": ["fontStyle": ""]],
            ] as [Any],
        ] as [String: Any])
    }

    @Test func importKeepsSyntaxWithTextMatePrecedence() throws {
        let syntax = try #require(try Self.imported().syntax[.dark])
        #expect(syntax["keyword"] == ThemeSyntaxStyle(color: "#ff0000"))
        #expect(syntax["operator"] == ThemeSyntaxStyle(color: "#ff00ff"))
        #expect(syntax["string"] == ThemeSyntaxStyle(color: "#00ff00"))
        #expect(syntax["comment"] == ThemeSyntaxStyle(color: "#888c10", italic: true, heavy700: true))
        #expect(syntax["foreground"] == ThemeSyntaxStyle(color: "#aabbcc"))
        #expect(syntax["title"] == ThemeSyntaxStyle(heavy700: true))
        #expect(syntax["variable"] == ThemeSyntaxStyle(italic: true, heavy700: true))
        #expect(syntax["variable.parameter"] == ThemeSyntaxStyle(italic: false, heavy700: false))
    }

    @Test func themeFilesAndStorageKeepIt() throws {
        let theme = try Self.imported()
        let file = ThemePalette.serializeFile(theme)
        let reread = try ThemePalette.parseFile(try JSONSerialization.jsonObject(with: Data(file.utf8)))
        #expect(reread.syntax == theme.syntax)
        #expect(ThemePalette.parseStored(ThemePalette.storedObject(theme))?.syntax == theme.syntax)
        // Untrusted values read as none.
        #expect(ThemePalette.parseSyntax(["dark": ["keyword": ["color": "red", "font_weight": 900]]]).isEmpty)
    }

    @Test func subtypesFallBackToTheirParent() {
        let colors = ThemeRuntime.resolvedSyntax(["keyword": ThemeSyntaxStyle(color: "#ff00ff"), "string": ThemeSyntaxStyle(italic: true)])
        #expect(ThemeRuntime.syntaxColor("keyword.declaration", in: colors)?.usingColorSpace(.sRGB)?.redComponent == 1)
        #expect(ThemeRuntime.syntaxColor("keyword", in: colors) != nil)
        #expect(ThemeRuntime.syntaxColor("string.escape", in: colors) == nil)
        #expect(ThemeRuntime.syntaxColor("comment", in: colors) == nil)
    }
}
