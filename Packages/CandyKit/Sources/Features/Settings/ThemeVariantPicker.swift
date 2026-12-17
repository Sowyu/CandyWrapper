import AppKit
import DesignSystem

/// `variantNavigation` of ThemeLibraryCard (ThemeSettings.tsx:113-121 at 6360): a collection's variants, one option
/// per variant and appearance.
struct ThemeVariantNavigation {
    struct Option: Equatable {
        var themeIndex: Int
        var label: String
        var activeModes: [ThemeAppearance]
        var preview: ThemeCardDefinition.Preview
    }
    var collectionId: String
    var collectionLabel: String
    var options: [Option]
    var onSelectAndUse: @MainActor (Int, ThemeAppearance) -> Void

    /// `collectionVariantLabels` (ThemeSettings.tsx:67-80): each label without the words every label starts with,
    /// keeping at least the last word.
    static func variantLabels(_ labels: [String]) -> [String] {
        guard !labels.isEmpty else { return [] }
        let words = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).map(String.init) }
        let firstWords = words[0]
        let shared = firstWords.indices.first { i in
            words.contains { i >= $0.count || $0[i].lowercased() != firstWords[i].lowercased() }
        }
        let prefix = shared ?? (firstWords.count - 1)
        return labels.indices.map { i in
            let short = words[i].dropFirst(max(0, prefix)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return short.isEmpty ? labels[i] : short
        }
    }
}

/// The light and dark variant pickers of a collection card (ThemeSettings.tsx:163-317): a 56pt trigger per
/// appearance at ±52pt from the middle, its variant's name under it with a `+N` count, and on hover or focus the
/// appearance's variants fanning out above it. Escape closes an open fan before it reaches Settings (#44807).
final class ThemeVariantPickerView: DSView, RouteModalEscapeHandler {
    struct Group {
        let mode: ThemeAppearance
        let options: [ThemeVariantNavigation.Option]
        let selected: ThemeVariantNavigation.Option
        let trigger: ThemeCircleButton
        let name: LabelView
        let count: ThemeVariantCountView?
        let children: [ThemeVariantOptionButton]
    }

    private(set) var groups: [Group] = []
    /// `radialModeOpen`.
    private(set) var openMode: ThemeAppearance?
    private var tracking: NSTrackingArea?
    let collectionId: String

    init(_ nav: ThemeVariantNavigation) {
        collectionId = nav.collectionId
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Light and dark theme variants")
        for mode in ThemeAppearance.allCases {
            let options = nav.options.filter { $0.preview.mode == mode }
            guard let selected = options.first(where: { $0.activeModes.contains(mode) }) ?? options.first else { continue }
            let isActive = selected.activeModes.contains(mode)
            let trigger = ThemeCircleButton(mode: mode, colors: selected.preview.colors, label: selected.label, side: 56)
            trigger.isPicked = isActive
            let modeName = mode == .light ? "light" : "dark"
            trigger.setAccessibilityLabel(options.count > 1
                ? "Choose \(modeName) variant, \(options.count) options, currently \(selected.label)"
                : "Use \(modeName) variant, currently \(selected.label)")
            TooltipController.attach(to: trigger, text: "\(mode == .light ? "Light" : "Dark"): \(selected.label)")
            trigger.action = { nav.onSelectAndUse(selected.themeIndex, mode) }
            trigger.onEngage = { [weak self] in self?.setOpen(mode) }
            trigger.onBlur = { [weak self] in self?.focusLeft() }
            // `text-2xs font-medium text-foreground`, `max-w-24 truncate`.
            let name = LabelView(selected.label, font: DSFont.ui(11, weight: .medium), color: Themed.color(\.foreground))
            name.lineHeight = 16
            let count = options.count > 1 ? ThemeVariantCountView("+\(options.count - 1)") : nil
            let children: [ThemeVariantOptionButton] = options.count > 1 ? options.enumerated().map { index, option in
                let active = option.activeModes.contains(mode)
                let child = ThemeVariantOptionButton(preview: option.preview, index: index, isActive: active)
                child.setAccessibilityLabel("Use \(option.label) for \(modeName) mode\(active ? ", currently active" : "")")
                TooltipController.attach(to: child, text: "Use \(option.label) for \(modeName) mode")
                child.action = { nav.onSelectAndUse(option.themeIndex, mode) }
                child.onEngage = { [weak self] in self?.setOpen(mode) }
                child.onBlur = { [weak self] in self?.focusLeft() }
                return child
            } : []
            groups.append(Group(mode: mode, options: options, selected: selected, trigger: trigger, name: name, count: count, children: children))
        }
        // z order: the names, then the triggers (`z-20`), then the options (`z-30`).
        for g in groups { addSubview(g.name); if let c = g.count { addSubview(c) } }
        for g in groups { addSubview(g.trigger) }
        for g in groups { g.children.forEach(addSubview) }
    }

    /// `rootOffsetX`.
    static func rootOffset(_ mode: ThemeAppearance) -> CGFloat { mode == .light ? -52 : 52 }

    /// An option's offset from the middle when open, and from the trigger's top: `progress * 68` across and
    /// `|progress| * 10` down.
    static func childOffset(_ mode: ThemeAppearance, index: Int, count: Int) -> CGPoint {
        let progress = CGFloat(index) / CGFloat(count - 1) - 0.5
        return CGPoint(x: rootOffset(mode) + progress * 68, y: abs(progress) * 10)
    }

    func setOpen(_ mode: ThemeAppearance?, animated: Bool = true) {
        guard openMode != mode else { return }
        openMode = mode
        for g in groups {
            let open = g.mode == mode
            for child in g.children { child.setOpen(open, animated: animated && window != nil && !Motion.reduced) }
        }
    }

    /// `onBlurCapture`: focus that leaves the group closes the fan. The next responder is known only after the change.
    private func focusLeft() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if let v = window.firstResponder as? NSView, v.isDescendant(of: self) { return }
            self.setOpen(nil)
        }
    }

    /// Escape with an open fan of two or more options closes it and puts focus back on its trigger.
    func takeRouteModalEscape() -> Bool {
        guard let mode = openMode, let g = groups.first(where: { $0.mode == mode }), g.options.count > 1 else { return false }
        if window?.firstResponder !== g.trigger { window?.makeFirstResponder(g.trigger) }
        setOpen(nil)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    /// `onMouseLeave`.
    override func mouseExited(with event: NSEvent) { setOpen(nil) }

    override func layout() {
        super.layout()
        let mid = bounds.width / 2
        for g in groups {
            let cx = mid + Self.rootOffset(g.mode)
            // `absolute left-1/2 top-2 size-14`.
            g.trigger.frame = NSRect(x: cx - 28, y: 8, width: 56, height: 56)
            // `absolute bottom-0 max-w-24 inline-flex gap-1`: the name, then the count.
            let countWidth = g.count.map { $0.intrinsicContentSize.width + 4 } ?? 0
            let nameWidth = min(ceil(g.name.textWidth), 96 - countWidth)
            let x = cx - (nameWidth + countWidth) / 2
            g.name.frame = NSRect(x: x, y: bounds.height - 16, width: nameWidth, height: 16)
            if let count = g.count {
                let size = count.intrinsicContentSize
                count.frame = NSRect(x: x + nameWidth + 4, y: bounds.height - 16 + (16 - size.height) / 2, width: size.width, height: size.height)
            }
            for (i, child) in g.children.enumerated() {
                let off = Self.childOffset(g.mode, index: i, count: g.children.count)
                child.openFrame = NSRect(x: mid + off.x - 14, y: 4 + off.y, width: 28, height: 28)
                child.closedFrame = NSRect(x: cx - 14, y: 4 + 28, width: 28, height: 28)
            }
        }
    }
}

/// The `+N` chip: `rounded-full bg-muted px-1 text-3xs text-muted-foreground`.
final class ThemeVariantCountView: DSView {
    private let label: LabelView
    init(_ text: String) {
        label = LabelView(text, font: DSFont.ui(10), color: Themed.color(\.mutedForeground))
        label.lineHeight = 14
        super.init(frame: .zero)
        addSubview(label)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.textWidth) + 8, height: 14) }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        Themed.color(\.muted).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override func layout() { super.layout(); label.frame = bounds.insetBy(dx: 4, dy: 0) }
}

/// One variant in an open fan (ThemeSettings.tsx:254-310): a 28pt `bg-background shadow-sm` disc ringed `ring-1
/// ring-border/70`, or `ring-2 ring-ring` while active, holding the variant's ball at `scale-[0.43]`. Closed it sits
/// on its trigger at 0.55 and transparent, and takes no clicks. Opening staggers the options 35 ms apart over 200 ms.
final class ThemeVariantOptionButton: ControlView {
    let ball = ThemePreviewCircleView()
    let index: Int
    let isActive: Bool
    private(set) var isOpen = false
    var onEngage: (@MainActor () -> Void)?
    var onBlur: (@MainActor () -> Void)?
    var openFrame = NSRect.zero { didSet { if isOpen { frame = openFrame } } }
    var closedFrame = NSRect.zero { didSet { if !isOpen { frame = closedFrame } } }

    init(preview: ThemeCardDefinition.Preview, index: Int, isActive: Bool) {
        self.index = index
        self.isActive = isActive
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        scalesWhenPressed = false
        ball.mode = preview.mode
        ball.colors = preview.colors
        // 56 × 0.43 ≈ 24, its 2pt border scaled with it.
        ball.borderWidth = 1
        addSubview(ball)
        setAccessibilityRole(.button)
        setAccessibilityValue(isActive)
        alphaValue = 0
        layer?.sublayerTransform = Self.scale(0.55, in: bounds)
    }

    private static func scale(_ s: CGFloat, in bounds: NSRect) -> CATransform3D {
        var t = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        t = CATransform3DScale(t, s, s, 1)
        return CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
    }

    func setOpen(_ open: Bool, animated: Bool) {
        guard open != isOpen, let layer else { return }
        isOpen = open
        let from = layer.presentation()?.position ?? layer.position
        let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
        let fromScale = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        frame = open ? openFrame : closedFrame
        alphaValue = open ? 1 : 0
        layer.sublayerTransform = Self.scale(open ? 1 : 0.55, in: bounds)
        guard animated else { return }
        // `transition-[opacity,transform] duration-200 ease-out`, `transitionDelay: index * 35ms` while opening.
        let begin = CACurrentMediaTime() + (open ? Double(index) * 0.035 : 0)
        let easeOut = CAMediaTimingFunction(controlPoints: 0, 0, 0.2, 1)
        for (key, value) in [("position", NSValue(point: from) as Any), ("opacity", fromOpacity as Any), ("sublayerTransform", NSValue(caTransform3D: fromScale) as Any)] {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = value
            a.duration = 0.2
            a.beginTime = begin
            a.fillMode = .backwards
            a.timingFunction = easeOut
            layer.add(a, forKey: key)
        }
    }

    /// `pointerEvents: none` while closed.
    override func hitTest(_ point: NSPoint) -> NSView? { isOpen ? super.hitTest(point) : nil }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        if state.hovered, !old.hovered { onEngage?() }
        needsDisplay = true
    }
    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onEngage?() }
        return took
    }
    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { onBlur?() }
        return gave
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let disc = bounds
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.05)
        shadow.set()
        Themed.color(\.background).setFill()
        NSBezierPath(ovalIn: disc).fill()
        NSGraphicsContext.restoreGraphicsState()
        let wide = isActive || state.focusVisible
        (wide ? Themed.color(\.ring) : Themed.color(\.border, 0.7)).setStroke()
        let ring = NSBezierPath(ovalIn: disc.insetBy(dx: wide ? 1 : 0.5, dy: wide ? 1 : 0.5))
        ring.lineWidth = wide ? 2 : 1
        ring.stroke()
    }

    override func layout() {
        super.layout()
        // The ball's view is 4pt larger than the ball, for its shadow.
        ball.frame = NSRect(x: bounds.midX - 14, y: bounds.midY - 14, width: 28, height: 28)
        layer?.sublayerTransform = Self.scale(isOpen ? 1 : 0.55, in: bounds)
    }
}

/// The variant tiles of "Remove themes from …" (ThemeSettings.tsx:977-1018): `grid max-h-72 grid-cols-2 gap-2
/// overflow-y-auto`, a `min-h-28` tile per variant with a checkbox, its balls at `scale-75` and its name.
final class ThemeRemovalGridView: DSView {
    let tiles: [ThemeRemovalTile]
    private let scroll: ScrollAreaView
    private let document = DSView()

    init(themes: [ThemeDefinition], onChange: @escaping @MainActor (Set<String>) -> Void) {
        var picked = Set<String>()
        tiles = themes.map { theme in ThemeRemovalTile(card: ThemeCardDefinition(theme)) }
        scroll = ScrollAreaView(documentView: document, scrollbars: .native)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 0))
        for tile in tiles {
            tile.onToggle = { [weak tile] in
                guard let tile, let id = tile.card.id else { return }
                if tile.isChecked { picked.insert(id) } else { picked.remove(id) }
                onChange(picked)
            }
            document.addSubview(tile)
        }
        addSubview(scroll)
    }

    private static func rows(_ count: Int) -> CGFloat { CGFloat((count + 1) / 2) }
    private var contentHeight: CGFloat { let r = Self.rows(tiles.count); return r * 112 + max(0, r - 1) * 8 }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: min(288, contentHeight)) }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let w = (bounds.width - 8) / 2
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
        for (i, tile) in tiles.enumerated() {
            tile.frame = NSRect(x: CGFloat(i % 2) * (w + 8), y: CGFloat(i / 2) * 120, width: w, height: 112)
        }
    }
}

/// One variant tile: `rounded-lg border border-border/70 bg-muted/25`, `has-checked:border-ring has-checked:bg-accent/20`.
final class ThemeRemovalTile: ControlView {
    let card: ThemeCardDefinition
    let checkbox = CheckboxView()
    private let balls: [ThemePreviewCircleView]
    private let name: LabelView
    private let decoration = BoxDecorationLayer()
    var onToggle: (@MainActor () -> Void)?
    var isChecked: Bool { checkbox.value == .on }

    init(card: ThemeCardDefinition) {
        self.card = card
        balls = card.previews.map { p in
            let b = ThemePreviewCircleView()
            b.mode = p.mode
            b.colors = p.colors
            return b
        }
        name = LabelView(card.label, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        name.lineHeight = 20
        name.alignment = .center
        super.init(frame: .zero)
        scalesWhenPressed = false
        decoration.host = self
        layer?.addSublayer(decoration)
        balls.forEach(addSubview)
        addSubview(name)
        addSubview(checkbox)
        checkbox.setAccessibilityLabel(card.label)
        checkbox.onChange = { [weak self] _ in self?.restyle(); self?.onToggle?() }
        action = { [weak self] in self?.checkbox.performAction() }
        setAccessibilityElement(false)
        restyle()
    }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        var box = BoxStyle()
        box.radius = 8
        box.border = isChecked ? Themed.color(\.ring) : Themed.color(\.border, 0.7)
        box.fill = isChecked ? Themed.color(\.accent, 0.2) : Themed.color(\.muted, state.hovered ? 0.4 : 0.25)
        decoration.boxStyle = box
    }

    override func layout() {
        super.layout()
        decoration.layout(boxSize: bounds.size)
        // `absolute right-2 top-2 size-4`.
        checkbox.frame = NSRect(x: bounds.width - 8 - 16, y: 8, width: 16, height: 16)
        // `flex-col justify-center gap-2`: a 48pt row of 44pt slots `gap-1`, then the 20pt name.
        let top = (bounds.height - 48 - 8 - 20) / 2
        let total = CGFloat(balls.count) * 44 + CGFloat(max(0, balls.count - 1)) * 4
        var x = (bounds.width - total) / 2
        for b in balls {
            // `scale-75` of the 56pt ball, in a view 4pt larger for its shadow.
            b.frame = NSRect(x: x + 22 - 23, y: top + 24 - 23, width: 46, height: 46)
            x += 48
        }
        name.frame = NSRect(x: 12, y: top + 48 + 8, width: bounds.width - 24, height: 20)
    }
}
