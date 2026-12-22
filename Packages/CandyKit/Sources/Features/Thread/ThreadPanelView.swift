import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The chat header (ChatView.tsx:11285-11293, ChatHeader.tsx, WorkspaceBreadcrumb.tsx): 52px,
/// 20px gutters, "favicon project / title", and the three panel toggles fixed at the right.
/// The bar drags the window.
public final class ThreadHeaderView: TopbarDragView {
    static let height: CGFloat = 52

    private let favicon = ProjectMonogramView()
    private let project = LabelView("", font: TL.font(14, .medium), color: TL.c(\.mutedForeground))
    private let slash = LabelView("/", font: TL.font(14, .medium), color: TL.c(\.iconMuted))
    private let titleHit = ThreadHeaderTitleView()
    private let parentCrumb = ThreadHeaderParentCrumb()
    private let projectButton = ThreadHeaderProjectButton()
    /// The project crumb's click: a new thread in this project (`onNewThreadInProject`, ChatView.tsx:2605-2607).
    public var onNewThreadInProject: (@MainActor () -> Void)? { didSet { projectButton.action = onNewThreadInProject } }
    private let parentSlash = LabelView("/", font: TL.font(14, .medium), color: TL.c(\.iconMuted))
    /// The open subagent's parent title, nil for any other thread (ChatHeader.tsx:343-375 in 2994).
    public var parentThreadTitle: String? {
        didSet {
            guard parentThreadTitle != oldValue else { return }
            parentCrumb.title = parentThreadTitle ?? ""
            updateParentVisibility()
            needsLayout = true
        }
    }
    public var onOpenParent: (@MainActor () -> Void)? { didSet { parentCrumb.action = onOpenParent } }
    /// The environment a linked agent started this thread from, nil for any other thread: "From <name>" after the
    /// title (ChatHeader.tsx:438-453 at 6360), and under Redesign in the pill.
    public var linkOrigin: String? {
        didSet {
            guard linkOrigin != oldValue else { return }
            originBadge.title = linkOrigin.map { "From \($0)" } ?? ""
            originBadge.setTooltip(linkOrigin.map { "Started by an agent on \($0) through a linked environment." })
            pill.linkOrigin = linkOrigin
            needsLayout = true
        }
    }
    private let originBadge = BadgeView("", variant: .info, size: .sm)
    /// The thread's guest link, nil while nobody shares it: `GuestShareIndicator` after the breadcrumb
    /// (ChatHeader.tsx:415 at 3669), and under Redesign a button in the pill.
    public var guestShare: ThreadGuestShare? {
        didSet {
            guard guestShare != oldValue else { return }
            guestIndicator.configure(guestShare)
            pill.guestShare = guestShare
            needsLayout = true
        }
    }
    /// Stop sharing's click (`thread.guest-share.close`).
    public var onStopSharing: (@MainActor () -> Void)? {
        didSet { guestIndicator.stop.action = onStopSharing; pill.onStopSharing = onStopSharing }
    }
    /// A Stop sharing is in flight.
    public var guestStopping = false { didSet { guestIndicator.stopping = guestStopping } }
    private let guestIndicator = GuestShareIndicatorView()
    private var threadVisible = true
    private func updateParentVisibility() {
        let hidden = !threadVisible || parentThreadTitle == nil
        parentCrumb.isHidden = hidden
        parentSlash.isHidden = hidden
    }
    private let titleEditor = InputView(placeholder: "Thread title", size: .inline)
    public var onThreadMenu: ((NSEvent, NSView) -> Void)?
    public var onRenameThread: ((String) -> Void)?
    public var onEmptyTitle: (() -> Void)?
    public func beginTitleRename() {
        guard onRenameThread != nil else { return }
        titleEditor.text = threadTitle
        titleEditor.isHidden = false
        needsLayout = true
        window?.makeFirstResponder(titleEditor)
        (window?.firstResponder as? NSTextView)?.selectAll(nil)
    }
    private func finishTitleRename() {
        guard !titleEditor.isHidden else { return }
        let value = titleEditor.text.trimmingCharacters(in: .whitespacesAndNewlines)
        titleEditor.isHidden = true
        if value.isEmpty { onEmptyTitle?() } else if value != threadTitle { onRenameThread?(value) }
    }
    private let title = LabelView("", font: TL.font(14, .medium), color: TL.c(\.foreground))
    /// Thread panel, terminal, right panel (PanelLayoutControls.tsx:76).
    public let toggles: [ToggleView] = [IconName.squareMenu, .panelBottom, .panelRight].map {
        ToggleView(nil, icon: $0, variant: .ghost, size: .sm)
    }
    /// Redesign's cost estimate, left of the toggles; other themes never show it.
    public let cost = ThreadCostPillView()
    /// Redesign's controls in the window's tab band; the app hands it to the tab strip. Under Redesign the cost and
    /// the toggles move into it and the header itself hides.
    public let pill = DitherHeaderPillView()

    /// Moves the cost and the toggles between the header and Redesign's pill, and shows the pill only while it
    /// applies. The panel calls this from its layout, since the header hides under Redesign; it leaves the terminal
    /// and right panel toggles alone while the panel holds them.
    public func syncPill() {
        let plain = self.plain
        pill.cost = cost
        pill.toggles = toggles
        let host: NSView = plain ? pill : self
        for view in [cost, toggles[0]] as [NSView] where view.superview !== host { host.addSubview(view) }
        for toggle in toggles.dropFirst() where toggle.superview === (plain ? self : pill) {
            host.addSubview(toggle)
            toggle.isHidden = !plain && !threadVisible
        }
        // The pill's controls are 24pt, inside a pill as tall as the tabs.
        for toggle in toggles where toggle.size != (plain ? .xs : .sm) { toggle.size = plain ? .xs : .sm }
        if toggles[0].icon != (plain ? .ellipsis : .squareMenu) {
            toggles[0].icon = plain ? .ellipsis : .squareMenu
            toggles[0].setAccessibilityLabel(plain ? "Thread actions" : "Toggle thread details panel")
            refreshToggleTooltips()
        }
        if !plain { toggles[0].isHidden = !threadVisible }
        pill.isHidden = !plain || !threadVisible || window == nil
        pill.resized()
    }

    public var projectTitle: String {
        get { project.text }
        set {
            guard newValue != project.text else { return }
            project.text = newValue
            projectButton.project = newValue
            superview?.needsLayout = true
            if favicon.source?.title != newValue { favicon.source = nil }
            favicon.projectTitle = newValue
            needsLayout = true
        }
    }

    /// The project's icon inputs; set after `projectTitle`. A different title clears it.
    public var projectIcon: ProjectIconSource? {
        get { favicon.source }
        set {
            guard newValue != favicon.source else { return }
            favicon.source = newValue
        }
    }

    public func setThreadVisible(_ visible: Bool) {
        for view in subviews where view !== titleEditor { view.isHidden = !visible }
        if !visible { titleEditor.isHidden = true }
        threadVisible = visible
        pill.isHidden = !plain || !visible || window == nil
        updateParentVisibility()
        // Dither hides the project crumb in `layout`.
        if plain { for v in [favicon, project, slash, projectButton, title, titleHit, parentCrumb, parentSlash] as [NSView] { v.isHidden = true } }
        needsLayout = true
    }
    public func cancelTitleRename() { titleEditor.isHidden = true; titleHit.cancelPendingMenu() }

    private var toggleTips: [TooltipController] = []

    /// PanelLayoutControls.tsx:61-127: each toggle's words and its shortcut. Every thread and draft here has a project, so T3's "is unavailable"
    /// texts (`activeProject === null`) never apply.
    private func refreshToggleTooltips() {
        func tip(_ text: String, _ command: String) -> String {
            ActiveKeymap.label(for: command).map { "\(text) (\($0))" } ?? text
        }
        guard toggleTips.count == 3 else { return }
        toggleTips[0].text = tip(plain ? "Thread actions" : "Toggle thread details", "threadPanel.toggle")
        // Redesign's menu leaves out the sections Thread details turns off, so the tooltip names what it holds on hover.
        if plain {
            toggleTips[0].textProvider = { [weak self] () -> String in
                let text = self?.pill.menuSummary() ?? "Thread actions"
                return ActiveKeymap.label(for: "threadPanel.toggle").map { "\(text) (\($0))" } ?? text
            }
        } else {
            toggleTips[0].textProvider = nil
        }
        toggleTips[1].text = tip("Toggle terminal drawer", "terminal.toggle")
        toggleTips[2].text = tip("Toggle right panel", "rightPanel.toggle")
    }

    public var threadTitle: String {
        get { title.text }
        set {
            guard newValue != title.text else { return }
            title.text = newValue
            titleHit.setAccessibilityLabel("Thread actions for \(newValue)")
            needsLayout = true
            superview?.needsLayout = true
            TitleTypingOverlay.sync(&typing, over: title, phase: titleTyping)
        }
    }
    /// Rewrite title's typing effect on this header's title while it runs.
    public var titleTyping: TitleTyping.Phase? {
        didSet { if titleTyping != oldValue { TitleTypingOverlay.sync(&typing, over: title, phase: titleTyping) } }
    }
    private var typing: TitleTypingOverlay?

    /// The `nav` named "Thread breadcrumb" (ChatHeader.tsx:262-264): the project, then the title button
    /// ("Thread actions for ...", :325-327).
    private let breadcrumb = NSAccessibilityElement()

    public override func accessibilityChildren() -> [Any]? {
        // The header itself is ignored, so its own children are its unignored descendants.
        let others = NSAccessibility.unignoredChildren(from: subviews.filter { $0 !== titleHit && $0 !== parentCrumb && $0 !== projectButton && !$0.isHidden })
        guard !title.isHidden, let window else { return others }
        func screen(_ rect: NSRect) -> NSRect { window.convertToScreen(convert(rect, to: nil)) }
        breadcrumb.setAccessibilityFrame(screen(project.frame.union(titleHit.frame)))
        var crumbs: [Any] = project.text.isEmpty ? [] : [projectButton]
        if !parentCrumb.isHidden { crumbs.append(parentCrumb) }
        crumbs.append(titleHit)
        breadcrumb.setAccessibilityChildren(crumbs)
        return [breadcrumb] + others
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for label in [project, slash, parentSlash, title] { label.lineHeight = 20; addSubview(label) }
        addSubview(parentCrumb)
        parentCrumb.accessibilityGroup = breadcrumb
        updateParentVisibility()
        addSubview(favicon)
        projectButton.label = project
        addSubview(projectButton)
        toggles[0].setAccessibilityLabel("Toggle thread details panel")
        toggles[1].setAccessibilityLabel("Toggle terminal drawer")
        toggles[2].setAccessibilityLabel("Toggle right panel")
        toggles.forEach(addSubview)
        addSubview(cost)
        // One tooltip per toggle in every theme: T3's "Toggle terminal drawer (⌘J)", which Redesign's header pill draws as
        // the words and key caps (`TooltipController.shownParts`). A second, Redesign-only attach here was replaced by this one.
        toggleTips = toggles.map { TooltipController.attach(to: $0, text: "", placement: PopupPlacement(side: .bottom, align: .center, sideOffset: 4)) }
        refreshToggleTooltips()
        // The header lives as long as the window: the observer is never removed.
        ActiveKeymap.observe { [weak self] in self?.refreshToggleTooltips() }
        addSubview(titleHit)
        originBadge.isHidden = true
        addSubview(originBadge)
        breadcrumb.setAccessibilityRole(.group)
        breadcrumb.setAccessibilityLabel("Thread breadcrumb")
        breadcrumb.setAccessibilityParent(self)
        titleHit.setAccessibilityElement(true)
        titleHit.setAccessibilityRole(.button)
        titleHit.accessibilityGroup = breadcrumb
        titleHit.onMenu = { [weak self] event, view in self?.onThreadMenu?(event, view) }
        titleHit.onRename = { [weak self] in self?.beginTitleRename() }
        addSubview(guestIndicator)
        guestIndicator.isHidden = true
        addSubview(titleEditor)
        titleEditor.isHidden = true
        titleEditor.onSubmit = { [weak self] in self?.finishTitleRename() }
        titleEditor.onCommit = { [weak self] _ in self?.finishTitleRename() }
        titleEditor.onCommand = { [weak self] command in
            guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            self?.titleEditor.isHidden = true; return true
        }
    }

    /// Dither: the title alone, without the project crumb, since the tab strip and the project chip carry it.
    private var plain: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pill.isHidden = !plain || !threadVisible || window == nil
    }

    public override func layout() {
        super.layout()
        defer { typing?.follow() }
        let midY = Self.height / 2
        let start = contentStart
        let plain = self.plain
        // Dither: the tab names the thread, so the header keeps only its panel toggles.
        if plain { for v in [favicon, project, slash, projectButton, title, titleHit, parentCrumb, parentSlash] as [NSView] { v.isHidden = true } }
        else if threadVisible { for v in [favicon, project, slash, title, titleHit] as [NSView] { v.isHidden = false }; updateParentVisibility() }
        // `size-3.5` favicon: the 16px monogram drawn at 14px.
        favicon.frame = NSRect(x: start, y: midY - 7, width: 14, height: 14)
        favicon.bounds = NSRect(x: 0, y: 0, width: 16, height: 16)
        // `pr-24` keeps the title clear of the toggles; with the right panel open only the details
        // toggle is left and it is `pr-10`, plus the title button's hidden 14px chevron and `gap-1`
        // (ChatHeader.tsx:256-345).
        let reserve: CGFloat = toggles[2].superview === self ? 96 : (ThreadDesign.uses3814(dark: effectiveAppearance.isDark) ? 40 : 40 + 4 + 14)
        var titleRight = bounds.width - 38 - reserve
        // The indicator is `shrink-0` at the end of the row, before its `pr-24`/`pr-10`, `gap-3` after the
        // breadcrumb, which then gives up the room, its title chevron included.
        guestIndicator.isHidden = plain || !threadVisible || guestShare == nil
        if !guestIndicator.isHidden {
            let size = guestIndicator.intrinsicContentSize
            let right = bounds.width - 38 - (toggles[2].superview === self ? 96 : 40)
            guestIndicator.frame = NSRect(x: right - size.width, y: midY - size.height / 2, width: size.width, height: size.height)
            titleRight = min(titleRight, guestIndicator.frame.minX - 12 - 18)
        }
        // The From badge is `shrink-0` after the title button and its hidden chevron, and hides while renaming.
        originBadge.isHidden = plain || !threadVisible || linkOrigin == nil || !titleEditor.isHidden
        let badgeWidth = originBadge.isHidden ? 0 : originBadge.intrinsicContentSize.width
        titleRight -= badgeWidth
        // The project crumb is `shrink` and middle-truncated beside the title's `min-w-10 flex-1`, so it keeps its
        // whole name until the title is down to 40pt (ChatHeader.tsx:266-284 at 4928, #30503).
        let slashWidth = slash.textWidth
        let parentRoom = parentCrumb.isHidden ? 0 : parentCrumb.collapsedWidth + 12 + ceil(parentSlash.textWidth) + 12
        let projectWidth = max(0, min(project.textWidth, titleRight - (start + 20) - 12 - slashWidth - 12 - parentRoom - 40))
        project.truncation = .middle
        project.frame = NSRect(x: start + 20, y: midY - 10, width: ceil(projectWidth), height: 20)
        let slashX = start + 20 + ceil(projectWidth) + 12
        projectButton.frame = NSRect(x: start, y: midY - 10, width: 20 + ceil(projectWidth), height: 20)
        projectButton.isHidden = project.text.isEmpty || !threadVisible || plain
        slash.frame = NSRect(x: slashX, y: midY - 10, width: ceil(slashWidth), height: 20)
        var titleX = plain ? start : slashX + slashWidth + 12
        if !parentCrumb.isHidden {
            // The parent shows in full unless the whole breadcrumb would then overflow; then it collapses
            // to "..." (ChatHeader.tsx:130-164 in 2994).
            let slashWidth = ceil(parentSlash.textWidth)
            parentCrumb.collapsed = titleX + parentCrumb.fullWidth + 12 + slashWidth + 12 + ceil(title.textWidth) + 1 > titleRight
            parentCrumb.frame = NSRect(x: titleX, y: midY - 10, width: parentCrumb.width, height: 20)
            parentSlash.frame = NSRect(x: parentCrumb.frame.maxX + 12, y: midY - 10, width: slashWidth, height: 20)
            titleX = parentSlash.frame.maxX + 12
        }
        title.frame = NSRect(x: titleX, y: midY - 10, width: max(0, min(ceil(title.textWidth) + 1, titleRight - titleX)), height: 20)
        titleHit.frame = title.frame.insetBy(dx: 0, dy: 0)
        titleHit.frame.size.width += 18
        if !originBadge.isHidden {
            originBadge.frame = NSRect(x: titleHit.frame.maxX, y: midY - 8, width: badgeWidth, height: 16)
        }
        titleEditor.frame = NSRect(x: title.frame.minX - 4, y: midY - 11, width: max(80, title.frame.width + 8), height: 22)
        var x = bounds.width - 12 - 1
        // While the right panel is open, the terminal and panel toggles live on its tab bar.
        for toggle in toggles.reversed() where toggle.superview === self {
            let size = toggle.intrinsicContentSize
            x -= size.width
            toggle.frame = NSRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height)
            x -= 4
        }
        // Under Redesign the cost lives in the pill, which places it.
        if cost.superview === self {
            cost.isHidden = !plain || !threadVisible || cost.breakdown == nil
            let costSize = cost.intrinsicContentSize
            cost.frame = NSRect(x: x - costSize.width, y: midY - costSize.height / 2, width: costSize.width, height: costSize.height)
        }
    }
    public override func updateLayer() {
        // ChatView's bg-background header covers the scrolled rows in the default themes.
        // A theme's background image shows through (ThemeBackgroundView).
        layer?.backgroundColor = ThreadDesign.uses3814(dark: effectiveAppearance.isDark) && ThemeBackgroundView.image == nil
            ? Themed.color(\.background).cgColor(in: self) : nil
    }

}

/// The resting shadow of a card floating over Redesign's art, drawn along the card's corner and nothing else.
private final class CardShadowView: DSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); place() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); place() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); place() }
    /// The shadow lives on a sublayer: AppKit owns a layer-backed view's own shadow properties and resets them.
    private let shade = CALayer()
    private func place() {
        guard let layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if shade.superlayer == nil { layer.addSublayer(shade) }
        shade.frame = layer.bounds
        let path = SmoothCorners.path(shade.bounds, RedesignTokens.Radius.panel, flipped: false)
        RedesignTokens.Shadow.resting.apply(to: shade, path: path, dark: effectiveAppearance.isDark)
        CATransaction.commit()
    }
}

/// Keep the default fade in the view order between the scroller and header. A loose layer's
/// zPosition is ignored by offscreen layer rendering, which painted it behind the scroller.
private final class ThreadTopFadeView: DSView {
    let gradient = CAGradientLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        gradient.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull(), "locations": NSNull()]
        layer?.addSublayer(gradient)
    }
    override func layout() { super.layout(); gradient.frame = bounds }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The read-only thread: header over the timeline, on the panel background, and the right panel
/// with the diff beside them (ChatView.tsx:11240-11970). Feed it a projection with
/// `setProjection(_:)`; the expand and collapse state lives in `model`.
///
/// The app uses:
/// - `setProjection(_:projectTitle:workspaceRoot:)` on every `ThreadStore` update,
/// - `onLoadEarlier` to page in older history (call `ThreadStore.beginLoadEarlier`),
/// - `diffPanel.loader` for `getTurnDiff`, `setRightPanelOpen` and `onRightPanelChange` to keep
///   the panel's open state per thread, `toggleDiff()` for Cmd+D,
/// - `composer`, which floats over the bottom of the timeline and sets `bottomInset`, and
///   `setDraft(projectTitle:)` for the new-thread page (hero headline, centered composer).
public final class ThreadPanelView: DSView {
    public let header = ThreadHeaderView()
    /// Rewrite title's typing effect on the open thread's title, in the header and Redesign's title line.
    public var titleTyping: TitleTyping.Phase? {
        get { header.titleTyping }
        set { header.titleTyping = newValue; threadTitle.titleTyping = newValue }
    }
    /// `dismissFind` (5258 useChatShortcuts.ts:115-133, #28919): an Escape that nothing inside the chat used closes
    /// find, from anywhere in it. AppKit's `cancelOperation` bubbles from the focused view as T3's bubble listener
    /// does, so an embedded side chat's panel closes its own find before the window sees the key.
    public var onEscapeFind: (() -> Void)?
    public override func cancelOperation(_ sender: Any?) {
        if findOpen, let onEscapeFind { onEscapeFind() } else { super.cancelOperation(sender) }
    }

    /// Built the first time thread search opens; wire it through `lazyFindBar`.
    public let lazyFindBar = LazyView { ThreadFindBarView() }
    public var findBar: ThreadFindBarView { lazyFindBar.view }
    public var findOpen = false { didSet {
        // The details card makes room under the bar: inline it slides down and returns at once, as a popover it
        // slides both ways; the bar fades in (ThreadDetailsCard.tsx:163-170, popover.tsx:79-83, ThreadFindBar.tsx:62-66
        // in 2994, f92afe79c).
        let changed = findOpen != oldValue
        if changed, detailsOpen, let card = lazyDetailsCard.loaded, !card.isHidden, findOpen || timeline.detailsCardLeft == nil { detailsSlideFrom = card.frame.minY }
        if findOpen {
            findBar.isHidden = false
            if changed { Self.fadeIn(findBar) }
        } else { lazyFindBar.release() }
        if !findOpen { pendingFindMatch = nil; model.closeThreadFind(); timeline.threadFindMatch = nil }
        needsLayout = true
    } }
    /// `THREAD_FIND_BAR_RESERVED_HEIGHT`: the find bar's `top-3` and 36px height push the details card down.
    private var findInset: CGFloat { findOpen ? 48 : 0 }
    private var detailsSlideFrom: CGFloat?
    /// `transition-[top] duration-150 ease-out`, as an additive offset so the frame is final at once.
    private static func slide(_ view: NSView, by offset: CGFloat) {
        guard !Motion.reduced, let layer = view.layer else { return }
        let a = CABasicAnimation(keyPath: "transform.translation.y")
        a.fromValue = offset
        a.toValue = 0
        a.isAdditive = true
        a.duration = Motion.Durations.default
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
        layer.add(a, forKey: "findSlide")
    }
    /// `transition-opacity duration-150 ease-out starting:opacity-0`.
    private static func fadeIn(_ view: NSView) {
        guard !Motion.reduced, let layer = view.layer else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = Motion.Durations.default
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
        layer.add(a, forKey: "findFade")
    }
    private var pendingFindMatch: ThreadFindResult.Match?
    public func revealThreadFind(_ match: ThreadFindResult.Match) {
        pendingFindMatch = match
        timeline.threadFindMatch = match
        model.prepareThreadFind(match)
        if timeline.revealFindEntry(match.entryId) { pendingFindMatch = nil }
        else if let onLoadThrough { onLoadThrough(match.entryId, match.runId) }
        else { onLoadEarlier?() }
    }
    /// Loads rows until an entry shows: opens the folds of deferred turns that may hold it, then pages older history.
    public var onLoadThrough: (@MainActor (_ entryId: String, _ runId: String?) -> Void)?
    private var pendingCitation: ThreadFindResult.Match?
    private var pendingQuote: ThreadAssistantCitation?
    public func revealCitation(entryId: String, runId: String?, quote: ThreadAssistantCitation? = nil) {
        let match = ThreadFindResult.Match(entryId: entryId, runId: runId)
        pendingCitation = match
        pendingQuote = quote
        model.prepareThreadFind(match)
        if timeline.revealFindEntry(entryId) { pendingCitation = nil; citedEntryShown(entryId) }
    }

    private func citedEntryShown(_ entryId: String) {
        timeline.focusCitedEntry(entryId)
        guard let quote = pendingQuote else { return }
        pendingQuote = nil
        let findBarOpen: () -> Bool = { [weak self] in self?.lazyFindBar.loaded.map { !$0.isHidden } ?? false }
        if !timeline.highlightCitation(quote, in: entryId, findBarOpen: findBarOpen) {
            // AssistantCitationSource.tsx:216-222 at 6360.
            toasts.show(ToastView(title: "The quoted text has changed", message: "Showing the source response. The saved quote is unchanged.", kind: .warning))
        }
    }
    public let timeline = TimelineView()
    /// A side chat's pane: its file links offer no "Open diff" (`TimelineContext.guest`).
    public var isSideChat: Bool {
        get { timeline.context.guest }
        set { timeline.context.guest = newValue }
    }
    /// Redesign: the thread's project and title over the rows under the header.
    private let threadTitle = DitherThreadTitleView()
    /// Redesign: the fade at the window's top edge (`ThreadHeaderShadeView`).
    let headerShade = ThreadHeaderShadeView()
    /// Redesign: the rows fade into the ground above an open thread's composer and stay hidden under it (`ThreadComposerShadeView`).
    let composerShade = ThreadComposerShadeView()
    /// Redesign: whether the rows run up through the header row under `headerShade`, which an open thread's do.
    private var ditherTopFade = false
    /// The composer's lane, which the timeline's rows share (`ThreadDetailsPlacement.lane`).
    private(set) var readingLane = NSRect.zero
    public let composer = ComposerView()
    /// The queued messages docked above the composer; it hides itself when empty.
    public let queue = QueuedRunsView()
    /// Subagents' approvals above the composer, outside the banner stack (ChildThreadApprovals.tsx, ChatView.tsx:3640
    /// at 4928, #28516). Empty, it holds no views.
    public let childApprovals = ChildApprovalsView()
    /// The runtime request docked between the queue and the composer (ChatComposer.tsx's top
    /// drawer). Show one through `drawer`; the composer controller configures them.
    public let approvalPanel = ApprovalPanelView()
    /// The pending question's card, built the first time a question shows. Wire it through `lazyQuestionPanel`.
    public let lazyQuestionPanel = LazyView { QuestionPanelView() }
    public var questionPanel: QuestionPanelView { lazyQuestionPanel.view }
    /// The `/`, `@`, `$` and `#` menu, docked on the composer's top edge over the other attachments.
    public let commandMenu = ComposerCommandMenuView()
    /// Drives `commandMenu` from the composer's caret; the app supplies rows and acts on picks.
    public private(set) lazy var menus = ComposerMenuController(composer: composer, menu: commandMenu)
    /// "<label> is reconnecting|offline" (ChatView.tsx:3091-3142): the banner stack's front item, docked
    /// between the queue and the request panel. Shown through `showsEnvironmentBanner`.
    public let environmentBanner = EnvironmentBannerView()
    public var showsEnvironmentBanner = false { didSet { if showsEnvironmentBanner != oldValue { needsLayout = true } } }
    /// Redesign's header controls sit in the window's tab band, so its chat starts at the panel's top.
    private var chatTop: CGFloat { isEmbedded || ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 0 : ThreadHeaderView.height }
    /// A thread pop-out window's chat, the whole ChatView with its header (6316 ThreadPopoutHost.tsx:166-172). Under
    /// Redesign the window's own band holds the title pill and the header pill, and has no tabs, so the title pill
    /// names the thread even with thread tabs on.
    public var popoutHeader = false { didSet { if popoutHeader != oldValue { needsLayout = true } } }
    /// A side chat's chat inside its parent's right panel (`ChatView embedded`, SideChatPane.tsx:184-189): no
    /// header of its own and no right panel; the side chat pane's header sits above it.
    /// A linked thread's bar stands in the composer's place before the first page arrives (LinkedThreadPane.tsx:200-232).
    public var showsComposerWithoutThread = false { didSet { if showsComposerWithoutThread != oldValue { updateComposerShown() } } }
    public var isEmbedded = false { didSet { if isEmbedded != oldValue { needsLayout = true } } }
    /// A notice from the banner stack (the project clone's progress or failure), docked over the
    /// composer on drafts and threads alike. Shown through `showsNoticeBanner`.
    /// The notice banners are built the first time they show; wire them through the lazy holders.
    public let lazyNoticeBanner = LazyView { ComposerNoticeBannerView() }
    public let lazyGoalBanner = LazyView { ComposerNoticeBannerView() }
    /// `/clear`'s armed notice (ComposerFreshSession.tsx at 4928), keyed by thread; nil hides it.
    public let lazyFreshSessionBanner = LazyView { ComposerNoticeBannerView() }
    public var freshSessionKey: String? { didSet { if freshSessionKey != oldValue { needsLayout = true } } }
    /// "Sending once image is ready" while a send waits for pasted images (`heldComposerSendBannerItem`,
    /// ComposerHeldSendBanner.tsx at 5258, #40672), keyed by the draft; nil hides it.
    public let lazyHeldSendBanner = LazyView { ComposerNoticeBannerView() }
    /// A thread's move to a linked machine (`useThreadHandoffBannerItem`, ThreadHandoffBanner.tsx:83-256 at 6316), keyed
    /// by its `thread-handoff:` id; nil hides it.
    public let lazyHandoffBanner = LazyView { ComposerNoticeBannerView() }
    public var handoffKey: String? { didSet { if handoffKey != oldValue { needsLayout = true } } }
    public var heldSendKey: String? { didSet { if heldSendKey != oldValue { needsLayout = true } } }
    /// "Using <fallback>" on a new thread whose default provider is out of usage (`modelFallbackBannerItem`,
    /// ComposerUsageLimits.tsx:80-126 at 4928), keyed by the exhausted window; nil hides it.
    public let lazyFallbackBanner = LazyView { ComposerNoticeBannerView() }
    public var fallbackKey: String? { didSet { if fallbackKey != oldValue { needsLayout = true } } }
    /// "Replying to" (ChatComposer.tsx `replyBannerItems` at 4928), keyed by the reply's context id; nil hides it.
    public let lazyReplyBanner = LazyView { ComposerNoticeBannerView() }
    public var replyKey: String? { didSet { if replyKey != oldValue { needsLayout = true } } }
    /// "Subagent needs input" (ChatView.tsx:7462-7497), keyed by the first child like T3's `child-input:<id>`.
    public let lazyChildInputBanner = LazyView { ComposerNoticeBannerView() }
    public var childInputBanner: ComposerNoticeBannerView { lazyChildInputBanner.view }
    public var childInputKey: String? { didSet { if childInputKey != oldValue { needsLayout = true } } }
    public let lazyRecoveryBanner = LazyView { ComposerNoticeBannerView() }
    /// "Stopping" or "Agent not responding to Stop" with Force stop (`runStopNowItem`, ThreadActivityBanners.tsx:154-195
    /// at 4928); nil hides it.
    public let lazyRunStopBanner = LazyView { ComposerNoticeBannerView() }
    public var runStopState: RunStop.State? { didSet { if runStopState != oldValue { needsLayout = true } } }
    public var noticeBanner: ComposerNoticeBannerView { lazyNoticeBanner.view }
    public var goalBanner: ComposerNoticeBannerView { lazyGoalBanner.view }
    public var recoveryBanner: ComposerNoticeBannerView { lazyRecoveryBanner.view }
    public var showsGoal = false { didSet { if showsGoal != oldValue { needsLayout = true } } }
    /// "Running: <task>" or "Waiting on subagent <title>" (ThreadActivityBanners.tsx:100-170), after the goal.
    public let lazyBackgroundWorkBanner = LazyView { ComposerNoticeBannerView() }
    public var backgroundWorkBanner: ComposerNoticeBannerView { lazyBackgroundWorkBanner.view }
    public var showsBackgroundWork = false { didSet { if showsBackgroundWork != oldValue { needsLayout = true } } }
    /// The default timeline's "Waiting on you" line for work only the user can finish (ThreadActivityBanners.tsx:231-250
    /// at 6316). Built the first time it shows.
    public let lazyUserActionBanner = LazyView { ComposerNoticeBannerView() }
    public var showsUserAction = false { didSet { if showsUserAction != oldValue { needsLayout = true } } }
    /// Redesign shows the background work as this quiet indicator under the composer, at the right beside the
    /// context ring, instead of the banner pill above it.
    public let waitingIndicator = DitherWaitingView()
    /// The quiet patch behind the context ring under Redesign; the ring itself is the composer's meter, moved here.
    private let ringPill: DitherPillSurface = { let s = DitherPillSurface(); s.quiet = true; return s }()
    /// "Branch changed from <branch>" (ChatView.tsx:7801-7837), keyed like T3's `branch-mismatch:<key>`.
    public let lazyBranchBanner = LazyView { ComposerNoticeBannerView() }
    public var branchBanner: ComposerNoticeBannerView { lazyBranchBanner.view }
    public var branchMismatchKey: String? { didSet { if branchMismatchKey != oldValue { needsLayout = true } } }
    public var showsRecovery = false { didSet { if showsRecovery != oldValue { needsLayout = true } } }
    public let tasksView = ThreadTasksView()
    public let lazyPlanFollowUpBanner = LazyView { ComposerNoticeBannerView() }
    public var planFollowUpBanner: ComposerNoticeBannerView { lazyPlanFollowUpBanner.view }
    public var showsPlanFollowUp = false { didSet { if showsPlanFollowUp != oldValue { needsLayout = true } } }
    private let threadFileDrop = ComposerFileDrop()
    private let fileDropOverlay = ThreadFileDropOverlay()

    private let lazyServerUpdateBanner = LazyView { ComposerNoticeBannerView() }
    private var serverUpdateBanner: ComposerNoticeBannerView { lazyServerUpdateBanner.view }
    /// Fed by the app's server updater for the open thread's environment. Hidden views hold no update
    /// task or subscription.
    public var serverUpdateNotice: ComposerServerUpdateNotice? {
        didSet {
            guard serverUpdateNotice != oldValue else { return }
            if let notice = serverUpdateNotice {
                serverUpdateBanner.apply(notice.content)
                serverUpdateBanner.disabledActions = notice.actionEnabled ? [] : [0]
                // `ComposerServerUpdateStatus`'s tooltip; "available" has its own on the title.
                if case .available = notice.status { serverUpdateBanner.setTooltip(nil) } else { serverUpdateBanner.setTooltip(notice.title + ": " + notice.detail) }
                serverUpdateBanner.onAction = { [weak self] index in self?.onServerUpdateAction?(index) }
            }
            needsLayout = true
        }
    }
    /// The notice's button (0), or its X (nil, "Dismiss update notice", ChatView.tsx:3209-3220).
    public var onServerUpdateAction: ((Int?) -> Void)?
    public var showsNoticeBanner = false { didSet { if showsNoticeBanner != oldValue { needsLayout = true } } }
    /// The `/usage-limits` result, a notice in the banner stack. Its X plays the stack's exit, then clears it.
    public var usageLimitsBanner: UsageLimitsBannerView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let b = usageLimitsBanner {
                if queue.superview === self { addSubview(b, positioned: .above, relativeTo: queue) }
                else { addSubview(b, positioned: .below, relativeTo: composer) }
                b.dismiss.action = { [weak self, weak b] in
                    guard let self, let b else { return }
                    bannerStack.requestDismiss(Self.usageLimitsId(b))
                }
            }
            needsLayout = true
        }
    }
    /// The notices behind the front banner: the peek, and the floating cards it opens on hover.
    public let bannerStack = ComposerBannerStackView()
    lazy var readAloudBar: ReadAloudBarView = {
        let bar = ReadAloudBarView()
        bar.onShownChange = { [weak self] in self?.needsLayout = true }
        return bar
    }()
    static func usageLimitsId(_ banner: UsageLimitsBannerView) -> String { "usage-limits:\(ObjectIdentifier(banner).hashValue)" }

    /// `composerBannerItems` (ChatView.tsx:7776-7839) in T3's order: limit recovery, usage limits, the
    /// project clone, the system items (environment, server update; ChatView.tsx:3091-3224), then the
    /// child input, the goal and background work, then the branch change notice. Not built yet: Codex feedback,
    /// auto balance updates.
    func bannerStackItems(docked: Bool, composerVisible: Bool) -> [ComposerBannerStackItem] {
        var items: [ComposerBannerStackItem] = []
        let notice = { (id: String, view: ComposerNoticeBannerView) -> ComposerBannerStackItem in
            var item = ComposerBannerStackItem(id: id, view: view, priority: view.content?.priority, height: { _ in ComposerNoticeBannerView.height })
            if view.content?.dismissible == true {
                view.onDismissRequest = { [weak self] in self?.bannerStack.requestDismiss(id) }
                item.onDismiss = { [weak view] in view?.onAction?(nil) }
            } else {
                view.onDismissRequest = nil
            }
            return item
        }
        if docked && showsRecovery {
            items.append(ComposerBannerStackItem(id: "usage-limit-recovery", view: recoveryBanner, priority: .urgent,
                                                 height: { _ in ComposerNoticeBannerView.height }))
        }
        if docked, let usage = usageLimitsBanner {
            items.append(ComposerBannerStackItem(id: Self.usageLimitsId(usage), view: usage, priority: .notice,
                                                 height: { [usage] in usage.height(forWidth: $0) },
                                                 onDismiss: { [weak self, weak usage] in
                                                     if let self, usageLimitsBanner === usage { usageLimitsBanner = nil }
                                                 }))
        }
        // Thread-scoped ids, like T3's `goal:${threadId}`: a thread switch drops the old item, which
        // cancels a dismiss still playing instead of running it against the new thread's banner.
        let thread = model.projection?.thread.id.rawValue ?? ""
        if showsNoticeBanner && composerVisible { items.append(notice("project-clone:" + thread, noticeBanner)) }
        if composerVisible, let key = fallbackKey { items.append(notice("fallback-model:" + key, lazyFallbackBanner.view)) }
        if docked, let key = freshSessionKey { items.append(notice("fresh-session:" + key, lazyFreshSessionBanner.view)) }
        // `heldSendItems` follow the fresh session (ChatView.tsx:2834-2851 at 5258).
        if composerVisible, let key = heldSendKey { items.append(notice("held-composer-send:" + key, lazyHeldSendBanner.view)) }
        if docked && showsEnvironmentBanner {
            items.append(ComposerBannerStackItem(id: "environment-unavailable", view: environmentBanner,
                                                 height: { _ in EnvironmentBannerView.height }))
        }
        if let update = serverUpdateNotice, composerVisible {
            // T3 3814 useSystemComposerBanners.tsx: idle offers live in the sidebar update control.
            if case .available = update.status {
                if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { items.append(notice("server-version", serverUpdateBanner)) }
            } else { items.append(notice("server-version", serverUpdateBanner)) }
        }
        // `handoffItems` follow the system items (ChatView.tsx:3109-3191 at 6316).
        if docked, let key = handoffKey { items.append(notice(key, lazyHandoffBanner.view)) }
        let legacyStatus = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        // Redesign's Stop button already reads Stopping; only an unanswered Stop gets a banner.
        if docked && legacyStatus && runStopState == .unresponsive { items.append(notice("run-stop:" + thread, lazyRunStopBanner.view)) }
        if docked && legacyStatus, let key = childInputKey { items.append(notice("child-input:" + key, childInputBanner)) }
        if docked && legacyStatus && showsGoal { items.append(notice("goal:" + thread, goalBanner)) }
        if docked && legacyStatus && showsBackgroundWork { items.append(notice("background-work:" + thread, backgroundWorkBanner)) }
        if docked, let key = branchMismatchKey { items.append(notice("branch-mismatch:" + key, branchBanner)) }
        // The reply follows the thread's own banners (`[...props.bannerItems, ...replyBannerItems]`, ChatComposer.tsx at 4928).
        if docked, let key = replyKey { items.append(notice("reply-to:" + key, lazyReplyBanner.view)) }
        // `ReadAloudBar` sits on the composer while a reply is read (ChatComposer.tsx:4677 at 6347).
        if composerVisible, readAloudBar.shown {
            items.append(ComposerBannerStackItem(id: "read-aloud", view: readAloudBar, priority: .activity,
                                                 height: { _ in ReadAloudBarView.height }))
        }
        return items
    }

    public enum Drawer: Sendable { case none, approval, question }
    public var drawer = Drawer.none { didSet { if drawer != oldValue { needsLayout = true } } }
    /// The stash count tab on the dock's right (`ComposerStashBadge`); hidden at zero.
    public let stashBadge = ComposerStashBadgeView()
    public var showsStashBadge = false { didSet { if showsStashBadge != oldValue { needsLayout = true } } }
    /// Redesign's subagent strip: a pill left of Queued while subagents run or wait, which shows and hides the
    /// Subagents tab in the right panel. Built the first time a thread has subagents; `ThreadLineageController` feeds it.
    public let lazySubagentPill = LazyView { SubagentStripPillView() }
    /// Redesign, on a delegated task thread: "Back to <parent>" at the left of the pill row. Nil hides it.
    public let lazyParentPill = LazyView { DitherParentPillView() }
    /// Redesign's Scroll to end, a pill in the row above the composer (the user, 2026-11-21: "just move it over here
    /// and make it a pill like the rest"). The default themes keep the timeline's own.
    let lazyScrollToEndPill = LazyView { () -> ComposerStashBadgeView in
        let pill = ComposerStashBadgeView(icon: .chevronDown, title: "Scroll to end", describe: { _ in "Scroll to end" })
        pill.showsCount = false
        return pill
    }
    public var parentPillTitle: String? { didSet { if parentPillTitle != oldValue { needsLayout = true } } }
    public var onOpenParentPill: (() -> Void)?
    public var showsSubagentStrip = false { didSet { if showsSubagentStrip != oldValue { needsLayout = true } } }
    /// The right panel shows the Subagents tab, which the pill reads as open.
    var subagentsPanelShown: Bool { panelState.isOpen && panelState.active == .subagents }
    /// Every background task is a subagent the strip already shows, so the waiting indicator under the composer stays
    /// hidden while the strip is on.
    public var subagentStripCoversBackgroundWork = false { didSet { if subagentStripCoversBackgroundWork != oldValue { needsLayout = true } } }
    /// The stash list, docked where the `/` menu goes; the `/` menu wins when both are open.
    /// Built the first time it opens. Wire it and push entries through `lazyStashMenu`.
    public let lazyStashMenu = LazyView { ComposerStashMenuView() }
    public var stashMenu: ComposerStashMenuView { lazyStashMenu.view }
    public var stashMenuOpen = false { didSet { if stashMenuOpen != oldValue { needsLayout = true } } }
    /// "Loading messages..." over the composer while the thread syncs (`ComposerActivityRow`).
    public let activityRow = ComposerActivityRowView()
    private let timelineStatus = ThreadNowFooterView()
    public private(set) var timelineStatusIds: [String] = []

    /// T3 3814 ThreadNow.tsx:83-105 orders attention, work, sync, then goal at the timeline end.
    private func updateTimelineStatus() {
        guard !isDraft, !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) else {
            timelineStatusIds = []
            timelineStatus.update([])
            timeline.setStatusFooter(nil, height: 0)
            return
        }
        var lines: [(String, ComposerNoticeBannerView)] = []
        // A Stop that went unanswered needs the user; one in progress is the thread's work (useThreadLifecycle.tsx:739-741).
        let runStop = runStopState.flatMap { _ in lazyRunStopBanner.loaded }
        if runStopState == .unresponsive, let runStop { lines.append(("attention", runStop)) }
        else if childInputKey != nil, let view = lazyChildInputBanner.loaded { lines.append(("attention", view)) }
        if runStopState != .stopping, showsUserAction, let view = lazyUserActionBanner.loaded { lines.append(("user-action", view)) }
        if runStopState == .stopping, let runStop { lines.append(("work", runStop)) }
        else if showsBackgroundWork, let view = lazyBackgroundWorkBanner.loaded { lines.append(("work", view)) }
        if showsGoal, let view = lazyGoalBanner.loaded { lines.append(("goal", view)) }
        let tall = CGFloat(lines.count) * 28
        // The sync line comes and goes within a second or two, so it sits last, in the timeline's end padding, and
        // takes no height: the chat no longer moves by a line as it shows and hides (6347 MessagesTimeline.tsx,
        // ThreadNow.tsx, #47022, #48344).
        if showsActivity {
            timelineStatus.sync.apply(.init(variant: .neutral, icon: .refreshCw,
                title: activityRow.phase == .loading ? "Loading messages..." : "Syncing messages..."))
            lines.append(("sync", timelineStatus.sync))
        }
        timelineStatusIds = lines.map(\.0)
        // Background work's open details hang under its line (6360 ThreadNow.tsx, #57935).
        let details = runStopState != .stopping && timelineStatusIds.contains("work") ? backgroundWorkDetails : nil
        let detailsHeight = details.map { ceil($0.height(forWidth: timeline.laneFrame.width)) } ?? 0
        timelineStatus.update(lines, details: details, detailsHeight: detailsHeight)
        timeline.setStatusFooter(lines.isEmpty ? nil : timelineStatus, height: tall + detailsHeight)
    }
    /// The default themes' inline background work details, open under the status line. Nil closes them.
    public var backgroundWorkDetails: BackgroundWorkDetailsBody? {
        didSet {
            guard backgroundWorkDetails !== oldValue else { return }
            backgroundWorkDetails?.onHeightChange = { [weak self] in self?.needsLayout = true }
            needsLayout = true
        }
    }
    public var showsActivity = false { didSet { if showsActivity != oldValue { needsLayout = true } } }
    /// Redesign's placeholder while an opened thread's first messages load: only once the delayed "Loading messages"
    /// status shows (0.4 s), so a thread that loads within that never flashes it, and gone as the first rows land.
    let loadingSkeleton = StateSkeletonView(shape: .thread)
    func syncLoadingSkeleton() {
        loadingSkeleton.isHidden = !(ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !isDraft && !isEmbedded
            && showsActivity && activityRow.phase == .loading && timeline.items.isEmpty)
    }
    public let hero = DraftHeroView()
    /// The draft's context strip under the composer, with the "Run on" control.
    public let contextStrip = ComposerContextStripView()
    /// `shouldShowComposerContextStrip` on the draft page: the project has a machine to show
    /// (BranchToolbar.logic.ts:59-81). The checkout and branch controls are not drawn yet.
    public var showsContextStrip = false { didSet { if showsContextStrip != oldValue { needsLayout = true } } }
    /// Redesign's machine and workspace row under the composer, in place of the checkout and ref pills.
    public let deviceRow = DitherDeviceRowView()
    public var showsDeviceRow = false { didSet { if showsDeviceRow != oldValue { needsLayout = true } } }
    /// Redesign's notices on the new-thread page: one quiet control at the project row's trailing end.
    public let draftNotices = DitherNoticeControlView()
    /// The thread error banner over the top of the timeline (ChatView.tsx:11355-11375).
    public let errorBanner = ThreadErrorBannerView()
    /// The composer provider's status (ProviderStatusBanner.tsx), above the error banner in the
    /// same top column (ChatView.tsx:11356-11362).
    public let providerBanner = ThreadErrorBannerView()
    /// T3's top-right toast stack (`ToastProvider`), placed against the window, above everything.
    public let toasts = ToastViewport()
    /// Showing the new-thread draft page instead of a thread.
    public private(set) var isDraft = false
    private var composerShown = false
    public let model = ThreadViewModel()
    private var applyingProjection = false
    private var proactivePanels = SettingsProactivePanels()
    private var panelActionRevision = 0
    public var proactiveRepositoryIsGit: Bool? { didSet { if proactiveRepositoryIsGit != oldValue { evaluateProactivePanels() } } }
    public var proactiveLinkedPullRequestKey: String? { didSet { if proactiveLinkedPullRequestKey != oldValue { evaluateProactivePanels() } } }
    public var onProactivePullRequest: (() -> Void)?
    /// A timeline click opens the diff on its own turn, not on Changes.
    private var explicitDiffOpen = false

    public func evaluateProactivePanels() {
        guard !applyingProjection, !switchingThread, window != nil, !isDraft, let projection = model.projection else { return }
        let latest = projection.runs.max { $0.ordinal < $1.ordinal }
        let running = projection.runs.last { $0.status == .running || $0.status == .waiting }
        let summary = summaries.first { $0.runId == latest?.id }
        let action = proactivePanels.update(thread: projection.thread.id.rawValue, running: running?.id.rawValue,
            settled: latest?.id.rawValue, completed: latest?.status == .completed, linkedTarget: proactiveLinkedPullRequestKey,
            // The sheet layout turns proactive panels off (6316 ChatView.tsx:2484); Redesign has it in wider windows too.
            revision: panelActionRevision, enabled: ClientSettingsStore.shared.current.bool("proactivePanelsEnabled") && !sheetLayout,
            checkpointStatus: summary?.status, fileCount: summary?.totals.count ?? 0,
            changedLines: summary.map { $0.totals.additions + $0.totals.deletions } ?? 0,
            isRepository: proactiveRepositoryIsGit, activeSurface: panelState.active?.kind.rawValue)
        switch action {
        case .none: break
        case .pullRequest: onProactivePullRequest?()
        case .diff:
            // The panel opens on the scope picked last (`selectDefaultScope`, 6316 useProactivePanels.ts:268);
            // without git scopes, on the finished turn.
            var next = panelState; next.open(.diff)
            setPanelState(next, animated: true); onPanelChange?(next, [])
            if diffPanel.selectsGitScopes { diffPanel.selectGitScope(DiffPanelView.defaultScope) }
            else if let run = latest?.id { diffPanel.open(runId: run, filePath: nil) }
        }
    }
    /// The thread the Subagents panel was last offered for, so its first offer on a thread can be told apart.
    private var subagentsOfferThread: ThreadId?

    /// Opens the Subagents panel by itself when `keys`, the running top-level subagents, has one it was never
    /// offered. Default themes follow T3's proactive panels (6316 useProactivePanels.ts:136-190,
    /// rightPanelStore.ts:1070-1097): on with `proactivePanelsEnabled`, and a thread opened with subagents running
    /// opens it too. Redesign has its own switch, on by default, and opens it only for a subagent that starts while
    /// the thread shows. Neither opens it in the sheet layout, takes a tab the user has open, or moves the focus.
    // ponytail: T3's ordering against a linked pull request and its loading deferrals are left out, port them if
    // the two panels start fighting over a finished turn.
    public func offerSubagentsPanel(_ keys: Set<String>) {
        guard !applyingProjection, !switchingThread, window != nil, !isHiddenOrHasHiddenAncestor, !isDraft,
              let id = model.projection?.thread.id else { return }
        let first = subagentsOfferThread != id
        subagentsOfferThread = id
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let settings = ClientSettingsStore.shared.current
        let enabled = settings.bool(redesign ? "redesignSubagentsPanel" : "proactivePanelsEnabled") && !sheetLayout
        var next = panelState
        next.offerSubagents(keys, opening: enabled && !(redesign && first))
        guard next != panelState else { return }
        setPanelState(next, animated: true)
        onPanelChange?(next, [])
    }

    /// The top fade (a user decision, 2026-10-21, instead of T3's header bar and `topbar-scroll-fade`): the rows run
    /// on under the thread header and fade out toward the panel's top, so no band marks the header. Over an opaque
    /// background it is a background-colored overlay, which costs scrolling nothing. Redesign has no fade: an open
    /// thread's rows run under `headerShade`.
    private let fade = CAGradientLayer()
    private let defaultFade = ThreadTopFadeView()
    /// How far below the header the fade reaches.
    static let fadeOverhang: CGFloat = 16
    /// The overlay's opacity at `y`, 0 at the panel's top to 1 at the fade's bottom: one smooth ease from 85% at the very
    /// top to none, with no solid part, so nothing reads as a bar (the user: "remove it everywhere").
    static func topFade(_ y: Double) -> Double {
        let t = min(1, max(0, y))
        return 0.85 * (1 - t * t * (3 - 2 * t))
    }
    static let fadeStops = (0...10).map { Double($0) / 10 }
    /// How far the panel's top sits below the window's under Dither (the tab strip band), which the timeline reaches up through.
    private var ditherOverhang: CGFloat {
        guard !isEmbedded, ThemeRuntime.isDither(dark: effectiveAppearance.isDark), let content = window?.contentView else { return 0 }
        let top = content.convert(NSPoint(x: 0, y: bounds.minY), from: self).y
        return min(DitherChrome.band, max(0, content.isFlipped ? top : content.bounds.height - top))
    }

    private weak var sheetPreviousResponder: NSResponder?
    private var sheetWasOpen = false
    public var rightPanelSheetOpen: Bool { rightPanelOpen && sheetLayout && !rightPanelMaximized }
    /// The thread column's floor beside an inline panel: T3's 360px, and Redesign's reading width in its card.
    private var chatMinWidth: CGFloat {
        ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !isEmbedded ? RedesignTokens.Thread.minReading
            : RightPanelView.chatMinWidth
    }
    /// The right panel shows as a sheet over the thread (`RightPanelView.isSheet`).
    private var sheetLayout: Bool {
        RightPanelView.isSheet(viewport: viewportWidth, container: bounds.width, chatMin: chatMinWidth)
    }

    /// SheetPopup uses a modal focus scope. Routed by the existing app key dispatcher.
    public func handleRightPanelSheetKey(_ event: NSEvent) -> Bool {
        guard rightPanelSheetOpen, event.window === window,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        var responderView = window?.firstResponder as? NSView
        while let current = responderView {
            if current is ModalHost { return false }
            responderView = current.superview
        }
        if event.keyCode == 53 {
            if lazyDiffPanel.loaded?.handleReviewEscape() == true { return true }
            // An editor in the sheet that takes Escape itself, like a title, comment or reply editor, cancels its edit
            // and the sheet stays (#43220, #43133, #43118, #43147). The delegate runs the cancel when it claims it.
            if let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: rightPanel),
               editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true { return true }
            // A held Esc that closed a nested menu leaves the sheet open (RightPanelSheet.tsx at 5258, #42262).
            if event.isARepeat { return false }
            hideRightPanel()
            return true
        }
        guard event.keyCode == 48 else { return false }
        let controls = rightPanelSheetFocusTargets()
        guard !controls.isEmpty else { window?.makeFirstResponder(rightPanel); return true }
        var focused = window?.firstResponder as? NSView
        if let editor = focused as? NSTextView, editor.isFieldEditor { focused = editor.delegate as? NSView }
        let index = controls.firstIndex { control in focused === control || focused?.isDescendant(of: control) == true }
        let reverse = event.modifierFlags.contains(.shift)
        let next = index.map { ($0 + (reverse ? controls.count - 1 : 1)) % controls.count } ?? (reverse ? controls.count - 1 : 0)
        window?.makeFirstResponder(controls[next])
        return true
    }
    // MARK: Workspace areas (F6)

    /// The right panel's stop in the F6 cycle, nil while it is closed. A sheet panel is modal, so it keeps focus.
    public var workspacePanelArea: NSView? {
        rightPanelOpen && !rightPanel.isHiddenOrHasHiddenAncestor && rightPanel.frame.width > 0 ? rightPanel : nil
    }
    /// The chat column's stops, nil while the maximized panel covers it (`data-chat-column-maximized-away`).
    public var workspaceChatVisible: Bool { !(rightPanelOpen && rightPanelMaximized) && !timeline.isHiddenOrHasHiddenAncestor }

    /// `focusArea` for the panel (workspaceFocus.ts at 6316): a side chat's message input, then the open surface's
    /// first control, then the active tab.
    public func focusRightPanelArea() -> Bool {
        guard let window, workspacePanelArea != nil else { return false }
        let targets = rightPanelSheetFocusTargets()
        let tabs = targets.filter { $0 is PanelTabView }
        let surface = targets.filter { !($0 is PanelTabView) && !$0.isDescendant(of: rightPanel.add) }
        let input = surface.first { $0 is ComposerView || ($0 as? NSTextView)?.isEditable == true }
        let active = tabs.first { ($0 as? PanelTabView)?.isActive == true }
        for target in [input, surface.first, active].compactMap({ $0 }) {
            if let composer = target as? ComposerView { composer.focus(); if composer.isEditorFocused { return true } }
            else if window.makeFirstResponder(target) { return true }
        }
        return false
    }

    private func rightPanelSheetFocusTargets() -> [NSView] {
        func collect(_ view: NSView) -> [NSView] {
            guard !view.isHiddenOrHasHiddenAncestor else { return [] }
            if let control = view as? ControlView, !control.isEnabled { return [] }
            if view.acceptsFirstResponder { return [view] }
            return view.subviews.flatMap(collect)
        }
        return rightPanel.subviews.flatMap(collect)
    }
    private let rightPanelBackdrop = RightPanelSheetBackdropView()
    /// Redesign: the resting shadow of the drawer's and the right panel's cards where they float over the art. The
    /// cards clip to their corners, so the shadow is its own view under each.
    private let drawerShadow = CardShadowView()
    private let panelShadow = CardShadowView()
    let rightPanel = RightPanelView()
    /// `RightPanelMaximizeControl`, shown left of the window's panel toggles while the panel is open.
    let maximize = ToggleView(nil, icon: .maximize2, variant: .ghost, size: .sm)
    /// The diff surface; `diffPanel` builds it. Wire and feed it through `lazyDiffPanel`.
    public var diffPanel: DiffPanelView { rightPanel.diff }
    public var lazyDiffPanel: LazyView<DiffPanelView> { rightPanel.lazyDiff }
    /// The terminal drawer under the chat column; `TerminalController` fills it.
    /// Built the first time it opens. Wire it through `lazyTerminalDrawer`.
    public let lazyTerminalDrawer = LazyView { TerminalDrawerView() }
    public var terminalDrawer: TerminalDrawerView { lazyTerminalDrawer.view }
    public private(set) var terminalOpen = false
    /// The drawer's height while open (already clamped by the controller).
    public private(set) var terminalHeight: CGFloat = 0
    /// `resolveTerminalDrawerMaxHeight` (ThreadTerminalDrawer.tsx:108-120): the composer overlays the
    /// timeline, so the drawer stops where it would push the composer into the header. The composer's
    /// share is the room the timeline keeps clear for it (`composerReservedHeight`).
    public var terminalMaxHeight: CGFloat {
        TerminalDrawerState.maxHeight(windowHeight: window?.contentView?.bounds.height ?? bounds.height,
                                      columnHeight: bounds.height - (drawerIsCard ? RedesignTokens.Space.s : 0),
                                      headerHeight: chatTop, composerHeight: timeline.bottomInset)
    }
    /// Redesign draws the drawer as a card `Space.s` in from the thread's sides and the window's bottom.
    var drawerIsCard: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !isEmbedded
    }
    /// The header's terminal toggle was clicked (`terminal.toggle`).
    public var onTerminalToggle: (@MainActor () -> Void)?
    /// The thread details card (`ThreadDetailsPanel`): workspace, branch and git actions.
    /// Built the first time it opens. Controllers wire it with `lazyDetailsCard.configure` and fill it there
    /// and while it is loaded.
    public let lazyDetailsCard = LazyView { ThreadDetailsCardView() }
    public var detailsCard: ThreadDetailsCardView { lazyDetailsCard.view }
    /// T3 keeps the card's inline and popover visibility apart (rightPanelStore.ts:117-120 and 200-203). Inline, it
    /// stays as the user left it. As a popover over a narrow chat it opens on demand and closes on an outside
    /// press or Escape (ThreadDetailsCard.tsx:137-176), so it never sits over the thread for good.
    private var detailsInlineOpen = false
    private var detailsPopoverOpen = false
    /// The card pins inline beside the chat lane (true) or pops over the chat (false), as of the last layout.
    public private(set) var detailsInline = false
    public var detailsOpen: Bool { detailsInline ? detailsInlineOpen : detailsPopoverOpen }
    private var detailsPopoverMonitor: Any?
    /// The header's details toggle was clicked.
    public var onDetailsToggle: (@MainActor () -> Void)?
    /// The details card opened or closed, by the toggle or because the column changed width.
    public var onDetailsServersVisibilityChange: (@MainActor () -> Void)?
    public var onDetailsVisibilityChange: (@MainActor () -> Void)?
    /// `rightPanelState.maximized` (ChatView.tsx:2390 in 2994, 71f6f1db8): the thread's panel asked to fill the
    /// window. A narrow window can maximize too, which leaves the sheet presentation. It stays with the thread through a
    /// close, a thread switch and a relaunch.
    public var rightPanelMaximized: Bool { panelState.maximized == true && canMaximizeRightPanel }
    /// `canMaximizeRightPanel = rightPanelOpen` (ChatView.tsx, 70eccd48e4 #25389 at 3814).
    var canMaximizeRightPanel: Bool { rightPanelOpen }
    private var summaries: [TurnDiffSummary] = []
    /// "Open diff" on a chat file chip (6316 ChatMarkdown.tsx:1043-1079, #53194): only for a link in this thread's
    /// folder that a turn changed. Nil hides the item.
    public func openInDiffAction(_ meta: FileLinkMeta, cwd: String?) -> (() -> Void)? {
        guard let linkPath = meta.workspaceRelativePath, let cwd, cwd == model.workspaceRoot,
              let target = TurnDiffs.diffTarget(forLink: linkPath, in: summaries) else { return nil }
        return { [weak self] in
            guard let self else { return }
            var next = self.panelState; next.open(.diff)
            self.setPanelState(next, animated: true); self.onPanelChange?(next, [])
            self.diffPanel.open(runId: target.runId, filePath: target.path)
        }
    }
    /// Development (`--open-diff`): open the panel on the newest run that changed files once the
    /// thread's checkpoints arrive.
    public var opensChangedTurnOnLoad = false

    /// The user scrolled near the first loaded row.
    public var onLoadEarlier: (@MainActor () -> Void)? {
        get { timeline.onNearTop }
        set { timeline.onNearTop = newValue }
    }

    /// Height of whatever floats over the bottom of the timeline (the composer).
    public var bottomInset: CGFloat {
        get { timeline.bottomInset }
        set { timeline.bottomInset = newValue }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        threadTitle.isHidden = true
        _ = ThreadTabsSetting.observe { [weak self] in self?.needsLayout = true }
        addSubview(timeline)
        headerShade.isHidden = true
        addSubview(headerShade)
        composerShade.isHidden = true
        addSubview(composerShade)
        addSubview(threadTitle)
        addSubview(defaultFade)
        addSubview(header)
        hero.isHidden = true
        addSubview(hero)
        composer.isHidden = true
        queue.isHidden = true
        approvalPanel.isHidden = true
        // Back to front: queue, request panel, composer (each slides under the next).
        addSubview(queue)
        tasksView.isHidden = true; addSubview(tasksView)
        tasksView.onHeightChange = { [weak self] in self?.needsLayout = true }
        environmentBanner.isHidden = true
        addSubview(environmentBanner)
        activityRow.isHidden = true
        addSubview(activityRow)
        loadingSkeleton.isHidden = true
        addSubview(loadingSkeleton)
        timeline.onEmptyChanged = { [weak self] in self?.syncLoadingSkeleton() }
        stashBadge.isHidden = true
        addSubview(stashBadge)
        lazyParentPill.configure { [weak self] pill in
            pill.isHidden = true
            pill.action = { [weak self] in self?.onOpenParentPill?() }
        }
        lazySubagentPill.configure { [weak self] pill in
            pill.isHidden = true
            pill.expanded = self?.subagentsPanelShown ?? false
            pill.onToggle = { [weak self] in self?.mutatePanel { $0.toggle(.subagents); return [] } }
        }
        // Above every attachment (`z-20`), under the drawers and menus.
        bannerStack.isHidden = true
        bannerStack.onLayoutChange = { [weak self] in self?.needsLayout = true }
        addSubview(bannerStack)
        addSubview(approvalPanel)
        contextStrip.isHidden = true
        addSubview(contextStrip)
        deviceRow.isHidden = true
        addSubview(deviceRow)
        draftNotices.isHidden = true
        addSubview(draftNotices)
        addSubview(commandMenu)
        addSubview(composer)
        // Empty and hidden until a subagent asks; in place so a change can ask the panel for a layout.
        childApprovals.isHidden = true
        addSubview(childApprovals, positioned: .below, relativeTo: composer)
        composer.onHeightChange = { [weak self] in self?.needsLayout = true }
        menus.onLayoutChange = { [weak self] in self?.needsLayout = true }
        queue.onHeightChange = { [weak self] in self?.needsLayout = true }
        fade.locations = Self.fadeStops.map { NSNumber(value: $0) }
        fade.actions = ["bounds": NSNull(), "position": NSNull(), "colors": NSNull()]
        layer?.addSublayer(fade)
        timeline.context.model = model
        timeline.onFocusLost = { [weak self] in self?.composer.focus() }
        timeline.onScrollToEndChange = { [weak self] in if self?.timeline.hostsScrollToEnd == true { self?.needsLayout = true } }
        model.onChange = { [weak self] change in
            guard let self else { return }
            self.timeline.setItems(self.model.items, change: change)
            if !self.switchingThread, !self.model.threadRowsPending { self.timeline.isInert = false }
            if let match = self.pendingFindMatch { self.revealThreadFind(match) }
            if let match = self.pendingCitation, self.timeline.revealFindEntry(match.entryId) { self.pendingCitation = nil; self.citedEntryShown(match.entryId) }
        }
        // Banners overlay the timeline without changing its content height (`z-20`).
        addSubview(errorBanner)
        addSubview(providerBanner)
        rightPanel.isHidden = true
        for s in [drawerShadow, panelShadow] { s.isHidden = true; addSubview(s, positioned: .below, relativeTo: nil) }
        rightPanelBackdrop.isHidden = true
        addSubview(rightPanelBackdrop)
        rightPanelBackdrop.onClose = { [weak self] in self?.toggleRightPanel() }
        addSubview(rightPanel)
        maximize.setAccessibilityLabel("Maximize panel")
        maximize.isHidden = true
        maximize.onPressedChange = { [weak self] _ in self?.toggleMaximized() }
        header.pill.onResize = { [weak self] in self?.needsLayout = true }
        header.pill.menuSections[.lineage] = { [weak self] in
            guard let self, self.lazyDetailsCard.loaded?.hasRelations == true else { return [] }
            // The card holds the thread's links, repositories, usage, automations and lineage here (#42919).
            var item = MenuItem("Thread details", icon: .gitFork)
            item.action = { [weak self] in DispatchQueue.main.async { self?.setDetailsOpen(true) } }
            return [.label("Details"), item]
        }
        addSubview(maximize)
        for slide in [panelSlide, terminalSlide] {
            slide.onFrame = { [weak self] _ in self?.layoutNow() }
            slide.onEnd = { [weak self] in self?.slideEnded() }
        }
        addSubview(toasts)
        addSubview(fileDropOverlay); fileDropOverlay.isHidden = true; fileDropOverlay.layer?.zPosition = 40
        // Each banner goes where it always sat back to front: queue, goal, recovery, plan, tasks;
        // server update, notice, environment banner.
        lazyBranchBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyBackgroundWorkBanner.loaded, self?.lazyGoalBanner.loaded, self?.lazyRecoveryBanner.loaded, self?.lazyPlanFollowUpBanner.loaded, self?.tasksView]) }
        lazyChildInputBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyBackgroundWorkBanner.loaded, self?.lazyGoalBanner.loaded, self?.lazyRecoveryBanner.loaded, self?.lazyPlanFollowUpBanner.loaded, self?.tasksView]) }
        lazyGoalBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyRecoveryBanner.loaded, self?.lazyPlanFollowUpBanner.loaded, self?.tasksView]) }
        lazyBackgroundWorkBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyGoalBanner.loaded, self?.lazyRecoveryBanner.loaded, self?.lazyPlanFollowUpBanner.loaded, self?.tasksView]) }
        lazyRecoveryBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyPlanFollowUpBanner.loaded, self?.tasksView]) }
        lazyPlanFollowUpBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.tasksView]) }
        lazyServerUpdateBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.lazyNoticeBanner.loaded, self?.environmentBanner]) }
        lazyNoticeBanner.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.environmentBanner]) }
        // The panels go where they always sat back to front: question panel, context strip, command menu, stash
        // menu, composer; banners, terminal drawer, right panel; maximize, details card, toasts.
        lazyQuestionPanel.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.contextStrip]) }
        lazyStashMenu.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.composer]) }
        lazyTerminalDrawer.onLoad = { [weak self] in self?.insertAccessory($0, under: [self?.rightPanelBackdrop]) }
        lazyDetailsCard.onLoad = { [weak self] card in
            self?.insertAccessory(card, under: [self?.toasts])
            card.layer?.zPosition = 2
            card.onRelationsChange = { [weak self] in self?.needsLayout = true }
        }
        lazyFindBar.onLoad = { [weak self] bar in
            guard let self else { return }
            bar.isHidden = true
            addSubview(bar, positioned: .below, relativeTo: fileDropOverlay)
        }
        registerForDraggedTypes([.fileURL])
        threadFileDrop.onFiles = { [weak self] urls in self?.composer.onFiles?(urls.map { ComposerIncomingFile(url: $0) }) }
        threadFileDrop.onHighlight = { [weak self] highlighted in self?.fileDropOverlay.isHidden = !highlighted }
        timeline.opensAtLastUserMessage = ClientSettingsStore.shared.current.bool("openThreadsAtLastUserMessage")
        ClientSettingsStore.shared.observe { [weak self] keys in
            if keys.contains("chatWidth") || keys.contains("persistComposerContextStrip") || keys.contains("redesignReadingWidth") { self?.needsLayout = true }
            if keys.contains("openThreadsAtLastUserMessage") {
                self?.timeline.opensAtLastUserMessage = ClientSettingsStore.shared.current.bool("openThreadsAtLastUserMessage")
            }
        }
        header.toggles[0].onPressedChange = { [weak self] _ in
            guard let self else { return }
            header.toggles[0].isPressed = detailsOpen // the controller decides
            if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { showDitherActions() } else { onDetailsToggle?() }
        }
        header.toggles[2].onPressedChange = { [weak self] _ in
            guard let self else { return }
            header.toggles[2].isPressed = rightPanelOpen // a toggle flips itself; the state decides
            toggleRightPanel()
        }
        header.toggles[1].onPressedChange = { [weak self] _ in
            guard let self else { return }
            header.toggles[1].isPressed = terminalOpen // the controller decides
            onTerminalToggle?()
        }
        rightPanel.onMove = { [weak self] id, index in self?.moveSurface(id, to: index) }
        rightPanel.onRenameDevice = { [weak self] id, title in self?.mutatePanel { $0.renameDevice(id, title: title); return [] } }
        rightPanel.onActivate = { [weak self] id in self?.mutatePanel { $0.activate(id); return [] } }
        rightPanel.onClose = { [weak self] id in self?.closeSurface(id) }
        rightPanel.onCloseOthers = { [weak self] id in self?.mutatePanel { $0.closeOthers(id) } }
        rightPanel.onCloseSelected = { [weak self] ids in self?.mutatePanel { $0.close(Set(ids)) } }
        rightPanel.onMoveSelected = { [weak self] ids, target in self?.mutatePanel { $0.move(ids, to: target); return [] } }
        rightPanel.onCloseToRight = { [weak self] id in self?.mutatePanel { $0.closeToRight(id) } }
        rightPanel.onCloseAll = { [weak self] in self?.mutatePanel { $0.closeAll() } }
        rightPanel.onAdd = { [weak self] kind in
            if kind == .pullRequest { self?.onAddPullRequest?(); return }
            if kind == .browser, let add = self?.onAddBrowser { add(); return }
            if kind == .terminal { self?.onAddTerminal?(); return }
            if kind == .sideChat { self?.onAddSideChat?(); return }
            self?.mutatePanel { $0.open(kind); return [] }
        }
        rightPanel.onKeepFile = { [weak self] id in self?.mutatePanel { $0.keepFile(id); return [] } }
        // The full path under the workspace (`copyRightPanelFilePath`, T3 #52550).
        rightPanel.onCopyPath = { [weak self] path in
            let root = self?.model.workspaceRoot
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(FileLinks.isAbsolutePath(path) ? path : root.map { $0 + "/" + path } ?? path, forType: .string)
        }
        model.onOpenToolDiff = { [weak self] target in
            guard let self else { return }
            explicitDiffOpen = true
            diffPanel.openToolCall(target)
            mutatePanel { $0.open(.diff); return [] }
            explicitDiffOpen = false
        }
    }

    /// Adds a lazily built accessory, hidden, under the first of `above` that is already a subview.
    private func insertAccessory(_ view: NSView, under above: [NSView?]) {
        view.isHidden = true
        addSubview(view, positioned: .below, relativeTo: above.lazy.compactMap { $0 }.first { $0.superview === self })
    }

    // MARK: Thread details

    /// Shows or hides the details card in its current presentation (`toggleThreadPanel`, rightPanelStore.ts:980-991).
    public func setDetailsOpen(_ open: Bool) {
        if detailsInline { detailsInlineOpen = open } else { detailsPopoverOpen = open }
        detailsVisibilityChanged()
    }

    /// The inline card's stored visibility, restored at launch.
    public func setDetailsInlineOpen(_ open: Bool) {
        detailsInlineOpen = open
        detailsVisibilityChanged()
    }

    private func detailsVisibilityChanged() {
        let open = detailsOpen
        header.toggles[0].isPressed = open
        // Redesign: the dropdown drops from the Lineage toggle as the right panel slides in, and leaves as a still image.
        let wasShown = lazyDetailsCard.loaded.map { !$0.isHidden } ?? false
        let moves = open != wasShown && window != nil && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if moves, !open, let card = lazyDetailsCard.loaded { leaveAsStill(card, edge: -1, vertical: true) }
        if open { detailsCard.isHidden = false } else { lazyDetailsCard.loaded?.isHidden = true }
        if moves, open, let layer = detailsCard.layer { RedesignMotion.panel(layer, entering: true, edge: -1, vertical: true) }
        syncDetailsPopoverMonitor()
        needsLayout = true
        onDetailsVisibilityChange?()
        onDetailsServersVisibilityChange?()
    }

    /// Watches for the outside press or Escape that closes the popover, only while it shows.
    private func syncDetailsPopoverMonitor() {
        let watch = detailsPopoverOpen && !detailsInline
        if watch, detailsPopoverMonitor == nil {
            detailsPopoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                nonisolated(unsafe) let event = event
                MainActor.assumeIsolated { self?.dismissDetailsPopover(on: event) }
                return event
            }
        } else if !watch, let monitor = detailsPopoverMonitor {
            NSEvent.removeMonitor(monitor)
            detailsPopoverMonitor = nil
        }
    }

    private func dismissDetailsPopover(on event: NSEvent) {
        guard detailsPopoverOpen, !detailsInline, let window, event.window === window else { return }
        // A menu or popover the card opened takes the press or the key first, as Base UI nests them.
        if let host = window.contentView?.subviews.lazy.compactMap({ $0 as? PopupHost }).first, !host.popups.isEmpty { return }
        if event.type == .keyDown {
            guard event.keyCode == 53 else { return } // Escape
        } else {
            if let card = lazyDetailsCard.loaded, !card.isHidden, card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { return }
            let toggle = header.toggles[0]
            if toggle.window === window, toggle.bounds.contains(toggle.convert(event.locationInWindow, from: nil)) { return }
        }
        setDetailsOpen(false)
    }

    /// The card's presentation follows the chat column's width (ThreadDetailsCard.tsx:37-46); layout calls this.
    private func updateDetailsPresentation(inline: Bool) {
        guard inline != detailsInline else { return }
        detailsInline = inline
        if inline { detailsPopoverOpen = false }
        header.toggles[0].isPressed = detailsOpen
        if !detailsOpen { lazyDetailsCard.loaded?.isHidden = true }
        syncDetailsPopoverMonitor()
        onDetailsVisibilityChange?()
        onDetailsServersVisibilityChange?()
    }

    /// Redesign's actions menu from the ellipsis in the tab band: Open in editor, scripts, git and Lineage. Lineage opens the
    /// card with the thread's pull requests, automations and lineage under the same button.
    public func showDitherActions() {
        let toggle = header.toggles[0]
        if detailsOpen { setDetailsOpen(false) }
        let items = header.pill.menuItems()
        guard !items.isEmpty, toggle.window != nil else { return }
        let menu = MenuPopupView.show(items, from: toggle, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none),
                                      minimumWidth: 240)
        toggle.isPressed = menu != nil
        let previous = menu?.hostPopup?.onClose
        menu?.hostPopup?.onClose = { [weak self, weak toggle] in previous?(); toggle?.isPressed = self?.detailsOpen ?? false }
    }

    /// Redesign: builds the card for its links and closes it when they go.
    private func syncDitherRelations() {
        let card = detailsCard
        card.relationsOnly = true
        if !card.hasRelations, detailsPopoverOpen { DispatchQueue.main.async { [weak self] in self?.closeDetailsPopover() } }
    }

    /// T3 closes the popover when the card turns inline (ThreadDetailsCard.tsx:81-85), and on another thread it
    /// starts closed.
    public func closeDetailsPopover() {
        guard detailsPopoverOpen else { return }
        detailsPopoverOpen = false
        detailsVisibilityChanged()
    }

    // MARK: Right panel

    /// The open thread's panel (rightPanelStore.ts `ThreadRightPanelState`).
    public private(set) var panelState = RightPanelState()
    public var rightPanelOpen: Bool { panelState.isOpen }
    /// The user changed the panel: the new state and the tabs that closed (the active one last),
    /// for the store and the reopen stack.
    public var onPanelChange: (@MainActor (RightPanelState, [RightPanelSurface]) -> Void)?
    /// The user is about to hide the open panel, which shows this tab.
    public var onRightPanelHide: (@MainActor (RightPanelSurface) -> Void)?
    /// The files surfaces, for the app to fill.
    public var filesPanel: FilesPanelView { rightPanel.files }
    public var fileSurface: FileSurfaceView { rightPanel.file }
    public var lazyFilesPanel: LazyView<FilesPanelView> { rightPanel.lazyFiles }
    public var lazyFileSurface: LazyView<FileSurfaceView> { rightPanel.lazyFile }
    /// The launcher's letters (`B`, `F`, `D`...) while it shows.
    public func launcherKey(_ characters: String) -> Bool { rightPanel.lazyLauncher.loaded?.handleKey(characters) ?? false }
    public var filesAvailable: Bool {
        get { rightPanel.filesAvailable }
        set { rightPanel.filesAvailable = newValue }
    }
    /// Opens the + menu (`rightPanel.new`).
    public func showAddSurfaceMenu(fromShortcut: Bool = false) { rightPanel.showAddMenu(fromShortcut: fromShortcut) }
    /// The pull request surfaces, for the app to fill.
    public var pullRequestView: PullRequestDetailView { rightPanel.pullRequest }
    public var linkedPullRequestsView: ThreadPullRequestsListView { rightPanel.linkedPullRequests }
    /// An `issue` tab's surface, built when it first shows.
    public var lazyIssueView: LazyView<IssueDetailView> { rightPanel.lazyIssue }
    public var issueStatus: [String: IssueState] {
        get { rightPanel.issueStatus }
        set { rightPanel.issueStatus = newValue }
    }
    public var lazyPullRequestView: LazyView<PullRequestDetailView> { rightPanel.lazyPullRequest }
    public var lazyLinkedPullRequestsView: LazyView<ThreadPullRequestsListView> { rightPanel.lazyLinkedPullRequests }
    /// Whether the + menu and launcher offer "Pull request" and "Linked pull requests"
    /// (`pullRequestSurfaceAvailable`, `pullRequestsSurfaceAvailable`, ChatView.tsx:5453, 7124).
    public var pullRequestAvailable: Bool {
        get { rightPanel.pullRequestAvailable }
        set { rightPanel.pullRequestAvailable = newValue }
    }
    public var pullRequestsAvailable: Bool {
        get { rightPanel.pullRequestsAvailable }
        set { rightPanel.pullRequestsAvailable = newValue }
    }
    /// The state each pull request tab's glyph wears.
    public var pullRequestStatus: [String: PullRequestStateTone] {
        get { rightPanel.pullRequestStatus }
        set { rightPanel.pullRequestStatus = newValue }
    }
    /// "Pull request" from the + menu or launcher: the app opens the thread's current one.
    public var onAddPullRequest: (@MainActor () -> Void)?

    // MARK: Terminal tabs

    /// A terminal tab's view, for the terminal controller to fill.
    public var terminalPanel: TerminalDrawerView { rightPanel.terminal }
    /// Whether the + menu and launcher offer "Terminal" (`terminalAvailable`).
    public var terminalAvailable: Bool {
        get { rightPanel.terminalAvailable }
        set { rightPanel.terminalAvailable = newValue }
    }
    /// Terminal tab titles by surface id.
    public var terminalTitles: [String: String] {
        get { rightPanel.terminalTitles }
        set { rightPanel.terminalTitles = newValue }
    }
    /// "Terminal" from the + menu or launcher (`addTerminalSurface`).
    public var onAddTerminal: (@MainActor () -> Void)?
    /// The + menu's Side chat (`onAddSideChat`, RightPanelTabs.tsx:410-422): starts one with no message.
    public var onAddSideChat: (@MainActor () -> Void)?
    /// Side chat tabs closed by the user, local thread ids (useRightPanelSurfaceClose.ts:74-88).
    public var onSideChatsClosed: (@MainActor ([ThreadId]) -> Void)?
    /// The side chat tab surface and its tabs' titles, dots and + menu row (Features/SideChats).
    public var sideChatHost: SideChatHostView { rightPanel.sideChatHost }
    public var onSideChatShown: ((ThreadId?) -> Void)? {
        get { rightPanel.onSideChatShown }
        set { rightPanel.onSideChatShown = newValue }
    }
    public var onLinkedThreadShown: ((LinkedThreadSurfaceTarget?) -> Void)? {
        get { rightPanel.onLinkedThreadShown }
        set { rightPanel.onLinkedThreadShown = newValue }
    }
    public func setSideChatTabs(titles: [String: String], states: [String: SideChats.TabState], subagents: Set<String> = [],
                                offered: Bool, disabledReason: String?, subagentsSurface: Bool? = nil) {
        rightPanel.subagentTabs = subagents
        rightPanel.subagentsSurface = subagentsSurface
        rightPanel.sideChatOffered = offered
        rightPanel.sideChatDisabledReason = disabledReason
        rightPanel.sideChatTitles = titles
        rightPanel.sideChatStates = states
    }
    /// A terminal tab asks before it closes (`confirmTerminalClose`); `close` finishes it.
    public var confirmCloseTerminalTab: (@MainActor (TerminalPanelSurface, _ close: @escaping @MainActor () -> Void) -> Void)?

    /// Closes one tab, asking first for a terminal tab (`closeRightPanelSurface`).
    private func closeSurface(_ id: String) {
        if let terminal = panelState.surfaces.first(where: { $0.id == id })?.terminal, let confirm = confirmCloseTerminalTab {
            confirm(terminal) { [weak self] in self?.mutatePanel { $0.close(id) } }
            return
        }
        mutatePanel { $0.close(id) }
    }

    // MARK: Browser

    /// The browser surface, for the app to fill.
    private let panelResize = RightPanelResizeView()
    /// Redesign's drawer height handle, in the gap above the drawer card.
    let terminalResize = RightPanelResizeView()
    /// A drag on `terminalResize`: the drawer's height when it started, the pointer's travel up, and whether the height
    /// sits at a limit (for the haptic once on reaching it).
    private var terminalDragStart: CGFloat?
    private var terminalDragTravel: CGFloat = 0
    private var terminalDragAtLimit = false
    private var preferredPanelWidth: CGFloat = {
        let value = UserDefaults.standard.double(forKey: "t3code:preview-panel-width")
        return value > 0 ? value : RightPanelView.defaultWidth
    }()
    public var devicePanel: DevicePanelView { rightPanel.device }
    public var browserPanel: BrowserPanelView { rightPanel.browser }
    /// A browser tab's Duplicate, with its server tab id.
    public var onDuplicateBrowser: ((String) -> Void)? {
        get { rightPanel.onDuplicateBrowser }
        set { rightPanel.onDuplicateBrowser = newValue }
    }
    /// Whether the + menu and launcher offer "Browser" (`browserAvailable`).
    public var browserAvailable: Bool {
        get { rightPanel.browserAvailable }
        set { rightPanel.browserAvailable = newValue }
    }
    /// Browser tab titles and favicons by surface id.
    public var browserTitles: [String: String] {
        get { rightPanel.browserTitles }
        set { rightPanel.browserTitles = newValue }
    }
    public var browserFavicons: [String: NSImage] {
        get { rightPanel.browserFavicons }
        set { rightPanel.browserFavicons = newValue }
    }
    /// "Browser" from the + menu or launcher: the app opens a server tab (`createBrowserSurface`).
    public var onAddBrowser: (@MainActor () -> Void)?
    /// The browser profiles by id and name; with more than one the launcher's Browser row offers a chooser.
    public var browserProfiles: [(id: String, name: String)] {
        get { rightPanel.browserProfiles }
        set { rightPanel.browserProfiles = newValue }
    }
    /// A profile from that chooser (`onAddBrowserInProfile`).
    public var onAddBrowserInProfile: (@MainActor (String) -> Void)? {
        didSet { rightPanel.onAddBrowserInProfile = onAddBrowserInProfile.map { f in { f($0) } } }
    }
    /// The floating browser over the chat column; the app shows it and feeds its viewer.
    public let deviceMiniPlayer = BrowserMiniPlayerView()
    public var deviceMiniPlayerOrigin: CGPoint? { didSet { needsLayout = true } }
    public var deviceMiniPlayerSize = CGSize(width: 148, height: 320) { didSet { needsLayout = true } }
    public var deviceMiniPlayerShown = false {
        didSet {
            if deviceMiniPlayerShown, deviceMiniPlayer.superview !== self { addSubview(deviceMiniPlayer) }
            if !deviceMiniPlayerShown { deviceMiniPlayer.removeFromSuperview() }
            needsLayout = true
        }
    }
    public let miniPlayer = BrowserMiniPlayerView()
    /// The page size the player mirrors, and where the user dragged it.
    public var miniPlayerSource: CGSize? { didSet { if miniPlayerSource != oldValue { needsLayout = true } } }
    public var miniPlayerSize: CGSize? { didSet { needsLayout = true } }
    public var miniPlayerOrigin: CGPoint? { didSet { needsLayout = true } }
    public var miniPlayerShown = false {
        didSet {
            if miniPlayerShown, miniPlayer.superview !== self { addSubview(miniPlayer) }
            if !miniPlayerShown { miniPlayer.removeFromSuperview() }
            needsLayout = true
        }
    }

    /// Shows `state` without telling `onPanelChange` (restoring a thread's state). `animated`: a user
    /// action, so an inline panel that opens or closes slides; restored state shows at once
    /// (`usePanelNavigationSuppression`, panelAnimations.ts:11-32).
    public func setPanelState(_ state: RightPanelState, animated: Bool = false) {
        let wasOpen = rightPanel.isHidden == false
        let diffWasShown = wasOpen && panelState.active?.kind == .diff
        let open = state.isOpen
        let slides = animated && open != wasOpen && !sheetLayout
        // A closing panel gives back its surfaces at once (`RightPanelView.apply`); a still image of it slides away.
        if slides, !open { panelGhost = ghost(of: rightPanel, replacing: panelGhost) }
        if open { dropGhost(&panelGhost) }
        // Redesign with Panel animations off (T3's default, 0 ms): the panel takes its room at once and its surface
        // slides in from the edge (`RedesignMotion.panel`); a closing one leaves as a still image.
        let redesignMotion = animated && open != wasOpen && !(slides && SettingsPanelMotion.duration > 0) && window != nil
            && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if redesignMotion, !open { leaveAsStill(rightPanel) }
        // 5088aff613 (PreviewPanelShell.tsx:110-138): an inline panel that closes with the keyboard inside
        // hands it to the panel toggle; AppKit would leave it on the window.
        let focusLeaves = wasOpen && !open && !rightPanel.isSheet
            && (window?.firstResponder as? NSView)?.isDescendant(of: rightPanel) == true
        panelState = state
        lazySubagentPill.loaded?.expanded = subagentsPanelShown
        updateMaximizeControl()
        rightPanel.isHidden = !open
        if (!open || state.active?.kind != .diff), lazyDiffPanel.loaded?.toolCallTarget != nil {
            lazyDiffPanel.loaded?.closeToolCall()
            lazyDiffPanel.release()
        }
        rightPanel.apply(state)
        header.toggles[2].isPressed = open
        placePanelToggles()
        if focusLeaves {
            // A click on the toggle hands focus to the chat input instead (PanelLayoutControls.tsx, df1448ed36, ed2e9d9a8f).
            let byPointer = [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type)
            if byPointer { composer.focus() } else { window?.makeFirstResponder(header.toggles[2]) }
        }
        // The panel asks for a diff only while it shows. Generic openings show the scope picked last
        // (`selectDefaultScope`, 6316 useRightPanelActions.ts:173-178); a timeline click opens its own turn instead.
        if open, state.active?.kind == .diff {
            if !diffWasShown, !explicitDiffOpen { diffPanel.selectGitScope(DiffPanelView.defaultScope) }
            diffPanel.setSummaries(summaries)
        }
        needsLayout = true
        header.needsLayout = true
        let pillBefore = redesignMotion ? header.pill.frame : nil
        if open != wasOpen || panelSlide.isRunning {
            panelSlide.run(to: open ? 1 : 0, duration: slides ? SettingsPanelMotion.duration : 0, in: self)
            layoutNow()
        }
        if let pillBefore { glidePill(from: pillBefore, entering: open) }
        if redesignMotion, open {
            if let layer = rightPanel.layer { RedesignMotion.panel(layer, entering: true) }
            if !rightPanelBackdrop.isHidden, let layer = rightPanelBackdrop.layer { RedesignMotion.fade(layer) }
        }
    }

    /// The view under `point` (window coordinates) in Redesign's card row, which sits in the window's tab band above
    /// this view's bounds, where AppKit's hit testing does not reach.
    private func cardRowHit(_ point: NSPoint) -> NSView? {
        guard rightPanelOpen, !rightPanel.isHidden, window != nil, let row = rightPanel.cardRow else { return nil }
        let p = convert(point, from: nil)
        guard NSRect(x: rightPanel.frame.minX, y: rightPanel.frame.minY, width: rightPanel.frame.width, height: row.height).contains(p) else { return nil }
        if !maximize.isHidden, maximize.superview === self, let hit = maximize.hitTest(p) { return hit }
        return rightPanel.hitTest(p)
    }

    /// Redesign: the header pill moves between its place in the band and the card's corner with the panel's own timing,
    /// so it never jumps as the card comes or goes.
    private func glidePill(from before: NSRect, entering: Bool) {
        guard let strip = header.pill.superview as? DitherTabStripView, !header.pill.isHidden, !Motion.reduced,
              let layer = header.pill.layer else { return }
        strip.layoutSubtreeIfNeeded()
        let dx = before.minX - header.pill.frame.minX, dy = before.minY - header.pill.frame.minY
        guard dx != 0 || dy != 0 else { return }
        let a = CABasicAnimation(keyPath: "transform.translation")
        // The strip is flipped, so its layers' y runs down like the views' (as `slide`).
        a.fromValue = NSValue(size: CGSize(width: dx, height: dy))
        a.toValue = NSValue(size: .zero)
        a.isAdditive = true
        a.duration = entering ? RedesignTokens.Motion.large : RedesignTokens.Motion.fast
        a.timingFunction = entering ? RedesignTokens.Motion.curve : RedesignTokens.Motion.exitCurve
        layer.add(a, forKey: "redesign.pillGlide")
    }

    /// Redesign: a still image of `view` leaves over it the way `RedesignMotion.panel` closes, then goes.
    private func leaveAsStill(_ view: NSView, edge: CGFloat = 1, vertical: Bool = false) {
        guard !view.isHidden, view.bounds.width > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let still = CALayer()
        still.contents = bitmap.cgImage
        still.contentsScale = window?.backingScaleFactor ?? 2
        still.frame = view.frame
        still.zPosition = 21
        Self.copyCorners(of: view, to: still)
        layer?.addSublayer(still)
        RedesignMotion.panel(still, entering: false, edge: edge, vertical: vertical) { still.removeFromSuperlayer() }
    }

    /// The terminal and panel toggles sit on the panel's tab bar while the panel shows, closing slide
    /// included, and in the header otherwise, at the same place: T3 pins them to the window's top right
    /// (`panelLayoutControls`, `fixed`, ChatView.tsx:11203-11211).
    /// Redesign keeps them in its pill in the tab band, over both the chat and the panel.
    private func placePanelToggles() {
        let dither = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let inPanel = !dither && (rightPanelOpen || panelGhost != nil)
        let host: NSView = inPanel ? self : dither ? header.pill : header
        guard header.toggles[2].superview !== host else { return }
        // A thread switch hides the header's subviews until its projection arrives; the toggles leaving
        // the header must not stay hidden.
        for toggle in header.toggles.dropFirst() {
            host.addSubview(toggle)
            toggle.isHidden = !inPanel && !dither && model.projection == nil
        }
        header.needsLayout = true
        header.pill.resized()
    }

    /// How far open the inline right panel and the terminal drawer show, 0 to 1. T3 transitions the panel's
    /// `width` (PreviewPanelShell.tsx:118-127) and the drawer's `grid-template-rows` (ChatView.tsx:1321-1326)
    /// with `ease-out` over `panelAnimationDurationMs`; the chat column is `flex-1` beside and above them
    /// (ChatView.tsx:11273-11277), so it reflows every frame. The panel's content keeps its width and rides
    /// the moving left edge (a `calc(width - 1px)` box in an `overflow-clip` host, PreviewPanelShell.tsx:135-139);
    /// the drawer's keeps its height under its moving top edge (`min-h-0 overflow-clip`, ChatView.tsx:1328).
    let panelSlide = PanelSlide(value: 0)
    let terminalSlide = PanelSlide(value: 0)
    /// A still image of the closing panel or drawer, which gives back its content at once.
    private var panelGhost: CALayer?
    private var terminalGhost: CALayer?

    /// A still image of Redesign's card keeps its rounded corners and rim, which `cacheDisplay` does not draw.
    private static func copyCorners(of view: NSView, to ghost: CALayer) {
        guard let layer = view.layer, layer.cornerRadius > 0 else { return }
        ghost.cornerRadius = layer.cornerRadius
        ghost.cornerCurve = layer.cornerCurve
        ghost.masksToBounds = true
        ghost.borderWidth = layer.borderWidth
        ghost.borderColor = layer.borderColor
    }

    private func ghost(of view: NSView, replacing old: CALayer?) -> CALayer? {
        if let old { return old } // closing again mid-close keeps the image it has
        guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let ghost = CALayer()
        ghost.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
        ghost.contents = bitmap.cgImage
        ghost.contentsScale = window?.backingScaleFactor ?? 2
        ghost.frame = view.frame
        Self.copyCorners(of: view, to: ghost)
        // Under every subview: the toggles stay on top, and nothing else covers the room the panel leaves.
        ghost.zPosition = -1
        layer?.addSublayer(ghost)
        return ghost
    }

    private func dropGhost(_ ghost: inout CALayer?) {
        ghost?.removeFromSuperlayer()
        ghost = nil
    }

    private func layoutNow() {
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func slideEnded() {
        if !panelSlide.isRunning { dropGhost(&panelGhost) }
        if !terminalSlide.isRunning { dropGhost(&terminalGhost) }
        placePanelToggles()
        layoutNow()
        HoverSync.setNeedsSync(window)
    }

    /// A panel leaving its window mid-slide lands where it was going; the display links stop with it.
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        for slide in [panelSlide, terminalSlide] where slide.isRunning { slide.jump(to: slide.target) }
    }

    /// A user action on the panel: applies it and reports the new state.
    public func mutatePanel(_ change: (inout RightPanelState) -> [RightPanelSurface]) {
        var next = panelState
        let closed = change(&next)
        guard next != panelState || !closed.isEmpty else { return }
        panelActionRevision += 1
        let duration = SettingsPanelMotion.duration
        let animateSheet = sheetLayout && !rightPanelMaximized && next.isOpen != panelState.isOpen && duration > 0
        if animateSheet, !next.isOpen { animateClosingSheet(duration: duration) }
        setPanelState(next, animated: !animateSheet)
        if animateSheet, next.isOpen {
            layoutSubtreeIfNeeded()
            animateSheetLayer(rightPanel.layer, opening: true, duration: duration)
            animateSheetLayer(rightPanelBackdrop.layer, opening: true, duration: duration, translate: false)
        }
        onPanelChange?(next, closed)
        let sideChats = closed.compactMap(\.sideChatThreadId)
        if !sideChats.isEmpty { onSideChatsClosed?(sideChats) }
    }

    /// RightPanelSheet.tsx and sheet.tsx: a 32px translation plus opacity. Restored routes do not animate.
    private func animateSheetLayer(_ target: CALayer?, opening: Bool, duration: Double, translate: Bool = true) {
        guard let target else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = opening ? 0 : 1; opacity.toValue = opening ? 1 : 0
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = opening ? 32 : 0; move.toValue = opening ? 0 : 32
        let group = CAAnimationGroup(); group.animations = translate ? [opacity, move] : [opacity]
        group.duration = duration; group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.fillMode = .forwards; group.isRemovedOnCompletion = opening
        target.add(group, forKey: "right-panel-sheet")
    }
    private func animateClosingSheet(duration: Double) {
        // Keep only a still frame during exit so hidden device and browser transports stop immediately.
        guard rightPanel.bounds.width > 0, let bitmap = rightPanel.bitmapImageRepForCachingDisplay(in: rightPanel.bounds) else { return }
        rightPanel.cacheDisplay(in: rightPanel.bounds, to: bitmap)
        let ghost = CALayer(); ghost.contents = bitmap.cgImage; ghost.frame = rightPanel.frame; ghost.zPosition = 21
        Self.copyCorners(of: rightPanel, to: ghost)
        let backdrop = CALayer(); backdrop.frame = bounds; backdrop.zPosition = 20
        backdrop.backgroundColor = Themed.color(\.background, 0.6).cgColor(in: self)
        layer?.addSublayer(backdrop); layer?.addSublayer(ghost)
        animateSheetLayer(ghost, opening: false, duration: duration)
        animateSheetLayer(backdrop, opening: false, duration: duration, translate: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { ghost.removeFromSuperlayer(); backdrop.removeFromSuperlayer() }
    }

    /// Opens or closes the panel without telling `onPanelChange`.
    public func setRightPanelOpen(_ open: Bool) {
        var next = panelState
        next.isOpen = open
        setPanelState(next)
    }

    /// Redesign's handle in the gap above the drawer card. The height counts from the card's own height when the drag
    /// started, so the card stays under the pointer, and taps once on reaching the minimum or the maximum, like the
    /// panel dividers.
    private func dragTerminal(by delta: CGFloat, ended: Bool) {
        guard let drawer = lazyTerminalDrawer.loaded, !drawer.isHidden else { return }
        let start = terminalDragStart ?? drawer.frame.height
        terminalDragStart = ended ? nil : start
        terminalDragTravel += delta
        let travel = terminalDragTravel
        if ended { terminalDragTravel = 0 }
        let proposed = (start + travel).rounded()
        let atLimit = TerminalDrawerState.clampHeight(proposed, maxHeight: terminalMaxHeight) != proposed
        if atLimit, !terminalDragAtLimit, !ended { Haptics.tap(.alignment) }
        terminalDragAtLimit = ended ? false : atLimit
        drawer.onDrag?(start, travel, ended)
    }

    /// Shows or hides the terminal drawer at `height`. Opening or closing slides, except on a thread switch,
    /// which shows the new thread's drawer at once (`usePanelNavigationSuppression`).
    public func setTerminal(open: Bool, height: CGFloat) {
        guard open != terminalOpen || height != terminalHeight else { return }
        let wasOpen = terminalOpen
        let slides = open != wasOpen && !switchingThread
        // Redesign with Panel animations off (T3's default): the card takes its room at once and slides up a short way as
        // one fading layer (`RedesignMotion.panel`), and a closing one leaves as a still image, as the right panel does.
        let redesignMotion = slides && SettingsPanelMotion.duration == 0 && window != nil && drawerIsCard
        if redesignMotion, !open, let drawer = lazyTerminalDrawer.loaded { leaveAsStill(drawer, vertical: true) }
        // The controller empties a closed drawer right after this; a still image of it slides down.
        if slides, !redesignMotion, !open, let drawer = lazyTerminalDrawer.loaded { terminalGhost = ghost(of: drawer, replacing: terminalGhost) }
        if open { dropGhost(&terminalGhost) }
        terminalOpen = open
        terminalHeight = height
        if open { terminalDrawer.isHidden = false } else { lazyTerminalDrawer.loaded?.isHidden = true }
        header.toggles[1].isPressed = open
        needsLayout = true
        if open != wasOpen || terminalSlide.isRunning {
            terminalSlide.run(to: open ? 1 : 0, duration: slides ? SettingsPanelMotion.duration : 0, in: self)
            layoutNow()
        }
        if redesignMotion, open, let layer = lazyTerminalDrawer.loaded?.layer { RedesignMotion.panel(layer, entering: true, vertical: true) }
    }

    /// Cmd+D (`diff.toggle`, `toggle(ref, "diff")`): the panel on the diff, or closed.
    /// False when there is no diff to show: outside a Git repository with no tracked repositories, unless Diff is
    /// open or keeps a tool call's diff (`onToggleDiff`, useRightPanelActions.ts:127-140 at 6347, #52359, #52915).
    @discardableResult
    public func toggleDiff() -> Bool {
        guard let projection = model.projection else { return false }
        let diffOpen = panelState.isOpen && panelState.active?.kind == .diff
        let retainsToolCallDiff = panelState.surfaces.contains { $0.kind == .diff } && lazyDiffPanel.loaded?.toolCallTarget != nil
        // `diffAvailable` (ChatView.tsx at 6347): a plain folder holding tracked repositories has turn diffs too.
        let diffAvailable = proactiveRepositoryIsGit != false || projectTracksFolders || !ThreadRepositories.scopes(projection).isEmpty
        guard diffAvailable || diffOpen || retainsToolCallDiff else { return false }
        mutatePanel { $0.toggle(.diff); return [] }
        return true
    }
    /// The open thread's project tracks folders, set by the Git controller.
    public var projectTracksFolders = false

    /// `rightPanel.toggle` (`toggleRightPanel`, ChatView.tsx:6047-6054): hides an open panel, else
    /// shows what it had, or the launcher.
    public func toggleRightPanel() {
        guard model.projection != nil else { return }
        if panelState.isOpen { hideRightPanel() } else { mutatePanel { $0.toggleVisibility(); return [] } }
    }

    /// `closePreviewPanel` (useRightPanelActions.ts:218-232 at 6316): the user hides the panel, and the browser or
    /// device it showed may float over the chat instead.
    public func hideRightPanel() {
        guard panelState.isOpen else { return }
        if let active = panelState.active { onRightPanelHide?(active) }
        mutatePanel { $0.isOpen = false; return [] }
    }

    /// `rightPanel.close` (ChatView.tsx at 6316, #43946): closes the shift-click range, else the active tab.
    /// False with nothing open.
    @discardableResult
    public func closeRightPanel() -> Bool {
        guard panelState.isOpen, let id = panelState.activeSurfaceId else { return false }
        if rightPanel.closeSelectedTabs() { return true }
        closeSurface(id)
        return true
    }

    /// `toggleRightPanelMaximized` (ChatView.tsx:6059-6064): the control, and `rightPanel.toggleMaximized`.
    public func toggleMaximized() {
        // A closed panel opens straight into maximized (useRightPanelActions.ts at 6316, #33801).
        if !rightPanelOpen {
            mutatePanel { s in
                s.maximized = true
                s.toggleVisibility()
                return []
            }
            updateMaximizeControl()
            return
        }
        guard canMaximizeRightPanel else { return }
        // `setMaximized` is layout only: no user-action revision, so proactive panels still apply
        // (rightPanelStore.ts:976-984 in 2994).
        var next = panelState
        next.maximized = rightPanelMaximized ? nil : true
        panelState = next
        updateMaximizeControl()
        onPanelChange?(next, [])
        // Maximizing asks for panel focus (useRightPanelActions.ts:266-270 at 5258); a pull request hands it to its tab.
        if next.maximized == true, panelState.active?.kind == .pullRequest { lazyPullRequestView.loaded?.focusContent() }
    }

    /// A tab dragged to `index` (`moveSurface`, rightPanelStore.ts:901-912 in 2994): not a choice about what
    /// the panel shows, so it leaves the user-action revision alone too.
    func moveSurface(_ id: String, to index: Int) {
        var next = panelState
        next.move(id, to: index)
        guard next != panelState else { return }
        setPanelState(next)
        onPanelChange?(next, [])
    }

    private func updateMaximizeControl() {
        let on = panelState.maximized == true
        maximize.isPressed = on
        maximize.icon = on ? .minimize2 : .maximize2
        let label = on ? "Restore panel size" : "Maximize panel"
        maximize.setAccessibilityLabel(label)
        maximize.setTooltip(label)
        needsLayout = true
    }

    /// A press that nothing under it takes (empty timeline, header or page space) blurs the prompt, as a
    /// click on a non-focusable element does in the browser. `editableFocus` then clears, so Mod+Z reaches
    /// `thread.undo` (keybindings.ts:191) instead of the editor.
    public override func mouseDown(with event: NSEvent) {
        if let focused = window?.firstResponder as? NSView, focused.isDescendant(of: composer) { window?.makeFirstResponder(nil) }
        super.mouseDown(with: event)
    }

    /// The window's width, or the outermost view's without a window (tests).
    /// Full reference viewport when this panel is rendered alone in the component gallery.
    var referenceViewportWidth: CGFloat?
    private var viewportWidth: CGFloat {
        if let referenceViewportWidth { return referenceViewportWidth }
        if let window { return window.frame.width }
        var view: NSView = self
        while let parent = view.superview { view = parent }
        return view.bounds.width
    }

    /// The new-thread page: header "{project} / New thread", the hero and the centered composer.
    /// Pass nil to leave it.
    public func setDraft(projectTitle: String?, isScratch: Bool = false) {
        isDraft = projectTitle != nil
        header.pill.isDraft = isDraft
        hero.isHidden = !isDraft
        DitherArtView.setEmphasis(isDraft ? .hero : .thread, from: self)
        hero.projectTitle = projectTitle ?? ""
        hero.isScratch = isScratch
        if let projectTitle {
            setProjection(nil, projectTitle: projectTitle, workspaceRoot: nil)
            header.projectIcon = projectIconForTitle?(projectTitle)
            hero.projectIcon = header.projectIcon
            header.threadTitle = "New thread"
            header.setThreadVisible(true)
            header.cancelTitleRename()
        }
        updateComposerShown()
    }

    /// The header icon for a draft, which only names its project by title.
    // ponytail: by title, so two projects with one title can show the wrong icon on a draft; pass the project to setDraft when ComposerController changes next
    public var projectIconForTitle: ((String) -> ProjectIconSource?)?

    /// Another thread is opening and its first projection has not arrived (see `beginThreadSwitch`).
    public private(set) var switchingThread = false

    /// Starts showing another thread before its first projection, so no frame shows an empty panel.
    /// T3 keeps one ChatView across thread routes (ThreadRouteView.tsx:27-35): the header names the
    /// new thread from its shell at once, the composer stays, and the timeline paints the last
    /// thread's rows while the new one loads with no rows of its own (`resolveThreadSwitchTimeline`,
    /// ChatView.logic.ts:411-438, ChatView.tsx:3964-3974), only within one environment
    /// (`threadKeysShareEnvironment`). The next `setProjection` swaps everything in one pass.
    /// Without `keepRows` the timeline empties: T3's loading state (header and composer, no
    /// placeholder, ChatView.tsx:11474).
    public func beginThreadSwitch(projectTitle: String, threadTitle: String, keepRows: Bool) {
        // A draft's first send left the draft page with its message showing and no thread yet: that thread arriving
        // is the same conversation, not an opening.
        let fromSend = !isDraft && model.projection == nil && !model.optimisticMessages.isEmpty
        if isDraft { setDraft(projectTitle: nil) }
        if !keepRows { setProjection(nil, projectTitle: projectTitle, workspaceRoot: nil) }
        switchingThread = true
        timeline.isInert = true
        header.projectTitle = projectTitle
        header.threadTitle = threadTitle
        header.setThreadVisible(true)
        header.cancelTitleRename()
        updateComposerShown()
    }

    /// Shows a thread. Pass nil to clear.
    /// `onlyStreamingText`: the update only grew a streaming answer's or reasoning text. Nothing the
    /// panel lays out, the diff summaries or the proactive panels read changed, so only the
    /// timeline updates.
    public func setProjection(_ projection: ThreadProjection?, projectTitle: String, workspaceRoot: String?, onlyStreamingText: Bool = false) {
        if !onlyStreamingText, !switchingThread, !isDraft, !timeline.isInert, !opensChangedTurnOnLoad,
           projectTitle == model.projectTitle, workspaceRoot == model.workspaceRoot,
           model.acceptReadState(projection) { return }
        let glimmerModel = projection?.runs.max { $0.ordinal < $1.ordinal }?.modelSelection
            ?? (try? projection?.thread.raw["modelSelection"]?.decode(as: ModelSelection.self))
        timeline.setGlimmerModel(glimmerModel)
        if onlyStreamingText, let projection, projection.thread.id == model.projection?.thread.id, !switchingThread, !isDraft,
           !timeline.isInert, projectTitle == model.projectTitle, workspaceRoot == model.workspaceRoot {
            model.setProjection(projection)
            return
        }
        if switchingThread { pendingCitation = nil; pendingQuote = nil }
        switchingThread = false
        applyingProjection = true
        defer { applyingProjection = false; evaluateProactivePanels() }
        model.projectTitle = projectTitle
        model.workspaceRoot = workspaceRoot
        header.projectTitle = projectTitle
        header.threadTitle = projection?.thread.title ?? ""
        // With no thread the bar stays, empty, so it still drags the window.
        header.setThreadVisible(projection != nil)
        if projection?.thread.id != model.projection?.thread.id {
            proactivePanels = SettingsProactivePanels()
            proactiveLinkedPullRequestKey = nil
            proactiveRepositoryIsGit = nil
            timeline.context.forgetDocuments()
            header.cancelTitleRename()
        }
        lazyDiffPanel.set(\.workspaceRoot, workspaceRoot)
        lazyDiffPanel.set(\.threadId, projection?.thread.id)
        summaries = projection.map(TurnDiffs.summaries) ?? []
        if opensChangedTurnOnLoad, let changed = TurnDiffs.sortedForPanel(summaries).first(where: { !$0.files.isEmpty }) {
            opensChangedTurnOnLoad = false
            var next = panelState
            next.open(.diff)
            explicitDiffOpen = true
            setPanelState(next)
            explicitDiffOpen = false
            diffPanel.open(runId: changed.runId, filePath: nil)
        }
        if rightPanelOpen, panelState.active?.kind == .diff { diffPanel.setSummaries(summaries) }
        if rightPanelOpen, panelState.active?.kind == .diff {
            diffPanel.refreshToolCall(projection?.visibleTurnItems ?? [], projection: projection)
        }
        model.setProjection(projection)
        // A large thread derives its rows in the background. Until they apply, the shown rows are the last
        // thread's and take no input (audit TH-2, T3's `paintOnly`, ChatView.tsx:6654-6692).
        timeline.isInert = model.threadRowsPending
        evaluateProactivePanels()
        if projection != nil, isDraft { setDraft(projectTitle: nil) }
        updateComposerShown()
    }

    /// The composer shows with a thread, a draft, or a just-sent first message. Call after
    /// changing `model.optimisticMessages`.
    public func updateComposerShown() {
        composerShown = isDraft || switchingThread || model.projection != nil || !model.optimisticMessages.isEmpty || showsComposerWithoutThread
        // `hideEmptyPlaceholder={isDraftHeroState || threadDetailLoading}` (ChatView.tsx:11474).
        timeline.allowsEmptyPlaceholder = !isDraft && !switchingThread && model.projection != nil
        needsLayout = true
    }

    /// The composer lane (J-composer-visuals 1.1 to 1.4): 48px side padding (12 below a 640
    /// viewport), at most 736 wide, 20px above the bottom; the timeline keeps the overlay's height
    /// (`pt-2` + composer + spacer) clear. On the draft page the composer, a 32px context strip and
    /// the spacer are centered in the column below the header, with the hero 16px above.
    /// The composer group's lane beside Redesign's sheet: centred in the `clear` column left of it, `Space.s` in from
    /// each side, never wider than the thread's own lane, so its right edge stays clear of the sheet.
    nonisolated static func sheetColumn(clear: CGFloat, maximum: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let pad = RedesignTokens.Space.s
        let width = max(0, min(maximum, clear - 2 * pad))
        return (max(pad, ((clear - width) / 2).rounded(.down)), width)
    }

    /// `resolveChatCanvasLayout` for the floating preview shown, the browser's before the device's, in canvas
    /// coordinates. The inline details card narrows the chat; the find bar and a details popover only push the
    /// preview down (chatCanvasLayout.ts at 6347, #46229 #51879 #52861).
    private func previewCanvasLayout(canvas: NSRect, inlineDetails: CGRect?, details: CGRect?) -> (result: ChatCanvasLayout.Result, device: Bool)? {
        typealias L = PreviewMiniPlayerLayout
        guard miniPlayerShown || deviceMiniPlayerShown, canvas.width > 0, canvas.height > 0 else { return nil }
        let device = !miniPlayerShown
        let source = device ? deviceMiniPlayerSize : BrowserMiniPlayerView.size(source: miniPlayerSource)
        // A width the reader chose keeps its size; the default one fits the canvas.
        let width: CGFloat? = device ? (deviceMiniPlayerSize == CGSize(width: 148, height: 320) ? nil : deviceMiniPlayerSize.width) : miniPlayerSize?.width
        let origin = device ? deviceMiniPlayerOrigin : miniPlayerOrigin
        func card(_ r: CGRect) -> L.Card { L.Card(left: r.minX - canvas.minX, right: r.maxX - canvas.minX, bottom: r.maxY - canvas.minY) }
        var floating: L.Card?
        var over: [CGRect] = []
        if findOpen, let find = lazyFindBar.loaded, !find.isHidden { over.append(find.frame) }
        if inlineDetails == nil, let details { over.append(details) }
        for c in over.map(card) {
            floating = floating.map { L.Card(left: min($0.left, c.left), right: max($0.right, c.right), bottom: max($0.bottom, c.bottom)) } ?? c
        }
        let r = ChatCanvasLayout.resolve(
            container: canvas.size,
            preview: .init(width: width, position: origin.map { CGPoint(x: $0.x - canvas.minX, y: $0.y - canvas.minY) }, source: source),
            padding: viewportWidth < 640 ? 12 : 48, maxChatWidth: ThreadChatWidth.current(dither: false),
            composerHeight: composerShown && !isDraft ? composer.preferredHeight + threadStripHeight + 20 : 0,
            detailsCard: inlineDetails == nil ? nil : details.map(card), findBar: floating)
        return r.frame == nil ? nil : (r, device)
    }

    /// What the context strip adds under a started thread's composer, in flow above the 20px spacer (ChatView.tsx:4596 at 6360).
    private var threadStripHeight: CGFloat {
        !isDraft && showsContextStrip && ClientSettingsStore.shared.current.bool("persistComposerContextStrip") ? 32 : 0
    }

    /// `clear`: the room left of Redesign's sheet, `chat` without one.
    private func layoutComposer(chat: CGFloat, clear: CGFloat, height chatHeight: CGFloat) {
        let lane: CGFloat = viewportWidth < 640 ? 12 : 48
        let placement = timeline.previewLane.map { (x: $0.minX, width: $0.width) }
            ?? ThreadDetailsPlacement.lane(width: chat, maximum: ThreadChatWidth.current(dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark)), padding: lane, cardLeft: timeline.detailsCardLeft)
        let width = placement.width
        let height = composer.preferredHeight
        let x = placement.x.rounded()
        readingLane = NSRect(x: x, y: 0, width: width, height: chatHeight)
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) {
            guard clear < chat else { return layoutDitherComposer(chat: chat, chatHeight: chatHeight, x: x, width: width, height: height) }
            // Beside the sheet the composer group takes the whole clear column, `Space.s` in from each side.
            let beside = Self.sheetColumn(clear: clear, maximum: width)
            return layoutDitherComposer(chat: chat, chatHeight: chatHeight, x: beside.x, width: beside.width, height: height)
        }
        // Back from Redesign: everything docks again, the ring in the composer's footer.
        composerShade.isHidden = true
        contextStrip.floatsAsPills = false
        deviceRow.isHidden = true
        draftNotices.isHidden = true
        waitingIndicator.isHidden = true
        ringPill.isHidden = true
        lazySubagentPill.loaded?.isHidden = true
        lazyParentPill.loaded?.isHidden = true
        lazyScrollToEndPill.loaded?.isHidden = true
        timeline.hostsScrollToEnd = false
        if composer.contextWindowMeter.superview !== composer {
            composer.addSubview(composer.contextWindowMeter)
            composer.needsLayout = true
        }
        for case let view? in ditherDockViews { view.placement = .attached }
        ditherShown = []
        let y: CGFloat
        let dither = false
        let showsStrip = showsContextStrip && !(isDraft && dither && !contextStrip.showsGitControls)
        if isDraft {
            // ponytail: the strip holds only "Run on"; the checkout and branch pickers come with the branch toolbar
            // A draft without the strip (a scratch project has no checkout) centers without its 32px.
            let block = height + (showsStrip ? 32 : 0) + 20
            let top = chatTop + (chatHeight - chatTop - block) / 2
            y = top.rounded()
            // The notices float below the composer, so the hero keeps its 16pt (ChatView.tsx:3897-3903 at 4928, #26958).
            let heroHeight = hero.height(forWidth: width)
            hero.frame = NSRect(x: x, y: y - (dither ? 6 : 16) - heroHeight, width: width, height: heroHeight)
        } else {
            y = chatHeight - 20 - threadStripHeight - height
        }
        composer.frame = NSRect(x: x, y: y, width: width, height: height)
        composer.isHidden = !composerShown || chat == 0
        let strip = (isDraft || ClientSettingsStore.shared.current.bool("persistComposerContextStrip")) && showsStrip && !composer.isHidden
        contextStrip.isHidden = !strip
        composer.joinsContextStrip = strip
        let plainContext = ComposerDesign.uses3814(dark: effectiveAppearance.isDark)
        let stripInset: CGFloat = plainContext ? 0 : ComposerContextStripView.inset
        contextStrip.frame = NSRect(x: x + stripInset, y: y + height - (plainContext ? 0 : ComposerContextStripView.overlap),
                                    width: max(0, width - 2 * stripInset), height: plainContext ? 32 : ComposerContextStripView.height)
        // Attachments, 22pt in from each side, each sliding 17pt under the one below it: the
        // request panel under the composer, the queue under the panel (ComposerBanner.Column).
        // The menu (`ComposerCommandMenuLayer`): its bottom 17 under the composer's top, 22 in from
        // each side, at most as tall as the room above (`rect.top - 24 + overlap`, at least 96).
        let menuShown = menus.isOpen && !composer.isHidden
        commandMenu.isHidden = !menuShown
        if menuShown {
            let h = min(commandMenu.preferredHeight, max(96, y - 24 + ComposerBannerView.overlap))
            commandMenu.frame = NSRect(x: x + ComposerBannerView.drawerInset, y: y + ComposerBannerView.overlap - h,
                                       width: max(0, width - 2 * ComposerBannerView.drawerInset), height: h)
        }
        let stashShown = !menuShown && stashMenuOpen && !composer.isHidden
        lazyStashMenu.loaded?.isHidden = !stashShown
        if stashShown {
            stashMenu.isHidden = false
            let maxList = min(384, (window?.contentView?.bounds.height ?? bounds.height) * 0.4)
            let h = min(stashMenu.preferredHeight(maxList: maxList), max(96, y - 24 + ComposerBannerView.overlap))
            stashMenu.frame = NSRect(x: x + ComposerBannerView.drawerInset, y: y + ComposerBannerView.overlap - h,
                                     width: max(0, width - 2 * ComposerBannerView.drawerInset), height: h)
        }
        let docked = !composer.isHidden && !isDraft
        // The dock (`ComposerBanner.Dock`, `flex items-end gap-1`): the column of attachments, then
        // the stash tab at the right, both ending 17pt under the composer's top.
        let badgeShown = showsStashBadge && !composer.isHidden
        stashBadge.isHidden = !badgeShown
        let badgeWidth = badgeShown ? stashBadge.preferredWidth : 0
        let dockRight = x + width - ComposerBannerView.drawerInset
        if badgeShown {
            stashBadge.frame = NSRect(x: dockRight - badgeWidth, y: y + ComposerBannerView.overlap - stashBadge.preferredHeight,
                                      width: badgeWidth, height: stashBadge.preferredHeight)
        }
        let bannerX = x + ComposerBannerView.drawerInset
        let bannerWidth = max(0, width - 2 * ComposerBannerView.drawerInset - (badgeShown ? badgeWidth + 4 : 0))
        let overlap = ComposerBannerView.overlap
        var top = y
        // Attachments from the composer up; all but the lowest have one docked under them (#32683).
        var chain: [NSView] = []
        let shown: ComposerBannerView? = !docked ? nil : drawer == .approval ? approvalPanel : drawer == .question ? questionPanel : nil
        approvalPanel.isHidden = shown !== approvalPanel
        lazyQuestionPanel.loaded?.isHidden = shown !== lazyQuestionPanel.loaded
        if let shown {
            // `max-h-[min(24rem,40dvh)]` for the question body.
            lazyQuestionPanel.loaded?.maxBodyHeight = min(384, (window?.contentView?.bounds.height ?? bounds.height) * 0.4)
            let h = shown === approvalPanel ? approvalPanel.preferredHeight(width: bannerWidth) : questionPanel.preferredHeight(width: bannerWidth)
            shown.frame = NSRect(x: bannerX, y: top + overlap - h, width: bannerWidth, height: h)
            top = shown.frame.minY
            chain.append(shown)
        }
        tasksView.isHidden = !docked || tasksView.steps.isEmpty
        if !tasksView.isHidden {
            tasksView.frame = NSRect(x: bannerX, y: top + overlap - tasksView.height, width: bannerWidth, height: tasksView.height)
            top = tasksView.frame.minY
            chain.append(tasksView)
        }
        let planShown = docked && showsPlanFollowUp
        if planShown { planFollowUpBanner.isHidden = false } else { lazyPlanFollowUpBanner.loaded?.isHidden = true }
        if planShown {
            let h = ComposerNoticeBannerView.height
            planFollowUpBanner.frame = NSRect(x: bannerX, y: top + overlap - h, width: bannerWidth, height: h)
            top = planFollowUpBanner.frame.minY
            chain.append(planFollowUpBanner)
        }
        // The banner stack (ChatComposer.tsx:6713-6735): with banner items, the sync row is the stack's
        // activity item and stays attached; without, it is its own strip under the stack.
        var items = bannerStackItems(docked: docked, composerVisible: !composer.isHidden)
        let activityShown = docked && showsActivity && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let activityInStack = activityShown && !items.isEmpty
        if activityInStack {
            items.insert(ComposerBannerStackItem(id: "composer-activity", view: activityRow, priority: .activity,
                                                 height: { [activityRow] _ in activityRow.preferredHeight }), at: 0)
        }
        activityRow.isHidden = !activityShown
        activityRow.joinsAbove = false
        if activityShown && !activityInStack {
            let h = activityRow.preferredHeight
            activityRow.frame = NSRect(x: bannerX, y: top + overlap - h, width: bannerWidth, height: h)
            top = activityRow.frame.minY
            chain.append(activityRow)
        }
        let sorted = ComposerBannerStackItem.ordered(items)
        let ordered = ComposerDesign.uses3814(dark: effectiveAppearance.isDark) && sorted.count > 1
            ? [sorted.last!] + sorted.dropLast() : sorted
        let candidates: [ComposerBannerView?] = [environmentBanner, lazyNoticeBanner.loaded, lazyServerUpdateBanner.loaded,
                                                 lazyChildInputBanner.loaded, lazyGoalBanner.loaded, lazyBackgroundWorkBanner.loaded, lazyRecoveryBanner.loaded,
                                                 lazyBranchBanner.loaded, usageLimitsBanner,
                                                 // Left out, a thread's `/clear` or reply banner stayed where it was laid out after the route
                                                 // moved to a new thread (screen pass 2026-11-20, item 3).
                                                 lazyFreshSessionBanner.loaded, lazyReplyBanner.loaded, lazyFallbackBanner.loaded,
                                                 lazyHeldSendBanner.loaded, lazyHandoffBanner.loaded, readAloudBar]
        for case let view? in candidates where !ordered.contains(where: { $0.view === view }) { view.isHidden = true }
        // A draft's notices are cards the draft branch below places, so the stack adopts none of them (#26958).
        bannerStack.update(ordered, adopting: !isDraft)
        let front = isDraft ? nil : ordered.first
        if let front {
            let view = front.view
            // Back to front: queue, the front item, then the strips and drawers below it.
            if ComposerDesign.uses3814(dark: effectiveAppearance.isDark) {
                if view.superview !== self { addSubview(view, positioned: .below, relativeTo: composer) }
            } else if view.superview !== self || subviews.firstIndex(of: view) != subviews.firstIndex(of: queue).map({ $0 + 1 }) {
                addSubview(view, positioned: .above, relativeTo: queue)
            }
            view.placement = .attached
            view.isHidden = false
            let h = front.height(bannerWidth)
            view.frame = NSRect(x: bannerX, y: top + overlap - h, width: bannerWidth, height: h)
            top = view.frame.minY
            chain.append(view)
        }
        let modernQueue = ComposerDesign.uses3814(dark: effectiveAppearance.isDark)
        let hasQueuedMessages = docked && !queue.state.items.isEmpty
        timeline.setQueueFooter(modernQueue && hasQueuedMessages ? queue : nil)
        let queueHeight = !modernQueue && docked ? queue.preferredHeight : 0
        queue.isHidden = !hasQueuedMessages
        if !modernQueue {
            if queue.superview !== self { addSubview(queue, positioned: .below, relativeTo: composer) }
            queue.frame = NSRect(x: bannerX, y: top + overlap - queueHeight, width: bannerWidth, height: queueHeight)
            if queueHeight > 0 { top = queue.frame.minY; chain.append(queue) }
        }
        // The other notices peek above the whole column, never from between two attachments.
        if bannerStack.hasStack {
            let h = bannerStack.height(width: bannerWidth)
            bannerStack.frame = NSRect(x: bannerX, y: top - h, width: bannerWidth, height: h)
        }
        for (i, view) in chain.enumerated() { (view as? ComposerBannerView)?.dockedBelow = i > 0 }
        // Adjacent attachments share their outline (ComposerBanner.tsx `Attachment`).
        front?.view.joinsAbove = queueHeight > 0 || (ComposerDesign.uses3814(dark: effectiveAppearance.isDark) && bannerStack.hasStack)
        let attachedAbove = queueHeight > 0 || front != nil
        if activityShown && !activityInStack { activityRow.joinsAbove = attachedAbove }
        let stripAbove = attachedAbove || (activityShown && !activityInStack)
        approvalPanel.joinsAbove = stripAbove
        lazyQuestionPanel.loaded?.joinsAbove = stripAbove
        // The default stack reserves all its rows; CandyWrapper's own themes retain the peek.
        let stackCap = bannerStack.hasStack ? (ComposerDesign.uses3814(dark: effectiveAppearance.isDark) ? bannerStack.height(width: bannerWidth) : ComposerBannerStackView.peekHeight) : 0
        let approvalsHeight = placeChildApprovals(shown: docked, x: bannerX, width: bannerWidth, bottom: top - stackCap)
        let above = max(y - top + stackCap + approvalsHeight, badgeShown ? stashBadge.preferredHeight - overlap : 0)
        let inset = docked ? 8 + above + height + threadStripHeight + 20 : 0
        if timeline.bottomInset != inset {
            timeline.bottomInset = inset
            // The drawer's cap counts the composer, measured here after the drawer was placed.
            if terminalOpen { needsLayout = true }
        }
        if isDraft {
            timeline.isHidden = true
            // Out of flow, so a notice never moves the centered composer: whole cards in stack order, 16pt below the
            // composer and its strip, 4pt apart (`absolute inset-x-0 top-full flex flex-col gap-1 pt-4` and
            // `ComposerBannerStack detached`, ChatView.tsx:3897-3903 and ComposerBannerStack.tsx at 4928, #26958).
            var cardTop = (contextStrip.isHidden ? composer.frame.maxY : contextStrip.frame.maxY) + 16
            for item in sorted {
                let view = item.view
                view.isHidden = composer.isHidden
                guard !composer.isHidden else { continue }
                if view.superview !== self { addSubview(view, positioned: .below, relativeTo: composer) }
                view.placement = .floating
                view.joinsAbove = false
                // A detached card draws no seam shade (`!detached && bg-composer-seam-above`).
                view.dockedBelow = true
                let h = item.height(width) - ComposerBannerView.overlap
                view.frame = NSRect(x: x, y: cardTop, width: width, height: h)
                cardTop += h + 4
            }
        }
    }

    /// Places the child approvals with their `mb-2` above `bottom` and returns the room they take, 0 when none show.
    private func placeChildApprovals(shown: Bool, x: CGFloat, width: CGFloat, bottom: CGFloat) -> CGFloat {
        guard shown, !childApprovals.isEmpty else {
            childApprovals.isHidden = true
            return 0
        }
        if childApprovals.superview !== self { addSubview(childApprovals, positioned: .below, relativeTo: composer) }
        childApprovals.isHidden = false
        let h = childApprovals.height(forWidth: width)
        childApprovals.frame = NSRect(x: x, y: bottom - ChildApprovalsView.gap - h, width: width, height: h)
        return h + ChildApprovalsView.gap
    }

    /// What the composer docks that is not in the banner stack.
    /// Redesign: the thread's project and title as a pill at the left end of the header row (`DitherThreadTitleView`).
    /// In the app the tab strip holds it as its leading accessory and places it, so it pairs with the header pill and
    /// takes the tooltip's hover there. Without a strip (a panel on its own) it sits in this view at the same place:
    /// `accessoryRight` in, centred in the band, stopping `leadingGap` short of the header pill. The tab strip names
    /// the thread itself while tabs show.
    private func layoutThreadTitle(chat: CGFloat, above: CGFloat) {
        ditherTopFade = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) && !isDraft && !isEmbedded && chat > 0
            && readingLane.width > 0
        // The inset card clips the rows at its top row's hairline, so there is no top edge to fade. A pop-out window
        // has no inset card, so its rows fade under the band.
        headerShade.isHidden = !ditherTopFade || (ThemeRuntime.insetPanel(dark: effectiveAppearance.isDark) && !popoutHeader)
        if !headerShade.isHidden {
            headerShade.frame = NSRect(x: 0, y: -above, width: chat, height: DitherChrome.band)
        }
        threadTitle.set(project: header.projectTitle, title: header.threadTitle)
        threadTitle.titleTyping = header.titleTyping
        threadTitle.isHidden = !ditherTopFade || (ThreadTabsSetting.isOn && !popoutHeader) || threadTitle.isEmpty || isHiddenOrHasHiddenAncestor
        guard threadTitle.superview === self else { threadTitle.superview?.needsLayout = true; return }
        guard !threadTitle.isHidden else { return }
        let pill = header.pill
        let x = DitherTabStripView.accessoryRight
        let end = pill.isHidden || pill.window == nil ? chat - x : min(chat - x, convert(pill.frame, from: pill.superview).minX)
        threadTitle.frame = NSRect(x: x, y: (-above + DitherChrome.band / 2 - DitherThreadTitleView.height / 2).rounded(),
                                   width: threadTitle.fittingWidth(max: max(0, end - DitherTabStripView.leadingGap - x)),
                                   height: DitherThreadTitleView.height)
    }

    /// Hands the thread card's frame to the window's layout, which draws the card around it (`SidebarLayoutView`).
    private func reportInsetCard(_ rect: NSRect?) {
        var view = superview
        while let v = view, !(v is SidebarLayoutView) { view = v.superview }
        (view as? SidebarLayoutView)?.setInsetCard(rect, from: self)
    }

    /// The breadcrumb pill, for the tab strip to hold at its left end.
    public var titlePill: DitherStripLeading { threadTitle }

    /// Redesign's new-thread page: the composer's top when the group (the context row, then the composer,
    /// `DitherPill.gap` apart) has its middle `RedesignTokens.Draft.centre` of the way down from `top` to `bottom`.
    static func draftComposerY(top: CGFloat, bottom: CGFloat, composer: CGFloat) -> CGFloat {
        let pill = DitherPill.height, gap = DitherPill.gap
        let group = pill + gap + composer
        let groupTop = top + (bottom - top) * RedesignTokens.Draft.centre - group / 2
        return (max(top + gap, groupTop) + pill + gap).rounded()
    }

    private var ditherDockViews: [ComposerBannerView?] {
        [approvalPanel, lazyQuestionPanel.loaded, tasksView, lazyPlanFollowUpBanner.loaded, activityRow, stashBadge,
         commandMenu, lazyStashMenu.loaded, lazySubagentPill.loaded]
    }
    /// The pills and cards Redesign showed on the last pass, to animate what comes and goes.
    private var ditherShown: [NSView] = []
    private var ditherLeaving: [NSView] = []
    /// The page the last Redesign pass laid out, so a new page snaps instead of animating (`animateDitherDock`).
    private var ditherPage: String?

    /// Redesign (the user, 2026-10-22: "no more things sticking out of the prompt field, only floating rounded rectangle
    /// pills"): nothing touches the composer. What T3 docks on its top edge floats `DitherPill.gap` above it, in rows:
    /// the draft's project and machine chips from the left with Stash at the right, then the status pills (sync,
    /// background work, server update and the other notices) filling rows from the left, then the cards (the request
    /// panel, tasks, wide notices, the queue). The checkout and branch pills float `DitherPill.gap` below it, from its
    /// left edge, where T3's strip sits. The composer never moves for any of them; they fade in and out.
    private func layoutDitherComposer(chat: CGFloat, chatHeight: CGFloat, x column: CGFloat, width lane: CGFloat, height: CGFloat) {
        let gap = DitherPill.gap, pillH = DitherPill.height, spacing = DitherPill.spacing
        let overlap = ComposerBannerView.overlap
        // The new-thread page is one group, after Capy's: the project and machine row on the composer's top left and
        // the composer, `gap` apart, narrower than a thread's column and centred across. Its starter actions live in
        // the project control's menu (New project, No project), so nothing sits under the composer.
        let width = isDraft ? min(lane, RedesignTokens.Draft.width) : lane
        let x = isDraft ? (column + (lane - width) / 2).rounded() : column
        // Pill rows sit inside the composer's corners; cards keep its full width.
        let px = x + DitherPill.inset, pw = max(0, width - 2 * DitherPill.inset)
        // The draft places the group alone, so notices coming and going above it never move it.
        // A thread always keeps the row: the context ring and the waiting indicator sit at its right.
        let below = isDraft ? 0 : gap + pillH
        let y = isDraft ? Self.draftComposerY(top: chatTop, bottom: chatHeight, composer: height) : chatHeight - 20 - below - height
        let oldFrames = Dictionary(uniqueKeysWithValues: ditherShown.map { (ObjectIdentifier($0), $0.frame) })
        composer.frame = NSRect(x: x, y: y, width: width, height: height)
        composer.isHidden = !composerShown || chat == 0
        composer.joinsContextStrip = false
        let visible = !composer.isHidden
        let docked = visible && !isDraft
        composerShade.isHidden = !docked
        if docked {
            let shadeTop = y - ThreadComposerShadeView.fade
            composerShade.frame = NSRect(x: 0, y: shadeTop, width: chat, height: max(0, chatHeight - shadeTop))
        }
        // Queued messages sit at the end of the timeline as the default themes draw them (the user, 2026-11-21:
        // "port it to redesign"), in Redesign's colors and corners.
        let hasQueuedMessages = docked && !queue.state.items.isEmpty
        queue.placement = .attached
        timeline.setQueueFooter(hasQueuedMessages ? queue : nil)
        queue.isHidden = !hasQueuedMessages
        var shown: [NSView] = []
        var top = y
        // Capy's machine and workspace row takes the strip's place, in threads under the composer and on the draft
        // beside the project chip; its menu holds the strip's machine, workspace and ref.
        let deviceShown = visible && showsDeviceRow
        deviceRow.opensDown = isDraft
        // Quiet on both pages: under a thread's composer the machine and the ring are plain text on a patch of the
        // panel's ground, like the new-thread page's row (the user, 2026-11-26: "not everything has to be pills").
        deviceRow.quiet = true
        hero.projectChip.quiet = true

        // The draft's context row on the composer's top left: the project chip, then the machine. Its notices are one
        // quiet control at the row's right end (`DitherNoticeControlView`).
        var draftRow: (y: CGFloat, end: CGFloat)?
        if isDraft {
            let rowY = y - gap - pillH
            var left = px + DitherPill.draftRowInset
            let w = hero.chipsWidth
            hero.frame = NSRect(x: left, y: rowY, width: w, height: pillH)
            if w > 0 { left += w + spacing }
            if deviceShown {
                let right = px + pw - DitherPill.draftRowInset
                deviceRow.frame = NSRect(x: left, y: rowY, width: min(deviceRow.intrinsicContentSize.width, max(0, right - left)), height: pillH)
                left = deviceRow.frame.maxX + spacing
                shown.append(deviceRow)
            }
            draftRow = (rowY, left)
            top = rowY
        }
        // The art keeps clear of the whole group: Gradient's field ends above it.
        let group = composer.frame.union(NSRect(x: x, y: y - gap - pillH, width: width, height: pillH))
        DitherArtView.setComposer(isDraft && composerShown && chat > 0 ? group : nil, from: self)

        // The banner stack's items: notices become pills, the rest cards. The stack only runs their exits.
        let ordered = ComposerBannerStackItem.ordered(bannerStackItems(docked: docked, composerVisible: visible))
        let exiting = bannerStack.exitingView
        bannerStack.update(ordered, adopting: false)
        var pills: [(ComposerBannerView, CGFloat)] = []
        var cards: [(ComposerBannerView, CGFloat)] = []
        if docked && showsActivity { pills.append((activityRow, activityRow.pillWidth)) }
        if docked && showsPlanFollowUp { pills.append((planFollowUpBanner, planFollowUpBanner.pillWidth)) }
        for item in ordered where item.view !== lazyBackgroundWorkBanner.loaded {
            if let notice = item.view as? ComposerNoticeBannerView {
                pills.append((notice, notice.pillWidth))
            } else {
                cards.append((item.view, item.height(width) - overlap))
            }
        }

        // Cards (the plan's tasks, a request, banner cards) sit right on the composer, full width; the pill rows,
        // Stash and Queued included, float above them rather than wedged between (the user).
        let request: ComposerBannerView? = !docked ? nil : drawer == .approval ? approvalPanel : drawer == .question ? questionPanel : nil
        if let request {
            lazyQuestionPanel.loaded?.maxBodyHeight = min(384, (window?.contentView?.bounds.height ?? bounds.height) * 0.4)
            let h = request === approvalPanel ? approvalPanel.preferredHeight(width: width) : questionPanel.preferredHeight(width: width)
            cards.insert((request, h - overlap), at: 0)
        }
        if docked && !tasksView.steps.isEmpty {
            tasksView.frame.size.width = width
            cards.insert((tasksView, tasksView.height - overlap), at: request == nil ? 0 : 1)
        }
        for (view, h) in cards {
            view.frame = NSRect(x: x, y: top - gap - h, width: width, height: h)
            top = view.frame.minY
            shown.append(view)
        }

        // The context row: the parent pill at the left, Stash at the right.
        let rowY = top - gap - pillH
        var left = px, right = px + pw
        // A delegated task's way back to its parent leads the row.
        if docked, let title = parentPillTitle {
            let pill = lazyParentPill.view
            if pill.superview !== self { addSubview(pill, positioned: .above, relativeTo: queue) }
            pill.configure(parentTitle: title)
            let w = min(pill.preferredWidth, pw)
            pill.frame = NSRect(x: left, y: rowY, width: w, height: pillH)
            pill.isHidden = false
            left += w + spacing
            top = rowY
            shown.append(pill)
        } else {
            lazyParentPill.loaded?.isHidden = true
        }
        let badgeShown = showsStashBadge && visible
        stashBadge.placement = .floating
        // The row's right end, right to left: the context ring, then the waiting indicator. The machine row
        // gets what is left, the indicator drops its label before anything overlaps.
        let belowY = y + height + gap
        var belowRight = px + pw
        let meter = composer.contextWindowMeter
        // Back from another theme the meter returns from the composer above the pill it left behind, which would
        // hide the ring, so the pill goes under it again each time.
        if meter.superview !== self {
            addSubview(meter, positioned: .above, relativeTo: queue)
            addSubview(ringPill, positioned: .below, relativeTo: meter)
        } else if ringPill.superview !== self {
            addSubview(ringPill, positioned: .below, relativeTo: meter)
        }
        // Nothing until the provider reports usage, so no empty ring and no "0%".
        let ringOn = docked && meter.usage != nil
        meter.isHidden = !ringOn
        ringPill.isHidden = !ringOn
        if !ringOn { meter.closeDetails() }
        if ringOn {
            let mw = meter.redesignWidth
            meter.frame = NSRect(x: belowRight - mw, y: belowY, width: mw, height: pillH)
            ringPill.frame = meter.frame
            belowRight -= mw + spacing
            shown += [ringPill, meter]
        }
        if waitingIndicator.superview !== self { addSubview(waitingIndicator, positioned: .above, relativeTo: queue) }
        let stripOn = docked && showsSubagentStrip
        let waitingOn = docked && showsBackgroundWork && !(stripOn && subagentStripCoversBackgroundWork)
        waitingIndicator.isHidden = !waitingOn
        if waitingOn {
            let room = belowRight - px - (deviceShown ? min(deviceRow.intrinsicContentSize.width, 150) + spacing : 0)
            waitingIndicator.showsLabel = waitingIndicator.width(showingLabel: true) <= room
            let w = min(waitingIndicator.width(showingLabel: waitingIndicator.showsLabel), max(0, belowRight - px))
            waitingIndicator.frame = NSRect(x: belowRight - w, y: belowY, width: w, height: pillH)
            belowRight -= w + spacing
            shown.append(waitingIndicator)
        }
        contextStrip.floatsAsPills = true
        contextStrip.isHidden = true
        deviceRow.isHidden = !deviceShown
        if deviceShown && !isDraft {
            let rx = px
            deviceRow.frame = NSRect(x: rx, y: belowY, width: min(deviceRow.intrinsicContentSize.width, max(0, belowRight - rx)), height: pillH)
            shown.append(deviceRow)
        }


        // Stash at the row's right. It drops its label to the glyph and count when that lets the hero
        // or the first status pill fit beside it.
        let strip: SubagentStripPillView? = stripOn ? lazySubagentPill.view : nil
        if let strip, strip.superview !== self { addSubview(strip, positioned: .above, relativeTo: queue) }
        // On the draft Stash is a quiet control in the context row (placed with the notices below); in a thread it
        // stays a pill above the composer.
        stashBadge.quiet = draftRow != nil
        let badges = badgeShown && draftRow == nil ? [stashBadge] : []
        // The subagent pill leads the cluster and keeps its width; only Stash drops its label.
        let rightPills: [ComposerBannerView] = (strip.map { [$0] } ?? []) + badges
        func pillWidth(_ view: ComposerBannerView, _ titled: Bool) -> CGFloat {
            (view as? ComposerStashBadgeView)?.width(showingTitle: titled) ?? (view as? SubagentStripPillView)?.preferredWidth ?? 0
        }
        func cluster(_ titled: Bool) -> CGFloat { rightPills.reduce(0) { $0 + pillWidth($1, titled) + spacing } }
        let leftNeed = left > px ? left - px : pills.first.map { min($0.1, pw) + spacing } ?? 0
        // The subagent pill gets what the row leaves beside the context pills and an untitled Stash.
        strip?.maxWidth = max(0, pw - (left > px ? left - px : 0) - (badgeShown ? stashBadge.width(showingTitle: false) + spacing : 0))
        let titled = leftNeed + cluster(true) <= pw || (leftNeed + cluster(false) > pw && cluster(true) <= pw)
        for view in rightPills.reversed() {
            (view as? ComposerStashBadgeView)?.showsTitle = titled
            let w = pillWidth(view, titled)
            view.frame = NSRect(x: right - w, y: rowY, width: w, height: pillH)
            right -= w + spacing
            top = rowY
            shown.append(view)
        }

        // Status pills fill rows from the left: beside Stash when the context row has no pills, else above it.
        var rowTop = left > px ? rowY - gap - pillH : rowY
        var rowRight = left > px ? px + pw : right
        var cursor = px
        // On the draft the notices share the context row's right end, trailing-aligned to the composer's edge, and
        // shorten through their narrow forms rather than wrap above the project chip (the user, 2026-11-26).
        let draftNoticeViews = draftRow == nil ? [] : pills.compactMap { $0.0 as? ComposerNoticeBannerView }
        draftNotices.isHidden = draftNoticeViews.isEmpty
        // Stash sits before the notices at the row's right end. The notices shorten to their icon first, then Stash
        // to its glyph and count, before anything would wrap.
        let draftStash = draftRow != nil && badgeShown
        if let draftRow {
            var end = px + pw - DitherPill.draftRowInset
            let stashTitled = draftStash ? stashBadge.width(showingTitle: true) + spacing : 0
            if !draftNoticeViews.isEmpty {
                draftNotices.update(draftNoticeViews)
                let w = draftNotices.fit(room: end - draftRow.end - stashTitled)
                draftNotices.frame = NSRect(x: end - w, y: draftRow.y, width: w, height: pillH)
                end -= w + spacing
                shown.append(draftNotices)
                pills = []
            }
            if draftStash {
                stashBadge.showsTitle = stashBadge.width(showingTitle: true) <= end - draftRow.end
                let w = stashBadge.width(showingTitle: stashBadge.showsTitle)
                stashBadge.frame = NSRect(x: end - w, y: draftRow.y, width: w, height: pillH)
                shown.append(stashBadge)
            }
        }
        for (view, natural) in pills {
            let w = min(natural, pw)
            if cursor + w > rowRight && (cursor > px || rowRight < px + pw) {
                rowTop -= gap + pillH
                rowRight = px + pw
                cursor = px
            }
            view.frame = NSRect(x: cursor, y: rowTop, width: w, height: pillH)
            cursor += w + spacing
            top = min(top, rowTop)
            shown.append(view)
        }

        // Scroll to end leads the right cluster, so the pills beside it never move when it comes and goes. It takes
        // what room the row has left, drops its label to the chevron when short, and stays away when even that won't
        // fit. It sits over the timeline, which is away from its end whenever it shows, so it adds no inset.
        timeline.hostsScrollToEnd = true
        if docked && timeline.wantsScrollToEnd {
            let pill = lazyScrollToEndPill.view
            pill.onToggleMenu = { [weak self] in self?.timeline.scrollToEnd(animated: true) }
            pill.placement = .floating
            let floor = shown.filter { $0.frame.minY == rowY && $0.frame.maxX <= right + 1 }.map { $0.frame.maxX + spacing }.max() ?? px
            pill.showsTitle = pill.width(showingTitle: true) <= right - floor
            let w = pill.width(showingTitle: pill.showsTitle)
            if w <= right - floor {
                if pill.superview !== self { addSubview(pill, positioned: .above, relativeTo: queue) }
                pill.frame = NSRect(x: right - w, y: rowY, width: w, height: pillH)
                shown.append(pill)
            }
        }
        if let pill = lazyScrollToEndPill.loaded, !shown.contains(where: { $0 === pill }) { pill.isHidden = true }


        let approvalsHeight = placeChildApprovals(shown: docked && visible, x: x, width: width, bottom: top)
        if approvalsHeight > 0 { top -= approvalsHeight }

        // The `/` menu and the stash list float as panels over the timeline and win while open.
        let menuShown = menus.isOpen && visible
        let stashShown = !menuShown && stashMenuOpen && visible
        let insetTop = top

        // Show what is placed, hide the rest, all floating.
        let candidates: [ComposerBannerView?] = [environmentBanner, lazyNoticeBanner.loaded, lazyServerUpdateBanner.loaded,
                                                 lazyChildInputBanner.loaded, lazyGoalBanner.loaded, lazyBackgroundWorkBanner.loaded, lazyRecoveryBanner.loaded,
                                                 lazyBranchBanner.loaded, usageLimitsBanner,
                                                 // Left out, a thread's `/clear` or reply banner stayed where it was laid out after the route
                                                 // moved to a new thread (screen pass 2026-11-20, item 3).
                                                 lazyFreshSessionBanner.loaded, lazyReplyBanner.loaded, lazyFallbackBanner.loaded,
                                                 lazyHeldSendBanner.loaded, lazyHandoffBanner.loaded, readAloudBar]
        for case let view? in candidates + ditherDockViews where view !== commandMenu && view !== lazyStashMenu.loaded {
            view.placement = .floating
            view.joinsAbove = false
            let on = shown.contains { $0 === view }
            if on && view.superview !== self { addSubview(view, positioned: .above, relativeTo: queue) }
            view.isHidden = !on
        }
        if let pill = lazyScrollToEndPill.loaded, shown.contains(where: { $0 === pill }) { pill.isHidden = false }

        // The menus float as panels: `/` above the composer, the stash list above its pill. They open like a pill and
        // close at once, as a choice in them takes effect.
        let menuWasShown = !commandMenu.isHidden, stashWasShown = lazyStashMenu.loaded.map { !$0.isHidden } ?? false
        defer {
            if menuShown, !menuWasShown, window != nil, let layer = commandMenu.layer { RedesignMotion.pill(layer, entering: true) }
            if stashShown, !stashWasShown, window != nil, let layer = stashMenu.layer { RedesignMotion.pill(layer, entering: true) }
        }
        commandMenu.isHidden = !menuShown
        commandMenu.placement = .floating
        if menuShown {
            let h = min(commandMenu.preferredHeight - overlap, max(96, y - gap - 24))
            commandMenu.frame = NSRect(x: x, y: y - gap - h, width: width, height: h)
        }
        lazyStashMenu.loaded?.isHidden = !stashShown
        if stashShown {
            stashMenu.isHidden = false
            stashMenu.placement = .floating
            let base = badgeShown ? stashBadge.frame.minY : y
            let maxList = min(384, (window?.contentView?.bounds.height ?? bounds.height) * 0.4)
            let h = min(stashMenu.preferredHeight(maxList: maxList) - overlap, max(96, base - gap - 24))
            stashMenu.frame = NSRect(x: x, y: base - gap - h, width: width, height: h)
        }

        // A new page (thread to new thread and back, another thread, a draft for another project) appears already
        // composed: the shared controls (the machine row, Stash) jump straight to where this page puts them instead of
        // gliding over from the last page's spots (the user's 1.20.1 recording, 2026-11-26).
        let page = isDraft ? "draft:" + hero.projectTitle : model.projection?.thread.id.rawValue ?? ""
        let pageChanged = page != ditherPage
        ditherPage = page
        animateDitherDock(shown: shown, oldFrames: oldFrames, exiting: exiting, snap: pageChanged,
                          inPlace: isDraft ? [deviceRow, stashBadge, draftNotices] : [])

        // The last row rests above the composer shade's fade, so only rows scrolled past the end fade.
        let inset = docked ? max(8 + (y - insetTop), ThreadComposerShadeView.fade) + height + below + 20 : 0
        if timeline.bottomInset != inset {
            timeline.bottomInset = inset
            if terminalOpen { needsLayout = true }
        }
        if isDraft { timeline.isHidden = true }
    }

    /// New pills rise and fade in, leaving ones sink and fade out (`RedesignMotion.pill`), and when the set changes the
    /// others slide to their new rows over `standard`. Nothing runs while the set stays the same (typing, resizing).
    /// `snap`: a new page, so nothing slides, rises or fades; what is shown is simply there, and what left is gone.
    /// `inPlace`: the new-thread row's quiet controls, which never slide; one that arrives later (the machine, once the
    /// environment list is known) fades in where it lands.
    private func animateDitherDock(shown: [NSView], oldFrames: [ObjectIdentifier: NSRect], exiting: NSView?,
                                   snap: Bool = false, inPlace: [NSView] = []) {
        let before = ditherShown
        ditherShown = shown
        if snap {
            for view in shown {
                view.alphaValue = 1
                view.layer?.removeAllAnimations()
            }
            for view in before + ditherLeaving where !shown.contains(where: { $0 === view }) && view !== exiting {
                view.layer?.removeAllAnimations()
                view.isHidden = true
            }
            ditherLeaving = []
            return
        }
        guard window != nil, !Motion.reduced else { ditherLeaving = []; return }
        let changed = before.count != shown.count || zip(before, shown).contains { $0 !== $1 }
        defer { for view in ditherLeaving where !shown.contains(where: { $0 === view }) { view.isHidden = false } }
        guard changed else { return }
        let fixed = { (view: NSView) in inPlace.contains { $0 === view } }
        for view in shown where oldFrames[ObjectIdentifier(view)] == nil {
            view.alphaValue = 1
            guard let layer = view.layer else { continue }
            if fixed(view) { RedesignMotion.fade(layer) } else { RedesignMotion.pill(layer, entering: true) }
        }
        let leaving = before.filter { view in !shown.contains { $0 === view } && view !== exiting && view.superview === self }
        ditherLeaving.removeAll { view in shown.contains { $0 === view } }
        ditherLeaving += leaving
        let moving = shown.compactMap { view in
            fixed(view) ? nil : oldFrames[ObjectIdentifier(view)].flatMap { $0 != view.frame ? (view, $0, view.frame) : nil }
        }
        for (view, old, _) in moving { view.frame = old }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = RedesignTokens.Motion.standard
            context.timingFunction = RedesignTokens.Motion.curve
            for (view, _, new) in moving { view.animator().frame = new }
        }
        for view in leaving {
            guard let layer = view.layer else { continue }
            RedesignMotion.pill(layer, entering: false) { [weak self, weak view] in
                guard let self, let view else { return }
                self.ditherLeaving.removeAll { $0 === view }
                if !self.ditherShown.contains(where: { $0 === view }) { view.isHidden = true }
            }
        }
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard ComposerFileDrop.hasFiles(sender), composer.onFiles != nil else { return [] }
        return threadFileDrop.entered(sender)
    }
    public override func draggingExited(_ sender: (any NSDraggingInfo)?) { threadFileDrop.exited() }
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { threadFileDrop.perform(sender) }

    /// No fill of its own: the main panel's grain surface (`bg-background surface-grain`) shows
    /// through. Only the top fade uses the background color.
    public override func updateLayer() {
        updateFadeColors()
        needsLayout = true
    }

    private func updateFadeColors() {
        let bg = TL.c(\.background).cgColor(in: self)
        fade.colors = Self.fadeStops.map { bg.copy(alpha: Self.topFade($0))! }
        defaultFade.gradient.locations = [0, 0.10, 0.24, 0.42, 0.62, 0.82, 1].map { NSNumber(value: $0) }
        defaultFade.gradient.colors = [1, 0.9, 0.7, 0.42, 0.18, 0.04, 0].map { bg.copy(alpha: $0)! }
    }

    /// A utility page takes the panel's place and gives it back: the art behind takes the right scrim each time. The
    /// panel registers on every return, so a thread shown without passing the new-thread page still gets its scrim.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DitherArtView.setEmphasis(isDraft ? .hero : .thread, from: self) } else { DitherArtView.pagesMoved() }
        // The strip holds the breadcrumb pill outside this view: it leaves with the panel and comes back on layout.
        if window == nil { threadTitle.isHidden = true } else { needsLayout = true }
    }
    public override func viewDidHide() { super.viewDidHide(); DitherArtView.pagesMoved(); threadTitle.isHidden = true }
    public override func viewDidUnhide() { super.viewDidUnhide(); DitherArtView.pagesMoved(); needsLayout = true }

    public override func layout() {
        super.layout()
        let sheet = sheetLayout && !rightPanelMaximized
        let panelWidth = !rightPanelOpen ? 0 : rightPanelMaximized ? bounds.width
            : sheet ? RightPanelSheetBackdropView.width(viewport: viewportWidth, container: bounds.width)
            : RightPanelView.width(viewport: viewportWidth, container: bounds.width, preferred: preferredPanelWidth, chatMin: chatMinWidth)
        // Mid-slide the panel shows the open share of its width, on whole device pixels so the chat stays sharp.
        let scale = window?.backingScaleFactor ?? 2
        let shownPanel = sheet || !panelSlide.isRunning ? panelWidth
            : ((rightPanelOpen ? panelWidth : panelGhost?.bounds.width ?? 0) * panelSlide.value * scale).rounded() / scale
        let chat = sheet ? bounds.width : max(0, bounds.width - shownPanel)
        rightPanelBackdrop.isHidden = !sheet || !rightPanelOpen
        let ditherHeader = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        // Dither's panel sits under the tab strip band, so the timeline reaches up past the panel's top to the
        // window's edge and its rows slide on under the band (the user: "my stuff is still getting covered").
        let above = ditherOverhang
        // Redesign's right panel is a card `Space.s` in from the thread, the window's right and bottom edges and the
        // window's top (the user, 2026-11-21: "do the curve out at the corners and also extend it upwards"). Its tabs
        // and the band's header pill share its top row (`CardTopRow`), with no empty strip under the pill.
        let card = ditherHeader && !isEmbedded
        // The inset panel: this view is the thread card's body, already `Space.s` in from the window, under the card's
        // top row (`above` is the row and the margin over it). The right panel and the drawer keep their own cards.
        let inset = card && ThemeRuntime.insetPanel(dark: effectiveAppearance.isDark)
        let margin = card ? RedesignTokens.Space.s : 0
        let panelTop: CGFloat = card ? margin - above : 0
        rightPanel.isCard = card
        // The dimming covers the whole thread, which in Redesign starts above this view: at the inset card's top, with
        // its corners, or at the window's edge.
        let dimTop = inset ? panelTop : -above
        rightPanelBackdrop.frame = NSRect(x: 0, y: dimTop, width: bounds.width, height: bounds.height - dimTop)
        rightPanelBackdrop.layer?.cornerRadius = inset ? RedesignTokens.Radius.panel : 0
        rightPanelBackdrop.layer?.zPosition = sheet ? 20 : 0
        rightPanel.layer?.zPosition = sheet ? 21 : 0
        rightPanel.isSheet = sheet
        rightPanel.isMaximized = rightPanelMaximized
        updateTimelineStatus()
        placePanelToggles()
        header.syncPill()
        header.isHidden = chat == 0 || ditherHeader || isEmbedded
        timeline.isHidden = chat == 0
        header.frame = NSRect(x: 0, y: 0, width: chat, height: ThreadHeaderView.height)
        fileDropOverlay.frame = NSRect(x: 8, y: chatTop + 8, width: max(0, chat - 16), height: max(0, bounds.height - chatTop - 16))
        // The drawer sits under the chat column, left of the right panel (ChatView.tsx:11905-11921);
        // the column above it keeps the header and the composer (`terminalMaxHeight`).
        let drawer = terminalOpen && chat > 0 ? max(0, min(terminalHeight, terminalMaxHeight)) : 0
        // Redesign's card keeps `Space.s` to the thread's sides and the window's bottom, and to the right panel's card
        // when it shows, which already sits that far right of the chat. Its handle fills the same gap above it. The
        // thread reaches down to the card's top, so the composer keeps the distance it has from the window's foot.
        let drawerCard = drawerIsCard
        let gap = drawerCard ? RedesignTokens.Space.s : 0
        // Inset, the drawer floats inside the thread card over its art, `gap` in from the card's sides and bottom, with
        // the handle's gap above it (the user, 2026-11-26: "the crap should render behind these panels btw because its
        // a floating panel"). The card keeps its full height.
        let around = inset ? 2 * gap : gap
        let shownDrawer = !terminalSlide.isRunning ? (drawer > 0 ? drawer + around : 0)
            : (((terminalOpen ? drawer : terminalGhost?.bounds.height ?? 0) + around) * terminalSlide.value * scale).rounded() / scale
        let chatHeight = bounds.height - shownDrawer
        let drawerX = gap, drawerWidth = inset ? max(0, chat - 2 * gap) : max(0, min(chat, bounds.width - gap) - gap)
        let drawerTop = inset ? chatHeight + gap : chatHeight
        if let terminalDrawer = drawer > 0 ? self.terminalDrawer : lazyTerminalDrawer.loaded {
            terminalDrawer.isHidden = drawer == 0
            terminalDrawer.isCard = drawerCard
            // Mid-slide the drawer keeps its height and hangs below the window's edge, so its terminal keeps its grid.
            terminalDrawer.frame = NSRect(x: drawerX, y: drawerTop, width: drawerWidth, height: drawer)
        }
        terminalGhost?.frame.origin.y = drawerTop
        drawerShadow.isHidden = !drawerCard || drawer == 0
        drawerShadow.frame = NSRect(x: drawerX, y: drawerTop, width: drawerWidth, height: drawer)
        if terminalResize.superview == nil, drawerCard, drawer > 0 {
            terminalResize.vertical = true
            addSubview(terminalResize)
            terminalResize.onDrag = { [weak self] delta in self?.dragTerminal(by: delta, ended: false) }
            terminalResize.onDragEnd = { [weak self] in self?.dragTerminal(by: 0, ended: true) }
        }
        terminalResize.isHidden = !drawerCard || drawer == 0 || lazyTerminalDrawer.loaded?.isHidden != false
        terminalResize.frame = NSRect(x: drawerX, y: drawerTop - gap, width: drawerWidth, height: gap)
        // The rows run on under the header and fade out toward the top (`fade`).
        // In an open Redesign thread the first row starts below the header band, measured from the timeline's top,
        // the window's. Inset, the rows run to the card's top behind the floating pills at full strength, with no
        // band, rule or fade (the user, 2026-11-26), and a thread at rest starts `Space.s` below the pills' band.
        let column = ditherHeader && !isDraft && !isEmbedded
        let timelineTop = inset ? -CardTopRow.rowHeight : -above
        timeline.topClearance = inset ? (column ? CardTopRow.floatHeight + RedesignTokens.Space.s : CardTopRow.rowHeight)
            : column ? max(chatTop + above, DitherChrome.band) + RedesignTokens.Space.l : chatTop + above
        timeline.frame = NSRect(x: 0, y: timelineTop, width: chat, height: max(0, chatHeight - timelineTop))
        syncLoadingSkeleton()
        if !loadingSkeleton.isHidden {
            let lane = min(chat - 2 * RedesignTokens.Space.xl, 720)
            loadingSkeleton.frame = NSRect(x: ((chat - lane) / 2).rounded(), y: timelineTop + timeline.topClearance,
                                           width: max(0, lane), height: min(320, max(0, chatHeight - timeline.topClearance)))
        }
        // The thread card, top row included, for the window to frame; nothing while the right panel fills the page.
        if inset { reportInsetCard(NSRect(x: 0, y: -CardTopRow.rowHeight, width: chat, height: chat > 0 ? bounds.height + CardTopRow.rowHeight : 0)) }
        else if card { reportInsetCard(nil) }
        // Mid-slide the panel keeps its width and runs past the window's right edge.
        // Inset, the page's own edges are already the margin from the window, and a maximized panel takes the whole page.
        let panelX = sheet ? bounds.width - panelWidth : inset && rightPanelMaximized ? 0 : chat + margin
        let panelRight = inset ? (sheet || rightPanelMaximized ? 0 : margin) : sheet ? margin : 2 * margin
        rightPanel.frame = NSRect(x: panelX, y: panelTop, width: max(0, panelWidth - panelRight),
                                  height: max(0, bounds.height - panelTop - (inset ? 0 : margin)))
        // Inset, the panel's card sits on the window's color beside the thread's, not over the art: no shadow there.
        panelShadow.isHidden = !card || inset || sheet || rightPanelMaximized || rightPanel.isHidden
        panelShadow.frame = rightPanel.frame
        panelGhost?.frame.origin.x = sheet ? chat : chat + margin
        if rightPanelSheetOpen != sheetWasOpen {
            sheetWasOpen = rightPanelSheetOpen
            if sheetWasOpen {
                sheetPreviousResponder = window?.firstResponder
                rightPanel.layoutSubtreeIfNeeded()
                window?.makeFirstResponder(rightPanelSheetFocusTargets().first ?? rightPanel)
            } else {
                if let previous = sheetPreviousResponder { window?.makeFirstResponder(previous) }
                sheetPreviousResponder = nil
            }
        }
        if panelResize.superview == nil {
            addSubview(panelResize)
            panelResize.onDrag = { [weak self] delta in
                guard let self else { return }
                let proposed = self.bounds.width - self.panelResize.frame.minX + delta, old = self.preferredPanelWidth
                self.preferredPanelWidth = RightPanelView.width(viewport: self.viewportWidth, container: self.bounds.width,
                                                                preferred: proposed, chatMin: self.chatMinWidth)
                if self.preferredPanelWidth != old, self.preferredPanelWidth != proposed { Haptics.tap(.alignment) } // reached min or max
                UserDefaults.standard.set(Double(self.preferredPanelWidth), forKey: "t3code:preview-panel-width")
                self.needsLayout = true
            }
        }
        panelResize.isHidden = !rightPanelOpen || rightPanelMaximized || sheet
        // Nightly 3814 keeps maximize beside the sheet controls (ChatView.tsx:3795-3804). It fades with the slide, `transition-opacity`
        // over the same duration and curve (ChatView.tsx:11213-11224), but only while opening: fading out on close would show it
        // beside the thread details toggle that replaces it (PanelLayoutControls.tsx:241-253 at 4928, #26232).
        maximize.isHidden = (sheet && !ThreadDesign.uses3814(dark: effectiveAppearance.isDark)) || !rightPanelOpen
        maximize.alphaValue = panelSlide.isRunning ? panelSlide.value : 1
        // The sheet covers the canvas at z=21, including its title bar.
        let controlsAboveSheet = sheet && ThreadDesign.uses3814(dark: effectiveAppearance.isDark)
        for control in [header.toggles[2], header.toggles[1], maximize] {
            control.layer?.zPosition = controlsAboveSheet ? 22 : 0
        }
        // Redesign's card row: tabs at the left, maximize, then the header pill concentric in the card's top right
        // corner. The pill rides there with the panel's slide, from its place in the band to the resting card's corner.
        let pillShown = card && !header.pill.isHidden && header.pill.superview is DitherTabStripView
        let cardRow = card ? CardTopRow(width: rightPanel.frame.width, pill: pillShown ? header.pill.intrinsicContentSize : .zero,
                                        trailing: maximize.isHidden ? [] : [maximize.intrinsicContentSize]) : nil
        rightPanel.cardRow = cardRow
        if let strip = header.pill.superview as? DitherTabStripView {
            var shift = CGSize.zero
            if let cardRow, pillShown, strip.window != nil, strip.window === window {
                let open: CGFloat = panelSlide.isRunning && !sheet ? CGFloat(panelSlide.value) : rightPanelOpen ? 1 : 0
                let size = header.pill.intrinsicContentSize
                let rest = strip.accessoryRest(size)
                // The resting card's top right corner: the window's right edge less the margin, wherever the slide is.
                let corner = strip.convert(NSPoint(x: bounds.width - (inset ? 0 : margin), y: panelTop), from: self)
                let target = CGPoint(x: corner.x - (rightPanel.frame.width - cardRow.pill.minX), y: corner.y + cardRow.pill.minY)
                shift = CGSize(width: ((rest.x - target.x) * open).rounded(), height: ((target.y - rest.y) * open).rounded())
            }
            strip.accessoryShift = shift
            strip.sheetStart = card && sheet && rightPanelOpen ? strip.convert(NSPoint(x: rightPanel.frame.minX, y: 0), from: self).x : nil
            if strip.passThrough == nil { strip.passThrough = { [weak self] point in self?.cardRowHit(point) } }
        }
        // `left-0 w-1`: the handle starts at the panel's edge, off the chat's scrollbar (RightPanelResizeHandle.tsx:22 at 4928, #35043).
        // Redesign's handle fills the gap between the thread and the card.
        panelResize.centersLine = card
        panelResize.frame = NSRect(x: chat, y: panelTop, width: card ? margin : 4, height: max(0, rightPanel.frame.maxY - panelTop))
        if let cardRow, let frame = cardRow.trailing.first, rightPanelOpen || panelGhost != nil {
            maximize.frame = frame.offsetBy(dx: rightPanel.frame.minX, dy: rightPanel.frame.minY)
        } else if rightPanelOpen || panelGhost != nil {
            // The window's panel controls: `mr-px` and 12px from the right, `gap-1`.
            var x = bounds.width - 12 - 1
            let barMid = ThreadHeaderView.height / 2
            for control in [header.toggles[2], header.toggles[1], maximize] where control.superview === self {
                let size = control.intrinsicContentSize
                x -= size.width
                control.frame = NSRect(x: x, y: barMid - size.height / 2, width: size.width, height: size.height)
                x -= 4
            }
        }
        // Redesign's card holds only the thread's links and drops down from the Lineage toggle in the tab band.
        if ditherHeader { syncDitherRelations() } else { lazyDetailsCard.loaded?.relationsOnly = false }
        let inlinePlacement = ditherHeader ? nil : ThreadDetailsPlacement.inlineCard(width: chat, height: chatHeight - chatTop, topInset: findInset)
        updateDetailsPresentation(inline: inlinePlacement != nil)
        let inlineDetails = detailsOpen ? inlinePlacement : nil
        timeline.detailsCardLeft = inlineDetails?.minX
        // Redesign's sheet covers the thread's text on purpose but never cuts a control: the composer, its pills and
        // notices and the row under it keep to the column left of the sheet, `Space.s` short of its edge.
        let clear = card && sheet && rightPanelOpen ? max(0, rightPanel.frame.minX - margin) : chat
        layoutThreadTitle(chat: clear, above: above)
        if let findBar = lazyFindBar.loaded {
            // `top-3 right-3 w-[min(var(--thread-details-panel-width),calc(100%-1.5rem))]`: as wide as the
            // details card and lined up with it (ThreadFindBar.tsx:62-66 in 2994, f92afe79c).
            let w = max(0, min(280, chat - 24))
            findBar.frame = NSRect(x: chat - 12 - w, y: chatTop + 12, width: w, height: 36)
            findBar.layer?.zPosition = 4
        }
        if detailsOpen {
            let detailsCard = self.detailsCard
            // The card folds to the height it has: inline, the placement's height; as a popover, the
            // canvas minus 52 (ThreadDetailsCard.tsx:62-63).
            let canvasHeight = max(0, chatHeight - chatTop)
            detailsCard.density = detailsCard.density(fitting: inlineDetails?.height ?? max(0, canvasHeight - 52))
            if let inlineDetails {
                detailsCard.frame = NSRect(x: inlineDetails.minX, y: chatTop + inlineDetails.minY,
                    width: inlineDetails.width, height: min(detailsCard.preferredHeight, inlineDetails.height))
                detailsCard.isHidden = false
            } else if ditherHeader {
                // Under the Lineage toggle, its right edge with the toggle's, inside the chat.
                let toggle = header.toggles[0]
                let anchor = toggle.window == nil ? chat - 12 : convert(toggle.bounds, from: toggle).maxX
                let w = min(300, chat - 24), top = 6 + findInset
                detailsCard.frame = NSRect(x: max(12, min(chat - 12, anchor) - w), y: top,
                    width: w, height: min(detailsCard.preferredHeight, max(0, chatHeight - top - 8)))
                detailsCard.isHidden = w <= 0
            } else {
                // The popover sits 12px in from the right like the find bar, and under it while find is
                // open (ThreadDetailsCard.tsx:185-193 and popover.tsx:75-83 in 2994, f92afe79c).
                let w = min(280, chat - 24), top = chatTop + 8 + findInset
                detailsCard.frame = NSRect(x: chat - 12 - w, y: top,
                    width: w, height: min(detailsCard.preferredHeight, max(0, chatHeight - top - 8)))
                detailsCard.isHidden = w <= 0
            }
            if let from = detailsSlideFrom, !detailsCard.isHidden, from != detailsCard.frame.minY {
                Self.slide(detailsCard, by: from - detailsCard.frame.minY)
            }
        }
        detailsSlideFrom = nil
        let canvas = NSRect(x: 0, y: chatTop, width: chat, height: max(0, chatHeight - chatTop))
        let previewDetails = detailsOpen ? lazyDetailsCard.loaded.flatMap { $0.isHidden ? nil : $0.frame } : nil
        // The chat column moves beside a floating preview where the canvas has room, and the preview keeps clear of
        // the details card, the find bar and the composer (chatCanvasLayout.ts at 6347). Redesign keeps its own column.
        let canvasLayout = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? nil
            : previewCanvasLayout(canvas: canvas, inlineDetails: inlineDetails, details: previewDetails)
        timeline.previewLane = canvasLayout.map { CGRect(x: $0.result.chat.left, y: 0, width: $0.result.chat.width, height: 0) }
        layoutComposer(chat: chat, clear: clear, height: chatHeight)
        let previewComposer: CGRect? = composer.isHidden ? nil : composer.frame
        if deviceMiniPlayerShown {
            deviceMiniPlayer.frame = canvasLayout?.device == true ? canvasLayout!.result.frame!.offsetBy(dx: canvas.minX, dy: canvas.minY)
                : BrowserMiniPlayerView.frame(size: deviceMiniPlayerSize, origin: deviceMiniPlayerOrigin, container: canvas,
                                              composer: previewComposer, details: previewDetails)
            deviceMiniPlayer.layer?.zPosition = 2
        }
        if miniPlayerShown {
            let size = miniPlayerSize ?? BrowserMiniPlayerView.size(source: miniPlayerSource)
            miniPlayer.frame = canvasLayout?.device == false ? canvasLayout!.result.frame!.offsetBy(dx: canvas.minX, dy: canvas.minY)
                : BrowserMiniPlayerView.frame(size: size, origin: miniPlayerOrigin, container: canvas,
                                              composer: previewComposer, details: previewDetails)
            miniPlayer.isHidden = chat < PreviewMiniPlayerLayout.minSize.width + 24
            miniPlayer.layer?.zPosition = 2
        }
        // `mx-auto w-fit max-w-[min(48rem,calc(100%-2rem))] pt-3` in the chat column.
        // Each banner has its own `pt-3` in a `flex-col`.
        var bannerTop = chatTop + 12
        // Redesign's banners stay inside a reading column narrower than T3's 48rem.
        let bannerMax = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? min(768, ThreadChatWidth.current(dither: true)) : 768
        for banner in [providerBanner, errorBanner] where !banner.isHidden {
            let w = banner.fittingWidth(max: max(0, min(bannerMax, chat - 32)))
            let h = banner.height(forWidth: w)
            banner.frame = NSRect(x: ((chat - w) / 2).rounded(), y: bannerTop, width: w, height: h)
            bannerTop = banner.frame.maxY + 12
        }
        if let content = window?.contentView {
            toasts.frame = convert(ToastViewport.frame(in: content.bounds, dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark)), from: content)
        } else {
            toasts.frame = ToastViewport.frame(in: bounds, dither: ThemeRuntime.isDither(dark: effectiveAppearance.isDark))
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Above the rows, under the header (zPosition 1). The last 6px column (the scrollbar) stays unfaded.
        let band = chatTop + Self.fadeOverhang
        fade.frame = CGRect(x: 0, y: 0, width: max(0, chat - 6), height: band)
        let standard = ThreadDesign.uses3814(dark: effectiveAppearance.isDark)
        // index.css:469-505: the scroller's first 24pt plus the 1px overlap.
        defaultFade.frame = CGRect(x: 0, y: chatTop, width: max(0, chat - 6), height: 25)
        defaultFade.isHidden = !standard
        updateFadeColors()
        fade.zPosition = 1
        header.layer?.zPosition = 2
        // Redesign's rows draw at full strength to the window's top and behind the composer (the user, 2026-11-22),
        // with no mask on the timeline: one rendered all of it offscreen on every scrolled frame, about 12 MB a
        // frame at 2x. `headerShade` covers only the top few points.
        fade.isHidden = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) || standard
        errorBanner.layer?.zPosition = 2
        providerBanner.layer?.zPosition = 2
        toasts.layer?.zPosition = 3
        CATransaction.commit()
    }
}


/// Existing notice controls as quiet timeline lines; Redesign keeps its own composer attachments.
private final class ThreadNowFooterView: DSView {
    let sync = ComposerNoticeBannerView()
    private var rows: [String: ComposerNoticeBannerView] = [:]
    private var order: [String] = []
    private var details: BackgroundWorkDetailsBody?
    private var detailsHeight: CGFloat = 0
    func update(_ sources: [(String, ComposerNoticeBannerView)], details: BackgroundWorkDetailsBody? = nil, detailsHeight: CGFloat = 0) {
        if details !== self.details {
            // A task changing rebuilds the open details, so only opening them fades.
            let opens = self.details == nil
            self.details?.removeFromSuperview()
            self.details = details
            if let details {
                addSubview(details)
                // ponytail: fades in at full height, T3 also grows it (BackgroundWorkDetails.tsx:266 at 6360); animate the footer height if it reads as a jump.
                if opens, !Motion.reduced {
                    details.alphaValue = 0
                    NSAnimationContext.runAnimationGroup {
                        $0.duration = 0.2
                        $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        details.animator().alphaValue = 1
                    }
                }
            }
        }
        self.detailsHeight = details == nil ? 0 : detailsHeight
        let ids = sources.map(\.0)
        for id in order where !ids.contains(id) { rows.removeValue(forKey: id)?.removeFromSuperview() }
        order = ids
        for (id, source) in sources {
            guard let content = source.content else { continue }
            let row = rows[id] ?? ComposerNoticeBannerView()
            row.quietTimelineLine = true
            row.placement = .floating
            row.apply(content)
            row.disabledActions = source.disabledActions
            row.onAction = source.onAction
            row.onLink = source.onLink
            if rows[id] == nil { rows[id] = row; addSubview(row) }
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for id in order {
            rows[id]?.frame = NSRect(x: 0, y: y, width: bounds.width, height: 28)
            y += 28
            if id == "work", let details {
                details.frame = NSRect(x: 0, y: y, width: bounds.width, height: detailsHeight)
                y += detailsHeight
            }
        }
    }
}
