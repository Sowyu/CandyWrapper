import AppKit
import DesignSystem
import Testing
import T3Protocol
@testable import Features

/// Settings > Labs at Nightly 6316 (LabsSettingsPanel.tsx), and Suggest next prompt's move to Threads.
@MainActor
struct LabsSettings6316Tests {
    private static let all6316 = """
    {"threadGroupsEnabled":false,"guestSharingEnabled":false,"workflowsEnabled":false,"workflowSkippedRunsKept":500,
     "backgroundCompactionEnabled":false,"mcpGatewayEnabled":false,"simlockDeviceHostsEnabled":false,"fastWorktreeCheckout":false,
     "promptSuggestionsEnabled":true}
    """

    private func context(_ settings: String = all6316, caps: Set<String> = [], accepted: Bool = true) -> SettingsPageContext {
        let c = SettingsPageContext()
        if accepted { c.client.apply(["labsWarningAccepted": .bool(true)]) }
        c.scope = SettingsScopeState(environments: [SettingsProjectTests.env("server", settings, caps: caps)], primaryId: "server")
        return c
    }

    @Test func newKeysDefaultOff() {
        let client = ClientSettings(decoding: nil)
        for key in ["labsWarningAccepted", "sidebarThreadGroupTint", "threadPopoutWindowsEnabled"] { #expect(client[key] == JSONValue.bool(false)) }
        #expect(client["resizeImageAttachments"] == JSONValue.bool(true))
        let server = ServerSettingsValues(nil)
        for key in ["threadGroupsEnabled", "backgroundCompactionEnabled", "mcpGatewayEnabled", "simlockDeviceHostsEnabled", "fastWorktreeCheckout"] {
            #expect(server[key] == JSONValue.bool(false))
        }
    }

    /// T3's order (LabsSettingsPanel.tsx:120-134); Linked environments and Suggest next prompt are gone at 6316.
    @Test func rowsFollowT3sOrder() {
        let page = BetaSettingsView(context: context(caps: ["fastWorktreeCheckout"]))
        page.frame = NSRect(x: 0, y: 0, width: 720, height: 2000)
        page.layoutSubtreeIfNeeded()
        let ids = ["boring-sidebar", "thread-groups", "thread-group-tint", "thread-popout-windows", "guest-links", "workflows-beta",
                   "background-compaction-beta", "mcp-gateway-beta", "simlock-hosts", "worktree-fast-checkout"]
        let rows = ids.map { page.anchors[$0] }
        #expect(rows.allSatisfy { $0 != nil && $0?.isHidden == false })
        let ys = rows.compactMap { $0.map { $0.convert(NSPoint.zero, to: page).y } }
        #expect(ys == ys.sorted())
        #expect((page.anchors["linked-environments-beta"])?.isHidden == true)
        #expect(page.anchors["prompt-suggestions-beta"] == nil)
        #expect((page.anchors["thread-groups"] as? SettingsRowView)?.detail == BetaSettingsView.threadGroupsDetail)
    }

    /// A 5258 server stores none of the new keys, so their rows wait; Fast worktree checkout waits for the capability.
    @Test func newServerRowsWaitForAServerThatStoresThem() {
        let page = BetaSettingsView(context: context("{\"guestSharingEnabled\":false,\"linkedEnvironmentsEnabled\":false}"))
        for id in ["thread-groups", "background-compaction-beta", "mcp-gateway-beta", "simlock-hosts", "worktree-fast-checkout"] {
            #expect(page.anchors[id]?.isHidden == true, "\(id)")
        }
        #expect(page.anchors["linked-environments-beta"]?.isHidden == false)
        #expect(page.anchors["thread-group-tint"]?.isHidden == false)
    }

    @Test func newSwitchesWriteTheirKeys() {
        let c = context(caps: ["fastWorktreeCheckout"])
        var server: [String: JSONValue] = [:], client: [String: JSONValue] = [:]
        c.writeServer = { server.merge($0) { $1 } }
        c.writeClient = { client.merge($0) { $1 } }
        let page = BetaSettingsView(context: c)
        func flip(_ id: String) { ((page.anchors[id] as? SettingsRowView)?.control as? SwitchView)?.onChange?(true) }
        ["thread-groups", "background-compaction-beta", "mcp-gateway-beta", "simlock-hosts", "worktree-fast-checkout",
         "thread-group-tint", "thread-popout-windows"].forEach(flip)
        #expect(server == ["threadGroupsEnabled": .bool(true), "backgroundCompactionEnabled": .bool(true), "mcpGatewayEnabled": .bool(true),
                           "simlockDeviceHostsEnabled": .bool(true), "fastWorktreeCheckout": .bool(true)])
        #expect(client == ["sidebarThreadGroupTint": .bool(true), "threadPopoutWindowsEnabled": .bool(true)])
    }

    /// The one-time warning: shown until accepted, `I understand` writes the key, `Go back` opens General.
    @Test func warningShowsUntilAccepted() {
        let c = context(accepted: false)
        var written: [String: JSONValue] = [:]
        var opened: SettingsSection?
        c.writeClient = { written = $0 }
        c.openSection = { opened = $0 }
        let page = BetaSettingsView(context: c)
        #expect(page.isLocked)
        #expect(!page.warning.isHidden)
        #expect(page.items.allSatisfy { $0.alphaValue == 0.4 })
        page.warning.goBack.action?()
        #expect(opened == .general)
        page.warning.accept.action?()
        #expect(written == ["labsWarningAccepted": .bool(true)])
        c.client.apply(written)
        page.refresh()
        #expect(!page.isLocked)
        #expect(page.warning.isHidden)
        #expect(page.items.allSatisfy { $0.alphaValue == 1 })
    }

    /// `filteredGroups` (ArchivedThreadsPanel.tsx:216-260): project title keeps the group, a thread title narrows it.
    @Test func archiveSearchFiltersByProjectAndTitle() {
        let snapshot = ArchivedSnapshot(environmentId: "server", SettingsProjectTests.json("""
        {"projects":[{"id":"p1","title":"Fleet","workspaceRoot":"/repo/fleet"},{"id":"p2","title":"Docs","workspaceRoot":"/repo/docs"}],
         "threads":[{"id":"t1","projectId":"p1","title":"Fix the parser","createdAt":"2026-12-01T00:00:00Z"},
                    {"id":"t2","projectId":"p1","title":"Write release notes","createdAt":"2026-12-02T00:00:00Z"},
                    {"id":"t3","projectId":"p2","title":"Parser guide","createdAt":"2026-12-03T00:00:00Z"}]}
        """))
        let groups = ArchiveLogic.groups([snapshot], selected: nil)
        #expect(ArchiveLogic.filter(groups, query: "  ", environmentLabels: [:]) == groups)
        #expect(ArchiveLogic.filter(groups, query: "fleet", environmentLabels: [:]).flatMap { $0.threads.map(\.id) }.sorted() == ["t1", "t2"])
        #expect(ArchiveLogic.filter(groups, query: "parser", environmentLabels: [:]).flatMap { $0.threads.map(\.id) }.sorted() == ["t1", "t3"])
        #expect(ArchiveLogic.filter(groups, query: "zzzz", environmentLabels: [:]).isEmpty)
    }

    /// `reencodeWithinBudget` sides (imageCompression.ts:423-436): resized from 2000, unresized from the image's edge.
    @Test func imageFallbackSidesFollowTheResizeSetting() {
        #expect(ComposerImageIO.fallbackSides(longSide: 4000, resize: true) == [2000, 1500, 1100])
        #expect(ComposerImageIO.fallbackSides(longSide: 4000, resize: false) == [4000, 3000, 2200, 2000, 1500, 1100])
        #expect(ComposerImageIO.fallbackSides(longSide: 1000, resize: false) == [1000, 750, 550])
    }

    /// `I understand` has the keyboard when the warning appears (LabsSettingsPanel.tsx:111).
    @Test func warningFocusesAccept() async throws {
        let page = BetaSettingsView(context: context(accepted: false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 700)
        window.contentView?.addSubview(page)
        for _ in 0..<50 where window.firstResponder !== page.warning.accept { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.firstResponder === page.warning.accept)
        window.close()
    }

    @Test func warningTextIsT3s() {
        #expect(LabsWarningView.title == "Labs features are not stable")
        #expect(LabsWarningView.paragraphs.first?.hasPrefix("Everything in Labs is still being built.") == true)
    }

    /// `PromptSuggestionsRow` on Threads (6316 SettingsPanels.tsx:1916-1955): reset shows while off and writes true.
    @Test func suggestNextPromptLivesOnThreadsAndResetsToOn() {
        var written: [String: JSONValue] = [:]
        let off = context(Self.all6316.replacingOccurrences(of: "\"promptSuggestionsEnabled\":true", with: "\"promptSuggestionsEnabled\":false"))
        off.writeServer = { written = $0 }
        let page = ConcernSettingsView(context: off, section: .threads)
        page.refresh()
        let row = page.anchor("prompt-suggestions") as? SettingsRowView
        #expect(row != nil && row?.isHidden == false)
        #expect(row?.detail == GeneralSettingsView.promptSuggestionsDetail)
        let reset = row?.accessories.compactMap { $0 as? ResetSlot }.first
        #expect(reset?.isShown == true)
        reset?.action?()
        #expect(written == ["promptSuggestionsEnabled": .bool(true)])
        let on = ConcernSettingsView(context: context(), section: .threads)
        on.refresh()
        let onReset = (on.anchor("prompt-suggestions") as? SettingsRowView)?.accessories.compactMap { $0 as? ResetSlot }.first
        #expect(onReset?.isShown == false)
        #expect(SettingsSearch.items.first { $0.id == "prompt-suggestions" }?.to == .threads)
        #expect(!SettingsSearch.items.contains { $0.id == "prompt-suggestions-beta" || $0.id == "linked-environments-beta" })
    }
}
