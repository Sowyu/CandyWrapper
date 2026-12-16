import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `HandoffRequestCard` (HandoffRequestCard.tsx:41-307 at 6316): an agent asked to move its thread to another
/// machine. While pending here, a card with the machine picker, a project picker when the machine needs one, and
/// Move with Not now; otherwise one work log line, "Move this thread · …", with a lock, check or minus. 8pt under it.
/// A machine the thread's machine isn't linked to yet reads "(not linked yet)" and shows the access picker; Move then
/// reads "Link and move". With no project to pick on the target, "Add project and move" clones the thread's project.
final class HandoffRequestRowView: TimelineRowView {
    private let card = FillView()
    private let inner = FillView()
    private let headerIcon = IconView(name: .monitorUp, size: 16)
    private let title = LabelView("Move this thread to another machine?", font: TL.font(14, .medium))
    private let body = TextBlockView("It moves with its conversation and its code, uncommitted changes included. This copy becomes read-only.",
                                     font: TL.font(12), lineHeight: 16, color: TL.c(\.mutedForeground))
    private let machine = SelectView(options: [], placeholder: "Choose a machine", size: .sm)
    private let linkNote = TextBlockView("", font: TL.font(12), lineHeight: 16, color: TL.c(\.mutedForeground))
    /// `LinkAccessPicker forWriting` (settings/LinkAccessPicker.tsx at 6316): no Read only, since the link carries work.
    private static let access = LinkAccess.all.filter { $0.value != "read-only" }
    private let accessTitle = LabelView("What agents here may do there", font: TL.font(12, .medium))
    private let accessSelect = SelectView(options: HandoffRequestRowView.access.map(\.label))
    private let accessNote = TextBlockView("", font: TL.font(12), lineHeight: 16, color: TL.c(\.mutedForeground))
    private let project = SelectView(options: [], placeholder: "Choose a project", size: .sm)
    private let noProject = TextBlockView("", font: TL.font(12), lineHeight: 16, color: TL.c(\.mutedForeground))
    private let message = TextBlockView("", font: TL.font(12), lineHeight: 16, color: TL.c(\.mutedForeground))
    private let move = ButtonView("Move", variant: .default)
    private let notNow = ButtonView("Not now", variant: .ghostMuted)
    private var lineIcon = IconView(name: .lock, size: 14)
    private var lineIconName = IconName.lock
    private let lineLabel = LabelView("", font: TL.font(14))

    private var display = HandoffRequest.Display.pending
    private var request: HandoffRequest?
    private var turnItem: TurnItem?
    private var rowId = ""
    private var options: [ThreadHandoffOption] = []
    private var linkable: [HandoffRequest.LinkTarget] = []
    private var projectPick = HandoffProjectPick()
    private var choice = HandoffRequest.Choice(target: nil, suggestedProject: nil, needsProject: false)
    private var linkFields: [NSView] { [linkNote, accessTitle, accessSelect, accessNote] }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        card.radius = 12
        inner.radius = 8
        addSubview(card)
        addSubview(inner)
        title.lineHeight = 20
        title.truncates = true
        lineLabel.lineHeight = 24
        lineLabel.truncates = true
        machine.alignItemWithTrigger = false
        project.alignItemWithTrigger = false
        accessTitle.lineHeight = 16
        accessSelect.optionDetails = Self.access.map(\.description)
        accessSelect.optionGlyphs = Self.access.map { $0.icon.definition }
        accessSelect.alignItemWithTrigger = false
        accessSelect.setAccessibilityLabel("What agents here may do there")
        for v in [headerIcon, title, body, machine, linkNote, accessTitle, accessSelect, accessNote, project, noProject, message, move, notNow,
                  lineIcon, lineLabel] as [NSView] { addSubview(v) }
        machine.onChange = { [weak self] i in
            guard let self else { return }
            let ids = self.options.map(\.environmentId) + self.linkable.map(\.environmentId)
            guard ids.indices.contains(i) else { return }
            self.context.model?.pickHandoffTarget(self.rowId, ids[i])
        }
        accessSelect.onChange = { [weak self] i in
            guard let self, Self.access.indices.contains(i) else { return }
            self.context.model?.pickHandoffAccess(self.rowId, Self.access[i].value)
        }
        project.onChange = { [weak self] i in
            guard let self, self.projectPick.candidates.indices.contains(i) else { return }
            self.context.model?.pickHandoffProject(self.rowId, self.projectPick.candidates[i].id)
        }
        move.action = { [weak self] in
            guard let self, let item = self.turnItem, self.choice.targetEnvironmentId != nil else { return }
            if self.projectPick.offersClone {
                self.context.model?.cloneForHandoff(self.rowId, item, self.choice)
            } else {
                self.context.model?.moveHandoff(self.rowId, item, self.choice,
                                                projectId: self.choice.needsProject ? self.projectPick.projectId : self.choice.suggestedProject)
            }
        }
        notNow.action = { [weak self] in
            guard let self, let item = self.turnItem else { return }
            self.context.model?.answerHandoff(self.rowId, item, target: nil, projectId: nil)
        }
        restyle()
    }

    override func configure(_ item: TimelineItem) {
        super.configure(item)
        guard case .event(let p, _, _) = item.row.kind, let request = HandoffRequest(p.item) else { return }
        self.request = request
        turnItem = p.item
        rowId = item.id
        display = request.display(local: p.visibility == "local")
        let pending = display == .pending
        for v in [card, inner, headerIcon, title, body, machine, move, notNow] as [NSView] { v.isHidden = !pending }
        lineIcon.isHidden = pending
        lineLabel.isHidden = pending
        guard pending else {
            project.isHidden = true; noProject.isHidden = true; message.isHidden = true
            linkFields.forEach { $0.isHidden = true }
            let (icon, label): (IconName, String) = switch display {
            case .pendingElsewhere(let label): (.lock, label)
            case .answered(let accepted, let label): (accepted ? .check : .minus, label)
            case .pending: (.lock, "")
            }
            if icon != lineIconName {
                lineIcon.removeFromSuperview()
                lineIcon = IconView(name: icon, size: 14)
                lineIconName = icon
                addSubview(lineIcon)
            }
            lineLabel.text = "Move this thread · \(label)"
            restyle()
            needsLayout = true
            return
        }
        let state = context.model?.handoffCard(rowId, p.item) ?? .init()
        let canMove = context.model?.canMoveThreads?() == true
        let submitting = item.ui.secretSubmitting
        let disabled = submitting || !canMove
        options = state.options ?? []
        linkable = state.linkable.filter { l in !options.contains { $0.environmentId == l.environmentId } }
        choice = request.choice(options, picked: state.picked, linkable: linkable)
        machine.options = options.map { $0.isMovable ? $0.label : "\($0.label): \($0.reason ?? "")" }
            + linkable.map { "\($0.label) (not linked yet)" }
        machine.disabledOptions = Set(options.indices.filter { !options[$0].isMovable })
        let ids = options.map(\.environmentId) + linkable.map(\.environmentId)
        machine.selectedIndex = choice.targetEnvironmentId.flatMap { ids.firstIndex(of: $0) }
        machine.placeholder = state.options == nil && state.error == nil ? "Asking linked machines…" : "Choose a machine"
        machine.isEnabled = !disabled && !ids.isEmpty
        // `toLink`: the note naming the machine, then what agents here may do there (HandoffRequestCard.tsx:245-252).
        linkFields.forEach { $0.isHidden = choice.toLink == nil }
        if let toLink = choice.toLink {
            linkNote.text = "This machine is not linked to \(toLink.label) yet. Moving the thread links them first, with a code this "
                + "device creates there. Choose what agents here may do there."
            accessSelect.selectedIndex = Self.access.firstIndex { $0.value == state.access }
            accessSelect.isEnabled = !disabled
            accessNote.text = LinkAccess.note(state.access)
        }
        projectPick = context.model?.handoffProject(state, choice) ?? HandoffProjectPick()
        let choices = projectPick.candidates
        project.isHidden = choices.isEmpty
        project.options = choices.map { "\($0.title) · \($0.workspaceRoot)" }
        project.selectedIndex = choices.firstIndex { $0.id == projectPick.projectId }
        project.isEnabled = !disabled
        noProject.isHidden = !(choice.needsProject && choices.isEmpty && !projectPick.offersClone)
        noProject.text = choice.target?.reason ?? "No project is available on this machine."
        // The answer's error, else the options' error, else the note for a session that may not move threads.
        let error = item.ui.secretError ?? state.error
        message.text = error ?? (canMove ? "" : "Only someone who can run agents on this machine can move it or decline.")
        message.isHidden = message.text.isEmpty
        message.color = error != nil ? TL.c(\.destructive) : TL.c(\.mutedForeground)
        move.title = projectPick.offersClone ? "Add project and move" : choice.toLink != nil ? "Link and move" : "Move"
        move.isEnabled = !disabled && choice.targetEnvironmentId != nil
            && (!choice.needsProject || projectPick.projectId != nil || projectPick.offersClone)
        notNow.isEnabled = !disabled
        restyle()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

    /// Redesign draws the card as its card on the ground (`RedesignTokens.Card`), as the link request does.
    private func restyle() {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        card.fill = redesign ? RedesignTokens.Card.fill : TL.c(\.card)
        card.border = redesign ? RedesignTokens.Card.border : TL.c(\.border, 0.6)
        inner.fill = TL.c(\.background)
        inner.border = redesign ? RedesignTokens.Card.border : TL.c(\.border)
        headerIcon.strokeColor = TL.c(\.iconMuted)
        title.color = TL.c(\.foreground)
        accessTitle.color = TL.c(\.foreground)
        lineIcon.strokeColor = TL.c(\.iconMuted)
        lineLabel.color = TL.c(\.secondaryLabel)
    }

    /// The machine-to-link note and access picker under the machine picker, or nothing.
    private func linkHeight(_ text: CGFloat) -> CGFloat {
        guard !linkNote.isHidden else { return 0 }
        let box = text + 8
        return 10 + linkNote.height(forWidth: text) + 8 + 16 + 6 + 32 + 6 + accessNote.height(forWidth: box)
    }

    /// The text column inside the inner box: card border and `p-1`, box border and `px-2.5`, then `px-1`.
    private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 2 * (1 + 4 + 1 + 10 + 4)) }

    /// `p-1`: a 36pt header (`min-h-9 pb-1`), then the inner box (`pt-2 pb-2.5 gap-2.5`): text, machine, project or its
    /// note, the error or note, and the buttons.
    override func height(forWidth width: CGFloat) -> CGFloat {
        guard display == .pending else { return 2 + 24 + 2 + 8 }
        let text = textWidth(width)
        var h: CGFloat = 1 + 4 + 36 + 1 + 8
        h += body.height(forWidth: text)
        h += 10 + 28
        h += linkHeight(text)
        if !project.isHidden { h += 10 + 28 }
        if !noProject.isHidden { h += 10 + noProject.height(forWidth: text) }
        if !message.isHidden { h += 10 + message.height(forWidth: text) }
        h += 10 + 32
        return h + 10 + 1 + 4 + 1 + 8
    }

    override func layout() {
        super.layout()
        guard display == .pending else {
            lineIcon.frame = NSRect(x: 2 + 5, y: 2 + 5, width: 14, height: 14)
            lineLabel.frame = NSRect(x: 2 + 24 + 6, y: 2, width: max(0, bounds.width - 34), height: 24)
            return
        }
        card.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 8)
        headerIcon.frame = NSRect(x: 5 + 10, y: 5 + 10, width: 16, height: 16)
        title.frame = NSRect(x: 5 + 10 + 16 + 8, y: 5 + 6, width: max(0, bounds.width - 49), height: 20)
        inner.frame = NSRect(x: 5, y: 5 + 36, width: max(0, bounds.width - 10), height: max(0, bounds.height - 8 - 5 - 36 - 5))
        let boxX: CGFloat = 5 + 1 + 10, boxW = max(0, bounds.width - 2 * boxX)
        let x = boxX + 4, w = textWidth(bounds.width)
        var y: CGFloat = 5 + 36 + 1 + 8
        let bh = body.height(forWidth: w)
        body.frame = NSRect(x: x, y: y, width: w, height: bh)
        y += bh + 10
        machine.frame = NSRect(x: boxX, y: y, width: boxW, height: 28)
        y += 28
        if !linkNote.isHidden {
            // `flex flex-col gap-2`: the note (`px-1`), then the picker (`space-y-1.5`) at the box's full width.
            let nh = linkNote.height(forWidth: w)
            linkNote.frame = NSRect(x: x, y: y + 10, width: w, height: nh)
            y += 10 + nh + 8
            accessTitle.frame = NSRect(x: boxX, y: y, width: boxW, height: 16)
            accessSelect.frame = NSRect(x: boxX, y: y + 16 + 6, width: boxW, height: 32)
            let ah = accessNote.height(forWidth: boxW)
            accessNote.frame = NSRect(x: boxX, y: accessSelect.frame.maxY + 6, width: boxW, height: ah)
            y = accessNote.frame.maxY
        }
        if !project.isHidden {
            project.frame = NSRect(x: boxX, y: y + 10, width: boxW, height: 28)
            y += 10 + 28
        }
        for label in [noProject, message] where !label.isHidden {
            let h = label.height(forWidth: w)
            label.frame = NSRect(x: x, y: y + 10, width: w, height: h)
            y += 10 + h
        }
        y += 10
        // `flex justify-end gap-1`: Move, then Not now.
        let nw = notNow.intrinsicContentSize.width, mw = move.intrinsicContentSize.width
        notNow.frame = NSRect(x: boxX + boxW - nw, y: y, width: nw, height: 32)
        move.frame = NSRect(x: notNow.frame.minX - 4 - mw, y: y, width: mw, height: 32)
    }
}
