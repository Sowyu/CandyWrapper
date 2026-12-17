import AppKit
import DesignSystem

/// `PullRequestBaseFreshnessWarning` (6360 PullRequestBaseBranch.tsx:19-94): over the base branch and its
/// warning triangle, a popover opens on hover at once (`delay={0} closeDelay={120}`) with what is out of date
/// and the update buttons. `hidden` closes it when the header it sits in swaps out (#48815).
@MainActor
final class PullRequestBaseFreshnessTrigger: DSView {
    var baseBranch = ""
    var behindBy: Int?
    var methods: [String] = []
    var pending = false
    var onUpdate: ((String) -> Void)?
    /// The header this trigger belongs to is hidden: close the popover and open none.
    var headerHidden = false { didSet { if headerHidden { close() } } }

    private var popup: OpenPopup?
    private var pointerInPopup = false
    private var closeWork: DispatchWorkItem?
    /// Opened by a press or a key: hover leaving does not close it.
    private var sticky = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    static func summary(baseBranch: String, behindBy: Int?) -> String {
        guard let n = behindBy else { return "This branch is out-of-date with \(baseBranch)." }
        return "This branch is out-of-date with \(baseBranch) by \(n.formatted()) \(n == 1 ? "commit" : "commits")."
    }

    func refreshAccessibility() { setAccessibilityLabel(Self.summary(baseBranch: baseBranch, behindBy: behindBy)) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .contextualMenu) }  // `cursor-help`

    override func mouseEntered(with event: NSEvent) {
        closeWork?.cancel()
        open()
    }

    /// Base UI's `PopoverTrigger openOnHover` is still a button: a press or Enter and Space open it and keep it open
    /// until the next press, Escape or a press outside (6360 PullRequestBaseBranch.tsx:53-68).
    override func mouseDown(with event: NSEvent) { toggle() }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 { toggle() } else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool { toggle(); return true }

    private func toggle() {
        if popup != nil, sticky { close(); return }
        open()
        sticky = popup != nil
    }

    private func open() {
        guard !headerHidden, popup == nil, let host = popupHost else { return }
        let body = PullRequestBaseFreshnessBody(summary: Self.summary(baseBranch: baseBranch, behindBy: behindBy), methods: methods, pending: pending)
        body.onUpdate = { [weak self] method in self?.close(); self?.onUpdate?(method) }
        body.onPointerInside = { [weak self] inside in
            self?.pointerInPopup = inside
            if inside { self?.closeWork?.cancel() } else { self?.scheduleClose() }
        }
        let popover = PopoverView(content: body, padding: .compact)
        let opened = host.open(popover, trigger: self, placement: PopupPlacement(side: .bottom, align: .start, sideOffset: 4, fallbackAxisSide: .none),
                               motion: .popover, pressesTrigger: false, returnsFocus: false)
        // Escape or a press outside closes it through the host.
        opened.onClose = { [weak self, weak opened] in
            guard let self, self.popup === opened else { return }
            self.popup = nil; self.sticky = false; self.pointerInPopup = false
        }
        popup = opened
    }

    override func mouseExited(with event: NSEvent) { scheduleClose() }

    private func scheduleClose() {
        closeWork?.cancel()
        guard !sticky else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.pointerInPopup else { return }
            self.close()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func close() {
        closeWork?.cancel()
        pointerInPopup = false
        sticky = false
        if let popup, let window { PopupHost.host(for: window).close(popup, returnFocus: false) }
        popup = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { popup = nil }
    }
}

/// The popover's text and buttons: `max-w-80`, the summary in `text-xs text-foreground`, "Changes can be cleanly
/// merged." in `mt-0.5 text-muted-foreground`, then `mt-2 gap-1.5` outline `xs` buttons.
@MainActor
final class PullRequestBaseFreshnessBody: DSView {
    static let maxWidth: CGFloat = 320 - 2 - 24
    private let summary = TextBlockView()
    private let note = TextBlockView()
    private var buttons: [ButtonView] = []
    var onUpdate: ((String) -> Void)?
    var onPointerInside: ((Bool) -> Void)?

    init(summary text: String, methods: [String], pending: Bool) {
        super.init(frame: .zero)
        summary.text = text
        summary.font = DSFont.ui(12)
        summary.lineHeight = 16
        note.text = "Changes can be cleanly merged."
        note.font = DSFont.ui(12)
        note.lineHeight = 16
        addSubview(summary)
        addSubview(note)
        for method in methods {
            let b = ButtonView(method == "rebase" ? "Update with rebase" : "Update branch", icon: .gitMerge, variant: .outline, size: .xs)
            b.isEnabled = !pending
            b.action = { [weak self] in self?.onUpdate?(method) }
            buttons.append(b)
            addSubview(b)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        restyle()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var textWidth: CGFloat { min(Self.maxWidth, max(summary.naturalWidth, note.naturalWidth, buttonsWidth)) }
    private var buttonsWidth: CGFloat { buttons.map { $0.intrinsicContentSize.width }.reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 6 }

    override var intrinsicContentSize: NSSize {
        let w = ceil(textWidth)
        var h = summary.height(forWidth: w) + 2 + note.height(forWidth: w)
        if !buttons.isEmpty { h += 8 + 24 }
        return NSSize(width: w, height: h)
    }
    override var fittingSize: NSSize { intrinsicContentSize }

    override func layout() {
        super.layout()
        let w = bounds.width
        var y: CGFloat = 0
        let sh = summary.height(forWidth: w)
        summary.frame = NSRect(x: 0, y: y, width: w, height: sh); y += sh + 2
        let nh = note.height(forWidth: w)
        note.frame = NSRect(x: 0, y: y, width: w, height: nh); y += nh + 8
        var x: CGFloat = 0
        for b in buttons {
            let bw = b.intrinsicContentSize.width
            b.frame = NSRect(x: x, y: y, width: bw, height: 24)
            x += bw + 6
        }
    }

    override func mouseEntered(with event: NSEvent) { onPointerInside?(true) }
    override func mouseExited(with event: NSEvent) { onPointerInside?(false) }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        summary.color = Themed.color(\.foreground)
        note.color = Themed.color(\.mutedForeground)
    }
}
