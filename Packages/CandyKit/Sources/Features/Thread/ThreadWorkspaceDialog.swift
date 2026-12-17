import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `ThreadWorkspaceDialog` (6316 web/components/chat/ThreadWorkspaceDialog.tsx:85-296): "Move thread to project", or
/// "Continue without project" in scratch mode. A search over the machine's projects, the current folder, the projects
/// as bordered radio cards with No project last, then Cancel and Move thread. The owner sends the move and calls
/// `finish(error:)`; a failure stays in the dialog.
public final class ThreadWorkspaceDialog: DialogView {
    public enum Mode: Sendable { case project, scratch }

    /// Send the move. The dialog shows "Saving…" until the owner calls `finish(error:)`.
    public var onMove: (@MainActor (ThreadWorkspaceMove.Destination) -> Void)?
    public var onCancel: (@MainActor () -> Void)?

    private let mode: Mode
    private let projects: [ProjectShell]
    private let thread: ThreadShell
    private let scratchRoot: String?
    private let currentIsScratch: Bool
    private let search = InputGroupView(placeholder: "Search projects", leading: .icon(.search))
    private let body = Body()
    private let cancel = ButtonView("Cancel", variant: .outline)
    private let submit: ButtonView
    private var query = ""
    private var selection: Selection?
    private(set) var pending = false

    enum Selection: Equatable { case project(ProjectId), scratch }

    /// `projects` are the thread's machine's projects; `preselected` comes from a drop on a project folder.
    public init(mode: Mode, thread: ThreadShell, projects: [ProjectShell], scratchRoot: String?, preselected: ProjectId? = nil) {
        self.mode = mode
        self.thread = thread
        self.projects = projects
        self.scratchRoot = scratchRoot
        let current = projects.first { $0.id == thread.projectId }
        currentIsScratch = current.map { ThreadWorkspaceMove.isScratch($0, scratchRoot: scratchRoot) } ?? false
        submit = ButtonView(mode == .scratch ? "Continue" : "Move thread")
        selection = preselected.map { .project($0) }
        super.init(title: mode == .scratch ? "Continue without project" : "Move thread to project",
                   message: mode == .scratch
                       ? "This thread will continue in an empty folder. Its conversation stays here."
                       : "The conversation stays with the thread. Files stay in their current folder.")
        maxWidth = 512
        if mode == .project {
            search.input.setAccessibilityLabel("Search projects")
            search.input.onChange = { [weak self] text in self?.query = text; self?.sync() }
            // Escape clears a typed search before it closes the dialog (#52815).
            search.input.escapeClears = true
            headerContent = search
            body.source = thread.worktreePath ?? current?.workspaceRoot
        }
        panelContent = [body]
        footerButtons = [cancel, submit]
        cancel.action = { [weak self] in self?.close() }
        submit.action = { [weak self] in self?.send() }
        onClose = { [weak self] in self?.close() }
        body.onPick = { [weak self] picked in self?.selection = picked; self?.sync() }
        sync()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The search field takes focus when the dialog opens (`initialFocus`).
    public func focusSearch() { if mode == .project { _ = window?.makeFirstResponder(search.input) } }

    /// The move finished: nil closes nothing here (the owner closes on success), a message shows under the list.
    public func finish(error: String?) {
        pending = false
        body.error = error
        sync()
    }

    var visible: [ProjectShell] { ThreadWorkspaceMove.destinations(projects, thread: thread, scratchRoot: scratchRoot, query: query) }
    var showsScratch: Bool { ThreadWorkspaceMove.offersScratch(currentIsScratch: currentIsScratch, query: query) }

    /// `target`: scratch mode always moves to No project; otherwise the picked card while it is still listed.
    var target: ThreadWorkspaceMove.Destination? {
        if mode == .scratch || (showsScratch && selection == .scratch) { return .scratch }
        if case .project(let id) = selection, visible.contains(where: { $0.id == id }) { return .project(id) }
        return nil
    }

    private func send() {
        guard let target, !pending else { return }
        pending = true
        body.error = nil
        sync()
        onMove?(target)
    }

    private func close() {
        guard !pending else { return }
        onCancel?()
    }

    private func sync() {
        if mode == .project {
            body.show(projects: visible, scratch: showsScratch, selected: target == nil ? nil : selection)
        }
        submit.title = pending ? "Saving…" : mode == .scratch ? "Continue" : "Move thread"
        submit.isEnabled = !pending && target != nil
        cancel.isEnabled = !pending
        search.input.isEnabled = !pending
        body.isEnabled = !pending
        showsCloseButton = !pending
        body.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// The form (`space-y-4`): Current folder, the radio cards or "No matching projects.", and the error.
    final class Body: DSView {
        var source: String? { didSet { sourceText.text = source ?? ""; needsLayout = true } }
        var error: String? { didSet { errorText.text = error ?? ""; errorText.isHidden = error == nil; invalidateIntrinsicContentSize() } }
        var isEnabled = true { didSet { cards.forEach { $0.radio.isEnabled = isEnabled } } }
        var onPick: ((Selection) -> Void)?

        private let sourceTitle = TextBlockView("Current folder", font: DSFont.ui(14, weight: .medium), lineHeight: 20, color: Themed.color(\.foreground))
        private let sourceText = TextBlockView("", font: DSFont.mono(12), lineHeight: 16, color: Themed.color(\.mutedForeground))
        private let empty = TextBlockView("No matching projects.", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.mutedForeground))
        private let errorText = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.destructive))
        private var group: RadioGroupView?
        private(set) var cards: [Card] = []
        private var picks: [Selection] = []
        private var shown: [Selection] = []

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            errorText.isHidden = true
            empty.isHidden = true
            for v in [sourceTitle, sourceText, empty, errorText] { addSubview(v) }
        }

        func show(projects: [ProjectShell], scratch: Bool, selected: Selection?) {
            let next = projects.map { Selection.project($0.id) } + (scratch ? [.scratch] : [])
            if next != shown {
                shown = next
                group?.removeFromSuperview()
                group = nil
                cards = projects.map { Card(title: $0.title, path: $0.workspaceRoot) } + (scratch ? [Card(title: "No project", path: nil)] : [])
                picks = next
                if !cards.isEmpty {
                    let g = RadioGroupView(radios: cards.map(\.radio), rows: cards)
                    g.setAccessibilityLabel("Destination project")
                    g.onChange = { [weak self] i in guard let self, self.picks.indices.contains(i) else { return }; self.onPick?(self.picks[i]) }
                    addSubview(g)
                    group = g
                }
                cards.forEach { $0.radio.isEnabled = isEnabled }
                empty.isHidden = !cards.isEmpty
            }
            group?.selectedIndex = selected.flatMap { s in picks.firstIndex(of: s) }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        private var width: CGFloat { max(1, bounds.width) }

        private var parts: [(NSView, CGFloat)] {
            var out: [(NSView, CGFloat)] = []
            for card in cards { card.fullWidth = width }
            if source != nil {
                out.append((sourceTitle, 20 + 4 + sourceText.height(forWidth: width)))
            }
            if let group { out.append((group, group.intrinsicContentSize.height)) }
            if !empty.isHidden, source != nil || group == nil { out.append((empty, 20)) }
            if !errorText.isHidden { out.append((errorText, errorText.height(forWidth: width))) }
            return out
        }

        override var intrinsicContentSize: NSSize {
            let p = parts
            return NSSize(width: NSView.noIntrinsicMetric, height: p.map(\.1).reduce(0, +) + CGFloat(max(0, p.count - 1)) * 16)
        }

        override func layout() {
            super.layout()
            sourceTitle.isHidden = source == nil
            sourceText.isHidden = source == nil
            var y: CGFloat = 0
            for (view, height) in parts {
                if view === sourceTitle {
                    sourceTitle.frame = NSRect(x: 0, y: y, width: width, height: 20)
                    sourceText.frame = NSRect(x: 0, y: y + 24, width: width, height: height - 24)
                } else {
                    view.frame = NSRect(x: 0, y: y, width: width, height: height)
                }
                y += height + 16
            }
        }
    }

    /// `<label class="flex items-center gap-3 rounded-lg border border-border p-3">`: the radio, the title in
    /// `text-sm font-medium` and the folder in `font-mono text-xs text-muted-foreground`.
    final class Card: DSView {
        let radio = RadioView()
        private let title: LabelView
        private let path: TextBlockView?
        private let decoration = BoxDecorationLayer()

        init(title: String, path: String?) {
            self.title = LabelView(title, font: DSFont.ui(14, weight: .medium))
            self.title.lineHeight = 20
            self.title.truncates = true
            self.path = path.map { TextBlockView($0, font: DSFont.mono(12), lineHeight: 16, color: Themed.color(\.mutedForeground)) }
            super.init(frame: .zero)
            wantsLayer = true
            decoration.host = self
            var box = BoxStyle()
            box.radius = 8
            box.border = Themed.color(\.border)
            decoration.boxStyle = box
            layer?.addSublayer(decoration)
            addSubview(radio)
            addSubview(self.title)
            self.path.map(addSubview)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// The whole card picks it, as T3's `<label>` around the radio does.
        override func mouseDown(with event: NSEvent) { if radio.isEnabled { radio.performAction() } }

        private var textWidth: CGFloat { max(1, bounds.width - 12 - 16 - 12 - 12) }

        func height(forWidth w: CGFloat) -> CGFloat {
            let tw = max(1, w - 52)
            return 12 + 20 + (path?.height(forWidth: tw) ?? 0) + 12
        }

        /// The panel's width; RadioGroupView lays rows out at their intrinsic size, and a card spans the panel.
        var fullWidth: CGFloat = 464 { didSet { if fullWidth != oldValue { invalidateIntrinsicContentSize() } } }

        override var intrinsicContentSize: NSSize {
            NSSize(width: fullWidth, height: height(forWidth: fullWidth))
        }

        override func layout() {
            super.layout()
            decoration.layout(boxSize: bounds.size)
            let ph = path?.height(forWidth: textWidth) ?? 0
            radio.frame = NSRect(x: 12, y: (bounds.height - 16) / 2, width: 16, height: 16)
            title.frame = NSRect(x: 40, y: 12, width: textWidth, height: 20)
            path?.frame = NSRect(x: 40, y: 12 + 20, width: textWidth, height: ph)
        }
    }
}
