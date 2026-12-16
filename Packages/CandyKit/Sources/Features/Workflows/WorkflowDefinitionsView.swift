import AppKit
import DesignSystem
import T3Protocol

/// The files that define a server's workflows (6316 components/workflows/WorkflowDefinitionEditor.tsx): the list of
/// them, or one in an editor. A file the folder does not have yet is a new one, which exists once it is saved. The
/// app's controller reads `workflows.getDefinition` and sends saves and deletes; this view holds the draft.
public final class WorkflowDefinitionsView: DSView {
    /// The last answer of `workflows.getDefinition`; it stays through a failed read or a dropped connection.
    public var files: WorkflowDefinitionFiles? { didSet { if files != oldValue { sync() } } }
    public var readError: String? { didSet { if readError != oldValue { sync() } } }
    /// The environment's name while it is not connected (`away`): the draft stays and nothing is sent.
    public var away: String? { didSet { if away != oldValue { sync() } } }
    /// `saveWorkflowDefinition.permissionAtom`: `orchestration:operate`. Without it the file is read-only.
    public var canChange = true { didSet { if canChange != oldValue { sync() } } }
    /// The open file, or nil for the list.
    public private(set) var file: String?

    /// Opens a file, or the list for nil. The page decides whether a draft may be left.
    public var onOpen: ((String?) -> Void)?
    public var onSave: ((_ name: String, _ source: String, _ done: @escaping @MainActor (Result<WorkflowDefinitionChangeResult, WorkflowDefinitionFailure>) -> Void) -> Void)?
    public var onDelete: ((_ name: String, _ done: @escaping @MainActor (Result<WorkflowDefinitionChangeResult, WorkflowDefinitionFailure>) -> Void) -> Void)?
    /// The open file's status, Delete and Save, which the page puts in its header.
    public var onActionsChange: (() -> Void)?

    private let between = WorkflowStackView()
    private let awayBanner = WorkflowBannerView()
    private let readProblems = WorkflowProblemListView()
    private let fileProblems = WorkflowProblemListView()
    private var list: WorkflowDefinitionListView?
    private(set) var editor: WorkflowDefinitionEditorView?
    private var empty: EmptyView?
    private let loading = LabelView("Loading the workflow files…", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
    /// What the last delete said, on the page it belongs to: the file, or the list once it is gone (:388-393).
    private var refusal: (at: String?, problems: [WorkflowDefinitionProblem], deleted: Bool)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        loading.lineHeight = 20
        for v in [awayBanner, readProblems, fileProblems] { between.addSubview(v) }
        for v in [between, loading] as [NSView] { addSubview(v) }
        sync()
    }

    /// The editor's actions for the header, while a file is open.
    public var actions: NSView? { editor?.actions }
    /// The open file has edits nobody saved.
    public var hasDraft: Bool { editor.map { $0.dirty && !$0.released } ?? false }

    /// Shows `file`, or the list. A new file name drops the editor and its draft, so the page asks first.
    public func show(file next: String?) {
        if next != file { refusal = nil }
        file = next
        if editor?.name != next {
            editor?.removeFromSuperview()
            editor?.actions.removeFromSuperview()
            editor = nil
        }
        sync()
    }

    private func sync() {
        empty?.removeFromSuperview()
        empty = nil
        loading.isHidden = true
        guard let files else {
            list?.isHidden = true
            editor?.isHidden = true
            between.isHidden = true
            if let away { showEmpty("\(away) is not connected", "Its workflows show again when it reconnects. Pick another environment to see its runs.") }
            else if let readError { showEmpty("Could not read the workflow files", readError) }
            else { loading.isHidden = false }
            needsLayout = true
            return
        }
        between.isHidden = false
        awayBanner.isHidden = away == nil
        awayBanner.text = away.map { "\($0) is not connected. What you write here stays, and saves once it is back." } ?? ""
        readProblems.isHidden = readError == nil || away != nil
        if let readError { readProblems.set(title: "Could not read the workflow files", problems: [.init(message: readError)]) }
        let refused = refusal.flatMap { $0.at == file ? $0 : nil }
        fileProblems.isHidden = files.problems.isEmpty && refused == nil
        if let refused {
            fileProblems.set(title: refused.deleted ? "Deleted, but what runs has not caught up yet." : "Not deleted. Nothing changed on the server.", problems: refused.problems)
        } else {
            fileProblems.set(title: "These files do not fit together. What ran before keeps running.", problems: files.problems)
        }
        if let file {
            list?.isHidden = true
            let shown = files.files.first { $0.name == file }
            if editor == nil {
                let e = WorkflowDefinitionEditorView(name: file, path: "\(files.directory)/\(file)", source: shown?.source ?? "",
                                                     revision: files.revision, onDisk: shown?.problems ?? [],
                                                     draft: shown == nil ? WorkflowDefinitions.newFile : nil)
                e.onSave = { [weak self] name, source, done in self?.onSave?(name, source, done) }
                e.onClose = { [weak self] in self?.onOpen?(nil) }
                e.onActionsChange = { [weak self] in self?.onActionsChange?() }
                addSubview(e)
                editor = e
                onActionsChange?()
            }
            editor?.isHidden = false
            editor?.offline = away != nil
            editor?.canSave = canChange
            editor?.onDelete = files.single || shown == nil ? nil : { [weak self] done in self?.removeFile(file, done) }
            editor?.update(source: shown?.source ?? "", revision: files.revision, onDisk: shown?.problems ?? [])
        } else {
            if list == nil {
                let l = WorkflowDefinitionListView()
                l.onOpen = { [weak self] name in self?.refusal = nil; self?.onOpen?(name) }
                addSubview(l)
                list = l
            }
            list?.isHidden = false
            list?.set(files, canChange: canChange)
        }
        needsLayout = true
    }

    /// `removeFile` (:411-438): ask, delete, and keep what the server said on the page it belongs to.
    private func removeFile(_ target: String, _ done: @escaping @MainActor (Bool) -> Void) {
        guard let window else { return done(false) }
        ConfirmCopy.present("Delete \(target)? The workflows it defines can no longer be started.", destructive: true, in: window) { [weak self] yes in
            guard yes, let self else { return done(false) }
            self.onDelete?(target) { [weak self] result in
                guard let self else { return done(false) }
                switch result {
                case .failure(let f):
                    if !f.interrupted { self.refusal = (target, [.init(message: f.message)], false) }
                    self.sync()
                    done(false)
                case .success(let r):
                    self.refusal = r.problems.isEmpty ? nil : (r.changed ? nil : target, r.problems, r.changed)
                    self.sync()
                    done(r.changed)
                }
            }
        }
    }

    private func showEmpty(_ title: String, _ message: String) {
        let e = EmptyView(title: title, message: message, icon: .workflow)
        addSubview(e)
        empty = e
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        loading.frame = NSRect(x: 24, y: 24, width: max(0, w - 48), height: 20)
        if let empty {
            if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { empty.frame = bounds } else {
                let size = empty.fittingSize
                empty.frame = NSRect(x: bounds.midX - min(size.width, w) / 2, y: bounds.midY - size.height / 2, width: min(size.width, w), height: size.height)
            }
        }
        let top = between.isHidden ? 0 : between.layoutRows(width: w)
        between.frame = NSRect(x: 0, y: 0, width: w, height: top)
        let rest = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
        list?.frame = rest
        editor?.frame = rest
    }
    public override var isFlipped: Bool { true }
}

/// A view that takes a chord before the app's shortcut table while focus is inside it, as an element's own
/// `onKeyDown` runs before T3's window-level keybindings.
@MainActor public protocol KeyClaimingView: NSView {
    /// Runs the chord when it is the view's own; false lets it go on to the app's shortcuts.
    func handleClaimedKey(_ event: NSEvent) -> Bool
}

public enum KeyClaims {
    /// Hands `event` to a view around the window's first responder that claims it. The app's key monitor calls
    /// this, so the chord works the same whether or not AppKit would offer it as a key equivalent.
    @MainActor public static func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
        var view = window?.firstResponder as? NSView
        while let v = view {
            if let c = v as? KeyClaimingView, c.handleClaimedKey(event) { return true }
            view = v.superview
        }
        return false
    }
}

/// Why a save or delete failed. `interrupted` is a request the app gave up on, which T3 does not report.
public struct WorkflowDefinitionFailure: Error, Sendable {
    public var message: String
    public var interrupted: Bool
    public init(message: String, interrupted: Bool = false) { self.message = message; self.interrupted = interrupted }
}

/// Rows stacked top to bottom, each as tall as it asks for at the width.
final class WorkflowStackView: DSView {
    override var isFlipped: Bool { true }
    func layoutRows(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for v in subviews where !v.isHidden {
            let h = (v as? WorkflowRow)?.height(forWidth: width) ?? v.fittingSize.height
            v.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h
        }
        return y
    }
}

@MainActor protocol WorkflowRow { func height(forWidth width: CGFloat) -> CGFloat }

/// `role="status"` strip: `border-b px-4 py-2 text-xs text-muted-foreground`.
final class WorkflowBannerView: DSView, WorkflowRow {
    private let label = TextBlockView()
    var text: String { get { label.text } set { label.text = newValue; needsLayout = true } }
    /// The stale draft's button (`size="xs" variant="outline"`), when the banner has one.
    var button: ButtonView? { didSet { oldValue?.removeFromSuperview(); if let button { addSubview(button) }; needsLayout = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = DSFont.ui(12)
        label.lineHeight = 16
        label.color = Themed.color(\.mutedForeground)
        addSubview(label)
        setAccessibilityRole(.group)
    }

    private var buttonWidth: CGFloat { button.map { ceil($0.fittingSize.width) + 12 } ?? 0 }
    func height(forWidth width: CGFloat) -> CGFloat { max(label.height(forWidth: max(0, width - 32 - buttonWidth)) + 16, button == nil ? 0 : 24 + 16) }

    override func layout() {
        super.layout()
        let tw = max(0, bounds.width - 32 - buttonWidth)
        let th = label.height(forWidth: tw)
        label.frame = NSRect(x: 16, y: ((bounds.height - th) / 2).rounded(), width: tw, height: th)
        if let button {
            let bw = ceil(button.fittingSize.width)
            button.frame = NSRect(x: bounds.width - 16 - bw, y: ((bounds.height - 24) / 2).rounded(), width: bw, height: 24)
        }
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        (ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// `ProblemList` (:61-88): `role="alert"`, `border-b bg-destructive/4 px-4 py-2 text-xs`, the title in
/// `font-medium text-destructive-foreground`, then each problem, its line first in mono.
final class WorkflowProblemListView: DSView, WorkflowRow {
    private let title = LabelView("", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.destructiveForeground))
    private var rows: [(line: LabelView?, text: TextBlockView)] = []
    /// `max-h-32` on the list: past that it scrolls in T3.
    // ponytail: past 128pt the list is cut, not scrolled; scroll it if servers report that many problems at once
    static let listCap: CGFloat = 128

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.lineHeight = 16
        addSubview(title)
        clipsToBounds = true
        setAccessibilityRole(.group)
    }

    func set(title t: String, problems: [WorkflowDefinitionProblem]) {
        title.text = t
        setAccessibilityLabel(t)
        rows.forEach { $0.line?.removeFromSuperview(); $0.text.removeFromSuperview() }
        rows = problems.map { p in
            let line = p.line.map { n -> LabelView in
                let l = LabelView("Line \(Int(n)):", font: DSFont.mono(12), color: Themed.color(\.foreground))
                l.lineHeight = 16
                return l
            }
            let text = TextBlockView()
            text.font = DSFont.ui(12)
            text.lineHeight = 16
            text.color = Themed.color(\.mutedForeground)
            text.text = p.message
            if let line { addSubview(line) }
            addSubview(text)
            return (line, text)
        }
        needsLayout = true
    }

    private func frames(width: CGFloat) -> (rows: [(NSRect?, NSRect)], height: CGFloat) {
        var y: CGFloat = 8 + 16 + 4
        var out: [(NSRect?, NSRect)] = []
        for (i, r) in rows.enumerated() {
            if i > 0 { y += 4 }
            var x: CGFloat = 16
            var lineRect: NSRect?
            if let line = r.line {
                let lw = ceil(line.textWidth) + 4
                lineRect = NSRect(x: x, y: y, width: lw, height: 16)
                x += lw
            }
            let tw = max(0, width - 16 - x)
            let th = r.text.height(forWidth: tw)
            out.append((lineRect, NSRect(x: x, y: y, width: tw, height: th)))
            y += th
        }
        let listTop: CGFloat = 8 + 16 + 4
        return (out, min(y, listTop + Self.listCap) + 8)
    }

    func height(forWidth width: CGFloat) -> CGFloat { frames(width: width).height }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 16, y: 8, width: max(0, bounds.width - 32), height: 16)
        for (r, f) in zip(rows, frames(width: bounds.width).rows) {
            if let lf = f.0 { r.line?.frame = lf }
            r.text.frame = f.1
        }
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        (redesign ? RedesignTokens.Card.fill : Themed.color(\.destructive, 0.04)).setFill()
        bounds.fill()
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: The list

/// The list (:520-590): `max-w-3xl space-y-3 p-6`, the folder line with New file, then the files in a bordered list.
final class WorkflowDefinitionListView: DSView {
    var onOpen: ((String) -> Void)?
    private let scroll = NSScrollView()
    private let document = WorkflowsDocument()
    private let intro = TextBlockView()
    private let newFile = ButtonView("New file", icon: .plus, variant: .outline, size: .sm)
    private let nameField = InputView(placeholder: "release.ts", size: .sm)
    private let create = ButtonView("Create", variant: .outline, size: .sm)
    private let emptyNote = TextBlockView()
    private var rows: [WorkflowDefinitionFileRow] = []
    private let frame_ = WorkflowListFrame()
    private var naming = false { didSet { syncNaming() } }
    private var showsNew = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.documentView = document
        scroll.useT3Scrollbars(.native, vertical: true, horizontal: false)
        scroll.drawsBackground = false
        addSubview(scroll)
        intro.font = DSFont.ui(12)
        intro.lineHeight = 16
        intro.color = Themed.color(\.mutedForeground)
        emptyNote.font = DSFont.ui(14)
        emptyNote.lineHeight = 20
        emptyNote.alignment = .center
        emptyNote.color = Themed.color(\.mutedForeground)
        emptyNote.text = "No workflows yet. Make the first file here, or ask an agent to write one in that folder."
        nameField.setAccessibilityLabel("File name")
        for v in [intro, newFile, nameField, create, frame_, emptyNote] as [NSView] { document.addSubview(v) }
        newFile.action = { [weak self] in self?.naming = true }
        create.action = { [weak self] in self?.begin() }
        nameField.onSubmit = { [weak self] in self?.begin() }
        nameField.onCommand = { [weak self] sel in
            guard sel == #selector(NSResponder.cancelOperation(_:)) else { return false }
            self?.naming = false
            return true
        }
        syncNaming()
    }

    private func begin() {
        guard let name = WorkflowDefinitions.fileName(nameField.text) else { return }
        naming = false
        onOpen?(name)
    }

    private func syncNaming() {
        newFile.isHidden = !showsNew || naming
        nameField.isHidden = !showsNew || !naming
        create.isHidden = nameField.isHidden
        if naming {
            nameField.text = ""
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self.nameField)
            }
        }
        needsLayout = true
    }

    func set(_ files: WorkflowDefinitionFiles, canChange: Bool) {
        intro.text = "Every file in \(files.directory) defines workflows. A change to one is picked up without a restart."
        showsNew = !files.single && canChange
        if !showsNew { naming = false } else { syncNaming() }
        rows.forEach { $0.removeFromSuperview() }
        rows = files.files.map { f in
            let r = WorkflowDefinitionFileRow(f)
            r.onClick = { [weak self] in self?.onOpen?(f.name) }
            frame_.addSubview(r)
            return r
        }
        frame_.isHidden = rows.isEmpty
        emptyNote.isHidden = !rows.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        // `mx-auto max-w-3xl p-4 sm:p-6`.
        let cw = min(768, bounds.width) - 48
        let x = ((bounds.width - min(768, bounds.width)) / 2).rounded() + 24
        var y: CGFloat = 24
        var right = x + cw
        let control = !newFile.isHidden ? newFile as NSView : !nameField.isHidden ? nameField : nil
        if control != nil {
            if !newFile.isHidden {
                let bw = ceil(newFile.fittingSize.width)
                newFile.frame = NSRect(x: right - bw, y: y, width: bw, height: 28)
                right -= bw + 12
            } else {
                let cwid = ceil(create.fittingSize.width)
                create.frame = NSRect(x: right - cwid, y: y, width: cwid, height: 28)
                nameField.frame = NSRect(x: right - cwid - 4 - 180, y: y, width: 180, height: 28)
                right -= cwid + 4 + 180 + 12
            }
        }
        let ih = intro.height(forWidth: max(0, right - x))
        intro.frame = NSRect(x: x, y: y, width: max(0, right - x), height: ih)
        y += max(ih, control == nil ? 0 : 28) + 12
        if rows.isEmpty {
            let eh = emptyNote.height(forWidth: max(0, cw - 48)) + 48
            emptyNote.frame = NSRect(x: x + 24, y: y + 24, width: max(0, cw - 48), height: eh - 48)
            frame_.frame = NSRect(x: x, y: y, width: cw, height: eh)
            frame_.dashed = true
            y += eh
        } else {
            var ry: CGFloat = 1
            for r in rows {
                r.frame = NSRect(x: 1, y: ry, width: cw - 2, height: WorkflowDefinitionFileRow.height)
                ry += WorkflowDefinitionFileRow.height + 1
            }
            frame_.dashed = false
            frame_.frame = NSRect(x: x, y: y, width: cw, height: ry)
            y += ry
        }
        frame_.isHidden = false
        document.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(scroll.contentSize.height, y + 24))
    }
    override var isFlipped: Bool { true }
}

/// The list's `rounded-lg border divide-y`, or the empty note's `border-dashed`.
final class WorkflowListFrame: DSView {
    var dashed = false { didSet { if dashed != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let r = redesign ? RedesignTokens.Card.radius : DesignGeometry.radius(8, in: self)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: r, yRadius: r)
        if redesign && !dashed { RedesignTokens.Card.fill.setFill(); path.fill() }
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setStroke()
        path.lineWidth = 1
        if dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
        path.stroke()
        guard !dashed else { return }
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        let rows = subviews.map(\.frame).sorted { $0.minY < $1.minY }
        for f in rows.dropLast() { NSRect(x: 0, y: f.maxY, width: bounds.width, height: 1).fill(using: .sourceOver) }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// One file (:556-584): `px-3 py-2.5 gap-3`, the icon, the name in mono over its workflows, "Does not load" when the
/// file has problems; `hover:bg-accent/50`.
final class WorkflowDefinitionFileRow: DSView {
    static let height: CGFloat = 10 + 20 + 16 + 10
    var onClick: (() -> Void)?
    private let icon = IconView(name: .fileCode2, size: 16, strokeColor: Themed.color(\.mutedForeground))
    private let name = LabelView("", font: DSFont.mono(14))
    private let sub = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let broken = LabelView("Does not load", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.destructiveForeground))
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    init(_ file: WorkflowDefinitionFile) {
        super.init(frame: .zero)
        name.text = file.name
        name.lineHeight = 20
        sub.text = WorkflowDefinitions.workflowsLine(file)
        sub.lineHeight = 16
        broken.lineHeight = 16
        broken.isHidden = file.problems.isEmpty
        for v in [icon, name, sub, broken] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(file.name)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 12, y: (bounds.height - 16) / 2, width: 16, height: 16)
        var right = bounds.width - 12
        if !broken.isHidden {
            let bw = ceil(broken.textWidth) + 1
            broken.frame = NSRect(x: right - bw, y: (bounds.height - 16) / 2, width: bw, height: 16)
            right -= bw + 12
        }
        let x: CGFloat = 12 + 16 + 12
        name.frame = NSRect(x: x, y: 10, width: max(0, right - x), height: 20)
        sub.frame = NSRect(x: x, y: 30, width: max(0, right - x), height: 16)
    }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        let dark = effectiveAppearance.isDark
        if ThemeRuntime.isDither(dark: dark) {
            RedesignTokens.State.fill(RedesignTokens.State.hover, dark: dark).setFill()
            let r = RedesignTokens.Radius.control
            NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: r, yRadius: r).fill()
        } else {
            Themed.color(\.accent, 0.5).setFill()
            bounds.fill()
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: The editor

/// `Surface` (:90-355): one file in the code view, with what the server said about it. A draft survives a change on
/// disk: the person is told and picks (`diskChange`), and leaving with it asks first (the page's `leave`).
final class WorkflowDefinitionEditorView: DSView, KeyClaimingView {
    let name: String
    private let path: String
    let code = CodeFileView()
    let actions = WorkflowFileActionsView()
    private let staleBanner = WorkflowBannerView()
    private let onDiskProblems = WorkflowProblemListView()
    private let saveProblems = WorkflowProblemListView()
    private let failureList = WorkflowProblemListView()
    private let banners = WorkflowStackView()
    private let codeGround = WorkflowCodeGround()

    var onSave: ((_ name: String, _ source: String, _ done: @escaping @MainActor (Result<WorkflowDefinitionChangeResult, WorkflowDefinitionFailure>) -> Void) -> Void)?
    /// Takes the file away, saying whether it went. Nil where that cannot be done.
    var onDelete: ((@escaping @MainActor (Bool) -> Void) -> Void)? { didSet { syncActions() } }
    var onClose: (() -> Void)?
    var onActionsChange: (() -> Void)?
    var offline = false { didSet { if offline != oldValue { syncActions() } } }
    var canSave = true { didSet { if canSave != oldValue { syncActions() } } }

    /// What the draft started from; the file on disk moving past it is someone else's edit.
    private var baseline: String
    /// The file on disk as last taken note of.
    private var source: String
    private var seen: String
    private var stale: WorkflowDefinitions.Stale?
    private var staleCount = 0
    private var edited: String?
    private var problems: [WorkflowDefinitionProblem] = []
    /// The last save wrote the file, so its problems say why it does not run, not why it was refused.
    private var written = false
    private var failure: String?
    /// The text a save in flight is writing, so its own echo from disk is told from a real change.
    private var savingText: String?
    private var savedOnce = false
    private var deleting = false
    private var onDisk: [WorkflowDefinitionProblem]
    private var seenRevision: Double
    /// Set once the file is deleted, so leaving it does not ask about a draft of a file that is gone.
    private(set) var released = false

    var dirty: Bool { edited.map { WorkflowDefinitions.normalized($0) != WorkflowDefinitions.normalized(baseline) } ?? false }

    init(name: String, path: String, source: String, revision: Double, onDisk: [WorkflowDefinitionProblem], draft: String?) {
        self.name = name
        self.path = path
        self.baseline = source
        self.source = source
        self.seen = source
        self.onDisk = onDisk
        self.seenRevision = revision
        self.edited = draft
        super.init(frame: .zero)
        // pierre `overflow: "scroll"`: long lines scroll sideways.
        code.wrap = false
        code.setText(draft ?? source, path: name)
        code.onChange = { [weak self] text in self?.edit(text) }
        staleBanner.text = "The file changed on disk while you were editing. Saving replaces that change."
        let load = ButtonView("Load the file and drop my changes", variant: .outline, size: .xs)
        load.action = { [weak self] in self?.adopt() }
        staleBanner.button = load
        for v in [staleBanner, onDiskProblems, saveProblems, failureList] { banners.addSubview(v) }
        for v in [codeGround, code, banners] as [NSView] { addSubview(v) }
        actions.save.action = { [weak self] in self?.saveNow() }
        actions.delete.action = { [weak self] in self?.deleteNow() }
        sync()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// A new answer from the server about this file.
    func update(source next: String, revision: Double, onDisk next2: [WorkflowDefinitionProblem]) {
        source = next
        onDisk = next2
        if next != seen {
            seen = next
            switch WorkflowDefinitions.diskChange(source: next, baseline: baseline, dirty: dirty, saving: savingText) {
            case .stale: staleCount += 1; stale = .init(source: next, id: staleCount)
            case .settle: stale = nil
            case .follow: adopt()
            case .ignore: break
            }
        }
        // Why a saved file did not run is old news once the server loads it cleanly.
        if revision != seenRevision {
            seenRevision = revision
            if written && onDisk.isEmpty { problems = [] }
        }
        sync()
    }

    private func edit(_ text: String) {
        // Undoing every edit over a change on disk leaves nothing of the person's own: take up the file as it is.
        if stale != nil, savingText == nil, WorkflowDefinitions.normalized(text) == WorkflowDefinitions.normalized(baseline) { adopt(); return }
        edited = text
        syncActions()
    }

    private func adopt() {
        baseline = source
        code.setText(source, path: name)
        edited = nil
        problems = []
        failure = nil
        savedOnce = false
        stale = nil
        sync()
    }

    func saveNow() {
        guard dirty, savingText == nil, !deleting, !offline, canSave, let edited else { return }
        // Saving over a change on disk that was already shown is a choice; one that lands while this save is out
        // is not, and stays shown.
        let overwrote = stale
        savingText = edited
        failure = nil
        syncActions()
        onSave?(name, edited) { [weak self] result in
            guard let self else { return }
            self.savingText = nil
            switch result {
            case .failure(let f):
                if !f.interrupted { self.failure = f.message }
            case .success(let r):
                self.problems = r.problems
                self.written = r.changed
                if r.changed {
                    self.baseline = edited
                    self.stale = WorkflowDefinitions.staleAfterSave(self.stale, overwrote: overwrote)
                    self.savedOnce = true
                }
            }
            self.sync()
        }
    }

    private func deleteNow() {
        guard let onDelete, !deleting, savingText == nil else { return }
        // Busy from the dialog on, so a save cannot slip in while it asks.
        deleting = true
        syncActions()
        onDelete { [weak self] gone in
            guard let self else { return }
            self.deleting = false
            self.syncActions()
            guard gone, self.superview != nil else { return }
            self.released = true
            self.onClose?()
        }
    }

    private func sync() {
        staleBanner.isHidden = stale == nil
        staleBanner.button?.isEnabled = savingText == nil
        onDiskProblems.isHidden = onDisk.isEmpty || !problems.isEmpty
        onDiskProblems.set(title: "The file on disk does not load. The last version that did keeps running.", problems: onDisk)
        saveProblems.isHidden = problems.isEmpty
        saveProblems.set(title: written ? "Saved, but it does not run yet." : "Not saved. Nothing changed on the server.", problems: problems)
        failureList.isHidden = failure == nil
        if let failure { failureList.set(title: "Could not save", problems: [.init(message: failure)]) }
        syncActions()
        needsLayout = true
    }

    private func syncActions() {
        // A draft stays editable while the permission is briefly unknown, so it is not lost.
        code.isEditable = canSave || dirty
        let status = WorkflowDefinitions.status(offline: offline, saving: savingText != nil, dirty: dirty, savedOnce: savedOnce,
                                                problems: problems.count, onDisk: onDisk.count, failed: failure != nil)
        actions.set(status: canSave || offline ? status : "Read-only",
                     canSave: canSave, canDelete: canSave && onDelete != nil,
                     saveEnabled: dirty && savingText == nil && !deleting && !offline,
                     deleteEnabled: savingText == nil && !deleting && !offline)
        onActionsChange?()
    }

    /// Plain Cmd+S saves (`isSaveChord`, logic.ts:28-37); another modifier makes it a different shortcut.
    static func isSaveChord(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "s"
    }

    /// The app's shortcut table binds Mod+S to `composer.stash`; with focus in the file, the editor's
    /// `onKeyDown` gets the chord first (WorkflowDefinitionEditor.tsx:236-241).
    public func handleClaimedKey(_ event: NSEvent) -> Bool {
        guard Self.isSaveChord(event) else { return false }
        if !event.isARepeat { saveNow() }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isSaveChord(event), let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
            return handleClaimedKey(event)
        }
        return super.performKeyEquivalent(with: event)
    }

    override func layout() {
        super.layout()
        let top = banners.layoutRows(width: bounds.width)
        banners.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        let rest = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        codeGround.frame = rest
        code.frame = rest
    }
    override var isFlipped: Bool { true }
}

/// Under the code: nothing in the default themes, where the page's background shows; Redesign's card fill, so the
/// text never sits on the art.
final class WorkflowCodeGround: DSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard ThemeRuntime.isDither(dark: effectiveAppearance.isDark) else { return }
        RedesignTokens.Card.fill.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// The file's status, Delete and Save (:311-340), portaled into the page header: `gap-2`, the status
/// `text-xs text-muted-foreground`, Delete `size="sm" variant="ghost"`, Save `size="sm"`.
public final class WorkflowFileActionsView: DSView {
    let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    let delete = ButtonView("Delete", variant: .ghost, size: .sm)
    let save = ButtonView("Save", variant: .default, size: .sm)
    /// Redesign's band: 24pt controls in a pill, Delete as a ghost and Save as the accent button.
    var band = false {
        didSet {
            guard band != oldValue else { return }
            delete.size = band ? .xs : .sm
            save.size = band ? .xs : .sm
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }
    private var controlHeight: CGFloat { band ? 24 : 28 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        status.lineHeight = 16
        status.setAccessibilityRole(.staticText)
        for v in [status, delete, save] as [NSView] { addSubview(v) }
    }

    func set(status text: String?, canSave: Bool, canDelete: Bool, saveEnabled: Bool, deleteEnabled: Bool) {
        status.text = text ?? ""
        status.isHidden = text == nil
        save.isHidden = !canSave
        delete.isHidden = !canDelete
        save.isEnabled = saveEnabled
        delete.isEnabled = deleteEnabled
        invalidateIntrinsicContentSize()
        needsLayout = true
        superview?.needsLayout = true
    }

    private var parts: [(NSView, CGFloat)] {
        var out: [(NSView, CGFloat)] = []
        if !status.isHidden { out.append((status, ceil(status.textWidth) + 1)) }
        if !delete.isHidden { out.append((delete, ceil(delete.fittingSize.width))) }
        if !save.isHidden { out.append((save, ceil(save.fittingSize.width))) }
        return out
    }

    public override var intrinsicContentSize: NSSize {
        let p = parts
        return NSSize(width: p.reduce(0) { $0 + $1.1 } + CGFloat(max(0, p.count - 1)) * 8, height: controlHeight)
    }

    public override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (v, w) in parts {
            let h: CGFloat = v === status ? 16 : controlHeight
            v.frame = NSRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
            x += w + 8
        }
    }
    public override var isFlipped: Bool { true }
}
