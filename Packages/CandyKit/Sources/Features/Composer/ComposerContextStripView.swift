import AppKit
import DesignSystem

/// One machine a new thread can run on (`EnvironmentOption`, BranchToolbar.logic.ts:17-24).
public struct RunOnOption: Equatable, Sendable {
    public var environmentId: String
    public var label: String
    public var machine: String
    /// Pinned machines list first (useLogicalProjectEnvironments.ts at 6360).
    public var pinned: Bool
    public init(environmentId: String, label: String, machine: String, pinned: Bool = false) {
        self.environmentId = environmentId
        self.label = label
        self.machine = machine
        self.pinned = pinned
    }

    /// `useLogicalProjectEnvironments`' order: pinned, then this machine, then by label and id.
    public static func ordered(_ options: [RunOnOption], primaryId: String?) -> [RunOnOption] {
        options.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            let ap = a.environmentId == primaryId, bp = b.environmentId == primaryId
            if ap != bp { return ap }
            let byLabel = a.label.localizedCompare(b.label)
            return byLabel != .orderedSame ? byLabel == .orderedAscending : a.environmentId < b.environmentId
        }
    }
}

/// The context strip under the draft composer (`ComposerSurface.ContextStrip`, ComposerSurface.tsx:104-117).
/// In a Git project it holds the run context (machine and workspace mode) and the branch. In the default themes,
/// below a 576pt composer (`@xl/composer-surface`, #27114) the branch follows the run context
/// (`RunContextSelector`); from 576pt the machine (`BranchToolbarEnvironmentSelector`), a separator and the
/// workspace (`BranchToolbarEnvModeSelector`) sit left and the branch at the end (BranchToolbar.tsx:774-850 at
/// 4928). Elsewhere only the "Run on" control. The strip is inset 22 per side,
/// starts 16 above the composer's bottom (`-mt-4`) and shows 32 below it (`pt-5`, a 24 row, `pb-1`).
/// Its top 16 sit under the composer and are masked off (`mask-b-from-4`); below that it continues the
/// composer's glass, outline (`rounded-b-2xl`) and, in dark, the 10px seam shade (`composer-seam-below`).
public final class ComposerContextStripView: DSView {
    public static let height: CGFloat = 48, overlap: CGFloat = 16, inset: CGFloat = 22

    public let permissions = ComposerContextControl()
    public var showsPermissions = false { didSet { permissions.isHidden = !showsPermissions; needsLayout = true } }

    public let runOn = RunOnControl().menuTrigger()
    /// `RunContextSelector` in the composer.
    public let runContext = ComposerContextControl().menuTrigger()
    /// `BranchToolbarBranchSelector` in the composer.
    public let branch = ComposerContextControl()
    /// `WorktreeRepositoriesControl`: which tracked repositories a new worktree takes, between the run context and the branch.
    public let repositories = ComposerContextControl().menuTrigger()
    public var showsRepositories = false { didSet { if showsRepositories != oldValue { updateVisibility(); needsLayout = true } } }
    /// The thread's pull requests and linked issues, before the branch. Hidden while the badge is nil.
    public let pullRequestBadge = PullRequestBadgeView()
    let issueBadge = SidebarIssueBadgeView()
    public private(set) lazy var pullRequestChip = ComposerLinkChip(pullRequestBadge) { [unowned self] in pullRequestBadge.preferredWidth }
    public private(set) lazy var issueChip = ComposerLinkChip(issueBadge) { [unowned self] in issueBadge.preferredWidth }
    /// The chips' clicks: the pull request (or the list), a mini list row's URL, and the linked items tab.
    public var onPullRequest: (() -> Void)?
    public var onPullRequestURL: ((String) -> Void)?
    public var onIssues: (() -> Void)?
    private func wireLinks() {
        pullRequestBadge.onClick = { [weak self] in self?.onPullRequest?() }
        pullRequestChip.action = { [weak self] in self?.onPullRequest?() }
        pullRequestBadge.onOpenURL = { [weak self] url in self?.onPullRequestURL?(url) }
        issueBadge.action = { [weak self] in self?.onIssues?() }
        issueChip.action = { [weak self] in self?.onIssues?() }
    }
    public func setLinks(pullRequest: SidebarPullRequestBadge?, issues: SidebarIssueBadge?) {
        guard pullRequest != pullRequestBadge.badge || issues != issueBadge.badge else { return }
        pullRequestBadge.badge = pullRequest
        issueBadge.badge = issues
        pullRequestChip.invalidateIntrinsicContentSize()
        issueChip.invalidateIntrinsicContentSize()
        updateVisibility()
        needsLayout = true
    }
    private var linkChips: [NSView] { [pullRequestBadge.badge == nil ? nil : pullRequestChip, issueBadge.badge == nil ? nil : issueChip].compactMap { $0 } }
    /// The Git controls in order: the run context, the repositories when shown, the branch.
    private var gitControls: [ComposerContextControl] { showsRepositories ? [runContext, repositories, branch] : [runContext, branch] }
    /// `showGitControls`: the run context and the branch replace "Run on".
    public var showsGitControls = false {
        didSet {
            guard showsGitControls != oldValue else { return }
            updateVisibility()
            needsLayout = true
        }
    }
    /// `@xl/composer-surface`: the composer (the strip plus its insets) is at least 576 wide.
    public static let wideComposerWidth: CGFloat = 576
    /// The wide Git layout is showing; the host labels `runContext` as the workspace alone then.
    public private(set) var isWide = false
    /// `showEnvironmentIndicator`: in the wide Git layout "Run on" shows before the workspace, after a separator.
    public var showsEnvironment = false { didSet { if showsEnvironment != oldValue { updateVisibility(); needsLayout = true } } }
    /// Called when the strip switches between the narrow and wide Git layouts.
    public var onWideChange: (() -> Void)?
    /// `<Separator orientation="vertical" className="mx-0.5 h-3.5!">` between the machine and the workspace.
    private let separator = SeparatorView(.vertical)
    /// Redesign: the strip is a row of floating pills over the composer instead of a tray under it. The host sets it.
    public var floatsAsPills = false {
        didSet {
            guard floatsAsPills != oldValue else { return }
            for c in [runOn, runContext, repositories, branch] as [ComposerContextControl] { c.pillSized = floatsAsPills }
            updateVisibility()
            needsLayout = true; needsDisplay = true
        }
    }
    /// One pill under each shown control, built the first time the strip floats.
    private var pills: [DitherPillSurface] = []
    private let clip = DSView()
    private let blur = BackdropBlurView()
    private let surface = DSView()
    private let seam = CAGradientLayer()
    private let tint = CALayer()
    /// `data-compact` (BranchToolbar.tsx:432-600, 760): the labels collapse to icons when the controls'
    /// natural widths no longer fit, with 16pt of hysteresis before they come back.
    public private(set) var labelsCompact = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clip.clipsToBounds = true
        addSubview(clip)
        blur.cornerRadius = 16
        clip.addSubview(blur)
        surface.layer?.cornerRadius = 16
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.addSublayer(tint)
        surface.layer?.addSublayer(seam)
        clip.addSubview(surface)
        addSubview(runOn)
        addSubview(permissions)
        permissions.isHidden = true
        permissions.interactive = true
        permissions.setAccessibilityLabel("Permissions")
        runContext.setAccessibilityLabel("Workspace")
        runContext.shortcutCommand = "composer.workspace"
        runOn.shortcutCommand = "composer.host"
        runContext.plainChevron = true
        branch.plainChevron = true
        branch.glyphs = [IconName.gitBranch.definition]
        branch.glyphAlpha = 0.7
        branch.middleTruncates = true
        branch.setAccessibilityLabel("Branch")
        repositories.plainChevron = true
        repositories.glyphs = [IconName.folderGit.definition]
        repositories.setAccessibilityLabel("Repositories in the new worktree")
        for c in [runContext, repositories, branch] { c.isHidden = true; addSubview(c) }
        separator.isHidden = true
        addSubview(separator)
        for chip in [pullRequestChip, issueChip] { chip.isHidden = true; addSubview(chip) }
        issueBadge.maxTextWidth = 112 - 16 - 14
        wireLinks()
        for c in [runOn, runContext, repositories, branch] as [ComposerContextControl] { c.onSizeChange = { [weak self] in self?.needsLayout = true } }
    }

    /// The wide Git layout applies: wide, not floating as pills, not the 3814 design.
    public var wideGit: Bool { showsGitControls && isWide && !floatsAsPills && ComposerDesign.uses3814(dark: effectiveAppearance.isDark) }

    private func updateVisibility() {
        runOn.isHidden = showsGitControls && !(wideGit && showsEnvironment)
        runContext.isHidden = !showsGitControls
        repositories.isHidden = !(showsGitControls && showsRepositories)
        branch.isHidden = !showsGitControls
        pullRequestChip.isHidden = !(showsGitControls && pullRequestBadge.badge != nil)
        issueChip.isHidden = !(showsGitControls && issueBadge.badge != nil)
        separator.isHidden = !(wideGit && showsEnvironment)
    }

    public override func updateLayer() {
        let dark = effectiveAppearance.isDark
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Dither (after Capy's machine and worktree row): the controls sit plain under the composer, no strip card.
        let capy = ThemeRuntime.isDither(dark: dark)
        // The default themes' row is page-coloured glass with no outline, so chat text scrolling behind it stays hidden
        // (`surface-glass`, ComposerSurface.tsx:71-77 at 4928, #34846).
        let pageGlass = ComposerDesign.uses3814(dark: dark) && !floatsAsPills
        surface.layer?.backgroundColor = pageGlass ? Themed.color(\.background, 0.8).cgColor(in: self)
            : Themed.color(light: \.card, 0.8, dark: \.surfaceRaised, 0.8).cgColor(in: self)
        surface.isHidden = capy || floatsAsPills
        blur.isHidden = capy || floatsAsPills
        surface.layer?.cornerRadius = pageGlass ? 0 : 16
        blur.cornerRadius = pageGlass ? 0 : 16
        surface.layer?.borderWidth = pageGlass ? 0 : 1
        surface.layer?.borderColor = (dark ? Themed.white(0.07) : Themed.black(0.08)).cgColor
        // Dark only: rgb(0 0 0 / 18%) at the seam fading out over 10px, over a 1% white fill.
        seam.isHidden = !dark || pageGlass
        tint.isHidden = !dark || pageGlass
        seam.colors = [Themed.black(0.18).cgColor, Themed.black(0).cgColor]
        tint.backgroundColor = Themed.white(0.01).cgColor
        CATransaction.commit()
        updateVisibility()
    }

    public override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        clip.frame = NSRect(x: 0, y: Self.overlap, width: w, height: max(0, h - Self.overlap))
        // The whole strip box, so the rounded top corners fall in the masked band.
        surface.frame = NSRect(x: 0, y: -Self.overlap, width: w, height: h)
        blur.frame = surface.frame
        CATransaction.begin(); CATransaction.setDisableActions(true)
        tint.frame = surface.bounds
        seam.frame = CGRect(x: 0, y: Self.overlap, width: w, height: 10)
        seam.startPoint = CGPoint(x: 0.5, y: surface.isFlipped ? 0 : 1)
        seam.endPoint = CGPoint(x: 0.5, y: surface.isFlipped ? 1 : 0)
        CATransaction.commit()
        // The default themes' strip is as wide as the composer (ThreadPanelView sets no inset for them).
        let wide = w >= Self.wideComposerWidth
        if wide != isWide {
            isWide = wide
            updateVisibility()
            onWideChange?()
        }
        if updateCompact(width: w) { return }
        let frames = controlFrames(width: w)
        for (control, frame) in frames { control.frame = frame }
        guard floatsAsPills || !pills.isEmpty else { return }
        while pills.count < frames.count {
            let pill = DitherPillSurface()
            addSubview(pill, positioned: .below, relativeTo: runOn)
            pills.append(pill)
        }
        for (i, pill) in pills.enumerated() {
            pill.isHidden = !floatsAsPills || i >= frames.count
            if !pill.isHidden { pill.frame = frames[i].1.insetBy(dx: -4, dy: -2) }
        }
    }

    /// `ps-1 pe-2 pt-5`: the 24px row starts 20 down.
    private func controlFrames(width w: CGFloat) -> [(NSView, NSRect)] {
        // The linked items chips sit right before the branch (`gap-1` inside the branch selector's wrapper).
        let flow: [NSView] = showsGitControls ? gitControls.dropLast().map { $0 as NSView } + linkChips + [branch] : [runOn]
        let chips = showsGitControls ? linkChips : []
        let chipsWidth = chips.reduce(0) { $0 + $1.intrinsicContentSize.width + 4 }
        if floatsAsPills {
            // Left to right in `DitherPill.height` pills, the 24pt control 4 in from each side and 2 from top and bottom.
            var x: CGFloat = 4
            return flow.map { control in
                let width = min(control.intrinsicContentSize.width, max(0, w - x - 4))
                defer { x += width + 8 + DitherPill.spacing }
                return (control, NSRect(x: x, y: ((bounds.height - 24) / 2).rounded(), width: width, height: 24))
            }
        }
        if ComposerDesign.uses3814(dark: effectiveAppearance.isDark) {
            var x: CGFloat = 8
            var result: [(NSView, NSRect)] = []
            let trailing = showsPermissions ? permissions.intrinsicContentSize.width + 8 : 0
            if wideGit {
                // The controls host (`flex-1`, `gap-1`): machine, a 14pt separator 2 in from each side, workspace;
                // the branch takes its width before the permissions (`ml-auto`), and the host gives way first.
                let right = min(branch.intrinsicContentSize.width, max(0, w - 16 - trailing - chipsWidth))
                let room = max(0, w - 16 - trailing - right - chipsWidth - 8)
                if showsEnvironment {
                    let width = min(runOn.intrinsicContentSize.width, room)
                    result.append((runOn, NSRect(x: x, y: 8, width: width, height: 24)))
                    x += width + 4 + 2
                    separator.frame = NSRect(x: x, y: 13, width: 1, height: 14)
                    x += 1 + 2 + 4
                }
                let context = min(runContext.intrinsicContentSize.width, max(0, 8 + room - x))
                result.append((runContext, NSRect(x: x, y: 8, width: context, height: 24)))
                if showsRepositories {
                    x += context + 4
                    result.append((repositories, NSRect(x: x, y: 8, width: min(repositories.intrinsicContentSize.width, max(0, 8 + room - x)), height: 24)))
                }
                var cx = w - 8 - trailing - right - chipsWidth
                for chip in chips { let cw = chip.intrinsicContentSize.width; result.append((chip, NSRect(x: cx, y: 8, width: cw, height: 24))); cx += cw + 4 }
                result.append((branch, NSRect(x: w - 8 - trailing - right, y: 8, width: right, height: 24)))
            } else {
                for control in flow {
                    let width = min(control.intrinsicContentSize.width, max(0, w - 16 - x - trailing))
                    result.append((control, NSRect(x: x, y: 8, width: width, height: 24)))
                    x += width + 8
                }
            }
            if showsPermissions { let width = permissions.intrinsicContentSize.width; result.append((permissions, NSRect(x: w - 8 - width, y: 8, width: width, height: 24))) }
            return result
        }
        guard showsGitControls else {
            let size = runOn.intrinsicContentSize
            return [(runOn, NSRect(x: 4, y: 20, width: min(size.width, max(0, w - 12)), height: size.height))]
        }
        // `gap-1`: the run context takes at most 48% (`max-w-[48%]`), the empty controls host flexes, and the
        // branch sits at the end (`justify-end`), giving way first.
        let inner = max(0, w - 12)
        let left = min(runContext.intrinsicContentSize.width, (inner * 0.48).rounded(.down))
        let middle = showsRepositories ? min(repositories.intrinsicContentSize.width, max(0, inner - left - 8)) : 0
        let right = min(branch.intrinsicContentSize.width, max(0, inner - left - 8 - (showsRepositories ? middle + 4 : 0) - chipsWidth))
        var frames: [(NSView, NSRect)] = [(runContext, NSRect(x: 4, y: 20, width: left, height: 24))]
        if showsRepositories { frames.append((repositories, NSRect(x: 4 + left + 4, y: 20, width: middle, height: 24))) }
        var cx = w - 8 - right - chipsWidth
        for chip in chips { let cw = chip.intrinsicContentSize.width; frames.append((chip, NSRect(x: cx, y: 20, width: cw, height: 24))); cx += cw + 4 }
        return frames + [(branch, NSRect(x: w - 8 - right, y: 20, width: right, height: 24))]
    }

    /// `useLabelsOverflow`: the width the strip's groups need with every label shown, against the strip's
    /// own width (`clientWidth`, padding included). The run context and "Run on" sit in wrapper groups, so
    /// their whole buttons count; the branch selector is a direct child, so only its content does
    /// (`contentWidth` sums the button's children, not its padding and border). `gap-1` between groups.
    static func neededWidth(groups: [ComposerContextControl], directChild: ComposerContextControl?) -> CGFloat {
        let widths = groups.map(\.expandedWidth) + (directChild.map { [$0.expandedWidth - 16] } ?? [])
        let shown = widths.filter { $0 > 1 }
        return shown.reduce(0, +) + 4 * CGFloat(max(0, shown.count - 1))
    }

    /// `resolveContextStripLabelsCompact` (BranchToolbar.logic.ts:85-95).
    static func compact(was: Bool, needed: CGFloat, available: CGFloat) -> Bool {
        was ? needed > available - 16 : needed > available
    }

    /// Flips compact mode when the measure says so. Returns true when it laid the controls out itself.
    private func updateCompact(width: CGFloat) -> Bool {
        guard width > 0 else { return false }
        let picker = showsRepositories ? [repositories] : []
        let needed = !showsGitControls ? Self.neededWidth(groups: [runOn], directChild: nil)
            : wideGit && showsEnvironment ? Self.neededWidth(groups: [runOn, runContext] + picker, directChild: branch) + 9
            : Self.neededWidth(groups: [runContext] + picker, directChild: branch)
        let chips = showsGitControls ? linkChips.reduce(0) { $0 + $1.intrinsicContentSize.width + 4 } : 0
        let next = Self.compact(was: labelsCompact, needed: needed + chips, available: width)
        guard next != labelsCompact else { return false }
        labelsCompact = next
        let controls = [runOn, runContext, repositories, branch]
        controls.forEach { $0.labelsHidden = next }
        // The label boxes resize over 180 ms `ease-drawer` and the text fades with them, the controls
        // after them keeping their place (BranchToolbar.tsx:404-405, 532-556; ComposerContextLabel.tsx:28).
        // Core Animation runs it; nothing ticks after.
        guard window != nil, !Motion.reduced, !floatsAsPills else { return false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            for (control, frame) in controlFrames(width: width) {
                control.animator().frame = frame
                (control as? ComposerContextControl)?.layoutChildren(animated: true)
            }
        }
        return true
    }
}

/// A composer context control (`ComposerControl` size `xs` holding a `ComposerContextLabel`, ComposerControl.tsx,
/// ComposerContextLabel.tsx): one or two 12px glyphs, the label (at most 240 wide) and a 12px chevron. Height 24,
/// 1px transparent border, padding 7, gap 4, 12px text in `muted-foreground/70` (`foreground/80` on hover),
/// `accent` fill on hover and while open. A single glyph has -2 margins (`[&_svg]:-mx-0.5`); a pair sits 2 apart
/// with no margins (`mx-0!` and `gap-0.5`). The chevron at 50% has `ms-0 -me-1`. Not interactive, it is the
/// static row (`inline-flex h-6 px-1.75`) with no chevron and no negative margins.
open class ComposerContextControl: ControlView {
    public var onContextMenu: ((NSEvent, NSView) -> Void)?
    public override func rightMouseDown(with event: NSEvent) { onContextMenu?(event, self) }
    public var glyphs: [IconDefinition] = [] { didSet { if glyphs != oldValue { rebuildGlyphs() } } }
    /// The glyphs' opacity (the branch icon is `opacity-70`).
    public var glyphAlpha: CGFloat = 1 { didSet { glyphViews.forEach { $0.alphaValue = glyphAlpha } } }
    public var text = "" { didSet { if text != oldValue { textChanged() } } }
    /// `MiddleTruncate`: a branch keeps its end.
    public var middleTruncates = false { didSet { textChanged() } }
    public var interactive = true { didSet { if interactive != oldValue { update() } } }
    /// The tooltip; nil shows the label.
    public var tooltipText: String? { didSet { updateTooltip() } }
    /// The command that opens the control: an interactive control's tooltip ends in " · <shortcut>"
    /// (BranchToolbarEnvironmentSelector.tsx:131-134, BranchToolbarEnvModeSelector.tsx:143-148, 70bdbc30b2).
    public var shortcutCommand: String? { didSet { updateTooltip() } }
    private func updateTooltip() {
        let chord = interactive ? shortcutCommand.flatMap { ActiveKeymap.label(for: $0) }.map { " · " + $0 } ?? "" : ""
        tooltip?.text = (tooltipText ?? text) + chord
    }
    /// A child `ChevronDownIcon` (stroke 2, `-mx-0.5`) instead of `ComposerSelectControl`'s own chevron
    /// (stroke 2.25, `ms-0 -me-1`): the run context and branch triggers.
    public var plainChevron = false {
        didSet {
            chevron.removeFromSuperview()
            chevron = IconView(definition: plainChevron ? IconName.chevronDown.definition : ComposerControlView.chevronDefinition, size: 12)
            chevron.alphaValue = 0.5
            addSubview(chevron)
            update()
        }
    }
    /// Redesign's floating pill: 28 tall inside the 32pt pill, 13pt text, and the glyph 6 clear of the label.
    public var pillSized = false {
        didSet {
            guard pillSized != oldValue else { return }
            label.font = DSFont.ui(12)
            middle.font = DSFont.ui(12)
            update()
        }
    }
    /// Called when the intrinsic width changes, so the strip lays out again.
    public var onSizeChange: (@MainActor () -> Void)?

    private var glyphViews: [IconView] = []
    /// `ComposerContextLabel`'s outer box: compact collapses it to zero and fades it out while the text
    /// inside keeps its width.
    private let labelBox = DSView()
    private let label = LabelView()
    private let middle = MiddleTruncateView("", font: DSFont.ui(12))
    private var chevron = IconView(definition: ComposerControlView.chevronDefinition, size: 12)
    private let fill = CALayer()
    private let ring = CALayer()
    private var tooltip: TooltipController?
    var tooltipString: String { tooltip?.text ?? "" }

    public init() {
        super.init(frame: .zero)
        scalesWhenPressed = false
        for l in [fill, ring] { l.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "borderColor": NSNull(), "hidden": NSNull()] }
        fill.cornerRadius = 8
        ring.cornerRadius = 11
        ring.borderWidth = 2
        layer?.addSublayer(fill)
        layer?.addSublayer(ring)
        layer?.masksToBounds = false
        label.font = DSFont.ui(12)
        label.lineHeight = 16
        label.smoothsFont = true // the strip itself has no backdrop filter, so Chromium smooths its text
        middle.lineHeight = 16
        middle.showsTitle = false
        middle.isHidden = true
        labelBox.clipsToBounds = true
        labelBox.addSubview(label)
        labelBox.addSubview(middle)
        addSubview(labelBox)
        addSubview(chevron)
        chevron.alphaValue = 0.5
        tooltip = TooltipController.attach(to: self, text: "")
        update()
    }

    private func rebuildGlyphs() {
        glyphViews.forEach { $0.removeFromSuperview() }
        glyphViews = glyphs.map { IconView(definition: $0, size: 12) }
        glyphViews.forEach { $0.alphaValue = glyphAlpha; addSubview($0) }
        update()
    }

    private func textChanged() {
        label.text = middleTruncates ? "" : text
        middle.value = middleTruncates ? text : ""
        label.isHidden = middleTruncates
        middle.isHidden = !middleTruncates
        updateTooltip()
        setAccessibilityValue(text)
        update()
    }

    func update() {
        chevron.isHidden = !interactive || ComposerDesign.uses3814(dark: effectiveAppearance.isDark)
        updateTooltip()
        setAccessibilityRole(interactive ? .popUpButton : .staticText)
        restyle()
        invalidateIntrinsicContentSize()
        needsLayout = true
        onSizeChange?()
    }

    private var textWidth: CGFloat { middleTruncates ? middle.intrinsicContentSize.width : ceil(label.textWidth) }
    /// `ComposerContextLabel`: at most 240 wide, truncated; zero while the strip is compact
    /// (`group-data-[compact]/composer-context:max-w-0`).
    private var fullLabelWidth: CGFloat { min(240, textWidth) }
    private var labelWidth: CGFloat { labelsHidden ? 0 : fullLabelWidth }
    /// Set by the strip in compact mode.
    public var labelsHidden = false {
        didSet {
            guard labelsHidden != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }
    /// The width with the label shown, for the strip's measure.
    var expandedWidth: CGFloat { intrinsicContentSize.width - labelWidth + fullLabelWidth }
    /// The glyphs' advance: a single glyph loses its -2 margins when interactive.
    private var glyphAdvance: CGFloat {
        switch glyphViews.count {
        case 0: 0
        // 4928's xs control sets `[&_svg]:mx-0` (ComposerControl.tsx:15), so a lone glyph keeps its 12pt.
        case 1: 12
        default: CGFloat(glyphViews.count) * 12 + CGFloat(glyphViews.count - 1) * 2
        }
    }

    /// `gap-1 has-[[data-composer-label]]:gap-1.5` (4928 ComposerControl.tsx:15, BranchToolbarEnvironmentSelector.tsx:73, #28083).
    private var glyphGap: CGFloat { fullLabelWidth > 0 ? 6 : 4 }

    open override var intrinsicContentSize: NSSize {
        let lead = glyphViews.isEmpty ? 0 : glyphAdvance + glyphGap
        let w = interactive && !ComposerDesign.uses3814(dark: effectiveAppearance.isDark) ? 8 + lead + labelWidth + 4 + 8 + 8 : 8 + lead + labelWidth + 8
        return NSSize(width: w, height: 24)
    }

    open override func layout() {
        super.layout()
        layoutChildren(animated: false)
    }

    /// Animated: inside the strip's compact animation, against the frame the control is heading to.
    func layoutChildren(animated: Bool) {
        let bounds = NSRect(origin: .zero, size: frame.size)
        fill.frame = bounds
        ring.frame = bounds.insetBy(dx: -3, dy: -3)
        let midY = bounds.height / 2
        var x: CGFloat = 8
        if glyphViews.count == 1 {
            glyphViews[0].frame = NSRect(x: x, y: midY - 6, width: 12, height: 12)
        } else {
            for (i, g) in glyphViews.enumerated() { g.frame = NSRect(x: x + CGFloat(i) * 14, y: midY - 6, width: 12, height: 12) }
        }
        if !glyphViews.isEmpty { x += glyphAdvance + glyphGap }
        let room = max(0, bounds.width - x - (interactive && !ComposerDesign.uses3814(dark: effectiveAppearance.isDark) ? 4 + 8 + 8 : 8))
        // `[text-box:trim-both_cap_alphabetic]` on the label (ComposerContextLabel.tsx at 4928, #28083) centers the
        // caps, half a point above the line box's center.
        let frame = NSRect(x: x, y: midY - 8.5, width: min(labelWidth, room), height: 16)
        // Compact keeps the text at its shown width, so it clips and fades instead of truncating again.
        if !labelsHidden {
            label.frame = NSRect(origin: .zero, size: frame.size)
            middle.frame = label.frame
        }
        let chevronFrame = NSRect(x: frame.maxX + (plainChevron ? 2 : 4), y: midY - 6, width: 12, height: 12)
        if animated {
            labelBox.animator().frame = frame
            labelBox.animator().alphaValue = labelsHidden ? 0 : 1
            chevron.animator().frame = chevronFrame
        } else {
            labelBox.frame = frame
            labelBox.alphaValue = labelsHidden ? 0 : 1
            chevron.frame = chevronFrame
        }
    }

    open override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        restyle()
    }

    open override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    open override func updateLayer() {
        fill.backgroundColor = interactive && state.hoverOrPressed ? Themed.color(\.accent).cgColor(in: self) : nil
        ring.isHidden = !(interactive && state.focusVisible)
        ring.borderColor = Themed.color(\.ring).cgColor(in: self)
    }

    private func restyle() {
        let modern = ComposerDesign.uses3814(dark: effectiveAppearance.isDark)
        // A locked label is `text-muted-foreground/70` in both themes (BranchToolbarEnvironmentSelector.tsx:73,
        // BranchToolbarEnvModeSelector.tsx:79 at 4928).
        let color = modern && !interactive ? Themed.color(\.contrastMutedForeground, 0.7)
            : modern ? (effectiveAppearance.isDark ? Themed.color(\.contrastMutedForeground) : interactive && state.hovered ? Themed.color(\.contrastForeground) : Themed.color(\.contrastForeground, 0.7))
            : interactive && state.hovered ? Themed.color(\.contrastForeground, 0.8) : Themed.color(\.contrastMutedForeground, 0.7)
        chevron.alphaValue = modern ? 1 : 0.5
        label.color = color
        middle.color = color
        glyphViews.forEach { $0.strokeColor = color }
        chevron.strokeColor = color
        needsDisplay = true
    }

    open override func resetCursorRects() {
        if interactive { super.resetCursorRects() }
    }

    open override func performAction() {
        guard interactive else { return }
        super.performAction()
    }
}

/// `BranchToolbarEnvironmentSelector` (BranchToolbarEnvironmentSelector.tsx:29-139): the machine glyph and the
/// environment label, with the label in a tooltip. Locked (or with one machine) it is the static row.
public final class RunOnControl: ComposerContextControl {
    public var options: [RunOnOption] = [] { didSet { if options != oldValue { refresh() } } }
    public var selectedId: String? { didSet { if selectedId != oldValue { refresh() } } }
    /// `envLocked`, or nothing to choose between: the static label.
    public var locked = false { didSet { if locked != oldValue { refresh() } } }
    public var onChange: (@MainActor (String) -> Void)?
    public var offersAutoBalance = false
    public var autoBalanceLabel: String? { didSet { refresh() } }
    public var onAutoBalance: (@MainActor () -> Void)?
    /// Machines the project could be cloned onto (`useAddProjectTargets`): the list ends with "Add to another
    /// machine", and a project on one machine still gets the list (BranchToolbar.tsx:690-691).
    public var addTargets: [AddProjectToMachine.Target] = [] { didSet { if addTargets != oldValue { refresh() } } }
    /// Opens the dialog, with the machine picked in the Run on menu's submenu or nil from this list.
    public var onAddToMachine: (@MainActor (String?) -> Void)?
    public var offersAddToMachine: Bool { !addTargets.isEmpty }
    public func autoBalanceMenuItem() -> MenuItem? {
        guard offersAutoBalance else { return nil }
        var item = MenuItem.radio("Auto balance", checked: autoBalanceLabel != nil)
        item.action = { [weak self] in self?.onAutoBalance?() }
        return item
    }
    private(set) var openList: MenuPopupView?
    public var isListOpen: Bool { openList?.window != nil }
    /// A machine's pin toggled from its row (`ProjectPinButton`); the row is not chosen (#49884).
    public var onPin: (@MainActor (String, Bool) -> Void)?
    /// `useOrderWhileOpen`: the order the list opened with, so a pin toggled in it doesn't move rows.
    private var openOrder: [String]?
    private var pinSlots: [String: ProjectPinSlot] = [:]
    /// The machine on each list row, by row index.
    private var rowIds: [Int: String] = [:]

    public override init() {
        super.init()
        setAccessibilityLabel("Run on")
        refresh()
    }

    /// The options in the open list's order, else as given.
    private var listedOptions: [RunOnOption] {
        guard let openOrder, openList?.window != nil else { return options }
        return options.sorted { (openOrder.firstIndex(of: $0.environmentId) ?? .max) < (openOrder.firstIndex(of: $1.environmentId) ?? .max) }
    }

    private func togglePin(_ environmentId: String) {
        guard let i = options.firstIndex(where: { $0.environmentId == environmentId }) else { return }
        let pinned = !options[i].pinned
        onPin?(environmentId, pinned)
        options[i].pinned = pinned
        if let list = openList, list.window != nil {
            let highlighted = list.highlightedIndex
            list.setItems(listItems())
            list.highlightedIndex = highlighted
        }
    }

    public var selected: RunOnOption? { options.first { $0.environmentId == selectedId } }

    private func refresh() {
        glyphs = [EnvironmentMachineIcon.definition(selected?.machine ?? "server")]
        text = autoBalanceLabel ?? selected?.label ?? "Run on"
        interactive = !locked && (options.count > 1 || offersAddToMachine)
    }

    public override func performAction() {
        super.performAction()
        open()
    }

    /// Opens the list (`composer.host`, mod+shift+h). `SelectPopup alignItemWithTrigger={false}`: under the
    /// trigger, start aligned, 4 below, at least as wide as it; a "Run on" group label, then one item per machine.
    /// Dither opens it from the machine chip over the composer (`anchor`).
    public func open(from anchor: NSView? = nil) {
        let trigger = anchor ?? self
        guard interactive, let host = trigger.popupHost else { return }
        openOrder = options.map(\.environmentId)
        let list = MenuPopupView(items: listItems(), style: .select)
        list.onHighlight = { [weak self] i in
            guard let self else { return }
            let id = i.flatMap { self.rowIds[$0] }
            for (key, slot) in self.pinSlots { slot.revealed = key == id }
        }
        list.minimumWidth = trigger.bounds.width
        list.hostPopup = host.open(list, trigger: trigger, placement: .dropdown, swallowsOutsideClick: true)
        list.highlightOnOpen(rowIds.first { $0.value == selectedId }?.key)
        openList = list
    }

    func listItems() -> [MenuItem] {
        var items: [MenuItem] = [.label("Run on")]
        if let item = autoBalanceMenuItem() { items.append(item) }
        pinSlots = [:]; rowIds = [:]
        let listed = listedOptions
        for (index, option) in listed.enumerated() {
            // `isPinnedSectionBoundary`: one rule after the leading pinned run.
            if index > 0, !option.pinned, listed[..<index].allSatisfy(\.pinned) { items.append(.separator) }
            var item = MenuItem(option.label, kind: .radio(autoBalanceLabel == nil && option.environmentId == selectedId))
            item.glyph = EnvironmentMachineIcon.definition(option.machine)
            item.extraBottom = 1
            rowIds[items.count] = option.environmentId
            if onPin != nil {
                let id = option.environmentId
                item.accessory = { [weak self] in
                    let slot = ProjectPinSlot(name: option.label, pinned: option.pinned)
                    slot.onToggle = { self?.togglePin(id) }
                    self?.pinSlots[id] = slot
                    return slot
                }
                item.accessoryWidth = 24
            }
            item.action = { [weak self] in
                guard let self, option.environmentId != selectedId || autoBalanceLabel != nil else { return }
                onChange?(option.environmentId)
            }
            items.append(item)
        }
        // BranchToolbarEnvironmentSelector.tsx:236-243: the last item of the group opens the dialog.
        if offersAddToMachine {
            var item = MenuItem("Add to another machine")
            item.glyph = IconName.plus.definition
            item.mutedUntilHighlighted = true
            item.action = { [weak self] in self?.onAddToMachine?(nil) }
            items.append(item)
        }
        return items
    }

    /// The Run on menu's "Add to another machine" submenu (BranchToolbar.tsx:379-401): one item per machine.
    public func addToMachineMenuItem() -> MenuItem? {
        guard offersAddToMachine else { return nil }
        let children = addTargets.map { target -> MenuItem in
            var item = MenuItem(target.label)
            item.glyph = EnvironmentMachineIcon.definition(target.machine)
            item.action = { [weak self] in self?.onAddToMachine?(target.environmentId) }
            return item
        }
        var item = MenuItem.submenu("Add to another machine", children)
        item.glyph = IconName.plus.definition
        item.mutedUntilHighlighted = true
        return item
    }
}

/// A linked items chip before the branch (`ThreadPullRequestBadgeControl` and `ThreadLinkedIssueBadgeControl` rendered
/// as `ComposerControl size="xs"`, BranchToolbarBranchSelector.tsx:968-992 at 6360): the badge's glyph and text in its
/// tone, padded 8 inside a 24pt control with the `accent` fill on hover. The badge view keeps its own hover list and click.
public final class ComposerLinkChip: ControlView {
    public let content: NSView
    private let width: () -> CGFloat
    private let fill = CALayer()

    init(_ content: NSView, width: @escaping () -> CGFloat) {
        self.content = content
        self.width = width
        super.init(frame: .zero)
        scalesWhenPressed = false
        fill.cornerRadius = 8
        fill.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(fill)
        addSubview(content)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: NSSize { NSSize(width: 8 + width() + 8, height: 24) }
    public override func layout() {
        super.layout()
        fill.frame = bounds
        content.frame = NSRect(x: 8, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 16), height: 16)
    }
    public override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
    public override func updateLayer() { fill.backgroundColor = state.hoverOrPressed ? Themed.color(\.accent).cgColor(in: self) : nil }
    public override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
