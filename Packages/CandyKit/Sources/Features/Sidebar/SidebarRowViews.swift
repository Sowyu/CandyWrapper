import AppKit
import CoreText
import DesignSystem
import T3Protocol
import T3Store

/// Sidebar colors. Everything here lives under `[data-app-sidebar]`, so it reads the sidebar palette.
@MainActor
enum SB {
    static func c(_ key: KeyPath<Palette, TokenColor>, _ alpha: Double = 1) -> NSColor { Themed.color(key, alpha, sidebar: true) }

    /// A Tailwind base color such as `indigo-600`, per theme.
    static func base(_ light: String, _ dark: String, _ alpha: CGFloat = 1) -> NSColor {
        let l = p3(Tokens.baseColors[light]), d = p3(Tokens.baseColors[dark])
        return NSColor(name: nil) { ($0.isDark ? d : l).withAlphaComponent(alpha) }
    }

    static func p3(_ t: TokenColor?) -> NSColor {
        guard let t else { return .gray }
        return NSColor(displayP3Red: t.displayP3.x, green: t.displayP3.y, blue: t.displayP3.z, alpha: t.displayP3.w)
    }

    /// `topStatus.className` (Sidebar.tsx:1293-1346).
    static func status(_ s: SidebarTopStatus) -> NSColor {
        switch s {
        case .working: workingColor
        case .waiting: c(\.mutedForeground)
        case .approval: c(\.warningForeground)
        case .input, .action: base("indigo-600", "indigo-300")
        case .request: GuestColors.foreground
        case .limited: warningColor
        // 6316 #55660: Woke is info blue, as Working is (SidebarThreadRow.tsx:791-795).
        case .woke: workingColor
        case .failed: errorColor
        case .done: successColor
        }
    }

    private static let workingColor = designColor(\.info, \.infoForeground)
    private static let warningColor = designColor(\.warning, \.warningForeground)
    private static let errorColor = designColor(\.error, \.errorForeground)
    private static let successColor = designColor(\.success, \.successForeground)

    private static func designColor(_ old: KeyPath<Palette, TokenColor>, _ next: KeyPath<Palette, TokenColor>) -> NSColor {
        let oldColor = c(old), newColor = c(next)
        return NSColor(name: nil) { appearance in
            ThemeRuntime.isDither(dark: appearance.isDark) ? oldColor : newColor
        }
    }

    static func statusIcon(_ s: SidebarTopStatus) -> IconName? {
        switch s {
        case .working: .circleDashed
        case .input: .messageCircleQuestion
        case .action: .userRound
        case .request: .userRound
        case .approval: .shieldQuestion
        case .failed, .limited: .circleAlert
        case .done: .circleCheck
        case .woke: .alarmClock
        case .waiting: .circleDotDashed
        }
    }

    /// `TOP_STATUS_ICONS` (6316 SidebarThreadRow.tsx:700-711, #55647): the statuses that ask for something are filled;
    /// working and waiting stay outlines. The default themes only.
    static func filledStatusIcon(_ s: SidebarTopStatus) -> FilledGlyph? {
        switch s {
        case .working, .waiting: nil
        case .input: .circleHelp
        case .action: .userAlert
        case .request: .user
        case .approval: .shieldAlert
        case .failed, .limited: .circleAlert
        case .done: .circleCheck
        case .woke: .alarmClock
        }
    }

    static func font(_ px: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSFont.ui(px, weight: weight) }

    /// `tabular-nums`, for time and duration labels.
    static func tabular(_ px: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        DSFont.cached("tabular", px, weight) { makeTabular(px, weight) }
    }

    private static func makeTabular(_ px: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let f = DSFont.ui(px, weight: weight)
        let d = f.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: px) ?? f
    }
}

/// `ProjectFavicon` (ProjectFavicon.tsx): the project's chosen icon, else the icon file the server finds
/// in the project (`ProjectIconStore`), else `ProjectMonogram` (ProjectMonogram.tsx) with the generated
/// identity from projectIdentity.ts: a 16px tile, 25% radius, the color at 14% behind 8.25px bold
/// monospace text squeezed to 6 or 12 units. The monogram also shows while the icon loads.
public final class ProjectMonogramView: DSView {
    var projectTitle = "" { didSet { if projectTitle != oldValue { updateIdentity() } } }
    /// The whole project, for its chosen icon and its icon file. Without it only the title's monogram shows.
    public var source: ProjectIconSource? {
        didSet {
            guard source != oldValue else { return }
            if let source { projectTitle = source.title }
            updateIdentity()
        }
    }
    var dimmed = false { didSet { if dimmed != oldValue { needsDisplay = true } } }
    /// Off keeps the letters under Redesign's sprites, for the scratch project's "No project".
    public var allowsSprite = true { didSet { if allowsSprite != oldValue { needsDisplay = true } } }
    /// Draws the 16px favicon at another size (`size-3` in the hover card is 0.75).
    public var scale: CGFloat = 1 { didSet { if scale != oldValue { needsDisplay = true } } }
    private var identity = (monogram: "PR", color: "blue")
    private var observing = false

    /// A `size`-point favicon for `source` (`ProjectFavicon` with `size-3.5` is 14, `size-4` 16).
    public convenience init(_ source: ProjectIconSource, size: CGFloat = 16) {
        self.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        // Observers do not run inside an initializer, so this sets up what they would.
        self.source = source
        projectTitle = source.title
        scale = size / 16
        updateIdentity()
    }

    public override var wantsUpdateLayer: Bool { false }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func updateIdentity() {
        identity = source.map(Self.identity) ?? Self.identity(projectTitle)
        if source != nil, !observing {
            observing = true
            NotificationCenter.default.addObserver(self, selector: #selector(iconsChanged), name: ProjectIconStore.didChange, object: nil)
        }
        needsDisplay = true
    }

    @objc private func iconsChanged() { needsDisplay = true }

    static let colors = ["gray", "red", "orange", "amber", "yellow", "lime", "green", "emerald", "teal", "cyan",
                         "sky", "blue", "indigo", "violet", "purple", "fuchsia", "pink", "rose"]

    static func identity(_ name: String) -> (monogram: String, color: String) {
        let normalized = name.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = normalized.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        var monogram = "PR"
        if let first = words.first {
            let glyphs = first.map(String.init)
            let head = glyphs[0]
            if Self.isSingleGlyphScript(head) { return (head, Self.color(normalized)) }
            let second = glyphs.dropFirst().first { $0.first?.isNumber == true }
                ?? (words.count > 1 ? words.last!.first.map(String.init) : glyphs.last) ?? head
            monogram = String((head + second).uppercased().prefix(2))
        }
        return (monogram, color(normalized))
    }

    private static func color(_ normalized: String) -> String {
        let seed = normalized.lowercased().isEmpty ? "project" : normalized.lowercased()
        var index = 0
        for scalar in seed.unicodeScalars { index = (index * 31 + Int(scalar.value)) % colors.count }
        return colors[index]
    }

    /// `SINGLE_GLYPH_SCRIPT` (#42467, shared/projectMonogram.ts:2): one ideograph or syllable block already reads as a mark.
    // ponytail: block ranges for Han, kana and Hangul, not Unicode's Script_Extensions; widen if a CJK name still gets two
    static func isSingleGlyphScript(_ glyph: String) -> Bool {
        guard let v = glyph.unicodeScalars.first?.value else { return false }
        let ranges: [ClosedRange<UInt32>] = [0x1100...0x11FF, 0x2E80...0x2FDF, 0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035,
                                             0x3038...0x303B, 0x3040...0x30FF, 0x3130...0x318F, 0x31F0...0x31FF, 0x3400...0x4DBF,
                                             0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0x20000...0x3FFFF]
        return ranges.contains { $0.contains(v) }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if scale != 1 { ctx.scaleBy(x: scale, y: scale) }
        Self.draw(source, title: projectTitle, identity: identity, dimmed: dimmed, points: 16 * scale, allowsSprite: allowsSprite, ctx: ctx)
    }

    /// The 16px favicon in a flipped context at the origin, in the current drawing appearance. The
    /// monogram shows until `ProjectIconStore` has the icon file, which posts `didChange` once it does. Under Redesign
    /// a project with no chosen icon shows its `PixelSprites` avatar in place of the generated monogram, seeded by
    /// `title`. `points` is the size on screen, for the sprite's ground.
    static func draw(_ source: ProjectIconSource?, title: String? = nil, identity: (monogram: String, color: String), dimmed: Bool = false,
                     points: CGFloat = 16, allowsSprite: Bool = true, ctx: CGContext) {
        let tileRect = CGRect(x: 0, y: 0, width: 16, height: 16)
        switch source?.override {
        case .emoji(let emoji)?:
            // `text-[length:80cqh]` in the 14px box: the emoji at 80% of the box height, centered.
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 16 * 0.8)]))
            let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: 8 - b.midX, y: 8 + b.midY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
            return
        case .lucide(let name, let color)?:
            let icon = IconName.allCases.first { $0.lucideName == name } ?? .folderCode
            drawIcon(icon.definition, in: tileRect, color: SB.base("\(color)-600", "\(color)-400").cgColor, ctx: ctx)
            return
        default: break
        }
        if let source, let image = ProjectIconStore.shared.image(for: source, grayscale: dimmed) {
            // `size-4 rounded-[25%] object-contain`; the store already centered the image in its square.
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: tileRect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.clip()
            ctx.interpolationQuality = .high
            ctx.translateBy(x: 0, y: 16)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: tileRect)
            ctx.restoreGState()
            return
        }
        if allowsSprite, source?.override == nil, ThemeRuntime.drawsSprites(dark: NSAppearance.currentDrawing().isDark) {
            PixelSprites.draw(seed: PixelSprites.seed(title: source?.title ?? title ?? ""), in: tileRect, points: points,
                              dark: NSAppearance.currentDrawing().isDark, grey: dimmed, ctx: ctx)
            return
        }
        var color = SB.base("\(identity.color)-600", "\(identity.color)-400").cgColor
        if dimmed, let gray = color.converted(to: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, intent: .defaultIntent, options: nil) {
            color = gray // `grayscale` on settled favicons
        }
        let tile = CGRect(x: 0, y: 0, width: 16, height: 16)
        ctx.addPath(CGPath(roundedRect: tile, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.setFillColor(color.copy(alpha: color.alpha * 0.14)!)
        ctx.fillPath()
        // Bold in every theme: this is T3's monogram, an icon the user can ask Redesign to keep ("Letters") or
        // can set themselves, and it must come out the same either way (PixelSpritesTests). Redesign's 500 cap is
        // for the app's own text.
        let font = DSFont.mono(8.25, weight: .bold) // redesign-weight-exempt: T3's monogram is an icon
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: identity.monogram, attributes: [
            .font: font, .foregroundColor: NSColor(cgColor: color) ?? .gray]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let target: CGFloat = identity.monogram.count == 1 ? 6 : 12 // `textLength` with spacingAndGlyphs
        ctx.saveGState()
        ctx.setShouldSmoothFonts(FontRuntime.smoothing)
        ctx.textMatrix = .identity
        ctx.translateBy(x: 8 - target / 2, y: 10.8)
        ctx.scaleBy(x: width > 0 ? target / width : 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// The project's 16pt icon as an image, for native menus. Drawn when the menu draws, in its appearance.
    public static func menuImage(_ source: ProjectIconSource) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(source, identity: identity(source), ctx: ctx)
            return true
        }
    }

    /// The identity a source draws: its chosen monogram, else the one generated from its title.
    static func identity(_ source: ProjectIconSource) -> (monogram: String, color: String) {
        if case .monogram(let text, let color)? = source.override { return (text, color) }
        return identity(source.title)
    }

    /// A lucide icon stroked into `rect` (`size-full` in the 14px box).
    private static func drawIcon(_ definition: IconDefinition, in rect: CGRect, color: CGColor, ctx: CGContext) {
        let scale = rect.width / definition.viewBox.width
        ctx.saveGState()
        ctx.translateBy(x: rect.minX - definition.viewBox.x * scale, y: rect.minY - definition.viewBox.y * scale)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for element in definition.elements {
            guard let path = try? element.cgPath() else { continue }
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// A small text-xs icon button that appears on row hover: `text-muted-foreground hover:text-foreground`.
final class RowActionButton: ControlView {
    let icon: IconView
    let label: LabelView?
    let iconSize: CGFloat
    var padding: CGFloat = 6

    init(icon name: IconName, size: CGFloat, title: String? = nil, accessibility: String) {
        icon = IconView(name: name, size: size)
        iconSize = size
        label = title.map { LabelView($0, font: SB.font(12)) }
        super.init(frame: .zero)
        scalesWhenPressed = false
        addSubview(icon)
        if let label { label.lineHeight = 16; addSubview(label) }
        setAccessibilityLabel(accessibility)
        baseAccessibility = accessibility
        if label == nil { setTooltip(accessibility) }
        restyle()
    }

    var preferredWidth: CGFloat { padding * 2 + iconSize + (label.map { 4 + ceil($0.textWidth) } ?? 0) }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: padding, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
        // `size-3`.
        filled?.frame = NSRect(x: padding + (iconSize - 12) / 2, y: (bounds.height - 12) / 2, width: 12, height: 12)
        label?.frame = NSRect(x: padding + iconSize + 4, y: (bounds.height - 16) / 2, width: ceil(label!.textWidth) + 1, height: 16)
    }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        restyle()
        // The snooze menu pins the row's hover actions while it is open (Sidebar.tsx:1536-1539).
        if state.popupOpen != old.popupOpen, let row = superview as? SidebarRowBase {
            row.refresh()
            // `<Tooltip disabled={snoozeMenuOpen}>`: the menu takes the hover card away.
            if state.popupOpen { row.onHoverChange?(row, false) }
        }
    }
    override func updateLayer() { restyle() }

    /// A press that moves `dragDistance` sweeps the button's action over the rows it crosses
    /// (`handleActionPointerDown`, SidebarThreadRow.tsx:1238-1242 at 6347). The row sets it on its settle, un-settle
    /// and wake buttons; the handler runs the sweep to the release.
    var onSweep: ((NSEvent) -> Void)?
    private var sweepPress: NSPoint?

    override func mouseDown(with event: NSEvent) {
        sweepPress = onSweep == nil ? nil : event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let p = sweepPress, let onSweep,
           hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) >= SidebarListView.dragDistance {
            sweepPress = nil
            var released = state
            released.active = false
            previewState(released)
            onSweep(event)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        sweepPress = nil
        super.mouseUp(with: event)
    }

    /// The Snooze button on a Woke row (6316 SidebarThreadRow.tsx:505-531, #55660): a filled alarm in info blue,
    /// "Woke from snooze", whose menu leads with Dismiss.
    var wokeAlarm = false {
        didSet {
            guard wokeAlarm != oldValue else { return }
            if wokeAlarm, filled == nil {
                let v = FilledGlyphView(.alarmClock, color: SB.status(.woke))
                addSubview(v)
                filled = v
            }
            filled?.isHidden = !wokeAlarm
            icon.isHidden = wokeAlarm
            let text = wokeAlarm ? "Woke from snooze" : baseAccessibility
            setAccessibilityLabel(text)
            setTooltip(text)
            needsLayout = true
            restyle()
        }
    }
    private var filled: FilledGlyphView?
    private var baseAccessibility = ""

    private func restyle() {
        let color = wokeAlarm ? SB.status(.woke) : state.hovered ? SB.c(\.foreground) : SB.c(\.mutedForeground)
        icon.strokeColor = color
        filled?.color = color
        label?.color = color
    }
}

/// The Woke pill's button (Sidebar.tsx:1871-1888, 2036-2054): laid over the pill's icon and label, it dismisses
/// the wake and underlines the label on hover.
final class WokeDismissButton: ControlView {
    weak var label: LabelView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        setAccessibilityLabel("Dismiss Woke notification")
        setTooltip("Dismiss Woke notification")
    }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        label?.isUnderlined = state.hovered
    }
}

/// Base for recycled list rows: hover and press from ControlView, a reusable `configure`.
class SidebarRowBase: ControlView {
    /// T3's 8, or Capy's 6 under Dither.
    var rowRadius: CGFloat { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? DitherChrome.controlRadius : DesignGeometry.radius(8, in: self) }
    final var onOpen: (@MainActor () -> Void)? // final: see PROGRESS.md gotchas (Swift 6.4 link bug)
    var isKeyboardFocused = false { didSet { if isKeyboardFocused != oldValue { needsDisplay = true; refresh() } } }
    var item: SidebarItem?
    /// Fading out after leaving the list: a click there reaches the row now in its place, not the thread that left.
    var isLeaving = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isLeaving else { return nil }
        let hit = super.hitTest(point)
        // The branch span bubbles clicks to SidebarThreadRow's outer button in T3.
        return hit is MiddleTruncateView ? self : hit
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
    }

    /// The list's shared rename field while this row's thread is being renamed.
    weak var renameField: SidebarRenameFieldView?

    /// The pointer entered or left the row (the hover card's trigger).
    final var onHoverChange: (@MainActor (SidebarRowBase, Bool) -> Void)?
    /// A press on a thread row moved `dragDistance`: the list starts a thread drag. The point is the
    /// press, in window coordinates.
    final var onBeginDrag: (@MainActor (SidebarRowBase, ThreadId, NSEvent, NSPoint) -> Void)?
    /// A search result dragged out as thread context (Sidebar.tsx search results `DndContext` at 4928, #28016).
    final var onBeginSearchDrag: (@MainActor (SidebarRowBase, SidebarSearchResultModel, NSEvent) -> Void)?
    /// A press on a Dither project header moved `dragDistance`: the list starts a section drag.
    final var onBeginGroupDrag: (@MainActor (SidebarProjectHeaderModel, NSEvent) -> Void)?
    /// The lifted row of an in-list drag (Sidebar.tsx:1599-1640, 1755-1757), nil at rest.
    struct Lift: Equatable {
        /// What dropping here does (`dropVerb`), nil inside the row's own section.
        var verb: SidebarDropVerb?
        /// The lifted row is over the pinned block (`dragOverPinned`).
        var overPinned: Bool
        /// A row an action sweep covers (`sweepAction`): the selected fill and the verb, flat in the list.
        var sweep = false
    }
    /// A settle, un-settle or wake button was pressed and dragged: the list sweeps its action from this row.
    final var onActionSweep: (@MainActor (SidebarRowBase, NSEvent) -> Void)?
    /// Hands `button`'s press-drag to the list's sweep.
    func sweeps(_ button: RowActionButton) {
        button.onSweep = { [weak self] event in if let self { self.onActionSweep?(self, event) } }
    }
    var lift: Lift? {
        didSet {
            guard lift != oldValue else { return }
            // The shadow reaches past the row.
            clipsToBounds = lift == nil
            if let verb = lift?.verb {
                let badge = dropBadge ?? SidebarReorderDropBadge()
                if badge.superview == nil { addSubview(badge); dropBadge = badge }
                badge.verb = verb
            }
            dropBadge?.isHidden = lift?.verb == nil
            refresh()
            needsLayout = true
        }
    }
    /// The verb pill in the status slot while lifted (`dragDestination`).
    private(set) var dropBadge: SidebarReorderDropBadge?

    /// The pin glyph shows at rest, and on the lifted row only over the pinned block with no verb.
    func showsPin(_ r: SidebarRowModel) -> Bool {
        r.isPinned && (lift == nil || (lift?.overPinned == true && lift?.verb == nil))
    }

    /// The lifted row is an opaque card so the rows beneath never show through: `bg-sidebar` under the
    /// active row tint, with `shadow-lg`.
    func applyLift(_ surface: CALayer) {
        guard let lift else { surface.shadowOpacity = 0; return }
        if lift.sweep {
            // `bg-sidebar-row-selected` (SidebarThreadRow.tsx:1314 at 6347).
            surface.shadowOpacity = 0
            surface.backgroundColor = SidebarRowBase.composite(SB.c(\.sidebarRowSelected), over: SB.c(\.sidebar)).cgColor(in: self)
            return
        }
        surface.backgroundColor = SidebarRowBase.composite(SB.c(\.sidebarRowActive), over: SB.c(\.sidebar)).cgColor(in: self)
        // ponytail: one shadow layer for Tailwind's two (0 10 15 -3, 0 4 6 -4 at 10%); add the second if it reads flat
        surface.shadowColor = NSColor.black.cgColor
        surface.shadowOpacity = 0.14
        surface.shadowRadius = 7
        surface.shadowOffset = CGSize(width: 0, height: -6)
    }

    static func composite(_ top: NSColor, over bottom: NSColor) -> NSColor {
        guard let t = top.usingColorSpace(.sRGB), let b = bottom.usingColorSpace(.sRGB) else { return bottom }
        let a = t.alphaComponent
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x * a + y * (1 - a) }
        return NSColor(srgbRed: mix(t.redComponent, b.redComponent), green: mix(t.greenComponent, b.greenComponent),
                       blue: mix(t.blueComponent, b.blueComponent), alpha: 1)
    }
    /// Files dragged over the row (`isFileDragOver`: `ring-1 ring-inset ring-primary/70`).
    var isFileDragOver = false { didSet { if isFileDragOver != oldValue { refresh() } } }
    private var pressPoint: NSPoint?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        pressPoint = event.locationInWindow
        // A press dismisses the hover card, as pressing a tooltip's trigger does.
        onHoverChange?(self, false)
    }

    override func mouseDragged(with event: NSEvent) {
        if let p = pressPoint, case .row(let r)? = item, !r.isRenaming, let onBeginDrag,
           hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) >= SidebarListView.dragDistance {
            pressPoint = nil
            var released = state
            released.active = false
            previewState(released)
            onBeginDrag(self, r.id, event, p)
            return
        }
        if let p = pressPoint, case .searchResult(let r)? = item, let onBeginSearchDrag,
           hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) >= SidebarListView.dragDistance {
            pressPoint = nil
            var released = state
            released.active = false
            previewState(released)
            onBeginSearchDrag(self, r, event)
            return
        }
        if let p = pressPoint, case .projectHeader(let h)? = item, !h.isPinned, !h.folder, let onBeginGroupDrag,
           hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) >= SidebarListView.dragDistance {
            pressPoint = nil
            var released = state
            released.active = false
            previewState(released)
            onBeginGroupDrag(h, event)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        pressPoint = nil
        super.mouseUp(with: event)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        pressPoint = nil
        lift = nil
        isFileDragOver = false
        isKeyboardFocused = false
        func reset(_ view: NSView) {
            if let control = view as? ControlView {
                var clean = control.state
                clean.hovered = false
                clean.active = false
                clean.popupOpen = false
                clean.focusVisible = false
                control.previewState(clean)
            }
            for child in view.subviews { reset(child) }
        }
        reset(self)
    }

    func configure(_ item: SidebarItem) {
        guard self.item?.key == item.key else {
            // Another thread now: its hover reveals start at rest, with no fade.
            return HoverReveal.withoutAnimation { prepareForReuse(); self.item = item; refresh() }
        }
        self.item = item
        refresh()
    }
    func refresh() {}
    // The row surface is a CGColor, so it re-resolves here; it kept the old appearance's fill before.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        refresh()
        if state.hovered != old.hovered { onHoverChange?(self, state.hovered) }
    }
    override func performAction() { onOpen?(); super.performAction() }

    /// `rowSurfaceClassName`: the open thread, then a selected row, then hover (or files dragged over).
    /// Redesign adds the press: a held row takes the pressed step (`RedesignTokens.State.pressed`, the active row's fill).
    static func surfaceColor(_ r: SidebarRowModel, hovered: Bool, pressed: Bool = false) -> NSColor? {
        if r.dither, r.isActive || r.isSelected || pressed {
            // Over Blur the see-through white took the tint under it and read brown, so Redesign's selection is the
            // same step laid on the sidebar's own color, opaque and neutral over any background.
            let fill = r.isActive || pressed ? SB.c(\.sidebarRowActive) : SB.c(\.sidebarRowSelected)
            return NSColor(name: nil) { appearance in
                var out = fill
                appearance.performAsCurrentDrawingAppearance { out = composite(fill, over: SB.c(\.sidebar)) }
                return out
            }
        }
        return r.isActive || pressed ? SB.c(\.sidebarRowActive) : r.isSelected ? SB.c(\.sidebarRowSelected) : hovered ? SB.c(\.sidebarRowHover) : nil
    }

    /// The surface's ring: the keyboard focus ring (2px), else the file drag ring (`ring-1 ring-primary/70`).
    func applyRing(_ surface: CALayer) {
        let selected: Bool
        if case .row(let row)? = item { selected = row.isActive || row.isSelected } else { selected = false }
        let selectedRim = selected && !effectiveAppearance.isDark && !DesignGeometry.usesClassic(self)
        surface.borderWidth = isKeyboardFocused ? 2 : isFileDragOver || selectedRim ? 1 : 0
        surface.borderColor = (isKeyboardFocused ? SB.c(\.ring) : isFileDragOver ? SB.c(\.primary, 0.7) : SB.c(\.sidebarBorder, 0.7)).cgColor(in: self)
    }
    // The list owns keyboard focus; rows never take it from a click.
    override var acceptsFirstResponder: Bool { false }

    /// A tinted group's wash behind a member row (6316 SidebarThreadRow.tsx:1876-1884): through the 1pt gap above, rounded
    /// at the bottom of the last member. A row lifted on its own drops it, since it can land in another group.
    private var groupTintLayer: CAShapeLayer?
    static let outlineTintRadius: CGFloat = 6

    override func layout() {
        super.layout()
        layoutGroupTint()
    }

    private func layoutGroupTint() {
        guard case .row(let r)? = item, let outline = r.groupOutline, let color = outline.tint, lift == nil else {
            groupTintLayer?.isHidden = true
            return
        }
        let tint = groupTintLayer ?? CAShapeLayer()
        if groupTintLayer == nil {
            tint.actions = ["fillColor": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            layer?.insertSublayer(tint, at: 0)
            groupTintLayer = tint
        }
        clipsToBounds = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.isHidden = false
        tint.fillColor = SB.groupTint(color, quiet: r.dither).cgColor(in: self)
        // One pt up into the gap above, so heading and rows read as one block; only the last row rounds its bottom.
        tint.frame = bounds
        let radius = r.dither ? RedesignTokens.Radius.control : Self.outlineTintRadius
        tint.path = SB.tintPath(CGRect(x: 0, y: -1, width: bounds.width, height: bounds.height + 1), top: 0, bottom: outline.last ? radius : 0)
        CATransaction.commit()
    }

    /// `SidebarThreadHostPressureIcon` (SidebarThreadHostPressure.tsx:36-50): `TriangleAlertIcon size-3
    /// text-warning-foreground` after the pin, labelled with the note. Made on the first row that needs it.
    final var pressureIcon: IconView?
    final func syncPressureIcon(_ note: String?) {
        if note != nil, pressureIcon == nil {
            let icon = IconView(name: .triangleAlert, size: 12)
            icon.setAccessibilityElement(true)
            icon.setAccessibilityRole(.image)
            addSubview(icon)
            pressureIcon = icon
        }
        pressureIcon?.isHidden = note == nil
        pressureIcon?.strokeColor = SB.c(\.warningForeground)
        pressureIcon?.setAccessibilityLabel(note)
    }
    /// Places the icon at `right` in a `gap-2.5` line, centred in its height.
    final func placePressureIcon(_ right: inout CGFloat, lineHeight: CGFloat) {
        guard let icon = pressureIcon, !icon.isHidden else { return }
        icon.frame = NSRect(x: right - 12, y: (lineHeight - 12) / 2, width: 12, height: 12)
        right -= 12 + 10
    }

    /// Thread rows open the thread menu (Sidebar.tsx:1410-1415); other rows have none.
    final var onContextMenu: (@MainActor (ThreadId, NSEvent) -> Void)?
    override func rightMouseDown(with event: NSEvent) {
        guard case .row(let r)? = item, let onContextMenu else { return super.rightMouseDown(with: event) }
        onContextMenu(r.id, event)
    }
}

/// The pin glyph. Where pinning works it is the unpin button and shows pin-off on hover
/// (Sidebar.tsx:1756-1789); `size-3`, `text-muted-foreground/65`.
final class PinButton: ControlView {
    private let pin = IconView(name: .pin, size: 12)
    private let pinOff = IconView(name: .pinOff, size: 12)
    var isButton = true { didSet { restyle() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        transitions = .colors // transition-colors hover:text-foreground (Sidebar.tsx:1765)
        addSubview(pin)
        addSubview(pinOff)
        setAccessibilityLabel("Unpin thread")
        setTooltip("Unpin thread")
        restyle()
    }

    override func layout() {
        super.layout()
        pin.frame = bounds
        pinOff.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { isButton ? super.hitTest(point) : nil }
    override var acceptsFirstResponder: Bool { false }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func updateLayer() { restyle() }

    private func restyle() {
        let hot = isButton && state.hovered
        let color = hot ? SB.c(\.foreground) : SB.c(\.mutedForeground, 0.65)
        pin.strokeColor = color
        pinOff.strokeColor = color
        pin.isHidden = hot
        pinOff.isHidden = !hot
        setTooltip(isButton ? "Unpin thread" : nil)
        setAccessibilityLabel(isButton ? "Unpin thread" : "Pinned")
    }
}

/// Callbacks a row can fire. The app wires them to server commands.
@MainActor
struct SidebarRowActions {
    var settle: (ThreadId) -> Void = { _ in }
    var unsettle: (ThreadId) -> Void = { _ in }
    var snooze: (ThreadId, NSView) -> Void = { _, _ in }
    var unsnooze: (ThreadId) -> Void = { _ in }
    var unpin: (ThreadId) -> Void = { _ in }
    /// The Woke pill, a button that dismisses the wake (Sidebar.tsx:1410-1418).
    var acknowledgeWake: (ThreadId) -> Void = { _ in }
    /// The pull request badge: one link opens it, a stack or several open the thread's list.
    var pullRequest: (ThreadId) -> Void = { _ in }
    /// A row of the badge's hover mini list: that pull request, beside the thread.
    var pullRequestURL: (ThreadId, String) -> Void = { _, _ in }
    /// The linked issue badge: the thread's pull requests and issues tab (`openLinkedItems`).
    var linkedItems: (ThreadId) -> Void = { _ in }
    var contextMenu: (ThreadId, NSEvent, NSView) -> Void = { _, _, _ in }
    /// Dither's hover group: pin, archive, the ⋯ menu under its button, and the row's jump shortcut label.
    var pin: (ThreadId) -> Void = { _ in }
    var archive: (ThreadId) -> Void = { _ in }
    var moreMenu: (ThreadId, NSView) -> Void = { _, _ in }
    var jumpHint: (ThreadId) -> String? = { _ in nil }
    /// The provider stack's tooltip: the current model, then earlier providers.
    var providerTooltip: (ThreadId) -> String? = { _ in nil }
}

/// Dither's hover actions (after Capy): the jump shortcut, Settle and Snooze when the row can, then ⋯, all same-size
/// icon buttons. Pin and Archive live in the ⋯ menu only (the user, 2026-10-23). Built on the first Dither row, so other themes never make it.
@MainActor
final class CapyHoverGroup {
    let jump = KbdView()
    /// With its word, the group's one labelled button: with Pin and Archive gone there is room (the user).
    let settle = RowActionButton(icon: .check, size: 14, title: "Settle", accessibility: "Settle thread")
    /// A settled row's restore, in Settle's place.
    let unsettle = RowActionButton(icon: .undo2, size: 14, accessibility: "Un-settle thread")
    let snooze = RowActionButton(icon: .clock, size: 14, accessibility: "Snooze thread").menuTrigger()
    let more = RowActionButton(icon: .ellipsis, size: 14, accessibility: "More actions").menuTrigger()
    /// What the hovered row shows, left to right; placed while hidden too, so a fade-out stays put.
    var shown: [NSView] = []
    var all: [NSView] { [jump, settle, unsettle, snooze, more] }
    var menuOpen: Bool { snooze.state.popupOpen || more.state.popupOpen }

    init() {
        for b in [settle, unsettle, snooze, more] { b.padding = 3 }
    }
}

/// The card row (Sidebar.tsx:1955-2217): `li py-0.5`, a `rounded-md` surface 78px tall (60px without a meta line),
/// content `px-2.5 py-2`: project line (h-5), title (`mt-1`), branch line (`mt-0.5`).
final class SidebarCardRowView: SidebarRowBase {
    private var glimmer: SidebarTitleGlimmer?
    private var typing: TitleTypingOverlay?
    private let surface = CALayer()
    /// The visible card, 2pt below the row's top: the hover card's trigger in T3 (aligned to its top edge).
    var surfaceFrame: CGRect { surface.frame }
    private let monogram = ProjectMonogramView()
    private let capyIcon = IconView(name: .folder, size: 16)
    /// Dither: Capy's dot grid stands for "working", alone in the status slot.
    private let workingGrid = DotGridSpinnerView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private let project = LabelView()
    let pin = PinButton()
    private let statusIcon = StatusIconSlot()
    private let statusLabel = LabelView()
    private let duration = LabelView()
    /// Dither's working and waiting timer: the duration's digits roll up as they change, like "Working for". Built on
    /// the first Dither row that shows one, so other themes never make it.
    private var rollingDuration: RollingTextView?
    private var rollingFor: String?
    private let title = LabelView()
    /// The meta line's environment label (`min-w-0 flex-1 truncate`, T3 5258 SidebarThreadRow.tsx:1290).
    private let environment = LabelView()
    /// The machine before it (`EnvironmentMachineIcon size-3.5 shrink-0 text-icon-muted`, :1285-1289).
    private let environmentGlyph = EnvironmentMachineGlyphView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
    private let provider = ProviderStackView()
    let terminal = TerminalStatusGlyph()
    let prBadge = PullRequestBadgeView()
    let issueBadge = SidebarIssueBadgeView()
    let snoozeButton = RowActionButton(icon: .clock, size: 14, accessibility: "Snooze thread").menuTrigger()
    let settleButton = RowActionButton(icon: .check, size: 14, title: "Settle", accessibility: "Settle thread")
    let wokeButton = WokeDismissButton()
    /// Items only a rearranged layout shows, made the first time one does: the branch, running subagents and a title
    /// that wraps (6316 SidebarThreadRow.tsx:1564-1640).
    private var branchIcon: IconView?
    private var branchLabel: LabelView?
    private var subagentIcon: IconView?
    private var subagentCount: LabelView?
    private var wrappedTitle: TextBlockView?
    /// Tooltips of the layout's icon-only items, by tag.
    private(set) var layoutTooltips: [NSView.ToolTipTag: String] = [:]
    var actions = SidebarRowActions()
    /// The actions hold the status slot (`static`); they keep fading out after this turns false.
    private var showsActions = false
    private var showsSnooze = false
    private var hidForLift = false
    private var capyGroup: CapyHoverGroup?
    /// A menu from the row's own buttons is open, which keeps the actions and holds back the hover card.
    var rowMenuOpen: Bool { snoozeButton.state.popupOpen || capyGroup?.menuOpen == true }
    /// Working duration ticks with the list's timer.
    var nowMs: Int64 = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        surface.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "borderColor": NSNull()]
        surface.cornerRadius = 8
        layer?.addSublayer(surface)
        addSubview(workingGrid)
        workingGrid.isHidden = true
        for v in [monogram, capyIcon, project, pin, statusIcon, statusLabel, duration, title, environment, environmentGlyph, provider, terminal, prBadge, issueBadge] as [NSView] { addSubview(v) }
        issueBadge.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.linkedItems(r.id) } }
        prBadge.onClick = { [weak self] in if case .row(let r)? = self?.item { self?.actions.pullRequest(r.id) } }
        prBadge.onOpenURL = { [weak self] url in if case .row(let r)? = self?.item { self?.actions.pullRequestURL(r.id, url) } }
        project.font = SB.font(12, .medium); project.lineHeight = 16
        statusLabel.font = SB.font(12, .medium); statusLabel.lineHeight = 16
        duration.font = SB.tabular(12, .medium); duration.lineHeight = 16
        title.lineHeight = 20
        environment.font = SB.font(12); environment.lineHeight = 16
        settleButton.padding = 6
        addSubview(snoozeButton)
        addSubview(settleButton)
        addSubview(wokeButton)
        wokeButton.label = statusLabel
        wokeButton.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.acknowledgeWake(r.id) } }
        HoverReveal.snap([snoozeButton, settleButton], visible: false, hides: true)
        settleButton.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.settle(r.id) } }
        sweeps(settleButton)
        snoozeButton.action = { [weak self] in
            guard let self, case .row(let r)? = self.item else { return }
            self.actions.snooze(r.id, self.snoozeButton)
        }
        pin.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.unpin(r.id) } }
        onContextMenu = { [weak self] id, event in if let self { self.actions.contextMenu(id, event, self) } }
    }

    var row: SidebarRowModel? { if case .row(let r)? = item { r } else { nil } }
    /// Dither rounds the 78pt card as a card, not a control.
    private var cardRadius: CGFloat { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? DitherChrome.cardRadius : 8 }

    override func refresh() {
        surface.cornerRadius = cardRadius
        guard let r = row else { return }
        let hovered = state.hovered || isKeyboardFocused || rowMenuOpen
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // rowSurfaceClassName (Sidebar.tsx:1582-1605)
        surface.backgroundColor = SidebarRowBase.surfaceColor(r, hovered: state.hovered || isFileDragOver,
            pressed: state.active && DesignGeometry.usesClassic(self))?.cgColor(in: self)
        applyRing(surface)
        applyLift(surface)
        CATransaction.commit()
        // Background work fades as a whole row (`opacity-70 transition-opacity`, full on hover, Sidebar.tsx:1596-1598).
        HoverReveal.fade(self, to: r.recedes && r.status == .working && !hovered ? 0.7 : 1)

        monogram.projectTitle = r.projectTitle ?? r.projectLabel ?? ""
        monogram.source = r.projectIcon
        // Dither keeps the project icon at the row's lead, beside the title, and drops the provider glyph; under a
        // project section the header carries the icon.
        monogram.isHidden = r.projectTitle == nil && r.projectLabel == nil || r.inProjectSection
        capyIcon.isHidden = !capyRow || !monogram.isHidden || r.inProjectSection
        capyIcon.strokeColor = SB.c(\.sidebarMutedForeground)
        project.text = r.projectLabel ?? ""
        project.font = capyRow ? SB.font(11) : SB.font(12, r.recedes ? .regular : .medium)
        project.color = SB.c(\.secondaryLabel)
        // Dither's hover group carries its own pin button.
        pin.isHidden = !showsPin(r) || capyRow && (r.inProjectSection || hovered)
        syncPressureIcon(lift == nil ? r.hostPressureNote : nil)

        let showActions = hovered
        statusLabel.font = SB.font(12, r.isPendingSync ? .regular : .medium)
        // `PendingSyncLabel`'s tooltip (SidebarThreadRow.tsx:164-176 at 5258). The status slot takes the pointer only for a
        // woke status; any other turns `pointer-events-none` while the row is hovered (:1611-1615), and the pointer is on
        // the row whenever it is on the label, so T3 never opens this one by hover. The time slot's (:1409-1417) does.
        statusLabel.setTooltip(r.isPendingSync && r.topStatus == .woke ? "Waiting to sync with its environment" : nil)
        if r.isPendingSync {
            // `text-xs text-secondary-label`, no icon and no time (SidebarThreadRow.tsx:1620-1621 at 5258).
            statusIcon.set(nil, color: .clear)
            statusLabel.text = "Pending"
            statusLabel.color = SB.c(\.secondaryLabel)
            duration.text = ""
        } else if let top = r.topStatus {
            // Redesign: a finished thread is no event, so Done is muted, never green.
            let color = capyRow && top == .done ? SB.c(\.sidebarMutedForeground) : SB.status(top)
            statusLabel.text = r.statusLabel ?? ""
            statusLabel.color = color
            // Redesign keeps its outline glyphs; the default themes take T3's filled ones, 14px on every row kind.
            if capyRow { statusIcon.set(SB.statusIcon(top), color: color) } else { statusIcon.set(status: top, color: color) }
            duration.text = (r.status == .working || r.status == .waiting) ? r.workingStartedMs.map {
                // `toServerClock` (SidebarThreadRow.tsx WorkingDurationLabel, #36420): host timestamps, host clock.
                SidebarModel.formatWorkingDurationLabel(elapsedMs: Double(ServerClock.toServerClock(r.id.environmentId, nowMs) - $0)) } ?? "" : ""
            duration.color = color
            duration.font = SB.tabular(12, .medium)
        } else {
            statusIcon.set(nil, color: .clear)
            statusLabel.text = ""
            duration.text = r.timeLabel
            duration.color = SB.c(\.secondaryLabel)
            duration.font = SB.tabular(12)
        }
        // Working and waiting show the grid and a muted timer whose digits roll, without the word.
        let waitingGrid = capyRow && !r.isPendingSync && r.topStatus == .waiting
        let grid = capyRow && !r.isPendingSync && r.topStatus == .working || waitingGrid
        if grid {
            statusIcon.set(nil, color: .clear)
            statusLabel.text = ""
            workingGrid.color = waitingGrid ? SB.c(\.foreground) : SB.c(\.warning)
        }
        if oneLine { applyQuietStatus(r, grid: grid) }
        let rolls = grid && !duration.text.isEmpty
        if rolls {
            let v = rollingDuration ?? {
                let v = RollingTextView(font: SB.tabular(12, .medium), lineHeight: 16)
                addSubview(v)
                rollingDuration = v
                return v
            }()
            v.color = oneLine ? SB.c(\.sidebarMutedForeground) : SB.status(.waiting)
            // Only a tick of the same thread rolls; a reused row shows its new thread's time at once.
            v.set(prefix: "", value: duration.text, animated: rollingFor == r.id.rawValue)
            rollingFor = r.id.rawValue
            duration.color = .clear
        } else {
            rollingFor = nil
        }
        if let v = rollingDuration, v.isHidden == rolls { v.isHidden = !rolls }
        if workingGrid.isHidden == grid { workingGrid.isHidden = !grid }
        HoverReveal.fade([workingGrid], visible: !showActions)
        let isWoke = r.topStatus == .woke
        // 6316 (#55660): the default themes dismiss Woke from the Snooze button's menu, which turns into the blue
        // alarm, and the Woke label fades on hover like any status. Redesign keeps its clickable label.
        snoozeButton.wokeAlarm = isWoke && !capyRow
        let woke = isWoke && capyRow
        wokeButton.isHidden = !woke || lift != nil
        if !woke { statusLabel.isUnderlined = false }
        // The status label and the actions cross-fade over 150 ms (`transition-opacity`, Sidebar.tsx:2027,2094);
        // the slot's width follows `showsActions` at once, as `absolute` and `static` flip without a transition.
        if DesignGeometry.usesClassic(self) {
            HoverReveal.fade([statusIcon, statusLabel, duration] + [rollingDuration].compactMap { $0 }, visible: !showActions || woke)
        } else {
            // A time the layout puts on a line stays there while the slot's actions show.
            HoverReveal.snap([statusIcon, statusLabel, duration], visible: !showActions || woke || timeInline)
        }
        let snoozes = r.action == .settle && r.canSnooze
        if capyRow {
            HoverReveal.snap([settleButton, snoozeButton], visible: false, hides: true)
            refreshCapyGroup(r, snoozes: snoozes, visible: showActions)
        } else {
            if let g = capyGroup { HoverReveal.snap(g.all, visible: false, hides: true) }
            if !snoozes { HoverReveal.snap([snoozeButton], visible: false, hides: true) }
            HoverReveal.fade(snoozes ? [settleButton, snoozeButton] : [settleButton], visible: showActions, hides: true)
        }
        if showsActions != showActions || showsSnooze != snoozes { showsActions = showActions; showsSnooze = snoozes; needsLayout = true }
        // The lifted row trades the status slot for the drop verb (Sidebar.tsx:2011-2013).
        if lift != nil {
            for v in [statusIcon, statusLabel, duration, settleButton, snoozeButton] + (capyGroup?.all ?? []) as [NSView] { v.isHidden = true }
            hidForLift = true
        } else if hidForLift {
            hidForLift = false
            for v in [statusIcon, statusLabel, duration] as [NSView] { v.isHidden = false }
        }
        // Title (Sidebar.tsx:1658-1690), card variant.
        title.text = r.title
        title.font = SB.font(capyRow ? 13 : 14, r.recedes ? .regular : .medium)
        title.color = r.recedes ? SB.c(\.secondaryLabel)
            : r.isUnread || r.isWoke || r.status == .input || r.status == .request ? SB.c(\.foreground)
            : r.status == .failed ? SB.c(\.foreground, 0.95) : SB.c(\.foreground, 0.9)
        // Redesign: a read title a step under the text, above its meta line's gray, so it stays readable.
        if capyRow, r.recedes { title.color = hovered ? SB.c(\.foreground) : SB.c(\.foreground, RedesignTokens.Text.quiet) }
        if !DesignGeometry.usesClassic(self) {
            title.color = r.recedes ? (hovered ? SB.c(\.foreground) : SB.c(\.foreground, 0.75))
                : r.status == .failed && !r.isUnread && !r.isWoke ? SB.c(\.foreground, 0.95) : SB.c(\.foreground)
        }
        if oneLine {
            // 400 a step under the text color; 500 at full strength only where the thread needs the user.
            let strong = r.needsUser
            title.font = SB.font(13, strong ? .medium : .regular)
            title.color = strong || hovered || r.isActive || r.isSelected ? SB.c(\.foreground)
                : r.recedes ? SB.c(\.sidebarMutedForeground) : SB.c(\.foreground, RedesignTokens.Text.quiet)
        }
        if r.isRegeneratingTitle, r.titleTyping == nil { title.color = SB.c(\.mutedForeground) }
        SidebarTitleGlimmer.sync(&glimmer, over: title, active: r.isRegeneratingTitle && r.titleTyping == nil)
        TitleTypingOverlay.sync(&typing, over: title, phase: r.titleTyping)
        environment.text = r.environmentLabel ?? ""
        // Dither sections (after Capy): the time joins the meta line, and the status slot keeps only the status.
        if capyRow && !oneLine && (r.inProjectSection || r.timeInMeta) {
            environment.text = [environment.text, r.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
            if r.topStatus == nil { duration.text = "" }
        }
        let redesign = DesignGeometry.usesClassic(self)
        environment.color = capyRow || !redesign ? SB.c(\.secondaryLabel) : SB.c(\.mutedForeground, 0.4)
        environment.font = SB.font(capyRow ? 11 : 12)
        environmentGlyph.kind = r.environmentLabel == nil ? nil : r.environmentMachine
        environmentGlyph.isHidden = r.environmentLabel == nil
        environmentGlyph.color = capyRow ? SB.c(\.secondaryLabel) : redesign ? SB.c(\.mutedForeground, 0.4) : SB.c(\.iconMuted)
        // One line keeps the current provider, in the icon column, where a project section's rows have no project icon.
        provider.set(oneLine ? (r.inProjectSection ? Array(r.providers.prefix(1)) : []) : r.providers, dither: capyRow)
        terminal.count = r.terminalProcessCount
        prBadge.badge = r.pullRequestBadge
        issueBadge.badge = r.issueBadge
        refreshLayoutItems(r)
        // Redesign says the age too, which its rows show without a word.
        setAccessibilityLabel([r.title, r.isRegeneratingTitle ? "Regenerating title" : nil, r.statusLabel, capyRow && !r.timeLabel.isEmpty ? r.timeLabel : nil, r.projectLabel]
            .compactMap { $0 }.joined(separator: ", "))
        setAccessibilitySelected(r.isActive) // `aria-current="page"` (Sidebar.logic.ts:59)
        needsLayout = true
    }

    /// The default themes' card lines, nil under Redesign.
    private var cardLines: SidebarCardLines? { capyRow ? nil : row?.cardLines }
    /// The layout puts the time on a line instead of the status slot.
    private var timeInline: Bool { cardLines.map { !$0.statusInSlot } ?? false }

    /// Data the row layout's items read, and which of them it shows. Views the layout leaves out are hidden; the
    /// rarely used ones are made only when a layout first shows them.
    private func refreshLayoutItems(_ r: SidebarRowModel) {
        let lines = cardLines
        func shows(_ id: SidebarRowItemId) -> Bool { lines?.shows(id) ?? true }
        terminal.isHidden = r.terminalProcessCount == 0 || !shows(.terminals)
        prBadge.isHidden = r.pullRequestBadge == nil || !shows(.pullRequest)
        issueBadge.isHidden = r.issueBadge == nil || !shows(.issues)
        provider.isHidden = !shows(.agents)
        guard let lines else {
            for v in [branchIcon, branchLabel, subagentIcon, subagentCount, wrappedTitle] as [NSView?] { v?.isHidden = true }
            return
        }
        if !lines.shows(.projectIcon) { monogram.isHidden = true }
        // A hidden time leaves the status alone in the slot.
        if lines.statusInSlot && !lines.timeInSlot && r.topStatus == nil && !r.isPendingSync { duration.text = "" }
        if let token = SidebarRowLine.allCases.lazy.compactMap({ lines[$0]?.first { $0.id == .branch } }).first,
           r.hasContent(token) {
            // `ThreadWorktreeIndicator` (FolderGit2, size-3.5) for a worktree; icon only shows `GitBranch` (size-3) for a
            // plain branch (SidebarThreadRow.tsx:1581-1601).
            let name: IconName? = r.isWorktree ? .folderGit2 : token.form == .compact ? .gitBranch : nil
            if branchIcon?.name != name {
                branchIcon?.removeFromSuperview()
                branchIcon = name.map { IconView(name: $0, size: $0 == .gitBranch ? 12 : 14) }
                if let branchIcon { addSubview(branchIcon) }
            }
            branchIcon?.strokeColor = SB.c(\.iconMuted)
            branchIcon?.isHidden = false
            let label = branchLabel ?? {
                let l = LabelView()
                l.font = SB.font(12); l.lineHeight = 16; l.truncation = .middle
                addSubview(l)
                branchLabel = l
                return l
            }()
            label.text = r.branch ?? ""
            label.color = SB.c(\.secondaryLabel)
            label.isHidden = token.form == .compact
        } else {
            branchIcon?.isHidden = true
            branchLabel?.isHidden = true
        }
        if lines.shows(.subagents), r.runningSubagents > 0 {
            if subagentIcon == nil {
                let icon = IconView(name: .bot, size: 14), count = LabelView()
                count.font = SB.font(12); count.lineHeight = 16
                addSubview(icon); addSubview(count)
                subagentIcon = icon; subagentCount = count
            }
            subagentIcon?.strokeColor = SB.c(\.iconMuted)
            subagentCount?.text = "\(r.runningSubagents)"
            subagentCount?.color = SB.c(\.secondaryLabel)
            subagentIcon?.isHidden = false; subagentCount?.isHidden = false
        } else {
            subagentIcon?.isHidden = true; subagentCount?.isHidden = true
        }
        // `line-clamp-2`; a regenerating title stays on one line (SidebarThreadRow.tsx:1386-1400).
        if lines.titleWraps && !r.isRegeneratingTitle && r.titleTyping == nil {
            let block = wrappedTitle ?? {
                let b = TextBlockView()
                b.lineHeight = 20; b.maxLines = 2
                addSubview(b)
                wrappedTitle = b
                return b
            }()
            block.text = title.text; block.font = title.font; block.color = title.color
            block.isHidden = r.isRenaming
        } else {
            wrappedTitle?.isHidden = true
        }
    }

    /// Lays out the default themes' card from its lines (SidebarThreadRow.tsx:2176-2322): the top line from `left` to
    /// `topEnd`, before the status slot, then the title line `mt-1` and the meta line `mt-0.5`.
    private func layoutCardLines(_ lines: SidebarCardLines, left: CGFloat, right: CGFloat, top: CGFloat, topEnd: CGFloat) {
        guard let r = row else { return }
        removeAllToolTips()
        layoutTooltips = [:]
        let wrapsOn = lines.titleWraps ? lines.titleLine : nil
        let topHeight: CGFloat = wrapsOn == .top ? 40 : 20
        let middleY = top + topHeight + 4
        let middleHeight: CGFloat = wrapsOn == .middle ? 40 : 20
        let bottomY = (lines.middle == nil ? top + topHeight : middleY + middleHeight) + 2
        let bottomRow: CGFloat = lines.titleLine == .bottom ? 20 : 16
        var placed: Set<SidebarRowItemId> = []
        var titleFrame = NSRect.zero
        let showsWrapped = wrappedTitle?.isHidden == false
        for (line, y, rowHeight, end) in [(SidebarRowLine.top, top, CGFloat(20), topEnd), (.middle, middleY, 20, right), (.bottom, bottomY, bottomRow, right)] {
            guard let tokens = lines[line] else { continue }
            var shown: [(SidebarRowToken, SidebarCardLineLayout.Item)] = []
            for token in tokens where token.id == .spacer || r.hasContent(token) {
                if let item = layoutItem(token, stretches: lines.titleStretches) { shown.append((token, item)) }
            }
            // `leadingTopTokens` (SidebarThreadRow.tsx:1813): the pin follows a leading project icon, else leads the line.
            // The load icon follows the pin.
            var items = shown.map(\.1)
            let lead = shown.first?.0.id == .projectIcon ? 1 : 0
            let marks = line == .top ? [pin as NSView?, pressureIcon as NSView?].compactMap { $0 }.filter { !$0.isHidden } : []
            items.insert(contentsOf: marks.map { _ in .fixed(12) }, at: lead)
            var frames = SidebarCardLineLayout.place(items, from: left, to: end)
            for mark in marks {
                let f = frames.remove(at: lead)
                mark.frame = NSRect(x: f.x, y: y + 4, width: 12, height: 12)
            }
            for ((token, _), f) in zip(shown, frames) {
                placed.insert(token.id)
                func centred(_ h: CGFloat, dx: CGFloat = 0, w: CGFloat? = nil) -> NSRect {
                    NSRect(x: f.x + dx, y: y + (rowHeight - h) / 2, width: w ?? max(0, f.width - dx), height: h)
                }
                switch token.id {
                case .projectIcon: monogram.frame = centred(16)
                case .projectName: project.frame = centred(16)
                case .title:
                    let h: CGFloat = line == wrapsOn ? 40 : 20
                    titleFrame = NSRect(x: f.x, y: y, width: f.width, height: 20)
                    title.frame = titleFrame
                    wrappedTitle?.frame = NSRect(x: f.x, y: y, width: f.width, height: h)
                case .environment:
                    environmentGlyph.frame = centred(14, w: 14)
                    environment.frame = centred(16, dx: 20)
                    if token.form == .compact, let label = r.environmentLabel {
                        layoutTooltips[addToolTip(environmentGlyph.frame, owner: self, userData: nil)] = label
                    }
                case .branch:
                    var dx: CGFloat = 0
                    if let icon = branchIcon, !icon.isHidden {
                        let s: CGFloat = icon.name == .gitBranch ? 12 : 14
                        icon.frame = centred(s, w: s)
                        dx = s + 6
                        let branch = r.branch.map { " (\($0))" } ?? ""
                        layoutTooltips[addToolTip(icon.frame, owner: self, userData: nil)] = r.isWorktree
                            ? "Worktree\(branch)" : r.branch ?? ""
                    }
                    branchLabel?.frame = centred(16, dx: dx)
                case .terminals: terminal.frame = centred(14)
                case .subagents:
                    subagentIcon?.frame = centred(14, w: 14)
                    subagentCount?.frame = centred(16, dx: 18)
                    let n = r.runningSubagents
                    layoutTooltips[addToolTip(centred(16), owner: self, userData: nil)] = "\(n) subagent\(n == 1 ? "" : "s") running"
                case .pullRequest: prBadge.frame = centred(16)
                case .issues: issueBadge.frame = centred(16)
                case .agents:
                    provider.frame = centred(14)
                    addToolTip(provider.frame, owner: self, userData: nil)
                case .time: layoutInlineTime(x: f.x, y: y + (rowHeight - 16) / 2)
                case .spacer: break
                }
            }
        }
        for (id, views) in [(SidebarRowItemId.projectName, [project]), (.environment, [environment, environmentGlyph]),
                            (.branch, [branchIcon, branchLabel].compactMap { $0 }),
                            (.subagents, [subagentIcon, subagentCount].compactMap { $0 }), (.agents, [provider])] as [(SidebarRowItemId, [NSView])]
            where !placed.contains(id) {
            views.forEach { $0.isHidden = true }
        }
        if placed.contains(.projectName) { project.isHidden = false }
        if placed.contains(.environment) {
            let form = [lines.top, lines.middle ?? [], lines.bottom ?? []].lazy.compactMap { $0.first { $0.id == .environment } }.first?.form
            environmentGlyph.isHidden = false
            environment.isHidden = form == .compact
        }
        if placed.contains(.agents) { provider.isHidden = false }
        placeRenameField(r.isRenaming ? renameField : nil, over: title,
                         frame: NSRect(x: titleFrame.minX, y: titleFrame.minY - 1, width: titleFrame.width, height: 22))
        if showsWrapped { title.isHidden = true }
    }

    /// One item's flex behaviour (sidebarRowLayout.ts:12-28) with this row's widths; nil when it draws nothing.
    private func layoutItem(_ token: SidebarRowToken, stretches: Bool) -> SidebarCardLineLayout.Item? {
        func text(_ label: LabelView?, lead: CGFloat = 0) -> CGFloat { lead + ceil(label?.textWidth ?? 0) + 1 }
        switch token.id {
        case .spacer: return .spacer
        case .title:
            let natural = wrappedTitle?.isHidden == false ? .infinity : text(title)
            return stretches ? .stretch(min: 48) : .text(natural: natural, min: 48)
        case .projectIcon: return monogram.isHidden ? nil : .fixed(16)
        case .projectName: return .text(natural: text(project), min: 0)
        case .environment: return token.form == .compact ? .fixed(14) : .text(natural: text(environment, lead: 20), min: 0)
        case .branch:
            let icon: CGFloat = branchIcon.map { $0.isHidden ? 0 : $0.name == .gitBranch ? 12 : 14 } ?? 0
            if token.form == .compact { return icon > 0 ? .fixed(icon) : nil }
            return .text(natural: text(branchLabel, lead: icon > 0 ? icon + 6 : 0), min: 0)
        case .terminals: return terminal.isHidden ? nil : .fixed(14)
        case .subagents: return subagentIcon?.isHidden == false ? .fixed(text(subagentCount, lead: 18)) : nil
        case .pullRequest: return prBadge.isHidden ? nil : .fixed(prBadge.preferredWidth)
        case .issues: return issueBadge.isHidden ? nil : .fixed(issueBadge.preferredWidth)
        case .agents: return provider.preferredWidth > 0 ? .fixed(provider.preferredWidth) : nil
        case .time: return .fixed(inlineTimeWidth)
        }
    }

    /// The status, or the activity time, inline on a line: `text-xs tabular-nums`, its icon `size-3.5`.
    private var inlineTimeWidth: CGFloat {
        var w: CGFloat = statusIcon.shows && !statusLabel.text.isEmpty ? 18 : 0
        if !statusLabel.text.isEmpty { w += ceil(statusLabel.textWidth) + 1 }
        if !duration.text.isEmpty { w += (statusLabel.text.isEmpty ? 0 : 4) + ceil(duration.textWidth) + 1 }
        return w
    }

    private func layoutInlineTime(x: CGFloat, y: CGFloat) {
        var x = x
        if statusIcon.shows && !statusLabel.text.isEmpty { statusIcon.frame = NSRect(x: x, y: y + 1, width: 14, height: 14); x += 18 }
        if !statusLabel.text.isEmpty {
            let w = ceil(statusLabel.textWidth) + 1
            statusLabel.frame = NSRect(x: x, y: y, width: w, height: 16); x += w + 4
        }
        if !duration.text.isEmpty { duration.frame = NSRect(x: x, y: y, width: ceil(duration.textWidth) + 1, height: 16) }
    }

    /// Dither (after Capy): 48pt, the icon and title on the first line with the status at its right, then the
    /// project, branch and badges on a small gray line.
    private var capyRow: Bool { row?.dither == true }
    /// Redesign's one-line row (`SidebarRowModel.oneLine`).
    private var oneLine: Bool { row?.dither == true && row?.oneLine == true }

    /// The one-line row's status slot: `quietStatus`'s glyph, the working dots, or "Pending", then the age in muted
    /// 12pt tabular figures. Runs after the two-line status so the working timer and the Woke button keep their wiring.
    private func applyQuietStatus(_ r: SidebarRowModel, grid: Bool) {
        statusLabel.text = ""
        statusIcon.set(nil, color: .clear)
        switch r.quietStatus {
        case .pending:
            statusLabel.text = "Pending"
            statusLabel.font = SB.font(12)
            statusLabel.color = SB.c(\.sidebarMutedForeground)
        case .glyph(let icon, let tone):
            statusIcon.set(icon, color: Self.quietTone(tone))
        case .woke:
            // Blue, as T3 6316 made Woke (#55660).
            statusIcon.set(.alarmClock, color: SB.c(\.info))
        case .working, .none:
            break
        }
        // The working dots carry their own timer; every other row shows its age.
        if !grid { duration.text = r.isPendingSync ? "" : r.timeLabel }
        duration.color = SB.c(\.sidebarMutedForeground)
        duration.font = SB.tabular(12)
    }

    /// Redesign's status colors, as `SB.designColor` resolves them under Redesign.
    static func quietTone(_ tone: SidebarRowModel.QuietStatus.Tone) -> NSColor {
        switch tone {
        case .info: SB.c(\.info)
        case .warning: SB.c(\.warning)
        case .error: SB.c(\.error)
        }
    }

    private func refreshCapyGroup(_ r: SidebarRowModel, snoozes: Bool, visible: Bool) {
        let g = capyGroup ?? {
            let g = CapyHoverGroup()
            g.all.forEach(addSubview)
            HoverReveal.snap(g.all, visible: false, hides: true)
            let id: () -> ThreadId? = { [weak self] in self?.row?.id }
            g.settle.action = { [weak self] in if let i = id() { self?.actions.settle(i) } }
            g.unsettle.action = { [weak self] in if let i = id() { self?.actions.unsettle(i) } }
            sweeps(g.settle)
            sweeps(g.unsettle)
            g.snooze.action = { [weak self, weak g] in if let i = id(), let g { self?.actions.snooze(i, g.snooze) } }
            g.more.action = { [weak self, weak g] in if let i = id(), let g { self?.actions.moreMenu(i, g.more) } }
            capyGroup = g
            return g
        }()
        // The jump label is read only while the actions show, so a resting list never asks for it.
        let hint = visible ? actions.jumpHint(r.id) : nil
        if let hint { g.jump.keys = hint }
        let shown: [NSView] = (hint == nil ? [] : [g.jump]) + [r.action == .unsettle ? g.unsettle : g.settle] + (snoozes ? [g.snooze] : []) + [g.more]
        let gone = g.all.filter { v in !shown.contains { $0 === v } }
        HoverReveal.snap(gone, visible: false, hides: true)
        HoverReveal.fade(shown, visible: visible, hides: true)
        if g.shown.map(ObjectIdentifier.init) != shown.map(ObjectIdentifier.init) { g.shown = shown; needsLayout = true }
    }

    /// Places Dither's hover group from `right` leftward and returns its left edge.
    private func layoutCapyGroup(_ g: CapyHoverGroup, right: CGFloat, top: CGFloat) -> CGFloat {
        var x = right + 3
        for v in g.shown.reversed() {
            let w = v === g.jump ? ceil(g.jump.intrinsicContentSize.width) : (v as? RowActionButton)?.preferredWidth ?? 20
            let h: CGFloat = v === g.jump ? min(20, g.jump.intrinsicContentSize.height) : 20
            x -= w
            v.frame = NSRect(x: x, y: top + (20 - h) / 2, width: w, height: h)
            x -= v === g.jump ? 4 : 1
        }
        return x
    }

    override func layout() {
        super.layout()
        defer { typing?.follow() }
        let w = bounds.width
        let capy = capyRow
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // `li py-0.5` around the surface: 78pt with a meta line, 60pt without one, where T3's content goes
        // `h-auto` (SidebarThreadRow.tsx:1548-1550, 1580-1581 at 5258).
        surface.frame = oneLine ? CGRect(x: 0, y: 0, width: w, height: SidebarItem.rowFill)
            : capy ? CGRect(x: 0, y: 1, width: w, height: bounds.height - 2) : CGRect(x: 0, y: 2, width: w, height: bounds.height - 4)
        CATransaction.commit()
        if oneLine { return layoutOneLine() }
        let left: CGFloat = capy ? 8 : 10, right = w - (capy ? 8 : 10), top: CGFloat = capy ? 5 : 10
        // Line 1: favicon, project, pin, status slot.
        var x = left
        if !monogram.isHidden { monogram.frame = NSRect(x: x, y: top + 2, width: 16, height: 16); x += 16 + 6 }
        if capy { capyIcon.frame = NSRect(x: left, y: top + 2, width: 16, height: 16) }
        var slotRight = right
        var slotLeft = right
        // `-mr-1` on Settle, buttons stretch to the 20px slot. Placed while hidden too, so a fade-out stays put.
        let sw = settleButton.preferredWidth
        settleButton.frame = NSRect(x: right + 4 - sw, y: top, width: sw, height: 20)
        let zw = snoozeButton.preferredWidth
        snoozeButton.frame = NSRect(x: settleButton.frame.minX - zw, y: top, width: zw, height: 20)
        var actionsLeft = (showsSnooze ? snoozeButton : settleButton).frame.minX
        if capy, let g = capyGroup { actionsLeft = layoutCapyGroup(g, right: right, top: top) }
        if showsActions { slotLeft = actionsLeft }
        // Status label at rest (absolute and faded while actions show). Woke is itself an action, so it stays in
        // the flow beside the hover actions instead of under them (Sidebar.tsx:2023-2030).
        let wokeBeside = showsActions && !wokeButton.isHidden
        let statusRight = wokeBeside ? actionsLeft : slotRight
        var sx = statusRight
        let inline = timeInline
        if !duration.text.isEmpty && !inline {
            let dw = ceil(duration.textWidth)
            duration.frame = NSRect(x: sx - dw, y: top + 2, width: dw + 1, height: 16)
            rollingDuration?.frame = duration.frame
            sx -= dw + (statusLabel.text.isEmpty ? 0 : 4)
        }
        if !statusLabel.text.isEmpty && !inline {
            let lw = ceil(statusLabel.textWidth)
            statusLabel.frame = NSRect(x: sx - lw, y: top + 2, width: lw + 1, height: 16)
            sx -= lw
            if statusIcon.shows { statusIcon.frame = NSRect(x: sx - 4 - 16, y: top + 2, width: 16, height: 16); sx -= 20 }
        }
        if !wokeButton.isHidden { wokeButton.frame = NSRect(x: sx, y: top, width: statusRight - sx, height: 20) }
        if wokeBeside { slotLeft = sx }
        if !workingGrid.isHidden {
            if statusLabel.text.isEmpty && duration.text.isEmpty {
                workingGrid.frame = NSRect(x: statusRight - 16, y: top + 2, width: 16, height: 16); sx = statusRight - 16
            } else {
                workingGrid.frame = NSRect(x: sx - 4 - 16, y: top + 2, width: 16, height: 16); sx -= 20
            }
        }
        // `min-w-8`, while the slot holds the time; a layout that moves the time leaves it only what it shows.
        let restWidth = cardLines.map { !$0.timeInSlot } == true ? slotRight - sx : max(32, slotRight - sx)
        if !showsActions { slotLeft = slotRight - restWidth }
        if lift != nil {
            let bw = lift?.verb == nil ? 0 : dropBadge?.preferredWidth ?? 0
            slotLeft = right - bw
            dropBadge?.frame = NSRect(x: slotLeft, y: top, width: bw, height: 20)
        }
        slotRight = slotLeft
        if let lines = cardLines {
            // The pin goes on the top line, after a leading project icon (SidebarThreadRow.tsx:1813, 2197-2205).
            return layoutCardLines(lines, left: left, right: right, top: top, topEnd: slotRight - 6)
        }
        if let icon = pressureIcon, !icon.isHidden {
            icon.frame = NSRect(x: slotRight - 6 - 12, y: top + 4, width: 12, height: 12); slotRight -= 18
        }
        if !pin.isHidden { pin.frame = NSRect(x: slotRight - 6 - 12, y: top + 4, width: 12, height: 12); slotRight -= 18 }
        if capy {
            // Title beside the icon, before the status slot; the meta line under it starts with the project. In a
            // section the header carries the icon and the row sits flush with it.
            let tx = row?.inProjectSection == true ? left : left + 24
            title.frame = NSRect(x: tx, y: top, width: max(0, slotRight - 6 - tx), height: 20)
            placeRenameField(row?.isRenaming == true ? renameField : nil, over: title,
                             frame: NSRect(x: tx, y: top - 1, width: max(0, right - tx), height: 22))
        } else {
            project.isHidden = false
            project.frame = NSRect(x: x, y: top + 2, width: max(0, slotRight - 6 - x), height: 16)
            // Line 2: title, `mt-1`.
            title.frame = NSRect(x: left, y: top + 24, width: right - left, height: 20)
            placeRenameField(row?.isRenaming == true ? renameField : nil, over: title,
                             frame: NSRect(x: left, y: top + 23, width: right - left, height: 22))
        }
        if !DesignGeometry.usesClassic(self), row?.hasMetaLine == false {
            // `titleLineIcons` (T3 5258 SidebarThreadRow.tsx:1304-1311): the providers, `gap-1`.
            let stackWidth = provider.preferredWidth
            provider.frame = NSRect(x: right - stackWidth, y: top + 27, width: stackWidth, height: 14)
            title.frame.size.width = max(0, right - left - stackWidth - (stackWidth > 0 ? 6 : 0))
            environment.isHidden = true
            environmentGlyph.isHidden = true
            return
        }
        environment.isHidden = false
        // Line 3: environment and provider, `mt-0.5`, text-xs. Dither: the meta line under the title.
        let y3 = capy ? top + 21 : top + 46
        let stackWidth = provider.preferredWidth
        provider.frame = NSRect(x: right - stackWidth, y: y3 + 1, width: stackWidth, height: 14)
        removeAllToolTips()
        if stackWidth > 0 { addToolTip(provider.frame, owner: self, userData: nil) }
        var trailing = stackWidth > 0 ? right - stackWidth : capy ? right + 4 : right
        // The terminal glyph follows the environment, `gap-1.5` before the provider group; then the pull request and issue.
        if !issueBadge.isHidden {
            let iw = issueBadge.preferredWidth
            issueBadge.frame = NSRect(x: trailing - 6 - iw, y: y3, width: iw, height: 16); trailing -= iw + 6
        }
        if !prBadge.isHidden {
            let pw = prBadge.preferredWidth
            prBadge.frame = NSRect(x: trailing - 6 - pw, y: y3, width: pw, height: 16); trailing -= pw + 6
        }
        if !terminal.isHidden { terminal.frame = NSRect(x: trailing - 6 - 14, y: y3 + 1, width: 14, height: 14); trailing -= 20 }
        var bx = left
        if capy {
            bx = row?.inProjectSection == true ? left : left + 24
            // The project icon names the project; the meta line spells it out only when there is no environment to show.
            let showsProject = !project.text.isEmpty && environment.text.isEmpty && row?.inProjectSection != true
            project.isHidden = !showsProject
            let pw = showsProject ? min(ceil(project.textWidth) + 1, max(0, trailing - bx)) : 0
            project.frame = NSRect(x: bx, y: y3, width: pw, height: 16)
            if pw > 0 { bx += pw + 8 }
        }
        if !environmentGlyph.isHidden {
            // Redesign keeps its 12pt meta glyph; the default themes draw `size-3.5`, then `gap-1.5`.
            let glyph: CGFloat = DesignGeometry.usesClassic(self) ? 12 : 14
            environmentGlyph.frame = NSRect(x: bx, y: y3 + (16 - glyph) / 2, width: glyph, height: glyph)
            bx += glyph + 6
        }
        environment.frame = NSRect(x: bx, y: y3, width: max(0, trailing - 6 - bx), height: 16)
    }

    /// Redesign's one-line row, on the nav rows' columns: a 16pt icon column 8 in (the project icon, or the provider
    /// under a project header), the title on the label edge `Space.s` after it, then badges, pin, the status and the
    /// age at the right. Hover trades the status and age for the action group.
    private func layoutOneLine() {
        let w = bounds.width, mid = SidebarItem.rowFill / 2
        let left: CGFloat = 8, right = w - 8
        let gap: CGFloat = 6
        let tx = left + 16 + RedesignTokens.Space.s
        for v in [project, capyIcon, environment, environmentGlyph] as [NSView] { v.isHidden = true }
        monogram.frame = NSRect(x: left, y: mid - 8, width: 16, height: 16)
        // A one-glyph stack is 12 wide; it centres in the column.
        let pw = provider.preferredWidth
        provider.frame = NSRect(x: left + (16 - min(pw, 16)) / 2, y: mid - 7, width: pw, height: 14)
        removeAllToolTips()
        if pw > 0 { addToolTip(provider.frame, owner: self, userData: nil) }
        var actionsLeft = right
        if let g = capyGroup { actionsLeft = layoutCapyGroup(g, right: right, top: mid - 10) }
        // The status cluster, from the right: the age (or the working timer), then the glyph, dots or "Pending".
        let wokeBeside = showsActions && !wokeButton.isHidden
        var sx = wokeBeside ? actionsLeft - 2 : right
        if !duration.text.isEmpty {
            let dw = ceil(duration.textWidth)
            duration.frame = NSRect(x: sx - dw, y: mid - 8, width: dw + 1, height: 16)
            rollingDuration?.frame = duration.frame
            sx -= dw + gap
        }
        if !statusLabel.text.isEmpty {
            let lw = ceil(statusLabel.textWidth)
            statusLabel.frame = NSRect(x: sx - lw, y: mid - 8, width: lw + 1, height: 16)
            sx -= lw + gap
        }
        if statusIcon.shows {
            statusIcon.frame = NSRect(x: sx - 16, y: mid - 8, width: 16, height: 16)
            if !wokeButton.isHidden { wokeButton.frame = statusIcon.frame.insetBy(dx: -2, dy: -2) }
            sx -= 16 + gap
        }
        if !workingGrid.isHidden { workingGrid.frame = NSRect(x: sx - 16, y: mid - 8, width: 16, height: 16); sx -= 16 + gap }
        var titleRight = showsActions ? (wokeBeside ? sx : actionsLeft - gap) : sx
        if lift != nil {
            let bw = lift?.verb == nil ? 0 : dropBadge?.preferredWidth ?? 0
            dropBadge?.frame = NSRect(x: right - bw, y: mid - 10, width: bw, height: 20)
            titleRight = right - bw - gap
        }
        if let icon = pressureIcon, !icon.isHidden {
            icon.frame = NSRect(x: titleRight - 12, y: mid - 6, width: 12, height: 12); titleRight -= 12 + gap
        }
        if !pin.isHidden { pin.frame = NSRect(x: titleRight - 12, y: mid - 6, width: 12, height: 12); titleRight -= 12 + gap }
        // The pull request, issue and terminal badges sit between the title and the status, where they fit.
        for badge in [prBadge, issueBadge, terminal] as [NSView] where !badge.isHidden {
            let bw = badge === terminal ? 14 : (badge as? PullRequestBadgeView)?.preferredWidth ?? (badge as? SidebarIssueBadgeView)?.preferredWidth ?? 16
            badge.frame = NSRect(x: titleRight - bw, y: mid - (badge === terminal ? 7 : 8), width: bw, height: badge === terminal ? 14 : 16)
            titleRight -= bw + gap
        }
        title.frame = NSRect(x: tx, y: mid - 10, width: max(0, titleRight - tx), height: 20)
        placeRenameField(row?.isRenaming == true ? renameField : nil, over: title,
                         frame: NSRect(x: tx, y: mid - 11, width: max(0, right - tx), height: 22))
    }
}

extension SidebarCardRowView: NSViewToolTipOwner {
    /// Asked only when the tooltip shows, so a resting list never builds it.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let r = row else { return "" }
        if let text = layoutTooltips[tag] { return text }
        return actions.providerTooltip(r.id) ?? r.providers.map(SidebarProviderUpdatePillModel.displayName).joined(separator: ", ")
    }
}

/// The status icon slot: a 16px lucide glyph swapped per status.
final class StatusIconSlot: NSView {
    private(set) var icon: IconName?
    private var view: IconView?
    private var filled: FilledGlyphView?
    /// Something shows, outline or filled.
    var shows: Bool { icon != nil || filled?.isHidden == false }
    override var isFlipped: Bool { true }

    /// Set by `set(status:)`: the glyph is 14px whatever the slot's size. Redesign's own glyphs fill the slot.
    private var fixedSize = false

    func set(_ name: IconName?, color: NSColor) {
        set(name, color: color, fixed: false)
    }

    private func set(_ name: IconName?, color: NSColor, fixed: Bool) {
        if fixedSize != fixed { fixedSize = fixed; needsLayout = true }
        filled?.isHidden = true
        if name != icon {
            view?.removeFromSuperview()
            view = name.map { IconView(name: $0, size: 16) }
            if let view { view.frame = bounds; view.autoresizingMask = [.width, .height]; addSubview(view); needsLayout = true }
            icon = name
        }
        view?.strokeColor = color
    }

    /// The default themes' `TopStatusIcon` (6316 SidebarThreadRow.tsx:700-722): one 14px glyph on every row kind,
    /// centered in the slot and lifted half a pixel; the statuses that ask for something are filled.
    func set(status: SidebarTopStatus?, color: NSColor) {
        guard let status else { set(nil, color: .clear); return }
        if let glyph = SB.filledStatusIcon(status) {
            set(nil, color: .clear, fixed: true)
            let v = filled ?? {
                let v = FilledGlyphView(glyph, color: color)
                addSubview(v)
                filled = v
                return v
            }()
            v.glyph = glyph
            v.color = color
            v.isHidden = false
        } else {
            set(SB.statusIcon(status), color: color, fixed: true)
        }
    }

    override func layout() {
        super.layout()
        // `size-3.5 -translate-y-[0.5px]`.
        let r = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2 - 0.5, width: 14, height: 14)
        filled?.frame = r
        if let view { view.frame = fixedSize ? r : bounds }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// `SidebarProviderStack` (SidebarThreadRow.tsx:179-222), one glyph per driver, the most recent at the right edge.
/// Default themes: the current provider 14px at 60%, earlier ones 12px, gray, at 35%, `gap-1.5`. Redesign: every
/// glyph 12px in the secondary color. Past three drivers a "+N" leads.
final class ProviderStackView: NSView {
    private var built: (drivers: [String], dither: Bool)?
    private var glyphs: [NSView] = []
    private let more = LabelView()
    private var dither = false
    private(set) var preferredWidth: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(_ drivers: [String], dither: Bool) {
        let (shown, overflow) = SidebarListBuilder.cappedProviders(drivers)
        self.dither = dither
        if built?.drivers != shown || built?.dither != dither {
            glyphs.forEach { $0.removeFromSuperview() }
            glyphs = shown.enumerated().map { i, driver in
                let current = i == 0 && !dither
                let v = current ? ProviderIcon.make(driver: driver, displayName: SidebarProviderUpdatePillModel.displayName(driver), size: 14,
                                                    color: Themed.color(\.foreground))
                    : Self.mono(driver, color: Themed.color(\.foreground))
                v.alphaValue = dither ? 1 : current ? 0.6 : 0.35
                addSubview(v)
                return v
            }
            built = (shown, dither)
        }
        if dither { for case let v as IconView in glyphs { v.strokeColor = SB.c(\.secondaryLabel) } }
        more.text = overflow > 0 ? "+\(overflow)" : ""
        more.font = SB.tabular(dither ? 10 : 11)
        more.lineHeight = 14
        more.color = dither ? SB.c(\.secondaryLabel) : SB.c(\.mutedForeground, 0.6)
        if more.superview == nil && overflow > 0 { addSubview(more) }
        more.isHidden = overflow == 0
        let gap: CGFloat = dither ? 4 : 6
        preferredWidth = glyphs.enumerated().reduce(0) { $0 + glyphSize($1.offset) } + gap * CGFloat(max(0, glyphs.count - 1))
            + (overflow > 0 ? ceil(more.textWidth) + 1 + gap : 0)
        needsLayout = true
    }

    private func glyphSize(_ i: Int) -> CGFloat { i == 0 && !dither ? 14 : 12 }

    override func layout() {
        super.layout()
        let gap: CGFloat = dither ? 4 : 6
        var x = bounds.width
        for (i, v) in glyphs.enumerated() {
            let s = glyphSize(i)
            x -= s
            v.frame = NSRect(x: x, y: (bounds.height - s) / 2, width: s, height: s)
            x -= gap
        }
        if !more.isHidden {
            let w = ceil(more.textWidth) + 1
            more.frame = NSRect(x: x - w, y: (bounds.height - 14) / 2, width: w, height: 14)
        }
    }

    /// A one-color glyph: Claude's spark and OpenCode's frame take the color instead of their brand fills.
    private static func mono(_ driver: String, color: NSColor) -> NSView {
        switch driver {
        case "claudeAgent": IconView(definition: ProviderIcon.monoClaude, size: 12, color: color)
        case "opencode": IconView(definition: ProviderPackageIcons.openCodeOuter, size: 12, color: color)
        case "grok": IconView(definition: ProviderPackageIcons.grok, size: 12, color: color)
        default: ProviderIcon.make(driver: driver, displayName: SidebarProviderUpdatePillModel.displayName(driver), size: 12, color: color)
        }
    }
}

/// The slim row (Sidebar.tsx:1791-1953): `h-9 px-2.5 gap-2.5`, used on the snoozed and settled shelves.
final class SidebarSlimRowView: SidebarRowBase {
    private var glimmer: SidebarTitleGlimmer?
    private var typing: TitleTypingOverlay?
    private let surface = CALayer()
    let monogram = ProjectMonogramView()
    let title = LabelView()
    let pin = PinButton()
    let terminal = TerminalStatusGlyph()
    let prBadge = PullRequestBadgeView()
    let issueBadge = SidebarIssueBadgeView()
    private let time = LabelView()
    /// The Woke pill's `size-3` alarm clock, before "Woke" in the time slot (Sidebar.tsx:1871-1888).
    private let wokeIcon = IconView(name: .alarmClock, size: 12)
    let wokeButton = WokeDismissButton()
    /// Hovered with the Woke pill showing: the action sits beside the pill instead of over it.
    private var wokeBeside = false
    private var actionButton: RowActionButton?
    private var actionKind: SidebarRowModel.Action?
    /// A settled row's Archive, left of Un-settle on hover (the user, 2026-10-29). Built on the first settled row.
    private var archiveButton: RowActionButton?
    var actions = SidebarRowActions()
    /// The two-line folder row's meta line (`folder-multiline`, SidebarThreadRow.tsx:1266-1325 at 4928), built on the
    /// first such row so one-line rows never make it.
    private var meta: MetaLine?
    /// A group member's connector and its status icon, which stands alone in the time slot (`outline`, 6316
    /// SidebarThreadRow.tsx:1885-1905, 2020-2040). Built on the first member row.
    private var connector: SidebarGroupConnector?
    private var outlineStatus: StatusIconSlot?
    /// The row is a group member drawn as T3's `outline` row; Redesign keeps its own rows under the section.
    private var isOutline: Bool { row.map { $0.groupOutline != nil && !$0.dither } ?? false }

    /// `mt-0.5 flex items-center gap-1.5 text-secondary-label text-xs`: the environment's machine and label, then
    /// the terminal, pull request and issue, then the agents at the end (T3 5258 SidebarThreadRow.tsx:1284-1302).
    @MainActor final class MetaLine {
        /// `EnvironmentMachineIcon size-3.5 shrink-0 text-icon-muted`.
        let glyph = EnvironmentMachineGlyphView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        let label = LabelView("", font: DSFont.ui(12))
        let provider = ProviderStackView()
        var views: [NSView] { [glyph, label, provider] }
        init(in row: NSView) {
            label.lineHeight = 16
            views.forEach(row.addSubview)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        surface.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "borderColor": NSNull()]
        surface.cornerRadius = 8
        layer?.addSublayer(surface)
        for v in [monogram, title, pin, terminal, prBadge, issueBadge, time, wokeIcon, wokeButton] as [NSView] { addSubview(v) }
        issueBadge.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.linkedItems(r.id) } }
        prBadge.onClick = { [weak self] in if case .row(let r)? = self?.item { self?.actions.pullRequest(r.id) } }
        prBadge.onOpenURL = { [weak self] url in if case .row(let r)? = self?.item { self?.actions.pullRequestURL(r.id, url) } }
        wokeButton.label = time
        wokeButton.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.acknowledgeWake(r.id) } }
        title.lineHeight = 20
        time.font = SB.tabular(12); time.lineHeight = 16
        pin.action = { [weak self] in if case .row(let r)? = self?.item { self?.actions.unpin(r.id) } }
        onContextMenu = { [weak self] id, event in if let self { self.actions.contextMenu(id, event, self) } }
    }

    var row: SidebarRowModel? { if case .row(let r)? = item { r } else { nil } }

    override func refresh() {
        surface.cornerRadius = rowRadius
        guard let r = row else { return }
        let hovered = state.hovered || isKeyboardFocused
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.backgroundColor = SidebarRowBase.surfaceColor(r, hovered: state.hovered || isFileDragOver,
            pressed: state.active && DesignGeometry.usesClassic(self))?.cgColor(in: self)
        applyRing(surface)
        applyLift(surface)
        CATransaction.commit()
        let unsettle = r.action == .unsettle
        // Dimmed favicon at rest, restored on hover. A group member (`outline`) dims it only when settled
        // (6316 SidebarThreadRow.tsx:1552-1562).
        let dim = (isOutline ? unsettle : !r.isActive || unsettle) && !hovered
        monogram.projectTitle = r.projectTitle ?? r.projectLabel ?? ""
        monogram.source = r.projectIcon
        monogram.isHidden = r.inProjectSection
        monogram.dimmed = dim
        HoverReveal.fade(monogram, to: dim ? 0.4 : 1) // `transition-opacity` (Sidebar.tsx:1827-1830)
        title.text = r.title
        title.font = SB.font(14, r.recedes ? .regular : .medium)
        if r.inProjectSection || isOutline {
            // Folder and outline rows are not `slim`, so their titles take the card's colors
            // (SidebarThreadRow.tsx:1086-1094 at 4928, 1396-1405 at 6316).
            title.color = r.recedes && !hovered ? SB.c(\.foreground, 0.75)
                : r.status == .failed && !r.isUnread && !r.isWoke ? SB.c(\.foreground, 0.95) : SB.c(\.foreground)
        } else if hovered {
            title.color = SB.c(\.foreground)
        } else if unsettle {
            title.color = SB.c(\.secondaryLabel, DesignGeometry.usesClassic(self) ? 0.7 : 1)
        } else {
            title.color = r.recedes ? SB.c(\.secondaryLabel, 0.7)
                : r.isActive || r.isWoke || r.status == .input || r.status == .request ? SB.c(\.foreground)
                : r.isUnread ? SB.c(\.mutedForeground) : SB.c(\.secondaryLabel, 0.7)
        }
        if r.dither && r.oneLine {
            // Redesign's one-line rows, as `SidebarCardRowView` draws them.
            title.font = SB.font(13, r.needsUser ? .medium : .regular)
            title.color = r.needsUser || hovered || r.isActive || r.isSelected ? SB.c(\.foreground) : SB.c(\.foreground, RedesignTokens.Text.quiet)
        }
        if r.isRegeneratingTitle, r.titleTyping == nil { title.color = SB.c(\.mutedForeground) }
        SidebarTitleGlimmer.sync(&glimmer, over: title, active: r.isRegeneratingTitle && r.titleTyping == nil)
        TitleTypingOverlay.sync(&typing, over: title, phase: r.titleTyping)
        pin.isHidden = !showsPin(r)
        syncPressureIcon(lift == nil ? r.hostPressureNote : nil)
        terminal.count = r.terminalProcessCount
        prBadge.badge = r.pullRequestBadge
        issueBadge.badge = r.issueBadge
        // After the badges, which show themselves when set; the row layout may hide them again.
        configureMeta(r)
        let woke = r.isWoke && r.snoozeLabel == nil && !r.isPendingSync
        time.setTooltip(r.isPendingSync ? "Waiting to sync with its environment" : nil)
        if r.isPendingSync {
            // SidebarThreadRow.tsx:1414-1417 at 5258: `text-xs` in the secondary label color.
            time.text = "Pending"
            time.color = SB.c(\.secondaryLabel)
            time.font = SB.font(12)
        } else if let snooze = r.snoozeLabel {
            time.text = snooze
            // Redesign: the accent, as the Snoozed header has it, where T3 has its info blue.
            let tone = r.dither ? SB.c(\.primary) : SB.c(\.infoForeground)
            time.color = tone
            time.font = SB.tabular(12)
            wokeIcon.strokeColor = tone
        } else if woke {
            // A wake can land straight in the settled tail, so the pill shows there too (Sidebar.tsx:1871-1873).
            // Info blue since 6316 (#55660, SidebarThreadRow.tsx:791-795).
            time.text = "Woke"
            time.color = SB.status(.woke)
            time.font = SB.font(12, .medium)
            wokeIcon.strokeColor = SB.status(.woke)
        } else if isOutline {
            // Outline rows show no time: a status stands as its icon alone (SidebarThreadRow.tsx:2020-2040).
            time.text = ""
        } else {
            time.text = r.inProjectSection ? r.statusLabel ?? r.timeLabel : r.timeLabel
            time.color = unsettle && !hovered && DesignGeometry.usesClassic(self) ? SB.c(\.secondaryLabel, 0.7) : SB.c(\.secondaryLabel)
            time.font = SB.tabular(12)
        }
        configureOutline(r, woke: woke)
        wokeIcon.isHidden = !(woke || (!DesignGeometry.usesClassic(self) && r.snoozeLabel != nil)) || lift != nil
        wokeButton.isHidden = !woke || lift != nil
        if !woke { time.isUnderlined = false }
        HoverReveal.fade([time, wokeIcon], visible: !hovered || r.isWoke) // Sidebar.tsx:1857-1860
        if actionKind != r.action {
            actionButton?.removeFromSuperview()
            let b: RowActionButton
            switch r.action {
            case .unsnooze: b = RowActionButton(icon: .alarmClockOff, size: 12, accessibility: "Wake thread now")
            case .unsettle: b = RowActionButton(icon: .undo2, size: 14, accessibility: "Un-settle thread")
            case .settle:
                b = RowActionButton(icon: .check, size: 12, accessibility: "Settle thread")
                b.padding = 8 // `px-2`
            }
            b.action = { [weak self] in
                guard let self, let r = self.row else { return }
                switch r.action {
                case .unsnooze: self.actions.unsnooze(r.id)
                case .unsettle: self.actions.unsettle(r.id)
                case .settle: self.actions.settle(r.id)
                }
            }
            sweeps(b)
            addSubview(b)
            HoverReveal.snap([b], visible: false, hides: true)
            actionButton = b
            actionKind = r.action
        }
        if unsettle, archiveButton == nil {
            let b = RowActionButton(icon: .archive, size: 14, accessibility: "Archive thread")
            b.action = { [weak self] in if let r = self?.row { self?.actions.archive(r.id) } }
            addSubview(b)
            HoverReveal.snap([b], visible: false, hides: true)
            archiveButton = b
        }
        // `opacity-0 transition-opacity group-any-hover/sidebar-row:opacity-100` (Sidebar.tsx:1903,1920,1937).
        if let actionButton { HoverReveal.fade([actionButton], visible: hovered, hides: true) }
        if let archiveButton {
            if unsettle { HoverReveal.fade([archiveButton], visible: hovered, hides: true) } else { HoverReveal.snap([archiveButton], visible: false, hides: true) }
        }
        wokeBeside = hovered && woke && actionButton != nil
        // The lifted row trades the time and action for the drop verb (Sidebar.tsx:1847-1849).
        if lift != nil {
            time.isHidden = true
            actionButton?.isHidden = true
            archiveButton?.isHidden = true
        } else if time.isHidden {
            time.isHidden = false
        }
        // The `sr-only` "Regenerating title" status (Sidebar.tsx:1838-1842).
        setAccessibilityLabel([r.title, r.isRegeneratingTitle ? "Regenerating title" : nil].compactMap { $0 }.joined(separator: ", "))
        setAccessibilitySelected(r.isActive) // `aria-current="page"` (Sidebar.logic.ts:59)
        needsLayout = true
    }

    private func configureOutline(_ r: SidebarRowModel, woke: Bool) {
        guard isOutline else {
            connector?.layer.isHidden = true
            outlineStatus?.isHidden = true
            return
        }
        if connector == nil {
            let c = SidebarGroupConnector()
            layer?.addSublayer(c.layer)
            connector = c
        }
        let top = r.isPendingSync || r.snoozeLabel != nil || woke ? nil : r.topStatus
        if top != nil, outlineStatus == nil {
            let slot = StatusIconSlot()
            addSubview(slot)
            outlineStatus = slot
        }
        if let top, let glyph = SB.statusIcon(top) {
            if r.dither { outlineStatus?.set(glyph, color: SB.status(top)) } else { outlineStatus?.set(status: top, color: SB.status(top)) }
        }
        outlineStatus?.isHidden = top == nil || state.hovered || isKeyboardFocused || lift != nil
    }

    private func configureMeta(_ r: SidebarRowModel) {
        guard r.folderMultiline || isOutline else {
            meta?.views.forEach { $0.isHidden = true }
            [branchIcon, branchLabel, subagentIcon, subagentCount].forEach { $0?.isHidden = true }
            // A one-line folder row shows the terminal and issues unless the layout hides them (SidebarThreadRow.tsx:1981-1982).
            if let layout = r.rowLayout, !r.dither {
                if layout.hidden.contains(where: { $0.id == .terminals }) { terminal.isHidden = true }
                if layout.hidden.contains(where: { $0.id == .issues }) { issueBadge.isHidden = true }
            }
            return
        }
        let meta = self.meta ?? MetaLine(in: self)
        self.meta = meta
        meta.label.text = r.environmentLabel ?? ""
        meta.label.color = SB.c(\.secondaryLabel)
        meta.label.isHidden = r.environmentLabel == nil
        meta.glyph.kind = r.environmentLabel == nil ? nil : r.environmentMachine
        meta.glyph.isHidden = r.environmentLabel == nil
        meta.glyph.color = SB.c(\.iconMuted)
        // An empty meta line is left out and its trailing icons join the title line (`titleLineIcons`).
        meta.provider.set(r.providers, dither: false)
        meta.provider.isHidden = false
        guard let lines = r.folderLines else {
            [branchIcon, branchLabel, subagentIcon, subagentCount].forEach { $0?.isHidden = true }
            return
        }
        // Only what the layout places shows (6316 SidebarThreadRow.tsx:1754-1797).
        let tokens = lines.titleLine + (lines.meta ?? [])
        func token(_ id: SidebarRowItemId) -> SidebarRowToken? { tokens.first { $0.id == id } }
        let env = token(.environment)
        meta.glyph.isHidden = r.environmentLabel == nil || env == nil
        meta.label.isHidden = meta.glyph.isHidden || env?.form == .compact
        meta.provider.isHidden = token(.agents) == nil
        terminal.isHidden = r.terminalProcessCount == 0 || token(.terminals) == nil
        prBadge.isHidden = r.pullRequestBadge == nil || token(.pullRequest) == nil
        issueBadge.isHidden = r.issueBadge == nil || token(.issues) == nil
        if let branch = token(.branch), r.hasContent(branch) {
            // As on the card: the worktree icon, or the branch icon when it stands alone.
            let name: IconName? = r.isWorktree ? .folderGit2 : branch.form == .compact ? .gitBranch : nil
            if branchIcon?.name != name {
                branchIcon?.removeFromSuperview()
                branchIcon = name.map { IconView(name: $0, size: $0 == .gitBranch ? 12 : 14) }
                if let branchIcon { addSubview(branchIcon) }
            }
            branchIcon?.strokeColor = SB.c(\.iconMuted)
            branchIcon?.isHidden = false
            let label = branchLabel ?? {
                let l = LabelView()
                l.font = SB.font(12); l.lineHeight = 16; l.truncation = .middle
                addSubview(l)
                branchLabel = l
                return l
            }()
            label.text = r.branch ?? ""
            label.color = SB.c(\.secondaryLabel)
            label.isHidden = branch.form == .compact
        } else {
            branchIcon?.isHidden = true; branchLabel?.isHidden = true
        }
        if token(.subagents) != nil, r.runningSubagents > 0 {
            if subagentIcon == nil {
                let icon = IconView(name: .bot, size: 14), count = LabelView()
                count.font = SB.font(12); count.lineHeight = 16
                addSubview(icon); addSubview(count)
                subagentIcon = icon; subagentCount = count
            }
            subagentIcon?.strokeColor = SB.c(\.iconMuted)
            subagentCount?.text = "\(r.runningSubagents)"
            subagentCount?.color = SB.c(\.secondaryLabel)
            subagentIcon?.isHidden = false; subagentCount?.isHidden = false
        } else {
            subagentIcon?.isHidden = true; subagentCount?.isHidden = true
        }
    }

    /// The layout's rarer items on folder and outline rows, made when a layout first shows them.
    private var branchIcon: IconView?
    private var branchLabel: LabelView?
    private var subagentIcon: IconView?
    private var subagentCount: LabelView?

    /// One item's flex behaviour on a folder or outline row; nil when it draws nothing.
    private func folderItem(_ token: SidebarRowToken, meta: MetaLine) -> SidebarCardLineLayout.Item? {
        func text(_ label: LabelView?, lead: CGFloat = 0) -> CGFloat { lead + ceil(label?.textWidth ?? 0) + 1 }
        switch token.id {
        case .spacer: return .spacer
        case .environment:
            if meta.glyph.isHidden { return nil }
            return token.form == .compact ? .fixed(14) : .text(natural: text(meta.label, lead: 20), min: 0)
        case .branch:
            guard branchIcon?.isHidden == false || branchLabel?.isHidden == false else { return nil }
            let icon: CGFloat = branchIcon.map { $0.isHidden ? 0 : $0.name == .gitBranch ? 12 : 14 } ?? 0
            if token.form == .compact { return icon > 0 ? .fixed(icon) : nil }
            return .text(natural: text(branchLabel, lead: icon > 0 ? icon + 6 : 0), min: 0)
        case .terminals: return terminal.isHidden ? nil : .fixed(14)
        case .subagents: return subagentIcon?.isHidden == false ? .fixed(text(subagentCount, lead: 18)) : nil
        case .pullRequest: return prBadge.isHidden ? nil : .fixed(prBadge.preferredWidth)
        case .issues: return issueBadge.isHidden ? nil : .fixed(issueBadge.preferredWidth)
        case .agents: return meta.provider.isHidden || meta.provider.preferredWidth == 0 ? nil : .fixed(meta.provider.preferredWidth)
        case .projectIcon, .projectName, .title, .time: return nil
        }
    }

    /// Places a line's items between `x0` and `x1`, centred in the `height` tall line at `y`.
    private func placeFolderItems(_ tokens: [SidebarRowToken], meta: MetaLine, from x0: CGFloat, to x1: CGFloat,
                                  y: CGFloat, height: CGFloat) {
        let shown = tokens.compactMap { t in folderItem(t, meta: meta).map { (t, $0) } }
        for ((token, _), f) in zip(shown, SidebarCardLineLayout.place(shown.map(\.1), from: x0, to: x1)) {
            func centred(_ h: CGFloat, dx: CGFloat = 0, w: CGFloat? = nil) -> NSRect {
                NSRect(x: f.x + dx, y: y + (height - h) / 2, width: w ?? max(0, f.width - dx), height: h)
            }
            switch token.id {
            case .environment:
                meta.glyph.frame = centred(14, w: 14)
                meta.label.frame = centred(16, dx: 20)
            case .branch:
                var dx: CGFloat = 0
                if let icon = branchIcon, !icon.isHidden {
                    let s: CGFloat = icon.name == .gitBranch ? 12 : 14
                    icon.frame = centred(s, w: s)
                    dx = s + 6
                }
                branchLabel?.frame = centred(16, dx: dx)
            case .terminals: terminal.frame = centred(14)
            case .subagents:
                subagentIcon?.frame = centred(14, w: 14)
                subagentCount?.frame = centred(16, dx: 18)
            case .pullRequest: prBadge.frame = centred(16)
            case .issues: issueBadge.frame = centred(16)
            case .agents: meta.provider.frame = centred(14)
            default: break
            }
        }
    }

    /// The natural width of a line's items with their gaps, for the title line's right-aligned items.
    private func folderItemsWidth(_ tokens: [SidebarRowToken], meta: MetaLine) -> CGFloat {
        let items = tokens.compactMap { folderItem($0, meta: meta) }.filter { $0 != .spacer }
        return items.reduce(CGFloat(0)) { sum, item in
            switch item {
            case .fixed(let w): sum + w
            case .text(let natural, _): sum + natural
            default: sum
            }
        } + CGFloat(max(0, items.count - 1)) * SidebarCardLineLayout.gap
    }

    override func layout() {
        super.layout()
        defer { typing?.follow() }
        let w = bounds.width
        // Redesign's one line: the 28pt fill at the row's top, as on the card rows.
        let quiet = row?.dither == true && row?.oneLine == true
        let h = quiet ? SidebarItem.rowFill : bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // An outline row sits `ps-5` in, its connector in the column left of the surface (`start-3 w-2`).
        let outline = isOutline, indent: CGFloat = outline ? 20 : 0
        surface.frame = NSRect(x: indent, y: 0, width: w - indent, height: h)
        CATransaction.commit()
        connector?.update(outline ? row?.groupOutline : nil, x: 12, height: h, color: SB.c(\.sidebarForeground), in: self)
        // The outline row always keeps its meta line, so the provider icon stays under the title (SidebarThreadRow.tsx:1789-1791).
        let folderLines = row?.folderLines
        let multiline = row?.folderMultiline == true || outline
        let metaShown = multiline && (folderLines.map { $0.meta != nil } ?? (row?.hasMetaLine == true || outline))
        // The two-line row's title line is `h-6` under `py-1.5`; the one-line row centers in its height.
        let lineHeight: CGFloat = metaShown ? 36 : h
        // Redesign's Snoozed shelf: on the Settled cards' columns (`SidebarCardRowView`), the icon 8pt in and the
        // title 8pt after it. Project folders keep their own.
        let shelf = row?.dither == true && row?.inProjectSection != true
        let inset: CGFloat = shelf ? 8 : 10
        var x: CGFloat = outline ? indent + 12 : inset
        monogram.frame = NSRect(x: x, y: (lineHeight - 16) / 2, width: 16, height: 16)
        x += 16 + (shelf ? 8 : 10)
        let tw = ceil(time.textWidth)
        let pill = wokeIcon.isHidden ? tw : 12 + 4 + tw // `size-3` icon, `gap-1`
        // While hovered, a woke row's action joins the flow (`static`) right of the pill (Sidebar.tsx:1907-1941).
        var timeRight = w - inset
        if let b = actionButton {
            let bw = b.preferredWidth
            // `-mr-1`; Settle's `-mr-2 px-2` puts its check flush with the timestamps (T3 4928 SidebarThreadRow.tsx:1508, #33053).
            let outset: CGFloat = row?.action == .settle ? 8 : 4
            b.frame = NSRect(x: w - inset + outset - bw, y: (lineHeight - 24) / 2, width: bw, height: 24)
            if wokeBeside { timeRight = b.frame.minX }
        }
        var slot = lift == nil ? max(32, w - inset - timeRight + pill) : lift?.verb == nil ? -10 : dropBadge?.preferredWidth ?? 0 // `min-w-8`
        // An outline row has no `min-w-8` slot; its status icon or the hover controls take their own room.
        if outline, lift == nil {
            let hovered = state.hovered || isKeyboardFocused
            slot = hovered ? max(0, w - inset - (actionButton?.frame.minX ?? w - inset)) : outlineStatus?.isHidden == false ? 14 : tw > 0 ? pill : -10
        }
        if let a = archiveButton, let b = actionButton, row?.action == .unsettle {
            let aw = a.preferredWidth
            a.frame = NSRect(x: b.frame.minX - aw, y: b.frame.minY, width: aw, height: 24)
            // While both show, the title stops short of them.
            if (state.hovered || isKeyboardFocused), lift == nil { slot = max(slot, w - inset - a.frame.minX) }
        }
        let slotX = w - inset - slot
        if lift != nil { dropBadge?.frame = NSRect(x: slotX, y: (lineHeight - 20) / 2, width: max(0, slot), height: 20) }
        time.frame = NSRect(x: timeRight - tw, y: (lineHeight - 16) / 2, width: tw + 1, height: 16)
        if !wokeIcon.isHidden {
            wokeIcon.frame = NSRect(x: timeRight - pill, y: (lineHeight - 12) / 2, width: 12, height: 12)
            wokeButton.frame = NSRect(x: timeRight - pill, y: (lineHeight - 20) / 2, width: pill, height: 20)
        }
        var right = slotX - 10
        if let meta, metaShown, folderLines == nil { layoutMeta(meta, width: w, start: outline ? indent + 12 : 36) }
        if let status = outlineStatus, outline {
            status.frame = NSRect(x: w - inset - 14, y: (lineHeight - 14) / 2, width: 14, height: 14)
            if !status.isHidden { right = min(right, status.frame.minX - 10) }
        }
        if let lines = folderLines, let meta {
            // `{title}{titleLineItems}{pin}` in the `gap-2.5` title line, an outline row's items in a `max-w-[40%]`
            // `gap-1.5` span; the other lines' items under it (SidebarThreadRow.tsx:1949-1990, 2041-2070).
            placePressureIcon(&right, lineHeight: lineHeight)
            if !pin.isHidden { pin.frame = NSRect(x: right - 12, y: (lineHeight - 12) / 2, width: 12, height: 12); right -= 12 + 10 }
            let natural = folderItemsWidth(lines.titleLine, meta: meta)
            if natural > 0 {
                let room = outline ? min(natural, (w - indent) * 0.4) : natural
                placeFolderItems(lines.titleLine, meta: meta, from: right - room, to: right, y: 0, height: lineHeight)
                right -= room + 10
            }
            if let line = lines.meta {
                placeFolderItems(line, meta: meta, from: outline ? indent + 12 : 36, to: w - 10, y: 32, height: 16)
            }
            title.frame = NSRect(x: x, y: (lineHeight - 20) / 2, width: max(0, right - x), height: 20)
            placeRenameField(row?.isRenaming == true ? renameField : nil, over: title,
                             frame: NSRect(x: x, y: (lineHeight - 22) / 2, width: max(0, right - x), height: 22))
            return
        }
        // `{title}{pin}{terminal}{issueBadge}{prBadge}` in a `gap-2.5` row.
        if !metaShown, !prBadge.isHidden {
            let pw = prBadge.preferredWidth
            prBadge.frame = NSRect(x: right - pw, y: (lineHeight - 16) / 2, width: pw, height: 16); right -= pw + 10
        }
        if !metaShown, !issueBadge.isHidden {
            let iw = issueBadge.preferredWidth
            issueBadge.frame = NSRect(x: right - iw, y: (lineHeight - 16) / 2, width: iw, height: 16); right -= iw + 10
        }
        if !metaShown, !terminal.isHidden { terminal.frame = NSRect(x: right - 14, y: (lineHeight - 14) / 2, width: 14, height: 14); right -= 14 + 10 }
        placePressureIcon(&right, lineHeight: lineHeight)
        if !pin.isHidden { pin.frame = NSRect(x: right - 12, y: (lineHeight - 12) / 2, width: 12, height: 12); right -= 12 + 10 }
        // An empty meta line is left out and the agents follow the title (`titleLineIcons`).
        if let meta, multiline, !metaShown {
            meta.label.isHidden = true; meta.glyph.isHidden = true
            let stack = meta.provider.preferredWidth
            if stack > 0 { meta.provider.frame = NSRect(x: right - stack, y: (lineHeight - 14) / 2, width: stack, height: 14); right -= stack + 10 }
        }
        title.frame = NSRect(x: x, y: (lineHeight - 20) / 2, width: max(0, right - x), height: 20)
        placeRenameField(row?.isRenaming == true ? renameField : nil, over: title,
                         frame: NSRect(x: x, y: (lineHeight - 22) / 2, width: max(0, right - x), height: 22))
    }

    /// Lays out the meta line at `y = 32`: `py-1.5`, the 24pt title line, then `mt-0.5`.
    private func layoutMeta(_ meta: MetaLine, width w: CGFloat, start: CGFloat = 36) {
        let stack = meta.provider.preferredWidth
        let y: CGFloat = 32, right = w - 10
        // `ml-auto inline-flex gap-1`: the agents at the end.
        var trailing = right - stack
        meta.provider.frame = NSRect(x: trailing, y: y + 1, width: stack, height: 14)
        // `gap-1.5` from the end: issue, pull request, terminal.
        if !issueBadge.isHidden {
            let iw = issueBadge.preferredWidth
            issueBadge.frame = NSRect(x: trailing - 6 - iw, y: y, width: iw, height: 16); trailing = issueBadge.frame.minX
        }
        if !prBadge.isHidden {
            let pw = prBadge.preferredWidth
            prBadge.frame = NSRect(x: trailing - 6 - pw, y: y, width: pw, height: 16); trailing = prBadge.frame.minX
        }
        if !terminal.isHidden { terminal.frame = NSRect(x: trailing - 6 - 14, y: y + 1, width: 14, height: 14); trailing = terminal.frame.minX }
        var x: CGFloat = start // `ps-9`, under the title; an outline row's `ps-3`
        if !meta.glyph.isHidden { meta.glyph.frame = NSRect(x: x, y: y + 1, width: 14, height: 14); x += 14 + 6 }
        meta.label.frame = NSRect(x: x, y: y, width: max(0, trailing - 6 - x), height: 16)
    }
}
final class SidebarShelfRowView: SidebarRowBase {
    let header = CollapsibleSectionHeaderView("")
    var onToggle: (@MainActor (SidebarShelf) -> Void)?
    /// Redesign's open Settled: the "when" button beside the chevron, which opens the range picker.
    var onRange: (@MainActor (NSView) -> Void)?
    var range = SettledRange.any { didSet { if range != oldValue { refresh() } } }
    private(set) lazy var rangeButton: SettledRangeButton = {
        let b = SettledRangeButton()
        b.action = { [weak self, weak b] in if let b { self?.onRange?(b) } }
        return b
    }()
    /// While a row is dragged the settled header reads at full strength, and takes the accent while
    /// the lifted row is over it (Sidebar.tsx:800-818).
    var dragTone: CollapsibleSectionHeaderView.Tone? { didSet { if dragTone != oldValue { refresh() } } }

    override func prepareForReuse() {
        super.prepareForReuse()
        dragTone = nil
        shownCount = nil
    }
    private var shownCount: (shelf: SidebarShelf, count: Int)?

    private let countLabel = LabelView("", font: SB.tabular(12), color: SB.c(\.sidebarMutedForeground))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(header)
        header.dithersRule = true
        header.onToggle = { [weak self] _ in
            if case .shelfHeader(let shelf, _, _, _)? = self?.item { self?.onToggle?(shelf) }
        }
    }

    override func refresh() {
        guard case .shelfHeader(let shelf, let label, let expanded, let count)? = item else { return }
        let classic = DesignGeometry.usesClassic(self)
        header.title = classic ? label : shelf.rawValue.capitalized
        countLabel.text = String(count)
        countLabel.lineHeight = 16
        let ranged = shelf == .settled && expanded && ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        if ranged { rangeButton.range = range }
        header.accessory = ranged ? rangeButton : classic ? nil : countLabel
        // Redesign: Snoozed takes the accent where T3 has its info blue (the user, 2026-11-21: "this is good we def want these").
        let snoozedTone: CollapsibleSectionHeaderView.Tone = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? .accent : .info
        header.tone = dragTone ?? (shelf == .snoozed ? snoozedTone : .muted)
        if header.isExpanded != expanded { header.isExpanded = expanded }
        // A thread snoozed, woken or settled: one wave along the line.
        if let shown = shownCount, shown.shelf == shelf, shown.count != count { header.playStripWave() }
        shownCount = (shelf, count)
        var st = header.state; st.focusVisible = isKeyboardFocused; header.previewState(st)
        header.dropStaleHover()
    }

    private var resignObserver: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
        guard let window else { header.dropStaleHover(); return }
        #if DEBUG
        // `CANDY_DEBUG_STRIP_WAVE=1` plays the hover wave twice after the row appears, to record it without a pointer.
        if ProcessInfo.processInfo.environment["CANDY_DEBUG_STRIP_WAVE"] != nil {
            for delay in [4.0, 7.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in MainActor.assumeIsolated { self?.header.playStripWave() } }
            }
        }
        #endif
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.header.dropStaleHover() }
        }
    }

    override func performAction() { header.performAction() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil else { return nil }
        if header.accessory === rangeButton, rangeButton.superview != nil,
           rangeButton.frame.contains(header.convert(point, from: superview)) { return rangeButton }
        return header
    }

    override func layout() {
        super.layout()
        header.frame = bounds.insetBy(dx: 2, dy: 0)
        // A row that moved under a still pointer, or out from under it, keeps no hover it no longer has.
        header.dropStaleHover()
    }
}

/// "Show N more" (Sidebar.tsx:5531-5542): `h-9 px-2.5 gap-2.5 text-sm text-sidebar-muted-foreground/55`, plus icon.
final class SidebarShowMoreRowView: SidebarRowBase {
    private let surface = CALayer()
    private var icon = IconView(name: .plus, size: 16)
    private let label = LabelView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        surface.cornerRadius = 8
        surface.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(surface)
        addSubview(icon)
        addSubview(label)
        label.font = SB.font(14); label.lineHeight = 20
    }

    override func refresh() {
        surface.cornerRadius = rowRadius
        guard case .showMore(let count)? = item else { return }
        label.text = count == 0 ? "Load older" : "Show \(count) more"
        let hovered = state.hovered || isKeyboardFocused
        let color = hovered ? SB.c(\.sidebarForeground) : SB.c(\.sidebarMutedForeground, DesignGeometry.usesClassic(self) ? 0.55 : 1)
        let glyph: IconName = DesignGeometry.usesClassic(self) ? .plus : .chevronDown
        if icon.name != glyph {
            let next = IconView(name: glyph, size: 16)
            next.frame = icon.frame
            icon.removeFromSuperview()
            icon = next
            addSubview(next)
        }
        label.color = color
        icon.strokeColor = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.backgroundColor = state.hovered ? SB.c(\.sidebarRowHover).cgColor(in: self) : nil
        surface.borderWidth = isKeyboardFocused ? 2 : 0
        surface.borderColor = SB.c(\.ring).cgColor(in: self)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        icon.frame = NSRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        label.frame = NSRect(x: 36, y: (bounds.height - 20) / 2, width: bounds.width - 46, height: 20)
    }
}

/// The thread's terminal indicator (Sidebar.tsx:1722-1734, `terminalStatusFromRunningIds`): a 14pt
/// terminal glyph, `text-teal-600 dark:text-teal-300/90`, pulsing with `status-pulse` (2s: full for
/// 40%, six steps down to half, half until 90%, six steps back). The pulse is a Core Animation
/// keyframe animation, so it runs in the render server without waking the app. It stops while the
/// glyph can't be seen (hidden, occluded window) or Reduce Motion is on, since a terminal process
/// may run for hours.
final class TerminalStatusGlyph: DSView {
    private let icon = IconView(name: .terminal, size: 14)
    private lazy var loop = LoopingAnimation(view: self, key: "pulse", layer: { [weak self] in self?.icon.layer }) { Self.pulse() }

    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            isHidden = count == 0
            setAccessibilityLabel("\(count) terminal \(count == 1 ? "process" : "processes") running")
            loop.update()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        setAccessibilityRole(.image)
        addSubview(icon)
    }

    override func layout() {
        super.layout()
        icon.frame = bounds
    }

    override func updateLayer() {
        icon.strokeColor = Themed.base("teal-600", dark: "teal-300", 0.9)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        loop.windowChanged()
    }
    override func viewDidHide() { super.viewDidHide(); loop.update() }
    override func viewDidUnhide() { super.viewDidUnhide(); loop.update() }

    static func pulse() -> CAKeyframeAnimation {
        var times: [NSNumber] = [0], values: [Double] = [1]
        // `steps(6)` from 40% to 50% and from 90% to 100%.
        for (start, from, to) in [(0.4, 1.0, 0.5), (0.9, 0.5, 1.0)] {
            for step in 0..<6 {
                times.append(NSNumber(value: start + 0.1 * Double(step) / 6))
                values.append(from + (to - from) * Double(step) / 6)
            }
            times.append(NSNumber(value: start + 0.1))
            values.append(to)
        }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.keyTimes = times
        animation.values = values
        animation.calculationMode = .discrete
        animation.duration = 2
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }
}

/// Dither (after Capy): a section's header, quiet so the threads lead. A 16pt project icon (a pin for Pinned), the name
/// in the muted 12pt of the "Threads" label, the count a step lighter, and a chevron after the count that shows on
/// hover or while the section is folded. It sits on the lower part of its height, so sections breathe above: a row
/// pitch plus `Space.s` from the row above, one row pitch to its first row (`SidebarItem.sectionHeaderHeight`).
final class SidebarProjectHeaderRowView: SidebarRowBase {
    /// The name's centre line, from the header's top.
    static var nameCentre: CGFloat { SidebarItem.sectionLabelCentre }
    private let icon = ProjectMonogramView()
    private let pinIcon = IconView(name: .pin, size: 16)
    private let label = LabelView("", font: SB.font(12, .medium), color: SB.c(\.sidebarMutedForeground))
    private let count = LabelView("", font: SB.tabular(12), color: SB.c(\.sidebarMutedForeground, 0.6))
    private let chevron = IconView(name: .chevronRight, size: 12)
    /// `size-3 text-sidebar-muted-foreground`, labelled "Pinned".
    private let folderPin = IconView(name: .pin, size: 12)
    private let dot = CALayer()
    /// A plus since 6316 (#44842, SidebarProjectFolderHeader.tsx:220).
    private let newThread = RowActionButton(icon: .plus, size: 14, accessibility: "New thread in project")
    var onNewThread: ((String) -> Void)?
    var onProjectMenu: ((String, NSEvent, NSView) -> Void)?
    private var expanded = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 16
        count.lineHeight = 16
        [icon, pinIcon, label, folderPin, count, chevron, newThread].forEach(addSubview)
        folderPin.setAccessibilityElement(true)
        folderPin.setAccessibilityRole(.image)
        folderPin.setAccessibilityLabel("Pinned")
        dot.cornerRadius = 3
        dot.actions = ["backgroundColor": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(dot)
        newThread.action = { [weak self] in
            guard let self, case .projectHeader(let h)? = self.item else { return }
            self.onNewThread?(h.key)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        refresh()
    }

    override func refresh() {
        guard case .projectHeader(let h)? = item else { return }
        expanded = h.expanded
        icon.isHidden = h.isPinned
        pinIcon.isHidden = !h.isPinned
        if !h.isPinned { icon.projectTitle = h.projectTitle; icon.source = h.projectIcon }
        let hovered = state.hovered || isKeyboardFocused
        label.text = h.label
        // T3 4928 SidebarProjectFolderHeader.tsx (#26477): the button names its folder, in its tooltip too.
        let newThreadLabel = "New thread in \(h.label)"
        if newThread.currentTooltip != newThreadLabel { newThread.setTooltip(newThreadLabel); newThread.setAccessibilityLabel(newThreadLabel) }
        let folderStyle = h.folder && !DesignGeometry.usesClassic(self)
        // Redesign's section names are 400, as Capy's "Threads" is; T3's folder header keeps 500.
        label.font = SB.font(folderStyle ? 14 : 12, h.folder ? .medium : .regular)
        label.lineHeight = folderStyle ? 20 : 16
        label.color = folderStyle ? SB.c(\.sidebarForeground, 0.9) : SB.c(hovered ? \.sidebarForeground : \.sidebarMutedForeground)
        count.color = SB.c(\.sidebarMutedForeground, folderStyle ? 1 : 0.6)
        // A thread dragged over another project's folder (6316 Sidebar.tsx:2037-2135, #53170): the row hover fill and a
        // 1pt inset ring in the primary at 70%.
        let dropTarget = h.folder && isFileDragOver
        layer?.cornerRadius = folderStyle || dropTarget ? 8 : 0
        layer?.backgroundColor = folderStyle && hovered || dropTarget ? SB.c(\.sidebarRowHover).cgColor(in: self) : nil
        layer?.borderWidth = folderStyle && isKeyboardFocused ? 2 : dropTarget ? 1 : 0
        layer?.borderColor = (dropTarget && !isKeyboardFocused ? SB.c(\.primary, 0.7) : SB.c(\.ring)).cgColor(in: self)
        count.text = "\(h.count)"
        count.isHidden = h.folder && (h.expanded || hovered || h.count == 0)
        newThread.isHidden = !h.folder || !hovered
        dot.isHidden = !h.folder || h.dot == nil
        switch h.dot {
        case .attention: dot.backgroundColor = SB.c(folderStyle ? \.warning : \.warningForeground).cgColor(in: self)
        case .failed: dot.backgroundColor = SB.c(folderStyle ? \.error : \.errorForeground).cgColor(in: self)
        case .unread: dot.backgroundColor = SB.c(folderStyle ? \.success : \.successForeground).cgColor(in: self)
        case .working: dot.backgroundColor = SB.c(folderStyle ? \.info : \.infoForeground).cgColor(in: self)
        case nil: break
        }
        pinIcon.strokeColor = SB.c(\.sidebarMutedForeground)
        folderPin.isHidden = !(h.folder && h.folderPinned)
        folderPin.strokeColor = SB.c(\.sidebarMutedForeground)
        chevron.strokeColor = SB.c(\.sidebarMutedForeground)
        chevron.setRotation(h.expanded ? 90 : 0, motion: window == nil ? .none : .ease(0.15))
        chevron.alphaValue = h.folder || hovered || !h.expanded ? 1 : 0
        setAccessibilityLabel("\(h.label), \(h.count) \(h.folder ? "hidden threads" : "threads")" + (h.dot.map { ", \($0.rawValue)" } ?? ""))
        setAccessibilityExpanded(h.expanded)
        needsLayout = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard case .projectHeader(let h)? = item, h.folder else { return super.rightMouseDown(with: event) }
        onProjectMenu?(h.key, event, self)
    }

    override func layout() {
        super.layout()
        if case .projectHeader(let h)? = item, h.folder, !DesignGeometry.usesClassic(self) {
            let mid = bounds.midY
            icon.frame = NSRect(x: 10, y: mid - 8, width: 16, height: 16)
            let cw = ceil(count.textWidth)
            chevron.frame = NSRect(x: bounds.width - 22, y: mid - 6, width: 12, height: 12)
            count.frame = NSRect(x: bounds.width - 32 - cw, y: mid - 8, width: cw, height: 16)
            let dotRight = count.isHidden ? chevron.frame.minX - 10 : count.frame.minX - 10
            dot.frame = CGRect(x: dotRight - 6, y: mid - 3, width: 6, height: 6)
            newThread.frame = NSRect(x: bounds.width - 48, y: mid - 12, width: 24, height: 24)
            var right = !dot.isHidden ? dot.frame.minX - 10 : !count.isHidden ? count.frame.minX - 10 : chevron.frame.minX - 10
            if !folderPin.isHidden {
                folderPin.frame = NSRect(x: right - 12, y: mid - 6, width: 12, height: 12)
                right = folderPin.frame.minX - 10
            }
            label.frame = NSRect(x: 36, y: mid - 10, width: max(0, right - 36), height: 20)
            return
        }
        let mid = Self.nameCentre
        // 16pt, flush with the rows' left edge (8) and centered on the name's line.
        icon.frame = NSRect(x: 8, y: (mid - 8).rounded(), width: 16, height: 16)
        pinIcon.frame = icon.frame
        // Redesign: the label on the nav rows' label edge, the icon's 16pt then `Space.s` (the user, 2026-11-21: "is
        // it just me or is the spacing here a bit strange"); T3's folder header keeps its 30.
        let labelX: CGFloat = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 8 + 16 + RedesignTokens.Space.s : 30
        let lw = min(ceil(label.textWidth) + 1, max(0, bounds.width - labelX - 60))
        label.frame = NSRect(x: labelX, y: (mid - 8).rounded(), width: lw, height: 16)
        let cw = ceil(count.textWidth) + 1
        count.frame = NSRect(x: label.frame.maxX + 5, y: label.frame.minY, width: cw, height: 16)
        chevron.frame = NSRect(x: count.frame.maxX + 4, y: (mid - 6).rounded(), width: 12, height: 12)
        if case .projectHeader(let h)? = item, h.folder {
            chevron.frame.origin.x = bounds.width - 22
            count.frame.origin.x = bounds.width - 30 - cw
            dot.frame = CGRect(x: bounds.width - 42 - cw, y: mid - 3, width: 6, height: 6)
            newThread.frame = NSRect(x: bounds.width - 48, y: mid - 12, width: 24, height: 24)
            label.frame.size.width = max(0, bounds.width - 92 - (folderPin.isHidden ? 0 : 22))
            folderPin.frame = NSRect(x: label.frame.maxX + 10, y: (mid - 6).rounded(), width: 12, height: 12)
        }
    }
}
