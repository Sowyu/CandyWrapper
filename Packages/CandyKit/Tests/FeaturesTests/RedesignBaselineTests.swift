import AppKit
import Testing
@testable import DesignSystem
@testable import T3Protocol
import T3Store
@testable import Features

/// No suspension between pinning and drawing. Scope constructor colors independently of AppKit's ambient drawing appearance.
@MainActor
struct RedesignBaselineTests {
    static let now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
    static let directory = SidebarFidelityTests.repo.appendingPathComponent("design/redesign-baseline")
    static let output = FileManager.default.temporaryDirectory.appendingPathComponent("redesign-baseline-\(getpid())")

    @Test func exactPixels() throws {
        let previous = ThemeRuntime.input, fonts = FontRuntime.input
        let motion = Motion.reducedOverride, duration = SettingsPanelMotion.durationMs
        let appearance = NSApp?.appearance
        defer {
            ThemeRuntime.apply(previous); FontRuntime.apply(fonts)
            Motion.reducedOverride = motion; SettingsPanelMotion.durationMs = duration
            NSApp?.appearance = appearance
        }
        let record = ProcessInfo.processInfo.environment["CANDY_RECORD_REDESIGN_BASELINE"] == "1"
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: Self.output, withIntermediateDirectories: true)
        var count = 0
        for dark in [false, true] {
            var input = ThemeRuntimeInput(
                light: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .light)!),
                dark: ThemeRuntimeHalf(colors: ThemeDefinition.dither.colors(for: .dark)!))
            // Gradient held at its first frame, as Animate background off draws it.
            input.ditherLight = true; input.ditherDark = true; input.ditherGradientAnimates = false
            ThemeRuntime.apply(input); FontRuntime.apply(.init())
            Motion.reducedOverride = true; SettingsPanelMotion.durationMs = 0
            NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            #expect(ThemeRuntime.isDither(dark: dark))
            func capture(_ name: String, _ view: NSView, _ size: NSSize) throws {
                let base = "\(name).\(dark ? "dark" : "light")"
                let ours = Self.image(view, size: size, dark: dark)
                let url = Self.directory.appendingPathComponent(base + ".png")
                count += 1
                if record { try Snapshot.writePNG(ours, to: url); return }
                guard FileManager.default.fileExists(atPath: url.path) else {
                    Issue.record("Missing Redesign baseline: \(url.path)"); return
                }
                let reference = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
                try Self.compare(reference, ours, name: base)
            }
            // A wide table in a narrow thread: short values stay whole, the table scrolls inside its card, and Copy keeps
            // its place in the header row over the header text, which fades out under it.
            let narrowTable = MarkdownView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
            narrowTable.messageID = "baseline-narrow-table"
            narrowTable.setMarkdown("| Test | Cases | Result | Time | Notes |\n|---|---|---|---|---|\n"
                + "| test_c_to_f | 4 (0, 100, -40, 37) | ok | 0.001s | converts and checks the round trip |\n"
                + "| test_kmh_to_mph | 3 (0, 10, 100) | ok | 0.002s | rounds to two places |")
            try capture("table-narrow", narrowTable, NSSize(width: 360, height: 240))
            // A settled reply's Markdown fence with its preview toggle, as source and rendered (6316 #43101).
            for rendered in [false, true] {
                let fence = MarkdownView(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
                fence.messageID = "baseline-markdown-fence"
                fence.previewsMarkdownFences = true
                fence.setMarkdown("The README:\n\n```markdown\n# Upload queue\n\nRetries keep their **place**.\n\n- one\n- two\n```")
                if rendered { fence.toggleRenderedMarkdown(0) }
                try capture(rendered ? "markdown-fence-rendered" : "markdown-fence-source", fence, NSSize(width: 480, height: 260))
            }
            // A raw HTML `details` in a reply, closed and opened (6316 MarkdownDetails.tsx).
            for open in [false, true] {
                let details = MarkdownView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
                details.messageID = "baseline-details"
                details.setMarkdown("Before.\n\n<details>\n<summary>Build <b>log</b></summary>\n\nRetries keep their **place**.\n\n- one\n- two\n\n</details>\n\nAfter.")
                if open { _ = details.followInternalLink(URL(string: "candy-details:\(MarkdownLayout.detailsKey(root: 1, ordinal: 0))")!) }
                try capture(open ? "markdown-details-open" : "markdown-details-closed", details, NSSize(width: 480, height: 200))
            }
            // Footnote calls and their section (6316 index.css:2344-2370).
            let footnotes = MarkdownView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
            footnotes.messageID = "baseline-footnotes"
            footnotes.setMarkdown("Retries keep their place[^1] and back off[^b].\n\n[^1]: Within the same queue.\n[^b]: Up to **30 s**, see the log.")
            try capture("markdown-footnotes", footnotes, NSSize(width: 480, height: 200))
            // A file read's lines in the work row inspector (6316 #49341).
            let read = FileReadResultView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
            read.shownPath = "src/upload/queue.ts"
            read.excerpt = FileReadExcerpt(path: "/repo/src/upload/queue.ts", startLine: 10,
                                           lines: ["export function retry(job: Job) {", "  // keeps its place", "  return queue.push(job)", "}"],
                                           note: "Showing lines 10-13 of 80.")
            try capture("file-read-result", read, NSSize(width: 480, height: FileReadResultView.height(read.excerpt!, width: 480)))
            let panelSize = NSSize(width: 844, height: 780)
            for mode in ["empty", "typing", "queued", "queued-attachments", "approval", "question", "attachments", "compact", "compact-legacy"] {
                let panel = ComposerFidelityTests.panel(width: 844, dark: dark)
                panel.timeline.context.now = { Self.now }
                if mode == "empty" {
                    panel.setDraft(projectTitle: "demo-repo")
                } else {
                    panel.setProjection(try ThreadPreview.projection(titled: ThreadPreview.markdownThread), projectTitle: "demo-repo", workspaceRoot: nil)
                    panel.layoutSubtreeIfNeeded(); panel.timeline.scroll(toFraction: 1)
                }
                let pickers = try PickersFidelityTests.pickers()
                panel.composer.footerControls = [pickers.controlsView]
                if mode == "typing" { panel.composer.text = "Refactor the upload queue so retries keep their place" }
                if mode == "queued" {
                    // T3's queue at the end of the timeline (the user, 2026-11-21), the second message being edited.
                    panel.composer.runState = .init(activeRunId: RunId("run"), running: true)
                    panel.queue.state = .init(items: [
                        .init(runId: RunId("q1"), messageId: nil, text: "second queued message"),
                        .init(runId: RunId("q2"), messageId: nil, text: "third queued message")],
                        activeRunId: RunId("run"), canReorder: true, canPromoteToSteer: true)
                    panel.queue.editingRunId = RunId("q2")
                    panel.layoutSubtreeIfNeeded(); panel.timeline.scroll(toFraction: 1)
                }
                if mode == "queued-attachments" {
                    // A queued message with a picture, being edited. Offscreen the picture never loads, so the tile
                    // shows its fallback glyph.
                    var message = ChatMessage(id: MessageId("m1"), role: .user, text: "Check this screenshot and the log", runId: RunId("q1"),
                                              createdAt: T3Timestamp("2026-10-28T11:58:00Z"))
                    message.attachments = [.object(["type": .string("image"), "id": .string("img1"), "name": .string("screenshot.png")])]
                    panel.composer.runState = .init(activeRunId: RunId("run"), running: true)
                    panel.queue.state = .init(items: [
                        .init(runId: RunId("q1"), messageId: message.id, text: message.text, message: message),
                        .init(runId: RunId("q2"), messageId: nil, text: "then run the tests")],
                        activeRunId: RunId("run"), canReorder: true, canPromoteToSteer: true)
                    panel.queue.editingRunId = RunId("q1")
                    panel.layoutSubtreeIfNeeded(); panel.timeline.scroll(toFraction: 1)
                }
                if mode == "approval" || mode == "question" {
                    if mode == "approval" {
                        panel.approvalPanel.configure(PendingApproval(requestId: "r", requestKind: .fileChange, createdAt: nil,
                            detail: "approval-demo.txt", appName: nil, options: nil, canRespond: true), pendingCount: 1, threadId: "t")
                        panel.drawer = .approval
                        panel.composer.pending = .approval
                    } else {
                        panel.questionPanel.configure(PendingUserInput(requestId: "q", createdAt: nil,
                            questions: [PanelsFidelityTests.purpose, PanelsFidelityTests.language], responseCapability: "live", dismissible: false), threadId: "t")
                        panel.drawer = .question
                        // As `ComposerController.syncQuestion` does: the composer and the card get the same footer.
                        let footer = ComposerView.QuestionFooter(label: "Next question", compactLabel: "Next", enabled: false,
                            showsPrevious: false, responding: false, showsAttach: true)
                        panel.composer.pending = .question(footer)
                        panel.questionPanel.actions = footer
                    }
                }
                if mode == "attachments" {
                    // The attachment fidelity suite's tiles in the composer's own shelf, where the app draws them.
                    let shelf = ComposerAttachmentsFidelityTests.view("shelf", size: NSSize(width: 680, height: 100)) as! ComposerImageShelfView
                    panel.composer.imageTiles = shelf.tiles
                    panel.needsLayout = true
                    panel.layoutSubtreeIfNeeded(); panel.timeline.scroll(toFraction: 1)
                    let tiles = panel.composer.convert(panel.composer.imageShelf.frame, from: panel.composer.imageShelf.superview)
                    #expect(panel.composer.bounds.contains(tiles), "the tiles sit inside the composer card")
                }
                if mode.hasPrefix("compact") {
                    // A long thread's next send compacts first: the Compact toggle beside the round send button, or the
                    // old split button with Settings > Redesign > Legacy on.
                    panel.composer.text = "Continue with the refactor"
                    panel.composer.compactBeforeSendTokens = 412_000
                }
                try ComposerView.$legacyCompactSendOverride.withValue(mode == "compact-legacy") {
                    panel.needsLayout = true; panel.composer.needsLayout = true
                    try capture("composer-" + mode, panel, panelSize)
                }
                if mode == "approval" { #expect(!panel.approvalPanel.isHidden) }
                if mode == "question" { #expect(!panel.questionPanel.isHidden) }
                if mode == "queued" { #expect(panel.queue.superview != nil && !panel.queue.isHidden) }
            }
            for (name, title, fraction) in [("markdown-top", ThreadPreview.markdownThread, CGFloat(0)),
                                            ("code-bottom", ThreadPreview.markdownThread, 1),
                                            ("commands", ThreadPreview.commandsThread, 0)] {
                let panel = ComposerFidelityTests.panel(width: 844, dark: dark)
                panel.timeline.context.now = { Self.now }
                panel.setProjection(try ThreadPreview.projection(titled: title), projectTitle: "demo-repo", workspaceRoot: nil)
                panel.model.runShellCommand = { _ in }
                panel.layoutSubtreeIfNeeded(); panel.timeline.scroll(toFraction: fraction)
                try capture("thread-" + name, panel, panelSize)
            }
            // Math in Redesign's inks on its canvas: inline and display formulas, a matrix, cases and bad TeX in the error ink.
            let math = MarkdownView(frame: .zero)
            math.document = MarkdownDocument(parsing: ThreadPreview.mathReply, math: true)
            let mathCanvas = MarkdownFidelityTests.Canvas(frame: .zero)
            mathCanvas.addSubview(math)
            math.frame = NSRect(x: 16, y: 16, width: 640, height: math.height(forWidth: 640))
            try capture("markdown-math", mathCanvas, NSSize(width: 672, height: math.frame.height + 32))
            // The right panel card with its tab row beside the header pill, both under the window's tab band, as the app
            // lays them out: the pill in the band's strip, the thread below the band.
            let cardThread = ComposerFidelityTests.panel(width: 1200, dark: dark)
            cardThread.referenceViewportWidth = 1200
            cardThread.timeline.context.now = { Self.now }
            cardThread.setProjection(try ThreadPreview.projection(titled: ThreadPreview.markdownThread), projectTitle: "demo-repo", workspaceRoot: nil)
            let cardBand = DitherTabStripView()
            let cardHost = BandHost(band: cardBand, content: cardThread)
            cardBand.trailingAccessory = cardThread.header.pill
            cardThread.header.setThreadVisible(true)
            cardThread.mutatePanel { $0.open(.diff); $0.isOpen = true; return [] }
            try capture("thread-right-panel-diff", cardHost, NSSize(width: 1200, height: 780))
            #expect(cardThread.rightPanel.cardRow?.tabs.minY == 0)
            // The terminal drawer card split in two beside the right panel card. SwiftTerm's cells paint white offscreen, so
            // the panes show only their padding box and background, as in TerminalDrawerFidelityTests.
            let panes = ["term-1", "term-2"].map { id -> (id: String, surface: TerminalSurfaceView) in
                let surface = TerminalSurfaceView()
                surface.terminal.isHidden = true
                return (id, surface)
            }
            var terminals = TerminalDrawerState()
            terminals.newTerminal("term-1")
            terminals.split("term-2", direction: .horizontal)
            cardThread.terminalDrawer.show(panes, direction: .horizontal, activeId: "term-2",
                                           list: TerminalListModel.make(terminals, label: { TerminalLabels.label($0) }, closeShortcut: nil))
            cardThread.setTerminal(open: true, height: 260)
            try capture("thread-terminal-drawer", cardHost, NSSize(width: 1200, height: 780))
            cardThread.setTerminal(open: false, height: 260)
            let sidebar = SidebarContentView()
            sidebar.windowedMac = false; sidebar.stage = .nightly
            sidebar.now = { SidebarPreview.referenceNow }
            // The footer shows the Mac account's full name; the baselines were recorded as "mrm".
            sidebar.accountRow.set(name: "mrm", image: nil, initials: nil)
            sidebar.state = SidebarListState(activeThreadId: SidebarPreview.referenceActiveThread)
            sidebar.setSnapshot(SidebarPreview.referenceSnapshot(), animated: false)
            try capture("sidebar-many-threads", sidebar, NSSize(width: 280, height: 900))
            // Settings > Redesign > Sidebar rows: One line, at the default width and in a narrow sidebar.
            let oneLine = SidebarContentView()
            oneLine.windowedMac = false; oneLine.stage = .nightly
            oneLine.now = { SidebarPreview.referenceNow }
            oneLine.accountRow.set(name: "mrm", image: nil, initials: nil)
            var oneLineState = SidebarListState(activeThreadId: SidebarPreview.referenceActiveThread)
            oneLineState.redesignOneLineRows = true
            oneLine.state = oneLineState
            oneLine.setSnapshot(SidebarPreview.referenceSnapshot(), animated: false)
            try capture("sidebar-one-line", oneLine, NSSize(width: 280, height: 900))
            try capture("sidebar-one-line-narrow", oneLine, NSSize(width: 200, height: 900))
            // The inset panel (Settings > Redesign > Inset panel). Every other image records it off, the input's default:
            // here the window as the app lays it out, the sidebar beside one rounded card under its own top row.
            input.insetPanel = true
            ThemeRuntime.apply(input)
            func insetWindow(_ panel: ThreadPanelView) -> SidebarLayoutView {
                let defaults = UserDefaults(suiteName: "redesign-baseline-inset")!
                defaults.removePersistentDomain(forName: "redesign-baseline-inset")
                let list = SidebarContentView()
                list.windowedMac = false; list.stage = .nightly
                list.now = { SidebarPreview.referenceNow }
                list.accountRow.set(name: "mrm", image: nil, initials: nil)
                list.state = SidebarListState(activeThreadId: SidebarPreview.referenceActiveThread)
                list.setSnapshot(SidebarPreview.referenceSnapshot(), animated: false)
                let layout = SidebarLayoutView(sidebarContent: list, mainContent: panel, defaults: defaults, viewport: 1200)
                // Tabs off, the app's default (Settings > Labs).
                layout.tabStrip.showsTabs = false
                layout.tabStrip.trailingAccessory = panel.header.pill
                layout.tabStrip.leadingAccessory = panel.titlePill
                return layout
            }
            let insetSize = NSSize(width: 1200, height: 780)
            let insetDraft = ComposerFidelityTests.panel(width: 1200, dark: dark)
            insetDraft.setDraft(projectTitle: "demo-repo")
            insetDraft.composer.footerControls = [try PickersFidelityTests.pickers().controlsView]
            try capture("inset-new-thread", insetWindow(insetDraft), insetSize)
            // The new-thread page with a notice: a quiet control at the project row's right end, never a row above.
            let noticeDraft = ComposerFidelityTests.panel(width: 1200, dark: dark)
            noticeDraft.setDraft(projectTitle: "demo-repo")
            noticeDraft.composer.footerControls = [try PickersFidelityTests.pickers().controlsView]
            noticeDraft.deviceRow.configure(machine: "MacBook Pro", kind: "laptop", workspace: "Local", online: true)
            noticeDraft.showsDeviceRow = true
            noticeDraft.noticeBanner.apply(.init(variant: .neutral, icon: .download, title: "Server update available",
                                                 actions: ["Copy relaunch command"], dismissible: true, shortTitle: "Server update", actionIcons: [.copy]))
            noticeDraft.showsNoticeBanner = true
            try capture("inset-new-thread-notice", insetWindow(noticeDraft), insetSize)
            // The new-thread page's other states: typed, with attachments, two and three notices (one icon button with a
            // count), a long project name, and no project.
            // Stash joins the context row as a quiet control: alone, before a notice, and with a long name at 960pt.
            for state in ["typed", "attachments", "two-notices", "three-notices", "long-name", "no-project",
                          "stash", "stash-notice", "stash-long-name-960"] {
                let draft = ComposerFidelityTests.panel(width: state.hasSuffix("960") ? 960 : 1200, dark: dark)
                draft.setDraft(projectTitle: state.contains("long-name") ? "an-unusually-long-project-name-for-the-weather-service" : "demo-repo",
                               isScratch: state == "no-project")
                if state.hasPrefix("stash") {
                    draft.stashBadge.count = 2
                    draft.showsStashBadge = true
                }
                if state == "stash-notice" || state == "stash-long-name-960" {
                    draft.noticeBanner.apply(.init(variant: .neutral, icon: .download, title: "Server update available",
                                                   actions: ["Copy relaunch command"], dismissible: true, shortTitle: "Server update", actionIcons: [.copy]))
                    draft.showsNoticeBanner = true
                }
                draft.hero.offersScratch = true
                draft.composer.footerControls = [try PickersFidelityTests.pickers().controlsView]
                draft.deviceRow.configure(machine: "MacBook Pro", kind: "laptop", workspace: "Local", online: true)
                draft.showsDeviceRow = true
                if state == "typed" { draft.composer.text = "Add a --json flag to the forecast command and cover it with a test" }
                if state == "attachments" {
                    let shelf = ComposerAttachmentsFidelityTests.view("shelf", size: NSSize(width: 680, height: 100)) as! ComposerImageShelfView
                    draft.composer.imageTiles = shelf.tiles
                }
                if state == "three-notices" {
                    draft.noticeBanner.apply(.init(variant: .warning, icon: .triangleAlert, title: "Cloning demo-repo failed", dismissible: true))
                    draft.showsNoticeBanner = true
                }
                if state.hasSuffix("-notices") {
                    draft.serverUpdateNotice = ComposerServerUpdateNotice(status: .available(serverVersion: "0.1.10", clientVersion: "0.1.11"),
                                                                        action: "Copy relaunch command")
                    draft.lazyFallbackBanner.view.apply(.init(variant: .neutral, icon: .info, title: "Using Sonnet 5.5", dismissible: true))
                    draft.fallbackKey = "weekly"
                }
                try capture("inset-new-thread-" + state, insetWindow(draft), state.hasSuffix("960") ? NSSize(width: 960, height: 780) : insetSize)
            }
            let insetThread = ComposerFidelityTests.panel(width: 1200, dark: dark)
            insetThread.referenceViewportWidth = 1200
            insetThread.timeline.context.now = { Self.now }
            insetThread.setProjection(try ThreadPreview.projection(titled: ThreadPreview.markdownThread), projectTitle: "demo-repo", workspaceRoot: nil)
            insetThread.header.setThreadVisible(true)
            let insetHost = insetWindow(insetThread)
            try capture("inset-thread", insetHost, insetSize)
            insetThread.mutatePanel { $0.open(.diff); $0.isOpen = true; return [] }
            try capture("inset-thread-right-panel", insetHost, insetSize)
            insetThread.mutatePanel { $0.isOpen = false; return [] }
            insetThread.terminalDrawer.show(panes, direction: .horizontal, activeId: "term-2",
                                            list: TerminalListModel.make(terminals, label: { TerminalLabels.label($0) }, closeShortcut: nil))
            insetThread.setTerminal(open: true, height: 260)
            try capture("inset-thread-terminal-drawer", insetHost, insetSize)
            // A window too narrow for the thread's reading width beside the right panel: the panel opens as a sheet over
            // the whole thread instead of squeezing it.
            let narrowThread = ComposerFidelityTests.panel(width: 1040, dark: dark)
            narrowThread.referenceViewportWidth = 1040
            narrowThread.timeline.context.now = { Self.now }
            narrowThread.setProjection(try ThreadPreview.projection(titled: ThreadPreview.markdownThread), projectTitle: "demo-repo", workspaceRoot: nil)
            narrowThread.header.setThreadVisible(true)
            narrowThread.mutatePanel { $0.open(.diff); $0.isOpen = true; return [] }
            try capture("inset-thread-narrow-sheet", insetWindow(narrowThread), NSSize(width: 1040, height: 780))
            #expect(narrowThread.rightPanel.isSheet)
            input.insetPanel = false
            ThemeRuntime.apply(input)
            // A failed update pass: the capsule takes its own line in the account card and the name keeps its row.
            let footer = SidebarContentView()
            footer.windowedMac = false; footer.stage = .nightly
            footer.accountRow.set(name: "mrm", image: nil, initials: nil)
            footer.updatePill.isHidden = false
            footer.updatePill.capsule = SidebarUpdateCapsule(view: .init(tone: .failed, label: "studio failed", action: .retry), countdown: nil,
                                                             popover: .init(local: nil, rows: [], showsDismiss: false))
            try capture("sidebar-update-capsule", footer, NSSize(width: 280, height: 420))
            #expect(footer.updatePill.frame.minY >= footer.accountRow.frame.minY + SidebarAccountRowView.height)
            #expect(footer.updatePill.frame.width > 200)
            for c in PickersFidelityTests.redesignCases {
                let (view, size) = c.make(try PickersFidelityTests.pickers())
                try capture(c.reference, view, size)
            }
            // Each menu at its own size: the real popup fits its rows, so the picture does too.
            let gitMenu = try #require(GitFidelityTests.view(["kind": "menu", "variant": "remote"], size: .zero)[0] as? MenuPopupView)
            try capture("git-menu", gitMenu, gitMenu.popupSize)
            let actions = MenuPopupView(items: [MenuItem("Rename", icon: .pencil, shortcut: "⌘R"), MenuItem("Copy path", icon: .copy, shortcut: "⇧⌘C"),
                                                MenuItem("Open in terminal", icon: .terminal, shortcut: "⌥⌘T"), .separator,
                                                MenuItem("Archive", icon: .archive, shortcut: "⌘⌫"), MenuItem("Delete", icon: .trash, destructive: true)])
            try capture("menu-shortcuts", actions, actions.popupSize)
            let tip = TooltipView("Open in terminal", shortcut: "⌥⌘T")
            try capture("tooltip", tip, tip.intrinsicContentSize)
            try capture("pr-panel", PullRequestsFidelityTests.view("detail-header", size: NSSize(width: 800, height: 600)), NSSize(width: 816, height: 616))
            for kind in ["chart"] {
                let size = NSSize(width: 800, height: kind == "header" ? 140 : 300)
                try capture("usage-" + kind, UsageFidelityTests.make(kind, size: size), size)
            }
            let stackSize = NSSize(width: 692, height: 140)
            try capture("banner-stack", BannerStackFidelityTests.make("stack", size: stackSize), stackSize)
            // Redesign floats a notice as a pill as wide as its content (ThreadPanelView's layoutDitherComposer), so
            // the baseline draws it that way, and once squeezed by the right panel: the short title, the action as an icon.
            let notice = Self.notice(guidance: "Restart the server to update", action: nil)
            try capture("banner-notice", notice, notice.frame.size)
            let narrow = Self.notice(guidance: nil, action: "Copy relaunch command", width: 262)
            try capture("banner-notice-narrow", narrow, narrow.frame.size)
            let toast = ToastView(title: "Permissions have changed for Sandbox", message: "Pair again using a new link with the permissions you need.", actionTitle: "Open Connections", secondaryTitle: "Dismiss")
            try capture("toast", toast, NSSize(width: 360, height: toast.height(forWidth: 360)))
            // Redesign's state view in its three sizes, and the panels' empty and error states (redesign-states-2026-11-21.md).
            for (name, size, height) in [("panel", EmptyView.Size.default, 360.0), ("card", .compact, 220), ("inline", .inline, 40)] {
                let state = EmptyView(title: "", size: size)
                state.redesign = StateErrorText.describe(RedesignStatesRenderTests.SpawnFailure(), title: "Could not load changes", icon: .fileDiff)
                state.action = StateAction("Retry", icon: .refreshCw) {}
                try capture("state-" + name, state, NSSize(width: 460, height: height))
            }
            let stateSize = NSSize(width: 460, height: 600)
            try capture("diff-no-turns", RedesignStatesRenderTests.diffPanel({ "" }, summaries: false), stateSize)
            let filesError = FilesPanelView(frame: NSRect(origin: .zero, size: stateSize))
            filesError.errorText = "Reconnect to the environment and try again."
            try capture("files-error", filesError, stateSize)
            // Three right panel tabs in a shift-click range (#43946).
            var tabState = RightPanelState()
            for name in ["notes.md", "main.ts", "README.md", "app.css"] { tabState.openFile(name) }
            tabState.activate("file:main.ts")
            let tabStrip = RightPanelView(frame: NSRect(x: 0, y: 0, width: 600, height: 44))
            tabStrip.apply(tabState)
            tabStrip.extendSelection(to: "file:app.css")
            try capture("panel-tabs-selected", tabStrip, NSSize(width: 600, height: 44))
            // A sent attachment in the right panel with `Add to chat` beside Save (#47797).
            let sent = FileSurfaceView(frame: NSRect(x: 0, y: 0, width: 460, height: 120))
            sent.attachment = .init(name: "report.ts", sizeBytes: 12 * 1024, inline: true, onSave: {}, onAttach: {})
            sent.show(path: "report.ts", revealLine: nil)
            sent.setContent(.text("export const answer = 42", truncated: false, byteLength: 24, editable: false))
            try capture("attachment-add-to-chat", sent, NSSize(width: 460, height: 120))
            try capture("terminal-empty", TerminalDrawerView(frame: NSRect(origin: .zero, size: stateSize)), NSSize(width: 460, height: 320))
            try capture("browser-empty", BrowserEmptyStateView(frame: NSRect(origin: .zero, size: stateSize)), stateSize)
            let wall = ThreadImageWallView(frame: .zero)
            wall.images = Self.wallImages()
            try capture("image-gallery", wall, NSSize(width: 900, height: 640))
            // A failed pass on a utility page: Back keeps its own width and the capsule says the whole status.
            let utility = SidebarContentView()
            utility.windowedMac = false; utility.stage = .nightly
            utility.isOnUtilityPage = true
            utility.updatePill.isHidden = false
            utility.updatePill.capsule = SidebarUpdateCapsule(view: .init(tone: .failed, label: "studio failed", action: .retry), countdown: nil,
                                                              popover: .init(local: nil, rows: [], showsDismiss: false))
            try capture("sidebar-utility-capsule", utility, NSSize(width: 280, height: 420))
            #expect(utility.updatePill.frame.minX >= utility.backButton.frame.maxX && utility.backButton.frame.width >= 60)
            let notices = DSView(frame: NSRect(x: 0, y: 0, width: 560, height: 200))
            for (i, warning) in [false, true].enumerated() {
                let retry = ButtonView("Try again", variant: .outline, size: .sm)
                let card = LinkedThreadNoticeCard(title: warning ? "Could not refresh" : "Could not read the thread",
                                                  message: "Studio did not answer. Showing what was read before.", warning: warning, action: retry)
                card.frame = NSRect(x: 16, y: 16 + CGFloat(i) * 92, width: 528, height: card.height(forWidth: 528))
                notices.addSubview(card)
            }
            try capture("linked-thread-notice", notices, NSSize(width: 560, height: 200))
            try capture("thread-unavailable", ThreadUnavailableStateView(frame: NSRect(origin: .zero, size: stateSize)), stateSize)
            let find = DSView(frame: NSRect(x: 0, y: 0, width: 440, height: 120))
            let diffFind = DiffFindWidget()
            diffFind.field.text = "greet"
            diffFind.countText = "2 of 5"; diffFind.hasMatches = true
            diffFind.frame = NSRect(origin: NSPoint(x: 8, y: 8), size: diffFind.preferredSize)
            find.addSubview(diffFind)
            let threadFind = ThreadFindBarView(frame: NSRect(x: 16, y: 72, width: 384, height: 36))
            threadFind.input.text = "greet"
            threadFind.present(query: "greet", index: 1, total: 4)
            find.addSubview(threadFind)
            try capture("find-panels", find, NSSize(width: 440, height: 120))
            // Find in terminal over the terminal's top right corner (#53160).
            let terminalFind = TerminalSurfaceView(frame: NSRect(x: 0, y: 0, width: 440, height: 140))
            terminalFind.apply(.write("$ npm test\r\n> greet.test.ts passed\r\n> farewell.test.ts passed\r\n$ "))
            terminalFind.showFind()
            terminalFind.findBar?.input.text = "passed"
            terminalFind.changeFindQuery("passed")
            try capture("terminal-find", terminalFind, NSSize(width: 440, height: 140))
            // A choice that says what it does takes a row of its own, its note beside the button.
            let question = DSView(frame: .zero)
            let questionCard = try WorkflowsFidelityTests.make(["kind": "question"], size: NSSize(width: 560, height: 200))
            questionCard.frame.origin = NSPoint(x: 8, y: 8)
            question.addSubview(questionCard)
            try capture("workflows-question", question, NSSize(width: 576, height: questionCard.frame.height + 16))
            // Workflows as one workspace (6316 #48616): a question decided in place with a choice armed, its run over
            // the question, and All runs with a working run's progress.
            try capture("workflows-inbox-armed", WorkflowInboxLogicTests.page(needsYou: true, armed: true), NSSize(width: 960, height: 520))
            try capture("workflows-inbox-run-open", WorkflowInboxLogicTests.page(needsYou: true, runOpen: true), NSSize(width: 960, height: 520))
            try capture("workflows-inbox-all-runs", WorkflowInboxLogicTests.page(needsYou: false), NSSize(width: 960, height: 520))
            try capture("workflows-inbox-narrow", WorkflowInboxLogicTests.page(needsYou: true, armed: true, size: NSSize(width: 560, height: 480)), NSSize(width: 560, height: 480))
            // A model needs a newer Claude Code: the notice is the list card's bottom row, with Provider settings.
            for stacked in [false, true] {
                try RedesignPickerSettings.$stackedOverride.withValue(stacked) {
                    try RedesignPickerSettings.$accountOverride.withValue(false) {
                        let (popup, size) = try Self.updateNoticePicker()
                        try capture("model-picker-update-notice" + (stacked ? "-stacked" : ""), popup, size)
                    }
                }
            }
            // A file past the paged viewer's limit says so with the state view.
            try capture("large-file-limit", LargeTextFileView(file: nil, sizeBytes: 600_000_000, preview: ""), NSSize(width: 460, height: 320))
            // Project avatars at the sizes they show: palette and chips, sidebar, account card, a large preview.
            for size in [CGFloat(16), 20, 28, 64] {
                let strip = DSView(frame: .zero)
                for (i, title) in ["Atlas", "atlas-web", "orbit-api", "Juniper", "pixel-forge", "tidewater"].enumerated() {
                    let v = ProjectMonogramView(ProjectIconSource(title: title, workspaceRoot: ""), size: size)
                    v.frame.origin = NSPoint(x: 8 + CGFloat(i) * (size + 8), y: 8)
                    strip.addSubview(v)
                }
                try capture("avatar-\(Int(size))", strip, NSSize(width: 16 + 6 * size + 40, height: size + 16))
            }
            for name in ["root"] {
                let view = Self.palette(name)
                try capture("command-palette-" + name, view, NSSize(width: 576, height: view.intrinsicContentSize.height))
            }
            let toolbar = DSView(frame: .zero)
            let header = ThreadHeaderView(frame: NSRect(x: 0, y: 0, width: 800, height: 52))
            header.projectTitle = "demo-repo"; header.threadTitle = "Reply with markdown only"
            header.toggles.forEach { $0.isHidden = true }
            toolbar.addSubview(header)
            let card = ThreadViewFidelityTests.card(.full, size: NSSize(width: 800, height: 88))
            card.frame.origin = NSPoint(x: 0, y: 52); toolbar.addSubview(card)
            try capture("thread-toolbar", toolbar, NSSize(width: 800, height: 140))
            let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: SidebarFidelityTests.repo.appendingPathComponent("design/component-reference/diff.json"))) as! [String: Any]
            for c in spec["cases"] as! [[String: Any]] where ["modified.unified", "modified.split"].contains(c["name"] as! String) {
                let native = c["native"] as! [String: Any]
                let list = DiffListView()
                list.style = native["style"] as? String == "split" ? .split : .unified
                list.setDiff(UnifiedDiff(native["patch"] as! String), collapsedByDefault: false)
                try capture("diff-" + (c["name"] as! String), list, NSSize(width: 800, height: 360))
            }
            let context = SettingsPagesFidelityTests.context()
            context.configs = ["a": try PickersFidelityTests.recordedConfig()]
            context.nowMs = { TimestampFormat.nowMs(Self.now) }
            // Every page in Redesign's nav as the app shows it (SettingsPages.swift `show`): the page in the route modal's
            // card, on the card's solid ground, at its full height.
            for section in SettingsSection.navSections(dither: true) {
                let card = Self.settingsCard(section, context: context)
                try capture("settings-" + section.rawValue, card, card.frame.size)
            }
            // Read aloud on (P16, S8 of the 6316 docs): the Voice page's section, a reply's footer while it is read, and
            // the selection toolbar with Read from here. A fake speaker stands in, so nothing plays.
            let readAloudOn = ReadAloudSettings(decoding: .object(["provider": .string("system")])).encoded
            let voiceContext = SettingsPagesFidelityTests.context()
            voiceContext.client = ClientSettings(decoding: .object(["readAloud": readAloudOn]))
            let voiceCard = Self.settingsCard(.voice, context: voiceContext)
            try capture("settings-voice-read-aloud", voiceCard, voiceCard.frame.size)
            let readStore = ClientSettingsStore(ephemeral: true)
            readStore.update(["readAloud": readAloudOn])
            let reader = ReadAloudController(store: readStore)
            reader.makeSpeaker = { _ in ReadAloudTests.FakeSpeaker() }
            let replyMeta = AssistantMetaContent(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
            replyMeta.readAloud = reader
            let reply = ChatMessage(id: "baseline-read", role: .assistant, text: "Done.", createdAt: "2026-10-28T11:00:00Z")
            replyMeta.configure(reply, projected: nil, showCopy: true, streaming: false, now: Self.now)
            reader.toggle(id: "baseline-read", markdown: reply.text)
            try capture("reply-footer-reading", replyMeta, NSSize(width: 360, height: 24))
            let selectionBar = AssistantSelectionToolbar(tooLong: false, sideChat: true, readFromHere: true)
            let barHolder = DSView(frame: NSRect(x: 0, y: 0, width: selectionBar.frame.width + 48, height: selectionBar.frame.height + 48))
            selectionBar.frame.origin = NSPoint(x: 24, y: 16)
            barHolder.addSubview(selectionBar)
            try capture("selection-toolbar-read", barHolder, barHolder.frame.size)
            // Drawing on a draft image: the toolbar with Arrow and red chosen, and a stroke, an arrow and a label.
            let drawBar = ImageAnnotationToolbar(frame: .zero)
            drawBar.select(.arrow)
            drawBar.selectColor(1)
            let drawHolder = DSView(frame: NSRect(x: 0, y: 0, width: drawBar.frame.width + 48, height: drawBar.frame.height + 48))
            drawBar.frame.origin = NSPoint(x: 24, y: 16)
            drawHolder.addSubview(drawBar)
            try capture("image-annotation-toolbar", drawHolder, drawHolder.frame.size)
            let canvas = ImageAnnotationCanvas(frame: NSRect(x: 0, y: 0, width: 240, height: 140))
            let red = ImageAnnotation.swatches[1].color
            canvas.append(.init(kind: .draw([CGPoint(x: 20, y: 100), CGPoint(x: 50, y: 70), CGPoint(x: 80, y: 110), CGPoint(x: 110, y: 80)]),
                                color: ImageAnnotation.swatches[0].color, width: ImageAnnotation.strokeWidth))
            canvas.append(.init(kind: .arrow(CGPoint(x: 130, y: 120), CGPoint(x: 220, y: 40)), color: red, width: ImageAnnotation.strokeWidth))
            canvas.append(.init(kind: .text("Here", CGPoint(x: 20, y: 16)), color: red, width: ImageAnnotation.labelSize,
                                outline: ImageAnnotation.labelOutline(swatch: 1)))
            try capture("image-annotation-canvas", canvas, canvas.frame.size)
            // Settings and Usage float over the route on Redesign's solid pill surface, Settings with its nav and the
            // sign-in row pinned at its foot, Usage with a week of figures.
            let settings = SettingsPageView()
            settings.header.isRouteModal = true
            settings.header.section = .appearance
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { settings.page = Self.appPage(.appearance, context: context) }
            let nav = SettingsSidebarView()
            nav.isRouteModal = true
            nav.selected = .appearance
            nav.t3Connect = .signedOut
            try capture("settings-modal", AppRouteModalView(label: "Settings", content: settings, navigation: nav), NSSize(width: 1100, height: 780))
            // 6316 Settings > Tools, step 2: Needs attention, Found in your agents and the open tool approvals; the Add and
            // Edit dialogs; the nav's warning row.
            let tools = Tools6316Tests.fullPage()
            let toolsCard = Self.settingsCard(.tools, context: tools.context, page: tools)
            try capture("settings-tools-full", toolsCard, toolsCard.frame.size)
            for (name, dialog) in [("mcp-dialog-add", Tools6316Tests.addDialog()), ("mcp-dialog-edit", Tools6316Tests.editDialog())] {
                dialog.frame = NSRect(x: 0, y: 0, width: 576, height: 2000)
                dialog.layoutSubtreeIfNeeded()
                try capture(name, dialog, NSSize(width: 576, height: dialog.height(forWidth: 576).rounded(.up)))
            }
            let warnNav = SettingsSidebarView()
            warnNav.isRouteModal = true
            warnNav.selected = .appearance
            warnNav.showsTools = true
            warnNav.mcpIssues = [.init(environmentId: "a", label: "Studio Mac", count: 2), .init(environmentId: "b", label: "Build box", count: 1)]
            try capture("settings-nav-mcp-warning", warnNav, NSSize(width: 260, height: 520))
            let mcpCard = McpSignInCard6316Tests.card()
            try capture("thread-mcp-sign-in-card", mcpCard, mcpCard.frame.size)
            try capture("thread-mcp-turn-off", McpSignInCard6316Tests.offerLine(), NSSize(width: 520, height: 24))
            // Moving a thread (6316): a machine to link with a project there, one with none ("Add project and move"),
            // the machine load popover's thread links and Force stop, and a workflow member's Cached.
            for projectsThere in [true, false] {
                let card = try Moving6316Tests.card(projectsThere: projectsThere)
                try capture(projectsThere ? "thread-handoff-link-card" : "thread-handoff-add-project-card", card, card.frame.size)
            }
            let pressure = Moving6316Tests.pressurePopover()
            try capture("sidebar-host-pressure-agents", pressure, pressure.frame.size)
            try capture("lineage-workflow-cached", try Moving6316Tests.cachedMember(), NSSize(width: 300, height: 32))
            let simlock = Simlock6316Tests.editorDialog()
            simlock.frame = NSRect(x: 0, y: 0, width: 512, height: 2000)
            simlock.layoutSubtreeIfNeeded()
            try capture("simlock-editor", simlock, NSSize(width: 512, height: simlock.height(forWidth: 512).rounded(.up)))
            try capture("usage-modal", AppRouteModalView(label: "Usage", content: Self.usagePage(), navigation: nil), NSSize(width: 1100, height: 780))
            // The new-thread page at a full window's size: Gradient's cells across the top, plain ground well above the
            // composer group (Capy's new-thread page).
            let gradientDraft = ComposerFidelityTests.panel(width: 1100, dark: dark)
            gradientDraft.setDraft(projectTitle: "demo-repo")
            gradientDraft.composer.footerControls = [try PickersFidelityTests.pickers().controlsView]
            try capture("composer-empty-gradient", gradientDraft, NSSize(width: 1100, height: 780))
        }
        #expect(count == 254)
        print("Redesign baseline: \(count) images; failure artifacts: \(Self.output.path)")
    }

    static func page(_ section: SettingsSection, context: SettingsPageContext) -> NSView & SettingsGroupRow {
        switch section {
        case .connections: ConnectionsFidelityTests.make(["kind": "rows"], size: NSSize(width: 800, height: 600)) as! ConnectionsSettingsView
        case .appearance: AppearanceSettingsView(context: context)
        case .providers: ProvidersSettingsView(context: context)
        case .keybindings: KeybindingsSettingsView(context: context)
        case .projects: ProjectSettingsView(context: context)
        case .storage: StorageSettingsView(context: context)
        case .sourceControl: SourceControlSettingsView(context: context, discoveryEnabled: false)
        case .archive: ArchiveSettingsView(context: context)
        case .scheduledTasks: ScheduledTasksSettingsView(context: context)
        case .tools:
            { let v = ToolsSettingsView(context: context); v.preview(Tools6316Tests.sample, agents: Tools6316Tests.agentServers); return v }()
        case .redesign: RedesignSettingsView(context: context)
        case .beta: BetaSettingsView(context: context)
        case .integrations: IntegrationsSettingsView(context: context)
        case .snapShots: SnapShotSettingsView(context: context)
        default: GeneralSettingsView(context: context)
        }
    }

    /// The page the app builds for a nav entry under Redesign (SettingsPages.swift `extraPage`, `show`).
    static func appPage(_ section: SettingsSection, context: SettingsPageContext) -> NSView & SettingsGroupRow {
        switch section {
        case .chat, .diffs, .threads, .browser, .devices, .worktrees, .maintenance, .about, .providers, .sourceControl, .general:
            return ConcernSettingsView(context: context, section: section, dither: true)
        case .connections, .access:
            let page = ConnectionsFidelityTests.make(["kind": "rows"], size: NSSize(width: 800, height: 600)) as! ConnectionsSettingsView
            if section == .access { page.showsAccess = true }
            return page
        case .voice: return VoiceSettingsView(context: context)
        case .secrets: return SecretsSettingsView(context: context)
        case .redesign:
            // The switch on, as a reader of this page has it: the library a test can turn on without the user's defaults.
            let previous = ThemeRuntime.input
            let library = ThemeLibrary(defaults: UserDefaults(suiteName: "cw.redesign-baseline")!, pinned: nil)
            library.controlsAppearance = false
            library.setTheme(ThemeDefinition.dither.id)
            ThemeRuntime.apply(previous)
            return RedesignSettingsView(context: context, library: library)
        default: return page(section, context: context)
        }
    }

    /// A Settings page in the route modal's card (`AppRouteModalView.pageCard`): the card's solid ground, its fixed top
    /// row with the title and close, and the whole page below it, sized to its content.
    static func settingsCard(_ section: SettingsSection, context: SettingsPageContext, width: CGFloat = 800,
                             page built: (NSView & SettingsGroupRow)? = nil) -> NSView {
        let page = SettingsPageView()
        page.header.isRouteModal = true
        page.header.section = section
        page.header.restore.isHidden = section != .general
        page.inCard = true
        // Fixed layer colors are made in Aqua, as the app's first build of a page is (an earlier snapshot can leave a
        // different drawing appearance on this thread).
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { page.page = built ?? appPage(section, context: context) }
        (page.page as? SettingsPageBase)?.refresh()
        page.frame = NSRect(x: 0, y: 0, width: width, height: 4000)
        page.layoutSubtreeIfNeeded()
        let content = SettingsHeaderView.floatingHeight + (page.page?.frame.maxY ?? 0) + 48
        let ground = CardGround(frame: NSRect(x: 0, y: 0, width: width, height: min(2400, max(200, content.rounded(.up)))))
        page.frame = ground.bounds
        page.autoresizingMask = [.width, .height]
        ground.addSubview(page)
        return ground
    }

    /// The page card's fill, `Themed.color(\.background)` as `AppRouteModalView.updateLayer` paints it.
    final class CardGround: DSView {
        override func updateLayer() { layer?.backgroundColor = Themed.color(\.background).cgColor(in: self) }
    }

    /// Usage over a week of Codex and Claude cost, with its chart, totals and the model table.
    static func usagePage() -> UsagePageView {
        let page = UsagePageView()
        page.header.isRouteModal = true
        var m = UsagePageView.Model()
        m.metric = "cost"
        m.windowDays = 7
        m.body = .usage
        m.window = UsageWindow(sinceDay: "2026-10-04", untilDay: "2026-10-10", timeZone: "UTC")
        m.activeProviders = [.codex, .claude]
        m.providersWithData = [.codex, .claude]
        let codex = [0, 1.2, 3.5, 2, 0, 4.1, 2.2], claude = [2, 2.5, 1, 0.5, 3, 3.2, 1.8]
        let days = UsageFormat.enumerateDays("2026-10-04", "2026-10-10")
        var merged = MergedUsage()
        merged.daily = days.enumerated().map { i, d in
            UsagePeriodTotals(day: d, hourStart: nil, costUsd: codex[i] + claude[i], totalTokens: (codex[i] + claude[i]) * 400_000,
                              byProvider: [.codex: UsageByProvider(costUsd: codex[i], totalTokens: codex[i] * 400_000),
                                           .claude: UsageByProvider(costUsd: claude[i], totalTokens: claude[i] * 400_000)])
        }
        let cx = codex.reduce(0, +), cl = claude.reduce(0, +)
        merged.costUsd = cx + cl
        merged.totalTokens = merged.costUsd * 400_000
        merged.uncachedInputTokens = merged.totalTokens * 0.3
        merged.cachedInputTokens = merged.totalTokens * 0.6
        merged.outputTokens = merged.totalTokens * 0.1
        merged.records = 412; merged.sessions = 37
        merged.categoryCost = UsageCategorySplit(input: merged.costUsd * 0.35, cacheRead: merged.costUsd * 0.2, output: merged.costUsd * 0.45)
        merged.providers = [
            UsageProviderTotals(provider: .codex, costUsd: cx, totalTokens: cx * 400_000, records: 220, sessions: 19, costShare: cx / merged.costUsd, tokenShare: cx / merged.costUsd),
            UsageProviderTotals(provider: .claude, costUsd: cl, totalTokens: cl * 400_000, records: 192, sessions: 18, costShare: cl / merged.costUsd, tokenShare: cl / merged.costUsd),
        ]
        func model(_ name: String, _ p: UsageProviderKind, _ cost: Double) -> UsageModelTotals {
            let tokens = cost * 400_000
            return UsageModelTotals(model: name, provider: p, costUsd: cost, totalTokens: tokens,
                                    tokens: UsageTokenTotals(uncached: tokens * 0.3, cached: tokens * 0.6, cacheCreation: 0, output: tokens * 0.1),
                                    records: 100, unpricedRecords: 0, unpricedTokens: 0, costShare: cost / merged.costUsd, tokenShare: cost / merged.costUsd)
        }
        merged.models = [model("claude-sonnet-5-5", .claude, cl), model("gpt-6-astra", .codex, cx)]
        m.merged = merged
        page.model = m
        return page
    }

    static func compare(_ reference: NSBitmapImageRep, _ ours: NSBitmapImageRep, name: String) throws {
        let sameSize = reference.pixelsWide == ours.pixelsWide && reference.pixelsHigh == ours.pixelsHigh
        if !sameSize { Issue.record("\(name): dimensions changed; diff: \(output.path)/\(name).diff.png") }
        let w = ours.pixelsWide, h = ours.pixelsHigh
        let a = SidebarFidelityTests.pixels(reference, w, h), b = SidebarFidelityTests.pixels(ours, w, h)
        guard !sameSize || a != b else { return }
        let diff = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: w * 4, bitsPerPixel: 32)!
        var different = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let changed = !sameSize || (0..<4).contains { a[i + $0] != b[i + $0] }
            if changed { different += 1 }
            diff.bitmapData![i] = changed ? 255 : b[i] / 3
            diff.bitmapData![i + 1] = changed ? 0 : b[i + 1] / 3
            diff.bitmapData![i + 2] = changed ? 255 : b[i + 2] / 3
            diff.bitmapData![i + 3] = 255
        }
        try Snapshot.writePNG(diff, to: output.appendingPathComponent(name + ".diff.png"))
        try Snapshot.writePNG(ours, to: output.appendingPathComponent(name + ".ours.png"))
        Issue.record("\(name): \(different) pixels differ (threshold 0); diff: \(output.path)/\(name).diff.png")
    }

    /// Snapshot's offscreen layer renderer, with synchronous art and animations at their model end state.
    /// Art normally arrives after a debounce on a worker; capture fixed pixels before that work can run.
    /// The full image gallery's wall: pictures of many proportions, measured up front, so the masonry places them all.
    /// The server update notice as Redesign's pill: its own width, or `width` when the row is narrower.
    static func notice(guidance: String?, action: String?, width: CGFloat? = nil) -> ComposerNoticeBannerView {
        let view = ComposerNoticeBannerView()
        view.placement = .floating
        view.apply(ComposerServerUpdateNotice(status: .available(serverVersion: "0.1.10", clientVersion: "0.1.11"),
                                              guidance: guidance, action: action).content)
        view.frame = NSRect(x: 0, y: 0, width: min(width ?? .infinity, view.pillWidth), height: DitherPill.height)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @MainActor static func wallImages() -> [GalleryImage] {
        let sizes: [(Int, Int)] = [(2040, 600), (1179, 2556), (64, 64), (3840, 2160), (1024, 1024), (1600, 1200), (900, 1200), (1920, 1080),
                                   (3000, 700), (800, 1200), (600, 1200), (1250, 1000), (1500, 500), (1200, 800), (200, 150), (500, 1500)]
        return sizes.enumerated().map { i, size in
            let image = GalleryImage(source: .url("https://baseline.invalid/wall-\(i).png"), threadId: "t", agent: "Main", entryId: "e\(i)",
                                     at: T3Timestamp("2026-10-28T11:\(10 + i):00Z"))
            MarkdownImages.record(CGSize(width: size.0, height: size.1), for: image.key)
            return image
        }
    }

    /// The docked picker on Claude with one model that needs Claude Code 3.2.0, which its channel can reach.
    static func updateNoticePicker() throws -> (NSView, CGSize) {
        let p = try PickersFidelityTests.pickers()
        var providers = try PickersFidelityTests.recordedConfig().providers
        let i = try #require(providers.firstIndex { $0.driver == "claudeAgent" })
        providers[i].updateRequiredModels = [.init(slug: "claude-synthetic-next", name: "Claude Synthetic Next", minVersion: "3.2.0")]
        providers[i].versionAdvisory = .object(["latestVersion": .string("3.2.1")])
        let view = ModelPickerView(catalog: ProviderCatalog(providers), favorites: [], active: "claudeAgent", activeModel: "claude-haiku-5-5")
        view.onManage = { _ in }
        view.jumpLabel = { "⌘\($0 + 1)" }
        let dock = DockedModelPickerView(picker: view)
        dock.column.update(descriptors: p.current.descriptors, ultrathink: false, locked: false, model: p.current.modelTriggerLabel(spoken: true))
        dock.footer.update(descriptors: p.current.descriptors, runtimeMode: p.current.runtimeMode)
        let popup = PickerPopupView(dock)
        return (popup, popup.popupSize)
    }

    static func image(_ view: NSView, size: NSSize, dark: Bool, inWindow: (() -> Void)? = nil) -> NSBitmapImageRep {
        let canvas = ConnectionsFidelityTests.Canvas(frame: NSRect(origin: .zero, size: size))
        canvas.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.frame = canvas.bounds; canvas.addSubview(view)
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = canvas
        defer { window.contentView = nil }
        func layout(_ v: NSView) {
            v.needsLayout = true; v.layoutSubtreeIfNeeded(); v.subviews.forEach(layout)
        }
        let art = DitherArtView.sync(nil, in: canvas)
        if view is DitherSettingsSectionView { DitherArtView.setEmphasis(.settings, from: view) }
        defer { DitherArtView.setEmphasis(nil, from: view); art?.removeFromSuperview() }
        layout(canvas)
        // A step that needs the window, such as opening a popover, then lays out again.
        if let inWindow { inWindow(); layout(canvas) }
        window.display(); CATransaction.flush()
        let thumbnail = NSBitmapImageRep(data: try! Data(contentsOf: ComposerAttachmentsFidelityTests.fixture))!.cgImage!
        func display(_ v: NSView) {
            if let image = v as? AsyncImageView {
                image.set(key: "baseline-" + (image.key ?? "image"), fallbackText: "", loader: nil, preview: thumbnail)
            }
            v.displayIfNeeded()
            // Gradient's still frame on the new-thread page, rendered now on this thread; every other page is plain ground.
            if let art = v as? DitherArtView { art.renderNowForTesting() }
            if let scroller = v as? ScrollAreaScroller { scroller.isHidden = true }
            v.subviews.forEach(display)
        }
        display(canvas)
        func freeze(_ layer: CALayer) {
            layer.removeAllAnimations(); layer.contentsScale = 2
            if layer.delegate != nil || type(of: layer) != CALayer.self { layer.setNeedsDisplay() }
            layer.displayIfNeeded(); layer.sublayers?.forEach(freeze)
        }
        if let layer = canvas.layer { freeze(layer) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
        rep.size = size
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
        canvas.layer?.render(in: ctx)
        return rep
    }

    // Reuses the DesignSystem fidelity fixture (that test target cannot be imported).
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
        default:
            v = CommandPaletteView(content: .empty(message: nil, actionsOnly: false))
            v.input.text = "zzzz"
        }
        v.footerActionLabel = "Select"
        return v
    }

}

/// A window's tab band over a page below it, as `SidebarLayoutView` lays them out under Redesign.
final class BandHost: DSView {
    let band: NSView, content: NSView
    init(band: NSView, content: NSView) {
        self.band = band; self.content = content
        super.init(frame: .zero)
        addSubview(content); addSubview(band)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        band.frame = NSRect(x: 0, y: 0, width: bounds.width, height: DitherChrome.band)
        content.frame = NSRect(x: 0, y: DitherChrome.band, width: bounds.width, height: max(0, bounds.height - DitherChrome.band))
    }
}
