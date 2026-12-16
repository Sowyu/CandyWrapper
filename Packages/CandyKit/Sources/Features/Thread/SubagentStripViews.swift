import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The subagent strip (after Capy's activity strip, docs/research/capy-subagents.md): a pill in the row above the
/// composer with the status glyph, "Waiting on" while the thread waits, each live provider's icon and subagent count
/// ("✳ 11 ◎ 1", the user, 2026-11-22) and a chevron, which shows and hides the Subagents tab in the right panel. T3
/// has no such pill: its nearest is the background work banner, "Waiting on 2 subagents" in words
/// (ThreadActivityBanners.tsx:245-262, threadExecution.ts:674-695).
public final class SubagentStripPillView: ComposerBannerView {
    public var onToggle: (() -> Void)?
    public var expanded = false { didSet { if expanded != oldValue { restyle() } } }
    public private(set) var strip = SubagentStrip()
    /// The live providers in picker order, with their counts.
    public private(set) var groups: [SubagentStrip.PillGroup] = []
    /// The most room the pill gets. It drops "Waiting on" first, then groups from the end into "+N".
    public var maxWidth: CGFloat = .greatestFiniteMagnitude { didSet { if maxWidth != oldValue { needsLayout = true } } }

    private let row = BannerRowButton()
    private var glyph: NSView = NSView()
    private var glyphStatus: SubagentStrip.Status?
    private let words = glassLabel("Waiting on", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private let more = glassLabel("", font: SB.tabular(12, .medium), color: Themed.color(\.mutedForeground), lineHeight: 16)
    private let probe = glassLabel("", font: SB.tabular(12, .medium), color: .clear, lineHeight: 16)
    private var groupViews: [String: (icon: NSView, count: LabelView)] = [:]
    private var animateIcons = false
    /// Up while closed, down while open (Capy's `rotate-180`), as two glyphs: rotating a layer-backed view's layer
    /// moved it off its frame.
    private let chevronUp = IconView(name: .chevronUp, size: 12, strokeColor: Themed.color(\.mutedForeground))
    private let chevronDown = IconView(name: .chevronDown, size: 12, strokeColor: Themed.color(\.mutedForeground))

    static let padX: CGFloat = 6, glyphColumn: CGFloat = 24, chevron: CGFloat = 12, gap: CGFloat = 4
    static let icon: CGFloat = 12, iconToCount: CGFloat = 3, groupGap: CGFloat = 8

    /// What the pill shows at a width: the words or not, how many groups, and the subagents the "+N" slot counts.
    struct Fit: Equatable { var words: Bool; var shown: Int; var more: Int }

    /// `counts`: each group's subagents. `textWidth` measures a count or "+N" in the tabular digits.
    static func width(_ fit: Fit, counts: [Int], wordsWidth: CGFloat, textWidth: (String) -> CGFloat) -> CGFloat {
        var slots = counts.prefix(fit.shown).map { icon + iconToCount + textWidth("\($0)") }
        if fit.more > 0 { slots.append(textWidth("+\(fit.more)")) }
        let content = slots.reduce(0, +) + CGFloat(max(0, slots.count - 1)) * groupGap
        return 2 * padX + glyphColumn + (fit.words ? wordsWidth + gap : 0) + content + gap + chevron + 6
    }

    /// The widest fit within `maxWidth`: every group with the words, then without them, then groups folding from
    /// the end into "+N", down to one group.
    static func fit(counts: [Int], waiting: Bool, maxWidth: CGFloat, wordsWidth: CGFloat, textWidth: (String) -> CGFloat) -> Fit {
        func make(_ words: Bool, _ shown: Int) -> Fit { Fit(words: words, shown: shown, more: counts.dropFirst(shown).reduce(0, +)) }
        var shown = counts.count
        if waiting, width(make(true, shown), counts: counts, wordsWidth: wordsWidth, textWidth: textWidth) <= maxWidth {
            return make(true, shown)
        }
        while shown > 1, width(make(false, shown), counts: counts, wordsWidth: wordsWidth, textWidth: textWidth) > maxWidth {
            shown -= 1
        }
        return make(false, shown)
    }

    public init() {
        super.init(variant: .neutral)
        placement = .floating
        row.addSubview(words)
        row.addSubview(more)
        row.addSubview(chevronUp)
        row.addSubview(chevronDown)
        row.action = { [weak self] in self?.onToggle?() }
        row.onHover = { [weak self] _ in self?.restyle() }
        addSubview(row)
        restyle()
    }

    /// `providers`: the model picker's instances in rail order, which sets the groups' order and names them.
    public func configure(_ strip: SubagentStrip, providers: [SubagentStrip.Provider] = []) {
        let groups = strip.pillGroups(order: providers)
        guard strip != self.strip || groups != self.groups else { return }
        let old = self.groups
        self.strip = strip
        self.groups = groups
        // The pill spins while anything runs; waiting or asking alone shows that glyph instead.
        let status: SubagentStrip.Status = strip.rows.contains { $0.status == .running } ? .running
            : strip.rows.first { !$0.finished }?.status ?? .running
        if status != glyphStatus {
            glyphStatus = status
            glyph.removeFromSuperview()
            glyph = SubagentStripGlyph.make(status, size: 12)
            row.addSubview(glyph)
        }
        var kept: [String: (icon: NSView, count: LabelView)] = [:]
        for g in groups {
            let views = groupViews.removeValue(forKey: g.instanceId) ?? {
                let icon = Self.icon(driver: g.driver, name: providers.first { $0.instanceId == g.instanceId }?.name ?? g.driver)
                let count = glassLabel("", font: SB.tabular(12, .medium), color: words.color, lineHeight: 16)
                row.addSubview(icon)
                row.addSubview(count)
                return (icon, count)
            }()
            views.count.text = "\(g.count)"
            kept[g.instanceId] = views
        }
        groupViews.values.forEach { $0.icon.removeFromSuperview(); $0.count.removeFromSuperview() }
        groupViews = kept
        // Under Redesign the pill's width animates when a group leaves or a count gains or loses a digit; a count
        // that keeps its digits changes in place, and a new group just appears.
        func shape(_ g: [SubagentStrip.PillGroup]) -> [String] { g.map { "\($0.instanceId):\(String($0.count).count)" } }
        animateIcons = window != nil && !Motion.reduced && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
            && !old.isEmpty && shape(old) != shape(groups) && Set(groups.map(\.instanceId)).isSubset(of: old.map(\.instanceId))
        let description = strip.pillDescription(order: providers, driverName: SidebarProviderUpdatePillModel.displayName)
        row.setTooltip(description)
        accessibilityText = description
        updateAccessibility()
        needsLayout = true
        superview?.needsLayout = true
    }

    private var accessibilityText = ""
    /// The visible groups as "driver count", then "+N" when some fold, for tests.
    var shownSlots: [String] {
        groups.compactMap { g in groupViews[g.instanceId].flatMap { $0.icon.isHidden ? nil : "\(g.driver) \($0.count.text)" } }
            + (more.isHidden ? [] : [more.text])
    }

    /// A provider's glyph at the pill's size, or the bot for a driver without one.
    static func icon(driver: String, name: String) -> NSView {
        let color = Themed.color(\.mutedForeground)
        let v = ProviderIcon.glyphDrivers.contains(driver)
            ? ProviderIcon.make(driver: driver, displayName: name, size: icon, color: color, model: true)
            : IconView(name: .bot, size: icon, strokeColor: color)
        v.setAccessibilityElement(false)
        return v
    }

    private var currentFit: Fit {
        Self.fit(counts: groups.map(\.count), waiting: strip.parentWaiting, maxWidth: maxWidth, wordsWidth: ceil(words.textWidth),
                 textWidth: measure)
    }

    private func measure(_ text: String) -> CGFloat {
        probe.text = text
        return ceil(probe.textWidth)
    }

    public var preferredWidth: CGFloat {
        Self.width(currentFit, counts: groups.map(\.count), wordsWidth: ceil(words.textWidth), textWidth: measure)
    }

    private func updateAccessibility() {
        row.setAccessibilityLabel(accessibilityText + (expanded ? ". Hide subagents." : ". Show subagents."))
    }

    private func restyle() {
        let strong = expanded || row.state.hovered
        Motion.transitioning(window == nil ? [] : .colors, duration: 0.2) {
            for l in [words, more] + groupViews.values.map(\.count) { l.color = strong ? Themed.color(\.foreground) : Themed.color(\.mutedForeground) }
            for c in [chevronUp, chevronDown] { c.strokeColor = strong ? Themed.color(\.foreground) : Themed.color(\.mutedForeground) }
        }
        chevronUp.isHidden = expanded
        chevronDown.isHidden = !expanded
        updateAccessibility()
    }

    public override func layout() {
        super.layout()
        let fit = currentFit
        row.frame = NSRect(x: Self.padX, y: ((bounds.height - 24) / 2).rounded(), width: max(0, bounds.width - 2 * Self.padX), height: 24)
        glyph.frame = NSRect(x: 6, y: 6, width: 12, height: 12)
        var x = Self.glyphColumn
        words.isHidden = !fit.words
        if fit.words {
            words.frame = NSRect(x: x, y: 4, width: ceil(words.textWidth), height: 16)
            x = words.frame.maxX + Self.gap
        }
        for (i, g) in groups.enumerated() {
            guard let v = groupViews[g.instanceId] else { continue }
            let hidden = i >= fit.shown
            v.icon.isHidden = hidden
            v.count.isHidden = hidden
            guard !hidden else { continue }
            v.icon.frame = NSRect(x: x, y: 6, width: Self.icon, height: Self.icon)
            x += Self.icon + Self.iconToCount
            let w = ceil(v.count.textWidth)
            v.count.frame = NSRect(x: x, y: 4, width: w, height: 16)
            x += w + Self.groupGap
        }
        more.isHidden = fit.more == 0
        if fit.more > 0 {
            more.text = "+\(fit.more)"
            more.frame = NSRect(x: x, y: 4, width: ceil(more.textWidth), height: 16)
            x = more.frame.maxX + Self.groupGap
        }
        x -= Self.groupGap
        let chevron = NSRect(x: x + Self.gap, y: 6, width: Self.chevron, height: Self.chevron)
        chevronUp.frame = chevron
        chevronDown.frame = chevron
    }

    /// After a group left or a count changed its digits under Redesign, the next frame the row gives the pill
    /// animates, and so does the layout under it, so the groups close up as the pill narrows. Each frame ends on its resting value.
    public override var frame: NSRect {
        get { super.frame }
        set {
            guard animateIcons else { super.frame = newValue; return }
            animateIcons = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = RedesignTokens.Motion.fast
                ctx.timingFunction = RedesignTokens.Motion.curve
                ctx.allowsImplicitAnimation = true
                CATransaction.begin()
                CATransaction.setAnimationDuration(RedesignTokens.Motion.fast)
                CATransaction.setAnimationTimingFunction(RedesignTokens.Motion.curve)
                super.frame = newValue
                needsLayout = true
                layoutSubtreeIfNeeded()
                CATransaction.commit()
            }
        }
    }
}

@MainActor
enum SubagentStripGlyph {
    /// The spinner only while it works, a muted check once done, a red alert when it failed.
    static func make(_ status: SubagentStrip.Status, size: CGFloat) -> NSView {
        let muted = Themed.color(\.mutedForeground)
        let v: NSView = switch status {
        case .running: SpinnerView(size: .xs, tone: .muted)
        case .waiting: IconView(name: .circleDotDashed, size: size, strokeColor: muted)
        case .needsInput: IconView(name: .messageCircleQuestion, size: size, strokeColor: Themed.color(\.warning))
        case .done: IconView(name: .check, size: size, strokeColor: Themed.color(\.mutedForeground, 0.7))
        case .failed: IconView(name: .circleAlert, size: size, strokeColor: Themed.color(\.error))
        }
        v.setAccessibilityElement(false)
        return v
    }
}
