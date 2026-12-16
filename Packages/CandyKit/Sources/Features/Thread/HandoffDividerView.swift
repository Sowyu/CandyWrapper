import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `HandoffRow` (chat/V2LifecycleRow.tsx:823-869 at 6316): a `TimelineSystemDivider` labeled "Context handoff", or
/// "Context handoff pending" in the timeline footer while the composer's model needs one, with the source models, an
/// arrow and the target model, `centerDetail`, `danger` when failed.
///
/// The default themes draw it as a system row (`SystemRowView`, #53247): 16pt icon, 14pt label, the models after it at
/// 70%. Redesign keeps the centered pill between two rules, 40pt: `py-2` around the 24pt pill.
@MainActor
final class HandoffDividerView: DSView {
    /// Redesign's pill height.
    static let height: CGFloat = 40

    private let leftRule = FillView(), rightRule = FillView()
    private var icon = IconView(name: .arrowRightLeft, size: 12)
    private let label = LabelView("", font: TL.font(11, .medium))
    /// The detail's `opacity-70` span.
    private let detail = DSView()
    private var parts: [(view: NSView, width: CGFloat, gap: CGFloat, label: LabelView?)] = []
    private var endpoints: HandoffEndpoints?
    private var providers: [ServerProvider] = []
    private var failed = false
    private var builtSystem: Bool?
    private var pending = false

    /// The default themes' work-row look.
    private var system: Bool { !ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
    var preferredHeight: CGFloat { system ? 4 + 2 + 24 + 2 + 4 : Self.height }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for r in [leftRule, rightRule] { r.fill = TL.c(\.border, 0.7); addSubview(r) }
        detail.alphaValue = 0.7
        for v in [icon, label, detail] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let endpoints, builtSystem != system { configure(endpoints, providers: providers, pending: pending, failed: failed) }
    }

    func configure(_ endpoints: HandoffEndpoints, providers: [ServerProvider], pending: Bool = false, failed: Bool = false) {
        let system = self.system
        self.pending = pending
        if builtSystem != system {
            icon.removeFromSuperview()
            icon = IconView(name: .arrowRightLeft, size: system ? 16 : 12)
            addSubview(icon)
        }
        label.font = system ? TL.font(14) : TL.font(11, .medium)
        label.lineHeight = system ? 24 : 16
        label.text = pending ? "Context handoff pending" : "Context handoff"
        let tone = failed ? TL.c(\.destructive) : system ? TL.c(\.secondaryLabel) : TL.c(\.mutedForeground)
        label.color = tone
        icon.strokeColor = failed ? TL.c(\.destructive) : system ? TL.c(\.iconMuted) : TL.c(\.mutedForeground)
        for r in [leftRule, rightRule] { r.isHidden = system }
        guard endpoints != self.endpoints || providers != self.providers || failed != self.failed || builtSystem != system else { return }
        self.endpoints = endpoints
        self.providers = providers
        self.failed = failed
        builtSystem = system
        parts.forEach { $0.view.removeFromSuperview() }
        parts = []
        let size: CGFloat = system ? 14 : 11
        for (i, endpoint) in endpoints.from.enumerated() {
            if i > 0 {
                // `ml-0.5` on the comma.
                let comma = LabelView(",", font: TL.font(size), color: tone)
                comma.lineHeight = system ? 24 : 16
                parts.append((comma, ceil(comma.textWidth), 2, nil))
            }
            appendEndpoint(endpoint, tone: tone, gap: i > 0 ? 6 : 0, system: system)
        }
        if !endpoints.from.isEmpty { parts.append((IconView(name: .arrowRight, size: 12, strokeColor: tone), 12, 6, nil)) }
        appendEndpoint(endpoints.to, tone: tone, gap: endpoints.from.isEmpty ? 0 : 6, system: system)
        parts.forEach { detail.addSubview($0.view) }
        needsLayout = true
    }

    /// `HandoffEndpoint` (V2LifecycleRow.tsx:871-925): the instance's glyph and the model's trigger name, `font-medium`,
    /// in the provider's brand color, else the model slug, else the instance name. Hover shows "<instance> · <model>".
    private func appendEndpoint(_ endpoint: HandoffEndpoints.Endpoint, tone: NSColor, gap: CGFloat, system: Bool) {
        let provider = providers.first { $0.instanceId == endpoint.instanceId }
        let entry = ProviderCatalog(providers).entry(endpoint.instanceId)
        let model = endpoint.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = entry?.displayName ?? endpoint.instanceId.rawValue
        let text = model.flatMap { m in entry?.models.first { $0.slug == m }.map(ModelNames.trigger) }
            ?? (model?.isEmpty == false ? model! : name)
        let driver = provider?.driver ?? endpoint.instanceId.rawValue
        let box = DSView()
        let glyphSize: CGFloat = system ? 14 : 12, lineHeight: CGFloat = system ? 24 : 16
        let glyph = ProviderIcon.make(driver: driver, displayName: name, size: glyphSize, color: tone)
        glyph.frame = NSRect(x: 0, y: (lineHeight - glyphSize) / 2, width: glyphSize, height: glyphSize)
        let l = LabelView(text, font: TL.font(system ? 14 : 11, .medium), color: Self.brandColor(driver) ?? tone)
        l.lineHeight = lineHeight
        box.addSubview(glyph)
        box.addSubview(l)
        box.setTooltip("\(name) · \(text)")
        let glyphGap: CGFloat = system ? 6 : 4
        parts.append((box, glyphSize + glyphGap + ceil(l.textWidth), gap, l))
    }

    /// `providerTextColor` (chat/ProviderInstanceIcon.tsx:23-43).
    static func brandColor(_ driver: String) -> NSColor? {
        switch driver {
        case "codex": NSColor(name: nil) { $0.isDark ? .white : .black }
        case "claudeAgent": NSColor(srgbRed: 0xd9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        case "antigravity": NSColor(srgbRed: 0x5b / 255, green: 0x87 / 255, blue: 0xbf / 255, alpha: 1)
        default: nil
        }
    }

    override func layout() {
        super.layout()
        if builtSystem == true { layoutSystem() } else { layoutPill() }
    }

    /// The parts flush left from `x`, each shrunk evenly by `cut` when they overflow.
    private func layoutParts(lineHeight: CGFloat, glyph: CGFloat, glyphGap: CGFloat, cut: CGFloat) {
        var px: CGFloat = 0
        for part in parts {
            px += part.gap
            let w = part.label == nil ? part.width : max(glyph + glyphGap, part.width - cut)
            part.view.frame = part.view is IconView ? NSRect(x: px, y: (lineHeight - 12) / 2, width: 12, height: 12)
                : NSRect(x: px, y: 0, width: w, height: lineHeight)
            part.label?.frame = NSRect(x: glyph + glyphGap, y: 0, width: max(0, w - glyph - glyphGap), height: lineHeight)
            px += w
        }
    }

    // ponytail: endpoint names shrink evenly when the lane is too narrow, where T3 wraps them; wrap if long model names show up
    private func cut(room: CGFloat, total: inout CGFloat) -> CGFloat {
        let labelled = parts.filter { $0.label != nil }
        let excess = max(0, total - room), cut = labelled.isEmpty ? 0 : ceil(excess / CGFloat(labelled.count))
        if excess > 0 { total -= cut * CGFloat(labelled.count) }
        return cut
    }

    /// `py-1`, `px-0.5 py-0.5`, the 24pt icon slot, `gap-1.5`, the label, then the models `gap-1.5` after it.
    private func layoutSystem() {
        let top: CGFloat = 4 + 2
        icon.frame = NSRect(x: 6, y: top + 4, width: 16, height: 16)
        let lw = ceil(label.textWidth) + 1
        label.frame = NSRect(x: 32, y: top, width: min(lw, max(0, bounds.width - 34)), height: 24)
        var dw = parts.reduce(0) { $0 + $1.gap + $1.width }
        let cut = cut(room: max(0, bounds.width - label.frame.maxX - 6 - 2), total: &dw)
        detail.frame = NSRect(x: label.frame.maxX + 6, y: top, width: dw, height: 24)
        layoutParts(lineHeight: 24, glyph: 14, glyphGap: 6, cut: cut)
    }

    private func layoutPill() {
        // `gap-1.5 rounded-full px-2 py-1` centered between two rules with `gap-2`; the detail follows the label
        // with `gap-1.5` and no separator.
        let lw = ceil(label.textWidth)
        var dw = parts.reduce(0) { $0 + $1.gap + $1.width }
        let iconSpace: CGFloat = 12 + 6
        let cut = cut(room: max(0, bounds.width - 32 - (8 + iconSpace + lw + 6 + 8)), total: &dw)
        let pw = 8 + iconSpace + lw + (parts.isEmpty ? 0 : 6 + dw) + 8
        let x = ((bounds.width - pw) / 2).rounded()
        let top = (bounds.height - 24) / 2
        leftRule.frame = NSRect(x: 0, y: top + 12, width: max(0, x - 8), height: 1)
        rightRule.frame = NSRect(x: x + pw + 8, y: top + 12, width: max(0, bounds.width - x - pw - 8), height: 1)
        icon.frame = NSRect(x: x + 8, y: top + 6, width: 12, height: 12)
        label.frame = NSRect(x: x + 8 + iconSpace, y: top + 4, width: lw, height: 16)
        detail.frame = NSRect(x: label.frame.maxX + 6, y: top + 4, width: dw, height: 16)
        layoutParts(lineHeight: 16, glyph: 12, glyphGap: 4, cut: cut)
    }
}
