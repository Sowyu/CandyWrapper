import AppKit
import DesignSystem
import T3Protocol

/// Adding, editing and importing an environment's MCP servers (6316 web/components/settings/McpServerDialog.tsx).
/// Secrets go only into the server's own fields: a saved one comes back redacted and goes back as `valueRedacted`.
@MainActor
final class McpServerDialog: DialogView {
    enum Mode {
        case add
        case edit(name: String, config: McpServerConfig)
        case importing(name: String, server: AgentMcpServer)
    }

    let mode: Mode
    let form: McpServerFormView
    private let cancel = ButtonView("Cancel", variant: .outline)
    private let submitButton: ButtonView
    /// The other servers' names.
    private var taken: Set<String>
    private var saving = false { didSet { render() } }
    /// Another client removed the server while this was open; saving would add it back.
    private(set) var removed = false
    /// Saves: (name, config, previous transport) → nil or a failure message.
    var save: ((_ name: String, _ config: McpServerConfig, _ previous: McpServerTransport?) async -> String?)?
    var onSaved: ((_ name: String, _ config: McpServerConfig) -> Void)?
    var onCancel: (() -> Void)?

    init(mode: Mode, names: Set<String>) {
        self.mode = mode
        switch mode {
        case .add:
            form = McpServerFormView(draft: McpServerForm.draft(name: "", transport: nil), canPickKind: true, editingName: false)
            submitButton = ButtonView("Add server")
            taken = names
        case let .edit(name, config):
            form = McpServerFormView(draft: McpServerForm.draft(name: name, transport: config.transport), canPickKind: false, editingName: true)
            submitButton = ButtonView("Save")
            taken = names.subtracting([name])
        case let .importing(name, server):
            form = McpServerFormView(draft: McpServerForm.draft(name: name, transport: server.transport), canPickKind: false, editingName: false)
            form.dropped = server.dropped
            submitButton = ButtonView("Add server")
            taken = names
        }
        let title: String, message: String
        switch mode {
        case .add: title = "Add an MCP server"; message = "Every agent in this environment gets it."
        case let .edit(name, _): title = "Edit \(name)"; message = "Every agent in this environment gets it."
        case let .importing(name, _): title = "Add \(name) to T3 Code"; message = "Every agent gets it from T3 Code. The agent's own config stays as it is."
        }
        super.init(title: title, message: message)
        maxWidth = 576 // `max-w-xl`
        panelContent = [form]
        footerButtons = [cancel, submitButton]
        cancel.action = { [weak self] in self?.onCancel?() }
        submitButton.action = { [weak self] in self?.submit() }
        form.onHeightChange = { [weak self] in
            guard let self else { return }
            invalidateIntrinsicContentSize(); needsLayout = true; superview?.needsLayout = true
        }
        form.taken = taken
        form.rebuild()
    }

    @available(*, unavailable) required public init?(coder: NSCoder) { fatalError() }

    /// The environment's names changed: an edited server that's gone stays gone, so a new one of that name is never overwritten.
    func namesChanged(_ names: Set<String>) {
        if case let .edit(name, _) = mode, !names.contains(name), !removed {
            removed = true
            form.removed = true
            render()
        }
    }

    private func render() {
        submitButton.isEnabled = !saving && !removed
        cancel.isEnabled = true
    }

    func submit() {
        form.attempted = true
        form.refreshProblems()
        guard !removed, McpServerForm.problem(form.draft, taken: taken) == nil, !saving, let save else { return }
        let name = form.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var previous: McpServerConfig?
        if case let .edit(_, config) = mode { previous = config }
        var config = McpServerForm.config(form.draft, previous: previous)
        // An import is off only when every agent that names it has it switched off (6360 McpServerDialog.tsx:136, #58014).
        if case let .importing(_, server) = mode { config.enabled = server.sources.contains { !$0.disabled } }
        saving = true
        form.failure = nil
        Task { [weak self] in
            let failure = await save(name, config, previous?.transport)
            guard let self else { return }
            saving = false
            if let failure { form.failure = failure; return }
            onSaved?(name, config)
        }
    }
}

/// The dialog's `form className="grid gap-4"`: fields stack top down with 16pt between them.
@MainActor
final class McpServerFormView: DSView {
    private(set) var draft: McpServerForm.Draft
    let canPickKind: Bool
    let editingName: Bool
    var taken: Set<String> = []
    var attempted = false
    var dropped: [String] = []
    var removed = false { didSet { rebuild() } }
    var failure: String? { didSet { rebuild() } }
    var onHeightChange: (() -> Void)?

    /// Each block with its height at a width; laid out top down.
    private var blocks: [(view: NSView, height: (CGFloat) -> CGFloat)] = []
    /// Problem lines by field, updated in place while typing.
    private var problemLines: [String: TextBlockView] = [:]
    private(set) var nameInput: InputView?

    init(draft: McpServerForm.Draft, canPickKind: Bool, editingName: Bool) {
        self.draft = draft
        self.canPickKind = canPickKind
        self.editingName = editingName
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func height(forWidth width: CGFloat) -> CGFloat {
        let visible = blocks.filter { !$0.view.isHidden }
        return visible.reduce(0) { $0 + $1.height(width) } + CGFloat(max(0, visible.count - 1)) * 16
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width > 0 ? bounds.width : 528))
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for b in blocks where !b.view.isHidden {
            let h = b.height(bounds.width)
            b.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + 16
        }
    }

    private func changed() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        onHeightChange?()
    }

    private var problem: McpServerForm.Problem? { attempted ? McpServerForm.problem(draft, taken: taken) : nil }

    private static func key(_ p: McpServerForm.Problem) -> String {
        switch p {
        case .nameInvalid, .nameTaken: "name"
        case .commandMissing: "command"
        case .urlMissing, .urlInvalid: "url"
        case .clientIdMissing: "clientId"
        case .issuerInvalid: "issuer"
        case .tokenEndpointInvalid: "tokenEndpoint"
        case let .variableName(id), let .variableDuplicate(id), let .variableValue(id): "variable:\(id)"
        }
    }

    /// Shows the current problem under its field and clears the others, without rebuilding the inputs.
    func refreshProblems() {
        let p = problem
        let shown = p.map(Self.key)
        for (key, line) in problemLines {
            let hidden = key != shown
            line.text = hidden ? "" : p?.message ?? ""
            line.isHidden = hidden
        }
        for line in problemLines.values { line.superview?.needsLayout = true }
        for b in blocks { b.view.needsLayout = true; (b.view as? McpStack)?.items.forEach { $0.needsLayout = true } }
        changed()
    }

    private func problemLine(_ key: String) -> TextBlockView {
        let line = TextBlockView("", font: DSFont.ui(12), color: Themed.color(\.destructiveForeground))
        line.lineHeight = 16
        line.isHidden = true
        line.setAccessibilityRole(.staticText)
        problemLines[key] = line
        return line
    }

    func edit(_ change: (inout McpServerForm.Draft) -> Void, rebuild structural: Bool = false) {
        change(&draft)
        if structural { rebuild() } else if attempted { refreshProblems() }
    }

    /// Rebuilds every block from the draft; text edits change the draft without coming here.
    func rebuild() {
        blocks.forEach { $0.view.removeFromSuperview() }
        blocks = []
        problemLines = [:]
        let http = draft.kind == .http

        let name = InputView(text: draft.name)
        name.isEnabled = !editingName
        name.onChange = { [weak self] t in self?.edit { $0.name = t } }
        nameInput = name
        add(McpField(label: "Name", control: name, problem: problemLine("name")))

        if canPickKind {
            let toggle = ToggleGroupView(items: [("Command", nil), ("URL", nil)], selected: http ? 1 : 0)
            toggle.setAccessibilityLabel("How T3 Code reaches it")
            toggle.onChange = { [weak self] i in
                guard let i else { return }
                self?.edit({ $0.kind = i == 1 ? .http : .stdio }, rebuild: true)
            }
            add(McpFormLeading(toggle))
        }

        if http {
            let url = InputView(placeholder: "https://", text: draft.url)
            url.onChange = { [weak self] t in self?.edit { $0.url = t } }
            add(McpField(label: "URL", control: url, problem: problemLine("url")))
        } else {
            let command = InputView(placeholder: "npx", text: draft.command)
            command.onChange = { [weak self] t in self?.edit { $0.command = t } }
            add(McpField(label: "Command", control: command, problem: problemLine("command")))
            let args = TextareaView()
            args.text = draft.args
            args.onChange = { [weak self] t in self?.edit { $0.args = t } }
            add(McpField(label: "Arguments, one per line", control: args, problem: nil, controlHeight: 3 * 20 + 16))
        }

        add(variablesBlock(http: http))

        if http { add(oauthBlock()) }

        if !dropped.isEmpty {
            add(McpFormText("T3 Code doesn't keep these settings: \(dropped.joined(separator: ", ")).", size: 12, color: Themed.color(\.mutedForeground)))
        }
        if removed { add(McpFormText("This MCP server no longer exists.", size: 14, color: Themed.color(\.destructiveForeground))) }
        if let failure { add(McpFormText(failure, size: 14, color: Themed.color(\.destructiveForeground))) }
        refreshProblems()
    }

    private func add(_ view: NSView & McpBlock) {
        addSubview(view)
        blocks.append((view, { [unowned view] w in view.blockHeight(w) }))
    }

    private func variablesBlock(http: Bool) -> McpStack {
        let stack = McpStack(gap: 8)
        let addButton = ButtonView(http ? "Add header" : "Add variable", icon: .plus, variant: .outline, size: .sm)
        addButton.action = { [weak self] in self?.edit({ $0.addVariable() }, rebuild: true) }
        stack.items.append(McpHeaderRow(label: http ? "Headers" : "Environment variables", trailing: addButton))
        for v in draft.variables {
            stack.items.append(variableRow(v, http: http))
        }
        let hint = McpFormText("Write ${NAME} to read a value from the environment's variables instead of saving it here.", size: 12,
                           color: Themed.color(\.mutedForeground))
        stack.items.append(hint)
        return stack
    }

    private func variableRow(_ v: McpServerForm.Variable, http: Bool) -> McpVariableRow {
        let id = v.id
        let name = InputView(placeholder: http ? "Authorization" : "API_KEY", text: v.name, size: .sm)
        name.setAccessibilityLabel(http ? "Header name" : "Variable name")
        name.onChange = { [weak self] t in self?.edit { d in if let i = d.variables.firstIndex(where: { $0.id == id }) { d.variables[i].name = t } } }
        let placeholder = v.keepsSavedValue ? "Saved. Type to replace it." : "Value"
        let value: NSView
        let setValue: @MainActor @Sendable (String) -> Void = { [weak self] t in
            self?.edit { d in if let i = d.variables.firstIndex(where: { $0.id == id }) { d.variables[i].value = t } }
        }
        if v.sensitive {
            let s = SecureInputView(placeholder: placeholder)
            s.inset = 10
            s.text = v.value
            s.onChange = setValue
            value = s
        } else {
            let i = InputView(placeholder: placeholder, text: v.value, size: .sm)
            i.onChange = setValue
            value = i
        }
        value.setAccessibilityLabel(http ? "Value of header \(v.name)" : "Value of \(v.name)")
        let secret = CheckboxView(value: v.sensitive ? .on : .off)
        // A saved secret becomes plain text only once its value is typed again.
        secret.isEnabled = !v.keepsSavedValue
        secret.onChange = { [weak self] value in
            self?.edit({ d in if let i = d.variables.firstIndex(where: { $0.id == id }) { d.variables[i].sensitive = value == .on } }, rebuild: true)
        }
        let remove = ButtonView(icon: .x, variant: .ghostDestructive, size: .iconSm)
        remove.setAccessibilityLabel(http ? "Remove header" : "Remove variable")
        remove.action = { [weak self] in self?.edit({ $0.variables.removeAll { $0.id == id } }, rebuild: true) }
        return McpVariableRow(name: name, value: value, secret: secret, remove: remove, problem: problemLine("variable:\(id)"))
    }

    private func oauthBlock() -> McpStack {
        let stack = McpStack(gap: 12)
        let toggle = ToggleGroupView(items: [("Automatic", nil), ("Manual", nil)], selected: draft.oauth.manual ? 1 : 0)
        toggle.setAccessibilityLabel("Client registration")
        toggle.onChange = { [weak self] i in
            guard let i else { return }
            self?.edit({ $0.oauth.manual = i == 1 }, rebuild: true)
        }
        stack.items.append(McpHeaderRow(label: "Client registration", trailing: toggle))
        stack.items.append(McpFormText(draft.oauth.manual
            ? "Use a client you registered with the server, for servers such as Google's that don't let T3 Code register one."
            : "T3 Code registers a client itself when the server signs in with OAuth and allows it.", size: 12, color: Themed.color(\.mutedForeground)))
        guard draft.oauth.manual else { return stack }
        let clientId = InputView(text: draft.oauth.clientId)
        clientId.onChange = { [weak self] t in self?.edit { $0.oauth.clientId = t } }
        stack.items.append(McpField(label: "Client ID", control: clientId, problem: problemLine("clientId")))
        let secret = SecureInputView(placeholder: draft.oauth.secretSaved ? "Saved. Type to replace it." : "Only if the client has one")
        secret.text = draft.oauth.clientSecret
        secret.onChange = { [weak self] t in self?.edit { $0.oauth.clientSecret = t } }
        stack.items.append(McpField(label: "Client secret", control: secret, problem: nil))
        let issuer = InputView(placeholder: "https://", text: draft.oauth.issuer)
        issuer.onChange = { [weak self] t in self?.edit { $0.oauth.issuer = t } }
        stack.items.append(McpField(label: "Issuer, if not the server's own", control: issuer, problem: problemLine("issuer")))
        let token = InputView(placeholder: "https://", text: draft.oauth.tokenEndpoint)
        token.onChange = { [weak self] t in self?.edit { $0.oauth.tokenEndpoint = t } }
        stack.items.append(McpField(label: "Token endpoint, if not on the issuer's address", control: token, problem: problemLine("tokenEndpoint")))
        return stack
    }
}

@MainActor protocol McpBlock: NSView { func blockHeight(_ width: CGFloat) -> CGFloat }

/// `Field`: `label className="grid gap-1.5 text-sm"` with a medium label, the control, then the problem in `text-xs`.
final class McpField: DSView, McpBlock {
    let label: LabelView
    let control: NSView
    let problem: TextBlockView?
    let controlHeight: CGFloat
    init(label text: String, control: NSView, problem: TextBlockView?, controlHeight: CGFloat = 32) {
        label = LabelView(text, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        label.lineHeight = 20
        self.control = control; self.problem = problem; self.controlHeight = controlHeight
        super.init(frame: .zero)
        addSubview(label); addSubview(control); problem.map(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    private func problemHeight(_ w: CGFloat) -> CGFloat { problem.map { $0.isHidden ? 0 : 6 + $0.height(forWidth: w) } ?? 0 }
    func blockHeight(_ w: CGFloat) -> CGFloat { 20 + 6 + controlHeight + problemHeight(w) }
    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 20)
        control.frame = NSRect(x: 0, y: 26, width: bounds.width, height: controlHeight)
        if let problem, !problem.isHidden { problem.frame = NSRect(x: 0, y: 26 + controlHeight + 6, width: bounds.width, height: problemHeight(bounds.width) - 6) }
    }
}

/// A control at its own width on the left, such as the Command and URL toggle.
final class McpFormLeading: DSView, McpBlock {
    let view: NSView
    init(_ view: NSView) { self.view = view; super.init(frame: .zero); addSubview(view) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func blockHeight(_ w: CGFloat) -> CGFloat { view.intrinsicContentSize.height }
    override func layout() { super.layout(); view.frame = NSRect(origin: .zero, size: view.intrinsicContentSize) }
}

final class McpFormText: DSView, McpBlock {
    let text: TextBlockView
    init(_ value: String, size: CGFloat, color: NSColor) {
        text = TextBlockView(value, font: DSFont.ui(size), color: color)
        text.lineHeight = size == 12 ? 16 : 20
        super.init(frame: .zero)
        addSubview(text)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func blockHeight(_ w: CGFloat) -> CGFloat { text.height(forWidth: w) }
    override func layout() { super.layout(); text.frame = bounds }
}

/// A label on the left and a control on the right (`flex items-center justify-between gap-2`).
final class McpHeaderRow: DSView, McpBlock {
    let label: LabelView
    let trailing: NSView
    init(label text: String, trailing: NSView) {
        label = LabelView(text, font: DSFont.ui(14, weight: .medium), color: Themed.color(\.foreground))
        label.lineHeight = 20
        self.trailing = trailing
        super.init(frame: .zero)
        addSubview(label); addSubview(trailing)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func blockHeight(_ w: CGFloat) -> CGFloat { max(20, trailing.intrinsicContentSize.height) }
    override func layout() {
        super.layout()
        let s = trailing.intrinsicContentSize
        trailing.frame = NSRect(x: bounds.width - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        label.frame = NSRect(x: 0, y: (bounds.height - 20) / 2, width: max(0, bounds.width - s.width - 8), height: 20)
    }
}

/// Blocks stacked with a fixed gap (`grid gap-2`, `grid gap-3`).
final class McpStack: DSView, McpBlock {
    let gap: CGFloat
    var items: [NSView & McpBlock] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; items.forEach(addSubview) } }
    init(gap: CGFloat) { self.gap = gap; super.init(frame: .zero) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func blockHeight(_ w: CGFloat) -> CGFloat { items.reduce(0) { $0 + $1.blockHeight(w) } + CGFloat(max(0, items.count - 1)) * gap }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for item in items {
            let h = item.blockHeight(bounds.width)
            item.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + gap
        }
    }
}

/// `VariableRow`: name (`sm:w-44`), value, a Secret checkbox and remove, in one `gap-2` line, then the problem.
final class McpVariableRow: DSView, McpBlock {
    let name: InputView, value: NSView, secret: CheckboxView, remove: ButtonView
    let secretLabel = LabelView("Secret", font: DSFont.ui(14), color: Themed.color(\.foreground))
    let problem: TextBlockView
    init(name: InputView, value: NSView, secret: CheckboxView, remove: ButtonView, problem: TextBlockView) {
        self.name = name; self.value = value; self.secret = secret; self.remove = remove; self.problem = problem
        super.init(frame: .zero)
        secretLabel.lineHeight = 20
        [name, value, secret, secretLabel, remove, problem].forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func blockHeight(_ w: CGFloat) -> CGFloat { 28 + (problem.isHidden ? 0 : 4 + problem.height(forWidth: w)) }
    override func layout() {
        super.layout()
        let w = bounds.width
        name.frame = NSRect(x: 0, y: 0, width: 176, height: 28)
        remove.frame = NSRect(x: w - 28, y: 0, width: 28, height: 28)
        let labelWidth = ceil(secretLabel.textWidth) + 1
        secretLabel.frame = NSRect(x: remove.frame.minX - 8 - labelWidth, y: 4, width: labelWidth, height: 20)
        secret.frame = NSRect(x: secretLabel.frame.minX - 8 - 16, y: 6, width: 16, height: 16)
        value.frame = NSRect(x: 184, y: 0, width: max(0, secret.frame.minX - 8 - 184), height: 28)
        if !problem.isHidden { problem.frame = NSRect(x: 0, y: 32, width: w, height: problem.height(forWidth: w)) }
    }
}
