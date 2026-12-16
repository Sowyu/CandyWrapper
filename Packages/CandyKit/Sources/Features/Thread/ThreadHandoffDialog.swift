import AppKit
import DesignSystem
import T3Protocol

/// `ThreadHandoffDialog` (ThreadHandoffDialog.tsx:45-200 at 6316): "Continue on another machine". It asks the thread's
/// environment for the linked machines, lists them as radios with why one can't take the thread, asks for a project
/// when the machine wants one, and moves the thread with "Move to <machine>". The move outlasts the dialog; the
/// thread's banner shows how it goes. The project picker adds the projects already on that machine, and with none to
/// pick "Add project and move" adds the thread's project there first (`useHandoffProject`).
public final class ThreadHandoffDialog: DialogView {
    /// Move to the machine, with the picked project when it asked for one. The owner closes the dialog first.
    public var onMove: (@MainActor (ThreadHandoffOption, ProjectId?) -> Void)?
    /// "Add project and move": the owner closes the dialog, adds the thread's project to the machine, then moves.
    public var onCloneAndMove: (@MainActor (ThreadHandoffOption) -> Void)?
    /// For a machine that wants a project: the projects there, the thread's repository key, whether it can be added.
    public var projects: (@MainActor (_ environmentId: String) -> (synced: [HandoffProjectPick.Synced], sourceKey: String?, canClone: Bool))? {
        didSet { sync() }
    }
    /// "Link one in Settings": the owner opens Settings' connections and closes the dialog.
    public var onOpenSettings: (@MainActor () -> Void)?

    private let body = Body()
    private let cancel = ButtonView("Cancel", variant: .outline, size: .sm)
    private let move = ButtonView("Move thread", size: .sm)
    private var options: [ThreadHandoffOption] = []
    private var picked: String?
    private var project: ProjectId?

    /// `machineKinds`: each machine's `EnvironmentMachineIcon` kind by environment id; the rest draw as a server.
    public init(machineKinds: [String: String] = [:]) {
        body.machineKinds = machineKinds
        super.init(title: "Continue on another machine",
                   message: "The thread moves with its conversation and its code, including commits you have not pushed and uncommitted changes. This copy becomes read-only.")
        maxWidth = 512
        panelContent = [body]
        footerButtons = [cancel, move]
        cancel.action = { [weak self] in self?.onClose?() }
        move.action = { [weak self] in
            guard let self, let chosen = self.chosen else { return }
            if self.pick.offersClone { self.onCloneAndMove?(chosen); return }
            self.onMove?(chosen, self.needsProject ? self.pick.projectId : nil)
        }
        body.onPick = { [weak self] id in self?.picked = id; self?.project = nil; self?.sync() }
        body.onProject = { [weak self] id in self?.project = id; self?.sync() }
        body.onSettings = { [weak self] in self?.onOpenSettings?() }
        sync()
    }

    /// The machines came back.
    public func show(options: [ThreadHandoffOption]) {
        self.options = options
        body.state = options.isEmpty ? .empty : .options(options)
        sync()
    }

    /// Asking for the machines failed.
    public func show(error: String) {
        body.state = .error(error)
        sync()
    }

    var chosen: ThreadHandoffOption? { ThreadHandoffOption.defaultTarget(options, preferred: picked) }
    var needsProject: Bool { chosen?.projectSelectionRequired == true }
    private(set) var pick = HandoffProjectPick()

    private func sync() {
        let chosen = chosen
        body.selected = chosen?.environmentId
        let projects = chosen.flatMap { c in needsProject ? self.projects?(c.environmentId) : nil }
        pick = HandoffProjectPick.resolve(needsProject: needsProject, projectChoices: chosen?.projectChoices, synced: projects?.synced ?? [],
                                          sourceKey: projects?.sourceKey, picked: project,
                                          canClone: projects?.canClone == true && onCloneAndMove != nil)
        body.projectChoices = pick.candidates
        body.project = pick.projectId
        move.title = pick.offersClone ? "Add project and move" : chosen.map { "Move to \($0.label)" } ?? "Move thread"
        move.isEnabled = chosen != nil && (!needsProject || pick.projectId != nil || pick.offersClone)
        body.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// The panel: the status line or the radios, then the project picker (`DialogPanel` `space-y-4`).
    final class Body: DSView {
        enum State: Equatable { case loading, error(String), empty, options([ThreadHandoffOption]) }
        var state = State.loading { didSet { if state != oldValue { rebuild() } } }
        var selected: String? { didSet { group?.selectedIndex = rowIds.firstIndex { $0 == selected } } }
        var projectChoices: [ThreadHandoffProjectChoice] = [] {
            didSet {
                guard projectChoices != oldValue else { return }
                picker.options = projectChoices.map { "\($0.title) · \($0.workspaceRoot)" }
                picker.isHidden = projectChoices.isEmpty
                needsLayout = true
            }
        }
        var project: ProjectId? { didSet { picker.selectedIndex = projectChoices.firstIndex { $0.id == project } } }
        var machineKinds: [String: String] = [:]
        var onPick: ((String) -> Void)?
        var onProject: ((ProjectId) -> Void)?
        var onSettings: (() -> Void)?

        private var spinner: SpinnerView?
        private let status = TextBlockView("", font: DSFont.ui(14), lineHeight: 20, color: Themed.color(\.mutedForeground))
        private let settingsLink = ButtonView("Link one in Settings", variant: .link, size: .sm)
        private var group: RadioGroupView?
        private var rowIds: [String] = []
        private let picker = SelectView(options: [], placeholder: "Choose a project", size: .sm)

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            picker.alignItemWithTrigger = false
            picker.isHidden = true
            picker.setAccessibilityLabel("Choose a project")
            picker.onChange = { [weak self] i in
                guard let self, self.projectChoices.indices.contains(i) else { return }
                self.onProject?(self.projectChoices[i].id)
            }
            settingsLink.action = { [weak self] in self?.onSettings?() }
            addSubview(status)
            addSubview(settingsLink)
            addSubview(picker)
            rebuild()
        }

        private func rebuild() {
            group?.removeFromSuperview()
            group = nil
            rowIds = []
            spinner?.removeFromSuperview()
            spinner = nil
            settingsLink.isHidden = true
            status.isHidden = false
            switch state {
            case .loading:
                let s = SpinnerView(size: .sm)
                addSubview(s)
                spinner = s
                status.text = "Asking linked machines…"
                status.color = Themed.color(\.mutedForeground)
            case .error(let message):
                status.text = message
                status.color = Themed.color(\.destructive)
            case .empty:
                status.text = "This machine has no linked machines."
                status.color = Themed.color(\.mutedForeground)
                settingsLink.isHidden = false
            case .options(let options):
                status.isHidden = true
                let rows = options.map { MachineRow($0, kind: machineKinds[$0.environmentId] ?? "server") }
                let g = RadioGroupView(radios: rows.map(\.radio), rows: rows)
                g.setAccessibilityLabel("Machine to continue on")
                for (row, option) in zip(rows, options) { row.radio.isEnabled = option.isMovable }
                rowIds = options.map(\.environmentId)
                g.onChange = { [weak self] i in guard let self else { return }; self.onPick?(self.rowIds[i]) }
                addSubview(g)
                group = g
                g.selectedIndex = rowIds.firstIndex { $0 == selected }
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        private var lineWidth: CGFloat { max(1, bounds.width - (spinner == nil ? 0 : 22)) }

        private var topHeight: CGFloat {
            if let group { return group.intrinsicContentSize.height }
            return max(20, status.height(forWidth: lineWidth)) + (settingsLink.isHidden ? 0 : 20)
        }

        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: topHeight + (picker.isHidden ? 0 : 16 + 28))
        }

        override func layout() {
            super.layout()
            if let group {
                group.frame = NSRect(x: 0, y: 0, width: bounds.width, height: group.intrinsicContentSize.height)
            } else {
                // `flex items-center gap-2` with the spinner; the Settings link follows the sentence.
                let x: CGFloat = spinner == nil ? 0 : 22
                spinner?.frame = NSRect(x: 0, y: 3, width: 14, height: 14)
                status.frame = NSRect(x: x, y: 0, width: lineWidth, height: status.height(forWidth: lineWidth))
                let lw = settingsLink.intrinsicContentSize.width
                settingsLink.frame = NSRect(x: 0, y: status.frame.maxY, width: lw, height: 20)
            }
            picker.frame = NSRect(x: 0, y: topHeight + 16, width: bounds.width, height: 28)
        }
    }

    /// `<label class="flex items-start gap-2.5 text-sm">`: the radio (`mt-0.5`), then the machine's glyph and name in
    /// `font-medium`, and why it can't take the thread in `text-xs text-muted-foreground`.
    final class MachineRow: DSView {
        let radio = RadioView()
        private let name: LabelView
        private let reason: LabelView?
        private let glyph: IconView

        init(_ option: ThreadHandoffOption, kind: String) {
            let muted = !option.isMovable
            name = LabelView(option.label, font: DSFont.ui(14, weight: .medium))
            name.lineHeight = 20
            name.truncates = true
            name.color = Themed.color(muted ? \.mutedForeground : \.foreground)
            reason = option.reason.map {
                let l = LabelView($0, font: DSFont.ui(12))
                l.lineHeight = 16
                l.color = Themed.color(\.mutedForeground)
                return l
            }
            glyph = EnvironmentMachineIcon.view(kind, size: 14, color: Themed.color(muted ? \.mutedForeground : \.foreground))
            super.init(frame: .zero)
            for v in [radio, glyph, name] as [NSView] { addSubview(v) }
            reason.map(addSubview)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// The whole label picks the machine, as T3's `<label>` around the radio does.
        override func mouseDown(with event: NSEvent) { if radio.isEnabled { radio.performAction() } }

        override var intrinsicContentSize: NSSize {
            let text = max(14 + 6 + name.intrinsicContentSize.width, reason?.intrinsicContentSize.width ?? 0)
            return NSSize(width: ceil(16 + 10 + text), height: 20 + (reason == nil ? 0 : 2 + 16))
        }

        override func layout() {
            super.layout()
            radio.frame = NSRect(x: 0, y: 2, width: 16, height: 16)
            glyph.frame = NSRect(x: 26, y: 3, width: 14, height: 14)
            name.frame = NSRect(x: 46, y: 0, width: max(0, bounds.width - 46), height: 20)
            reason?.frame = NSRect(x: 26, y: 22, width: max(0, bounds.width - 26), height: 16)
        }
    }
}
