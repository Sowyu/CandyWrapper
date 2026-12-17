import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `PullRequestLinkPreview`'s card (6360 PullRequestLinkPreview.tsx:150-280) on `PreviewCardPopup`
/// (`rounded-lg border bg-popover shadow-lg`, `w-80`, `p-3`): `repository #n · State` in `text-2xs`, then the
/// title (`text-sm font-medium leading-snug`) and the author's avatar, name and "opened …". A link to a comment
/// or commit shows that instead of the title and author (`LinkedComment`, `LinkedCommit`).
public final class PullRequestLinkPreviewView: DSView, PopupContent {
    static let width: CGFloat = 320
    private let decoration = BoxDecorationLayer()
    private let repository = LabelView("", font: DSFont.ui(11))
    private let number = LabelView("", font: DSFont.ui(11))
    private let dot1 = LabelView("·", font: DSFont.ui(11))
    private let stateIcon: IconView
    private let stateLabel = LabelView("", font: DSFont.ui(11))
    /// The pull request's title, or a linked commit's headline.
    private let title = TextBlockView()
    /// A linked comment's excerpt (`mt-1.5 line-clamp-4 text-xs leading-relaxed`).
    private let excerpt = TextBlockView()
    private let avatar = PullRequestAvatarView()
    /// The row under the title, or over the excerpt: views with `gap-1.5`, the flexible one truncating.
    private var row: [(view: NSView, flexible: Bool)] = []
    private let subject: PullRequestLinkSubject?

    public init(detail d: PullRequestDetail, subject: PullRequestLinkSubject? = nil, nowMs: Int64) {
        let tone = PullRequestStateTone(state: d.state, isDraft: d.isDraft)
        stateIcon = IconView(name: PullRequestStyle.icon(tone), size: 12, strokeColor: PullRequestStyle.color(tone))
        self.subject = subject
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        decoration.host = self
        layer?.addSublayer(decoration)
        layer?.masksToBounds = false
        var box = BoxStyle()
        box.radius = 8
        box.fill = Themed.color(\.popover)
        box.border = Themed.color(\.border)
        box.shadows = [BoxShadow(y: 10, blur: 15, spread: -3, color: Themed.black(0.1)), BoxShadow(y: 4, blur: 6, spread: -4, color: Themed.black(0.1))]
        decoration.boxStyle = box
        decoration.outset = 24
        repository.text = d.repository
        number.text = "#\(d.number)"
        stateLabel.text = tone.label
        for l in [repository, number, dot1, stateLabel] { l.lineHeight = 16 }
        title.font = DSFont.ui(14, weight: .medium)
        title.lineHeight = 19.25
        title.pretty = true
        func muted(_ text: String, font: NSFont = DSFont.ui(12)) -> LabelView {
            let l = LabelView(text, font: font)
            l.lineHeight = 16
            l.color = Themed.color(\.mutedForeground)
            return l
        }
        let time = { (at: String) in muted(TimestampFormat.formatRelativeTimeLabel(at, nowMs: nowMs)) }
        switch subject {
        case .comment(let author, let createdAt, let reviewState, let text, let rtl):
            let name = LabelView(author?.login ?? "ghost", font: DSFont.ui(12, weight: .medium))
            name.lineHeight = 16
            name.color = Themed.color(\.foreground)
            avatar.actor = author
            row = [(avatar, false), (name, true)]
            if let outcome = PullRequestDetailLogic.reviewOutcome(reviewState) {
                let b = outcome == "approved" ? ("Approved", BadgeView.Variant.success, IconName.circleCheck)
                    : outcome == "changes-requested" ? ("Changes requested", .error, .circleX) : ("Review dismissed", .outline, .circleDashed)
                row.append((BadgeView(b.0, variant: b.1, size: .sm, icon: b.2), false))
            } else {
                row.append((muted("commented"), false))
            }
            row += [(muted("·"), false), (time(createdAt), false)]
            if let text {
                excerpt.text = text
                excerpt.font = DSFont.ui(12)
                excerpt.lineHeight = 19.5
                excerpt.maxLines = 4
                excerpt.pretty = true
                excerpt.alignment = rtl ? .right : .left
            }
            setAccessibilityLabel("Comment by \(author?.login ?? "ghost") on pull request #\(d.number)")
        case .commit(let c):
            title.text = c.messageHeadline
            row = [(muted(String(c.oid.prefix(7)), font: DSFont.mono(12)), false)]
            if let author = c.authors?.first {
                avatar.actor = author
                row += [(muted("·"), false), (avatar, false), (muted(author.login), true)]
            }
            row += [(muted("·"), false), (time(c.committedDate), false)]
            setAccessibilityLabel("Commit \(c.oid.prefix(7)): \(c.messageHeadline)")
        case nil:
            title.text = d.title
            avatar.actor = d.author
            row = [(avatar, false), (muted(PullRequestWriteLogic.previewAuthor(d.author)), true), (muted("·"), false),
                   (muted("opened " + TimestampFormat.formatRelativeTimeLabel(d.createdAt, nowMs: nowMs)), false)]
            setAccessibilityLabel("Pull request #\(d.number): \(d.title)")
        }
        [repository, number, dot1, stateIcon, stateLabel, title, excerpt].forEach(addSubview)
        row.forEach { addSubview($0.view) }
    }

    private var inner: CGFloat { Self.width - 2 - 24 }
    private var commentSubject: Bool { if case .comment = subject { return true }; return false }

    /// Header, then the title and row (`mt-1`, `mt-2`), or a comment's row and excerpt (`mt-2`, `mt-1.5`),
    /// or a commit's headline and row (`mt-2`, `mt-1.5`).
    public var popupSize: CGSize {
        var h: CGFloat = 1 + 12 + 16 + 12 + 1
        if commentSubject {
            h += 8 + 16 + (excerpt.text.isEmpty ? 0 : 6 + excerpt.height(forWidth: inner))
        } else {
            h += (subject == nil ? 4 : 8) + title.height(forWidth: inner) + (subject == nil ? 8 : 6) + 16
        }
        return CGSize(width: Self.width, height: h)
    }
    public override var intrinsicContentSize: NSSize { popupSize }

    private func width(_ v: NSView) -> CGFloat {
        if let l = v as? LabelView { return l.textWidth + 1 }
        if v is PullRequestAvatarView { return 16 }
        return v.intrinsicContentSize.width
    }

    private func layoutRow(y: CGFloat) {
        let x0: CGFloat = 13, gap: CGFloat = 6
        let fixed = row.filter { !$0.flexible }.reduce(0) { $0 + width($1.view) } + gap * CGFloat(max(0, row.count - 1))
        var x = x0
        for (v, flexible) in row {
            let w = flexible ? min(width(v), max(0, inner - fixed)) : width(v)
            let h: CGFloat = v is LabelView ? 16 : v.intrinsicContentSize.height > 0 ? min(16, v.intrinsicContentSize.height) : 16
            v.frame = NSRect(x: x, y: y + (16 - h) / 2, width: w, height: h)
            x += w + gap
        }
    }

    public override func layout() {
        super.layout()
        decoration.frame = bounds
        decoration.layout(boxSize: bounds.size)
        let x0: CGFloat = 13, w = inner
        var y: CGFloat = 13
        // `flex gap-1.5`: the repository truncates, the rest keeps its width.
        let nw = number.textWidth, dw = dot1.textWidth, sw = stateLabel.textWidth + 1
        let tail = 6 + nw + 6 + dw + 6 + 12 + 4 + sw
        let rw = min(repository.textWidth, max(0, w - tail))
        var x = x0
        repository.frame = NSRect(x: x, y: y, width: rw, height: 16); x += rw + 6
        number.frame = NSRect(x: x, y: y, width: nw, height: 16); x += nw + 6
        dot1.frame = NSRect(x: x, y: y, width: dw, height: 16); x += dw + 6
        stateIcon.frame = NSRect(x: x, y: y + 2, width: 12, height: 12); x += 12 + 4
        stateLabel.frame = NSRect(x: x, y: y, width: sw, height: 16)
        y += 16
        if commentSubject {
            title.frame = .zero
            layoutRow(y: y + 8)
            excerpt.frame = excerpt.text.isEmpty ? .zero : NSRect(x: x0, y: y + 8 + 16 + 6, width: w, height: excerpt.height(forWidth: w))
            return
        }
        y += subject == nil ? 4 : 8
        let th = title.height(forWidth: w)
        title.frame = NSRect(x: x0, y: y, width: w, height: th)
        excerpt.frame = .zero
        layoutRow(y: y + th + (subject == nil ? 8 : 6))
    }

    public override func updateLayer() {
        decoration.setNeedsDisplay()
        for l in [repository, number, dot1, stateLabel] { l.color = Themed.color(\.mutedForeground) }
        title.color = Themed.color(\.foreground)
        excerpt.color = Themed.color(\.foreground)
    }

    /// Opens over `anchor` (`side="top" align="center" sideOffset={6}`), passive like a tooltip.
    @discardableResult
    public func present(over anchor: NSView) -> OpenPopup? {
        anchor.popupHost?.open(self, trigger: anchor, placement: PopupPlacement(side: .top, align: .center, sideOffset: 6, fallbackAxisSide: .end),
                               motion: .previewCard, pressesTrigger: false, returnsFocus: false, passive: true)
    }
}
