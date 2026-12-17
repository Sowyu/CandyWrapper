import AppKit
import DesignSystem

/// `PageEmptyState` and `PageEmptyTiles` (6316 apps/web/src/components/PageEmptyState.tsx): a page's empty state.
/// A centred column at most 600pt wide, `gap-7`: the icon media, the 14pt semibold title and a balanced 14pt muted
/// line (at most 480pt, 6pt apart), then hint tiles in a row (at most 420pt wide, 12pt apart, stacked below `sm`).
/// Each tile is `rounded-xl border border-border/60 bg-card/40 p-3 shadow-xs/5`: a 14pt icon and title, then a 12pt
/// muted line. Redesign draws the tiles as its settings cards.
final class PageEmptyStateView: DSView, SettingsGroupRow {
    struct Tile {
        var icon: IconName; var title: String; var detail: String
        /// `aside`: a secondary badge at the top right, the icon moving up beside it.
        var badge: String? = nil
        /// A ghost `xs` button pinned to the tile's foot, its label then an arrow (`Use template`).
        var action: (title: String, run: @MainActor () -> Void)? = nil
    }

    private let media: EmptyView.MediaView
    private let title: LabelView
    private let detail = TextBlockView()
    private let tiles: [PageEmptyTileView]
    /// Children that are a single control, such as Projects' Add project button, centred `gap-7` under the text.
    var accessory: NSView? {
        didSet { oldValue?.removeFromSuperview(); accessory.map(addSubview); needsLayout = true }
    }
    /// Space above the column (`pt-20` on the archive's empty section, `py-12` on a no-match state).
    var topPadding: CGFloat = 0
    var bottomPadding: CGFloat = 0
    /// The window width the `sm` breakpoint reads.
    var viewportWidth: CGFloat = 1024

    init(icon: IconName, title: String, detail: String, tiles: [Tile] = []) {
        media = EmptyView.MediaView(icon: icon)
        self.title = LabelView(title, font: DSFont.ui(14, weight: .semibold), color: Themed.color(\.foreground))
        self.title.alignment = .center
        self.tiles = tiles.map(PageEmptyTileView.init)
        super.init(frame: .zero)
        self.title.lineHeight = 20
        self.detail.text = detail
        self.detail.font = DSFont.ui(14)
        self.detail.lineHeight = 20
        self.detail.color = Themed.color(\.mutedForeground)
        self.detail.alignment = .center
        ([media, self.title, self.detail] + self.tiles).forEach(addSubview)
    }

    private var stacked: Bool { viewportWidth < 640 }

    private func tilesFrame(_ width: CGFloat) -> (width: CGFloat, tile: CGFloat, height: CGFloat) {
        let w = min(width, 420)
        guard !tiles.isEmpty else { return (w, 0, 0) }
        if stacked {
            let h = tiles.reduce(CGFloat(0)) { $0 + $1.height(forWidth: w) } + 12 * CGFloat(tiles.count - 1)
            return (w, w, h)
        }
        let tile = (w - 12 * CGFloat(tiles.count - 1)) / CGFloat(tiles.count)
        return (w, tile, tiles.map { $0.height(forWidth: tile) }.max() ?? 0)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let w = min(width, 600)
        let text = 20 + 6 + detail.height(forWidth: min(w, 480))
        let t = tilesFrame(w).height
        let a = accessory.map { 28 + $0.intrinsicContentSize.height } ?? 0
        return topPadding + 36 + 28 + text + (tiles.isEmpty ? 0 : 28 + t) + a + bottomPadding
    }

    override func layout() {
        super.layout()
        let w = min(bounds.width, 600)
        let x0 = (bounds.width - w) / 2
        var y = topPadding
        media.frame = NSRect(x: (bounds.width - 36) / 2, y: y, width: 36, height: 36)
        y += 36 + 28
        let tw = min(w, 480)
        title.frame = NSRect(x: (bounds.width - tw) / 2, y: y, width: tw, height: 20)
        y += 26
        let dh = detail.height(forWidth: tw)
        detail.frame = NSRect(x: (bounds.width - tw) / 2, y: y, width: tw, height: dh)
        y += dh + 28
        if let accessory {
            let s = accessory.intrinsicContentSize
            accessory.frame = NSRect(x: ((bounds.width - s.width) / 2).rounded(), y: y, width: s.width, height: s.height)
            y += s.height + 28
        }
        guard !tiles.isEmpty else { return }
        let f = tilesFrame(w)
        var x = x0 + (w - f.width) / 2
        for tile in tiles {
            let h = stacked ? tile.height(forWidth: f.tile) : f.height
            tile.frame = NSRect(x: x, y: y, width: f.tile, height: h)
            if stacked { y += h + 12 } else { x += f.tile + 12 }
        }
    }
}

/// `PageEmptyTile`.
final class PageEmptyTileView: BoxView {
    private let icon: IconView
    private let title: LabelView
    private let detail = TextBlockView()
    private let badge: BadgeView?
    let button: ButtonView?

    init(_ tile: PageEmptyStateView.Tile) {
        icon = IconView(name: tile.icon, size: 14, strokeColor: Themed.color(\.mutedForeground))
        title = LabelView(tile.title, font: DSFont.ui(14), color: Themed.color(\.foreground))
        badge = tile.badge.map { BadgeView($0, variant: .secondary) }
        button = tile.action.map { a in
            let b = ButtonView(a.title, variant: .ghost, size: .xs)
            b.trailingIcon = .arrowRight
            b.action = a.run
            return b
        }
        super.init(frame: .zero)
        title.lineHeight = 20
        detail.text = tile.detail
        detail.font = DSFont.ui(12)
        detail.lineHeight = 16
        detail.color = Themed.color(\.mutedForeground)
        [icon, title, detail].forEach(addSubview)
        badge.map(addSubview)
        button.map(addSubview)
        restyle()
    }

    /// The badge row (`mb-1` under it) and the foot button (`mt-auto pt-2`).
    private var badgeHeight: CGFloat { badge == nil ? 0 : 18 + 4 + 4 }
    private var buttonHeight: CGFloat { button == nil ? 0 : 4 + 8 + 24 }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    private func restyle() {
        var box = BoxStyle()
        if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) {
            box.radius = DitherChrome.cardRadius
            box.border = NSColor(name: nil) { RedesignTokens.Surface.rim(dark: $0.isDark) }
            box.fill = Themed.pick(light: Themed.color(\.card), dark: RedesignTokens.Card.fill)
        } else {
            box.radius = DesignGeometry.radius(12, in: self)
            box.border = Themed.color(\.border, 0.6)
            box.fill = Themed.color(\.card, 0.4)
            box.shadows = [BoxShadow(y: 1, blur: 2, color: Themed.black(0.05))]
        }
        boxStyle = box
    }

    /// `border p-3` in a border box: the content starts 13pt inside the tile's edge. Redesign keeps its 12.
    private var inset: CGFloat { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 12 : 13 }

    func height(forWidth width: CGFloat) -> CGFloat {
        inset + badgeHeight + 20 + 4 + detail.height(forWidth: width - 2 * inset) + buttonHeight + inset
    }

    override func layout() {
        super.layout()
        let inner = bounds.width - 2 * inset
        if let badge {
            // `flex items-center justify-between`: the icon left, the badge right, on one 18pt line.
            icon.frame = NSRect(x: inset, y: inset + 2, width: 14, height: 14)
            let bw = badge.intrinsicContentSize.width
            badge.frame = NSRect(x: bounds.width - inset - bw, y: inset, width: bw, height: 18)
            title.frame = NSRect(x: inset, y: inset + badgeHeight, width: inner, height: 20)
        } else {
            icon.frame = NSRect(x: inset, y: inset + 3, width: 14, height: 14)
            title.frame = NSRect(x: inset + 14 + 8, y: inset, width: inner - 22, height: 20)
        }
        let dy = inset + badgeHeight + 24
        detail.frame = NSRect(x: inset, y: dy, width: inner, height: detail.height(forWidth: inner))
        if let button {
            // `mt-auto -ml-2`: pinned to the foot, starting on the text edge less the button's own padding.
            let w = button.intrinsicContentSize.width
            button.frame = NSRect(x: inset - 8, y: bounds.height - inset - 24, width: w, height: 24)
        }
    }
}

/// `PageEmptyTiles` with a title (`flex-col gap-2`: a 14pt muted heading at least 28pt tall over the tiles) and
/// `wide`, so it spans the page instead of 420pt. Tiles share a row from `sm` and stack below it.
final class PageEmptyTilesView: DSView, SettingsGroupRow {
    private let heading: LabelView
    let tiles: [PageEmptyTileView]
    /// The window width the `sm` breakpoint reads.
    var viewportWidth: CGFloat = 1024

    init(title: String, tiles: [PageEmptyStateView.Tile]) {
        heading = LabelView(title, font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
        self.tiles = tiles.map(PageEmptyTileView.init)
        super.init(frame: .zero)
        heading.lineHeight = 20
        ([heading] + self.tiles).forEach(addSubview)
    }

    private var stacked: Bool { viewportWidth < 640 }
    private func tileWidth(_ width: CGFloat) -> CGFloat {
        stacked ? width : (width - 12 * CGFloat(tiles.count - 1)) / CGFloat(max(1, tiles.count))
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let w = tileWidth(width)
        let hs = tiles.map { $0.height(forWidth: w) }
        let body = stacked ? hs.reduce(0, +) + 12 * CGFloat(max(0, hs.count - 1)) : hs.max() ?? 0
        return 28 + 8 + body
    }

    override func layout() {
        super.layout()
        heading.frame = NSRect(x: 0, y: 4, width: bounds.width, height: 20)
        let w = tileWidth(bounds.width)
        let rowHeight = tiles.map { $0.height(forWidth: w) }.max() ?? 0
        var x: CGFloat = 0, y: CGFloat = 36
        for tile in tiles {
            let h = stacked ? tile.height(forWidth: w) : rowHeight
            tile.frame = NSRect(x: x, y: y, width: w, height: h)
            if stacked { y += h + 12 } else { x += w + 12 }
        }
    }
}
