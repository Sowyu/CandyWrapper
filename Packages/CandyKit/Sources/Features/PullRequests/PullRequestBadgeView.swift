import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// What a sidebar row's pull request badge shows (`resolveThreadPullRequestBadgePresentation`,
/// ThreadStatusIndicators.tsx:169-210): a stack's layer count, `+n` for several unrelated links,
/// or the one pull request's number in its state's tone.
public struct SidebarPullRequestBadge: Equatable, Sendable {
    public enum Glyph: Equatable, Sendable { case state(PullRequestStateTone), stack, unknown }
    public var glyph: Glyph
    /// The tone; nil is `text-muted-foreground` (no host state yet).
    public var tone: PullRequestStateTone?
    public var text: String
    public var label: String
    /// A stack or several links open the thread's pull requests tab; one link opens it.
    public var opensList: Bool
    /// The hover's mini list (`ThreadPullRequestsMiniList`): the panel's lines, or the one legacy link.
    public var lines: [ThreadPullRequests.Line] = []
    public var legacy: (number: Int, url: String)? { get { legacyNumber.map { ($0, legacyURL) } } set { legacyNumber = newValue?.number; legacyURL = newValue?.url ?? "" } }
    private var legacyNumber: Int?
    private var legacyURL = ""

    public init?(_ thread: ThreadShell) {
        let links = ThreadPullRequests.visible(thread.pullRequests ?? [])
        if let badge = ThreadPullRequests.badge(links) {
            let aggregate = PullRequestStateTone(rawValue: badge.state) ?? .open
            switch badge.kind {
            case .stack(let layers):
                self.init(glyph: .stack, tone: aggregate, text: "\(layers)",
                          label: "Stack of \(layers) pull requests, \(aggregate.label.lowercased())", opensList: true)
            case .pullRequest(let others):
                guard let current = ThreadPullRequests.current(links) else { return nil }
                let tone = current.snapshot.map { PullRequestStateTone(state: $0.state.rawValue, isDraft: $0.isDraft) }
                let lead = tone.map { "PR #\(current.number) - \($0.label)" + (current.snapshot.map { ": \($0.title)" } ?? "") }
                    ?? "PR #\(current.number), status pending"
                if others > 0 {
                    self.init(glyph: .state(aggregate), tone: aggregate, text: "+\(others + 1)",
                              label: "\(lead), and \(others) more linked; overall \(aggregate.label.lowercased())", opensList: true)
                } else {
                    self.init(glyph: tone.map { .state($0) } ?? .unknown, tone: tone, text: "\(current.number)", label: lead, opensList: false)
                }
            }
            lines = ThreadPullRequests.openFirstLines(links)
            return
        }
        // `useLinkedThreadPullRequest`'s fallback (ThreadStatusIndicators.tsx:95-96): the linked pull request, then
        // the one the server found for the thread's branch.
        // ponytail: shows the fallback at once as "status pending"; T3 waits for `linkedPullRequestDetailAtom`. Query the detail per row once a host is testable
        guard let legacy = thread.linkedPullRequest ?? thread.shownBranchPullRequest else { return nil }
        self.init(glyph: .unknown, tone: nil, text: "\(legacy.number)", label: "PR #\(legacy.number), status pending", opensList: false)
        self.legacy = (legacy.number, legacy.url)
    }

    public init(glyph: Glyph, tone: PullRequestStateTone?, text: String, label: String, opensList: Bool) {
        self.glyph = glyph; self.tone = tone; self.text = text; self.label = label; self.opensList = opensList
    }
}

/// The badge itself: a 12pt glyph and `text-xs tabular-nums` in the tone, an inline button.
public final class PullRequestBadgeView: DSView {
    private var icon: IconView?
    private let label = LabelView("", font: DSFont.ui(12))
    public var onClick: (() -> Void)?
    /// A mini list row clicked: its pull request's URL.
    public var onOpenURL: ((String) -> Void)?
    private var pointerInPopup = false
    public var badge: SidebarPullRequestBadge? {
        didSet {
            guard badge != oldValue else { return }
            isHidden = badge == nil
            icon?.removeFromSuperview()
            guard let badge else { return }
            let color = badge.tone.map(PullRequestStyle.color) ?? Themed.color(\.mutedForeground)
            let name: IconName = switch badge.glyph {
            case .stack: .layers
            case .state(let t): PullRequestStyle.icon(t)
            case .unknown: .gitPullRequestArrow
            }
            let v = IconView(name: name, size: 12, strokeColor: color)
            addSubview(v)
            icon = v
            label.text = badge.text
            label.color = color
            setAccessibilityLabel(badge.label)
            needsLayout = true
        }
    }

    private var hoverWork: DispatchWorkItem?
    private var hoverPopup: OpenPopup?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineHeight = 16
        addSubview(label)
        isHidden = true
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The tooltip (`TooltipPopup side="top" sideOffset={0} variant="glass" w-80`) holding the mini list,
    /// after the tooltip delay.
    public override func mouseEntered(with event: NSEvent) {
        // `InlineButton`'s `hover:underline`.
        label.isUnderlined = true
        hoverWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.showMiniList() }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    public override func mouseExited(with event: NSEvent) {
        label.isUnderlined = false
        hoverWork?.cancel()
        // The pointer may cross into the tooltip, which stays open while it is there.
        DispatchQueue.main.async { [weak self] in self?.closeMiniListUnlessHovered() }
    }

    private func closeMiniListUnlessHovered() {
        guard !pointerInPopup, let window else { return }
        let inside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        guard !inside else { return }
        if let hoverPopup { PopupHost.host(for: window).close(hoverPopup, returnFocus: false) }
        hoverPopup = nil
    }

    private func showMiniList() {
        guard let badge, let host = popupHost else { return }
        let list = ThreadPullRequestsMiniListView(badge: badge)
        guard !list.isEmpty else { return }
        if onOpenURL != nil {
            list.onOpen = { [weak self] url in
                guard let self else { return }
                if let hoverPopup, let window { PopupHost.host(for: window).close(hoverPopup, returnFocus: false) }
                hoverPopup = nil
                pointerInPopup = false
                onOpenURL?(url)
            }
            list.onShowAll = { [weak self] in
                guard let self else { return }
                if let hoverPopup, let window { PopupHost.host(for: window).close(hoverPopup, returnFocus: false) }
                hoverPopup = nil
                pointerInPopup = false
                onClick?()
            }
            list.onPointerInside = { [weak self] inside in
                self?.pointerInPopup = inside
                if !inside { DispatchQueue.main.async { self?.closeMiniListUnlessHovered() } }
            }
        }
        hoverPopup = host.open(list, trigger: self, placement: PopupPlacement(side: .top, align: .center, sideOffset: 0, fallbackAxisSide: .end),
                               motion: .tooltip, pressesTrigger: false, returnsFocus: false, passive: true)
    }

    /// `ThreadLinkBadge` (ThreadStatusIndicators.tsx:509-543 at 5258, #42275) in an `InlineButton`: `gap-0.5`, the text
    /// at most `max-w-16`, cut short past it.
    public var preferredWidth: CGFloat { 12 + 2 + min(64, ceil(label.textWidth) + 1) }

    public override func layout() {
        super.layout()
        icon?.frame = NSRect(x: 0, y: (bounds.height - 12) / 2, width: 12, height: 12)
        label.frame = NSRect(x: 14, y: (bounds.height - 16) / 2, width: max(0, bounds.width - 14), height: 16)
    }

    public override func mouseDown(with event: NSEvent) {}
    public override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { mouseUp(with: event) } }
    public override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }
    public override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    public override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

