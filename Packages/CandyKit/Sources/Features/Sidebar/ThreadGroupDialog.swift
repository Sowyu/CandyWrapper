import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `ThreadGroupDialog` (6316 web/components/ThreadGroupDialog.tsx:117-283): Add to group, Edit group and Ungroup
/// threads. The caller sends one `thread.group.set` per thread with what it gets back.
@MainActor
public enum ThreadGroupDialog {
    /// Add: a name field over the groups to join, filtered by the typed text, where a click joins at once. The button
    /// reads "Add to group" when the name matches an offered group (which it then reuses, never making a twin), else
    /// "Create group" with a new id. `done` gets the group, or nil on Cancel.
    @discardableResult
    public static func presentAdd(in window: NSWindow, groups: [ThreadGroup],
                                  done: @escaping @MainActor (ThreadGroup?) -> Void) -> ModalHost {
        let dialog = DialogView(title: "Add to group", message: nil)
        dialog.maxWidth = 448
        let body = ThreadGroupAddBody(groups: groups)
        dialog.panelContent = [body]
        let cancel = ButtonView("Cancel", variant: .outline)
        let submit = ButtonView("Create group")
        dialog.footerButtons = [cancel, submit]
        let host = ModalHost.present(dialog, in: window)
        var finished = false
        let finish: @MainActor (ThreadGroup?) -> Void = { [weak host] group in
            guard !finished else { return }
            finished = true
            host?.close()
            done(group)
        }
        host.onDismiss = { finish(nil) }
        dialog.onClose = { finish(nil) }
        cancel.action = { finish(nil) }
        let refresh: @MainActor () -> Void = { [weak body, weak submit, weak dialog] in
            guard let body else { return }
            submit?.title = body.match == nil ? "Create group" : "Add to group"
            submit?.isEnabled = ThreadGroup.name(body.field.text) != nil
            dialog?.needsLayout = true
        }
        let commit: @MainActor () -> Void = { [weak body] in
            guard let body, let group = body.result else { return }
            finish(group)
        }
        body.onChange = refresh
        body.onPick = { finish($0) }
        body.field.onSubmit = commit
        submit.action = commit
        refresh()
        DispatchQueue.main.async { [weak body] in _ = body?.field.becomeFirstResponder() }
        return host
    }

    /// Edit group: "Change the group's name, icon, and color.", the name and the project icon editor, then Save.
    @discardableResult
    public static func presentEdit(in window: NSWindow, group: ThreadGroup, memberCount: Int,
                                   done: @escaping @MainActor (ThreadGroup?) -> Void) -> ModalHost {
        let dialog = DialogView(title: "Edit group", message: "Change the group's name, icon, and color.")
        dialog.maxWidth = 544 // `sm:max-w-136`
        let field = InputView(placeholder: "Group name", text: group.name)
        let members = TextBlockView()
        members.text = memberCount == 1 ? "1 thread" : "\(memberCount) threads"
        let icon = ProjectIconPickerBody(current: group.icon, projectName: group.name)
        dialog.panelContent = [field, members, icon]
        let cancel = ButtonView("Cancel", variant: .outline)
        let save = ButtonView("Save")
        dialog.footerButtons = [cancel, save]
        let host = ModalHost.present(dialog, in: window)
        var finished = false
        let finish: @MainActor (ThreadGroup?) -> Void = { [weak host] group in
            guard !finished else { return }
            finished = true
            host?.close()
            done(group)
        }
        host.onDismiss = { finish(nil) }
        dialog.onClose = { finish(nil) }
        cancel.action = { finish(nil) }
        let commit: @MainActor () -> Void = { [weak field, weak icon] in
            guard let field, let name = ThreadGroup.name(field.text) else { return }
            finish(ThreadGroup(id: group.id, name: name, icon: icon?.choice ?? group.icon))
        }
        field.onChange = { [weak save] text in save?.isEnabled = ThreadGroup.name(text) != nil }
        field.onSubmit = commit
        icon.onChange = { [weak dialog] in dialog?.needsLayout = true }
        save.action = commit
        DispatchQueue.main.async { [weak field] in _ = field?.becomeFirstResponder() }
        return host
    }

    /// Ungroup threads: "Threads stay in their current lists." `done` is true on confirm.
    @discardableResult
    public static func presentDissolve(in window: NSWindow, done: @escaping @MainActor (Bool) -> Void) -> ModalHost {
        let dialog = DialogView(title: "Ungroup threads", message: "Threads stay in their current lists.")
        dialog.maxWidth = 448
        let cancel = ButtonView("Cancel", variant: .outline)
        let confirm = ButtonView("Ungroup threads")
        dialog.footerButtons = [cancel, confirm]
        let host = ModalHost.present(dialog, in: window)
        var finished = false
        let finish: @MainActor (Bool) -> Void = { [weak host] ok in
            guard !finished else { return }
            finished = true
            host?.close()
            done(ok)
        }
        host.onDismiss = { finish(false) }
        dialog.onClose = { finish(false) }
        cancel.action = { finish(false) }
        confirm.action = { finish(true) }
        return host
    }
}

/// Add to group's body: the name field, then the matching groups as rows (icon 16, name) that join on click.
final class ThreadGroupAddBody: DSView {
    let field = InputView(placeholder: "Group name")
    var onChange: (@MainActor () -> Void)?
    var onPick: (@MainActor (ThreadGroup) -> Void)?
    private let groups: [ThreadGroup]
    private var rows: [ThreadGroupPickRow] = []
    static let rowHeight: CGFloat = 32

    init(groups: [ThreadGroup]) {
        self.groups = groups
        super.init(frame: .zero)
        addSubview(field)
        field.onChange = { [weak self] _ in self?.rebuild(); self?.onChange?() }
        rebuild()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The offered group the typed name matches, ignoring case.
    var match: ThreadGroup? { ThreadGroups.match(field.text, in: groups) }

    /// The group to join: the matching one, or a new one under the typed name.
    var result: ThreadGroup? {
        if let match { return match }
        return ThreadGroup.name(field.text).map { ThreadGroup(id: ThreadGroup.newId(), name: $0) }
    }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        rows = ThreadGroups.filtered(groups, query: field.text).map { group in
            let row = ThreadGroupPickRow(group: group)
            row.action = { [weak self] in self?.onPick?(group) }
            addSubview(row)
            return row
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric,
               height: field.intrinsicContentSize.height + (rows.isEmpty ? 0 : 8 + CGFloat(rows.count) * Self.rowHeight))
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let fh = field.intrinsicContentSize.height
        field.frame = NSRect(x: 0, y: 0, width: w, height: fh)
        var y = fh + 8
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: w, height: Self.rowHeight)
            y += Self.rowHeight
        }
    }
}

/// One group to join: its icon and name, with the menu rows' hover fill.
final class ThreadGroupPickRow: ControlView {
    private let icon = ProjectMonogramView()
    private let name = LabelView("", font: DSFont.ui(14))
    let group: ThreadGroup

    init(group: ThreadGroup) {
        self.group = group
        super.init(frame: .zero)
        scalesWhenPressed = false
        name.text = group.name
        name.lineHeight = 20
        icon.projectTitle = group.name
        icon.source = ProjectIconSource.override(group.icon).map { ProjectIconSource(title: group.name, workspaceRoot: "", override: $0) }
        icon.isHidden = group.icon == nil
        addSubview(icon)
        addSubview(name)
        setAccessibilityLabel(group.name)
        restyle()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func stateDidChange(from old: State) {
        super.stateDidChange(from: old)
        restyle()
    }

    private func restyle() {
        wantsLayer = true
        layer?.cornerRadius = DesignGeometry.radius(6, in: self)
        layer?.backgroundColor = state.hovered ? Themed.color(\.accent).cgColor(in: self) : nil
        name.color = Themed.color(\.foreground)
    }

    override func layout() {
        super.layout()
        let mid = bounds.midY
        var x: CGFloat = 8
        if !icon.isHidden { icon.frame = NSRect(x: x, y: mid - 8, width: 16, height: 16); x += 16 + 8 }
        name.frame = NSRect(x: x, y: mid - 10, width: max(0, bounds.width - x - 8), height: 20)
    }
}
