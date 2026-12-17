import AppKit
import DesignSystem
import T3Protocol

/// Redesign's header controls, after Capy's tab bar: one slim frosted pill at the right of the window's tab band, so the
/// tabs keep the room. It holds the cost, the actions button (the header's details toggle, drawn as an ellipsis), the
/// terminal toggle, the diff totals and the right panel toggle. The actions button opens one menu with what the retired
/// details card offered: Open in editor, the project scripts, the git actions and Lineage. Each controller fills its own
/// section. `ThreadHeaderView` owns the pill and moves its cost and toggles in; the app hands it to the tab strip.
public final class DitherHeaderPillView: DSView {
    /// The working tree's totals; a click shows the diff, as the card's Changes row did.
    public let changes = ButtonView(nil, variant: .ghost, size: .xs)
    public let totals = DiffTotalsView()
    /// The agent image gallery's toggle, between the actions and the terminal toggle. Shown while the thread has images.
    public let gallery = ToggleView(nil, icon: .image, variant: .ghost, size: .xs)
    public var galleryCount = 0 { didSet { if (galleryCount > 0) != (oldValue > 0) { resized() } } }
    /// A dot on the toggle while images arrived since the gallery last showed.
    public var galleryUnseen = false { didSet { if galleryUnseen != oldValue { galleryDot.isHidden = !galleryUnseen } } }
    private let galleryDot = CALayer()
    /// The thread's guest link: a user button, first in the pill, whose menu says who is watching and stops sharing.
    public let guest = ButtonView(nil, variant: .ghost, size: .xs)
    var guestShare: ThreadGuestShare? { didSet { if (guestShare != nil) != (oldValue != nil) { resized() } } }
    var onStopSharing: (@MainActor () -> Void)?
    /// The environment a linked agent started the thread from: "From <name>" first in the pill (the default themes' header
    /// badge, ChatHeader.tsx:438-453 at 6360).
    var linkOrigin: String? {
        didSet {
            guard linkOrigin != oldValue else { return }
            origin.text = linkOrigin.map { "From \($0)" } ?? ""
            origin.setTooltip(linkOrigin.map { "Started by an agent on \($0) through a linked environment." })
            resized()
        }
    }
    let origin = PillOriginLabel()

    /// Whether the totals show: a checkout that is a repository.
    public var showsVersionControl = false { didSet { if showsVersionControl != oldValue { resized() } } }
    public var isRepo = true { didSet { if isRepo != oldValue { resized() } } }

    /// The actions menu's sections, in this order, each separated from the last. An empty section is left out.
    public enum MenuSection: CaseIterable, Sendable { case editor, scripts, git, lineage }
    public var menuSections: [MenuSection: @MainActor () -> [MenuItem]] = [:]

    /// The Thread details item (Settings > Appearance) that shows each section; Lineage opens the dropdown, which
    /// filters its own rows.
    static let sectionItems: [MenuSection: String] = [.editor: "openIn", .scripts: "scripts", .git: "gitActions"]

    /// The actions menu's rows as of now, without the sections turned off in Thread details.
    public func menuItems(shown: [String: Bool] = ThreadDetailsItems.visibility(ClientSettingsStore.shared.current)) -> [MenuItem] {
        var items: [MenuItem] = []
        for section in MenuSection.allCases {
            if let id = Self.sectionItems[section], shown[id] == false { continue }
            let rows = menuSections[section]?() ?? []
            guard !rows.isEmpty else { continue }
            if !items.isEmpty { items.append(.separator) }
            items += rows
        }
        return items
    }

    /// The actions button's tooltip: the sections the menu holds now, like "Editor, scripts and git".
    public func menuSummary(shown: [String: Bool] = ThreadDetailsItems.visibility(ClientSettingsStore.shared.current)) -> String {
        let names: [MenuSection: String] = [.editor: "editor", .scripts: "scripts", .git: "git", .lineage: "lineage"]
        let held = MenuSection.allCases.filter { section in
            if let id = Self.sectionItems[section], shown[id] == false { return false }
            return !(menuSections[section]?() ?? []).isEmpty
        }.compactMap { names[$0] }
        guard var text = held.count > 1 ? held.dropLast().joined(separator: ", ") + " and " + held.last! : held.first else {
            return "Thread actions"
        }
        text = text.prefix(1).uppercased() + text.dropFirst()
        return text
    }

    /// A new-thread page: it has no diff and no cost yet, so the totals stay hidden.
    public var isDraft = false { didSet { if isDraft != oldValue { resized() } } }

    /// The header's views placed among the pill's own: cost, the actions and terminal toggles, the totals, then the
    /// right panel toggle.
    var cost: NSView?
    var toggles: [NSView] = []

    /// The resting glass every pill shares: blur, fill, rim and shadow.
    private let frost = DitherPillSurface()
    /// As tall as the tabs, with 24pt controls 2pt in, so their hover fills stay inside the rim.
    private static let inset: CGFloat = 2, control: CGFloat = 24

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = false
        frost.radius = RedesignTokens.Radius.control
        frost.sidebarFill = true
        addSubview(frost)
        changes.accessory = totals
        totals.glyphOffset = 1
        changes.setAccessibilityLabel("Show changes")
        changes.setTooltip("Show changes")
        addSubview(changes)
        gallery.setTooltip("Agent images", shortcut: "⇧⌘I")
        gallery.setAccessibilityLabel("Agent images")
        galleryDot.isHidden = true
        galleryDot.cornerRadius = RedesignTokens.Radius.capsule(6)
        gallery.layer?.addSublayer(galleryDot)
        addSubview(gallery)
        guest.iconDefinition = GuestShareIndicatorView.userIcon
        guest.setAccessibilityLabel("Guest link")
        guest.setTooltip("Guest link")
        guest.action = { [weak self] in self?.showGuestMenu() }
        addSubview(guest)
        addSubview(origin)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Thread controls")
    }

    public func resized() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
        reportWidth()
    }
    /// The pill's width changed: the right panel's card row gives the pill room in its top row.
    var onResize: (() -> Void)?
    private var reportedWidth: CGFloat = -1
    private func reportWidth() {
        let width = intrinsicContentSize.width
        guard width != reportedWidth else { return }
        reportedWidth = width
        onResize?()
    }

    /// The totals show on a thread whose repository has changes.
    var showsTotals: Bool {
        showsVersionControl && isRepo && !isDraft && totals.insertions + totals.deletions > 0
    }

    /// The views in order, each with its visibility now.
    private var arranged: [(NSView, Bool)] {
        var views: [(NSView, Bool)] = [(origin, linkOrigin != nil), (guest, guestShare != nil)]
        // "$0.00" says nothing, so the cost shows from the first cent.
        if let cost = cost as? ThreadCostPillView { views.append((cost, (cost.breakdown?.usd ?? 0) >= 0.005)) }
        if toggles.count == 3 {
            views += [(toggles[0], true), (gallery, galleryCount > 0), (toggles[1], true), (changes, showsTotals), (toggles[2], true)]
        }
        return views.filter { $0.0.superview === self }
    }

    /// The next control starts this far inside the cost's box. The ellipsis glyph is narrow, so edge to edge the gap
    /// after the figure read 13pt against 9pt between the icons (the user, 2026-11-27: "fix the spacing").
    static let costOverlap: CGFloat = 4

    /// Each shown view's width as laid out: the cost gives `costOverlap` to the control after it.
    private var widths: [(NSView, CGFloat)] {
        let shown = arranged.filter(\.1).map(\.0)
        return shown.enumerated().map { i, view in
            let w = view.intrinsicContentSize.width
            return (view, view is ThreadCostPillView && i < shown.count - 1 ? w - Self.costOverlap : w)
        }
    }

    public override var intrinsicContentSize: NSSize {
        let shown = widths.map(\.1)
        guard !shown.isEmpty else { return NSSize(width: 0, height: DitherTabStripView.tabHeight) }
        return NSSize(width: shown.reduce(0, +) + 2 * Self.inset, height: DitherTabStripView.tabHeight)
    }

    public override func layout() {
        super.layout()
        for (view, shown) in arranged { view.isHidden = !shown }
        var x = Self.inset
        for (view, advance) in widths {
            view.frame = NSRect(x: x, y: ((bounds.height - Self.control) / 2).rounded(), width: view.intrinsicContentSize.width, height: Self.control)
            x += advance
        }
        // The cost appearing or a toggle hiding changes the width the tab strip gives the pill.
        if abs(intrinsicContentSize.width - bounds.width) > 0.5 { superview?.needsLayout = true; reportWidth() }
        frost.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        galleryDot.frame = NSRect(x: gallery.bounds.width - 8, y: 3, width: 6, height: 6)
        galleryDot.backgroundColor = Themed.color(\.primary).cgColor(in: self)
        CATransaction.commit()
    }

    private func showGuestMenu() {
        guard let share = guestShare, guest.window != nil else { return }
        var stop = MenuItem("Stop sharing", icon: .x)
        stop.action = { [weak self] in self?.onStopSharing?() }
        MenuPopupView.show([.label(share.statusText(now: Date())), stop], from: guest,
                           placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4, fallbackAxisSide: .none))
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// "From <name>" in Redesign's pill: plain words a step under the text color, as tall as the pill's controls, with the
/// name cut at the end past 160pt so a long machine name leaves the controls their room.
final class PillOriginLabel: DSView {
    private let label = LabelView("", font: DSFont.ui(12, weight: .medium))
    var text: String {
        get { label.text }
        set { label.text = newValue; invalidateIntrinsicContentSize() }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 16
        label.color = Themed.color(\.foreground, RedesignTokens.Text.quiet)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        NSSize(width: min(160, ceil(label.textWidth)) + 2 * RedesignTokens.Space.s, height: 24)
    }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: RedesignTokens.Space.s, y: (bounds.height - 16) / 2, width: bounds.width - 2 * RedesignTokens.Space.s, height: 16)
        setAccessibilityLabel(label.text)
    }
}
