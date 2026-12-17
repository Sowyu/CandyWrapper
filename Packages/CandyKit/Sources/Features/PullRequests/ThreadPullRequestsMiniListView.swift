import AppKit
import DesignSystem
import T3Protocol

/// `ThreadPullRequestsMiniList` (ThreadStatusIndicators.tsx:833-923 at 6360, #53568) on the glass tooltip surface:
/// open stacks first, at most 8 rows, each stack of two or more under a "Stack · n pull requests" heading in an
/// `outline-border/60` box. A row is the state glyph at `size-3`, `#n` in mono and the title at 75% foreground.
/// In the badge's popup rows are links (`px-1 py-1 rounded-sm hover:bg-accent`, `gap-1`) and past the limit a
/// "+n more in Linked items" button opens the list; in the hover card's footer they are plain lines (`gap-1.5`).
public final class ThreadPullRequestsMiniListView: DSView, PopupContent {
    /// `LINKED_ITEMS_PREVIEW_LIMIT`.
    static let previewLimit = 8

    private struct Row { let icon: IconView; let number: LabelView; let title: LabelView; let url: String; var frame = NSRect.zero }
    private struct Stack { let glyph: IconView; let word: LabelView; let count: LabelView; let rows: Range<Int>; var frame = NSRect.zero }
    private var rows: [Row] = []
    private var stacks: [Stack] = []
    private let outlines = CAShapeLayer()
    private var overflowLabel: LabelView?
    private var overflowButton: ButtonView?
    private let hiddenCount: Int
    private let interactive: Bool
    private var contentHeight: CGFloat = 0
    /// Set by the badge: each row opens its pull request (`onOpenPullRequest(event, url)`).
    public var onOpen: ((String) -> Void)? { didSet { needsDisplay = true } }
    /// The overflow button: the badge opens the thread's Linked items tab (`onShowAll`).
    public var onShowAll: (() -> Void)?
    private var hovered: Int? { didSet { if hovered != oldValue { highlight.isHidden = hovered == nil; needsLayout = true } } }
    private let highlight = CALayer()
    /// The pointer is over the popup: the badge keeps it open (`pointer-events-auto`).
    var onPointerInside: ((Bool) -> Void)?
    private let decoration = BoxDecorationLayer()
    /// The rows scroll within the height the popup gets (`max-h-[calc(var(--available-height)-0.5rem-2px)]
    /// overflow-y-auto overscroll-contain`, ThreadStatusIndicators.tsx:301, commit 219afe344c).
    private let document = DSView()
    private lazy var scroll = ScrollAreaView(documentView: document, scrollbars: .native)
    var isEmpty: Bool { rows.isEmpty }

    /// `previewChains`: the first 8 lines, runs of one chain grouped, and how many lines it left out.
    static func preview(_ lines: [ThreadPullRequests.Line]) -> (shown: [[ThreadPullRequests.Line]], hidden: Int) {
        var shown: [[ThreadPullRequests.Line]] = []
        for line in lines.prefix(previewLimit) {
            if let last = shown.last?.first, last.chain == line.chain { shown[shown.count - 1].append(line) } else { shown.append([line]) }
        }
        return (shown, max(0, lines.count - previewLimit))
    }

    /// `drawsSurface: false` leaves out the glass box, for a footer inside another card (the thread hover card),
    /// whose rows are plain lines.
    public init(badge: SidebarPullRequestBadge, drawsSurface: Bool = true) {
        interactive = drawsSurface
        let groups: [[(number: Int, title: String, tone: PullRequestStateTone?, url: String)]]
        if !badge.lines.isEmpty {
            let p = Self.preview(badge.lines)
            hiddenCount = p.hidden
            groups = p.shown.map { lines in
                lines.map { line in
                    let snap = PullRequestSummaryStore.merged(line.link, summary: PullRequestSummaryStore.shared.summary(line.link))
                    return (line.link.number, snap?.title ?? line.link.repository,
                            snap.map { PullRequestStateTone(state: $0.state, isDraft: $0.isDraft) }, line.link.url)
                }
            }
        } else if let legacy = badge.legacy {
            hiddenCount = 0
            groups = [[(legacy.number, badge.label, badge.tone, legacy.url)]]
        } else {
            hiddenCount = 0
            groups = []
        }
        super.init(frame: .zero)
        decoration.host = self
        if drawsSurface { layer?.addSublayer(decoration) }
        layer?.masksToBounds = false
        var box = BoxStyle()
        box.radius = 8
        box.fill = PopupSurface.glassFill
        box.border = Themed.color(\.contrastForeground, 0.1)
        box.shadows = [BoxShadow(y: 20, blur: 25, spread: -5, color: Themed.black(0.25)), BoxShadow(y: 8, blur: 10, spread: -6, color: Themed.black(0.25))]
        decoration.boxStyle = box
        decoration.outset = 32
        highlight.cornerRadius = 4
        highlight.isHidden = true
        highlight.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        outlines.fillColor = nil
        outlines.lineWidth = 1
        outlines.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
        addSubview(scroll)
        document.layer?.addSublayer(highlight)
        document.layer?.addSublayer(outlines)
        for group in groups {
            let first = rows.count
            for item in group {
                let icon = IconView(name: item.tone.map(PullRequestStyle.icon) ?? .gitPullRequestArrow, size: 12,
                                    strokeColor: item.tone.map(PullRequestStyle.color) ?? Themed.color(\.mutedForeground))
                let n = LabelView("#\(item.number)", font: DSFont.mono(12))
                let t = LabelView(item.title, font: DSFont.ui(12))
                for l in [n, t] { l.lineHeight = 16 }
                [icon, n, t].forEach(document.addSubview)
                rows.append(Row(icon: icon, number: n, title: t, url: item.url))
            }
            guard group.count > 1 else { continue }
            // A thread can link stacks from more than one host, so each stack names its own term.
            let term = group[0].url.contains("/-/merge_requests/") ? "merge request" : "pull request"
            let glyph = IconView(name: .layers, size: 12, strokeColor: Themed.color(\.mutedForeground))
            let word = LabelView("Stack", font: DSFont.ui(12))
            let count = LabelView("\(group.count) \(term)s", font: DSFont.ui(12))
            for l in [word, count] { l.lineHeight = 16 }
            [glyph, word, count].forEach(document.addSubview)
            stacks.append(Stack(glyph: glyph, word: word, count: count, rows: first..<rows.count))
        }
        if hiddenCount > 0 {
            if interactive {
                let b = ButtonView("+\(hiddenCount) more in Linked items", variant: .ghostMuted, size: .xs)
                b.action = { [weak self] in self?.onShowAll?() }
                document.addSubview(b)
                overflowButton = b
            } else {
                let l = LabelView("+\(hiddenCount) more", font: DSFont.ui(12))
                l.lineHeight = 16
                document.addSubview(l)
                overflowLabel = l
            }
        }
        place(width: 320)
    }

    /// Lays the rows out for `width` and records the content height. The popup has `px-2 py-1`, the list
    /// `-mx-1`; the hover card's footer starts at `pl-0.5`.
    private func place(width: CGFloat) {
        let left: CGFloat = interactive ? 12 : 10, right = width - (interactive ? 12 : 8)
        let rowHeight: CGFloat = interactive ? 24 : 16, gap: CGFloat = interactive ? 4 : 6
        let pad: CGFloat = interactive ? 4 : 0
        var y: CGFloat = 4
        var stackAt = 0
        var i = 0
        func placeRow(_ i: Int, at y: CGFloat) {
            rows[i].frame = NSRect(x: left, y: y, width: right - left, height: rowHeight)
            let r = rows[i], top = y + (rowHeight - 16) / 2
            var x = left + pad
            r.icon.frame = NSRect(x: x, y: top + 2, width: 12, height: 12); x += 12 + 8
            let nw = ceil(r.number.textWidth) + 1
            r.number.frame = NSRect(x: x, y: top, width: nw, height: 16); x += nw + 8
            r.title.frame = NSRect(x: x, y: top, width: max(0, right - pad - x), height: 16)
        }
        while i < rows.count {
            if i > 0 { y += gap }
            if stackAt < stacks.count, stacks[stackAt].rows.lowerBound == i {
                // `outline outline-border/60 rounded-md`: `py-0.5` and the heading at `px-1` in the popup,
                // `-mx-1.5 px-1.5 py-1` in the footer.
                let s = stacks[stackAt]
                let top = y
                let boxLeft = interactive ? left : left - 6, boxRight = interactive ? right : right + 6
                y += interactive ? 2 : 4
                var x = left + pad
                s.glyph.frame = NSRect(x: x, y: y + 2, width: 12, height: 12); x += 12 + 8
                let ww = ceil(s.word.textWidth) + 1
                s.word.frame = NSRect(x: x, y: y, width: ww, height: 16); x += ww + 8
                s.count.frame = NSRect(x: x, y: y, width: max(0, right - pad - x), height: 16)
                y += 16 + (interactive ? 4 : 6)
                for (k, j) in s.rows.enumerated() {
                    if k > 0 { y += gap }
                    placeRow(j, at: y)
                    y += rowHeight
                }
                y += interactive ? 2 : 4
                stacks[stackAt].frame = NSRect(x: boxLeft, y: top, width: boxRight - boxLeft, height: y - top)
                stackAt += 1
                i = s.rows.upperBound
            } else {
                placeRow(i, at: y)
                y += rowHeight
                i += 1
            }
        }
        if let overflowButton {
            // `mt-1 w-full justify-start`, an `xs` button.
            y += 4
            overflowButton.frame = NSRect(x: left, y: y, width: right - left, height: 24)
            y += 24
        } else if let overflowLabel {
            // `px-1 pt-1`.
            y += 4
            overflowLabel.frame = NSRect(x: left + 4, y: y, width: max(0, right - left - 4), height: 16)
            y += 16
        }
        contentHeight = y - 4
        let path = CGMutablePath()
        for s in stacks {
            let r = s.frame.insetBy(dx: -0.5, dy: -0.5)
            path.addRoundedRect(in: r, cornerWidth: 6.5, cornerHeight: 6.5)
        }
        outlines.path = path
    }

    /// `w-80`, `px-2 py-1` tooltip padding.
    public var popupSize: CGSize { CGSize(width: 320, height: 16 + contentHeight) }
    public override var intrinsicContentSize: NSSize { popupSize }

    public override func layout() {
        super.layout()
        highlight.cornerRadius = DesignGeometry.controlRadius(4, in: self)
        decoration.layout(boxSize: bounds.size)
        // The scroll area spans the padding box less 4pt at each end; its rows start 4pt in, so a list that
        // fits rests where it did without the scroll area.
        scroll.frame = NSRect(x: 0, y: 4, width: bounds.width, height: max(0, bounds.height - 8))
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: popupSize.height - 8)
        place(width: bounds.width)
        if let hovered, hovered < rows.count { highlight.frame = rows[hovered].frame }
    }

    private func row(at event: NSEvent) -> Int? {
        guard interactive, scroll.frame.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        let p = document.convert(event.locationInWindow, from: nil)
        return rows.firstIndex { $0.frame.contains(p) }
    }

    /// Clicks land here, not on the rows; the wheel goes on to the scroll area, which keeps it
    /// (`overscroll-contain`) unless the list scrolls.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let overflowButton, hit === overflowButton || hit.isDescendant(of: overflowButton) { return hit }
        return hit is NSScroller ? hit : self
    }
    public override func scrollWheel(with event: NSEvent) {
        guard document.frame.height > scroll.frame.height else { super.scrollWheel(with: event); return }
        scroll.scrollView.scrollWheel(with: event)
        mouseMoved(with: event)
        window?.invalidateCursorRects(for: self)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    public override func mouseEntered(with event: NSEvent) { onPointerInside?(true); mouseMoved(with: event) }
    public override func mouseExited(with event: NSEvent) { hovered = nil; onPointerInside?(false) }
    public override func mouseMoved(with event: NSEvent) { hovered = onOpen == nil ? nil : row(at: event) }
    public override func mouseDown(with event: NSEvent) {}
    public override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { mouseUp(with: event) } }
    public override func mouseUp(with event: NSEvent) {
        guard let onOpen, let i = row(at: event) else { return }
        if event.buttonNumber == 2, let url = SafeExternalURL.parse(rows[i].url) { NSWorkspace.shared.open(url) }
        else { onOpen(rows[i].url) }
    }
    public override func resetCursorRects() {
        guard onOpen != nil else { return }
        // The visible part of each row, in this view's coordinates.
        for r in rows {
            let rect = convert(r.frame, from: document).intersection(scroll.frame)
            if !rect.isEmpty { addCursorRect(rect, cursor: .pointingHand) }
        }
    }

    public override func updateLayer() {
        decoration.setNeedsDisplay()
        highlight.backgroundColor = Themed.color(\.accent).cgColor(in: self)
        outlines.strokeColor = Themed.color(\.border, 0.6).cgColor(in: self)
        for r in rows {
            r.number.color = Themed.color(\.mutedForeground)
            r.title.color = Themed.color(\.foreground, 0.75)
        }
        for s in stacks {
            s.word.color = Themed.color(\.foreground)
            s.count.color = Themed.color(\.mutedForeground)
        }
        overflowLabel?.color = Themed.color(\.mutedForeground)
    }
}
