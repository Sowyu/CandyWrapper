import AppKit
import DesignSystem
import T3Protocol
import T3Store

extension SB {
    /// `projectIconTintClassName` (6316 web/projectIconColors.ts:16-150): the group icon's color, its 500 at 8% in
    /// light and its 400 at 10% in dark. Redesign washes quieter, from its tokens.
    static func groupTint(_ color: String, quiet: Bool) -> NSColor {
        let light = p3(Tokens.baseColors["\(color)-500"]), dark = p3(Tokens.baseColors["\(color)-400"])
        return NSColor(name: nil) { appearance in
            let isDark = appearance.isDark
            let alpha = quiet ? RedesignTokens.GroupTint.alpha(dark: isDark) : isDark ? 0.10 : 0.08
            return (isDark ? dark : light).withAlphaComponent(alpha)
        }
    }

    /// The heading's status icon color: working and waiting stay blue (#55414).
    static func groupStatus(_ s: SidebarTopStatus) -> NSColor { s == .waiting ? c(\.infoForeground) : status(s) }

    /// A rectangle in y-down layer space with its own radius for the top and the bottom corners. A path, because
    /// `maskedCorners` is lost when a layer tree is rendered offscreen.
    static func tintPath(_ r: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: top)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.midY), radius: top)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.midX, y: r.maxY), radius: bottom)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.midY), radius: bottom)
        p.closeSubpath()
        return p
    }
}

/// A thread group's heading (6316 SidebarThreadGroup.tsx:266-571). Default themes: `h-9 pt-1`, a chevron, the group's
/// icon, the name in 14 medium at 75% (full on hover or while it holds the open thread), then a shared wake, a pull
/// request count and the member count, which a ⋯ button replaces on hover. Collapsed, the most urgent member's status
/// takes the count's place. Redesign: its project sections' header, the group's avatar, a quiet label, the count and
/// the chevron after it.
final class SidebarGroupHeaderRowView: SidebarRowBase {
    private let surface = CALayer()
    private let tint = CAShapeLayer()
    private let chevron = IconView(name: .chevronRight, size: 12)
    private let icon = ProjectMonogramView()
    private let name = LabelView("", font: SB.font(14, .medium))
    private let wakeIcon = IconView(name: .clock, size: 12)
    private let wake = LabelView("", font: SB.tabular(12))
    private let pullIcon = IconView(name: .gitPullRequestArrow, size: 12)
    private let pullCount = LabelView("", font: SB.tabular(12))
    private let count = LabelView("", font: SB.tabular(12))
    private let status = StatusIconSlot()
    private let more = RowActionButton(icon: .ellipsis, size: 16, accessibility: "Group actions")
    var onMenu: ((SidebarGroupHeaderModel, NSEvent?, NSView) -> Void)?
    /// A press on the heading moved `dragDistance`: the list lifts the group (SidebarThreadGroup.tsx:337-341).
    var onBeginHeadingDrag: ((SidebarRowBase, SidebarGroupHeaderModel, NSEvent, NSPoint) -> Void)?
    private var headingPress: NSPoint?

    var header: SidebarGroupHeaderModel? { if case .groupHeader(let h)? = item { h } else { nil } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [tint, surface] {
            l.actions = ["backgroundColor": NSNull(), "fillColor": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull(),
                         "hidden": NSNull()]
            layer?.addSublayer(l)
        }
        name.lineHeight = 20
        wake.lineHeight = 16
        pullCount.lineHeight = 16
        count.lineHeight = 16
        for v in [chevron, icon, name, wakeIcon, wake, pullIcon, pullCount, count, status, more] as [NSView] { addSubview(v) }
        more.action = { [weak self] in
            guard let self, let h = self.header else { return }
            self.onMenu?(h, nil, self.more)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        refresh()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let h = header else { return super.rightMouseDown(with: event) }
        onMenu?(h, event, self)
    }

    override func mouseDown(with event: NSEvent) {
        headingPress = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let p = headingPress, let h = header, let onBeginHeadingDrag,
           hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) >= SidebarListView.dragDistance {
            headingPress = nil
            // The release must not fold the group.
            var released = state
            released.active = false
            previewState(released)
            onBeginHeadingDrag(self, h, event, p)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        headingPress = nil
        super.mouseUp(with: event)
    }

    override func refresh() {
        guard let h = header else { return }
        let hovered = state.hovered || isKeyboardFocused
        let quiet = h.dither
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.backgroundColor = hovered ? SB.c(\.sidebarRowHover).cgColor(in: self) : nil
        surface.borderWidth = isKeyboardFocused ? 2 : 0
        surface.borderColor = SB.c(\.ring).cgColor(in: self)
        tint.isHidden = h.tint == nil
        if let color = h.tint { tint.fillColor = SB.groupTint(color, quiet: quiet).cgColor(in: self) }
        CATransaction.commit()
        icon.projectTitle = h.name
        icon.source = h.icon
        // T3 draws no icon for a group without one; Redesign gives every section its avatar, as its projects have.
        icon.isHidden = h.icon == nil && !quiet
        name.text = h.name
        name.setTooltip(name.textWidth > name.frame.width + 0.5 ? h.name : nil)
        if quiet {
            // Redesign's project section header (`SidebarProjectHeaderRowView`): 12pt, quiet until hovered.
            name.font = SB.font(12)
            name.lineHeight = 16
            name.color = SB.c(hovered || h.active ? \.sidebarForeground : \.sidebarMutedForeground)
            count.color = SB.c(\.sidebarMutedForeground, RedesignTokens.Text.quiet)
        } else {
            name.font = SB.font(14, .medium)
            name.lineHeight = 20
            name.color = hovered || h.active ? SB.c(\.sidebarForeground) : SB.c(\.sidebarForeground, 0.75)
            count.color = SB.c(\.secondaryLabel)
        }
        chevron.strokeColor = SB.c(quiet ? \.sidebarMutedForeground : \.iconMuted)
        chevron.setRotation(h.collapsed ? 0 : 90, motion: window == nil ? .none : .ease(0.15))
        wake.text = h.sharedWakeLabel ?? ""
        wake.color = quiet ? SB.c(\.primary) : SB.c(\.infoForeground)
        wakeIcon.strokeColor = wake.color
        wake.isHidden = h.sharedWakeLabel == nil
        wakeIcon.isHidden = wake.isHidden
        pullCount.text = "\(h.pullRequestCount)\(h.partial ? "+" : "")"
        pullCount.color = SB.c(\.secondaryLabel)
        pullIcon.strokeColor = SB.c(\.secondaryLabel)
        pullCount.isHidden = h.pullRequestCount == 0
        pullIcon.isHidden = pullCount.isHidden
        pullCount.setAccessibilityLabel("Pull requests: \(pullCount.text)")
        count.text = h.countLabel
        if let top = h.status, let glyph = SB.statusIcon(top) {
            // The default themes take T3's `TopStatusIcon` (SidebarThreadGroup.tsx:416); Redesign keeps its outlines.
            if quiet { status.set(glyph, color: SB.groupStatus(top)) } else { status.set(status: top, color: SB.groupStatus(top)) }
            status.isHidden = false
        } else {
            status.set(nil, color: .clear)
            status.isHidden = true
        }
        // The ⋯ takes the count's place while hovered (SidebarThreadGroup.tsx:455-470).
        more.isHidden = !hovered
        more.setAccessibilityLabel("Group actions for \(h.name)")
        count.isHidden = hovered || !status.isHidden
        if hovered { status.isHidden = true }
        // Redesign keeps its sections' chevron after the count, shown when hovered or folded.
        chevron.alphaValue = !quiet || hovered || h.collapsed ? 1 : 0
        setAccessibilityLabel("\(h.name), \(h.countLabel) threads")
        setAccessibilityExpanded(!h.collapsed)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let h = header else { return }
        h.dither ? layoutQuiet(h) : layoutDefault(h)
    }

    /// `h-9 pt-1`, the button `ps-1.5 pe-2.5 gap-2` (SidebarThreadGroup.tsx:330-360).
    private func layoutDefault(_ h: SidebarGroupHeaderModel) {
        let w = bounds.width, top: CGFloat = 4, mid: CGFloat = 4 + 16
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.frame = NSRect(x: 0, y: top, width: w, height: bounds.height - top)
        surface.cornerRadius = 6
        // Rounded at the top, and at the bottom too while nothing lists under it.
        tint.frame = bounds
        tint.path = SB.tintPath(surface.frame, top: 6, bottom: h.collapsed ? 6 : 0)
        CATransaction.commit()
        var x: CGFloat = 6
        chevron.frame = NSRect(x: x, y: mid - 6, width: 12, height: 12)
        x += 12 + 8
        if !icon.isHidden { icon.frame = NSRect(x: x, y: mid - 8, width: 16, height: 16); x += 16 + 8 }
        var right = w - 10
        // The count or status sits in a `min-w-3` slot, centered.
        let slot = max(12, count.isHidden ? 14 : ceil(count.textWidth))
        count.frame = NSRect(x: right - slot + (slot - ceil(count.textWidth)) / 2, y: mid - 8, width: ceil(count.textWidth) + 1, height: 16)
        status.frame = NSRect(x: right - slot + (slot - 14) / 2, y: mid - 7, width: 14, height: 14)
        more.frame = NSRect(x: w - 2 - 24, y: mid - 12, width: 24, height: 24)
        right -= slot + 8
        if !pullCount.isHidden {
            let pw = ceil(pullCount.textWidth)
            pullCount.frame = NSRect(x: right - pw, y: mid - 8, width: pw + 1, height: 16)
            pullIcon.frame = NSRect(x: right - pw - 2 - 12, y: mid - 6, width: 12, height: 12)
            right = pullIcon.frame.minX - 8
        }
        if !wake.isHidden {
            let ww = ceil(wake.textWidth)
            wake.frame = NSRect(x: right - ww, y: mid - 8, width: ww + 1, height: 16)
            wakeIcon.frame = NSRect(x: right - ww - 4 - 12, y: mid - 6, width: 12, height: 12)
            right = wakeIcon.frame.minX - 8
        }
        name.frame = NSRect(x: x, y: mid - 10, width: max(0, right - x), height: 20)
    }

    /// Redesign's project section header: the icon on the rows' left edge, the label a `Space.s` after it, then the
    /// count and the chevron; the wake, pull requests, status and ⋯ at the right.
    private func layoutQuiet(_ h: SidebarGroupHeaderModel) {
        let w = bounds.width, mid = SidebarItem.sectionLabelCentre
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let band = NSRect(x: 0, y: mid - SidebarItem.rowFill / 2, width: w, height: SidebarItem.rowFill)
        surface.frame = band
        surface.cornerRadius = RedesignTokens.Radius.control
        tint.frame = bounds
        let radius = RedesignTokens.Radius.control
        tint.path = SB.tintPath(NSRect(x: 0, y: band.minY, width: w, height: bounds.height - band.minY), top: radius,
                                bottom: h.collapsed ? radius : 0)
        CATransaction.commit()
        let s = RedesignTokens.Space.s
        icon.frame = NSRect(x: s, y: (mid - 8).rounded(), width: 16, height: 16)
        let labelX = s + 16 + s
        var right = w - s
        more.frame = NSRect(x: w - 2 - 24, y: mid - 12, width: 24, height: 24)
        status.frame = NSRect(x: right - 14, y: mid - 7, width: 14, height: 14)
        if !status.isHidden || !more.isHidden { right -= 24 + RedesignTokens.Space.xs }
        if !pullCount.isHidden {
            let pw = ceil(pullCount.textWidth)
            pullCount.frame = NSRect(x: right - pw, y: mid - 8, width: pw + 1, height: 16)
            pullIcon.frame = NSRect(x: right - pw - 2 - 12, y: mid - 6, width: 12, height: 12)
            right = pullIcon.frame.minX - s
        }
        if !wake.isHidden {
            let ww = ceil(wake.textWidth)
            wake.frame = NSRect(x: right - ww, y: mid - 8, width: ww + 1, height: 16)
            wakeIcon.frame = NSRect(x: right - ww - 4 - 12, y: mid - 6, width: 12, height: 12)
            right = wakeIcon.frame.minX - s
        }
        let cw = ceil(count.textWidth) + 1
        let lw = min(ceil(name.textWidth) + 1, max(0, right - labelX - cw - 5 - 4 - 12))
        name.frame = NSRect(x: labelX, y: (mid - 8).rounded(), width: lw, height: 16)
        // The status replaces the count on a folded group, so the count keeps its place after the label.
        count.frame = NSRect(x: name.frame.maxX + 5, y: name.frame.minY, width: cw, height: 16)
        chevron.frame = NSRect(x: (count.isHidden ? name.frame.maxX : count.frame.maxX) + 4, y: (mid - 6).rounded(), width: 12, height: 12)
    }
}

/// The outline row's connector (SidebarThreadRow.tsx:1885-1905): a 1pt rail down the row and through the gap above,
/// stopping at the last member's branch, and an 8pt wide branch with a rounded corner that meets the middle of the
/// title line. One stroked layer at 20% (40% while the group holds the open thread), so where the rail and branch meet
/// they don't add up.
@MainActor final class SidebarGroupConnector {
    let layer = CAShapeLayer()

    init() {
        layer.fillColor = nil
        layer.lineWidth = 1
        layer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
    }

    /// `x` is the column's left edge (`start-3`), `height` the row's; the branch ends at `branchY` (`spacing(4.5)+1px`).
    func update(_ outline: SidebarGroupOutline?, x: CGFloat, height: CGFloat, color: NSColor, in view: NSView) {
        guard let outline else { layer.isHidden = true; return }
        layer.isHidden = false
        layer.frame = CGRect(x: x, y: -1, width: 8, height: height + 1)
        layer.strokeColor = color.cgColor(in: view)
        layer.opacity = outline.active ? 0.4 : 0.2
        let path = CGMutablePath()
        let rail: CGFloat = 0.5, branchY: CGFloat = 18 + 1 + 0.5, radius: CGFloat = 4
        if !outline.last {
            path.move(to: CGPoint(x: rail, y: 0))
            path.addLine(to: CGPoint(x: rail, y: height + 1))
        }
        path.move(to: CGPoint(x: rail, y: 0))
        path.addLine(to: CGPoint(x: rail, y: branchY - radius))
        path.addQuadCurve(to: CGPoint(x: rail + radius, y: branchY), control: CGPoint(x: rail, y: branchY))
        path.addLine(to: CGPoint(x: 8, y: branchY))
        layer.path = path
    }
}
