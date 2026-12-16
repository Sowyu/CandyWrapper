import AppKit
import Foundation
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// The 6316 pieces the first catch-up builds left out.
@MainActor
@Suite(.serialized) struct Leftovers6316Tests {
    /// Draws `make()` in Redesign against `design/redesign-baseline` in light and dark (record with
    /// CANDY_RECORD_REDESIGN_BASELINE=1); with CANDY_THREAD_SHOTS set, the default look goes to that folder too.
    static func render(_ name: String, size: NSSize, redesignBaseline: Bool = true, _ make: () -> NSView) throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, appearance = NSApp?.appearance
        defer { ThemeRuntime.apply(previous); FontRuntime.apply(fonts); Motion.reducedOverride = motion; NSApp?.appearance = appearance }
        Motion.reducedOverride = true
        let env = ProcessInfo.processInfo.environment
        let record = env["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        let shots = env["CANDY_THREAD_SHOTS"].map { URL(fileURLWithPath: $0) }
        if let shots { try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: RedesignBaselineTests.output, withIntermediateDirectories: true)
        for redesign in shots == nil ? [true] : [true, false] {
            FontRuntime.apply(.init())
            if redesign {
                var input = ThemeRuntimeInput(
                    light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
                    dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
                input.ditherLight = true; input.ditherDark = true; input.ditherGradientAnimates = false
                ThemeRuntime.apply(input)
            } else {
                ThemeRuntime.apply(ThemeRuntimeInput())
            }
            for dark in [false, true] {
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let base = "\(name).\(dark ? "dark" : "light")"
                let ours = RedesignBaselineTests.image(make(), size: size, dark: dark)
                if let shots { try Snapshot.writePNG(ours, to: shots.appendingPathComponent((redesign ? "redesign-" : "default-") + base + ".png")) }
                guard redesign, redesignBaseline else { continue }
                let url = RedesignBaselineTests.directory.appendingPathComponent(base + ".png")
                if record { try Snapshot.writePNG(ours, to: url); continue }
                guard FileManager.default.fileExists(atPath: url.path) else { Issue.record("Missing Redesign baseline: \(url.path)"); continue }
                let reference = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                try RedesignBaselineTests.compare(reference, ours, name: base)
            }
        }
    }

    /// "Waiting on you": the banner's user-exclamation in the info color (default), the indicator's info tint (Redesign).
    @Test func waitingOnYouRenders() throws {
        try Self.render("composer-waiting-on-you", size: NSSize(width: 420, height: 80)) {
            let host = DSView(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
            let banner = ComposerNoticeBannerView()
            var content = ComposerNoticeBannerView.Content(variant: .neutral, icon: .userRound, title: "Waiting on you",
                                                           description: "Sign in to GitHub", actions: ["Stop"])
            content.iconDefinition = .userExclamation
            content.iconTint = \.infoForeground
            banner.apply(content)
            banner.frame = NSRect(x: 8, y: 8, width: 404, height: 32)
            let indicator = DitherWaitingView()
            indicator.configure(title: "Waiting on you", waiting: true, header: "Waiting on you", links: [], stop: nil)
            indicator.waitsOnUser = true
            indicator.frame = NSRect(x: 8, y: 46, width: indicator.width(showingLabel: true), height: 28)
            host.addSubview(banner)
            host.addSubview(indicator)
            return host
        }
    }

    static func run(_ status: String, started: Bool, preparation: String?) -> Run {
        let prep = preparation.map { #","workspacePreparation":{"type":"\#($0)"}"# } ?? ""
        let json = #"{"id":"run-1","threadId":"thread-1","ordinal":1,"status":"\#(status)","requestedAt":"2026-12-01T10:00:00Z","startedAt":\#(started ? #""2026-12-01T10:00:01Z""# : "null")\#(prep)}"#
        return try! JSONDecoder().decode(Run.self, from: Data(json.utf8))
    }

    static func preparing(_ status: String, input: String = "Preparing workspace") -> TurnItem {
        ThreadRows6316RenderTests.item(#"{"id":"prep","type":"command_execution","runId":"run-1","status":"\#(status)","input":"\#(input)"}"#).item
    }

    /// TimelinePendingApprovalRow.tsx:50-80: what fits stays on one line, the rest drops in order.
    @Test func approvalHeaderWraps() {
        let lines: (CGFloat) -> CGFloat = { $0 < 100 ? 40 : 20 }
        let wide = PendingApprovalInlineView.header(width: 600, titleWidth: 120, titleHeight: lines, appWidth: 80, whyWidth: 150)
        #expect(wide.height == 20)
        #expect(wide.app == NSRect(x: 152, y: 1, width: 80, height: 20))
        #expect(wide.why.minX == 450 && wide.why.minY == 2)
        // The question no longer fits beside the names: it drops under them, right aligned.
        let mid = PendingApprovalInlineView.header(width: 300, titleWidth: 120, titleHeight: lines, appWidth: 80, whyWidth: 150)
        #expect(mid.why.minY == 24 && mid.why.maxX == 300)
        #expect(mid.app.minY == 1 && mid.height == 40)
        // The app name drops under the title, the title wraps.
        let narrow = PendingApprovalInlineView.header(width: 110, titleWidth: 120, titleHeight: lines, appWidth: 80, whyWidth: nil)
        #expect(narrow.title.height == 40 && narrow.title.width == 86)
        #expect(narrow.app.minX == 24 && narrow.app.width == 80)
        #expect(narrow.height == 58)
    }

    /// `flex-wrap justify-end gap-2`.
    @Test func approvalButtonsWrap() {
        #expect(PendingApprovalInlineView.buttonRows([80, 90, 28], width: 300) == [[0, 1, 2]])
        #expect(PendingApprovalInlineView.buttonRows([140, 150, 28], width: 280) == [[0], [1, 2]])
        #expect(PendingApprovalInlineView.buttonRows([300, 28], width: 200) == [[0], [1]])
    }

    // MARK: Thread details (P23)

    static let steps = [ThreadTaskStep(text: "Read the config", status: "completed", durationMs: 4000),
                        ThreadTaskStep(text: "Write the loader", status: "running"),
                        ThreadTaskStep(text: "Run the tests", status: "pending")]

    /// ThreadDetailsTasks.tsx: folded keeps the running step, else the first pending one, else "All done".
    @Test func tasksFoldToTheCurrentStep() {
        #expect(ThreadDetailsTasksSectionView.shown(Self.steps, expanded: false) == [Self.steps[1]])
        #expect(ThreadDetailsTasksSectionView.shown(Self.steps, expanded: true) == Self.steps)
        let pending = [Self.steps[0], Self.steps[2]]
        #expect(ThreadDetailsTasksSectionView.shown(pending, expanded: false) == [Self.steps[2]])
        #expect(ThreadDetailsTasksSectionView.shown([Self.steps[0]], expanded: false) == nil)
    }

    /// ThreadDetailsMachineLoad.tsx:180-250 and .logic.ts:46-109.
    @Test func machineLoadRows() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"sampledAt":1,"cpuUtilization":0.426,"cpuCount":10,"availableMemoryBytes":4294967296,"totalMemoryBytes":17179869184,"disks":[{"mount":"/","freeBytes":100,"totalBytes":400},{"mount":"/Volumes/X","freeBytes":0,"totalBytes":0}]}"#.utf8))
        let s = try #require(HostResourcesSnapshot(json))
        // No T3 volume: the local disks together, the empty one skipped.
        #expect(s.primaryDisk?.usedPercent == 75)
        let rows = ThreadDetailsMachineLoad.rows(s, pressure: nil)
        #expect(rows.map(\.label) == ["CPU", "Memory", "Disk"])
        #expect(rows[0].value == "43%" && rows[0].tooltip == ["10 CPUs"] && rows[0].tone == nil)
        #expect(rows[1].value == "12.0 GB / 16.0 GB" && rows[1].fill == 75 && rows[1].tooltip == ["4.00 GB available"])
        // T3's own volume wins over the disk list.
        var t3 = s
        t3.diskFreeBytes = 50; t3.diskTotalBytes = 100
        #expect(t3.primaryDisk?.usedPercent == 50)
        // A 5258 server sends no disks: no Disk row; an unknown CPU reads Unavailable.
        let old = try #require(HostResourcesSnapshot(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"sampledAt":1,"cpuUtilization":null,"cpuCount":1,"availableMemoryBytes":1,"totalMemoryBytes":2}"#.utf8))))
        let oldRows = ThreadDetailsMachineLoad.rows(old, pressure: nil)
        #expect(oldRows.map(\.label) == ["CPU", "Memory"] && oldRows[0].value == "Unavailable" && oldRows[0].fill == nil)
    }

    /// ThreadDetailsUsage.tsx:188-190: the weekly window alone, else all, or two and "+N" past three.
    @Test func usageGroupSummary() {
        func row(_ label: String, weekly: Bool = false) -> ThreadDetailsUsageRow {
            var r = ThreadDetailsUsageRow(label: label, fill: 50, tone: nil, value: "50%", tooltip: [])
            r.weekly = weekly
            return r
        }
        let weekly = ThreadDetailsUsageSectionView.summary([row("5h"), row("Weekly", weekly: true)])
        #expect(weekly.shown.map(\.label) == ["Weekly"] && weekly.overflow == 0)
        let many = ThreadDetailsUsageSectionView.summary([row("a"), row("b"), row("c"), row("d")])
        #expect(many.shown.map(\.label) == ["a", "b"] && many.overflow == 2)
        let few = ThreadDetailsUsageSectionView.summary([row("a"), row("b"), row("c")])
        #expect(few.shown.count == 3 && few.overflow == 0)
    }

    /// The card with the three new items on: tasks, a folded usage group and machine load.
    @Test func detailsSectionsRender() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: ThreadDetailsUsageSectionView.collapsedKey)
        defer { defaults.set(saved, forKey: ThreadDetailsUsageSectionView.collapsedKey) }
        defaults.removeObject(forKey: ThreadDetailsUsageSectionView.collapsedKey)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"sampledAt":1,"cpuUtilization":0.42,"cpuCount":10,"availableMemoryBytes":4294967296,"totalMemoryBytes":17179869184,"diskFreeBytes":107374182400,"diskTotalBytes":536870912000}"#.utf8))
        let snapshot = try #require(HostResourcesSnapshot(json))
        try Self.render("thread-details-6316-sections", size: NSSize(width: 320, height: 300)) {
            let host = DSView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
            let tasks = ThreadDetailsTasksSectionView()
            tasks.steps = Self.steps
            tasks.separated = false
            let usage = ThreadDetailsUsageSectionView()
            var five = ThreadDetailsUsageRow(label: "5h", fill: 64, tone: nil, value: "64%", tooltip: [])
            five.weekly = false
            var week = ThreadDetailsUsageRow(label: "Weekly", fill: 18, tone: .warning, value: "18%", tooltip: [])
            week.weekly = true
            usage.rows = [five, week]
            usage.group = .init(key: "test|codex", driver: "codex", label: "Codex")
            let load = ThreadDetailsUsageSectionView()
            load.rows = ThreadDetailsMachineLoad.rows(snapshot, pressure: nil)
            var y: CGFloat = 0
            for (v, h) in [(tasks as NSView, tasks.preferredHeight(forWidth: 320)), (usage, usage.preferredHeight), (load, load.preferredHeight)] {
                v.frame = NSRect(x: 0, y: y, width: 320, height: h)
                host.addSubview(v)
                y += h
            }
            return host
        }
    }

    /// turnItemPresentation.ts:32-69 at 6316, the interrupted case.
    @Test func interruptedPreparationRetries() {
        let id = RunId("run-1")
        let ok = Self.run("interrupted", started: false, preparation: "worktree")
        #expect(ThreadViewModel.interruptedPreparationRetryable(id, runs: [ok], items: [Self.preparing("interrupted")]))
        // The run started, prepared a local checkout, or recorded no preparation (a 5258 server): no Retry.
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [Self.run("interrupted", started: true, preparation: "worktree")], items: [Self.preparing("interrupted")]))
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [Self.run("interrupted", started: false, preparation: "local")], items: [Self.preparing("interrupted")]))
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [Self.run("interrupted", started: false, preparation: nil)], items: [Self.preparing("interrupted")]))
        // The preparation command has to be the interrupted one.
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [ok], items: [Self.preparing("completed")]))
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [ok], items: [Self.preparing("interrupted", input: "npm test")]))
        #expect(!ThreadViewModel.interruptedPreparationRetryable(id, runs: [Self.run("failed", started: false, preparation: "worktree")], items: [Self.preparing("interrupted")]))
    }
}
