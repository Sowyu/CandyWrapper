import AppKit
import DesignSystem
import T3Protocol

/// One row of the card's Usage limits or Context window section (4928 ThreadDetailsUsage.tsx:226-300): a label,
/// a 3pt bar with an optional tick, and the value. Usage rows open the Usage page.
public struct ThreadDetailsUsageRow: Equatable, Sendable {
    public enum Tone: Sendable { case error, warning }
    public var label: String
    /// 0 to 100; nil hides the bar and lets the value take its column.
    public var fill: Double?
    public var tone: Tone?
    /// A marker on the bar, 0 to 100.
    public var tick: Double?
    public var value: String
    public var tooltip: [String]
    public var muted = false
    public var opensUsage = false
    /// A weekly window, which a folded group header names (6316 ThreadDetailsUsage.tsx:124-132).
    public var weekly = false
    /// Only the folded header shows it; opened, its per-account rows stand in for it.
    public var foldedOnly = false
    public init(label: String, fill: Double?, tone: Tone?, tick: Double? = nil, value: String, tooltip: [String],
                muted: Bool = false, opensUsage: Bool = false) {
        self.label = label; self.fill = fill; self.tone = tone; self.tick = tick; self.value = value; self.tooltip = tooltip
        self.muted = muted; self.opensUsage = opensUsage
    }

    /// `ThreadDetailsContext` (ThreadDetailsUsage.tsx:84-155): tokens against the limit, the auto-compact tick.
    public static func context(_ u: ThreadContextWindowUsage) -> ThreadDetailsUsageRow {
        let maximum = u.maximum.flatMap { $0 > 0 ? $0 : nil }
        let used = maximum != nil ? u.percentage.map { Int($0.rounded()) } : nil
        let threshold = u.autoCompactThreshold
        let tick = maximum.flatMap { m in threshold.flatMap { $0 > 0 && $0 < m ? $0 / m * 100 : nil } }
        let usedTokens = ThreadContextWindowUsage.tokens(u.used)
        func grouped(_ v: Double) -> String { Int(v).formatted(.number.locale(Locale(identifier: "en_US"))) }
        var tooltip = [used.map { "Context: \($0)% used" } ?? "Context: \(usedTokens) tokens used"]
        if let maximum { tooltip.append("\(grouped(u.used)) of \(grouped(maximum)) tokens") }
        if let threshold, threshold > 0 { tooltip.append("Compacts automatically at about \(grouped(threshold)) tokens.") }
        return ThreadDetailsUsageRow(label: "Context", fill: used.map(Double.init),
                                     tone: used.flatMap { $0 >= 90 ? .error : $0 >= 80 ? .warning : nil }, tick: tick,
                                     value: maximum.map { "\(usedTokens) / \(ThreadContextWindowUsage.tokens($0))" } ?? usedTokens,
                                     tooltip: tooltip, muted: true)
    }

    /// `LimitRow` (5258 ThreadDetailsUsage.tsx:185-233): room left, the time left as the tick, the pace and reset.
    /// An HTTP quota's row names its account under the first line.
    /// With "Show usage consumed" the bar, tick, value and first tooltip line count used (6316 ThreadDetailsUsage.tsx:416-506);
    /// the tone still follows what is left.
    public static func limit(_ w: UsageLimitWindow, nowMs: Int64, accountLabel: String? = nil, showUsed: Bool = false) -> ThreadDetailsUsageRow {
        let left = UsageLimitsLogic.remainingPercent(w)
        let shown = UsageLimitsLogic.displayPercent(left, showUsed: showUsed)
        let elapsed = UsageLimitsLogic.elapsedShare(w, nowMs: nowMs)
        let timeLeft = elapsed.map { Int(((1 - $0) * 100).rounded()) }  // `paceRemainingPercent`
        var tooltip = [showUsed ? "\(w.label): \(shown)% used" : "\(w.label): \(left)% left"]
        if let accountLabel { tooltip.append(accountLabel) }
        if let pace = UsageLimitsLogic.pace(w, nowMs: nowMs), let timeLeft {
            tooltip.append("\(paceWord(pace)) · \(timeLeft)% of the window left")
        }
        if let reset = w.resetsAt.flatMap(T3Timestamp.parseEpochMs), reset > nowMs {
            tooltip.append("Resets in \(UsageLimitsLogic.duration(Double(reset - nowMs))) · \(resetTime(reset))")
        }
        return ThreadDetailsUsageRow(label: w.label, fill: Double(shown), tone: tone(left),
                                     tick: timeLeft.map { Double(UsageLimitsLogic.displayPercent($0, showUsed: showUsed)) },
                                     value: "\(shown)%", tooltip: tooltip, opensUsage: true)
    }

    /// `PoolRow` (5258 ThreadDetailsUsage.tsx:235-293): a hub pool's room left across its accounts, the next
    /// reset that restores something, and the hubs it reads.
    public static func pool(_ w: UsageLimitPoolWindow, nowMs: Int64, showUsed: Bool = false) -> ThreadDetailsUsageRow {
        let left = w.remainingPercent
        let shown = UsageLimitsLogic.displayPercent(left, showUsed: showUsed)
        let accounts = w.members.count
        let from = UsageLimitsLogic.poolSources(w)
        let sources = from.hubs + (from.signedIn ? ["Signed-in accounts"] : [])
        let figure = showUsed ? "\(shown)% used" : "\(left)% left"
        var tooltip = [accounts > 1 ? "\(w.label): \(figure) across \(accounts) accounts" : "\(w.label): \(figure)"]
        // Hub pools carry the mean time left too, for the tooltip and the pace tick (#44160).
        if let pace = w.pace, let t = w.paceRemainingPercent { tooltip.append("\(paceWord(pace)) · \(t)% of the window left") }
        if let next = UsageLimitsLogic.nextPoolReset(w, nowMs: nowMs), let at = next.window.resetsAt.flatMap(T3Timestamp.parseEpochMs) {
            let duration = UsageLimitsLogic.duration(Double(next.at - nowMs)), time = resetTime(at)
            tooltip.append(accounts > 1 ? "+\(next.restoresPercent)% in \(duration) · \(time)" : "Resets in \(duration) · \(time)")
        }
        if !sources.isEmpty { tooltip.append("From \(sources.joined(separator: ", "))") }
        return ThreadDetailsUsageRow(label: w.label, fill: Double(shown), tone: tone(left),
                                     tick: w.paceRemainingPercent.map { Double(UsageLimitsLogic.displayPercent($0, showUsed: showUsed)) },
                                     value: "\(shown)%", tooltip: tooltip, opensUsage: true)
    }

    /// `limitTone`.
    static func tone(_ left: Int) -> Tone? { left <= 10 ? .error : left <= 20 ? .warning : nil }

    static func paceWord(_ pace: UsageLimitPace) -> String {
        switch pace { case .ahead: "Ahead of pace"; case .on: "On pace"; case .under: "Under pace" }
    }

    // ponytail: the reset time is a short local time; T3's formatUpcomingTimestamp adds the day when it isn't today
    static func resetTime(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened)
    }

    /// `ThreadDetailsUsage` (5258 ThreadDetailsUsage.tsx:58-91): a hub pool's rows or the instance's windows (one
    /// "Limits · Unavailable" row with the reason), then the instance's HTTP quotas. With quotas, an instance
    /// whose own limits are unavailable shows only the quotas.
    public static func limits(instanceId: String?, model: String? = nil, providers: [ServerProvider], sources: [UsageLimitSourceSnapshot],
                              nowMs: Int64, showUsed: Bool = false) -> [ThreadDetailsUsageRow] {
        let resolved = UsageLimitsLogic.threadDetailsLimits(instanceId: instanceId, model: model, providers: providers, sources: sources, nowMs: nowMs)
        let quotas = UsageLimitsLogic.threadHttpQuotas(instanceId: instanceId, sources: sources)
        var rows: [ThreadDetailsUsageRow] = []
        switch resolved {
        case .pool(let windows):
            let driver = providers.first { $0.instanceId.rawValue == instanceId }?.driver
            rows = windows.flatMap { w -> [ThreadDetailsUsageRow] in
                var row = pool(w, nowMs: nowMs, showUsed: showUsed)
                row.weekly = w.kind == "weekly" && (driver != "claudeAgent" || w.id == "seven_day")
                // A weekly pool over several accounts folds to their average, each account counted once, and opens
                // to one row per account (6347 ThreadDetailsUsage.tsx:414-438, #55339).
                let members = w.kind == "weekly" && w.columns.count > 1 ? w.members : []
                guard !members.isEmpty else { return [row] }
                let used = members.reduce(0.0) { $0 + ($1.window?.usedPercent ?? 0) } / Double(members.count)
                let left = Int((100 - used).rounded())
                let shown = UsageLimitsLogic.displayPercent(left, showUsed: showUsed)
                row.fill = Double(shown); row.value = "\(shown)%"; row.tone = tone(left)
                row.foldedOnly = true
                // ponytail: the account shows as text after the label; T3 draws an email as its initials chip.
                return [row] + members.compactMap { m in
                    guard let mw = m.window else { return nil }
                    var r = limit(mw, nowMs: nowMs, showUsed: showUsed)
                    r.label = [w.label, m.account.displayName ?? m.account.email].compactMap { $0 }.joined(separator: " ")
                    r.opensUsage = true
                    return r
                }
            }
        case .instance(let limits):
            if let notice = UsageLimitsLogic.notice(limits) {
                if quotas.isEmpty {
                    rows = [ThreadDetailsUsageRow(label: "Limits", fill: nil, tone: nil, value: "Unavailable", tooltip: [notice], opensUsage: true)]
                }
            } else {
                // Only native Claude windows use seven_day to tell the general allowance apart.
                let driver = providers.first { $0.instanceId.rawValue == instanceId }?.driver
                rows = limits.windows.map { w in
                    var row = limit(w, nowMs: nowMs, showUsed: showUsed)
                    row.weekly = w.kind == "weekly" && (driver != "claudeAgent" || w.id == "seven_day")
                    return row
                }
            }
        case nil: break
        }
        return rows + quotas.map { q in
            var row = limit(q.window, nowMs: nowMs, accountLabel: q.accountLabel, showUsed: showUsed)
            row.weekly = q.window.kind == "weekly"
            return row
        }
    }
}

/// A `ThreadDetailsSection` of usage rows: `px-2 pt-2 pb-2.5` under the `border/65` rule, the rows in a shared
/// `grid-cols-[auto_minmax(3rem,1fr)_auto] gap-x-3` so labels and values line up.
public final class ThreadDetailsUsageSectionView: DSView {
    public var rows: [ThreadDetailsUsageRow] = [] { didSet { if rows != oldValue { rebuild() } } }
    /// Draws the rule over the section (a section shows above it).
    public var separated = true { didSet { rule.isHidden = !separated } }
    public var onOpenUsage: (@MainActor () -> Void)?
    private var views: [RowView] = []
    private let rule = CALayer()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        rule.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(rule)
    }

    public var isEmpty: Bool { rows.isEmpty }
    public var preferredHeight: CGFloat {
        guard !rows.isEmpty else { return 0 }
        let listed = CGFloat(rows.count { !$0.foldedOnly })
        guard group != nil else { return 1 + 8 + listed * 24 + 10 }
        return 1 + 8 + 32 + (collapsed ? 0 : 2 + listed * 24) + 10
    }

    /// The usage limits fold under a header per provider (6316 ThreadDetailsUsage.tsx:181-265, #55118): its name,
    /// while folded the weekly window's label and its figure (or up to two figures and "+N"), and a chevron.
    /// `key` stores the folded state per machine and provider instance, on this device.
    public struct Group: Equatable, Sendable {
        public var key: String, driver: String?, label: String
        public init(key: String, driver: String?, label: String) { self.key = key; self.driver = driver; self.label = label }
    }
    public var group: Group? { didSet { if group != oldValue { rebuild() } } }
    /// Called when a header folds or opens, so the card takes the new height.
    public var onResize: (@MainActor () -> Void)?
    private var header: UsageGroupHeader?
    static let collapsedKey = "threadDetailsCollapsedLimits"
    /// Folded unless stored otherwise when the group has a weekly window (`collapsed[key] ?? Boolean(weekly)`).
    var collapsed: Bool {
        guard let group else { return false }
        let stored = UserDefaults.standard.dictionary(forKey: Self.collapsedKey)?[group.key] as? Bool
        return stored ?? rows.contains(where: \.weekly)
    }
    private func setCollapsed(_ on: Bool) {
        guard let group else { return }
        var stored = UserDefaults.standard.dictionary(forKey: Self.collapsedKey) ?? [:]
        stored[group.key] = on
        UserDefaults.standard.set(stored, forKey: Self.collapsedKey)
        rebuild()
        onResize?()
    }

    /// The header's figures while folded: the weekly window alone, else every window, or the first two past three.
    static func summary(_ rows: [ThreadDetailsUsageRow]) -> (shown: [ThreadDetailsUsageRow], overflow: Int) {
        let weekly = rows.filter(\.weekly)
        if let first = weekly.first { return ([first], weekly.count - 1) }
        let shown = rows.count > 3 ? Array(rows.prefix(2)) : rows
        return (shown, rows.count - shown.count)
    }

    private func rebuild() {
        header?.removeFromSuperview()
        header = nil
        if let group, !rows.isEmpty {
            let h = UsageGroupHeader(group, rows: rows, collapsed: collapsed)
            h.action = { [weak self] in guard let self else { return }; self.setCollapsed(!self.collapsed) }
            addSubview(h)
            header = h
        }
        views.forEach { $0.removeFromSuperview() }
        views = rows.map { row in
            let v = RowView(row)
            if row.opensUsage { v.action = { [weak self] in self?.onOpenUsage?() } }
            addSubview(v)
            return v
        }
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        let labelWidth = views.map(\.labelWidth).max() ?? 0, valueWidth = views.map(\.valueWidth).max() ?? 0
        var y: CGFloat = 1 + 8
        if let header {
            header.frame = NSRect(x: 8, y: y, width: bounds.width - 16, height: 32)
            y += 32 + 2
        }
        let folded = header != nil && collapsed
        for v in views {
            v.isHidden = folded || v.row.foldedOnly
            if v.row.foldedOnly { continue }
            v.columns = (labelWidth, valueWidth)
            v.frame = NSRect(x: 8, y: y, width: bounds.width - 16, height: 24)
            y += 24
        }
    }

    public override func updateLayer() {
        super.updateLayer()
        rule.backgroundColor = Themed.color(\.border, 0.65).cgColor(in: self)
    }

    /// `UsageRow`: `h-6 rounded-lg px-2.5`, hover `black/3.5%` (dark `white/8%`), the tooltip on the left.
    final class RowView: ControlView {
        let row: ThreadDetailsUsageRow
        private let label: LabelView
        private let value: LabelView
        private let track = CALayer(), bar = CALayer(), mark = CALayer()
        private let fill = CALayer()
        var columns: (label: CGFloat, value: CGFloat) = (0, 0) { didSet { needsLayout = true } }

        init(_ row: ThreadDetailsUsageRow) {
            self.row = row
            label = LabelView(row.label, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            value = LabelView(row.value, font: DSFont.ui(12, weight: .medium).monospacedDigits, color: Themed.color(\.foreground, 0.8))
            super.init(frame: .zero)
            scalesWhenPressed = false
            wantsLayer = true
            label.lineHeight = 16
            value.lineHeight = 16
            label.truncates = true
            for l in [track, bar, mark, fill] { l.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()] }
            layer?.addSublayer(fill)
            track.cornerRadius = 1.5
            bar.cornerRadius = 1.5
            layer?.addSublayer(track)
            track.addSublayer(bar)
            track.addSublayer(mark)
            track.masksToBounds = false
            addSubview(label)
            addSubview(value)
            TooltipController.attach(to: self, text: (row.tooltip + (row.opensUsage ? ["Open usage"] : [])).joined(separator: "\n"))
            setAccessibilityLabel("\(row.label): \(row.value)")
            setAccessibilityRole(row.opensUsage ? .link : .group)
            restyle()
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        var labelWidth: CGFloat { min(112, ceil(label.textWidth) + 1) }  // `max-w-28`
        var valueWidth: CGFloat { row.fill == nil ? 0 : ceil(value.textWidth) + 1 }

        override var acceptsFirstResponder: Bool { false }
        override func resetCursorRects() { if row.opensUsage { addCursorRect(bounds, cursor: .pointingHand) } }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
        override func updateLayer() { super.updateLayer(); restyle() }

        private func restyle() {
            let dark = effectiveAppearance.isDark
            let hover = row.opensUsage ? state.hoverOrPressed : state.hovered
            let alpha: Double = state.active && row.opensUsage ? (dark ? 0.12 : 0.06) : hover ? (dark ? 0.08 : 0.035) : 0
            fill.backgroundColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).cgColor
            fill.cornerRadius = 8
            label.color = Themed.color(row.opensUsage && hover ? \.foreground : \.mutedForeground)
            track.backgroundColor = Themed.color(\.mutedForeground, dark ? 0.2 : 0.3).cgColor(in: self)
            let barColor: NSColor = switch row.tone {
            case .error: Themed.color(\.error)
            case .warning: Themed.color(\.warning)
            case nil: row.muted ? Themed.color(\.mutedForeground) : Themed.color(\.foreground, 0.8)
            }
            bar.backgroundColor = barColor.cgColor(in: self)
            mark.backgroundColor = Themed.color(\.foreground, 0.75).cgColor(in: self)
            value.color = switch row.tone {
            case .error: Themed.color(\.errorForeground)
            case .warning: Themed.color(\.warningForeground)
            case nil: row.fill == nil ? Themed.color(\.mutedForeground) : Themed.color(\.foreground, 0.8)
            }
        }

        override func layout() {
            super.layout()
            fill.frame = bounds
            let x0: CGFloat = 10, gap: CGFloat = 12
            label.frame = NSRect(x: x0, y: 4, width: columns.label, height: 16)
            let valueRight = bounds.width - 10
            if let f = row.fill {
                let vw = columns.value
                value.frame = NSRect(x: valueRight - vw, y: 4, width: vw, height: 16)
                value.alignment = .right
                let barX = x0 + columns.label + gap, barW = max(0, valueRight - vw - gap - barX)
                track.isHidden = false
                track.frame = CGRect(x: barX, y: 10.5, width: barW, height: 3)
                bar.isHidden = f <= 0
                bar.frame = CGRect(x: 0, y: 0, width: min(barW, max(6, barW * f / 100)), height: 3)  // `max(fill%, 6px)`
                mark.isHidden = row.tick == nil
                if let t = row.tick { mark.frame = CGRect(x: min(barW - 0.5, max(0.5, barW * t / 100)) - 0.5, y: -3, width: 1, height: 9) }
            } else {
                track.isHidden = true
                let x = x0 + columns.label + gap
                value.frame = NSRect(x: x, y: 4, width: max(0, valueRight - x), height: 16)
                value.alignment = .right
            }
        }
    }
}

/// A usage group's `CollapsibleTrigger` as a `ThreadDetailsControl` (`h-8 px-2.5 gap-2 rounded-lg`, hover
/// `black/3.5%`): the 16pt provider glyph, the name, the folded weekly label in `text-xs` muted, then at the right the
/// figures (`text-xs tabular-nums`, toned like the rows) and a 16pt muted chevron turned -90 degrees while folded.
final class UsageGroupHeader: ControlView {
    private let icon: NSView?
    private let label: LabelView
    private let detail: LabelView
    private var figures: [LabelView] = []
    private let chevron: IconView
    private let fill = CALayer()

    init(_ group: ThreadDetailsUsageSectionView.Group, rows: [ThreadDetailsUsageRow], collapsed: Bool) {
        icon = group.driver.map { ProviderIcon.make(driver: $0, displayName: group.label, size: 16, color: Themed.color(\.foreground)) }
        label = LabelView(group.label, font: DSFont.ui(13, weight: .medium), color: Themed.color(\.foreground))
        let summary = ThreadDetailsUsageSectionView.summary(rows)
        let weekly = summary.shown.first?.weekly == true
        detail = LabelView(collapsed && weekly ? summary.shown[0].label : "", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
        chevron = IconView(name: collapsed ? .chevronRight : .chevronDown, size: 16, strokeColor: Themed.color(\.mutedForeground))
        super.init(frame: .zero)
        scalesWhenPressed = false
        wantsLayer = true
        fill.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        fill.cornerRadius = 8
        layer?.addSublayer(fill)
        label.lineHeight = 20
        label.truncates = true
        detail.lineHeight = 16
        detail.truncates = true
        if collapsed {
            figures = summary.shown.map { row in
                let color: NSColor = switch row.tone {
                case .error: Themed.color(\.errorForeground)
                case .warning: Themed.color(\.warningForeground)
                case nil: Themed.color(\.foreground, 0.8)
                }
                return LabelView(row.value, font: DSFont.ui(12).monospacedDigits, color: color)
            }
            if summary.overflow > 0 { figures.append(LabelView("+\(summary.overflow)", font: DSFont.ui(12).monospacedDigits, color: Themed.color(\.mutedForeground))) }
            figures.forEach { $0.lineHeight = 16 }
        }
        for v in [icon, label, detail, chevron] as [NSView?] { v.map(addSubview) }
        figures.forEach(addSubview)
        setAccessibilityRole(.button)
        setAccessibilityLabel(group.label)
        setAccessibilityExpanded(!collapsed)
        figureGap = weekly ? 6 : 12
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// `gap-1.5` after a weekly figure, `gap-3` between several.
    private var figureGap: CGFloat = 12

    override var acceptsFirstResponder: Bool { false }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }

    override func updateLayer() {
        super.updateLayer()
        let dark = effectiveAppearance.isDark
        fill.backgroundColor = state.hoverOrPressed ? (dark ? NSColor.white : NSColor.black).withAlphaComponent(dark ? 0.08 : 0.035).cgColor : nil
    }

    override func layout() {
        super.layout()
        fill.frame = bounds
        var right = bounds.width - 10
        chevron.frame = NSRect(x: right - 16, y: 8, width: 16, height: 16)
        right -= 16 + 8
        for f in figures.reversed() {
            let w = ceil(f.textWidth) + 1
            f.frame = NSRect(x: right - w, y: 8, width: w, height: 16)
            right -= w + figureGap
        }
        right += figureGap - 8
        var x: CGFloat = 10
        if let icon { icon.frame = NSRect(x: x, y: 8, width: 16, height: 16); x += 16 + 8 }
        let lw = min(ceil(label.textWidth) + 1, max(0, right - x))
        label.frame = NSRect(x: x, y: 6, width: lw, height: 20)
        let dx = label.frame.maxX + 6
        detail.frame = NSRect(x: dx, y: 9, width: max(0, min(ceil(detail.textWidth) + 1, right - dx)), height: 16)
    }
}
