import AppKit
import QuartzCore
import DesignSystem

/// T3's `SidebarUpdatePill` (sidebar/SidebarUpdatePill.tsx:115-419): the 32px round update button at the
/// end of the sidebar utility row, with `DesktopUpdateStatusIcon` (sidebar/DesktopUpdateStatusIcon.tsx)
/// inside. Its tooltip is the state's description; on the nightly track with release notes the notes
/// popover takes the tooltip's place (:159-162, 362-415). The app owns the update state and the actions.
public final class SidebarUpdatePillView: ControlView {
    /// The icon `resolveSidebarUpdatePresentation` picks (SidebarUpdatePill.tsx:64-89).
    enum IconStatus: Equatable { case idle, checking, available, downloading, downloaded, everything }

    /// Nil until the app has read the updater's state (`useDesktopUpdateState`).
    public var update: DesktopUpdateState? { didSet { if update != oldValue { stateChanged(from: oldValue) } } }
    /// Set by the app while a check, download or install it started is running (`isActionPending`).
    public var isActionPending = false { didSet { if isActionPending != oldValue { refresh() } } }
    public var onCheck: (() -> Void)?
    public var onDownload: (() -> Void)?
    public var onInstall: (() -> Void)?
    /// A release link in the notes popover (`openDesktopUpdateReleaseNotes`).
    public var onOpenURL: ((String) -> Void)?
    /// Servers or providers wait: the click offers the full update pass (`hasUpdates`, useUpdateEverything.ts).
    private(set) var everythingSummary: String? { didSet { if everythingSummary != oldValue { refresh() } } }
    private(set) var serverUpdateNotice: String?
    public var hasRemoteUpdates: Bool { everythingSummary != nil || serverUpdateNotice != nil }
    public var onShowServerUpdates: (() -> Void)?
    public func setEverything(summary: String?, pending: UpdateEverythingLogic.Pending, serverNotice: String? = nil) {
        let changed = serverUpdateNotice != serverNotice
        serverUpdateNotice = serverNotice
        everythingSummary = pending.servers + pending.providers > 0 ? summary : nil
        if changed { refresh() }
    }
    /// A running pass: its tooltip lines (`useUpdateRunTooltip`) and whether this app installs last.
    public var run: (tooltip: String, installsLocal: Bool)? { didSet { if run?.tooltip != oldValue?.tooltip || run?.installsLocal != oldValue?.installsLocal { refresh() } } }
    public var onEverything: (() -> Void)?

    /// The pass as a capsule (`SidebarUpdateCapsule`), nil while no pass shows. The sidebar sizes the pill to
    /// `capsuleWidth(available:)` while it is set.
    public var capsule: SidebarUpdateCapsule? { didSet { if capsule != oldValue { capsuleChanged(from: oldValue) } } }
    /// Later, Retry or Dismiss, from the capsule's link or its popover.
    public var onCapsuleAction: ((SidebarUpdateCapsule.Action) -> Void)?
    /// The popover's ghost Dismiss beside Retry.
    public var onCapsuleDismiss: (() -> Void)?
    /// The popover's Restart to update, once this app's download waits.
    public var onCapsuleRestart: (() -> Void)?
    /// The capsule grew or shrank: the sidebar lays the row out again.
    public var onCapsuleLayoutChange: (() -> Void)?
    let capsuleFill = CAShapeLayer()
    let capsuleHover = CAShapeLayer()
    let capsuleRing = CAShapeLayer()
    let capsuleLabel = LabelView("", font: DSFont.ui(12))
    let capsuleLink = SidebarUpdateCapsuleLink()
    /// Redesign's status glyph before a failed or slow pass's label, the only other place the status color goes.
    let capsuleFailedGlyph = IconView(name: .circleAlert, size: 14)
    let capsuleSlowGlyph = IconView(name: .clock, size: 14)
    let countdownLabel = LabelView("", font: DSFont.ui(12, weight: .medium).monospacedDigits)
    let countdownRing = CAShapeLayer()
    var capsulePopup: OpenPopup?
    /// The capsule's drawn width, to animate from.
    var drawnCapsuleWidth: CGFloat?
    var labelShown = false

    /// Covers the app, server and provider checks together.
    public var isCheckingForUpdates = false { didSet { if isCheckingForUpdates != oldValue { refresh() } } }
    private var shownIcon: IconStatus?
    private let decoration = BoxDecorationLayer()
    let iconBox = DSView()
    private var glyph: IconView?
    private var spinner: SpinnerView?
    let ringTrack = CAShapeLayer()
    let ringArc = CAShapeLayer()
    private let dotRing = CALayer()
    private let dot = CALayer()
    private let badge = CALayer()
    private let badgeFill = CALayer()
    private var badgeCheck: IconView?
    private lazy var tooltip = TooltipController.attach(to: self, text: "")
    private var hoverWork: DispatchWorkItem?
    private var notesPopup: OpenPopup?
    private var pointerInNotes = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        decoration.host = self
        layer?.addSublayer(decoration)
        layer?.masksToBounds = false
        scalesWhenPressed = false
        transitions = .colors // `transition-colors`
        iconBox.layer?.masksToBounds = false
        addSubview(iconBox)
        for l in [ringTrack, ringArc] {
            l.fillColor = nil
            l.lineWidth = 1.5
            l.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(l)
        }
        ringArc.lineCap = .round
        ringArc.strokeEnd = 0
        for l in [dotRing, dot, badge, badgeFill] {
            l.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            iconBox.layer?.addSublayer(l)
        }
        for l in [capsuleFill, capsuleHover, capsuleRing, countdownRing] {
            l.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "frame": NSNull(),
                         "bounds": NSNull(), "position": NSNull()]
            l.isHidden = true
            layer?.insertSublayer(l, at: 0)
        }
        capsuleRing.fillColor = nil
        capsuleRing.lineWidth = 1
        countdownRing.fillColor = nil
        countdownRing.lineWidth = 1
        // Fill under hover under the ring, all under the icon.
        layer?.insertSublayer(capsuleRing, at: 0)
        layer?.insertSublayer(capsuleHover, at: 0)
        layer?.insertSublayer(capsuleFill, at: 0)
        capsuleLabel.lineHeight = 16
        countdownLabel.lineHeight = 16
        countdownLabel.alignment = .center
        for v in [capsuleLabel, countdownLabel, capsuleFailedGlyph, capsuleSlowGlyph] as [NSView] { v.isHidden = true; addSubview(v) }
        capsuleLink.isHidden = true
        capsuleLink.onPress = { [weak self] in self?.runCapsuleAction() }
        addSubview(capsuleLink)
        setAccessibilityRole(.button)
        refresh()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 32) }

    // MARK: Presentation (SidebarUpdatePill.tsx:134-162)

    var buttonAction: DesktopUpdateLogic.ButtonAction { update.map(DesktopUpdateLogic.buttonAction) ?? .none }
    private var isDownloading: Bool { update?.status == .downloading }
    /// `shouldShowDesktopUpdateCheckIcon` (DesktopUpdateStatusIcon.tsx:20-30).
    var showCheckIcon: Bool { isCheckingForUpdates || update?.status == .checking }
    /// `runsEverything`: remote work waits and this app isn't downloading.
    var showsEverything: Bool { everythingSummary != nil && !isDownloading }
    var showsServerNotice: Bool { serverUpdateNotice != nil && !showsEverything && buttonAction == .none && !isDownloading }
    var showUpdateDetails: Bool { showsServerNotice || buttonAction != .none || showsEverything || run != nil || isDownloading }
    /// `resolveSidebarUpdatePresentation` (SidebarUpdatePill.tsx:87-118 at 3105).
    var iconStatus: IconStatus {
        if showCheckIcon { return .checking }
        if isDownloading { return .downloading }
        if let run { return run.installsLocal && buttonAction == .install ? .downloaded : .everything }
        if showsEverything { return .everything }
        if buttonAction == .install { return .downloaded }
        return buttonAction == .download ? .available : showsServerNotice ? .everything : .idle
    }
    private var showUpdateIconState: Bool { showUpdateDetails && !showCheckIcon }
    var tooltipText: String {
        if showCheckIcon { return "Checking for updates…" }
        if let run { return run.tooltip }
        if showsEverything, let everythingSummary { return everythingSummary }
        if showsServerNotice, let serverUpdateNotice { return serverUpdateNotice }
        if showUpdateDetails { return update.map(DesktopUpdateLogic.buttonTooltip) ?? "Update available" }
        return "Check for updates"
    }
    private var disabled: Bool {
        if showCheckIcon { return true }
        if showsEverything || showsServerNotice { return false }
        return showUpdateDetails ? DesktopUpdateLogic.isButtonDisabled(update) : onCheck == nil && !DesktopUpdateLogic.canCheck(update)
    }
    var isInteractionDisabled: Bool { disabled || isActionPending || run != nil }
    /// During a run the tooltip shows its progress instead of release notes.
    var showsReleaseNotes: Bool { !showCheckIcon && run == nil && capsule == nil && DesktopUpdateLogic.showsReleaseNotesPopover(showUpdateDetails: showUpdateDetails, update) }

    private func stateChanged(from old: DesktopUpdateState?) {
        refresh()
    }

    func refresh() {
        let status = iconStatus
        if status != shownIcon { rebuildIcon(status) }
        updateProgress(animated: true)
        let text = tooltipText
        // `<Tooltip disabled={showReleaseNotesPopover}>`: an empty text never opens.
        // The capsule has no tooltip: its label and popover say it (SidebarUpdateCapsule.tsx:133-145).
        tooltip.text = showsReleaseNotes || capsule != nil ? "" : text
        tooltip.variant = showUpdateDetails ? .glass : .default
        setAccessibilityLabel(capsule?.accessibilityLabel ?? text)
        setAccessibilityEnabled(capsule != nil || !isInteractionDisabled)
        if showsReleaseNotes {
            tooltip.hide()
        } else {
            closeNotes()
        }
        if let open = notesPopup, let notes = open.content as? SidebarUpdateReleaseNotesView, let update {
            notes.configure(update, tooltip: text)
            window.map { PopupHost.host(for: $0).reposition(open) }
        }
        window?.invalidateCursorRects(for: self)
        restyle()
    }

    // MARK: Look

    public override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        restyle()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        decoration.setNeedsDisplay()
        restyle()
    }

    func restyle() {
        var box = BoxStyle()
        box.radius = 16
        box.border = nil
        let enabled = !isInteractionDisabled
        let fg = Themed.color(\.contrastSidebarForeground, sidebar: true)
        var color = Themed.color(\.sidebarIconColor, sidebar: true)
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) {
            // Dither: a quiet control inside the account row, filled only under the pointer (the user, 2026-10-22),
            // on the control radius like its neighbours. Nesting it in the row's 8 at 8 in floored it at 2, near square.
            box.radius = RedesignTokens.Radius.control
            if enabled, state.hovered || state.active { box.fill = Themed.color(\.sidebarRowActive, sidebar: true) }
            if showUpdateIconState || enabled && state.hovered { color = fg }
        } else if showUpdateIconState {
            box.fill = Themed.color(\.sidebarControlSurface, sidebar: true)
            color = fg
            if enabled, state.hovered { box.fill = Themed.color(\.sidebarRowHover, sidebar: true) }
        } else if enabled, state.hovered {
            box.fill = Themed.color(\.sidebarRowHover, sidebar: true)
            color = fg
        }
        if state.focusVisible { box.shadows = [BoxShadow(spread: 2, color: Themed.color(\.ring))] }
        if capsule != nil {
            // The capsule's own shapes draw the surface, so it can grow without stretching a drawn box.
            box.fill = nil
            color = fg
            restyleCapsule()
        }
        decoration.boxStyle = box
        alphaValue = disabled && !showUpdateIconState && capsule == nil ? 0.6 : 1
        glyph?.strokeColor = color
        spinner?.color = color
        let cg = color.cgColor(in: self)
        ringTrack.strokeColor = cg.copy(alpha: cg.alpha * 0.22)
        ringArc.strokeColor = cg
        dot.backgroundColor = cg
        dotRing.backgroundColor = Themed.color(\.sidebarControlSurface, sidebar: true).cgColor(in: self)
        badge.backgroundColor = Themed.color(\.background).cgColor(in: self)
        badgeFill.backgroundColor = Themed.color(\.contrastForeground).cgColor(in: self)
        badgeCheck?.strokeColor = Themed.color(\.background)
    }

    public override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        // `justify-end`: the icon keeps the capsule's right end while it grows or shrinks.
        let iconSide = min(bounds.width, bounds.height)
        let iconArea = NSRect(x: bounds.width - iconSide, y: 0, width: iconSide, height: bounds.height)
        iconBox.frame = NSRect(x: iconArea.midX - 8, y: (bounds.height - 16) / 2, width: 16, height: 16)
        glyph?.frame = iconBox.bounds
        spinner?.frame = iconBox.bounds
        // The ring: a 32px SVG, r 14, turned -90deg so it starts at the top and runs clockwise.
        let ring = CGMutablePath()
        ring.addArc(center: CGPoint(x: iconArea.midX, y: iconArea.midY), radius: 14, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for l in [ringTrack, ringArc] { l.frame = bounds; l.path = ring }
        // iconBox is flipped like every DSView: y runs down, as in CSS.
        dotRing.frame = CGRect(x: 10, y: -4, width: 10, height: 10); dotRing.cornerRadius = 5      // ring-2 around a size-1.5 dot
        dot.frame = CGRect(x: 12, y: -2, width: 6, height: 6); dot.cornerRadius = 3                // -top-0.5 -right-0.5
        badge.frame = CGRect(x: 8, y: 8, width: 14, height: 14); badge.cornerRadius = 7            // ring-2 ring-background
        badgeFill.frame = CGRect(x: 10, y: 10, width: 10, height: 10); badgeFill.cornerRadius = 5  // -right-1 -bottom-1 size-2.5
        badgeCheck?.frame = NSRect(x: 11, y: 11, width: 8, height: 8)
        layoutCapsule(iconArea: iconArea)
    }

    /// `DesktopUpdateStatusIcon` (DesktopUpdateStatusIcon.tsx:102-126). T3 remounts it on a status change.
    private func rebuildIcon(_ status: IconStatus) {
        shownIcon = status
        glyph?.removeFromSuperview()
        glyph = nil
        spinner?.removeFromSuperview()
        spinner = nil
        let name: IconName = switch status {
        case .idle, .checking: .refreshCw
        case .available, .downloading: .download
        case .downloaded: .rotateCw
        // Matches the server update icon in Connections; the download arrow stays for this app's own file.
        case .everything: .circleArrowUp
        }
        if status == .checking {
            let s = SpinnerView(size: .md)
            iconBox.addSubview(s, positioned: .below, relativeTo: nil)
            spinner = s
        } else {
            let g = IconView(name: name, size: 16)
            iconBox.addSubview(g, positioned: .below, relativeTo: nil)
            glyph = g
        }
        dotRing.isHidden = status != .available
        dot.isHidden = status != .available
        badge.isHidden = status != .downloaded
        badgeFill.isHidden = status != .downloaded
        badgeCheck?.removeFromSuperview()
        badgeCheck = nil
        if status == .downloaded {
            let check = IconView(name: .check, size: 8)
            check.strokeWidth = 3
            iconBox.addSubview(check)
            badgeCheck = check
        }
        ringTrack.isHidden = status != .downloading
        ringArc.isHidden = status != .downloading
        updateProgress(animated: false)
        needsLayout = true
        layoutSubtreeIfNeeded()
        restyle()
    }

    /// The progress arc: `stroke-dashoffset` with `transition-[stroke-dashoffset] duration-300 ease-out`.
    private func updateProgress(animated: Bool) {
        let percent = min(100, max(0, update?.downloadPercent ?? 0))
        let end = CGFloat(percent / 100)
        guard ringArc.strokeEnd != end else { return }
        if animated, !ringArc.isHidden, window != nil, !Motion.reduced {
            let a = CABasicAnimation(keyPath: "strokeEnd")
            a.fromValue = ringArc.presentation()?.strokeEnd ?? ringArc.strokeEnd
            a.toValue = end
            a.duration = 0.3
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
            ringArc.add(a, forKey: "progress")
        }
        ringArc.strokeEnd = end
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closeNotes(); closeCapsulePopover() } else { refresh() }
    }

    // MARK: Action (SidebarUpdatePill.tsx:176-289)

    public override func performAction() {
        if capsule != nil { toggleCapsulePopover(); return }
        guard !isInteractionDisabled else { return }
        if showsEverything { onEverything?(); return }
        if showsServerNotice { onShowServerUpdates?(); return }
        guard update != nil else { return }
        switch buttonAction {
        case .download: onDownload?()
        case .install: onInstall?()
        case .none:
            onCheck?()
        }
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: capsule == nil && isInteractionDisabled ? .operationNotAllowed : .pointingHand)
    }

    // MARK: Release notes popover (openOnHover, closeDelay 150, side top, center; :352-415)

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard showsReleaseNotes else { return }
        hoverWork?.cancel()
        let instant = notesPopup != nil
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.openNotes() } }
        hoverWork = work
        // base-ui's hover trigger waits 300ms before opening a popover.
        if instant { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoverWork?.cancel()
        scheduleNotesClose()
    }

    private func scheduleNotesClose() {
        guard notesPopup != nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.closeNotesUnlessHovered() } }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func closeNotesUnlessHovered() {
        guard !pointerInNotes, let window else { return }
        if bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { return }
        closeNotes()
    }

    func openNotes() {
        guard notesPopup == nil, showsReleaseNotes, let update, let host = popupHost else { return }
        let notes = SidebarUpdateReleaseNotesView()
        notes.configure(update, tooltip: tooltipText)
        notes.onOpenURL = { [weak self] url in self?.onOpenURL?(url) }
        notes.onPointerInside = { [weak self] inside in
            self?.pointerInNotes = inside
            if !inside { self?.scheduleNotesClose() } else { self?.hoverWork?.cancel() }
        }
        notesPopup = host.open(notes, trigger: self, placement: .tooltip, motion: .popover,
                               pressesTrigger: false, returnsFocus: false, passive: true)
        // The trigger is the update action, so its presses must not also close the popover (:46-52).
        notesPopup?.keepsOpenOnTriggerPress = true
        notesPopup?.onClose = { [weak self] in self?.notesPopup = nil; self?.pointerInNotes = false }
    }

    func closeNotes() {
        hoverWork?.cancel()
        guard let open = notesPopup, let window else { notesPopup = nil; return }
        PopupHost.host(for: window).close(open, returnFocus: false)
        notesPopup = nil
    }

    /// The open notes, for tests.
    var notesView: SidebarUpdateReleaseNotesView? { notesPopup?.content as? SidebarUpdateReleaseNotesView }
}
