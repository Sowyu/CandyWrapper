import AppKit
import DesignSystem
import Testing
import T3Protocol
import T3Store
@testable import Features

/// Settings rows from Nightly 6316's S6: Navigation entries, Show usage consumed, Open threads at your last message
/// and Automatically update provider CLIs, with the behavior each one drives.
@MainActor
struct SettingsRows6316Tests {
    @Test func newKeysAndDefaults() {
        let client = ClientSettings(decoding: nil)
        #expect(client["usageLimitsShowUsed"] == JSONValue.bool(false))
        #expect(client["openThreadsAtLastUserMessage"] == JSONValue.bool(false))
        #expect(client["hiddenNavigationEntries"] == JSONValue.array([]))
        #expect(ServerSettingsValues(nil)["autoUpdateProviders"] == JSONValue.bool(false))
    }

    /// `usageLimitDisplayPercent` (packages/shared/src/usageLimits.ts:868).
    @Test func displayPercentFlips() {
        #expect(UsageLimitsLogic.displayPercent(70, showUsed: false) == 70)
        #expect(UsageLimitsLogic.displayPercent(70, showUsed: true) == 30)
        #expect(UsageStyle.percentText(70, showUsed: true) == "30% used")
        #expect(UsageStyle.percentText(70, showUsed: false) == "70% left")
    }

    /// The thread details card counts used, with the tick at the elapsed share; the tone still follows what is left.
    @Test func threadDetailsRowCountsUsed() {
        let w = UsageLimitWindow(id: "five_hour", kind: "session", label: "5h", usedPercent: 85)
        let left = ThreadDetailsUsageRow.limit(w, nowMs: 0)
        let used = ThreadDetailsUsageRow.limit(w, nowMs: 0, showUsed: true)
        #expect(left.value == "15%" && left.fill == 15)
        #expect(used.value == "85%" && used.fill == 85)
        #expect(used.tooltip.first == "5h: 85% used")
        #expect(used.tone == left.tone)
    }

    @Test func usageBarFillsWhatWasUsed() {
        let w = UsageLimitWindow(id: "weekly", kind: "weekly", label: "Weekly", usedPercent: 25)
        #expect(UsageLimitWindowBar(color: .red, window: w, nowMs: 0, showUsed: false).displayed == 75)
        #expect(UsageLimitWindowBar(color: .red, window: w, nowMs: 0, showUsed: true).displayed == 25)
    }

    /// `useHiddenNavigationEntries`: a list of hidden ids; unknown values are ignored.
    @Test func navigationEntriesToggle() {
        var c = ClientSettings(decoding: nil)
        #expect(NavigationEntries.summary(c) == "3 of 3 on")
        _ = c.apply(NavigationEntries.toggle("usage", shown: false, c))
        #expect(NavigationEntries.hidden(c) == ["usage"])
        #expect(!NavigationEntries.isShown("usage", c))
        _ = c.apply(NavigationEntries.toggle("issues", shown: false, c))
        #expect(NavigationEntries.summary(c) == "1 of 3 on")
        _ = c.apply(NavigationEntries.toggle("usage", shown: true, c))
        #expect(NavigationEntries.hidden(c) == ["issues"])
        _ = c.apply(["hiddenNavigationEntries": .array([.string("settings"), .string("pullRequests")])])
        #expect(NavigationEntries.hidden(c) == ["pullRequests"])
    }

    /// The last user message, not the last row, is the opening target; a thread with none opens at the end.
    @Test func lastUserMessageIndex() {
        let at = T3Timestamp("2026-12-16T12:00:00Z")
        func message(_ id: String, _ role: ChatMessage.Role) -> TimelineItem {
            TimelineItem(row: TimelineRow(id: id, createdAt: at, kind: .message(ChatMessage(id: MessageId(id), role: role, text: id, createdAt: at),
                                                                                  projectedItem: nil, showAssistantMeta: false,
                                                                                  showAssistantCopyButton: false, assistantCopyStreaming: false)))
        }
        #expect(TimelineView.lastUserMessageIndex([message("a", .user), message("b", .assistant), message("c", .user), message("d", .assistant)]) == 2)
        #expect(TimelineView.lastUserMessageIndex([message("b", .assistant)]) == nil)
    }

    /// Opening a thread with the setting on puts its last user message 16pt under the top instead of at the end.
    @Test func timelineOpensAtLastUserMessage() {
        let at = T3Timestamp("2026-12-16T12:00:00Z")
        var rows: [TimelineItem] = []
        for i in 0..<30 {
            let role: ChatMessage.Role = i % 2 == 0 ? .user : .assistant
            // The last reply runs past a screen, so the last user message can sit at the top without clamping to the end.
            let text = String(repeating: "A line of reply text. ", count: role == .user ? 2 : i == 29 ? 600 : 40)
            rows.append(TimelineItem(row: TimelineRow(id: "m\(i)", createdAt: at, kind: .message(
                ChatMessage(id: MessageId("m\(i)"), role: role, text: text, createdAt: at),
                projectedItem: nil, showAssistantMeta: false, showAssistantCopyButton: false, assistantCopyStreaming: false))))
        }
        let timeline = TimelineView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        timeline.opensAtLastUserMessage = true
        timeline.layoutSubtreeIfNeeded()
        timeline.setItems(rows, change: .thread)
        timeline.layoutSubtreeIfNeeded()
        #expect(!timeline.followsEnd)
        let i = rows.firstIndex { $0.id == "m28" }!
        #expect(abs(timeline.tops[i] - timeline.viewport.minY - 16) < 1)
    }

    /// `getProviderReinstallCommand` (providerStatus.ts:212-229): only an installed CLI that fails for a missing package.
    @Test func reinstallNeeded() {
        var p = ServerProvider(instanceId: .init("codex"), driver: "codex")
        p.installed = true
        p.status = .error
        p.message = "Error: Missing optional dependency @openai/codex-darwin-arm64"
        p.versionAdvisory = .object(["status": .string("unknown"), "canUpdate": .bool(true), "updateCommand": .string("npm i -g @openai/codex")])
        let shown = ProviderVersionAdvisoryLogic.presentation(p, enabled: true)
        #expect(shown?.title == "Reinstall needed")
        #expect(shown?.updateCommand == "npm i -g @openai/codex")
        #expect(shown?.warning == true && shown?.strong == true)
        #expect(ProviderVersionAdvisoryLogic.presentation(p, enabled: false) == nil)
        p.version = "0.50.0"
        #expect(ProviderVersionAdvisoryLogic.presentation(p, enabled: true) == nil)
    }

    @Test func rowsWriteTheirKeys() {
        let c = SettingsPageContext()
        var client: [String: JSONValue] = [:]
        c.writeClient = { client.merge($0) { $1 } }
        let page = GeneralSettingsView(context: c)
        func flip(_ id: String) { ((page.anchors[id] as? SettingsRowView)?.control as? SwitchView)?.onChange?(true) }
        flip("usage-limits-show-used")
        flip("open-threads-at-last-user-message")
        #expect(client == ["usageLimitsShowUsed": .bool(true), "openThreadsAtLastUserMessage": .bool(true)])
        let nav = page.anchors["navigation-entries"] as? SettingsRowView
        #expect((nav?.control as? ButtonView)?.title == "3 of 3 on")
    }
}
