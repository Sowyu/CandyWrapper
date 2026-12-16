import AppKit
import Testing
@testable import DesignSystem
@testable import Features
import T3Protocol

/// Plain Swift values as JSON, for test fixtures: JSONValue has no literal conformances.
func jv(_ v: Any) -> JSONValue {
    switch v {
    case let j as JSONValue: j
    case let b as Bool: .bool(b)
    case let i as Int: .number(Double(i))
    case let d as Double: .number(d)
    case let s as String: .string(s)
    case let a as [Any]: .array(a.map(jv))
    case let o as [String: Any]: .object(o.mapValues(jv))
    default: .null
    }
}

/// Simlock pools (alpha) in Settings, with fake environments: no real pool exists to lease from
/// (6316 simlockDeviceHostsSettings.logic.ts, SimlockDeviceHostEditor.tsx, DeviceSourcesSettings.tsx:533-561).
@MainActor
@Suite struct Simlock6316Tests {
    static let host = jv(["kind": "simlock", "id": "h1", "label": "Studio pool", "gatewayUrl": "https://gw.example.ts.net:4700",
                          "agentToken": SimlockHosts.redacted, "maxLeases": 3, "maxLeaseMinutes": 90])

    @Test func problemsFollowT3sOrder() {
        var h = Self.host.objectValue!
        #expect(SimlockHosts.problem(.object(h)) == nil)
        h["gatewayUrl"] = .string("https://gw.example.ts.net:4700/path")
        #expect(SimlockHosts.problem(.object(h)) == "Enter the gateway's origin, such as https://gateway.example.ts.net:4700.")
        h["gatewayUrl"] = .string("http://gw:4700/")
        h["maxLeases"] = .number(21)
        #expect(SimlockHosts.problem(.object(h)) == "Keep the limits within the ranges shown.")
        h["maxLeases"] = .number(1)
        h["maxLeaseMinutes"] = .number(4)
        #expect(SimlockHosts.problem(.object(h)) == "Keep the limits within the ranges shown.")
        h["label"] = .string("  ")
        #expect(SimlockHosts.problem(.object(h)) == "Give the host a label.")
    }

    @Test func summaryDropsTheScheme() {
        #expect(SimlockHosts.summary(Self.host) == "gw.example.ts.net:4700 · Up to 3 devices at once, each released after 90 min")
        var one = Self.host.objectValue!
        one["maxLeases"] = .number(1)
        #expect(SimlockHosts.leaseLimits(.object(one)) == "Up to 1 device at once, each released after 90 min")
    }

    /// A saved token goes back redacted so the server keeps it; a new one is trimmed; a cleared one is blank.
    @Test func planKeepsSavedTokensPerEnvironment() throws {
        var draft = Self.host.objectValue!
        draft["label"] = .string("Renamed")
        let envs: [(environmentId: String, hosts: [JSONValue])] = [("a", [Self.host]), ("b", [Self.host]), ("c", [])]
        let plan = try SimlockHosts.plan(envs, draft: .object(draft), tokens: ["a": .saved, "b": .new("  tok  "), "c": .cleared]).get()
        #expect(plan.map(\.environmentId) == ["a", "b", "c"])
        #expect(plan[0].hosts.first?["agentToken"]?.stringValue == SimlockHosts.redacted)
        #expect(plan[0].hosts.first?["label"]?.stringValue == "Renamed")
        #expect(plan[1].hosts.first?["agentToken"]?.stringValue == "tok")
        #expect(plan[2].hosts.count == 1)
        #expect(plan[2].hosts.first?["agentToken"]?.stringValue == "")
        draft["gatewayUrl"] = .string("gw")
        #expect(throws: SimlockHosts.PlanProblem.self) { try SimlockHosts.plan(envs, draft: .object(draft), tokens: [:]).get() }
        #expect(SimlockHosts.update([Self.host], Self.host, remove: true).isEmpty)
    }

    static func context(enabled: Bool = true, hosts: [JSONValue] = [host]) -> SettingsPageContext {
        let c = SettingsPageContext()
        let raw = JSONValue.object(["enableDeviceSupport": .bool(true), "simlockDeviceHostsEnabled": .bool(enabled), "simlockDeviceHosts": .array(hosts)])
        c.scope = SettingsScopeState(environments: [SettingsScopeEnvironment(id: "a", label: "host", settings: ServerSettingsValues(raw))], primaryId: "a")
        return c
    }

    /// The editor sends the saved token back untouched unless the field changes, and Clear drops it.
    @Test func editorSavesOnePatchPerEnvironment() async throws {
        let c = Self.context()
        var sent: [JSONValue] = []
        c.request = { _, method, params in
            if method == "server.updateSettings" { sent.append(params) }
            return .object([:])
        }
        c.presentDialog = { ModalHost(panel: $0) }
        let editor = SimlockHostEditor(context: c, original: Self.host)
        editor.present()
        #expect(editor.tokens["a"] == .saved)
        #expect(editor.form.clears[0].isHidden == false)
        editor.submit()
        for _ in 0..<100 where sent.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let saved = sent.first?["patch"]?["simlockDeviceHosts"]?.arrayValue?.first
        #expect(saved?["agentToken"]?.stringValue == SimlockHosts.redacted)
        #expect(saved?["maxLeases"]?.doubleValue == 3)

        let again = SimlockHostEditor(context: c, original: Self.host)
        again.form.clears[0].action?()
        #expect(again.tokens["a"] == .cleared)
        again.form.url.text = "not a url"
        again.form.url.onChange?("not a url")
        again.submit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(sent.count == 1)
    }

    /// Devices lists the pool with a Simlock badge only while the Labs switch is on and the server supports it.
    @Test func rowsNeedTheSwitchAndSupport() {
        let member = { (enabled: Bool) in
            DeviceSourcesLogic.Member(environmentId: "a", label: "host",
                                      settings: ServerSettingsValues(.object(["enableDeviceSupport": .bool(true), "simlockDeviceHostsEnabled": .bool(enabled),
                                                                              "simlockDeviceHosts": .array([Self.host])])), state: nil)
        }
        let rows = DeviceSourcesLogic.rows([member(true)], supportsEas: false, supportsSimlock: true)
        let row = rows.first { $0.badge == "Simlock" }
        #expect(row?.title == "Studio pool")
        #expect(row?.description == "gw.example.ts.net:4700 · Up to 3 devices at once, each released after 90 min")
        #expect(!DeviceSourcesLogic.rows([member(false)], supportsEas: false, supportsSimlock: true).contains { $0.badge == "Simlock" })
        #expect(!DeviceSourcesLogic.rows([member(true)], supportsEas: false, supportsSimlock: false).contains { $0.badge == "Simlock" })
    }

    static func editorDialog() -> DialogView {
        let c = context()
        c.scope = SettingsScopeState(environments: [
            SettingsScopeEnvironment(id: "a", label: "Studio Mac", settings: ServerSettingsValues(.object(["simlockDeviceHosts": .array([host])]))),
            SettingsScopeEnvironment(id: "b", label: "Build box", settings: ServerSettingsValues(.object(["simlockDeviceHosts": .array([])]))),
        ], primaryId: "a")
        let editor = SimlockHostEditor(context: c, original: host)
        editor.form.url.text = "gw.example"
        editor.form.url.onChange?("gw.example")
        return editor.dialog
    }

    /// Pictures of the editor, default theme. Opt in with `CANDY_MCP_SHOTS`.
    @Test func renderShots() throws {
        guard let out = ProcessInfo.processInfo.environment["CANDY_MCP_SHOTS"] else { return }
        let dir = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let appearance = NSApp?.appearance
        defer { NSApp?.appearance = appearance }
        for dark in [false, true] {
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let dialog = Self.editorDialog()
            dialog.frame = NSRect(x: 0, y: 0, width: 512, height: 2000)
            dialog.layoutSubtreeIfNeeded()
            let size = NSSize(width: 512, height: dialog.height(forWidth: 512).rounded(.up))
            try Snapshot.writePNG(RedesignBaselineTests.image(dialog, size: size, dark: dark),
                                  to: dir.appendingPathComponent("simlock-editor.default.\(dark ? "dark" : "light").png"))
        }
    }
}
