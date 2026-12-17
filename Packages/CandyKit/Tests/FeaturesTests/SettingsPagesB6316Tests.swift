import AppKit
import Foundation
import Testing
import DesignSystem
import T3Protocol
import T3Store
@testable import Features

/// The 6316 settings pass over Threads, Chat, Diffs, Keybindings, Devices, Maintenance, Sharing & access and About.
@MainActor
struct SettingsPagesB6316Tests {
    private func section(_ view: NSView?) -> SettingsSectionView? {
        var v = view
        while let s = v, !(s is SettingsSectionView) { v = s.superview }
        return v as? SettingsSectionView
    }

    /// New rows land on their pages: Clone into host folders on Threads, Keep awake on Maintenance, Welcome page on
    /// About only when the app can open it (SettingsPanels.tsx:2651).
    @Test func newRowsShowWhereT3PutsThem() {
        let context = SettingsPagesFidelityTests.context()
        for (page, id) in [(SettingsSection.threads, "ghq-clone-layout"), (.maintenance, "keep-awake-while-agents-work")] {
            let view = ConcernSettingsView(context: context, section: page)
            view.refresh()
            #expect(view.anchor(id) != nil, "\(id) on \(page)")
        }
        #expect(ServerSettingsValues(nil)["ghqCloneLayout"] == .bool(false))
        #expect(ServerSettingsValues(nil)["keepAwakeWhileAgentsWork"] == .bool(true))
        let without = ConcernSettingsView(context: context, section: .about)
        #expect(without.anchor("welcome-page") == nil)
        #expect(without.anchor("mobile-app") != nil)
        #expect(MobileAppSettingsView.stores.map(\.store) == ["App Store", "Google Play"])
        context.openWelcome = { _ in }
        let with = ConcernSettingsView(context: context, section: .about)
        #expect(with.anchor("welcome-page") != nil)
        context.openWelcome = nil
    }

    /// 6316 moves Diff colors into the Diffs card and the PR link row into Pull requests; Chat folds the slash-menu
    /// skills under Advanced, which Redesign leaves open.
    @Test func diffsRowsMoveAndChatFoldsSkills() {
        let context = SettingsPagesFidelityTests.context()
        let diffs = ConcernSettingsView(context: context, section: .diffs)
        diffs.refresh()
        #expect(section(diffs.anchor("diff-color-scheme")) === section(diffs.anchor("default-diff-file-state")))
        #expect(section(diffs.anchor("pull-request-links-open-in-app")) === section(diffs.anchor("proactive-panels")))
        // The Colors and Links slices are left empty and drop out, headings included.
        #expect(diffs.items.count == 2)
        for dither in [false, true] {
            let chat = ConcernSettingsView(context: context, section: .chat, dither: dither)
            chat.refresh()
            let row = try! #require(chat.anchor("skills-in-slash-menu"))
            var v: NSView? = row, folded = false
            while let s = v { if s is SettingsAdvancedRows { folded = true }; v = s.superview }
            #expect(folded == !dither, "dither \(dither)")
        }
    }

    /// `formatShortcutKeyParts` (keybindings.ts:369-385) and the Navigation group (KeybindingsSettings.logic.ts:270-282).
    @Test func keybindingOrderAndNavigationGroup() {
        #expect(KeybindingsLogic.pillParts("mod+shift+f") == ["⇧", "⌘", "F"])
        #expect(KeybindingsLogic.pillParts("shift+mod+alt+ctrl+k") == ["⌃", "⌥", "⇧", "⌘", "K"])
        let groups = KeybindingsLogic.group(KeybindingsLogic.rows(Keymap.default.rules))
        let navigation = try! #require(groups.first { $0.id == "navigation" })
        #expect(navigation.rows.contains { $0.command == "navigation.back" })
        #expect(!(groups.first { $0.id == "other" }?.rows.contains { $0.command.hasPrefix("navigation.") } ?? false))
    }

    @Test func deviceToolLabels() throws {
        #expect(IntegrationsSettingsView.toolLabel(nil, known: true) == "Not installed")
        #expect(IntegrationsSettingsView.toolLabel(nil, known: false) == "Version unknown")
        let tool = try JSONDecoder().decode(DevicePanelToolVersion.self, from: Data(#"{"requiredVersion":"1.2.0","installedVersions":["1.2.0"]}"#.utf8))
        #expect(IntegrationsSettingsView.toolLabel(tool, known: true) == "v1.2.0")
    }

    /// `localEnvironmentMcpUrl` (presentation.ts:155-190) and the MCP URL row's line (SavedEnvironmentRows.tsx:546-582).
    @Test func mcpURL() {
        #expect(UseInAnotherApp.localMcpURL(routes: [URL(string: "http://127.0.0.1:3773/")!]) == "http://127.0.0.1:3773/mcp")
        #expect(UseInAnotherApp.localMcpURL(routes: [URL(string: "http://192.168.1.4:3773")!]) == nil)
        #expect(UseInAnotherApp.localMcpURL(routes: [URL(string: "https://box.ts.net/x?y=1")!]) == "https://box.ts.net/mcp")
        let local = "http://127.0.0.1:3773/mcp"
        #expect(UseInAnotherApp.mcpURLDetail(local, tunnel: false, reachability: nil) == "Give this URL to an agent running on this machine: \(local)")
        #expect(UseInAnotherApp.mcpURLDetail("https://a.b/mcp", tunnel: false, reachability: nil).hasPrefix("Give this URL to an agent that can reach"))
        #expect(UseInAnotherApp.mcpURLDetail("https://a.b/mcp", tunnel: true, reachability: "reachable").hasPrefix("Tunnel connected."))
    }

    /// 6316 modelTraits.ts:131-137: Ultracode joins the label only while on.
    @Test func ultracodeShowsOnlyWhileOn() {
        let effort = ProviderOptionDescriptor(id: "reasoningEffort", label: "Reasoning", type: .select,
                                              options: [.init(id: "medium", label: "Medium", isDefault: true)])
        let on = ProviderOptionDescriptor(id: "ultracode", label: "Ultracode", type: .boolean, currentValue: .bool(true))
        let off = ProviderOptionDescriptor(id: "ultracode", label: "Ultracode", type: .boolean, currentValue: .bool(false))
        #expect(ModelTraits.triggerLabel([effort, on], provider: "claudeAgent") == "Medium · Ultracode")
        #expect(ModelTraits.triggerLabel([effort, off], provider: "claudeAgent") == "Medium")
    }
}
