import Foundation
import Testing
import T3Protocol
@testable import Features

/// Settings rows ported from T3 6347 that earlier audits missed.
@MainActor
struct Settings6347Tests {
    /// scheduledTasksSettings.logic.test.ts at 6347 (#53892): back in the task's project, its checkout path returns.
    @Test func switchingBackToATasksProjectKeepsItsCheckout() {
        let saved = ScheduledTask(id: "t", title: "T", prompt: "P", schedule: .interval(everyMs: 60_000), projectId: "p1",
                                  workspaceStrategy: .object(["type": .string("existing_worktree"), "worktreePath": .string("/w/a")]))
        var d = ScheduledTaskDraft()
        d.projectId = "p1"; d.workspaceMode = .existingWorktree; d.existingWorktreePath = "/w/a"
        let away = ScheduledTaskLogic.changeProject(d, to: "p2", saved: saved)
        #expect(away.existingWorktreePath == "" && away.projectId == "p2")
        let back = ScheduledTaskLogic.changeProject(away, to: "p1", saved: saved)
        #expect(back.workspaceMode == .existingWorktree && back.existingWorktreePath == "/w/a" && back.projectId == "p1")
    }

    /// KeybindingsUpdateToast.logic.test.ts at 6347 (#47263): a snapshot warns once per distinct problem.
    @Test func invalidKeybindingsAtStartupWarnOnce() {
        var n = KeybindingsUpdateNotice()
        #expect(n.snapshotWarns(nil, snapshot: true) == false)
        #expect(n.snapshotWarns("bad", snapshot: true))
        #expect(n.snapshotWarns("bad", snapshot: true) == false)
        #expect(n.snapshotWarns("worse", snapshot: true))
        _ = n.snapshotWarns(nil, snapshot: false)
        #expect(n.snapshotWarns("worse", snapshot: true))
    }

    /// projectScriptKeybindings.test.ts at 6347 (#51646): the editor shows the last unconditional rule.
    @Test func scriptEditorsSkipConditionalShortcuts() {
        let plain = ResolvedKeybindingRule(command: "script.a.run", shortcut: KeybindingShortcut(key: "r", modKey: true))
        let when = ResolvedKeybindingRule(command: "script.a.run", shortcut: KeybindingShortcut(key: "t", modKey: true),
                                          whenAst: .identifier("terminalFocus"))
        #expect(ProjectActionsLogic.keybindingValue([plain, when], command: "script.a.run") != nil)
        #expect(ProjectActionsLogic.keybindingValue([plain, when], command: "script.a.run")
                == ProjectActionsLogic.keybindingValue([plain], command: "script.a.run"))
        #expect(ProjectActionsLogic.keybindingValue([when], command: "script.a.run") == nil)
    }

    /// ResourceTelemetryDiagnostics.logic.test.ts at 6347 (#57883).
    @Test(arguments: [(999.4, "999 µs"), (999.6, "1 ms"), (999_999, "1 s"), (999_990, "999.99 ms"), (1_500_000, "1.50 s")])
    func collectionTimePicksTheUnitAfterRounding(micros: Double, text: String) {
        #expect(SettingsHostCollectionView.durationMicros(micros) == text)
    }

    // 6347 KeybindingsSettings.logic.test.ts:24-56, on macOS (#56382, #51665, #44066).
    @Test(arguments: [
        ("⌘K", ["commandPalette.toggle"]),
        ("cmd k", ["commandPalette.toggle"]),
        ("k cmd", ["commandPalette.toggle"]),
        ("mod+k", ["commandPalette.toggle"]),
        ("shift cmd o", ["chat.new"]),
        ("⌘⇧O", ["chat.new"]),
        ("⇧⌘o", ["chat.new"]),
        ("command+shift+o", ["chat.new"]),
    ])
    func keybindingSearchFindsShortcuts(query: String, expected: [String]) {
        let rules = [ResolvedKeybindingRule(key: "mod+k", command: "commandPalette.toggle")!,
                     ResolvedKeybindingRule(key: "mod+shift+o", command: "chat.new")!]
        let rows = KeybindingsLogic.rows(rules).filter { $0.binding != nil }
        #expect(KeybindingsLogic.filter(rows, query: query).map(\.command) == expected)
    }

    @Test func keybindingSearchFoldsAccentsAndListsUnboundCommands() {
        let rows = KeybindingsLogic.rows(Keymap.default.rules + [ResolvedKeybindingRule(key: "mod+shift+o", command: "chat.new")!])
        // A command with no shortcut has a row (#56164) that offers no Unassign and saves without `replace`.
        let popout = rows.first { $0.command == "thread.popout" }!
        #expect(popout.binding == nil && popout.isUnassigned && popout.key.isEmpty)
        #expect(KeybindingsLogic.unassignInput(popout) == nil)
        #expect(KeybindingsLogic.saveInput(row: popout, key: "mod+z", when: "").replace == nil)
        #expect(KeybindingsLogic.filter(rows, query: "thread.popout").map(\.command) == ["thread.popout"])
        #expect(KeybindingsLogic.filter(rows, query: KeybindingsLogic.commandLabel("thread.popout")).map(\.command).contains("thread.popout"))
        // A decomposed accent folds like a typed one.
        #expect(Set(KeybindingsLogic.filter(rows, query: "Cha\u{301}t: New").map(\.command)).isSubset(of: ["chat.new", "chat.newLocal", "chat.newWithoutProject"]))
        // "+" alone finds only shortcuts on the plus key.
        #expect(KeybindingsLogic.filter(rows, query: "+").allSatisfy { $0.binding?.shortcut.key == "+" })
    }

    // 6347 KeybindingsSettings.logic.ts:232-237 (#43316): "true" is as always-on as an empty condition.
    @Test(arguments: [("true", "terminalFocus", true), ("", "x", true), ("false", "", false), ("a", "b", false), ("a", "a", true)])
    func keybindingConflictConditions(left: String, right: String, conflicts: Bool) {
        #expect(KeybindingsLogic.conflictsWithWhen(left, right) == conflicts)
    }

    // 6347 KeybindingsSettings.logic.ts:682-700: a Cyrillic letter records the key's Latin letter.
    @Test func recordsNonLatinLetterAsItsKey() {
        #expect(KeybindingsLogic.binding(from: KeyStroke(key: "ф", physicalKey: "a", meta: true, ctrl: false, shift: false, alt: false)) == "mod+a")
        #expect(KeybindingsLogic.binding(from: KeyStroke(key: "ä", physicalKey: "'", meta: true, ctrl: false, shift: false, alt: false)) == "mod+ä")
    }

    // 6347 SettingInheritance.tsx formatValue (#49303, #49891, #52338): readable labels in the value source popover.
    @Test(arguments: [
        ("compactIdleThreads", JSONValue.string("beforeCacheExpires"), "Before the cache expires (beta)"),
        ("idleCompaction", .string("off"), "Never"),
        ("agentFeedback", .object(["mode": .string("on-request")]), "When I ask"),
        ("worktreeCleanup", .object(["mode": .string("custom")]), "Custom"),
        ("sourceControlWritingStyle", .object(["mode": .string("conventional_commits")]), "Conventional Commits"),
        ("reviewGuideModelSelection", .null, "Source control writer model"),
        ("sourceControlWritingStyle", .bool(true), "On"),
    ])
    func inheritanceLabels(key: String, value: JSONValue, label: String) {
        #expect(SettingsPageBase.format(key, value) == label)
    }

    // 6347 ProviderSettingsPanel (#51499): an ACP instance named after a built-in driver is listed once, under ACP.
    @Test func instanceNamedAfterABuiltInIsListedOnce() {
        let settings = ServerSettingsValues(.object(["providerInstances": .object(["kiro": .object(["driver": .string("acpRegistry")])])]))
        let rows = ProvidersLogic.rows(settings: settings, providers: []).filter { $0.instanceId == "kiro" }
        #expect(rows.map(\.driver) == ["acpRegistry"])
        #expect(rows.first?.isDefault == false)
    }

    // ProviderSettingsPanel.logic.ts providerInstanceFieldsDropped (#48964).
    @Test func olderServerDroppingAFieldIsReported() {
        let sent: JSONValue = .object(["driver": .string("codex"), "usageAccess": .string("off"), "config": .object([:])])
        #expect(ProvidersLogic.fieldsDropped(sent: sent, saved: .object(["driver": .string("codex")])))
        #expect(!ProvidersLogic.fieldsDropped(sent: sent, saved: sent))
        #expect(!ProvidersLogic.fieldsDropped(sent: sent, saved: nil))
    }

    // ProviderSettingsForm.test.ts (#52947): the API token link preselects the Bitbucket app, scopes and expiry.
    @Test func bitbucketTokenLinkCarriesTheScopes() throws {
        let url = try #require(URLComponents(string: BitbucketCredentialsView.apiTokenCreationURL))
        #expect("\(url.scheme!)://\(url.host!)\(url.path)" == "https://id.atlassian.com/manage-profile/security/api-tokens")
        let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == ["autofillToken": "", "appId": "bitbucket", "expiryDays": "30", "selectedScopes":
            #"["read:user:bitbucket","read:workspace:bitbucket","read:repository:bitbucket","write:repository:bitbucket","admin:repository:bitbucket","read:pullrequest:bitbucket","write:pullrequest:bitbucket"]"#])
    }

    @Test func idleCompactionLayerIsTheMode() {
        #expect(SettingsPageBase.layerValue(ServerSettingsValues(.object(["compactIdleThreads": .bool(true)])), "compactIdleThreads") == .string("beforeCacheExpires"))
        #expect(SettingsPageBase.layerValue(ServerSettingsValues(nil), "idleCompaction") == .string("onReturn"))
    }
}
