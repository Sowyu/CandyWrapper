import AppKit
import Testing
@testable import DesignSystem

@MainActor struct CommandPaletteLayoutTests {
    /// The footer's rule was placed only on a redraw, so a palette that shrank to "No matching…" left it at the old height.
    @Test func footerRuleFollowsAResize() {
        let v = CommandPaletteView(content: .empty(message: nil, actionsOnly: false))
        for height: CGFloat in [420, 190] {
            v.frame = NSRect(x: 0, y: 0, width: CommandPaletteView.width, height: height)
            v.layoutSubtreeIfNeeded()
            #expect(v.footerRule.frame.minY > height - 60 && v.footerRule.frame.maxY < height)
        }
    }

    /// `CommandShortcut`'s split (command.tsx:299): one keycap per key, a trailing "+" is the key itself.
    @Test func shortcutLabelsSplitIntoKeys() {
        #expect(CommandRowView.shortcutKeys("⌥⇧⌘A") == ["⌥", "⇧", "⌘", "A"])
        #expect(CommandRowView.shortcutKeys("Ctrl+Shift+N") == ["Ctrl", "Shift", "N"])
        #expect(CommandRowView.shortcutKeys("Ctrl++") == ["Ctrl", "+"])
        #expect(CommandRowView.shortcutKeys("⌘+") == ["⌘", "+"])
        #expect(CommandRowView.shortcutKeys("⌘Enter") == ["⌘", "Enter"])
    }

    /// Projects and threads keep two lines; other rows fit one in the default themes and two in Redesign.
    @Test func shortDescriptionsShareTheTitleLine() {
        var project = CommandPaletteItem("demo-repo", icon: .folder, description: "/Users/me/demo-repo")
        project.descriptionBelow = true
        let setting = CommandPaletteItem("Notification sound", icon: .settings, description: "Notifications")
        #expect(CommandRowView.height(for: project, classic: false) == 48)
        #expect(CommandRowView.height(for: setting, classic: false) == 32)
        #expect(CommandRowView.height(for: setting, classic: true) == 48)
    }
}

/// The whole command palette popup against T3's markup in Chromium (spec from
/// scripts/gen-command-palette-spec.py). Report: report-command-palette.html.
@MainActor @Suite(.fidelity)
struct CommandPaletteFidelityTests {
    /// Per-case ceilings, measured 2026-10-22 plus margin (FidelitySupport.swift).
    static let ceilings: FidelityCeilings = [
        "command-palette": .init(0.065, except: ["empty.rest.light": 0.07]),
    ]

    static func palette(_ name: String) -> CommandPaletteView {
        let v: CommandPaletteView
        switch name {
        case "root":
            v = CommandPaletteView(content: .results([CommandPaletteGroup("Actions", [
                CommandPaletteItem("New thread in ", icon: .squarePen, shortcut: "⇧⌘O", titleEmphasis: "demo-repo"),
                CommandPaletteItem("New thread in...", icon: .squarePen, isSubmenu: true),
                CommandPaletteItem("Add project", icon: .folderPlus),
                CommandPaletteItem("Change appearance", icon: .monitor, shortcut: "⌥⇧⌘A", isSubmenu: true),
                CommandPaletteItem("Open settings", icon: .settings),
            ])]))
            v.highlightedIndex = 0
        case "submenu":
            v = CommandPaletteView(content: .results([CommandPaletteGroup("Change appearance", [
                CommandPaletteItem("System", icon: .monitor, note: "Current"),
                CommandPaletteItem("Light", icon: .sun),
                CommandPaletteItem("Dark", icon: .moon),
            ])]))
            v.input.placeholder = "Search..."
            v.showsBackButton = true
            v.showsBackHint = true
        case "search":
            func below(_ item: CommandPaletteItem) -> CommandPaletteItem { var item = item; item.descriptionBelow = true; return item }
            v = CommandPaletteView(content: .results([
                CommandPaletteGroup("Projects", [below(CommandPaletteItem("demo-repo", icon: .folder, description: "Local · /Users/me/demo-repo"))]),
                CommandPaletteGroup("Threads", [
                    below(CommandPaletteItem("Reply with markdown only", icon: .messageSquare, description: "demo-repo · Local", timestamp: "18m ago")),
                    below(CommandPaletteItem("Add notes and docstring", icon: .messageSquare, description: "demo-repo · Local", timestamp: "2d ago")),
                ]),
            ]))
            v.input.text = "demo"
            v.highlightedIndex = 0
        case "inline":
            v = CommandPaletteView(content: .results([
                CommandPaletteGroup("Settings", [
                    CommandPaletteItem("Notification sound", icon: .settings, description: "Notifications"),
                    CommandPaletteItem("Desktop notifications", icon: .settings, description: "Notifications"),
                ]),
                CommandPaletteGroup("Files", [CommandPaletteItem("notes.md", icon: .file, description: "docs/notes.md")]),
            ]))
            v.input.text = "note"
            v.highlightedIndex = 0
        case "match":
            // As the app builds a message match: the excerpt takes the description's line, the project sits beside the title.
            var a = CommandPaletteItem("Write a story", icon: .messageSquare, timestamp: "2m ago",
                                       match: "Agent: The lighthouse keeper climbed", note: "demo-repo · Local")
            a.matchIsUser = false
            a.matchHighlights = Array(11..<21)
            a.noteAfterTitle = true
            a.descriptionBelow = true
            var b = CommandPaletteItem("Plan a migration", icon: .messageSquare, timestamp: "16m ago",
                                       match: "You: move the lighthouse policies", note: "demo-repo · Local")
            b.matchIsUser = true
            b.matchHighlights = Array(14..<24)
            b.noteAfterTitle = true
            b.descriptionBelow = true
            v = CommandPaletteView(content: .results([CommandPaletteGroup("Threads", [a, b])]))
            v.input.text = "lighthouse"
            v.highlightedIndex = 0
        case "browse":
            v = CommandPaletteView(content: .results([CommandPaletteGroup("Directories", [
                CommandPaletteItem("..", icon: .cornerLeftUp), CommandPaletteItem("demo-repo", icon: .folder),
                CommandPaletteItem("git-demo", icon: .folder),
            ])]))
            v.input.placeholder = "Enter project path (e.g. ~/projects/my-app)"
            v.input.text = "~/sandbox/"
            v.startIcon = .folderPlus
            let add = ButtonView("Add", variant: .outline, size: .xs)
            add.accessory = KbdGroupView(keys: ["Enter"])
            v.inputAccessory = add
            v.footerTrailing = ButtonView("Open in Finder", variant: .ghostMuted, size: .xs)
            v.footerActionLabel = nil
            return v
        default:
            v = CommandPaletteView(content: .empty(message: nil, actionsOnly: false))
            v.input.text = "zzzz"
        }
        v.footerActionLabel = "Select"
        return v
    }

    @Test func commandPalette() throws {
        let mean = try FormsFidelityTests.run("command-palette", title: "Command palette", ceilings: Self.ceilings) { n, _, _ in Self.palette(n["case"]!) }
        print(String(format: "FIDELITY command-palette: mean differing %.2f%%", mean * 100))
        #expect(mean < 0.05)
    }
}
