import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `ProviderInstanceIcon`'s account tab (chat/ProviderInstanceIcon.tsx:135-178 at 6360, #35777, #57299): a rounded
/// tab with the instance's initials in bold, filled with its accent color or a 10% (24% dark) foreground mix, and a
/// 1.5pt ring in the surface color. A compact logo sets the tab beside it; a regular one sets it on its corner.
public struct ProviderBadge: Equatable {
    enum Size: Equatable {
        /// `size="compact"`: a 14-16pt logo.
        case small
        /// The default size, a 20pt logo or larger.
        case regular
        /// `h-2 min-w-2 px-0` with `badgeContent="none"`: the accent dot.
        case dot
        /// `providerInstanceTabMetrics` (providerInstanceDisplay.ts:144-160 at 6360).
        var height: CGFloat { switch self { case .small: 12; case .regular: 13; case .dot: 8 } }
        var fontSize: CGFloat { self == .regular ? 10 : 9 }
        var padding: CGFloat { self == .small ? 2.5 : 3 }
    }

    /// `badgePlacement`.
    enum Placement: Equatable {
        /// On the logo's corner, inside its slot: `right: -2, bottom: -4`.
        case overlap
        /// Beside the logo, taking its own room: `margin-left: -4, margin-bottom: -3`, so `trailingRoom` after it.
        case inline
        /// Hung outside a round avatar slot at a fixed 22pt width.
        case corner
    }

    static let tabOverlap: CGFloat = 4, tabDrop: CGFloat = 3, tabRing: CGFloat = 1.5, cornerWidth: CGFloat = 22, radius: CGFloat = 4

    var initials: String
    /// `#rrggbb` (`normalizeProviderAccentColor`), else nil.
    var accent: String?
    var size: Size
    /// How far the accent dot's right and bottom edges sit outside the glyph's box.
    var overhang: CGFloat
    /// `indicatorBackground`, the ring's color.
    var ring: NSColor
    /// Compact logos default to `inline` (ProviderInstanceIcon.tsx:138).
    var placement: Placement

    init(initials: String, accent: String?, size: Size, overhang: CGFloat, ring: NSColor, placement: Placement? = nil) {
        self.initials = initials; self.accent = accent; self.size = size; self.overhang = overhang; self.ring = ring
        self.placement = placement ?? (size == .regular ? .overlap : .inline)
    }

    /// `providerAccentForegroundColor` (providerInstanceDisplay.ts:128-138): black or white, whichever contrasts more.
    static func accentForeground(_ hex: String) -> NSColor {
        let bytes = Array(hex.utf8.dropFirst())
        guard bytes.count == 6 else { return .white }
        func channel(_ i: Int) -> Double {
            let v = Double(Int(String(decoding: bytes[i..<i + 2], as: UTF8.self), radix: 16) ?? 0) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(0) + 0.7152 * channel(2) + 0.0722 * channel(4)
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .black : .white
    }

    /// `shouldShowInstanceBadge` (client-runtime providerInstanceDisplay.ts:79-104): an accent color, or
    /// another instance of the same driver in the catalog.
    // ponytail: ACP registry instances count as one driver here; T3 tells them apart by agent id, add it with ACP glyphs
    public static func shows(_ entry: ProviderInstanceEntry, in catalog: ProviderCatalog) -> Bool {
        accent(entry) != nil || catalog.entries.filter { isSibling(entry, $0) }.count > 1
    }

    /// `isBadgeSibling` (providerInstanceDisplay.ts at 6347): instances whose logos look alike. An enabled one doesn't
    /// count a disabled one; all disabled still tell each other apart for old threads.
    static func isSibling(_ entry: ProviderInstanceEntry, _ candidate: ProviderInstanceEntry) -> Bool {
        candidate.driver == entry.driver && !(entry.provider.enabled && !candidate.provider.enabled)
    }

    /// `resolveProviderInstanceInitials` (providerInstanceDisplay.ts at 6347, #57154): siblings with the same initials
    /// drop the words they all start with ("Job Harness · Owen" and "Job Harness · Angel" read OW and AN). Siblings
    /// are assigned in order, each reserving its pick, so no two share a pair.
    public static func initials(_ entry: ProviderInstanceEntry, in entries: [ProviderInstanceEntry]) -> String {
        let siblings = entries.filter { isSibling(entry, $0) }
        let own = siblings.map { ProviderIcon.initials($0.displayName) }
        var taken = Set(own)
        for (index, sibling) in siblings.enumerated() {
            let group = siblings.indices.filter { own[$0] == own[index] }.map { siblings[$0].displayName }
            let resolved = group.count > 1
                ? distinguishingInitials(sibling.displayName, group: group).first { !$0.isEmpty && !taken.contains($0) } ?? own[index]
                : own[index]
            taken.insert(resolved)
            if sibling.id == entry.id { return resolved }
        }
        return ProviderIcon.initials(entry.displayName)
    }

    /// `distinguishingInitials`: pairs that tell one of several same-initials siblings apart, best first.
    static func distinguishingInitials(_ name: String, group: [String]) -> [String] {
        let lowered = group.map { ProviderIcon.initialsWords($0).map { $0.lowercased() } }
        let first = lowered.first ?? []
        var shared = 0
        while shared < first.count, lowered.dropFirst().allSatisfy({ shared < $0.count && $0[shared] == first[shared] }) { shared += 1 }
        let words = ProviderIcon.initialsWords(name)
        let ownWords = Array(words.dropFirst(shared))
        guard shared > 0, let firstOwn = ownWords.first else { return [] }
        func glyph(_ word: String) -> String { ProviderIcon.glyphs(word).first?.uppercased() ?? "" }
        return [ProviderIcon.initials(ownWords.joined(separator: " ")), glyph(words[0]) + glyph(firstOwn),
                glyph(words[shared - 1]) + glyph(firstOwn)]
    }

    public static func accent(_ entry: ProviderInstanceEntry) -> String? {
        guard let t = entry.provider.accentColor?.trimmingCharacters(in: .whitespacesAndNewlines), t.count == 7, t.first == "#",
              t.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return t
    }

    /// The badge for `entry` when it shows one. `small` follows the call site's `h-3` class; some
    /// sites apply it only with an accent (ModelPickerSidebar.tsx:215).
    static func make(_ entry: ProviderInstanceEntry, in catalog: ProviderCatalog, size: Size, overhang: CGFloat, ring: NSColor,
                     placement: Placement? = nil) -> ProviderBadge? {
        guard shows(entry, in: catalog) else { return nil }
        return ProviderBadge(initials: initials(entry, in: catalog.entries), accent: accent(entry), size: size, overhang: overhang, ring: ring,
                             placement: placement)
    }
}

extension ProviderIcon {
    /// `providerInstanceInitials`: the first two characters of one word, or the first character of
    /// each of the first two words, upper-cased (providerInstanceDisplay.ts at 6347).
    nonisolated static func initials(_ label: String) -> String {
        let words = initialsWords(label)
        guard let first = words.first else { return "" }
        if words.count == 1 { return glyphs(first).prefix(2).joined().uppercased() }
        return words.prefix(2).map { glyphs($0).first?.uppercased() ?? "" }.joined()
    }

    /// `providerInstanceWords`: punctuation separates words, so "Codex (hub)" reads CH; an apostrophe inside a word
    /// stays ("Theo's Codex" is TC), a quoting one doesn't. A single camel-case word splits at its humps, so
    /// "ClaudeProx" is CP, but "ClaudeProx Work" keeps its own words and is CW.
    nonisolated static func initialsWords(_ label: String) -> [String] {
        let apostrophes: Set<Character> = ["'", "\u{2019}"]
        func words(_ text: String) -> [String] {
            // Per scalar like JS `split(/\s+/u)`: a space and the marks after it are two pieces, not one Character.
            text.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map { word -> String in
                var w = Substring(String(String.UnicodeScalarView(word)))
                while let c = w.first, apostrophes.contains(c) { w.removeFirst() }
                while let c = w.last, apostrophes.contains(c) { w.removeLast() }
                return String(w)
            }.filter { !$0.isEmpty }
        }
        // Per scalar, as `[^\P{P}'’]+` is, so a keycap's `#` goes and leaves its marks.
        var spaced = String.UnicodeScalarView()
        for s in label.precomposedStringWithCanonicalMapping.unicodeScalars {
            let punctuation = s != "'" && s != "\u{2019}" && [.connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                .initialPunctuation, .finalPunctuation, .otherPunctuation].contains(s.properties.generalCategory)
            spaced.append(punctuation ? " " : s)
        }
        var out = words(String(spaced))
        if out.count == 1 {
            var split = "", previousLower = false
            for c in out[0] {
                if previousLower, c.isUppercase { split.append(" ") }
                split.append(c)
                previousLower = c.isLowercase
            }
            out = words(split)
        }
        return out
    }

    /// `providerInstanceGlyphs`: whole user-perceived characters, without marks left behind by stripped punctuation
    /// (the keycap of "#️⃣ Work").
    nonisolated static func glyphs(_ word: String) -> [String] {
        word.map(String.init).filter { glyph in
            !glyph.unicodeScalars.allSatisfy { s in
                s.value == 0x200D || [.nonspacingMark, .spacingMark, .enclosingMark].contains(s.properties.generalCategory)
            }
        }
    }

    /// The glyph with its badge on top; nil `badge` returns the glyph alone.
    static func make(driver: String, displayName: String, size: CGFloat, color: NSColor = Themed.color(\.contrastForeground),
                     model: Bool = false, badge: ProviderBadge?) -> NSView {
        let glyph = make(driver: driver, displayName: displayName, size: size, color: color, model: model)
        guard let badge else { return glyph }
        return ProviderBadgedIconView(glyph: glyph, badge: badge)
    }
}

/// The glyph's box with the badge hanging off its bottom right corner.
final class ProviderBadgedIconView: NSView {
    let glyph: NSView
    let badgeView: ProviderBadgeView

    init(glyph: NSView, badge: ProviderBadge) {
        self.glyph = glyph
        badgeView = ProviderBadgeView(badge)
        super.init(frame: .zero)
        wantsLayer = true
        glyph.autoresizingMask = [.width, .height]
        addSubview(glyph)
        addSubview(badgeView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The ring follows the surface under the icon (the rail's hover and selected fills).
    var ring: NSColor {
        get { badgeView.badge.ring }
        set { badgeView.badge.ring = newValue }
    }

    /// The width an inline tab adds after the glyph's box; the row moves what follows by this much.
    var trailingRoom: CGFloat {
        guard badgeView.badge.size != .dot, badgeView.badge.placement == .inline else { return 0 }
        return max(0, badgeView.tabWidth - ProviderBadge.tabOverlap)
    }

    override func layout() {
        super.layout()
        glyph.frame = bounds
        let s = badgeView.intrinsicContentSize
        let badge = badgeView.badge
        guard badge.size != .dot else {
            let o = badge.overhang
            badgeView.frame = NSRect(x: bounds.maxX + o - s.width, y: bounds.maxY + o - s.height, width: s.width, height: s.height)
            return
        }
        // The view's frame includes the ring on every side.
        let r = ProviderBadge.tabRing, w = badgeView.tabWidth, h = badge.size.height
        let tab: NSRect = switch badge.placement {
        case .overlap: NSRect(x: bounds.maxX + 2 - w, y: bounds.maxY + 4 - h, width: w, height: h)
        case .inline, .corner: NSRect(x: bounds.maxX - ProviderBadge.tabOverlap, y: bounds.maxY + ProviderBadge.tabDrop - h, width: w, height: h)
        }
        badgeView.frame = tab.insetBy(dx: -r, dy: -r)
    }
}

extension ProviderIcon {
    /// Room an inline account tab takes after a provider icon from `make`, 0 for anything else.
    static func trailingRoom(_ icon: NSView?) -> CGFloat { (icon as? ProviderBadgedIconView)?.trailingRoom ?? 0 }
}

final class ProviderBadgeView: DSView {
    var badge: ProviderBadge { didSet { if badge != oldValue { syncLabel(); invalidateIntrinsicContentSize(); needsDisplay = true; superview?.needsLayout = true } } }
    private let label = LabelView()
    private let fill = CALayer()
    private var text: String { badge.size == .dot ? "" : badge.initials }

    init(_ badge: ProviderBadge) {
        self.badge = badge
        super.init(frame: .zero)
        layer?.masksToBounds = false
        layer?.addSublayer(fill)
        label.alignment = .center
        label.truncates = false
        addSubview(label)
        syncLabel()
    }

    private func syncLabel() {
        // `font-bold leading-none tracking-wide` (0.025em).
        label.font = DSFont.ui(badge.size.fontSize, weight: badge.size == .dot ? .semibold : .bold)
        label.lineHeight = badge.size.fontSize
        label.tracking = badge.size == .dot ? 0 : badge.size.fontSize * 0.025
        label.text = text
    }

    /// The tab without its ring: the initials and their padding, or the fixed corner width.
    var tabWidth: CGFloat {
        if badge.placement == .corner { return ProviderBadge.cornerWidth }
        return ((label.textWidth + 2 * badge.size.padding) * 2).rounded(.up) / 2
    }

    override var intrinsicContentSize: NSSize {
        let h = badge.size.height
        guard badge.size != .dot else { return NSSize(width: h, height: h) }
        let r = ProviderBadge.tabRing
        return NSSize(width: tabWidth + 2 * r, height: h + 2 * r)
    }

    override func layout() {
        super.layout()
        let dot = badge.size == .dot
        let r = dot ? 0 : ProviderBadge.tabRing
        let inner = bounds.insetBy(dx: r, dy: r)
        let lh = badge.size.fontSize
        label.frame = NSRect(x: inner.minX, y: inner.minY + ((inner.height - lh) / 2).rounded(), width: inner.width, height: lh)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.frame = inner
        fill.cornerRadius = dot ? inner.height / 2 : ProviderBadge.radius
        CATransaction.commit()
        layer?.cornerRadius = dot ? bounds.height / 2 : ProviderBadge.radius + r
        layer?.shadowPath = dot ? CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil) : nil
    }

    override func updateLayer() {
        let accent = badge.accent.flatMap(PullRequestStyle.hex)
        if badge.size == .dot {
            // The accent dot keeps `rounded-full border shadow-sm` on `card`.
            fill.backgroundColor = (accent ?? Themed.color(\.card)).cgColor(in: self)
            layer?.backgroundColor = nil
            layer?.borderWidth = 1
            layer?.borderColor = badge.ring.cgColor(in: self)
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.1
            layer?.shadowRadius = 1.5
            layer?.shadowOffset = CGSize(width: 0, height: 1)
            return
        }
        // `box-shadow: 0 0 0 1.5px <ring>` is the outer layer; the fill sits inside it.
        layer?.borderWidth = 0
        layer?.shadowOpacity = 0
        layer?.backgroundColor = badge.ring.cgColor(in: self)
        // `color-mix(in srgb, var(--foreground) 10% | 24%, var(--background))`.
        var neutral = Themed.color(\.muted)
        let dark = effectiveAppearance.isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fg = Themed.color(\.foreground).usingColorSpace(.sRGB), bg = Themed.color(\.background).usingColorSpace(.sRGB)
            if let fg, let bg, let mixed = bg.blended(withFraction: dark ? 0.24 : 0.1, of: fg) { neutral = mixed }
        }
        fill.backgroundColor = (accent ?? neutral).cgColor(in: self)
        label.color = badge.accent.map { ProviderBadge.accentForeground($0) } ?? Themed.color(\.foreground)
    }
}
