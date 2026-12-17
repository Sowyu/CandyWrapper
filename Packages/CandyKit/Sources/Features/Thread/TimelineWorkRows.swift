import AppKit
import DesignSystem
import T3Protocol
import T3Store

// MARK: - Icons and details

@MainActor
enum WorkIcons {
    /// Muted icons: `iconMuted` at 70% opacity, and `brightness-60` in light mode (MessagesTimeline.tsx:4978).
    static var muted: NSColor {
        let base = TL.c(\.iconMuted)
        return NSColor(name: nil) { appearance in
            var out = base
            appearance.performAsCurrentDrawingAppearance {
                let c = base.usingColorSpace(.displayP3) ?? base
                out = appearance.isDark ? c.withAlphaComponent(0.7)
                    : NSColor(displayP3Red: c.redComponent * 0.6, green: c.greenComponent * 0.6, blue: c.blueComponent * 0.6, alpha: 0.7)
            }
            return out
        }
    }

    /// `toolGroupSummaryIconName` (MessagesTimeline.tsx:4051-4092).
    static func summary(_ kind: ToolGroupSummaryKind) -> IconName {
        switch kind {
        case "pull-request", "link-pr", "unlink-pr", "list-prs", "watch-pr", "unwatch-pr": .gitPullRequestArrow
        case "read": .eye
        case "edit": .squarePen
        case "command": .terminal
        case "thread-create": .brandT3Wordmark
        case "browser": .brandBrowserApp
        case "device": .smartphone
        case "search": .globe
        case "code-search": .search
        case "other": .wrench
        case "reasoning": .brain
        case "agent-tool": .bot
        case "tone-tool": .zap
        default: .hammer // dynamic-tool, update, mixed
        }
    }

    /// A T3 tool's `icon` (t3McpToolPresentation.ts): the wordmark, the browser app glyph, a phone or a pull request.
    static func tool(_ icon: String?) -> IconName? {
        switch icon {
        case "t3-code": .brandT3Wordmark
        case "browser": .brandBrowserApp
        case "device": .smartphone
        case "pull-request": .gitPullRequestArrow
        default: nil
        }
    }

    /// `workEntryIconName` (MessagesTimeline.tsx:5267-5303), first match wins.
    // ponytail: favicons and themed app logos (`ToolActivityIcon`) fall back to lucide glyphs; port them with provider tool sources
    static func entry(_ e: WorkLogEntry) -> IconName {
        if e.itemType == .notification {
            let raw = e.projectedItem?.item
            if raw?.string("outcome") == "failed" { return .circleAlert }
            switch NotificationSource.kind(raw?["source"]) {
            case "subagent", "delegated_task": return .bot
            case "command": return .terminal
            case "monitor": return .eye
            case "background_task": return .zap
            case "system": return .brandT3Wordmark // MessagesTimeline.tsx:5325-5326 in 2994
            default: break
            }
        }
        // An info notice gets the zap, any other the alert (TimelineWorkEntryRow.logic.ts:170-175 at 4928, #23506).
        if e.itemType == .systemNotice { return e.projectedItem?.item.string("level") == "info" ? .zap : .circleAlert }
        if e.itemType == .userInputRequest || e.itemType == .approvalRequest { return .messageCircle }
        if let icon = tool(WorkLog.toolPresentation(e)?.icon) { return icon }
        let action = WorkLog.toolGroupAction(e)
        if action != .other { return summary(action.rawValue) }
        if e.itemType == .dynamicTool { return .wrench }
        if e.itemType == .subagent { return .bot }
        switch e.tone {
        case .error: return .circleAlert
        case .thinking: return .brain
        case .info: return .check
        default: return .zap
        }
    }
}

// MARK: - One work log line

/// `WorkLogRow` + `WorkLogLine` (WorkLog.tsx:52-100): a 24px line with a 24px icon cell, `gap-1.5`,
/// a truncated label, the hover timestamp and a chevron cell when the row expands.
final class WorkLineView: DSView {
    enum Style { case tool, plain, destructive, warning }

    private var iconView = IconView(name: .zap, size: 16)
    /// Dither's working mark in the icon slot (the Thinking row).
    private var dotGrid: DotGridSpinnerView?
    var showsDotGrid = false {
        didSet {
            guard showsDotGrid != oldValue else { return }
            if showsDotGrid, dotGrid == nil {
                let g = DotGridSpinnerView(frame: NSRect(x: 4, y: 4, width: 16, height: 16))
                g.color = WorkIcons.muted
                addSubview(g)
                dotGrid = g
            } else if !showsDotGrid { dotGrid?.removeFromSuperview(); dotGrid = nil }
            iconView.isHidden = showsDotGrid || providerIcon != nil
        }
    }
    /// A starting provider's logo in the icon slot (`ProviderStartingIcon`, ProviderStartingIcon.tsx:51-66, `size-4`),
    /// at `opacity-70` because the row is not highlighted (TimelineWorkGroupRows.tsx:581-582). Redesign draws the
    /// provider's mono glyph in the work icons' muted color, as its model chip does, so it reads with the dot grid.
    private var providerIcon: (key: String, view: NSView)?
    func setProviderIcon(_ driver: String?, redesign: Bool) {
        let key = driver.map { "\($0)|\(redesign)" }
        if providerIcon?.key != key {
            providerIcon?.view.removeFromSuperview()
            providerIcon = nil
            if let driver, let key {
                let view = redesign ? ProviderIcon.make(driver: driver, displayName: driver, size: 16, color: WorkIcons.muted, model: true)
                    : ProviderIcon.make(driver: driver, displayName: driver, size: 16)
                view.alphaValue = redesign ? 1 : 0.7
                addSubview(view)
                providerIcon = (key, view)
                needsLayout = true
            }
        }
        iconView.isHidden = showsDotGrid || providerIcon != nil
    }
    private var iconName: IconName = .zap
    let label = ShineLabelView()
    private let time = LabelView("", font: TL.tabular(12), color: TL.c(\.mutedForeground))
    private let chevron = IconView(name: .chevronRight, size: 12)
    private var expanded = false
    /// "Open chat" after a created thread's label (MessagesTimeline.tsx:5674-5687, `text-sm text-primary`).
    private var trailingAction: ThreadStatusLineAction?
    /// A `t3_thread_read` row names its thread: the label holds `Read thread “`, then the linked title
    /// (`text-foreground`, underlined on hover) and the closing quote (ThreadReadLabel, :3930-3958).
    private var threadLink: ThreadStatusLineAction?
    private let threadLinkClose = LabelView("\u{201D}", font: TL.font(14), color: TL.c(\.secondaryLabel))
    /// An MCP sign-in notice's "Sign in" (`InlineButton`, medium foreground, underlined on hover) or "Signed in"
    /// (`text-sm text-success-foreground`), `gap-1.5` after the label, which then only truncates
    /// (McpSignInAction.tsx:106-125, TimelineWorkEntryRow.tsx:455-466, 595-640 at 5258).
    private var signIn: ThreadStatusLineAction?
    private var signedIn: LabelView?
    private var mcpOffer: ThreadStatusLineAction?
    private var mcpTurnedOff: LabelView?
    private var note: LabelView?


    var showsTime = false { didSet { if showsTime != oldValue { time.alphaValue = showsTime ? 1 : 0; needsLayout = true } } }
    /// Without anything to expand there is no chevron cell (#35549).
    var expandable = false { didSet { chevron.isHidden = !expandable; if expandable != oldValue { needsLayout = true } } }
    /// The trailing slot holds only the timestamp, flush right, with no chevron cell (a failed error's row,
    /// MessagesTimeline.tsx:5444-5450).
    var timeOnlyTrailing = false { didSet { if timeOnlyTrailing != oldValue { needsLayout = true } } }

    /// `transition-transform duration-200`, `rotate-90` when open (MessagesTimeline.tsx:5713-5716).
    private func updateChevron(animated: Bool) {
        chevron.isHidden = !expandable
        chevron.setRotation(expanded ? 90 : 0, motion: animated ? .ease(0.2) : .none)
        updateChevronReveal()
    }

    /// The pointer is on this line. At 6316 the default look shows the chevron only on hover, focus and while open
    /// (#53137 285ca4f7d7); Redesign keeps it.
    var revealed = false { didSet { if revealed != oldValue { updateChevronReveal() } } }
    private func updateChevronReveal() {
        chevron.alphaValue = revealed || expanded || ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 1 : 0
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(label)
        time.lineHeight = 16
        time.alphaValue = 0
        addSubview(time)
        chevron.strokeColor = WorkIcons.muted
        addSubview(chevron)
    }

    /// The row takes clicks (it toggles the entry), except on the line's own buttons.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        for control in [trailingAction, threadLink, signIn] {
            if let control, !control.isHidden, control.frame.contains(local) { return control }
        }
        return nil
    }

    func setTrailingAction(_ title: String?, _ action: (@MainActor () -> Void)?) {
        if title != nil, trailingAction == nil {
            let a = ThreadStatusLineAction()
            a.label.font = TL.font(14)
            a.label.lineHeight = 24
            a.tone = .primary
            addSubview(a)
            trailingAction = a
        }
        trailingAction?.isHidden = title == nil
        trailingAction?.label.text = title ?? ""
        trailingAction?.setAccessibilityLabel(title)
        trailingAction?.action = action
        needsLayout = true
    }

    /// The label's text runs past its frame (`scrollWidth > clientWidth`).
    var labelCutOff: Bool { ceil(label.textWidth) + 1 > label.frame.width + 0.5 }

    /// nil hides it, false offers Sign in, true says Signed in.
    func setSignIn(_ state: Bool?, server: String, _ action: (@MainActor () -> Void)?) {
        if state == false, signIn == nil {
            let a = ThreadStatusLineAction()
            a.label.font = TL.font(14, .medium)
            a.label.lineHeight = 24
            a.tone = .foreground
            a.label.text = "Sign in"
            addSubview(a)
            signIn = a
        }
        if state == true, signedIn == nil {
            let l = LabelView("Signed in", font: TL.font(14), color: TL.c(\.successForeground))
            l.lineHeight = 24
            addSubview(l)
            signedIn = l
        }
        signIn?.isHidden = state != false
        signIn?.action = action
        signIn?.setAccessibilityLabel("Sign in to \(server)")
        signedIn?.isHidden = state != true
        needsLayout = true
    }

    /// After Sign in, `gap-1.5`: "Turn off" for the agent's own server or "Don't ask again" for one T3 gives agents
    /// (`InlineButton`); a turned-off server reads "Turned off" (muted) in place of Sign in (6316 McpSignInAction.tsx:62-112).
    func setMcpOffer(_ offer: McpNoticeState.Offer?, turnedOff: Bool, server: String, _ action: @escaping @MainActor (McpNoticeState.Offer) -> Void) {
        if offer != nil, mcpOffer == nil {
            let a = ThreadStatusLineAction()
            a.label.font = TL.font(14, .medium)
            a.label.lineHeight = 24
            a.tone = .foreground
            addSubview(a)
            mcpOffer = a
        }
        if turnedOff, mcpTurnedOff == nil {
            let l = LabelView("Turned off", font: TL.font(14), color: TL.c(\.mutedForeground))
            l.lineHeight = 24
            addSubview(l)
            mcpTurnedOff = l
        }
        if let offer, let a = mcpOffer {
            a.label.text = offer == .turnOff ? "Turn off" : "Don't ask again"
            a.setAccessibilityLabel(offer == .turnOff ? "Turn off \(server) for agents in T3 Code" : "Don't ask to sign in to \(server) again")
            a.action = { action(offer) }
        }
        mcpOffer?.isHidden = offer == nil || turnedOff
        mcpTurnedOff?.isHidden = !turnedOff
        if turnedOff { signIn?.isHidden = true }
        needsLayout = true
    }

    /// A muted note after the label, like "Approved for Unrestricted"; nil hides it.
    func setNote(_ text: String?) {
        if text != nil, note == nil {
            let l = LabelView("", font: TL.font(14), color: TL.c(\.mutedForeground))
            l.lineHeight = 24
            addSubview(l)
            note = l
        }
        note?.text = text ?? ""
        note?.isHidden = text == nil
        needsLayout = true
    }

    /// A command notice's outcome, flush after its truncating command so it stays visible
    /// (TimelineWorkEntryRow.tsx `commandNotice` at 6347, #57355); nil hides it.
    private var suffix: LabelView?
    func setSuffix(_ text: String?) {
        if text != nil, suffix == nil {
            let l = LabelView("", font: label.font, color: label.base.color)
            l.lineHeight = 24
            addSubview(l)
            suffix = l
        }
        suffix?.font = label.font
        suffix?.color = label.base.color
        suffix?.text = text ?? ""
        suffix?.isHidden = text == nil
        needsLayout = true
    }

    /// Shows `prefix “title”` with the title opening its thread; nil restores the plain label.
    func setThreadLink(prefix: String?, title: String?, _ action: (@MainActor () -> Void)?) {
        if let prefix, let title {
            if threadLink == nil {
                let l = ThreadStatusLineAction()
                l.label.font = TL.font(14)
                l.label.lineHeight = 24
                l.tone = .foreground
                threadLinkClose.lineHeight = 24
                addSubview(l)
                addSubview(threadLinkClose)
                threadLink = l
            }
            label.text = prefix + " \u{201C}"
            threadLink?.label.text = title
            threadLink?.setAccessibilityLabel(title)
            threadLink?.action = action
        }
        threadLink?.isHidden = prefix == nil || title == nil
        threadLinkClose.isHidden = threadLink?.isHidden ?? true
        needsLayout = true
    }

    func configure(icon: IconName, text: String, style: Style, failed: Bool = false, time timestamp: T3Timestamp?, expanded: Bool, active: Bool = false, now: Date, animated: Bool = false) {
        if icon != iconName {
            iconView.removeFromSuperview()
            iconView = IconView(name: icon, size: 16)
            iconName = icon
            addSubview(iconView)
            iconView.isHidden = showsDotGrid || providerIcon != nil
        }
        switch style {
        // The text takes the readable foreground shade, the icon keeps the status color (TimelineWorkEntryRow.tsx:525-532 at 6347, #34660).
        case .destructive:
            iconView.strokeColor = TL.c(\.destructive)
            label.base.color = TL.c(\.destructiveForeground)
            label.font = TL.font(14, .medium)
        case .warning:
            iconView.strokeColor = TL.c(\.warning)
            label.base.color = TL.c(\.warningForeground)
            label.font = TL.font(14, .medium)
        case .tool, .plain:
            iconView.strokeColor = failed ? TL.c(\.toolErrorIcon, 0.4) : WorkIcons.muted
            label.base.color = style == .tool ? TL.c(\.secondaryLabel) : TL.c(\.foreground, 0.8)
            label.font = TL.font(14)
        }
        label.text = text
        label.base.prefixColor = nil
        label.shining = active
        time.text = TL.dayAwareTimestamp(timestamp, now: now)
        self.expanded = expanded
        updateChevron(animated: animated)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 24
        iconView.frame = NSRect(x: 4, y: 4, width: 16, height: 16)
        dotGrid?.frame = iconView.frame
        providerIcon?.view.frame = iconView.frame
        // Trailing slot, right to left: the timestamp flush right while shown, then the chevron cell (16) only when
        // the row expands, `gap-1.5` apart (TimelineWorkEntryRow.tsx:627-637 at 4928, #35549).
        var right = bounds.width
        let timeWidth = showsTime ? ceil(time.textWidth) : 0
        time.frame = NSRect(x: right - 3 - timeWidth, y: 4, width: timeWidth, height: 16)
        if showsTime { right = time.frame.minX - 6 }
        let chevronX = expandable && !timeOnlyTrailing ? right - 16 : right
        chevron.frame = NSRect(x: chevronX + 2, y: 6, width: 12, height: 12)
        if expandable && !timeOnlyTrailing { right = chevronX - 6 }
        if let a = trailingAction, !a.isHidden {
            let w = a.preferredWidth
            a.frame = NSRect(x: right - w, y: 0, width: w, height: h)
            right = a.frame.minX - 6
        }
        let after: NSView? = signIn.flatMap { $0.isHidden ? nil : $0 } ?? signedIn.flatMap { $0.isHidden ? nil : $0 }
            ?? mcpTurnedOff.flatMap { $0.isHidden ? nil : $0 } ?? note.flatMap { $0.isHidden ? nil : $0 }
        func width(_ v: NSView?) -> CGFloat { (v as? ThreadStatusLineAction)?.preferredWidth ?? (v as? LabelView).map { ceil($0.textWidth) + 1 } ?? 0 }
        let afterWidth = width(after)
        let offer = mcpOffer.flatMap { $0.isHidden ? nil : $0 }
        let offerWidth = offer == nil ? 0 : width(offer) + 6
        let suffixWidth = suffix.flatMap { $0.isHidden ? nil : ceil($0.textWidth) + 1 } ?? 0
        let labelRoom = right - 30 - (after == nil ? 0 : afterWidth + 6) - offerWidth - suffixWidth
        label.frame = NSRect(x: 30, y: 0, width: max(0, min(ceil(label.textWidth) + 1, labelRoom)), height: h)
        if suffixWidth > 0 {
            suffix?.frame = NSRect(x: min(label.frame.maxX, 30 + label.textWidth), y: 0, width: suffixWidth, height: h)
        }
        after?.frame = NSRect(x: label.frame.maxX + 6, y: 0, width: afterWidth, height: h)
        offer?.frame = NSRect(x: (after?.frame.maxX ?? label.frame.maxX) + 6, y: 0, width: offerWidth - 6, height: h)
        if let link = threadLink, !link.isHidden {
            // The three runs sit flush, as inline text does.
            let closeWidth = ceil(threadLinkClose.textWidth) + 1
            let x = min(label.frame.maxX, 30 + label.textWidth)
            link.frame = NSRect(x: x, y: 0, width: max(0, min(link.preferredWidth, right - closeWidth - x)), height: h)
            threadLinkClose.frame = NSRect(x: min(link.frame.maxX, x + link.label.textWidth), y: 0, width: closeWidth, height: h)
        }
    }
}

// MARK: - Rows

/// Shared by the work rows: the `WorkLogBlock` bottom padding. Each work line is its own
/// `group/timeline-row` (WorkLog.tsx:78), so hover reveals one line's timestamp, at once with no
/// fade (`TimelineRowTimestamp`, MessagesTimeline.tsx:2658-2695). Live and thinking rows have none.
class WorkRowBase: TimelineRowView {
    var lines: [WorkLineView] = []

    /// `pb-2` standalone, nothing when another work row follows.
    var blockPadding: CGFloat { item?.row.continuesWorkLog == true ? 0 : 8 }

    func line(_ i: Int) -> WorkLineView {
        while lines.count <= i {
            let l = WorkLineView()
            addSubview(l)
            lines.append(l)
        }
        lines[i].label.fastMode = context.fastGlimmer
        lines[i].isHidden = false
        return lines[i]
    }

    func hideLines(from i: Int) { for l in lines.dropFirst(i) { l.isHidden = true } }

}

/// A `work` row: one tool call (`py-0.5`), or the open body of a group (`py-0` lines, `pb-1`).
final class WorkRowView: WorkRowBase {
    private var commandContentVisible = true
    private var commandTasks: [String: Task<Void, Never>] = [:]
    /// Finished outputs this row shows from the model's store, without a stream.
    private var heldOutputs: Set<String> = []
    deinit { commandTasks.values.forEach { $0.cancel() } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncCommandStreams()
    }
    override func viewDidHide() { super.viewDidHide(); syncCommandStreams() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncCommandStreams() }
    private func syncCommandStreams() {
        let wanted = !commandContentVisible || window == nil || pooled || isHiddenOrHasHiddenAncestor || context.model?.commandOutputEnabled != true ? [] : entries.filter {
            $0.open && $0.entry.itemType == .commandExecution
        }.map(\.entry)
        let ids = Set(wanted.map(\.id))
        for (id, task) in commandTasks where !ids.contains(id) {
            task.cancel(); commandTasks[id] = nil; context.model?.forgetCommandOutput(id)
        }
        for id in heldOutputs where !ids.contains(id) { heldOutputs.remove(id); context.model?.forgetCommandOutput(id) }
        guard let model = context.model, let subscribe = model.commandOutput else { return }
        for entry in wanted where commandTasks[entry.id] == nil && !heldOutputs.contains(entry.id) {
            if model.holdsFinishedCommandOutput(entry.id) { heldOutputs.insert(entry.id); continue }
            guard let row = entry.projectedItem else { continue }
            let id = entry.id
            commandTasks[id] = subscribe(row.sourceThreadId.rawValue, row.sourceItemId.rawValue) { [weak self, weak model] result in
                guard self?.commandTasks[id] != nil else { return }
                model?.receiveCommandOutput(id, result)
            }
        }
    }

    private var details: [WorkDetailView] = []
    private var groupImages: [WorkImage] = []
    private var entries: [(entry: WorkLogEntry, detail: WorkDetail, open: Bool)] = []
    private var isGroupBody = false
    /// Subagent notification cards by entry index (`SimpleWorkEntryRow`); nil draws the work line.
    private var cards: [SubagentLineView?] = []
    /// An open thought's markdown by entry index (`ReasoningTraceContent`, MessagesTimeline.tsx:5739).
    private var traces: [ReasoningTraceView?] = []
    /// A group body of only thoughts draws them as one trace and no lines (MessagesTimeline.tsx:3447-3449).
    private var groupTrace: ReasoningTraceView?
    private(set) var traceOnly = false

    private func trace(_ i: Int) -> ReasoningTraceView {
        while traces.count <= i { traces.append(nil) }
        if let t = traces[i] { t.isHidden = false; return t }
        let t = ReasoningTraceView()
        addSubview(t)
        traces[i] = t
        return t
    }

    private func hasTrace(_ i: Int) -> Bool { i < traces.count && traces[i]?.isHidden == false }

    /// A failed error's message and Retry, by entry index (MessagesTimeline.tsx:5419-5469).
    private var failures: [WorkFailureView?] = []

    private func failure(_ i: Int) -> WorkFailureView? { i < failures.count && failures[i]?.isHidden == false ? failures[i] : nil }

    /// A failed error item takes T3's error branch: no inspector, the message below, a usage limit without it.
    private static func failedError(_ e: WorkLogEntry) -> (message: String?, runId: RunId?)? {
        guard let item = e.projectedItem?.item, item.type == .error, item.status == .failed else { return nil }
        let warning = item["failure"]?["class"]?.stringValue == "usage_limit"
        return (warning ? nil : item["failure"]?["message"]?.stringValue ?? "", item.runId)
    }

    /// A failed error's heading is its own label ("Provider error"), not the display label, which is the message
    /// shown below it; a usage limit reads "Usage limit reached." with the reset time (MessagesTimeline.tsx:5414-5420).
    static func failedErrorLabel(_ e: WorkLogEntry) -> String? {
        guard let item = e.projectedItem?.item, item.type == .error, item.status == .failed else { return nil }
        guard item["failure"]?["class"]?.stringValue == "usage_limit" else { return e.label }
        let reset = item["failure"]?["resetAt"]?.stringValue
            .map { UsageTime.upcoming($0, nowMs: Int64(Date().timeIntervalSince1970 * 1000)) }.flatMap { $0.isEmpty ? nil : $0 }
        return "Usage limit reached." + (reset.map { " Retry after \($0)." } ?? "")
    }

    /// The row opens: an inspector to show, or a thought with text (`canExpandProjectedItem`, :5552-5561).
    /// A system notice with a message: its details repeat the row, so it expands only when the row cuts its text
    /// off, and it shows no timestamp, so hovering never moves Sign in (TimelineWorkEntryRow.tsx:311-324, 517-519,
    /// 645-648 at 5258, #40076).
    private func isNotice(_ i: Int) -> Bool {
        guard let item = entries[i].entry.projectedItem?.item else { return false }
        return item.type == .systemNotice && item.string("message") != nil
    }
    private var noticeCutOff: Set<Int> = []

    private func expandable(_ i: Int) -> Bool {
        let e = entries[i].entry
        if Self.failedError(e) != nil { return false }
        if isNotice(i), !noticeCutOff.contains(i) { return false }
        // 6316 TimelineWorkEntryRow.tsx:672-675: a previewed thought opens even with a blank preview.
        return !entries[i].detail.isEmpty || (e.itemType == .reasoning && (!(e.detail?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || e.projectedItem.map { TurnItemDetail.needsFetch($0.item) } == true))
    }

    override func configure(_ item: TimelineItem) {
        // The same row reconfigured in place: an entry's chevron turns instead of snapping.
        let sameRow = self.item?.id == item.id
        if !sameRow { noticeCutOff = [] }
        super.configure(item)
        guard case .work(let grouped, let isGroup, let displayLabel) = item.row.kind else { return }
        isGroupBody = isGroup
        let root = context.workspaceRoot
        entries = grouped.map { e in
            let label = (!isGroup ? displayLabel : nil) ?? WorkLog.displayLabel(e, workspaceRoot: root)
            return (e, WorkDetail.of(e, label: label, workspaceRoot: root, output: item.ui.outputs[e.id],
                                     checkpointStatus: { [weak model = context.model] id in model?.checkpointStatus(id) }),
                    item.ui.expandedEntries.contains(e.id))
        }
        // `groupView.viewedImages` (TimelineWorkEntryRow.tsx:435-441 at 4928, #36321): an open entry's image pages
        // through every image the group viewed.
        groupImages = WorkLog.viewedImagePaths(grouped).compactMap { path in
            guard case .workspaceFile(let file) = MarkdownImageSource.classify(path, workspaceRoot: root) else { return nil }
            return .file(file, workspaceRoot: root)
        }
        syncCommandStreams()
        while cards.count < entries.count { cards.append(nil) }
        traceOnly = isGroup && !grouped.isEmpty && grouped.allSatisfy { $0.itemType == .reasoning }
        if traceOnly {
            let t = groupTrace ?? ReasoningTraceView()
            if groupTrace == nil { groupTrace = t; addSubview(t) }
            t.isHidden = false
            t.set(grouped.map { ReasoningTraceView.Item($0, output: item.ui.outputs[$0.id]) }, context: context)
            hideLines(from: 0)
            details.forEach { $0.isHidden = true }
            failures.forEach { $0?.isHidden = true }
            cards.forEach { $0?.stop(); $0?.isHidden = true }
            signInCards.forEach { $0?.isHidden = true }
            traces.forEach { $0?.isHidden = true }
            needsLayout = true
            return
        }
        groupTrace?.isHidden = true
        for (i, (e, detail, open)) in entries.enumerated() {
            if var card = SubagentCardPresentation.notificationCard(e, records: item.ui.subagentRecords) {
                card.resolveEffort(context.model?.providers ?? [])
                let view = cards[i] ?? SubagentLineView()
                if cards[i] == nil { cards[i] = view; addSubview(view) }
                view.isHidden = false
                view.configure(card, attention: nil)
                view.action = { [weak self] in
                    guard let child = card.child else { return }
                    self?.context.model?.onOpenThread?(child)
                }
                line(i).isHidden = true
                entries[i].detail = WorkDetail()
                entries[i].open = false
                if details.count > i { details[i].isHidden = true }
                if failures.count > i { failures[i]?.isHidden = true }
                continue
            }
            if let card = cards[i] { card.stop(); card.isHidden = true }
            // 6316 TimelineWorkEntryRow.tsx:477-494: a requested sign-in draws as a card until it signs in.
            let notice = e.projectedItem?.item
            if let notice, let server = notice.mcpSignInServer, let state = item.ui.mcpNotice[e.id], state.card,
               item.ui.mcpSignIn[e.id] == false, let providerThread = notice.string("providerThreadId") {
                let view = signInCard(i)
                let model = context.model
                view.configure(server: server, icon: state.icon, summary: state.summary) {
                    model?.onMcpSignIn?(notice.threadId, providerThread, server)
                }
                line(i).isHidden = true
                entries[i].detail = WorkDetail()
                entries[i].open = false
                if details.count > i { details[i].isHidden = true }
                if failures.count > i { failures[i]?.isHidden = true }
                continue
            }
            if i < signInCards.count { signInCards[i]?.isHidden = true }
            let thought = e.itemType == .reasoning
            // An open thought's heading steps back to Thinking or Thought; the trace below holds the text (:5491-5496).
            let thinking = e.toolLifecycleStatus == .inProgress ? "Thinking" : "Thought"
            // A closed thought shows its Markdown flattened to one line (TimelineWorkEntryRow.tsx:778-789 at 6360).
            let label = thought ? (open ? thinking : MarkdownPreviewText.line(e.detail ?? "", fallback: thinking))
                : Self.failedErrorLabel(e) ?? (!isGroup ? displayLabel : nil) ?? WorkLog.displayLabel(e, workspaceRoot: root)
            let failed = WorkLog.displayIndicatesFailure(e)
            let toolLike = WorkLog.isToolLike(e)
            let severe = failed && (e.itemType == .error || !toolLike)
            let warning = e.sourceActivityKind == "runtime.warning"
            let style: WorkLineView.Style = warning ? .warning : severe ? .destructive : toolLike ? .tool : .plain
            let icon: IconName = warning || severe ? .circleAlert : WorkIcons.entry(e)
            let l = line(i)
            l.configure(icon: icon, text: label, style: style, failed: failed, time: e.createdAt, expanded: open, now: context.now(), animated: sameRow)
            let commandNotice = !open ? notice.flatMap { $0.string("summary") == label ? WorkLog.commandNotificationLabel($0) : nil } : nil
            if let commandNotice { l.label.text = commandNotice.label }
            l.setSuffix(commandNotice?.suffix)
            l.expandable = expandable(i)
            l.timeOnlyTrailing = Self.failedError(e) != nil
            let model = context.model
            let created = e.projectedItem?.item.type == .threadCreated ? e.projectedItem?.string("targetThreadId").map { ThreadId($0) } : nil
            l.setTrailingAction(created == nil ? nil : "Open chat", created.map { id in { model?.onOpenThread?(id) } })
            let readTarget = WorkLog.threadReadTargetId(e).map { ThreadId($0) }
            let readTitle = readTarget.flatMap { model?.threadTitle?($0) }
            l.setThreadLink(prefix: readTitle == nil ? nil : WorkLog.threadReadLabelPrefix(label), title: readTitle,
                            readTarget.map { id in { model?.onOpenThread?(id) } })
            let server = notice?.mcpSignInServer
            let mcp = item.ui.mcpNotice[e.id]
            var signInState = item.ui.mcpSignIn[e.id]
            if let server, notice?.mcpSignInRequested == true, signInState != false {
                // The card settles into a quiet row (McpSignInCard.tsx:62-82).
                l.configure(icon: icon, text: signInState == true ? "Signed in to \(server)" : "\(server) needs a sign-in in T3 Code",
                            style: .plain, failed: false, time: e.createdAt, expanded: open, now: context.now(), animated: sameRow)
                signInState = nil
            }
            l.setSignIn(signInState, server: server ?? "", server.map { server in {
                guard let notice, let providerThread = notice.string("providerThreadId") else { return }
                model?.onMcpSignIn?(notice.threadId, providerThread, server)
            } })
            l.setMcpOffer(signInState == false ? mcp?.offer : nil, turnedOff: signInState == false && mcp?.turnedOff == true, server: server ?? "") { offer in
                guard let server else { return }
                if offer == .turnOff { model?.onMcpTurnOff?(server) } else { model?.onMcpDontAsk?(server) }
            }
            l.setNote(item.ui.unrestrictedApproved.contains(e.id) ? UnrestrictedAutoApprove.timelineNote : nil)
            if pinnedTime.count <= i { pinnedTime.append(false) }
            pinnedTime[i] = severe && !isNotice(i)
            l.showsTime = (hoveredEntry == i && !isNotice(i)) || pinnedTime[i]
            while details.count <= i {
                let d = WorkDetailView()
                addSubview(d)
                details.append(d)
            }
            details[i].detail = detail
            details[i].groupImages = groupImages
            details[i].onAction = { [weak self] action in self?.context.model?.perform(action) }
            details[i].onResize = { [weak self] in
                guard let self, let id = self.item?.row.id else { return }
                self.context.disclosure(id)
                self.context.onMarkdownHeightChange?(id)
            }
            let failedError = Self.failedError(e)
            details[i].isHidden = !open || !detail.shows || thought || failedError != nil
            while failures.count <= i { failures.append(nil) }
            let retry = failedError?.runId.flatMap { item.ui.retryRunIds.contains($0) ? $0 : nil }
            let verify = e.projectedItem?.item.failureVerificationURL.flatMap(SafeExternalURL.parse)
            if let failedError, failedError.message != nil || retry != nil || verify != nil {
                let view = failures[i] ?? WorkFailureView()
                if failures[i] == nil { failures[i] = view; addSubview(view) }
                view.isHidden = false
                view.message = failedError.message
                view.verificationURL = verify
                if let retry {
                    view.onRetry = { [weak self] in self?.context.model?.onRetryWorkspacePreparation?(retry) }
                } else {
                    view.onRetry = nil
                }
            } else {
                failures[i]?.isHidden = true
            }
            if thought, open, expandable(i) {
                trace(i).set([ReasoningTraceView.Item(e, output: item.ui.outputs[e.id])], context: context)
            } else if i < traces.count {
                traces[i]?.isHidden = true
            }
        }
        for t in traces.dropFirst(entries.count) { t?.isHidden = true }
        hideLines(from: entries.count)
        for d in details.dropFirst(entries.count) { d.isHidden = true }
        for f in failures.dropFirst(entries.count) { f?.isHidden = true }
        for c in cards.dropFirst(entries.count) { c?.stop(); c?.isHidden = true }
        for c in signInCards.dropFirst(entries.count) { c?.isHidden = true }
        needsLayout = true
    }

    override func setContentVisible(_ visible: Bool) {
        super.setContentVisible(visible)
        commandContentVisible = visible
        syncCommandStreams()
        cards.forEach { $0?.contentVisible = visible }
    }

    override func prepareForReuse() {
        for (id, task) in commandTasks { task.cancel(); context.model?.forgetCommandOutput(id) }
        commandTasks = [:]
        for id in heldOutputs { context.model?.forgetCommandOutput(id) }
        heldOutputs = []
        super.prepareForReuse()
        cards.forEach { $0?.stop() }
    }

    private func isCard(_ i: Int) -> Bool { i < cards.count && cards[i]?.isHidden == false }

    /// MCP sign-in cards by entry index (McpSignInCard.tsx); nil draws the work line.
    private var signInCards: [McpSignInCardView?] = []
    private func signInCard(_ i: Int) -> McpSignInCardView {
        while signInCards.count <= i { signInCards.append(nil) }
        if let c = signInCards[i] { c.isHidden = false; return c }
        let c = McpSignInCardView()
        addSubview(c)
        signInCards[i] = c
        return c
    }
    private func shownSignInCard(_ i: Int) -> McpSignInCardView? { i < signInCards.count && signInCards[i]?.isHidden == false ? signInCards[i] : nil }

    /// Failed error rows keep their timestamp visible.
    private var pinnedTime: [Bool] = []

    /// Each entry's span: its line, its open detail and the `py-0.5` around them (WorkLogRow wraps both).
    private var spans: [ClosedRange<CGFloat>] = []
    private var hoveredEntry: Int?
    override var tracksPointerMoves: Bool { true }

    override func hoverChanged() {
        let y = pointer?.y
        let entry = y.flatMap { y in spans.prefix(entries.count).firstIndex { $0.contains(y) } }
        guard entry != hoveredEntry else { return }
        hoveredEntry = entry
        for (i, l) in lines.enumerated() {
            l.showsTime = (i == entry && !(i < entries.count && isNotice(i))) || (i < pinnedTime.count && pinnedTime[i])
            l.revealed = i == entry
        }
    }

    private var rowPad: CGFloat { isGroupBody ? 0 : 2 }

    /// The default look at 6316 (#53250, #53251): open group rows sit under `WorkLogList`'s `ps-4` in a `min-h-7` box
    /// (TimelineWorkGroupRows.tsx:291, WorkLog.tsx:40-44), and panels start `ms-1` in at 6347 (#57613, WorkLog.tsx:
    /// 181-187). Redesign takes the indent and keeps its own spacing.
    private var plainLook: Bool { !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    private var indent: CGFloat { isGroupBody ? 16 : 0 }
    private var minEntryHeight: CGFloat { isGroupBody && plainLook ? 28 : 0 }
    private var detailX: CGFloat { indent + 2 + (plainLook ? 4 : 0) }
    private func detailWidth(_ width: CGFloat) -> CGFloat { max(0, width - detailX - 2) }

    /// Detail box `mt-0.5 mb-1.5`, `ms-1` for panels; reasoning text keeps `ms-7`.
    private func detailHeight(_ i: Int, _ width: CGFloat) -> CGFloat {
        if hasTrace(i), let t = traces[i] { return t.height(forWidth: ReasoningTraceView.width(in: width - indent)) }
        guard entries[i].open, entries[i].detail.shows else { return 0 }
        return 2 + details[i].height(forWidth: detailWidth(width)) + 6
    }

    private func entryHeight(_ i: Int, _ width: CGFloat) -> CGFloat {
        if isCard(i) { return SubagentLineView.height }
        let inner = width - indent - 4
        if let c = shownSignInCard(i) { return rowPad * 2 + 4 + c.height(forWidth: inner) + 4 }
        return max(minEntryHeight, rowPad * 2 + 24 + (failure(i)?.height(forWidth: inner) ?? 0) + detailHeight(i, width))
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        if traceOnly, let t = groupTrace { return t.height(forWidth: ReasoningTraceView.width(in: width)) + 4 }
        let h = entries.indices.reduce(0) { $0 + entryHeight($1, width) }
        return h + (isGroupBody ? 4 : blockPadding)
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        spans.removeAll(keepingCapacity: true)
        if traceOnly, let t = groupTrace {
            let w = ReasoningTraceView.width(in: bounds.width)
            t.frame = NSRect(x: ReasoningTraceView.inset, y: 0, width: w, height: t.height(forWidth: w))
            return
        }
        for i in entries.indices {
            let start = y
            defer { spans.append(start...max(start, y - 0.001)) }
            if isCard(i), let card = cards[i] {
                card.frame = NSRect(x: 0, y: y, width: bounds.width, height: SubagentLineView.height)
                y += SubagentLineView.height
                continue
            }
            let entryEnd = y + entryHeight(i, bounds.width)
            defer { y = entryEnd }
            y += rowPad
            if let c = shownSignInCard(i) {
                let w = bounds.width - indent - 4
                c.frame = NSRect(x: indent + 2, y: y + 4, width: w, height: c.height(forWidth: w))
                continue
            }
            lines[i].frame = NSRect(x: indent + 2, y: y, width: bounds.width - indent - 4, height: 24)
            if isNotice(i) {
                lines[i].layoutSubtreeIfNeeded()
                let cut = lines[i].labelCutOff
                if cut != noticeCutOff.contains(i) {
                    if cut { noticeCutOff.insert(i) } else { noticeCutOff.remove(i) }
                    lines[i].expandable = expandable(i)
                    lines[i].layoutSubtreeIfNeeded()
                }
            }
            y += 24
            if let f = failure(i) {
                let fh = f.height(forWidth: bounds.width - indent - 4)
                f.frame = NSRect(x: indent + 2, y: y, width: bounds.width - indent - 4, height: fh)
                y += fh
            }
            let dh = detailHeight(i, bounds.width)
            if hasTrace(i), let t = traces[i] {
                t.frame = NSRect(x: indent + ReasoningTraceView.inset, y: y, width: ReasoningTraceView.width(in: bounds.width - indent), height: dh)
            } else if dh > 0 { details[i].frame = NSRect(x: detailX, y: y + 2, width: detailWidth(bounds.width), height: dh - 8) }
        }
        // An entry that opened or closed under a still pointer moves the spans.
        if hovered { hoverChanged() }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard !traceOnly, let i = lines.prefix(entries.count).firstIndex(where: { !$0.isHidden && $0.frame.contains(p) }), expandable(i) else {
            return super.mouseUp(with: event)
        }
        context.disclosure(item?.id)
        context.model?.toggleEntry(entries[i].entry.id)
    }

    override func mouseDown(with event: NSEvent) {}
}

/// Below a failed error's line (MessagesTimeline.tsx:5451-5468): the failure message `ms-7 py-1 text-sm
/// leading-relaxed text-foreground/80`, then for a failed workspace preparation an outline xs Retry `ms-7 pb-1`.
/// A failed Antigravity turn adds an outline xs "Verify Google account" link before Retry, with the external-link glyph
/// after its label (TimelineWorkEntryRow.tsx:397-407 at 5258, #41210). It opens the system browser.
final class WorkFailureView: DSView {
    private let text = TextBlockView("", font: TL.font(14), lineHeight: 22.75, color: TL.c(\.foreground, 0.8))
    private let retry = ButtonView("Retry", icon: .rotateCcw, variant: .outline, size: .xs)
    private let verify = ButtonView("Verify Google account", variant: .outline, size: .xs)
    var verificationURL: URL? { didSet { verify.isHidden = verificationURL == nil; needsLayout = true } }
    /// `ms-7.5` at 6316 (TimelineWorkEntryRow.tsx:543-560); Redesign keeps `ms-7`.
    private var inset: CGFloat { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 28 : 30 }

    var message: String? { didSet { text.text = message ?? ""; text.isHidden = message == nil; needsLayout = true } }
    var onRetry: (@MainActor () -> Void)? {
        didSet { retry.isHidden = onRetry == nil; retry.action = { [weak self] in self?.onRetry?() }; needsLayout = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(text)
        addSubview(retry)
        retry.isHidden = true
        verify.trailingIcon = .externalLink
        verify.isHidden = true
        verify.action = { [weak self] in if let url = self?.verificationURL { NSWorkspace.shared.open(url) } }
        addSubview(verify)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func textHeight(_ width: CGFloat) -> CGFloat {
        guard let message else { return 0 }
        return 4 + (message.isEmpty ? 0 : text.height(forWidth: max(0, width - inset))) + 4
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        textHeight(width) + (verificationURL == nil ? 0 : 24 + 4) + (onRetry == nil ? 0 : 24 + 4)
    }

    override func layout() {
        super.layout()
        let th = textHeight(bounds.width)
        text.frame = NSRect(x: inset, y: 4, width: max(0, bounds.width - inset), height: max(0, th - 8))
        verify.frame = NSRect(x: inset, y: th, width: verify.intrinsicContentSize.width, height: 24)
        let ry = th + (verificationURL == nil ? 0 : 24 + 4)
        retry.frame = NSRect(x: inset, y: ry, width: retry.intrinsicContentSize.width, height: 24)
    }
}

/// `ReasoningTraceContent` (MessagesTimeline.tsx:5328-5352) in `WorkLogDetails` (WorkLog.tsx:126-133): each
/// thought as foreground markdown with line breaks kept, `gap-3` apart, in a box `ms-7 px-0.5 py-1` that
/// scrolls past `max-h-96`.
final class ReasoningTraceView: DSView {
    struct Item {
        var key: String
        var text: String
        var streaming: Bool
        /// `TurnItemDetailStatus` under a previewed thought (6316 V2ItemInspector.tsx:200-228): the text and
        /// whether it is an error.
        var status: (text: String, error: Bool)?
        /// A previewed thought shows its preview until the whole text arrives (TimelineWorkEntryRow.tsx:306-311).
        init(_ e: WorkLogEntry, output: ToolOutputState? = nil) {
            key = "trace:" + e.id
            text = e.detail ?? ""
            streaming = e.toolLifecycleStatus == .inProgress
            switch output {
            case .fetched(.text(let full))?: text = full
            case .loading?: status = ("Loading output…", false)
            case .fetched(.gone)?: status = ("Output is no longer available.", false)
            case .failed(let message)?: status = ("Couldn't load output: " + message, true)
            default: break
            }
        }
    }

    /// `ms-7` from the row's edge (the lines sit 2pt in).
    static let inset: CGFloat = 2 + 28
    static func width(in rowWidth: CGFloat) -> CGFloat { max(0, rowWidth - inset - 2) }

    private let document = DSView()
    private lazy var scroll = ScrollAreaView(documentView: document, scrollbars: .native) // `max-h-96 overflow-auto` (WorkLog.tsx:130)
    private var views: [MarkdownView] = []
    private var count = 0
    /// `followLive` (WorkLog.tsx:132-152 in 3105, 9a5dc7564): while a thought streams, the box stays scrolled to its
    /// newest text. Scrolling up more than 4pt from the end pauses that until the reader returns to the end.
    private var followLive = false
    private var atLiveEdge = true
    private var traceKey: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(scroll)
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification,
                                               object: scroll.scrollView.contentView)
    }

    @objc private func didScroll() {
        let clip = scroll.scrollView.contentView.bounds
        atLiveEdge = document.frame.height - clip.maxY <= 4
    }

    func set(_ items: [Item], context: TimelineContext) {
        if traceKey != items.first?.key {
            traceKey = items.first?.key
            // A recycled box represents a newly mounted WorkLogDetails (WorkLog.tsx:145-152).
            scroll.scroll(to: .zero)
            atLiveEdge = true
        }
        while views.count > items.count { views.removeLast().removeFromSuperview() }
        while views.count < items.count {
            let m = MarkdownView(frame: .zero)
            m.bodyColor = TL.c(\.foreground)
            document.addSubview(m)
            views.append(m)
        }
        count = items.count
        followLive = items.contains { $0.streaming }
        for (i, v) in views.enumerated() { v.isHidden = i >= count }
        for (v, item) in zip(views, items) {
            v.cwd = context.markdownCwd
            v.offersOpenInDiff = !context.guest
            v.onOpenFile = context.model?.openFile
            v.document = context.document(item.key, item.text, lineBreaks: true, streaming: item.streaming)
        }
        while statuses.count < items.count { statuses.append(nil) }
        for (i, item) in items.enumerated() {
            guard let status = item.status else { statuses[i]?.isHidden = true; continue }
            let label = statuses[i] ?? {
                let t = TextBlockView()
                t.font = Self.statusFont
                t.lineHeight = 16
                document.addSubview(t)
                statuses[i] = t
                return t
            }()
            label.isHidden = false
            label.text = status.text
            label.color = status.error ? TL.c(\.destructive) : TL.c(\.mutedForeground)
            label.font = status.error ? DSFont.ui(12) : Self.statusFont
        }
        for t in statuses.dropFirst(items.count) { t?.isHidden = true }
        needsLayout = true
    }

    /// `text-xs italic` for loading and gone, plain `text-xs` for a failure.
    private static let statusFont = NSFontManager.shared.convert(DSFont.ui(12), toHaveTrait: .italicFontMask)
    private var statuses: [TextBlockView?] = []

    /// Each thought's markdown, then its status line, `gap-3` apart.
    private func blocks() -> [NSView] {
        (0..<count).flatMap { i -> [NSView] in
            let status = i < statuses.count ? statuses[i].flatMap { $0.isHidden ? nil : $0 } : nil
            return [views[i]] + (status.map { [$0] } ?? [])
        }
    }

    private static func height(_ view: NSView, _ width: CGFloat) -> CGFloat {
        (view as? MarkdownView)?.height(forWidth: width) ?? (view as? TextBlockView)?.height(forWidth: width) ?? 0
    }

    private func contentHeight(_ width: CGFloat) -> CGFloat {
        let inner = max(0, width - 4), blocks = blocks()
        return 8 + blocks.reduce(0) { $0 + Self.height($1, inner) } + 12 * CGFloat(max(0, blocks.count - 1))
    }

    func height(forWidth width: CGFloat) -> CGFloat { min(384, contentHeight(width)) }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let inner = max(0, bounds.width - 4)
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight(bounds.width))
        var y: CGFloat = 4
        for v in blocks() {
            let h = Self.height(v, inner)
            v.frame = NSRect(x: 2, y: y, width: inner, height: h)
            y += h + 12
        }
        if followLive, atLiveEdge, document.frame.height > bounds.height {
            scroll.scroll(to: NSPoint(x: 0, y: document.frame.height - bounds.height))
        }
    }
}

/// `work-toggle`: the header of a settled group (`WorkGroupHeader`, :4114-4151). The whole row toggles it.
final class WorkToggleRowView: WorkRowBase {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        onClick = { [weak self] in
            guard let self, case .workToggle(let t)? = self.item?.row.kind else { return }
            self.context.disclosure(self.item?.id)
            self.context.model?.toggleGroup(t.groupId)
        }
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .workToggle(let t) = item.row.kind else { return }
        let icon = WorkIcons.tool(t.summaryToolIcon) ?? WorkIcons.summary(t.summaryKind)
        let l = line(0)
        l.configure(icon: icon, text: t.summary, style: .tool, failed: t.hasFailure, time: item.row.createdAt, expanded: false, now: context.now())
        l.expandable = false
        l.showsTime = hovered
        setAccessibilityRole(.button)
        setAccessibilityExpanded(t.expanded)
    }

    override func height(forWidth width: CGFloat) -> CGFloat { 28 + blockPadding }

    override func hoverChanged() { line(0).showsTime = hovered }

    override func layout() {
        super.layout()
        line(0).frame = NSRect(x: 2, y: 2, width: bounds.width - 4, height: 24)
    }
}

/// `work-live`: the running turn's activity line (LiveWorkEntryTimelineRow, :3960-4049), with the
/// latest thought above it (up to 4 lines) and the shine on the label while a tool runs.
final class WorkLiveRowView: WorkRowBase {
    private let thoughtIcon = IconView(name: .brain, size: 16, strokeColor: WorkIcons.muted)
    private let thought = TextBlockView("", font: TL.font(14), lineHeight: TL.relaxed, color: TL.c(\.secondaryLabel))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        thought.maxLines = 4
        addSubview(thoughtIcon)
        addSubview(thought)
        onClick = { [weak self] in
            guard let self, case .workLive(_, _, let groupId, _, _, _)? = self.item?.row.kind else { return }
            self.context.disclosure(self.item?.id)
            self.context.model?.toggleGroup(groupId)
        }
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .workLive(let entry, _, _, let expanded, let active, let thoughtEntry) = item.row.kind else { return }
        // The expanded group already lists the thought, so the preview steps aside (MessagesTimeline.tsx:3970-3971).
        let preview = expanded ? "" : (thoughtEntry?.detail.map(liveThoughtLine) ?? "")
        thought.text = preview
        thought.isHidden = preview.isEmpty
        thoughtIcon.isHidden = preview.isEmpty
        // While the thought itself is the latest entry, the status line says Thinking instead of repeating it (:3972-3973).
        let thoughtIsStatus = !preview.isEmpty && thoughtEntry?.id == entry.id
        let label = thoughtIsStatus ? (active ? "Thinking" : "Thought") : WorkLog.liveLabel(entry, workspaceRoot: context.workspaceRoot, active: active, windowsHost: context.model?.windowsHost ?? false)
        let l = line(0)
        l.configure(icon: WorkIcons.entry(entry), text: label,
                    style: .tool, time: entry.createdAt, expanded: false, active: active, now: context.now())
        l.expandable = false
        // Dither, after Capy's "Creating 1 subagent": the verb in the foreground, the rest muted.
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark), let space = label.firstIndex(of: " ") {
            l.label.base.prefixColor = (label[..<space].utf16.count, TL.c(\.foreground))
        }
        needsLayout = true
    }

    private func thoughtHeight(_ width: CGFloat) -> CGFloat {
        thought.isHidden ? 0 : 2 + max(24, thought.height(forWidth: max(0, width - 34))) + 2
    }

    override func height(forWidth width: CGFloat) -> CGFloat { thoughtHeight(width) + 28 + blockPadding }

    override func layout() {
        super.layout()
        let th = thoughtHeight(bounds.width)
        thoughtIcon.frame = NSRect(x: 6, y: 2 + (TL.relaxed - 16) / 2, width: 16, height: 16)
        thought.frame = NSRect(x: 32, y: 2, width: max(0, bounds.width - 34), height: max(0, th - 4))
        line(0).frame = NSRect(x: 2, y: th + 2, width: bounds.width - 4, height: 24)
    }
}

/// `thinking`: "Thinking" with the brain icon and the shine, while the run has no visible activity.
final class ThinkingRowView: WorkRowBase {
    private var blank = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        onClick = { [weak self] in
            guard let self, case .thinking(let groupId?, _, _, _, _)? = self.item?.row.kind else { return }
            self.context.disclosure(self.item?.id)
            self.context.model?.toggleGroup(groupId)
        }
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        let l = line(0)
        // While a `/compact` waits for its row, the slot stays at its height with nothing in it (:3793-3795).
        var label: String?, driver: String?
        if case .thinking(_, _, let compacting, let text, let provider) = item.row.kind { blank = compacting; label = text; driver = provider } else { blank = false }
        l.isHidden = blank
        l.configure(icon: .brain, text: label ?? "Thinking", style: .tool, time: nil, expanded: false, active: !blank, now: context.now())
        l.label.style = .focus // `LiveActivityRow ... shimmer` (MessagesTimeline.tsx:3796)
        l.expandable = false
        // Dither: Capy's dot grid in place of the brain, and the provider's glyph while it starts.
        let capy = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        l.setProviderIcon(blank ? nil : driver, redesign: capy)
        l.showsDotGrid = capy && !blank && driver == nil
    }

    override func height(forWidth width: CGFloat) -> CGFloat { 28 + blockPadding }

    override func layout() {
        super.layout()
        // `line(0)` shows the line it hands out, so the blank state goes back on after.
        let l = line(0)
        l.frame = NSRect(x: 2, y: 2, width: bounds.width - 4, height: 24)
        l.isHidden = blank
    }
}

/// `WorkingTimelineRow` (:3705-3743): "Working for 4s" over a hairline. The seconds tick on the
/// shared `LabelClock`, only while the row is on screen in a visible window. While a `/compact`
/// waits for its compaction row, or a compaction T3 Code started holds the user's message back, it
/// reads the compacting label after the minimize icon, with the shimmer (`CompactingLabel`,
/// TimelineWorkGroupRows.tsx:286-300, 361-368), and nothing ticks.
final class WorkingRowView: TimelineRowView {
    private let label = LabelView("", font: TL.tabular(14), color: TL.c(\.mutedForeground))
    private let compactingIcon = IconView(name: .minimize2, size: 12, strokeColor: TL.c(\.mutedForeground))
    private let compactingLabel = ShineLabelView()
    private let rule = FillView()
    private var startMs: Int64?
    private var compacting = false
    /// Dither's rolling, shimmering timer in place of `label`.
    private var ticker: DitherWorkingTicker?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = TL.relaxed
        addSubview(label)
        compactingLabel.font = TL.tabular(14)
        compactingLabel.lineHeight = TL.relaxed
        compactingLabel.base.color = TL.c(\.mutedForeground)
        compactingLabel.style = .focus
        addSubview(compactingIcon)
        addSubview(compactingLabel)
        rule.fill = TL.c(\.border, 0.6)
        addSubview(rule)
        agentsLabel.lineHeight = TL.relaxed
        addSubview(agentsLabel)
        addSubview(agentsChevron)
        agentsChevron.isHidden = true
        onClick = { [weak self] in
            guard let self, let group = self.item?.row.agents?.groupId else { return }
            self.context.model?.toggleGroup(group)
        }
    }

    /// " · 2 active agents" after a folded turn's label (`WorkDisclosure`, TimelineWorkGroupRows.tsx:386-391 at 6316).
    static func activeAgents(_ count: Int) -> String {
        count <= 0 ? "" : count == 1 ? " · 1 active agent" : " · \(count) active agents"
    }

    /// With subagents in the turn the row is a disclosure that folds the turn's work and agents together
    /// (`WorkingTimelineRow`, TimelineWorkGroupRows.tsx:396-436 at 6316): the count while folded, then a chevron.
    private let agentsLabel = LabelView("", font: TL.tabular(14), color: TL.c(\.mutedForeground))
    private let agentsChevron = IconView(name: .chevronRight, size: 14, strokeColor: TL.c(\.mutedForeground))

    override func hoverChanged() {
        super.hoverChanged()
        let color = hovered && item?.row.agents != nil ? TL.c(\.foreground) : TL.c(\.mutedForeground)
        agentsLabel.color = color
        agentsChevron.strokeColor = color
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        let agents = item.row.agents
        agentsLabel.text = agents.map { $0.expanded ? "" : Self.activeAgents($0.running) } ?? ""
        agentsChevron.isHidden = agents == nil
        agentsChevron.setRotation(agents?.expanded == true ? 90 : 0, motion: .none)
        setAccessibilityRole(agents == nil ? .group : .button)
        setAccessibilityExpanded(agents?.expanded ?? false)
        hoverChanged()
        startMs = item.row.createdAt?.epochMs
        let compactingText: String? = if case .working(let c) = item.row.kind { c } else { nil }
        compacting = compactingText != nil
        compactingLabel.text = compactingText ?? ""
        label.isHidden = compacting
        compactingIcon.isHidden = !compacting
        compactingLabel.isHidden = !compacting
        compactingLabel.fastMode = context.fastGlimmer
        compactingLabel.shining = compacting
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark), !compacting {
            if ticker == nil { let t = DitherWorkingTicker(); ticker = t; addSubview(t) }
            ticker?.fastMode = context.fastGlimmer
        } else {
            ticker?.removeFromSuperview(); ticker = nil
        }
        // Redesign drops the hairline under "Working for": it read as a stray line over the art (the user).
        rule.isHidden = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        label.isHidden = compacting || ticker != nil
        needsLayout = true
        tick(animated: false)
    }

    /// `formatWorkingTimer` (:3477-3490). The text shows whole seconds, so it changes once a second.
    private func tick(animated: Bool = true) {
        guard let startMs else {
            compactingLabel.text = "Compacting…"
            label.text = "Working..."
            ticker?.set(prefix: "Working...", value: "", animated: false)
            LabelClock.shared.cancel(self)
            return
        }
        let elapsedMs = max(0, Int64(context.now().timeIntervalSince1970 * 1000) - startMs)
        let seconds = elapsedMs / 1000
        let value = seconds < 60 ? "\(seconds)s" : formatDuration(Double(seconds) * 1000)
        compactingLabel.text = "Compacting for " + value
        label.text = "Working for " + value
        if compacting || item?.row.agents != nil { needsLayout = true }
        if let ticker {
            ticker.set(prefix: "Working for ", value: value, animated: animated)
            needsLayout = true
        }
        LabelClock.shared.schedule(self, in: Double(1000 - elapsedMs % 1000) / 1000) { [weak self] in self?.tick() }
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); LabelClock.shared.visibilityChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); LabelClock.shared.visibilityChanged() }

    override func height(forWidth width: CGFloat) -> CGFloat { 4 + 24 + 8 + 1 + 6 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 4, y: 4 + (24 - TL.relaxed) / 2, width: bounds.width - 8, height: TL.relaxed)
        ticker?.frame = NSRect(x: 4, y: label.frame.minY, width: min(bounds.width - 8, ceil(ticker?.textWidth ?? 0) + 8), height: TL.relaxed)
        if compacting {
            // `inline-flex items-center gap-1.5`: the 12pt icon centered on the line, then the text.
            compactingIcon.frame = NSRect(x: 4, y: 10, width: 12, height: 12)
            compactingLabel.frame = NSRect(x: 4 + 12 + 6, y: label.frame.minY, width: ceil(compactingLabel.textWidth), height: TL.relaxed)
        }
        rule.frame = NSRect(x: 0, y: 36, width: bounds.width, height: 1)
        // The count and chevron follow the label, `gap-1`.
        let end = compacting ? compactingLabel.frame.maxX : ticker.map { $0.frame.minX + ceil($0.textWidth) } ?? label.frame.minX + ceil(label.textWidth)
        let aw = ceil(agentsLabel.textWidth)
        agentsLabel.frame = NSRect(x: end, y: label.frame.minY, width: aw, height: TL.relaxed)
        agentsChevron.frame = NSRect(x: end + aw + 4, y: label.frame.minY + (TL.relaxed - 14) / 2, width: 14, height: 14)
    }
}

/// T3 3824 TimelinePendingApprovalRow.tsx:43-120. Classic themes retain their existing approval card.
final class PendingApprovalRowView: TimelineRowView {
    private let panel = ApprovalPanelView()
    private let inline = PendingApprovalInlineView()
    private var modern: Bool { ThreadDesign.uses3814(dark: effectiveAppearance.isDark) }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        panel.placement = .floating
        panel.usesCompleteDetail = true
        addSubview(panel)
        panel.onRespond = { [weak self] _, payload in self?.context.model?.onRespondToApproval?(payload) }
        addSubview(inline)
        inline.onRespond = { [weak self] payload in self?.context.model?.onRespondToApproval?(payload) }
    }
    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .pendingApproval(let approval) = item.row.kind else { return }
        panel.canOperateThread = item.ui.canRespondToApproval
        panel.canRememberApproval = item.ui.canRememberApproval
        panel.configure(approval, pendingCount: 1, threadId: context.model?.projection?.thread.id.localId ?? "")
        panel.isResponding = item.ui.approvalResponding
        inline.configure(approval, threadId: context.model?.projection?.thread.id.localId ?? "",
                         enabled: item.ui.canRespondToApproval && !item.ui.approvalResponding,
                         canRemember: item.ui.canRememberApproval)
        panel.isHidden = modern
        inline.isHidden = !modern
    }
    override func height(forWidth width: CGFloat) -> CGFloat {
        modern ? inline.height(forWidth: width) : panel.preferredHeight(width: width) + 8
    }
    override func layout() {
        super.layout()
        panel.isHidden = modern
        inline.isHidden = !modern
        panel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: panel.preferredHeight(width: bounds.width))
        inline.frame = NSRect(x: 0, y: 0, width: bounds.width, height: inline.height(forWidth: bounds.width))
    }
}
