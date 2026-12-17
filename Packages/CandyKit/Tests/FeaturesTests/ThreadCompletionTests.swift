import AppKit
import Foundation
import Testing
import T3Protocol
import T3Store
import DesignSystem
@testable import Features

@MainActor
struct ThreadCompletionTests {
    private func json(_ text: String) throws -> JSONValue { try JSONValue(parsing: Data(text.utf8)) }

    @Test func progressiveCapabilityIsTopLevel() throws {
        let config = try json(#"{"providers":[],"threadFind":true,"threadFindProgressive":true}"#).decode(as: ServerProviderConfig.self)
        #expect(config.capabilities.contains("threadFind"))
        let links = try json(#"{"providers":[],"threadLinkMetadata":true}"#).decode(as: ServerProviderConfig.self)
        #expect(links.capabilities.contains(ThreadLinkMetadata.configFlag) && !config.capabilities.contains(ThreadLinkMetadata.configFlag))
        #expect(config.capabilities.contains("threadFindProgressive"))
        let older = try json(#"{"providers":[]}"#).decode(as: ServerProviderConfig.self)
        #expect(!older.capabilities.contains("threadFind"))
    }
    @Test func progressiveResponseRetainsIdentityWithoutFinalCount() throws {
        let first = try json(#"{"complete":false,"snapshotSequence":4,"totalMatches":1,"activeIndex":0,"match":{"entryId":"e","runId":null,"occurrence":0}}"#).decode(as: ThreadFindResult.self)
        let final = try json(#"{"complete":true,"snapshotSequence":4,"totalMatches":25,"activeIndex":7,"match":{"entryId":"e","runId":null,"occurrence":0}}"#).decode(as: ThreadFindResult.self)
        #expect(first.match == final.match)
        #expect(first.complete == false && final.complete == true)
        let bar = ThreadFindBarView(frame: NSRect(x: 0, y: 0, width: 384, height: 36))
        bar.present(query: "e", index: 0, total: 1, counting: true)
        let labels = bar.subviews.compactMap { ($0 as? LabelView)?.text }
        #expect(labels.contains("1/…"))
    }
    @Test func restoringAttachmentsRekeysOnlyLinksAndKeepsOtherContext() throws {
        let context = try json(#"{"records":[{"kind":"file","contextId":"file_old","attachmentId":"old","label":"a.txt"},{"kind":"thread","contextId":"thread_ref","threadId":"t"}]}"#)
        let attachments = [try json(#"{"type":"file","id":"old","name":"a.txt"}"#)]
        let fresh = ComposerAttachment(id: "new", kind: .file, name: "a.txt", mimeType: "text/plain", sizeBytes: 4,
            fileURL: URL(fileURLWithPath: "/unused"), status: .ready, attachmentId: "uploaded", environmentId: "sandbox")
        let recovered = ThreadPromptAttachmentRestore.restore(text: "file_old [a.txt](t3-context://v1/file/file_old)", context: context, attachments: attachments, staged: [fresh])
        #expect(recovered.text == "file_old [a.txt](t3-context://v1/file/file_new)")
        #expect(recovered.records.first?["attachmentId"]?.stringValue == "uploaded")
        #expect(recovered.records.last?["threadId"]?.stringValue == "t")
    }
    @Test func imageOnlyPromptDoesNotRestoreBootstrapText() {
        let image = ComposerAttachment(kind: .image, name: "a.png", mimeType: "image/png", sizeBytes: 4,
            fileURL: URL(fileURLWithPath: "/unused"), status: .ready, attachmentId: "fresh", environmentId: "sandbox")
        let result = ThreadPromptAttachmentRestore.restore(text: ComposerAttachmentRules.attachmentOnlyPrompt, context: nil, attachments: [], staged: [image])
        #expect(result.text.isEmpty)
    }
    @Test func citationRoundTripsUnicodeAndCommentWithoutMovingSelector() throws {
        let original = ThreadAssistantCitation(environmentId: "env", threadId: "t", messageId: "m", text: "A + café 🌿", start: 4, end: 16, prefix: "pre", suffix: "post", comment: nil)
        let changed = original.withComment("  Why this?\nExplain.  ")
        #expect(changed.start == original.start && changed.end == original.end)
        #expect(ThreadAssistantCitation.parse(changed.href) == changed)
        #expect(changed.comment == "Why this?\nExplain.")
        #expect(changed.withComment(" \n").comment == nil)
        let tokens = ComposerInlineTokens.collect(changed.markdown)
        #expect(tokens.count == 1)
        #expect(tokens.first?.kind == .citation(changed))
        #expect(ComposerChipLook.basic(try #require(tokens.first)).label == "Why this? Explain.")
    }
    @Test func citationRejectsAmbiguousOrOversizedSelectors() {
        let c = ThreadAssistantCitation(environmentId: "e", threadId: "t", messageId: "m", text: "Hello", start: 0, end: 5, prefix: "", suffix: "", comment: nil)
        #expect(ThreadAssistantCitation.parse(c.href + "&text=Other") == nil)
        #expect(ThreadAssistantCitation.parse(c.href + "&unknown=x") == nil)
        #expect(ThreadAssistantCitation.parse(c.href + "#fragment") == nil)
        #expect(ThreadAssistantCitation.parse(c.withComment(String(repeating: "x", count: 8001)).href) == nil)
        #expect(ThreadAssistantCitation.parse(c.href.replacingOccurrences(of: "end=5", with: "end=0")) == nil)
        #expect(ThreadAssistantCitation.parse(c.href.replacingOccurrences(of: "text=Hello", with: "text=Hello+world"))?.text == "Hello world")
    }
    @Test func minimapPairsEachUserWithLastAssistant() throws {
        let timestamp = T3Timestamp("2026-10-11T12:00:00Z")
        func row(_ id: String, _ role: ChatMessage.Role, _ text: String) -> TimelineRow {
            TimelineRow(id: id, createdAt: timestamp, kind: .message(ChatMessage(id: MessageId(id), role: role, text: text, createdAt: timestamp), projectedItem: nil, showAssistantMeta: false, showAssistantCopyButton: false, assistantCopyStreaming: false))
        }
        let items = ThreadMinimapItem.derive([row("u", .user, "  A\n B "), row("a", .assistant, "First"), row("b", .assistant, "Last"),
                                              row("c", .assistant, " \n "), row("v", .user, "Next")])
        #expect(items.count == 2)
        #expect(items[0].userText == "  A\n B ")
        #expect(items[0].assistantText == "Last")
        #expect(items[0].preview == "A B\n\nLast")
        #expect(items[1].assistantText == nil)
        let view = ThreadMinimapView()
        view.items = items
        view.updatePreview(at: 0, text: "Streaming", assistant: true)
        #expect(view.items[0].preview == "A B\n\nStreaming")
        #expect(view.items[1] == items[1])
    }
    /// e6765094cb: the hover preview reads the answer as plain text (timelineMinimapItems.ts:55-110).
    @Test func minimapPreviewReadsMarkdownAsPlainText() {
        let item = ThreadMinimapItem(id: "u", rowIndex: 0, userText: " Fix  it ", assistantText: "## Done\n\n**Bold** and `code`\n\n- one\n- two\n\n```swift\nlet x = 1\n```")
        #expect(item.preview == "Fix it\n\nDone Bold and code one two let x = 1")
    }
    /// #38250 (timelineMinimapItems.ts:101-125 at 4928): a cited prompt previews the quoted text, not "Assistant quote".
    @Test func minimapPreviewReadsCitationsInPrompts() {
        let quote = ThreadAssistantCitation(environmentId: "e", threadId: "t", messageId: "m", text: "the quote", start: 0, end: 9,
                                            prefix: "", suffix: "", comment: nil)
        let item = ThreadMinimapItem(id: "u", rowIndex: 0, userText: "see \(quote.markdown) and **this**", assistantText: nil)
        #expect(item.preview == "see the quote and this")
    }
    /// Redesign draws T3's strips at its own resting length: 12pt each whatever the turn's length (T3's 8pt read as a
    /// stray glyph, round-1 review T10), left-aligned, the turn on screen only brighter.
    @Test func ditherMinimapDrawsT3Strips() throws {
        let previous = ThemeRuntime.input
        defer { ThemeRuntime.apply(previous) }
        var dither = previous
        dither.ditherLight = true; dither.ditherDark = true
        ThemeRuntime.apply(dither)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 140), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let map = ThreadMinimapView(frame: NSRect(x: 0, y: 0, width: 40, height: 118))
        window.contentView = map
        map.items = [0, 5_000, 20, 100_000, 1, 300].enumerated().map { i, n in
            ThreadMinimapItem(id: String(i), rowIndex: i, userText: String(repeating: "a", count: n))
        }
        map.inView = IndexSet(integer: 2)
        let rep = try #require(map.bitmapImageRepForCachingDisplay(in: map.bounds))
        map.cacheDisplay(in: map.bounds, to: rep)
        // Each strip's widest pixel row, short of the hovered length. Rounded ends antialias, so the bright strip may
        // light one more pixel than a quiet one.
        let scale = CGFloat(rep.pixelsWide) / map.bounds.width
        var ticks: [Int] = [], current = 0
        for y in 0..<rep.pixelsHigh {
            let lit = (0..<Int(20 * scale)).filter { (rep.colorAt(x: $0, y: y)?.brightnessComponent ?? 0) > 0.3 }.count
            if lit > 0 { current = max(current, lit) } else if current > 0 { ticks.append(current); current = 0 }
        }
        if current > 0 { ticks.append(current) }
        #expect(ticks.count == 6)
        #expect((ticks.max() ?? 0) - (ticks.min() ?? 0) <= 2, "\(ticks)")
        #expect(abs(CGFloat(ticks.min() ?? 0) - ThreadMinimapView.stripWidth(distance: nil, redesign: true) * scale) <= 2, "\(ticks)")
    }
    @Test func taskSummaryUsesRunningThenPendingThenLast() {
        let steps = [ThreadTaskStep(text: "A", status: "pending"), ThreadTaskStep(text: "B", status: "running")]
        #expect(ThreadTaskStep.summary(steps) == "B")
        #expect(ThreadTaskStep.summary([steps[0]]) == "A")
        #expect(ThreadTaskStep.summary([ThreadTaskStep(text: "Done", status: "completed")]) == "Done")
    }
    /// A long current step truncates in its column: it ran under the count and pushed the icon out of the banner.
    @Test func longTaskStepStaysInItsColumn() {
        let tasks = ThreadTasksView()
        tasks.steps = [ThreadTaskStep(text: "Audit render loops, assets, memory, and background work.", status: "running"),
                       ThreadTaskStep(text: "Implement and test resource-saving fixes.", status: "pending"),
                       ThreadTaskStep(text: "Measure the result and document localhost usage.", status: "pending")]
        tasks.frame = NSRect(x: 0, y: 0, width: 600, height: tasks.height)
        tasks.layoutSubtreeIfNeeded()
        let header = tasks.header
        #expect(header.icon.frame.minX >= 0)
        #expect(header.step.frame.maxX <= header.count.frame.minX)
        #expect(header.step.frame.width > 0)
    }
    /// The shimmer's bright copy takes the label's font, or it drew larger over "Compacting context".
    @Test func shineLabelCopiesShareTheFont() {
        let label = ShineLabelView()
        label.font = TL.font(12)
        label.lineHeight = 16
        let copies = label.subviews.compactMap { $0 as? LabelView }
        #expect(copies.count == 2 && copies.allSatisfy { $0.font == TL.font(12) && $0.lineHeight == 16 })
    }
    @Test func glimmerSpeedsUpOnlyForFastModelOptions() throws {
        for (options, fast) in [("{}", false), (#"{"fastMode":false}"#, false),
                                (#"{"fastMode":true}"#, true), (#"{"serviceTier":"fast"}"#, true),
                                (#"{"serviceTier":"priority"}"#, true),
                                (#"{"serviceTier":"default"}"#, false), (#"{"serviceTier":"flex"}"#, false),
                                ("[]", false), (#"[{"id":"fastMode","value":false}]"#, false),
                                (#"[{"id":"fastMode","value":true}]"#, true),
                                (#"[{"id":"serviceTier","value":"priority"}]"#, true),
                                (#"[{"id":"serviceTier","value":"fast"}]"#, true),
                                (#"[{"id":"serviceTier","value":"default"}]"#, false),
                                (#"[{"id":"serviceTier","value":"flex"}]"#, false),
                                (#"[{"id":"fastMode","value":"true"}]"#, false)] {
            let selection = ModelSelection(instanceId: ProviderInstanceId("sandbox"), model: "test", options: try json(options))
            let label = ShineLabelView()
            label.fastMode = ShineLabelView.usesFastMode(selection)
            #expect(label.fastMode == fast)
            #expect(abs(label.sweepDuration - (fast ? 0.88 : 2.2)) < 0.000001)
            label.fastMode = false
            #expect(label.sweepDuration == 2.2)
        }
        #expect(!ShineLabelView.usesFastMode(nil))
    }
    @Test func glimmerSpeedFollowsTheLatestRunAndResetsBetweenThreads() throws {
        let panel = ThreadPanelView()
        let projection = try json(#"{"thread":{"id":"t","modelSelection":{"instanceId":"sandbox","model":"test","options":[{"id":"fastMode","value":true}]}},"runs":[{"id":"new","threadId":"t","ordinal":2,"status":"running","requestedAt":"2026-10-18T00:00:00Z","modelSelection":{"instanceId":"sandbox","model":"test","options":[{"id":"serviceTier","value":"priority"}]}},{"id":"old","threadId":"t","ordinal":1,"status":"completed","requestedAt":"2026-10-18T00:00:00Z"}],"updatedAt":"2026-10-18T00:00:00Z"}"#).decode(as: ThreadProjection.self)
        panel.setProjection(projection, projectTitle: "Sandbox", workspaceRoot: nil)
        #expect(panel.timeline.context.fastGlimmer)
        var standard = projection
        standard.runs[0].modelSelection?.options = .object([:])
        panel.setProjection(standard, projectTitle: "Sandbox", workspaceRoot: nil)
        #expect(!panel.timeline.context.fastGlimmer)
        standard.runs[0].modelSelection = nil
        panel.setProjection(standard, projectTitle: "Sandbox", workspaceRoot: nil)
        #expect(panel.timeline.context.fastGlimmer)
        panel.setProjection(projection, projectTitle: "Sandbox", workspaceRoot: nil)
        panel.setProjection(nil, projectTitle: "", workspaceRoot: nil)
        #expect(!panel.timeline.context.fastGlimmer)
    }
    /// Check the installed animation, including Redesign's timer and both work-label masks.
    @Test func fastGlimmerKeepsVisibilityAndReduceMotionGates() {
        final class VisibleWindow: NSWindow {
            override var isVisible: Bool { true }
            override var occlusionState: NSWindow.OcclusionState { .visible }
        }
        Motion.reducedOverride = false
        defer { Motion.reducedOverride = nil }
        let window = VisibleWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                                   styleMask: [], backing: .buffered, defer: true)
        let tool = ShineLabelView()
        tool.text = "Running java"; tool.shining = true
        let thinking = ShineLabelView()
        thinking.text = "Thinking"; thinking.style = .focus; thinking.shining = true
        let ticker = DitherWorkingTicker()
        ticker.set(prefix: "Working for ", value: "4s", animated: false)
        let views: [NSView] = [tool, thinking, ticker]
        for view in views {
            view.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
            window.contentView?.addSubview(view)
            view.layoutSubtreeIfNeeded()
        }
        func animations() -> [CAAnimation] {
            views.flatMap { $0.subviews.compactMap { $0.layer?.mask?.animation(forKey: "shine") } }
        }
        #expect(animations().count == 3)
        #expect(animations().allSatisfy { $0.duration == 2.2 })
        tool.fastMode = true; thinking.fastMode = true; ticker.fastMode = true
        #expect(animations().count == 3)
        #expect(animations().allSatisfy { abs($0.duration - 0.88) < 0.000001 })
        Motion.reducedOverride = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(animations().isEmpty)
        tool.fastMode = false; thinking.fastMode = false; ticker.fastMode = false
        #expect(animations().isEmpty)
        Motion.reducedOverride = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(animations().count == 3)
        #expect(animations().allSatisfy { $0.duration == 2.2 })
        for view in views { view.isHidden = true }
        #expect(animations().isEmpty)
        for view in views { view.removeFromSuperview() }
    }
    @Test func permissionNoticeRequiresExplicitLegacyGrant() throws {
        func state(_ extra: String) throws -> AuthSessionState {
            try json("{\"authenticated\":true,\"auth\":{\"policy\":\"token\",\"bootstrapMethods\":[],\"sessionMethods\":[]}," + extra + "}").decode(as: AuthSessionState.self)
        }
        #expect(try state(#""permissions":["orchestration:operate"]"#).hasLegacyPermissions)
        #expect(try !state(#""scopes":["orchestration:operate"]"#).hasLegacyPermissions)
        #expect(try !state(#""permissions":["orchestration:operate","filesystem:read"]"#).hasLegacyPermissions)
        #expect(try !state(#""permissions":[]"#).hasLegacyPermissions)
    }
    @Test func setupSnapshotDecodesProgressAndTail() throws {
        let value = try json(#"{"threadId":"t","phase":"running","sequence":7,"stages":[{"id":"checkout","status":"running","percent":35,"detail":"files","tail":[]},{"id":"setup-script","status":"failed","percent":null,"detail":"exit 1","tail":["failed"]}],"error":null}"#).decode(as: ThreadWorktreeSetupSnapshot.self)
        #expect(value.stages[0].label == "Check out files")
        #expect(value.stages[1].tail == ["failed"])
        #expect(!value.agentStarted)
    }
    @Test func inspectorEqualityIncludesToneAndActions() {
        let a = WorkDetail([("42", .output)])
        var b = WorkDetail([("42", .error)])
        #expect(a != b)
        b = a; b.blocks[0].kind = .link("https://example.com")
        #expect(a != b)
        b = a; b.blocks[0].action = .openDiff(.init(threadId: ThreadId("t"), itemId: TurnItemId("i"), revision: "1", runId: RunId("r"), filePath: "a.swift"))
        #expect(a != b)
    }
}
