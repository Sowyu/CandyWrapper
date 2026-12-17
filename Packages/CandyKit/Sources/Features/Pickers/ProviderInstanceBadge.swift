import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `ProviderInstanceIcon`'s account badge (chat/ProviderInstanceIcon.tsx:126-141): a round chip at the
/// icon's bottom right with the instance's initials, filled with its accent color (white text) or
/// `card` (`muted-foreground` text), a 1px ring in the surface color behind it and `shadow-sm`.
public struct ProviderBadge: Equatable {
    enum Size: Equatable {
        /// `h-3 min-w-3 px-0.5 text-5xs`.
        case small
        /// The default `h-3.5 min-w-3.5 px-0.5 text-4xs`.
        case regular
        /// `h-2 min-w-2 px-0` with `badgeContent="none"`: the accent dot.
        case dot
        var height: CGFloat { switch self { case .small: 12; case .regular: 14; case .dot: 8 } }
        var fontSize: CGFloat { self == .small ? 7 : 8 }
    }

    var initials: String
    /// `#rrggbb` (`normalizeProviderAccentColor`), else nil.
    var accent: String?
    var size: Size
    /// How far the badge's right and bottom edges sit outside the glyph's box.
    var overhang: CGFloat
    /// `indicatorBackground`, the ring's color.
    var ring: NSColor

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
    static func make(_ entry: ProviderInstanceEntry, in catalog: ProviderCatalog, size: Size, overhang: CGFloat, ring: NSColor) -> ProviderBadge? {
        guard shows(entry, in: catalog) else { return nil }
        return ProviderBadge(initials: initials(entry, in: catalog.entries), accent: accent(entry), size: size, overhang: overhang, ring: ring)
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

    override func layout() {
        super.layout()
        glyph.frame = bounds
        let s = badgeView.intrinsicContentSize
        let o = badgeView.badge.overhang
        badgeView.frame = NSRect(x: bounds.maxX + o - s.width, y: bounds.maxY + o - s.height, width: s.width, height: s.height)
    }
}

final class ProviderBadgeView: DSView {
    var badge: ProviderBadge { didSet { if badge != oldValue { label.text = text; invalidateIntrinsicContentSize(); needsDisplay = true; superview?.needsLayout = true } } }
    private let label = LabelView()
    private var text: String { badge.size == .dot ? "" : badge.initials }

    init(_ badge: ProviderBadge) {
        self.badge = badge
        super.init(frame: .zero)
        layer?.masksToBounds = false
        label.font = DSFont.ui(badge.size.fontSize, weight: .semibold)
        label.lineHeight = badge.size.fontSize
        label.alignment = .center
        label.truncates = false
        label.text = text
        addSubview(label)
    }

    override var intrinsicContentSize: NSSize {
        let h = badge.size.height
        guard badge.size != .dot else { return NSSize(width: h, height: h) }
        // `min-w-*` with `px-0.5` and the 1px border on each side.
        return NSSize(width: max(h, ((label.textWidth + 4 + 2) * 2).rounded(.up) / 2), height: h)
    }

    override func layout() {
        super.layout()
        let lh = badge.size.fontSize
        label.frame = NSRect(x: 0, y: (bounds.height - lh) / 2, width: bounds.width, height: lh)
        layer?.cornerRadius = bounds.height / 2
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
    }

    override func updateLayer() {
        let fill = badge.accent.flatMap(PullRequestStyle.hex)
        layer?.backgroundColor = (fill ?? Themed.color(\.card)).cgColor(in: self)
        layer?.borderWidth = 1
        layer?.borderColor = badge.ring.cgColor(in: self)
        // `shadow-sm`: 0 1px 3px rgb(0 0 0 / 0.1), one layer shadow with a fixed path.
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.1
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: 1)
        label.color = fill != nil ? .white : Themed.color(\.mutedForeground)
    }
}
