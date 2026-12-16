import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The right panel's surface for a side chat tab. The app puts the open side chat's pane in it while the
/// tab shows and takes it out when the tab hides, so a hidden side chat holds nothing.
public final class SideChatHostView: DSView {
    /// A side chat's pane, or a linked thread's read-only pane (`LinkedThreadPaneView`).
    public private(set) var pane: NSView?

    public func show(_ pane: NSView?) {
        guard pane !== self.pane else { return }
        self.pane?.removeFromSuperview()
        self.pane = pane
        if let pane { addSubview(pane); pane.frame = bounds }
    }

    public override func layout() {
        super.layout()
        pane?.frame = bounds
    }
}

/// A side chat tab (SideThreadPane.tsx:160-200 at 5258): a 36pt header with the title, Add to chat, Delete and Close
/// (`h-9 border-b pr-1 pl-3 gap-1`) over the side chat's own chat, or "This side chat was deleted.".
public final class SideChatPaneView: DSView {
    public static let headerHeight: CGFloat = 36

    public struct State: Equatable {
        /// The side chat's shell title; nil before its shell arrives.
        public var title: String?
        /// `canAddToChat` (SideThreadPane.tsx:99 at 5258, #38323): the side chat has a message. Closing an unused side
        /// chat deletes it, which would leave the link unreadable.
        public var canAddToChat = false
        public var canDelete = true
        public var deleting = false
        /// The shell is gone and the snapshot is loaded (:174-176).
        public var deleted = false
        /// A subagent's tab: nothing here may delete its thread or hand it to the composer (6316 SideThreadPane.tsx:349-391).
        public var isSubagent = false
        /// A subagent tab's header (`SubagentPaneHeader`), in place of the side chat's.
        public var subagent: SubagentPaneHeaderView.State?
        public init(title: String? = nil, canAddToChat: Bool = false,
                    canDelete: Bool = true, deleting: Bool = false, deleted: Bool = false, isSubagent: Bool = false,
                    subagent: SubagentPaneHeaderView.State? = nil) {
            self.title = title; self.canAddToChat = canAddToChat; self.isSubagent = isSubagent
            self.canDelete = canDelete; self.deleting = deleting; self.deleted = deleted; self.subagent = subagent
        }
    }

    public let threadId: ThreadId
    public var onAddToChat: (() -> Void)?
    public var onDelete: (() -> Void)?
    public var onClose: (() -> Void)?
    public var onBackToSubagents: (() -> Void)?
    public var onStopSubagent: (() -> Void)?
    public var onOpenInMainView: (() -> Void)?

    /// Built the first time the pane shows a subagent.
    private(set) lazy var subagentHeader: SubagentPaneHeaderView = {
        let header = SubagentPaneHeaderView()
        header.onBack = { [weak self] in self?.onBackToSubagents?() }
        header.onStop = { [weak self] in self?.onStopSubagent?() }
        header.onOpenInMain = { [weak self] in self?.onOpenInMainView?() }
        header.onClose = { [weak self] in self?.onClose?() }
        addSubview(header)
        return header
    }()
    private var hasSubagentHeader = false

    let titleLabel = LabelView("Side chat", font: DSFont.ui(12, weight: .medium))
    let addToChat = ButtonView("Add to chat", variant: .ghost, size: .xs)
    let delete = ButtonView(nil, icon: .trash2, variant: .ghost, size: .iconXs)
    let close = ButtonView(nil, icon: .x, variant: .ghost, size: .iconXs)
    private let deletedLabel = LabelView("This side chat was deleted.", font: DSFont.ui(12))
    private let border = CALayer()
    /// The side chat's own chat, an embedded thread panel the app builds.
    public var content: NSView? {
        didSet {
            guard content !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let content { addSubview(content, positioned: .below, relativeTo: nil) }
            needsLayout = true
        }
    }
    public private(set) var state = State()

    public init(threadId: ThreadId) {
        self.threadId = threadId
        super.init(frame: .zero)
        titleLabel.lineHeight = 16
        deletedLabel.lineHeight = 16
        deletedLabel.color = Themed.color(\.mutedForeground)
        deletedLabel.isHidden = true
        addToChat.action = { [weak self] in
            guard let self, self.state.canAddToChat else { return }
            self.onAddToChat?()
        }
        delete.action = { [weak self] in self?.onDelete?() }
        close.action = { [weak self] in self?.onClose?() }
        delete.setAccessibilityLabel("Delete side chat")
        close.setAccessibilityLabel("Close side chat")
        border.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(border)
        [titleLabel, addToChat, delete, close, deletedLabel].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Side chat")
        apply(state)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public func apply(_ state: State) {
        self.state = state
        titleLabel.text = state.title ?? (state.isSubagent ? "Subagent" : "Side chat")
        addToChat.isHidden = state.isSubagent
        delete.isHidden = state.isSubagent
        // A subagent draws `SubagentPaneHeader` over the side chat's own header parts.
        titleLabel.isHidden = state.isSubagent
        close.isHidden = state.isSubagent
        if state.isSubagent || hasSubagentHeader {
            hasSubagentHeader = true
            subagentHeader.isHidden = !state.isSubagent
            if state.isSubagent {
                subagentHeader.apply(state.subagent ?? .init(title: titleLabel.text, canGoBack: onBackToSubagents != nil))
            }
        }
        close.setAccessibilityLabel(state.isSubagent ? "Close" : "Close side chat")
        setAccessibilityLabel(state.isSubagent ? "Subagent" : "Side chat")
        deletedLabel.text = state.isSubagent ? "This thread is no longer available." : "This side chat was deleted."
        // `aria-disabled`: still hoverable with its tooltip, at 64% (button.tsx:9).
        addToChat.alphaValue = state.canAddToChat ? 1 : 0.64
        addToChat.setTooltip(state.canAddToChat ? "Adds this side chat to the main thread's next message." : "Available after the first message.")
        delete.isEnabled = state.canDelete && !state.deleting && !state.deleted
        deletedLabel.isHidden = !state.deleted
        content?.isHidden = state.deleted
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let h = Self.headerHeight
        // `pr-1`, `gap-1`, buttons centered in the 35pt above the border.
        var x = bounds.width - 4 - 24
        close.frame = NSRect(x: x, y: (h - 1 - 24) / 2, width: 24, height: 24)
        if !state.isSubagent {
            x -= 4 + 24
            delete.frame = NSRect(x: x, y: (h - 1 - 24) / 2, width: 24, height: 24)
            let bw = addToChat.intrinsicContentSize.width
            x -= 4 + bw
            addToChat.frame = NSRect(x: x, y: (h - 1 - 24) / 2, width: bw, height: 24)
        }
        titleLabel.frame = NSRect(x: 12, y: (h - 1 - 16) / 2, width: max(0, x - 4 - 12), height: 16)
        border.frame = CGRect(x: 0, y: h - 1, width: bounds.width, height: 1)
        border.isHidden = state.isSubagent
        if hasSubagentHeader { subagentHeader.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h) }
        deletedLabel.frame = NSRect(x: 12, y: h + 12, width: max(0, bounds.width - 24), height: 16)
        content?.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
    }

    public override func updateLayer() {
        border.backgroundColor = Themed.color(\.border).cgColor(in: self)
    }

    // MARK: Hover

    private var resignObserver: NSObjectProtocol?

    /// The pane leaves when its tab hides or another side chat takes the tab, under a still pointer; the header's
    /// buttons drop their hover and press with it, and again when the window loses focus.
    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow !== window else { return }
        clearHover()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = newWindow.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: $0, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clearHover() }
            }
        }
    }

    func clearHover() {
        let header = hasSubagentHeader ? [subagentHeader.back, subagentHeader.stop, subagentHeader.confirmStop,
                                          subagentHeader.openInMain, subagentHeader.close] : []
        for button in [addToChat, delete, close] + header where button.state.hovered || button.state.active {
            var state = button.state
            state.hovered = false
            state.active = false
            button.previewState(state)
        }
    }
}

/// A side chat tab's glyph (`SideChatTabIcon`, 6316 RightPanelTabs.tsx:848-875): the message-square icon, or the bot
/// for a subagent and for the Subagents tab (:786-799), with a static 6pt dot at its top right, muted while it runs
/// and `bg-info` while it waits on the user.
final class SideChatTabIcon: DSView {
    let state: SideChats.TabState?
    private let icon: IconView
    private let dot = CALayer()

    init(state: SideChats.TabState?, glyph: IconName = .messagesSquare) {
        self.state = state
        icon = IconView(name: glyph, size: 12, strokeColor: Themed.color(\.foreground))
        super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
        addSubview(icon)
        icon.frame = bounds
        dot.isHidden = state == nil
        dot.cornerRadius = 3
        dot.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        // `absolute -top-0.5 -right-0.5 size-1.5`.
        dot.frame = CGRect(x: 12 + 2 - 6, y: -2, width: 6, height: 6)
        layer?.addSublayer(dot)
        layer?.masksToBounds = false
        if let state { setAccessibilityLabel(state.rawValue) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        dot.backgroundColor = Themed.color(state == .running ? \.mutedForeground : \.info).cgColor(in: self)
    }
}
