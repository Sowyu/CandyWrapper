import AppKit
import Foundation
import Testing
import T3Protocol
import T3Store
@testable import Features

/// M9 task providers: provider update one-click (ProviderUpdateLaunchNotification.logic.ts), the browser device
/// toolbar's viewport math (browserViewportLayout.ts, browserDefaults.ts), the account badge
/// (providerInstanceDisplay.ts) and the Open in editor marks.
@MainActor
struct ProvidersGapsTests {
    private func outdated(_ id: String, driver: String = "codex", command: String? = "npm i -g codex", canUpdate: Bool = true) -> ServerProvider {
        var p = ServerProvider(instanceId: .init(id), driver: driver)
        p.latestVersion = "1.2"
        var advisory: [String: JSONValue] = ["status": .string("behind_latest"), "latestVersion": .string("1.2"), "canUpdate": .bool(canUpdate)]
        advisory["updateCommand"] = command.map(JSONValue.string) ?? .null
        p.versionAdvisory = .object(advisory)
        return p
    }

    @Test func oneClickNeedsOneSharedCommand() {
        let a = outdated("codex"), b = outdated("codex_work")
        #expect(ProviderUpdateCandidates.canOneClick(a, among: [a, b]))
        let other = outdated("codex_work", command: "brew upgrade codex")
        #expect(!ProviderUpdateCandidates.canOneClick(a, among: [a, other]))
        let manual = outdated("codex", canUpdate: false)
        #expect(!ProviderUpdateCandidates.canOneClick(manual, among: [manual]))
        var running = a
        running.updateState = .init(status: "running", finishedAt: nil, message: nil)
        #expect(!ProviderUpdateCandidates.canOneClick(running, among: [running]))
    }

    /// Antigravity's health check can't see the Google sign-in: a neutral status without a dot (#18623, providerStatus.ts:27-79).
    @Test func antigravitySignInNotChecked() {
        var p = ServerProvider(instanceId: .init("antigravity"), driver: "antigravity")
        p.status = .warning
        p.auth = .object(["status": .string("unknown"), "type": .string("oauth-personal")])
        #expect(ProvidersLogic.summary(p).headline == "Installed · Sign-in not checked")
        #expect(ProvidersLogic.statusKey(p) == "neutral")
        p.auth = .object(["status": .string("unknown"), "type": .string("api-key")])
        #expect(ProvidersLogic.summary(p).headline == "Needs attention")
        #expect(ProvidersLogic.statusKey(p) == "warning")
    }

    /// A provider's first check reports installed false with unknown auth: Checking, not Not found (6360, #58182).
    @Test func firstCheckSaysChecking() {
        var p = ServerProvider(instanceId: .init("codex"), driver: "codex", installed: false, status: .warning)
        p.auth = .object(["status": .string("unknown")])
        #expect(ProvidersLogic.summary(p).headline == "Checking provider status")
        p.status = .error
        #expect(ProvidersLogic.summary(p).headline == "Not found")
    }

    /// #40494: Antigravity lists only the fields its sign-in method uses, plus any field that still holds a value.
    @Test func antigravityFieldsFollowTheSignInMethod() {
        let keys = { (config: JSONValue?) in ProvidersLogic.fields("antigravity", config: config).map(\.key) }
        #expect(keys(.object([:])) == ["authMethod", "binaryPath"])
        #expect(keys(.object(["authMethod": .string("gemini-api-key")])) == ["authMethod", "apiKey", "binaryPath"])
        #expect(keys(.object(["authMethod": .string("agent-platform")])) == ["authMethod", "apiKey", "gcpProject", "gcpLocation", "binaryPath"])
        #expect(keys(.object(["authMethod": .string("oauth-business")])) == ["authMethod", "gcpProject", "gcpLocation", "binaryPath"])
        #expect(keys(.object(["gcpLocation": .string("eu")])) == ["authMethod", "gcpLocation", "binaryPath"])
    }

    /// #31637: hiding or showing one model keeps it in its group; the list regroups only after a bulk toggle.
    @Test func toggledModelKeepsItsPlacement() {
        let live = ["a", "b", "c"].map { ServerProviderModel(slug: $0, name: $0) }
        let placed = ProvidersLogic.placedHidden(["b"], held: ["b": false, "c": true])
        #expect(placed == ["c"])
        let order = ProvidersLogic.displayModels(live: live, custom: [], favorites: [], hidden: placed, order: []).map(\.slug)
        #expect(order == ["a", "b", "c"])
        #expect(ProvidersLogic.placedHidden(["b"], held: [:]) == ["b"])
    }

    @Test func viewportMathFollowsT3() {
        // `resolveResponsiveBrowserViewportSize` for an 800 by 600 panel: minus the rails and the toolbar.
        #expect(BrowserViewport.toggleOn(defaultViewport: BrowserViewport.fill, panel: CGSize(width: 800, height: 600), zoom: 1)
                == BrowserViewport.freeform(.init(width: 780, height: 552)))
        #expect(BrowserViewport.toggleOn(defaultViewport: nil, panel: nil, zoom: 1) == BrowserViewport.freeform(.init(width: 1024, height: 768)))
        let preset = BrowserViewport.preset("iphone-se")!
        #expect(BrowserViewport.toggleOn(defaultViewport: preset, panel: CGSize(width: 800, height: 600), zoom: 1) == preset)
        // Small panels clamp to the 240 minimum; the lock keeps the ratio.
        #expect(BrowserViewport.resize((100, 100), dx: 0, dy: 0) == .init(width: 240, height: 240))
        #expect(BrowserViewport.resize((400, 300), dx: 400, dy: 0, east: true, aspectRatio: 4.0 / 3) == .init(width: 800, height: 600))
        #expect(BrowserViewport.isValid(width: 3840, height: 2160) && !BrowserViewport.isValid(width: 3840, height: 2161))
        #expect(BrowserViewport.selectedPreset(preset) == "iphone-se" && BrowserViewport.selectedPreset(BrowserViewport.freeform(.init(width: 300, height: 300))) == nil)
    }

    @Test func badgeInitialsAndVisibility() {
        #expect(ProviderIcon.initials("Codex") == "CO")
        #expect(ProviderIcon.initials("codex_work laptop") == "CW")
        // providerInstanceDisplay.test.ts:16-26 at 3814.
        #expect(ProviderIcon.initials("Codex (hub)") == "CH")
        #expect(ProviderIcon.initials("work_codex") == "WC")
        #expect(ProviderIcon.initials("Theo's Codex") == "TC")
        #expect(ProviderIcon.initials("Codex 'hub'") == "CH")
        #expect(ProviderIcon.initials("\u{2018}hub\u{2019}") == "HU")
        #expect(ProviderIcon.initials("(hub)") == "HU")
        #expect(ProviderIcon.initials("😀 Work") == "😀W")
        #expect(ProviderIcon.initials("😀") == "😀")
        // providerInstanceDisplay.ts at 6347: camel humps split a single word, keycap marks drop.
        #expect(ProviderIcon.initials("ClaudeProx") == "CP")
        #expect(ProviderIcon.initials("ClaudeProx Work") == "CW")
        #expect(ProviderIcon.initials("#\u{FE0F}\u{20E3} Work") == "W")
        // providerInstances.test.ts at 6347 (#57154): same-logo siblings drop the words they share.
        func acp(_ id: String, _ name: String) -> ServerProvider {
            var p = ServerProvider(instanceId: .init(id), driver: "acpRegistry"); p.displayName = name; p.enabled = true; return p
        }
        let pair = ProviderCatalog([acp("acp_owen", "Job Harness · Owen"), acp("acp_angel", "Job Harness · Angel")]).entries
        #expect(pair.map { ProviderBadge.initials($0, in: pair) } == ["OW", "AN"])
        let four = ProviderCatalog([acp("acp_job_owen", "Job Harness · Owen"), acp("acp_job_angel", "Job Harness · Angel"),
                                    acp("acp_build_owen", "Build Harness · Owen"), acp("acp_build_angel", "Build Harness · Angel")]).entries
        #expect(four.map { ProviderBadge.initials($0, in: four) } == ["OW", "AN", "BO", "BA"])
        var accented = ServerProvider(instanceId: .init("claudeAgent"), driver: "claudeAgent")
        accented.accentColor = "#2563eb"
        let plain = ServerProvider(instanceId: .init("codex"), driver: "codex")
        let catalog = ProviderCatalog([accented, plain])
        #expect(ProviderBadge.shows(catalog.entries[0], in: catalog))
        #expect(!ProviderBadge.shows(catalog.entries[1], in: catalog))
        accented.accentColor = "blue"
        #expect(ProviderBadge.accent(ProviderCatalog([accented]).entries[0]) == nil)
    }

    @Test func editorMarksRender() {
        for id in ["vscode", "vscode-insiders", "vscodium", "antigravity", "idea", "webstorm"] {
            #expect(OpenInEditors.image(id) != nil, "\(id)")
        }
        #expect(OpenInEditors.image("cursor") == nil)
    }
}
