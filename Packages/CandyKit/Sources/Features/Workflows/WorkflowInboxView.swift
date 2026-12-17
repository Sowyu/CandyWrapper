import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// Workflows as one workspace (6316 components/workflows/WorkflowInbox.tsx, T3 #48616 b338d3de25 and follow-ups): a
/// dense list to scan and filter, and the picked row beside it. A row with a question open is decided right there,
/// in either scope; one without shows its run. Needs you lists the open questions and moves on once one is answered;
/// All runs lists every piece of work with the same rows, keys and detail.
// ponytail: one item over the run at a time, where T3 keeps up to 12 tabs in the address (workflowPane.logic.ts:19);
// add the tabs when moving between a run's items without reopening them matters.
// ponytail: a run the list leaves out (older than its window) reads as not here; T3 asks `workflows.get` for it
// (:306-318). Add that when a saved link to an old run matters.
final class WorkflowInboxView: DSView {
    // MARK: Inputs

    var snapshot = WorkflowRunsSnapshot() { didSet { if snapshot != oldValue { rebuild() } } }
    var allRuns = false { didSet { if allRuns != oldValue { armed = nil; rebuild() } } }
    /// The run the address names: the list opens on it, and moves to it when it changes (:297-305).
    var selectedRunId: String? {
        didSet {
            guard selectedRunId != oldValue else { return }
            named = selectedRunId
            if selectedRunId != nil { reading = true }
            rebuild()
        }
    }
    /// The detail run's steps (`workflows.get`), nil while they load.
    var detail: WorkflowRunDetail? { didSet { if detail != oldValue { rebuildDetail() } } }
    var detailError: String? { didSet { if detailError != oldValue { rebuildDetail() } } }
    var unlistedParent: WorkflowRun? { didSet { if unlistedParent != oldValue { rebuildDetail() } } }
    var canAnswer = true { didSet { if canAnswer != oldValue { rebuildDetail() } } }
    var ownSessionId: String?
    var agentModel: ((WorkflowThreadTarget) -> WorkflowAgentModel?)?

    // MARK: Outputs

    var onAnswer: ((_ runId: String, _ name: String, _ choice: String, _ reason: String?, _ done: @escaping @MainActor (String?) -> Void) -> Void)?
    /// The run whose steps the detail shows changed, so they are read.
    var onDetailRunChange: ((String?) -> Void)?
    /// Shows another run, such as the one a run was started by; nil leaves a named run.
    var onOpenRun: ((String?) -> Void)?
    var onOpenURL: ((String) -> Void)?
    var onOpenThread: ((WorkflowThreadTarget) -> Void)?
    var onCancelRun: ((String) -> Void)?
    var onResume: ((String, @escaping @MainActor (String?) -> Void) -> Void)?
    var onOpenDefinitions: (() -> Void)?
    /// Esc with nothing of the inbox's own to close.
    var onEscape: (() -> Void)?
    private(set) var detailRunId: String?
    /// Now, in milliseconds; tests hold it still.
    var clock: () -> Int64 = { TimestampFormat.nowMs() }
    /// The rows as listed, for tests.
    var queueKeys: [String] { model.queue.map(\.key) }
    /// Picks the row of a run, as a click does.
    func pickForTests(_ runId: String) { pick(model.queue.first { $0.runId == runId }?.key) }

    // MARK: The inbox's own state (:251-299)

    private var filter = WorkflowInboxFilter()
    private var workflow = ""
    private var showSkipped = false
    /// The row itself, not its key: one closed elsewhere stays shown where it was.
    private var picked: WorkflowInboxRow?
    private var named: String?
    /// Narrow, the list and the detail take turns.
    private var reading = false
    /// Decisions are kept by question, so a draft or an answer is the same in either scope.
    private var answered: [String: (row: WorkflowInboxRow, choice: String)] = [:]
    private var answeredOrder: [String] = []
    private var pending: [String: String] = [:]
    private var errors: [String: String] = [:]
    private var reasons: [String: String] = [:]
    private var armed: (key: String, choice: String)?
    /// The picked question's run shows in place of the question (`detail=run`).
    private var runOpen = false
    private var picks = 0
    private var model = Model()

    // MARK: Views

    private let problem = WorkflowProblemBar()
    private let listPane = DSView()
    private let filterField = InputView(placeholder: "Filter", size: .sm)
    private let slashKey = KbdView("/")
    private let workflowSelect = SelectView(options: [], size: .sm)
    private let kindSelect = SelectView(options: [], size: .sm)
    private let orderSelect = SelectView(options: ["Oldest first", "Newest first"], selected: 0, size: .sm)
    private let listDocument = WorkflowsDocument()
    private let listScroll: ScrollAreaView
    private let emptyLine = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private var rowViews: [WorkflowInboxRowView] = []
    private let counts = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let skippedButton = ButtonView("", variant: .ghost, size: .xs)
    private let detailPane = DSView()
    private let decision = WorkflowDecisionView()
    private let runDocument = WorkflowsDocument()
    private let runScroll: ScrollAreaView
    private let runContext = WorkflowRunContextView()
    private let backToList = ButtonView("Back to the list", icon: .arrowLeft, variant: .ghost, size: .compact)
    let feed = WorkflowRunFeedView()
    private var state: EmptyView?
    private let legend = WorkflowShortcutLegend()
    private var filterFocused = false { didSet { if filterFocused != oldValue { syncLegend() } } }
    private var reasonFocused = false { didSet { if reasonFocused != oldValue { syncLegend(); rebuildDetail() } } }

    override init(frame frameRect: NSRect) {
        listScroll = ScrollAreaView(documentView: listDocument)
        runScroll = ScrollAreaView(documentView: runDocument)
        super.init(frame: frameRect)
        filterField.setAccessibilityLabel("Filter questions")
        workflowSelect.setAccessibilityLabel("Workflow")
        kindSelect.setAccessibilityLabel("Kind of question")
        orderSelect.setAccessibilityLabel("Order")
        // `w-auto`: each select is as wide as its value, and the filter takes the rest of the row.
        for s in [workflowSelect, kindSelect, orderSelect] { s.fitsContent = true }
        emptyLine.alignment = .center
        for l in [emptyLine, counts] { l.lineHeight = 16 }
        listPane.setAccessibilityLabel("Questions waiting on you")
        for v in [filterField, slashKey, workflowSelect, kindSelect, orderSelect, listScroll, counts, skippedButton] as [NSView] { listPane.addSubview(v) }
        listDocument.addSubview(emptyLine)
        for v in [runContext, backToList, feed] as [NSView] { runDocument.addSubview(v) }
        for v in [decision, runScroll] as [NSView] { detailPane.addSubview(v) }
        for v in [problem, listPane, detailPane, legend] as [NSView] { addSubview(v) }
        problem.open.action = { [weak self] in self?.onOpenDefinitions?() }

        filterField.onChange = { [weak self] text in self?.filter.text = text; self?.rebuild() }
        filterField.onStateChange = { [weak self] s in self?.filterFocused = s.focused }
        filterField.onCommand = { [weak self] sel in
            guard let self else { return false }
            // Enter or Down goes to the list (:1139-1144); Esc goes back to it.
            if sel == #selector(NSResponder.insertNewline(_:)) || sel == #selector(NSResponder.moveDown(_:))
                || sel == #selector(NSResponder.cancelOperation(_:)) { self.focusList(); return true }
            return false
        }
        workflowSelect.onChange = { [weak self] i in
            guard let self else { return }
            self.workflow = i == 0 ? "" : self.model.workflowNames[safe: (i ?? 0) - 1] ?? ""
            self.rebuild(); self.focusList()
        }
        kindSelect.onChange = { [weak self] i in
            guard let self else { return }
            self.filter.kind = i == 0 ? nil : self.model.kinds[safe: (i ?? 0) - 1]?.kind
            self.rebuild(); self.focusList()
        }
        orderSelect.onChange = { [weak self] i in
            self?.filter.sort = i == 1 ? .newest : .oldest
            self?.rebuild(); self?.focusList()
        }
        skippedButton.action = { [weak self] in self?.showSkipped.toggle(); self?.rebuild() }
        backToList.action = { [weak self] in self?.reading = false; self?.rebuild(); self?.focusList() }

        decision.onSubmit = { [weak self] choice in self?.submitPicked(choice) }
        decision.onArm = { [weak self] choice in
            guard let self, let key = self.model.ask?.key else { return }
            self.armed = choice.map { (key, $0) }
            self.rebuildDetail()
        }
        decision.onReason = { [weak self] text in
            guard let self, let key = self.model.ask?.key else { return }
            self.reasons[key] = text.isEmpty ? nil : text
            self.rebuildDetail()
        }
        decision.onReasonFocus = { [weak self] in self?.reasonFocused = $0 }
        decision.onReasonCommand = { [weak self] sel in
            guard let self else { return false }
            if sel == #selector(NSResponder.cancelOperation(_:)) { self.focusList(); return true }
            // ⌘ Enter sends the choice it is armed with; with Shift or Option it is another chord (6347 :716-722, #52965).
            if sel == #selector(NSResponder.insertNewline(_:)) || sel == #selector(NSResponder.insertLineBreak(_:)),
               let flags = NSApp.currentEvent?.modifierFlags, flags.contains(.command) || flags.contains(.control),
               flags.isDisjoint(with: [.shift, .option]) {
                self.confirm()
                return true
            }
            return false
        }
        decision.onOpenRun = { [weak self] in self?.toggleRun() }
        decision.onBack = { [weak self] in self?.reading = false; self?.rebuild(); self?.focusList() }
        decision.onOpenLink = { [weak self] in self?.openLink($0) }
        decision.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
        runContext.onBack = { [weak self] in self?.closeRun() }

        feed.onSelect = { [weak self] in self?.onOpenRun?($0) }
        feed.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
        feed.onAnswer = { [weak self] runId, name, choice, reason, done in
            self?.onAnswer?(runId, name, choice, reason) { error in
                if error == nil, let self, let row = self.model.open.first(where: { $0.ask?.question.runId == runId && $0.ask?.question.name == name }) {
                    self.markAnswered(row, choice)
                }
                done(error)
            }
        }
        feed.onCancelRun = { [weak self] in self?.onCancelRun?($0) }
        feed.onResume = { [weak self] id, done in self?.onResume?(id, done) }
        feed.onOpenThread = { [weak self] in self?.openThread($0) }
        feed.onOpenReference = { [weak self] in self?.openLink($0) }
        feed.onRepick = { [weak self] in self?.rebuildDetail() }
        rebuild()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.syncLegend() }; return true }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.syncLegend() }; return true }

    func focusList() { window?.makeFirstResponder(self) }

    // MARK: Model (:297-472)

    struct Model {
        var open: [WorkflowInboxRow] = []
        var openKeys: Set<String> = []
        var nodeById: [String: WorkflowRunNode] = [:]
        var queue: [WorkflowInboxRow] = []
        var workflowNames: [String] = []
        var section: WorkflowSection?
        var kinds: [(kind: String, count: Int)] = []
        var kindLabels: [String: String] = [:]
        var skipped = 0
        var waiting = 0
        var shownWaiting = 0
        var selected: WorkflowInboxRow?
        var current: WorkflowInboxRow?
        var ask: WorkflowInboxAsk?
        var namedMissing = false
        var closedElsewhere: WorkflowInboxRow?

        func kindLabel(_ kind: String) -> String { kindLabels[kind] ?? "Other" }
    }

    /// A question still to decide here: open on the server and not answered in this session.
    private func askOpen(_ ask: WorkflowInboxAsk?) -> Bool {
        guard let ask else { return false }
        return model.openKeys.contains(ask.key) && answered[ask.key] == nil
    }

    private var deciding: Bool { askOpen(model.ask) }
    /// The run shows in place of the question.
    private var runLayer: Bool { runOpen && model.ask != nil }
    /// The run shows: as the detail of a row that asks nothing, or in place of the question.
    private var runShown: Bool { model.selected != nil && (model.ask == nil || runOpen) }
    private var wide: Bool { bounds.width >= 768 }
    private var builtWide: Bool?
    private var listHidden: Bool { !wide && reading }

    private func stops(_ key: String) -> Bool {
        allRuns || askOpen(model.queue.first { $0.key == key }?.ask)
    }

    private func computeModel() -> Model {
        var m = Model()
        let s = snapshot
        m.open = WorkflowInboxLogic.rows(s)
        m.openKeys = Set(m.open.map(\.key))
        let groups = WorkflowRuns.group(s.workflows, WorkflowRuns.listed(s.runs, showSkipped: true).runs, s.questions)
        let nodes = WorkflowRuns.all(groups)
        m.nodeById = Dictionary(nodes.map { ($0.run.runId, $0) }, uniquingKeysWith: { a, _ in a })
        m.skipped = WorkflowRuns.listed(s.runs, showSkipped: false).skipped
        let sections = groups.workflows.filter { !$0.neverRan }
        m.workflowNames = sections.map(\.name)
        m.section = sections.first { $0.name == workflow }
        m.kindLabels = Dictionary(s.workflows.flatMap { ($0.asks ?? []).map { ($0.kind, $0.label) } }, uniquingKeysWith: { a, _ in a })
        for row in m.open where answered[row.key] == nil {
            let k = row.ask?.kind ?? ""
            if let i = m.kinds.firstIndex(where: { $0.kind == k }) { m.kinds[i].count += 1 } else { m.kinds.append((k, 1)) }
        }
        let answeredRows = answeredOrder.compactMap { answered[$0]?.row }
        if !allRuns, let p = picked, let a = p.ask, p.key == a.key, !m.openKeys.contains(p.key), answered[p.key] == nil {
            m.closedElsewhere = p
        }
        if allRuns {
            let section = m.section
            let all = WorkflowRuns.lists(groups)[.all] ?? []
            let shown = all.filter { node in
                (section == nil || WorkflowRuns.involves(node, section!.name))
                    && (showSkipped || node.run.status != "skipped" || node.run.runId == picked?.runId)
            }
            m.queue = WorkflowInboxLogic.runList(WorkflowInboxLogic.runRows(shown), text: filter.text)
        } else {
            m.queue = WorkflowInboxLogic.queue(open: m.open, answered: answeredRows + (m.closedElsewhere.map { [$0] } ?? []), filter: filter)
        }
        model = m
        m.waiting = m.open.filter { answered[$0.key] == nil }.count
        m.shownWaiting = allRuns ? 0 : m.queue.filter { askOpen($0.ask) }.count
        func rootOf(_ id: String) -> String {
            var node = m.nodeById[id]
            while let p = node?.run.parentRunId, let parent = m.nodeById[p] { node = parent }
            return node?.run.runId ?? id
        }
        let byKey = Dictionary(m.queue.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        func names(_ row: WorkflowInboxRow, _ runId: String?) -> Bool {
            guard let runId else { return false }
            return row.runId == runId || row.runId == rootOf(runId) || row.ask?.question.runId == runId
        }
        let namedNode = named.flatMap { m.nodeById[$0] }
        m.namedMissing = named != nil && namedNode == nil
        let namedRow = namedNode.flatMap { WorkflowInboxLogic.runRows([$0]).first }
        func listedRow(_ row: WorkflowInboxRow) -> WorkflowInboxRow? {
            byKey[row.key] ?? row.ask.flatMap { a in m.queue.first { $0.ask?.key == a.key } }
                ?? (allRuns ? byKey["run:\(rootOf(row.runId))"] : nil)
        }
        // The pick follows across scopes: the same question, else the same run, else the first stop (:394-402).
        let pickedRow = picked.flatMap { p in
            byKey[p.key] ?? m.queue.first { names($0, p.runId) || (p.ask != nil && $0.ask?.key == p.ask?.key) }
        }
        if let named, let p = picked, p.runId == named {
            m.selected = byKey[p.key] ?? p
        } else if named != nil {
            m.selected = namedRow.map { byKey[$0.key] ?? $0 }
        } else {
            m.selected = pickedRow ?? m.queue.first { allRuns || askOpen($0.ask) }
        }
        m.current = m.selected.flatMap(listedRow)
        m.ask = m.selected?.ask
        return m
    }

    // MARK: Building

    func rebuild() {
        model = computeModel()
        // What shows is kept as picked, so a reorder, an answer or a switch of scope never moves the detail (:416-421).
        if let shown = model.current ?? model.selected, picked == nil || (named != nil && picked?.key != shown.key) {
            picked = shown
        }
        if model.ask == nil { runOpen = false }
        let m = model
        problem.isHidden = snapshot.definition?.problem == nil
        listPane.setAccessibilityLabel(allRuns ? "Workflow runs" : "Questions waiting on you")
        filterField.setAccessibilityLabel(allRuns ? "Filter runs" : "Filter questions")
        slashKey.isHidden = !filter.text.isEmpty
        workflowSelect.isHidden = !allRuns || m.workflowNames.count < 2
        workflowSelect.options = ["All workflows"] + m.workflowNames
        workflowSelect.selectedIndex = m.section.flatMap { s in m.workflowNames.firstIndex(of: s.name).map { $0 + 1 } } ?? 0
        kindSelect.isHidden = allRuns
        orderSelect.isHidden = allRuns
        kindSelect.options = ["All kinds"] + m.kinds.map { m.kindLabel($0.kind) }
        kindSelect.optionTrailingDetails = [nil] + m.kinds.map { "\($0.count)" }
        kindSelect.selectedIndex = filter.kind.flatMap { k in m.kinds.firstIndex { $0.kind == k }.map { $0 + 1 } } ?? 0
        if filter.kind != nil, kindSelect.selectedIndex == 0 { kindSelect.valueLabels = ["All kinds"] + m.kinds.map { m.kindLabel($0.kind) } }
        orderSelect.selectedIndex = filter.sort == .oldest ? 0 : 1
        emptyLine.isHidden = !m.queue.isEmpty
        emptyLine.text = WorkflowInboxLogic.emptyLine(allRuns: allRuns, neverRan: m.section?.neverRan == true, anyOpen: !m.open.isEmpty)
        counts.text = WorkflowInboxLogic.countsLine(allRuns: allRuns, runs: m.queue.count, waiting: m.waiting, shownWaiting: m.shownWaiting, answered: answered.count)
        skippedButton.isHidden = !(allRuns && m.skipped > 0)
        skippedButton.title = showSkipped ? "Hide skipped" : "Show \(m.skipped) skipped"
        // ponytail: every row is a view, where T3 mounts only those in view (LegendList); window the rows if a server's
        // list grows past a few hundred.
        while rowViews.count < m.queue.count {
            let r = WorkflowInboxRowView()
            r.onClick = { [weak self, weak r] in
                guard let self, let key = r?.key else { return }
                self.pick(key)
                self.focusList()
            }
            listDocument.addSubview(r)
            rowViews.append(r)
        }
        while rowViews.count > m.queue.count { rowViews.removeLast().removeFromSuperview() }
        let now = clock()
        for (r, row) in zip(rowViews, m.queue) {
            let askKey = row.ask?.key ?? ""
            let answer = answered[askKey]?.choice ?? (row.key == m.closedElsewhere?.key ? "Closed elsewhere" : nil)
            r.set(row, node: m.nodeById[row.runId], kindLabel: m.kindLabel(row.ask?.kind ?? ""), asks: askOpen(row.ask),
                  current: row.key == m.current?.key, answered: answer, pending: pending[askKey], failed: errors[askKey] != nil, nowMs: now)
        }
        rebuildDetail()
        syncLegend()
        needsLayout = true
    }

    private func noteDetailRun() {
        let id: String? = model.selected.map { sel in runShown ? sel.runId : (model.ask?.question.runId ?? sel.runId) }
        guard id != detailRunId else { return }
        detailRunId = id
        onDetailRunChange?(id)
    }

    func rebuildDetail() {
        builtWide = wide
        noteDetailRun()
        let m = model
        // The item belongs to the run it opened from; another run closes it, and it stays above what rebuilds.
        if let linked {
            if m.selected?.runId != linkedRunId { closeLinked(focus: false, rebuild: false) }
            // Adding it again takes the keyboard from its composer, so only when something covers it.
            else if detailPane.subviews.last !== linked { detailPane.addSubview(linked) }
        }
        state?.removeFromSuperview()
        state = nil
        decision.isHidden = true
        runScroll.isHidden = true
        if m.namedMissing {
            let e = EmptyView(title: "This run is not here", message: "This environment has no run with that link.", icon: .workflow)
            let b = ButtonView("Back to the runs", variant: .outline, size: .sm)
            b.action = { [weak self] in self?.named = nil; self?.reading = false; self?.onOpenRun?(nil); self?.rebuild() }
            e.content = b
            showState(e)
        } else if m.selected == nil {
            if !allRuns {
                let clear = WorkflowInboxLogic.queueClear(answered: answered.count, hiddenWaiting: m.waiting - m.shownWaiting)
                let e = EmptyView(title: clear.title, message: clear.line, icon: .check)
                if clear.showAll {
                    let b = ButtonView("Show all", variant: .outline, size: .sm)
                    b.action = { [weak self] in
                        guard let self else { return }
                        self.filter = .init(sort: self.filter.sort)
                        self.filterField.text = ""
                        self.rebuild()
                    }
                    e.content = b
                }
                showState(e)
            }
        } else if let sel = m.selected, let ask = m.ask {
            decision.isHidden = false
            let references = matchingDetail(ask.question.runId)?.references ?? []
            let links = WorkflowInboxLogic.links(sel, references: references.map(\.subject))
            decision.linkStates = Dictionary(references.compactMap { r in r.state.map { ("\(r.kind):\(r.key)", $0) } }) { a, _ in a }
            decision.set(row: sel, ask: ask, kindLabel: m.kindLabel(ask.kind), answered: answered[ask.key]?.choice,
                         closedElsewhere: !m.openKeys.contains(ask.key) && answered[ask.key] == nil, pending: pending[ask.key],
                         error: errors[ask.key], armed: armed?.key == ask.key ? armed?.choice : nil, reason: reasons[ask.key] ?? "",
                         reasonFocused: reasonFocused, canAnswer: canAnswer, keysHere: !filterFocused && !reasonFocused,
                         steps: matchingDetail(ask.question.runId)?.steps ?? [], links: links, narrow: !wide, runOpen: runLayer,
                         nowMs: clock())
            if runLayer { fillRun(sel, context: ask) }
        } else if let sel = m.selected {
            fillRun(sel, context: nil)
        }
        syncTick()
        needsLayout = true
    }

    private func matchingDetail(_ runId: String) -> WorkflowRunDetail? { detail?.run.runId == runId ? detail : nil }

    private func fillRun(_ row: WorkflowInboxRow, context: WorkflowInboxAsk?) {
        runScroll.isHidden = false
        let node = model.nodeById[row.runId]
        runContext.isHidden = context == nil
        if let context { runContext.set(context, kindLabel: model.kindLabel(context.kind), runTitle: node?.run.title ?? "", nowMs: clock()) }
        backToList.isHidden = context != nil || wide
        feed.canOperate = canAnswer
        feed.hidesQuestions = context != nil
        feed.ownSessionId = ownSessionId
        feed.agentModel = agentModel
        let parentId = node?.run.parentRunId
        let parent = parentId.flatMap { model.nodeById[$0]?.run } ?? (unlistedParent?.runId == parentId ? unlistedParent : nil)
        feed.set(node: node, parent: parent, detail: matchingDetail(row.runId),
                 error: detailError, notHere: false, nowMs: clock())
    }

    private func showState(_ e: EmptyView) {
        detailPane.addSubview(e)
        state = e
    }

    // MARK: Acting (:631-714)

    private func pick(_ key: String?) {
        let row = model.queue.first { $0.key == key }
        picked = row
        named = nil
        armed = nil
        runOpen = false
        picks += 1
        if key != nil { reading = true }
        if selectedRunId != nil { onOpenRun?(nil) }
        rebuild()
        // Keep the picked row in view.
        if let i = model.queue.firstIndex(where: { $0.key == key }), let r = rowViews[safe: i] { r.scrollToVisible(r.bounds) }
    }

    private func markAnswered(_ row: WorkflowInboxRow, _ choice: String) {
        guard let key = row.ask?.key else { return }
        // Kept as Needs you lists it, whichever scope it was answered in.
        let listed = model.open.first { $0.key == key } ?? row
        if answered[key] == nil { answeredOrder.append(key) }
        answered[key] = (listed, choice)
        reasons[key] = nil
    }

    private func submitPicked(_ choice: WorkflowQuestionChoice) {
        guard let row = model.selected else { return }
        submit(row, choice)
    }

    private func submit(_ row: WorkflowInboxRow, _ choice: WorkflowQuestionChoice) {
        guard let ask = row.ask, askOpen(ask), pending[ask.key] == nil, canAnswer else { return }
        let reason = reasons[ask.key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if choice.requireReason && reason.isEmpty {
            armed = (ask.key, choice.value)
            rebuildDetail()
            decision.focusReason()
            return
        }
        armed = nil
        let picksAtAnswer = picks
        errors[ask.key] = nil
        pending[ask.key] = choice.value
        rebuild()
        onAnswer?(ask.question.runId, ask.question.name, choice.value, reason.isEmpty ? nil : reason) { [weak self] error in
            guard let self else { return }
            self.pending[ask.key] = nil
            if let error {
                self.errors[ask.key] = error
                self.rebuild()
                return
            }
            self.markAnswered(row, choice.value)
            // Needs you is worked through, so it moves on; All runs stays on the run, which goes on.
            if !self.allRuns { self.advance(from: ask.key, picksAtAnswer: picksAtAnswer) } else { self.rebuild() }
        }
    }

    /// `advance` (:645-653): moves on only if the person picked nothing else meanwhile.
    private func advance(from key: String, picksAtAnswer: Int) {
        model = computeModel()
        guard !allRuns, picks == picksAtAnswer else { rebuild(); return }
        let next = WorkflowInboxLogic.next(model.queue, from: key) { $0 != key && self.stops($0) }
        picked = model.queue.first { $0.key == next }
        named = nil
        rebuild()
    }

    private func confirm() {
        guard let ask = model.ask, let armed, armed.key == ask.key, let choice = ask.view.choices.first(where: { $0.value == armed.choice }) else { return }
        submitPicked(choice)
    }

    func arm(_ n: Int) -> Bool {
        guard deciding, let ask = model.ask, let choice = ask.view.choices[safe: n - 1], pending[ask.key] == nil else { return false }
        armed = (ask.key, choice.value)
        rebuildDetail()
        if choice.requireReason && (reasons[ask.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { decision.focusReason() }
        return true
    }

    /// O: the run, read in the detail; for a question, shown in its place, or closed again.
    func toggleRun() {
        guard model.selected != nil else { return }
        if runLayer { closeRun(); return }
        reading = true
        if model.ask != nil { runOpen = true }
        rebuild()
    }

    private func closeRun() {
        runOpen = false
        rebuild()
        focusList()
    }

    /// `openReference` (WorkflowsPage.tsx:206-213): a thread opens as an agent's does; anything else shows over the run
    /// in its own view, or as the card for a kind with none. A pressed chip whose item shows closes it (`aria-pressed`).
    private func openLink(_ reference: WorkflowRunSubject) {
        if let thread = WorkflowInboxLogic.threadId(reference) {
            return openThread(WorkflowThreadTarget(threadId: thread, environmentId: nil))
        }
        let item = WorkflowLinkedItem.reference(kind: reference.kind, key: reference.key)
        if linked?.item == item { return closeLinked() }
        closeLinked(focus: false, rebuild: false)
        let state = model.selected.flatMap { matchingDetail($0.runId) }?.references.first { $0.kind == reference.kind && $0.key == reference.key }?.state
        let content: NSView
        if let view = linkedView?(reference) {
            content = view
        } else {
            let card = WorkflowReferenceCardView(reference, state: state)
            card.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
            content = card
        }
        showLinked(item, url: reference.url, content: content, page: linkedPage?(reference))
    }

    /// An agent's thread over the run (WorkflowThreadPane.tsx), composer included; the same thread again closes it.
    /// Without a view from the app it opens in the thread view.
    func openThread(_ target: WorkflowThreadTarget) {
        let item = WorkflowLinkedItem.thread(target)
        if linked?.item == item { return closeLinked() }
        closeLinked(focus: false, rebuild: false)
        guard let view = threadView?(target) else { rebuildDetail(); onOpenThread?(target); return }
        showLinked(item, url: nil, content: view, page: nil)
    }

    private func showLinked(_ item: WorkflowLinkedItem, url: String?, content: NSView, page: (() -> Void)?) {
        let v = WorkflowLinkedViewer(item: item, url: url, content: content, backTo: runLayer || model.ask == nil ? "run" : "question")
        v.onBack = { [weak self] in self?.closeLinked() }
        v.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
        v.onOpenPage = page
        v.onFocusChange = { [weak self] in DispatchQueue.main.async { self?.syncLegend() } }
        linked = v
        linkedRunId = model.selected?.runId
        detailPane.addSubview(v)
        feed.shownItem = item
        rebuildDetail()
        needsLayout = true
        window?.makeFirstResponder(v)
    }

    /// The issue's or pull request's view over the detail; nil shows the card. The app releases it on close.
    public var linkedView: ((WorkflowRunSubject) -> NSView?)?
    /// An agent's thread over the detail; nil opens the thread view instead (`onOpenThread`).
    public var threadView: ((WorkflowThreadTarget) -> NSView?)?
    /// `useOpenReferencePage` (WorkflowReferences.tsx:101-151): opens the item on its own page, nil for a kind with none.
    public var linkedPage: ((WorkflowRunSubject) -> (() -> Void)?)?
    public var onCloseLinked: (() -> Void)?
    private var linked: WorkflowLinkedViewer?
    private var linkedRunId: String?
    /// The viewer over the detail, for tests.
    var linkedViewer: WorkflowLinkedViewer? { linked }

    /// `rebuild` is false from inside `rebuildDetail`, which sets the feed itself, and before another item opens.
    func closeLinked(focus: Bool = true, rebuild: Bool = true) {
        guard let linked else { return }
        linked.removeFromSuperview()
        self.linked = nil
        feed.shownItem = nil
        onCloseLinked?()
        if rebuild { rebuildDetail() }
        if focus { window?.makeFirstResponder(self) }
    }

    // MARK: Keys (:716-887)

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty, let chars = event.charactersIgnoringModifiers else { return super.keyDown(with: event) }
        let move: (Int) -> Void = { step in
            self.pick(WorkflowInboxLogic.step(self.model.queue, from: self.model.current?.key, by: step, isOpen: self.stops))
        }
        switch event.keyCode {
        case 125: return move(1)
        case 126: return move(-1)
        case 121, 116:
            // The list's Page keys scroll the detail (:844-850).
            let scroll = runScroll.isHidden ? decision.scroll : runScroll
            if event.keyCode == 121 { scroll.scrollView.scrollPageDown(nil) } else { scroll.scrollView.scrollPageUp(nil) }
            return
        case 53:
            if linked != nil { closeLinked() } else if armed != nil { armed = nil; rebuildDetail() } else if runLayer { closeRun() } else if !wide && reading { reading = false; rebuild() } else { onEscape?() }
            return
        case 36, 76: return confirm()
        default: break
        }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "/": window?.makeFirstResponder(filterField)
        case "l":
            guard let sel = model.selected, let first = WorkflowInboxLogic.links(sel, references: matchingDetail(sel.ask?.question.runId ?? sel.runId)?.references.map(\.subject) ?? []).inApp.first else { return }
            openLink(first)
        case "r": if deciding { decision.focusReason() }
        case "o": toggleRun()
        default:
            if let n = Int(chars), (1...9).contains(n), arm(n) { return }
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {}

    private func syncLegend() {
        let responder = window?.firstResponder
        let area: WorkflowShortcutLegend.Area = filterFocused || reasonFocused ? .field
            : responder != nil && responder === linked ? .viewer : (responder === self || responder == nil || responder === window) ? .list : .page
        let links = model.selected.map { WorkflowInboxLogic.links($0, references: []).inApp.isEmpty == false } ?? false
        legend.set(area: area, back: area == .viewer && !runScroll.isHidden ? "run" : runLayer ? "decision" : "list", deciding: deciding, hasLinks: links)
        needsLayout = true
    }

    // MARK: The clock

    /// `useRunNowMs`: a run under way is told to the second while its feed shows; nothing ticks otherwise.
    private var tick: Timer?

    private func syncTick() {
        let live = window != nil && !isHiddenOrHasHiddenAncestor && !runScroll.isHidden
            && model.selected.flatMap { model.nodeById[$0.runId] }.map { $0.run.endedAt == nil } == true
        if live, tick == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let sel = self.model.selected else { return }
                    self.fillRun(sel, context: self.runLayer ? self.model.ask : nil)
                    self.needsLayout = true
                }
            }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common)
            tick = t
        } else if !live {
            tick?.invalidate()
            tick = nil
        }
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncTick() }
    override func viewDidHide() { super.viewDidHide(); syncTick() }
    override func viewDidUnhide() { super.viewDidUnhide(); syncTick() }

    // MARK: Layout

    override func layout() {
        super.layout()
        // The detail's back button and Back to the list depend on the width class.
        if builtWide != nil, builtWide != wide { rebuildDetail() }
        let w = bounds.width, h = bounds.height
        var top: CGFloat = 0
        if !problem.isHidden {
            problem.frame = NSRect(x: 0, y: 0, width: w, height: WorkflowProblemBar.height)
            top = WorkflowProblemBar.height
        }
        let legendH: CGFloat = wide ? WorkflowShortcutLegend.height : 0
        legend.isHidden = !wide
        legend.frame = NSRect(x: 0, y: h - legendH, width: w, height: legendH)
        let bodyH = max(0, h - top - legendH)
        // `md:w-[42%] md:max-w-[620px] md:min-w-[340px]`, narrow the full width while the list shows.
        let listW: CGFloat = wide ? min(620, max(340, (w * 0.42).rounded(.down))) : w
        listPane.isHidden = listHidden
        detailPane.isHidden = !wide && !listHidden
        listPane.frame = NSRect(x: 0, y: top, width: listW, height: bodyH)
        let dx = wide ? listW + 1 : 0
        detailPane.frame = NSRect(x: dx, y: top, width: max(0, w - dx), height: bodyH)
        layoutList()
        layoutDetail()
    }

    private func layoutList() {
        let w = listPane.bounds.width, h = listPane.bounds.height
        // `flex flex-wrap items-center gap-1.5 border-b px-2 py-1.5`, the filter `min-w-36 flex-1`.
        let selects = [workflowSelect, kindSelect, orderSelect].filter { !$0.isHidden }
        let widths = selects.map { ceil($0.intrinsicContentSize.width) }
        let fieldH: CGFloat = 28
        var filterW = w - 16 - widths.reduce(0) { $0 + $1 + 6 }
        var y: CGFloat = 6
        var x: CGFloat = 8
        if filterW < 144 { filterW = w - 16 }
        filterField.frame = NSRect(x: 8, y: y, width: filterW, height: fieldH)
        let kw = slashKey.intrinsicContentSize
        slashKey.frame = NSRect(x: 8 + filterW - 6 - kw.width, y: y + (fieldH - kw.height) / 2, width: kw.width, height: kw.height)
        x = 8 + filterW + 6
        for (s, sw) in zip(selects, widths) {
            if x + sw > w - 8 { x = 8; y += fieldH + 6 }
            s.frame = NSRect(x: x, y: y, width: sw, height: fieldH)
            x += sw + 6
        }
        let headerH = y + fieldH + 6
        let footerH: CGFloat = 32
        listScroll.frame = NSRect(x: 0, y: headerH + 1, width: w, height: max(0, h - headerH - 1 - footerH - 1))
        let cw = max(0, w - 24 - (skippedButton.isHidden ? 0 : skippedButton.fittingSize.width + 12))
        counts.frame = NSRect(x: 12, y: h - footerH + 8, width: cw, height: 16)
        if !skippedButton.isHidden {
            let bw = skippedButton.fittingSize.width
            skippedButton.frame = NSRect(x: w - 12 - bw, y: h - footerH + 4, width: bw, height: 24)
        }
        // Rows `h-8`, the list `paddingTop: 4, paddingBottom: 4`.
        var ry: CGFloat = 4
        if !emptyLine.isHidden {
            emptyLine.frame = NSRect(x: 12, y: 32, width: w - 24, height: 16)
            ry = 80
        }
        for r in rowViews {
            r.frame = NSRect(x: 0, y: ry, width: w, height: WorkflowInboxRowView.height)
            ry += WorkflowInboxRowView.height
        }
        listDocument.frame = NSRect(x: 0, y: 0, width: w, height: max(listScroll.bounds.height, ry + 4))
        dividers = (headerH, h - footerH - 1)
    }

    private var dividers: (top: CGFloat, bottom: CGFloat) = (0, 0)

    private func layoutDetail() {
        let w = detailPane.bounds.width, h = detailPane.bounds.height
        decision.frame = detailPane.bounds
        linked?.frame = detailPane.bounds
        if let state {
            if ThemeRuntime.isDither(dark: effectiveAppearance.isDark) { state.frame = detailPane.bounds } else {
                let size = state.fittingSize
                let sw = min(size.width, w)
                state.frame = NSRect(x: (w - sw) / 2, y: (h - size.height) / 2, width: sw, height: size.height)
            }
        }
        // The run covers the question's header and body; the decision below stays.
        let runFrame = runLayer ? decision.coverFrame : detailPane.bounds
        runScroll.frame = runFrame
        let rw = runFrame.width
        // `w-full px-5 pt-5 pb-10` (WorkflowRunFeed.tsx:509 at 6347): a wide window gives the run its whole width (afa3003f7d).
        let fw = rw
        feed.wide = rw >= 672
        let x = (rw - fw) / 2 + 20, inner = max(0, fw - 40)
        var y: CGFloat = 20
        if !runContext.isHidden {
            let ch = runContext.height
            runContext.frame = NSRect(x: x, y: y, width: inner, height: ch)
            y += ch + 12
        }
        if !backToList.isHidden {
            let bw = backToList.fittingSize.width
            backToList.frame = NSRect(x: x - 10, y: y, width: bw, height: 28)
            y += 28 + 8
        }
        let fh = feed.height(forWidth: inner)
        feed.frame = NSRect(x: x, y: y, width: inner, height: fh)
        runDocument.frame = NSRect(x: 0, y: 0, width: rw, height: max(runScroll.bounds.height, y + fh + 40))
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        let lp = listPane.frame
        if !listPane.isHidden {
            if wide { NSRect(x: lp.maxX, y: lp.minY, width: 1, height: lp.height).fill() }
            NSRect(x: 0, y: lp.minY + dividers.top, width: lp.width, height: 1).fill()
            NSRect(x: 0, y: lp.minY + dividers.bottom, width: lp.width, height: 1).fill()
        }
        if !legend.isHidden { NSRect(x: 0, y: legend.frame.minY - 1, width: bounds.width, height: 1).fill() }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; needsLayout = true }
}

// MARK: - A row

/// `InboxRowItem` (WorkflowInbox.tsx:1482-1561): what it is, its title, its run's progress, where it stands, since when.
final class WorkflowInboxRowView: DSView {
    static let height: CGFloat = 32
    private var glyph = IconView(name: .workflow, size: 14, strokeColor: Themed.color(\.mutedForeground))
    private var glyphName: IconName = .workflow
    private let spinner = SpinnerView(size: .sm)
    private let title = LabelView("", font: DSFont.ui(14), color: Themed.color(\.foreground))
    private let strike = DSView()
    private let track = WorkflowRunTrackView()
    private let phase = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let age = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private(set) var key: String?
    private var current = false
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.lineHeight = 20
        for l in [phase, age] { l.lineHeight = 16 }
        age.alignment = .right
        strike.wantsLayer = true
        for v in [glyph, spinner, title, strike, track, phase, age] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    func set(_ row: WorkflowInboxRow, node: WorkflowRunNode?, kindLabel: String, asks: Bool, current: Bool, answered: String?,
             pending: String?, failed: Bool, nowMs: Int64) {
        key = row.key
        self.current = current
        let name: IconName = answered != nil ? .check : row.item == .pr ? .gitPullRequestArrow : row.item == .issue ? .circleDot : .workflow
        if name != glyphName {
            glyph.removeFromSuperview()
            glyph = IconView(name: name, size: 14, strokeColor: Themed.color(\.mutedForeground))
            addSubview(glyph)
            glyphName = name
        }
        glyph.strokeColor = answered != nil ? Themed.color(\.successForeground) : Themed.color(\.mutedForeground)
        glyph.isHidden = pending != nil && answered == nil
        spinner.isHidden = !glyph.isHidden
        title.text = row.title
        title.color = answered != nil ? Themed.color(\.mutedForeground) : Themed.color(\.foreground)
        strike.isHidden = answered == nil
        track.isHidden = node == nil
        if let node { track.set(node) }
        if answered != nil || pending != nil || asks || node == nil {
            phase.text = answered ?? pending ?? kindLabel
            phase.color = failed ? Themed.color(\.destructive) : asks && pending == nil ? Themed.color(\.warningForeground) : Themed.color(\.mutedForeground)
            age.text = (row.ask?.question.askedAt ?? row.run?.updatedAt).map { TimestampFormat.formatRelativeTimeLabel($0, nowMs: nowMs) } ?? ""
        } else if let node {
            let p = WorkflowInboxLogic.phase(node, nowMs: nowMs)
            phase.text = p.text
            phase.color = Self.toneText(p.tone)
            age.text = TimestampFormat.formatRelativeTimeLabel(p.since, nowMs: nowMs)
        }
        setAccessibilityLabel("\(row.title), \(phase.text), \(age.text)")
        setAccessibilitySelected(current)
        needsLayout = true
        needsDisplay = true
    }

    /// `WORKFLOW_TONE_TEXT` (WorkflowRunProgress.tsx:21-27).
    static func toneText(_ tone: WorkflowRunTone) -> NSColor {
        switch tone {
        case .input: Themed.color(\.warningForeground)
        case .failed: Themed.color(\.destructive)
        case .working: Themed.color(\.foreground)
        case .quiet, .done: Themed.color(\.mutedForeground)
        }
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // `gap-2 border-l-2 pr-3 pl-2.5`: content from 12, the age `w-16`, the phase `w-28`, the track `w-14`.
        let h = bounds.height, w = bounds.width
        var right = w - 12
        age.frame = NSRect(x: right - 64, y: (h - 16) / 2, width: 64, height: 16)
        right -= 64 + 8
        phase.frame = NSRect(x: right - 112, y: (h - 16) / 2, width: 112, height: 16)
        right -= 112 + 8
        if !track.isHidden {
            track.frame = NSRect(x: right - 56, y: (h - 12) / 2, width: 56, height: 12)
            right -= 56 + 8
        }
        glyph.frame = NSRect(x: 12, y: (h - 14) / 2, width: 14, height: 14)
        spinner.frame = glyph.frame
        let tx: CGFloat = 12 + 14 + 8
        title.frame = NSRect(x: tx, y: (h - 20) / 2, width: max(0, right - tx), height: 20)
        let sw = min(ceil(title.textWidth), title.frame.width)
        strike.frame = NSRect(x: tx, y: (h / 2).rounded(), width: sw, height: 1)
        strike.layer?.backgroundColor = Themed.color(\.mutedForeground).cgColor
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDark
        if ThemeRuntime.isDither(dark: dark) {
            // Redesign: the current row is a selected tile inside the pane, with no edge bar.
            guard current || hovered else { return }
            RedesignTokens.State.fill(current ? RedesignTokens.State.selected : RedesignTokens.State.hover, dark: dark).setFill()
            let r = RedesignTokens.Radius.control
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: r, yRadius: r).fill()
            return
        }
        if current {
            // `border-l-primary bg-accent`.
            Themed.color(\.accent).setFill()
            bounds.fill()
            Themed.color(\.primary).setFill()
            NSRect(x: 0, y: 0, width: 2, height: bounds.height).fill()
        } else if hovered {
            Themed.color(\.accent, 0.5).setFill()
            bounds.fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; needsLayout = true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// `WorkflowRunTrack` (WorkflowRunProgress.tsx:30-60): a run's steps as eight dots, done ones filled, the one it is on ringed.
final class WorkflowRunTrackView: DSView {
    private var filled = 0
    private var ended = false
    private var tone: WorkflowRunTone = .quiet

    func set(_ node: WorkflowRunNode) {
        let t = WorkflowInboxLogic.track(node)
        filled = t.filled; ended = t.ended; tone = WorkflowRuns.state(node).tone
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    static func dot(_ tone: WorkflowRunTone) -> NSColor {
        switch tone {
        case .input: Themed.color(\.warning)
        case .failed: Themed.color(\.destructive)
        case .working: Themed.color(\.info)
        case .quiet: Themed.color(\.mutedForeground)
        case .done: Themed.color(\.success)
        }
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midY
        // `absolute inset-x-0.5 h-px bg-border`.
        Themed.color(\.border).setFill()
        NSRect(x: 2, y: mid - 0.5, width: bounds.width - 4, height: 1).fill()
        let slots = WorkflowInboxLogic.slots
        // `justify-between`: the outer dots touch the edges; the ringed one is 8pt, the rest 6pt.
        let step = (bounds.width - 6) / CGFloat(slots - 1)
        for i in 0..<slots {
            let cx = 3 + CGFloat(i) * step
            if !ended && i == filled {
                let ring = NSBezierPath(ovalIn: NSRect(x: cx - 5, y: mid - 5, width: 10, height: 10))
                ring.lineWidth = 2
                Self.dot(tone).withAlphaComponent(0.5).setStroke()
                ring.stroke()
                Self.dot(tone).setFill()
                NSBezierPath(ovalIn: NSRect(x: cx - 2.5, y: mid - 2.5, width: 5, height: 5)).fill()
            } else if i < filled {
                (ended ? Self.dot(tone) : Themed.color(\.foreground, 0.7)).setFill()
                NSBezierPath(ovalIn: NSRect(x: cx - 3, y: mid - 3, width: 6, height: 6)).fill()
            } else {
                let p = NSBezierPath(ovalIn: NSRect(x: cx - 2.5, y: mid - 2.5, width: 5, height: 5))
                Themed.color(\.background).setFill()
                p.fill()
                Themed.color(\.border).setStroke()
                p.lineWidth = 1
                p.stroke()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - Bars around the list

/// The definition problem bar (WorkflowInbox.tsx:965-983).
final class WorkflowProblemBar: DSView {
    static let height: CGFloat = 41
    private let lead = LabelView("A workflow file has a problem.", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.destructive))
    private let rest = LabelView("The last version that did keeps running.", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    let open = ButtonView("Open the file", variant: .outline, size: .xs)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [lead, rest] { l.lineHeight = 16 }
        for v in [lead, rest, open] as [NSView] { addSubview(v) }
        setAccessibilityRole(.group)
        setAccessibilityLabel("A workflow file has a problem.")
    }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let bw = open.fittingSize.width
        open.frame = NSRect(x: bounds.width - 16 - bw, y: 8, width: bw, height: 24)
        let lw = ceil(lead.textWidth) + 1
        lead.frame = NSRect(x: 16, y: 12, width: lw, height: 16)
        rest.frame = NSRect(x: 16 + lw + 4, y: 12, width: max(0, bounds.width - 16 - lw - 4 - bw - 28), height: 16)
    }

    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        (redesign ? RedesignTokens.Card.fill : Themed.color(\.destructive, 0.04)).setFill()
        bounds.fill()
        (redesign ? RedesignTokens.Card.border : Themed.color(\.border)).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// `ShortcutLegend` (WorkflowInbox.tsx:2162-2270): the keys that work where focus is now, and only those.
final class WorkflowShortcutLegend: DSView {
    enum Area { case list, field, page, viewer }
    static let height: CGFloat = 29
    private var items: [(keys: [KbdView], label: LabelView)] = []
    private var signature = ""

    func set(area: Area, back: String, deciding: Bool, hasLinks: Bool) {
        var hints: [([String], String)]
        switch area {
        case .field: hints = [(["Esc"], "back to the list")]
        case .page: hints = [(["J", "K"], "move")]
        // :2189-2201.
        case .viewer: hints = [(["↑", "↓"], "scroll"), (["Tab"], "its controls"), (["J", "K"], "move"), (["Esc"], "back to the \(back)")]
        case .list:
            hints = [(["J", "K"], "move")]
            if deciding { hints += [(["1–9"], "pick a choice"), (["Enter"], "confirm"), (["Esc"], back == "decision" ? "back to the decision" : "cancel")] }
            if hasLinks { hints.append((["L"], "open linked item")) }
            if deciding { hints.append((["R"], "reason")) }
            hints += [(["O"], deciding ? "open run" : "read the run"), (["/"], "filter")]
        }
        let sig = hints.map { $0.0.joined() + $0.1 }.joined(separator: "|")
        guard sig != signature else { return }
        signature = sig
        items.forEach { i in i.keys.forEach { $0.removeFromSuperview() }; i.label.removeFromSuperview() }
        items = hints.map { keys, text in
            let k = keys.map { KbdView($0) }
            let l = LabelView(text, font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
            l.lineHeight = 16
            k.forEach(addSubview); addSubview(l)
            return (k, l)
        }
        setAccessibilityLabel("Keyboard shortcuts")
        needsLayout = true
    }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        // `gap-x-4 px-3 py-1.5`, each hint `gap-1`.
        var x: CGFloat = 12
        for item in items {
            for k in item.keys {
                let s = k.intrinsicContentSize
                k.frame = NSRect(x: x, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
                x += s.width + 4
            }
            let lw = ceil(item.label.textWidth) + 1
            item.label.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: lw, height: 16)
            x += lw + 16
        }
    }
}

// MARK: - The run in place of its question

/// `RunContext` (WorkflowInbox.tsx:1874-1910): the way back to the decision, and the question where it says more than
/// the run's title.
final class WorkflowRunContextView: DSView {
    private let back = ButtonView("Back to decision", icon: .arrowLeft, variant: .ghost, size: .compact)
    private let line = WorkflowWordsRow()
    var onBack: (() -> Void)?
    let height: CGFloat = 28 + 2 + 16

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // `<Kbd>Esc</Kbd>` is a child of the Button (:1889-1893).
        back.accessory = KbdView("Esc")
        back.action = { [weak self] in self?.onBack?() }
        for v in [back, line] as [NSView] { addSubview(v) }
    }

    func set(_ ask: WorkflowInboxAsk, kindLabel: String, runTitle: String, nowMs: Int64) {
        let asks = ask.view.title.trimmingCharacters(in: .whitespaces) == runTitle.trimmingCharacters(in: .whitespaces) ? nil : ask.view.title
        line.parts = [kindLabel] + (asks.map { [$0] } ?? []) + ["·", "asked \(TimestampFormat.formatRelativeTimeLabel(ask.question.askedAt, nowMs: nowMs))"]
        needsLayout = true
    }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let bw = back.fittingSize.width
        back.frame = NSRect(x: -10, y: 0, width: bw, height: 28)
        line.frame = NSRect(x: 0, y: 30, width: bounds.width, height: 16)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
