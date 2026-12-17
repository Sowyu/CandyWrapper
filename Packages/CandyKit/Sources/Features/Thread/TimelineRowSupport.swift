import AppKit
import CoreText
import DesignSystem
import T3Protocol
import T3Store

/// Find matches behind a single-line label, in the colors `MarkdownView` paints them.
// ponytail: the label's text keeps its own color over the mark; recolor it as MarkdownView.draw does if a plan title match looks off in dark mode
final class FindHighlightView: DSView {
    var rects: [(rect: CGRect, active: Bool)] = [] {
        didSet { if !rects.elementsEqual(oldValue, by: { $0.rect == $1.rect && $0.active == $1.active }) { needsDisplay = true } }
    }
    override var wantsUpdateLayer: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for (rect, active) in rects {
            ctx.setFillColor(SearchMatchColors.background(active: active, dark: effectiveAppearance.isDark).cgColor)
            ctx.fill(rect)
        }
    }
}

/// Main-panel colors and type for the timeline (H-timeline-visuals.md section 3 conventions).
@MainActor
enum TL {
    static func c(_ key: KeyPath<Palette, TokenColor>, _ alpha: Double = 1) -> NSColor { Themed.color(key, alpha) }

    static func font(_ px: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSFont.ui(px, weight: weight) }
    /// `tabular-nums`.
    static func tabular(_ px: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { SB.tabular(px, weight) }

    /// `text-sm leading-relaxed`.
    static let relaxed: CGFloat = 14 * 1.625

    /// `shouldPreserveAssistantLineBreaks` (packages/shared/src/markdownPipeline.ts:291).
    /// The regex runs only when a byte search finds the marker: `String.contains` cost 0.7 ms per
    /// streaming update on a 7,500-character answer.
    static func preservesAssistantLineBreaks(_ text: String) -> Bool {
        let found = text.utf8.withContiguousStorageIfAvailable { bytes in
            insightMarker.withUnsafeBufferPointer { marker in
                memmem(bytes.baseAddress, bytes.count, marker.baseAddress, marker.count) != nil
            }
        } ?? text.contains("★ Insight")
        guard found else { return false }
        // An insight quoted inside a fenced code block stays code, so it turns nothing on (assistantInsights.ts at
        // 6347, #57856). A backtick-wrapped `★ Insight ───` header line counts too.
        // ponytail: fences only, not T3's full container scan (`visitMarkdownLines`); enough for quoted insights
        var prose: [Substring] = []
        var fence: (Character, Int)?
        let source = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for line in source.split(separator: /\r\n|\r|\n/, omittingEmptySubsequences: false) {
            let body = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }
            let run = body.prefix { $0 == "`" || $0 == "~" }
            let marker = run.first.map { c in run.prefix { $0 == c }.count } ?? 0
            if let open = fence {
                if marker >= open.1, run.first == open.0, body.dropFirst(marker).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                continue
            }
            if marker >= 3, let c = run.first, !(c == "`" && body.dropFirst(marker).contains("`")) { fence = (c, marker); continue }
            prose.append(line)
        }
        let text = prose.joined(separator: "\n")
        return text.contains(/(?m)^★ Insight(?:\s|─)/) || text.contains(/(?m)^`★ Insight[ \t]+─{3,}`[ \t]*$/)
    }
    private static let insightMarker = Array("★ Insight".utf8)

    /// `formatDayAwareTimestamp` (timestampFormat.ts:175-197) with the `timestampFormat` setting: the
    /// locale's hour cycle, or 12 or 24 hours (`hour12`).
    static func dayAwareTimestamp(_ ts: T3Timestamp?, now: Date = Date(),
                                  format: String = ClientSettingsStore.shared.current.string("timestampFormat")) -> String {
        guard let ms = ts?.epochMs else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let calendar = Calendar.current
        let time = timeOfDay(date, format: format)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return time }
        if days == 1 { return "yesterday at \(time)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = sameYear ? date.formatted(.dateTime.month(.defaultDigits).day().locale(t3Locale))
            : date.formatted(.dateTime.month(.defaultDigits).day().year().locale(t3Locale))
        return "\(day) \(time)"
    }

    /// `getTimestampFormatter(format, false)`: hour and minute in the locale's cycle, or forced 12 or 24 hours.
    /// Foundation puts a narrow no-break space before AM and PM; Chromium's ICU writes a plain space
    /// ("8:12 AM"), which T3 shows.
    static func timeOfDay(_ date: Date, format: String) -> String {
        let text = switch format {
        case "12-hour": twelveHour.string(from: date)
        case "24-hour": twentyFourHour.string(from: date)
        default: localeTime.string(from: date)
        }
        return text.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private static func formatter(_ template: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = t3Locale
        f.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: t3Locale)
        return f
    }
    private static let twelveHour = formatter("hmma")
    private static let twentyFourHour = formatter("Hmm")
    private static let localeTime = formatter("jmm")
    static var t3Locale: Locale { TimestampFormat.t3Locale }

    /// Rounds to device pixels at 2x, as Blink snaps boxes.
    // ponytail: 2x like Text.swift's baselines; pass the backing scale for 1x screens
    static func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
}

/// What every row view shares: the model for toggles and a cache of parsed markdown.
@MainActor
final class TimelineContext {
    var onMarkdownHeightChange: ((String) -> Void)?
    weak var model: ThreadViewModel?
    /// A row is about to toggle a disclosure (a turn fold, a work group or an entry): the timeline holds it in place.
    var onDisclosure: ((String) -> Void)?
    func disclosure(_ rowId: String?) { if let rowId { onDisclosure?(rowId) } }
    var workspaceRoot: String? { model?.workspaceRoot }
    /// T3's `markdownCwd` (ChatView.tsx `gitCwd`): the thread's worktree, else the project root. File chips resolve against it.
    var markdownCwd: String? { model?.projection?.thread.worktreePath ?? model?.workspaceRoot }
    /// A side chat's timeline: the diff panel shows the route thread, so its file links offer no "Open diff"
    /// (ChatMarkdown.tsx:1076-1083 at 6316, `rightPanelHostRef`).
    var guest = false
    var fastGlimmer = false
    /// Expanded tables, unwrapped code and diagram code of each answer, by message id. They outlive the recycled
    /// Markdown views, as the heights the timeline caches with them do.
    // ponytail: one small entry per answer the reader toggled, never trimmed; trim with `measured` if it ever shows
    var markdownChoices: [String: MarkdownView.LayoutChoices] = [:]
    /// Settled feedback request rows whose report is open, by row id (FeedbackRequestCard.tsx:50-70).
    var feedbackExpanded: Set<String> = []
    var now: () -> Date = Date.init

    let htmlCache = HtmlRenderWebCache()

    /// The timeline hid or changed thread: the pixels and shared HTTP cache go too.
    func releasePages() { htmlCache.setActive(false) }

    isolated deinit {
        releasePages()
        // Long parsed answers are trees of many small arrays; freeing them goes to the background too.
        let dropped = documents.values.map(\.document)
        documents = [:]; streamingParses = [:]
        if dropped.contains(where: { $0.blocks.count >= 1_000 }) {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { withExtendedLifetime(dropped) {} }
        }
    }

    /// How a row's text breaks lines. `sent` is a message the user wrote: breaks kept, HTML as text.
    private enum TextBreaks: Hashable, Sendable {
        case soft, kept, sent
        func parse(_ text: String, math: Bool) -> MarkdownDocument {
            MarkdownDocument(parsing: text, preservesLineBreaks: self != .soft, escapesHTML: self == .sent, math: math)
        }
    }
    private var documents: [String: (text: String, breaks: TextBreaks, math: Bool, document: MarkdownDocument)] = [:]
    /// The parse of each answer that is streaming, which the next token extends.
    private var streamingParses: [String: MarkdownDocument.Incremental] = [:]

    /// Settled text at least this long parses off the main thread (about 30 ms of parsing), and its answer lays out there too.
    static let backgroundBytes = 32_768
    /// A settled text parsed in the background landed: its rows configure again.
    var onDocumentReady: ((String) -> Void)?
    /// The newest text each key wants parsed in the background, and the keys with a parse running.
    private var parsing: [String: (text: String, breaks: TextBreaks, math: Bool)] = [:]
    private var parseRunning: Set<String> = []
    /// Whether `key`'s settled text is still parsing in the background, so its row shows a stand-in.
    func isParsing(_ key: String) -> Bool { parsing[key] != nil }

    /// Parses once per row and text; recycled views reuse the result. While `streaming`, a longer
    /// text reparses only what follows its last finished block; the settled text parses whole once.
    /// With `background` (an answer whose row is keyed by `key` and configures again on `onDocumentReady`), long text
    /// parses off the main thread: until it lands this returns the key's last document, or none.
    // ponytail: unbounded, one entry per message seen; trim to the rows near the viewport if huge threads show it in memory
    func document(_ key: String, _ text: String, lineBreaks keepsBreaks: Bool, sent: Bool = false, streaming: Bool = false, background: Bool = false) -> MarkdownDocument {
        let lineBreaks: TextBreaks = sent ? .sent : keepsBreaks ? .kept : .soft
        // A settled message whose last streamed text was the same still parses whole once: the hit must not
        // come from the incremental parse. A long one keeps its incremental parse, which equals the full parse
        // (`MarkdownIncrementalTests`), so settling doesn't parse a megabyte again.
        // "Render math" (`mathRenderingEnabled`) decides whether TeX parses as formulas, as T3's ChatMarkdown adds remark-math.
        let math = ClientSettingsStore.shared.current.bool("mathRenderingEnabled")
        if let hit = documents[key], hit.text == text, hit.breaks == lineBreaks, hit.math == math {
            if streaming || streamingParses[key] == nil { return hit.document }
            if background, text.utf8.count >= Self.backgroundBytes {
                streamingParses[key] = nil
                return hit.document
            }
        }
        if background, !streaming, text.utf8.count >= Self.backgroundBytes {
            streamingParses[key] = nil
            if let cached = Self.cachedSettled(text, lineBreaks: lineBreaks, math: math) {
                documents[key] = (text, lineBreaks, math, cached)
                return cached
            }
            parseInBackground(key, text, lineBreaks: lineBreaks, math: math)
            return documents[key]?.document ?? MarkdownDocument(blocks: [])
        }
        let document: MarkdownDocument
        if background, streaming, text.utf8.count >= Self.backgroundBytes, !MarkdownDocument.canSplit(text) {
            // A reference definition or an HTML block makes every update parse whole: off the main thread, the newest
            // text at a time, showing the last parse that landed.
            streamingParses[key] = nil
            parseInBackground(key, text, lineBreaks: lineBreaks, math: math)
            return documents[key]?.document ?? MarkdownDocument(blocks: [])
        } else if streaming {
            let parse = MarkdownDocument.parse(text, preservesLineBreaks: lineBreaks != .soft, math: math, extending: streamingParses[key])
            streamingParses[key] = parse
            document = parse.document
        } else {
            streamingParses[key] = nil
            document = Self.settled(text, lineBreaks: lineBreaks, math: math)
        }
        documents[key] = (text, lineBreaks, math, document)
        return document
    }

    /// Long settled messages keep their parse across threads, so switching back to a thread with a 1 MB reply
    /// doesn't parse it again on the main thread (0.13 s each time).
    // ponytail: the last 8 texts of 16 KB or more, FIFO; parse off the main thread if first opens of huge replies matter
    private static var settledParses: [Int: (text: String, breaks: TextBreaks, math: Bool, document: MarkdownDocument)] = [:]
    private static var settledOrder: [Int] = []

    private static func settled(_ text: String, lineBreaks: TextBreaks, math: Bool) -> MarkdownDocument {
        guard text.utf8.count >= 16_384 else { return lineBreaks.parse(text, math: math) }
        if let hit = cachedSettled(text, lineBreaks: lineBreaks, math: math) { return hit }
        let document = lineBreaks.parse(text, math: math)
        remember(text, lineBreaks: lineBreaks, math: math, document)
        return document
    }

    private static func settledHash(_ text: String, _ lineBreaks: TextBreaks, _ math: Bool) -> Int {
        var hasher = Hasher()
        hasher.combine(text)
        hasher.combine(lineBreaks)
        hasher.combine(math)
        return hasher.finalize()
    }

    private static func cachedSettled(_ text: String, lineBreaks: TextBreaks, math: Bool) -> MarkdownDocument? {
        guard let hit = settledParses[settledHash(text, lineBreaks, math)], hit.breaks == lineBreaks, hit.math == math, hit.text == text else { return nil }
        return hit.document
    }

    private static func remember(_ text: String, lineBreaks: TextBreaks, math: Bool, _ document: MarkdownDocument) {
        let hash = settledHash(text, lineBreaks, math)
        if settledParses.updateValue((text, lineBreaks, math, document), forKey: hash) == nil { settledOrder.append(hash) }
        if settledOrder.count > 8 { settledParses[settledOrder.removeFirst()] = nil }
    }

    /// Parses the key's newest text off the main thread, one parse per key at a time, then keeps it and asks the key's
    /// rows to configure again. A parse that lands after newer text arrived still shows, and the newest parses next.
    private func parseInBackground(_ key: String, _ text: String, lineBreaks: TextBreaks, math: Bool) {
        parsing[key] = (text, lineBreaks, math)
        guard parseRunning.insert(key).inserted else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let document = lineBreaks.parse(text, math: math)
            await MainActor.run {
                if text.utf8.count >= 16_384 { Self.remember(text, lineBreaks: lineBreaks, math: math, document) }
                if document.blocks.count >= 1_000 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { withExtendedLifetime(document) {} }
                }
                guard let self else { return }
                self.parseRunning.remove(key)
                guard let wanted = self.parsing[key] else { return }
                self.documents[key] = (text, lineBreaks, math, document)
                if wanted.text == text, wanted.breaks == lineBreaks, wanted.math == math {
                    self.parsing[key] = nil
                } else {
                    self.parseInBackground(key, wanted.text, lineBreaks: wanted.breaks, math: wanted.math)
                }
                self.onDocumentReady?(key)
            }
        }
    }

    func forgetDocuments() {
        let dropped = documents.values.map(\.document)
        documents.removeAll(); streamingParses.removeAll(); parsing.removeAll()
        if dropped.contains(where: { $0.blocks.count >= 1_000 }) {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { withExtendedLifetime(dropped) {} }
        }
    }

    /// Fork from an assistant message when `canForkProjectedAssistantItem` allows it. Capabilities come from
    /// the thread's provider session for its own rows; inherited rows have none, which allows the fork.
    // ponytail: T3 reads the source row's own session (`useV2ItemSupport`); use it if inherited rows fork wrongly
    func forkAction(_ projected: ProjectedTurnItem?) -> (() -> Void)? {
        guard let projected, let model, let onFork = model.onForkFromRun, let run = projected.item.runId,
              let projection = model.projection else { return nil }
        let own = projected.sourceThreadId == projection.thread.id
        let capabilities = own ? ThreadRelationships.providerSession(projection)?["capabilities"] : nil
        guard ThreadRelationships.canFork(projected, capabilities: capabilities) else { return nil }
        let source = projected.sourceThreadId
        return { onFork(source, run) }
    }

    /// `AssistantReplyButton` (TimelineAssistantRows.tsx:256-258, :279-283 at 4928): a finished message with text and a projected item.
    func replyAction(_ message: ChatMessage, projected: ProjectedTurnItem?) -> (() -> Void)? {
        guard let projected, !message.streaming, let onReply = model?.onReplyToResponse,
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return { onReply(message, projected) }
    }
}

extension TimelineItem {
    var messageAuthor: String? {
        guard case .message(let message, _, _, _, _) = row.kind, message.role != .system else { return nil }
        guard message.role == .user else { return "Assistant" }
        let presentation = UserMessagePresentation.resolve(message)
        if presentation.isAutomation { return "Automation" }
        if presentation.attribution == .agent {
            let title = ui.foldTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? "Agent" : title
        }
        return presentation.guestName.map { "\($0) (guest)" } ?? "You"
    }
}

/// Base of every timeline row. A row view is configured from a `TimelineItem` and measures itself
/// for a width; it never owns expand state. Hover drives the hover-only timestamps and buttons.
@MainActor
class TimelineRowView: DSView, FocusWithinObserver, HoverSyncPointerClient {
    var item: TimelineItem?
    /// The row kind this view class draws; it goes back to that kind's pool.
    var kind: TimelineView.Kind?
    /// Sitting in the timeline's pool; a pooled view must never be recycled twice.
    var pooled = false
    /// `TimelineView.reviveGeneration` when the view was pooled: it may come back to the same item unconfigured
    /// only while nothing reconfigured the rows since.
    var pooledGeneration = -1
    var context: TimelineContext!

    /// Clicks on the background of the row land here when the whole row is a button.
    var onClick: (() -> Void)?

    private var trackingArea: NSTrackingArea?
    private(set) var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        clipsToBounds = true
    }

    func configure(_ item: TimelineItem) { self.item = item }
    func height(forWidth width: CGFloat) -> CGFloat { 0 }

    // A row that is one button (a fold, a work group header) is one element for VoiceOver; other rows stay
    // transparent so their text and controls are reachable.
    override func isAccessibilityElement() -> Bool { onClick != nil || item?.messageAuthor != nil }
    override func accessibilityRole() -> NSAccessibility.Role? {
        if item?.messageAuthor != nil { return .group }
        let role = super.accessibilityRole()
        return onClick != nil && (role == nil || role == .group || role == .unknown) ? .button : role
    }
    override func accessibilityLabel() -> String? {
        if let explicit = super.accessibilityLabel(), !explicit.isEmpty { return explicit }
        return item?.messageAuthor ?? (onClick != nil ? ControlView.drawnText(in: self) : nil)
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    /// Resets hover when the view is recycled.
    override func prepareForReuse() {
        super.prepareForReuse()
        setContentVisible(false)
        if hovered || focusWithin { hovered = false; focusWithin = false; hoverChanged() }
    }

    func setContentVisible(_ visible: Bool) {
        func visit(_ view: NSView) {
            if let markdown = view as? MarkdownView { markdown.setMediaVisible(visible); return }
            for child in view.subviews { visit(child) }
        }
        visit(self)
    }

    /// Paints find in thread's matches in this row's Markdown; `occurrence` is the active match's index in the row,
    /// numbered as the server numbers them. Only messages and plans are searchable (`data-thread-find-text`).
    func applyThreadFind(query: String, occurrence: Int?) {
        func walk(_ view: NSView) {
            if let markdown = view as? MarkdownView {
                markdown.threadFindQuery = query
                markdown.threadFindOccurrence = occurrence
            }
            view.subviews.forEach(walk)
        }
        walk(self)
    }

    /// The active match in this row's coordinates, nil when the row has none on screen. A row that folds the match
    /// away opens first and returns nil; the timeline asks again after it lays out.
    func activeFindRect() -> CGRect? {
        func walk(_ view: NSView) -> CGRect? {
            if let markdown = view as? MarkdownView, let rect = markdown.activeFindRect() { return markdown.convert(rect, to: self) }
            for child in view.subviews { if let rect = walk(child) { return rect } }
            return nil
        }
        return walk(self)
    }

    func hoverChanged() {}

    /// The row's `transition-*` class: what fades when hover or focus restyles it. Recycling snaps.
    var hoverTransitions: Motion.Transition { [] }
    private func pointerChanged() { Motion.transitioning(hoverTransitions) { hoverChanged() } }

    /// A row whose reveal covers only part of it (T3 puts `group/<name>` on an inner element, or on
    /// each work line) also hears pointer moves and reads `pointer` in `hoverChanged`.
    var tracksPointerMoves: Bool { false }
    /// The pointer in row coordinates while the row is hovered.
    var pointer: NSPoint? {
        guard hovered, let window else { return nil }
        return convert(window.mouseLocationOutsideOfEventStream, from: nil)
    }
    override func mouseMoved(with event: NSEvent) {
        if tracksPointerMoves { pointerChanged() } else { super.mouseMoved(with: event) }
    }
    func hoverPointerMoved() { if tracksPointerMoves, hovered { pointerChanged() } }

    /// A control in the row has keyboard focus (`group-focus-within`).
    private(set) var focusWithin = false
    func focusWithinChanged(_ focused: Bool) {
        guard focused != focusWithin else { return }
        focusWithin = focused
        pointerChanged()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        if tracksPointerMoves { options.insert(.mouseMoved) }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { if !hovered { hovered = true; pointerChanged() } }
    override func mouseExited(with event: NSEvent) { if hovered { hovered = false; pointerChanged() } }

    override func mouseUp(with event: NSEvent) {
        guard let onClick, bounds.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseUp(with: event) }
        onClick()
    }

    override func mouseDown(with event: NSEvent) { if onClick == nil { super.mouseDown(with: event) } }

    /// Fades hover-only views (`transition-opacity duration-200`, or instant).
    static func reveal(_ views: [NSView], _ on: Bool, duration: TimeInterval = 0.2) {
        HoverReveal.fade(views, visible: on, duration: duration)
    }
}

/// A layer-only rectangle: fills, hairlines and cards without a backing store.
final class FillView: DSView {
    var fill: NSColor? {
        didSet {
            // Inside `Motion.transitioning` the fill fades now; `updateLayer` then sets the same color.
            if window != nil, Motion.activeTransitions.contains(.background) { Motion.setBackground(layer, fill?.cgColor(in: self)) }
            needsDisplay = true
        }
    }
    var border: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { layer?.cornerRadius = radius; if joinedTop || joinedBottom { needsLayout = true } } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    /// The fill takes no clicks; what sits inside it (a user bubble's file chips) still does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// The right-hand corners that meet a neighbour and tighten to `joinedRadius`: a burst of your
    /// messages joins at `rounded-tr-md` and `rounded-br-md` (TimelineUserMessageRow.tsx:919-920 at 4928).
    var joinedTop = false { didSet { if joinedTop != oldValue { needsLayout = true } } }
    var joinedBottom = false { didSet { if joinedBottom != oldValue { needsLayout = true } } }
    /// `rounded-md`, `calc(var(--radius) - 2px)`.
    var joinedRadius: CGFloat = 6

    private var drawnRadius: CGFloat {
        ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? DitherChrome.radius(radius) : radius
    }

    /// The fill when a corner is joined: a shape, since a layer mask doesn't show in `render(in:)` snapshots and
    /// `cornerRadius` takes one radius.
    private var joinedFill: CAShapeLayer?

    override func layout() {
        super.layout()
        syncJoinedFill()
    }

    private func syncJoinedFill() {
        guard let layer else { return }
        let joined = joinedTop || joinedBottom
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard joined else {
            if let joinedFill { joinedFill.removeFromSuperlayer(); self.joinedFill = nil; layer.cornerRadius = drawnRadius; needsDisplay = true }
            return
        }
        // The shape draws every corner; the layer's clip goes square, which the bubble's padding keeps empty.
        layer.cornerRadius = 0
        let shape = joinedFill ?? CAShapeLayer()
        if joinedFill == nil { layer.insertSublayer(shape, at: 0); joinedFill = shape }
        let r = drawnRadius, j = min(r, joinedRadius)
        shape.frame = layer.bounds
        shape.fillColor = fill?.cgColor(in: self)
        shape.path = Self.roundedPath(layer.bounds, topLeft: r, topRight: joinedTop ? j : r,
                                      bottomRight: joinedBottom ? j : r, bottomLeft: r, flipped: isFlipped)
        layer.backgroundColor = nil
    }

    /// A rectangle with its own radius per visual corner; `flipped` puts the top at `minY`.
    static func roundedPath(_ rect: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat, flipped: Bool) -> CGPath {
        // In unflipped space the visual top is maxY, so swap the radii and draw as if flipped.
        let (tl, tr, br, bl) = flipped ? (topLeft, topRight, bottomRight, bottomLeft) : (bottomLeft, bottomRight, topRight, topLeft)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + tr), radius: tr)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - br, y: rect.maxY), radius: br)
        p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bl), radius: bl)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + tl, y: rect.minY), radius: tl)
        p.closeSubpath()
        return p
    }

    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor(in: self)
        layer?.borderColor = border?.cgColor(in: self)
        layer?.borderWidth = border == nil ? 0 : 1
        layer?.cornerRadius = drawnRadius
        if joinedTop || joinedBottom || joinedFill != nil { syncJoinedFill() }
    }
}

/// A text label whose sweeping highlight copies `live-tool-shine` (index.css:521-548): the label in
/// `secondaryLabel`, a copy in `foreground` shown through a 72px band that crosses it in 2.2s (0.88s in Fast mode),
/// 30 steps. Core Animation runs it, and only while the label is visible.
final class ShineLabelView: DSView {
    let base = LabelView()
    private let bright = LabelView()
    private let band = CAGradientLayer()
    private var loop: LoopingAnimation?

    var fastMode = false {
        didSet {
            guard fastMode != oldValue else { return }
            band.removeAnimation(forKey: "shine")
            loop?.update()
        }
    }
    var sweepDuration: TimeInterval { fastMode ? 2.2 / 2.5 : 2.2 }

    /// Read wire option selections as well as the legacy object form. Codex calls its fast tier
    /// `priority` on some servers and `fast` on others.
    static func usesFastMode(_ selection: ModelSelection?) -> Bool {
        let options = selection?.optionSelections ?? []
        let fast = options.first { $0.id == "fastMode" }?.value == .bool(true)
        let tier = options.first { $0.id == "serviceTier" }?.value
        return fast || tier == .string("priority") || tier == .string("fast")
    }

    var text: String {
        get { base.text }
        set { base.text = newValue; bright.text = newValue }
    }

    var shining = false { didSet { if shining != oldValue { bright.isHidden = !shining; loop?.update() } } }

    /// Both copies take the font and line height, or the bright one drew at its own size over the base.
    var font: NSFont {
        get { base.font }
        set { base.font = newValue; bright.font = newValue }
    }
    var lineHeight: CGFloat? {
        get { base.lineHeight }
        set { base.lineHeight = newValue; bright.lineHeight = newValue }
    }

    /// `shine` is `live-tool-shine` on live tool rows. `focus` is `live-activity-focus` (index.css:556-622),
    /// the band over Thinking and the compaction row (`ActivityShimmerOverlay`, MessagesTimeline.tsx:3681):
    /// a 72px window with soft edges that travels from -72px to the label's width + 72px.
    enum Style { case shine, focus }
    var style = Style.shine {
        didSet {
            guard style != oldValue else { return }
            switch style {
            case .shine:
                band.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
                band.locations = nil
            case .focus:
                Self.makeFocusBand(band)
            }
            band.removeAnimation(forKey: "shine")
            loop?.update()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for label in [base, bright] {
            label.font = TL.font(14)
            label.lineHeight = TL.relaxed
            addSubview(label)
        }
        base.color = TL.c(\.secondaryLabel)
        // Work rows and the Working line sit right on Redesign's art.
        bright.color = TL.c(\.foreground)
        bright.isHidden = true
        band.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        bright.layer?.mask = band
        loop = LoopingAnimation(view: self, key: "shine", layer: { [weak self] in self?.shining == true ? self?.band : nil }) { [weak self] in
            let width = self?.bright.bounds.width ?? 0
            // `focus` moves its band by the overlay's own width, the label plus 9rem.
            return Self.sweep(to: self?.style == .focus ? width + 108 : width + 36, duration: self?.sweepDuration ?? 2.2)
        }
    }

    /// `live-activity-focus`'s soft-edged 72px window.
    static func makeFocusBand(_ band: CAGradientLayer) {
        band.colors = [0, 0.12, 0.55, 1, 0.55, 0.12, 0].map { CGColor(gray: 0, alpha: $0) }
        // 0, .675, 1.575, 2.25, 2.925, 3.825 and 4.5rem of the 4.5rem window.
        band.locations = [0, 0.15, 0.35, 0.5, 0.65, 0.85, 1]
    }

    /// The band's endless trip from -36 to `to`, in T3's 30 held steps (index.css:545, 604), at the user's 2.5 times
    /// faster sweep.
    static func sweep(to: CGFloat, duration: TimeInterval) -> CAKeyframeAnimation {
        let from: CGFloat = -36
        let a = CAKeyframeAnimation(keyPath: "position.x")
        a.values = (0..<30).map { from + (to - from) * CGFloat($0) / 30 }
        a.keyTimes = (0...30).map { NSNumber(value: Double($0) / 30) }
        a.calculationMode = .discrete
        a.duration = duration
        a.repeatCount = .infinity
        return a
    }

    var textWidth: CGFloat { base.textWidth }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        base.frame = bounds
        bright.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        band.frame = CGRect(x: -72, y: 0, width: 72, height: bounds.height)
        CATransaction.commit()
        band.removeAnimation(forKey: "shine")
        loop?.update()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); loop?.windowChanged() }
    override func viewDidHide() { super.viewDidHide(); loop?.update() }
    override func viewDidUnhide() { super.viewDidUnhide(); loop?.update() }
}

extension ProjectedTurnItem {
    /// A string field of the raw item.
    func string(_ key: String) -> String? { item.raw[key]?.stringValue }
}
