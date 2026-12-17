import AppKit
import Testing
import DesignSystem
import T3Protocol
@testable import Features

/// The 6316 rules for Settings > Worktrees, Providers, Source control and Tools.
@MainActor
struct Settings6316PagesTests {
    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var out: [T] = []
        func walk(_ v: NSView) { if let t = v as? T { out.append(t) }; v.subviews.forEach(walk) }
        walk(view)
        return out
    }

    /// WorktreesSettings.tsx:58-72: one Creation card holds the location, Start from remote and the Advanced fold.
    @Test func worktreesShowOneCreationCard() {
        let page = ConcernSettingsView(context: SettingsPageContext(), section: .worktrees)
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 900)
        page.layoutSubtreeIfNeeded()
        let folds = Self.find(SettingsAdvancedRows.self, in: page)
        #expect(folds.count == 1)
        let card = folds.first.flatMap { fold in Self.find(SettingsGroupView.self, in: page).first { $0.rows.contains { $0 === fold } } }
        let shown = card?.rows.filter { row in card?.rowFilter?(row) != false } ?? []
        #expect(shown.count == 3)
        #expect(shown.last === folds.first)
    }

    /// settings.ts:2031-2035 at 6316: fx and Kiro start off until the user turns them on.
    @Test func fxAndKiroStartDisabled() {
        #expect(!ProjectSettings.providerInstanceEnabled(.object(["driver": .string("fx")])))
        #expect(!ProjectSettings.providerInstanceEnabled(.object(["driver": .string("kiro")])))
        #expect(ProjectSettings.providerInstanceEnabled(.object(["driver": .string("codex")])))
        #expect(ProjectSettings.providerInstanceEnabled(.object(["driver": .string("fx"), "enabled": .bool(true)])))
    }

    /// ProviderSetupSection.tsx:163-317.
    @Test func providerSetupCopy() {
        #expect(ProviderSetupRows.statusMessage(install: nil, installed: false, customBinary: false, enabled: true, name: "Codex") == "Checking Codex.")
        #expect(ProviderSetupRows.statusMessage(install: .object(["phase": .string("idle")]), installed: false, customBinary: false, enabled: true, name: "Codex")
            == "Not installed.")
        #expect(ProviderSetupRows.statusMessage(install: .object(["phase": .string("downloading"), "downloadedBytes": .number(1_500_000), "totalBytes": .number(3_000_000)]),
                                                installed: false, customBinary: false, enabled: true, name: "Codex")
            == "Downloading 1.5 MB of 3.0 MB.")
        var codex = ServerProvider(instanceId: .init(rawValue: "codex"), driver: "codex")
        codex.setup = .object(["canInstall": .bool(true)])
        #expect(ProviderSetupRows.installTitle(install: .object(["phase": .string("idle")]), provider: codex, installed: false, customBinary: false,
                                               managedRuntime: false, name: "Codex") == "Install Codex")
        #expect(ProviderSetupRows.installTitle(install: .object(["phase": .string("failed")]), provider: codex, installed: false, customBinary: false,
                                               managedRuntime: false, name: "Codex") == "Retry installation")
        #expect(ProviderSetupRows.installTitle(install: nil, provider: codex, installed: false, customBinary: true,
                                               managedRuntime: false, name: "Codex") == nil)
    }

    /// `isSourceControlProviderOffered`: GitHub is offered until turned off, the others until turned on.
    @Test func sourceControlOfferedDefaults() {
        #expect(SourceControlSettingsView.isOffered(nil, kind: "github"))
        #expect(!SourceControlSettingsView.isOffered(nil, kind: "gitlab"))
        #expect(!SourceControlSettingsView.isOffered(.object(["github": .bool(false)]), kind: "github"))
        #expect(SourceControlSettingsView.isOffered(.object(["gitlab": .bool(true)]), kind: "gitlab"))
    }

    /// Icons.tsx:81-128: every Jujutsu path parses, so the mark draws whole.
    @Test func jujutsuMarkParses() {
        #expect(JujutsuMarkView.paths.count == JujutsuMarkView.half.count)
    }

    /// `AGENT_GRID`: four columns from 42rem, stacked below it.
    @Test func agentTableColumns() {
        #expect(McpAgentTableView.columns(width: 671, action: 40) == nil)
        let c = McpAgentTableView.columns(width: 800, action: 40)
        #expect(c?.address == 240)
        #expect(c?.fromWidth == 184)
        #expect(c.map { $0.action + $0.actionWidth } == 784)
        // A narrow table gives the From column its 9rem floor first.
        #expect(McpAgentTableView.columns(width: 672, action: 300)?.fromWidth == 144)
    }

    /// `TOOLS_GRID_ACTIONS`: the note and the actions end the row, and a reader without actions gets no column for them.
    @Test func serverTableColumns() {
        #expect(McpServerTableView.columns(width: 671, note: 80, action: 60) == nil)
        #expect(McpServerTableView.columns(width: 800, note: 80, action: 60)?.note == 628)
        #expect(McpServerTableView.columns(width: 800, note: 80, action: nil)?.note == 704)
    }

    /// A row is 42pt with its border, and a server right under its group's heading has none.
    @Test func serverTableHeights() {
        func server(_ name: String) -> McpServerRowView { McpServerRowView(McpGatewayServer(name: name, summary: "https://a.example", signIn: .noSignIn)) }
        #expect(McpServerTableView(rows: [server("a"), server("b")]).height(forWidth: 800) == 117) // 33 + 42 + 42
        #expect(McpServerTableView(rows: [McpServerGroupHeading("Ready"), server("a"), server("b")]).height(forWidth: 800) == 147) // 33 + 30 + 42 + 42
        #expect(McpServerTableView(rows: [server("a"), server("b")]).height(forWidth: 500) == 117) // 58 + 59
    }
}
