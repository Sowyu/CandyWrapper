import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// `SidebarHostPressureWarning` (SidebarHostPressureWarning.tsx:47-332 at 6316): one warning icon in the sidebar's
/// footer row while a connected machine is stalling, so warnings never shift the thread list. Its popover explains the
/// problem, lists the heaviest agents, and hides the notice until it clears, for an hour or until tomorrow.
public enum HostPressureWarning {
    /// What the app tells the popover about each agent row's thread (`HostPressureAgentRow`, :287-331): its title,
    /// opening it, and Force stop where the machine offers `threadForceStop` and lets this session operate
    /// (useForceStopThread.ts:17-27). `forceStop` calls back once the request settles.
    @MainActor public struct Threads {
        public var title: (_ environmentId: String, _ threadId: String) -> String? = { _, _ in nil }
        public var open: ((_ environmentId: String, _ threadId: String) -> Void)?
        public var canForceStop: (_ environmentId: String) -> Bool = { _ in false }
        public var forceStop: ((_ environmentId: String, _ threadId: String, _ done: @escaping @MainActor () -> Void) -> Void)?
        public init() {}
    }

    /// The row's name: the thread's title, else the agent, marked shared when no thread owns it (:298-300).
    public static func agentName(_ agent: HostPressure.Agent, title: String?) -> String {
        title ?? (agent.threadId == nil ? "\(agent.agent) (shared)" : agent.agent)
    }

    /// One machine with warnings showing, most actionable first.
    public struct Strained: Equatable {
        public var environmentId: String
        public var label: String
        public var pressure: HostPressure
        public var kinds: [HostPressure.Kind]
        public init(environmentId: String, label: String, pressure: HostPressure, kinds: [HostPressure.Kind]) {
            self.environmentId = environmentId; self.label = label; self.pressure = pressure; self.kinds = kinds
        }
    }

    /// Overload covers CPU and storage stalls, which share one title.
    static func titleGroup(_ kind: HostPressure.Kind) -> HostPressure.Kind { kind == .io ? .cpu : kind }

    /// The icon's tooltip and label: the one machine's first problem, or a count.
    public static func title(_ strained: [Strained]) -> String {
        if strained.count == 1, let only = strained.first, let kind = only.kinds.first { return kindTitle(kind, only.label) }
        let count = strained.count
        let groups = Set(strained.compactMap { $0.kinds.first.map(titleGroup) })
        if groups.count > 1 { return "\(count) machines need attention" }
        switch groups.first {
        case .memory?: return "\(count) machines are low on memory"
        case .disk?: return "\(count) machines are almost out of disk space"
        default: return "\(count) machines are overloaded"
        }
    }

    public static func kindTitle(_ kind: HostPressure.Kind, _ name: String?) -> String {
        switch kind {
        case .memory: name.map { "\($0) is low on memory" } ?? "Low on memory"
        case .disk: name.map { "\($0) is almost out of disk space" } ?? "Almost out of disk space"
        case .cpu, .io: name.map { "\($0) is overloaded" } ?? "Machine overloaded"
        }
    }

    /// Without one machine's reading, the disk text leaves out the free space.
    public static func explanation(_ kind: HostPressure.Kind, _ pressure: HostPressure?, bytes: (Double) -> String) -> String {
        switch kind {
        case .memory:
            if let macOS = pressure?.macOS { return macOSMemoryMessage(macOS, bytes: bytes) }
            return "Agents keep waiting while the system frees up memory, so they may stop responding. Stopping the largest agent helps the rest."
        case .disk:
            guard let free = pressure?.diskFreeBytes else { return "Agents fail once the disk is full. Remove worktrees you no longer need." }
            return "\(bytes(free)) left where T3 Code keeps its data and worktrees. Agents fail once it is full. Remove worktrees you no longer need."
        case .cpu: return "Work waits for a free CPU most of the time, so agents and builds run slowly."
        case .io: return "Work waits on disk reads and writes most of the time, so agents run slowly."
        }
    }

    /// `macOSMemoryMessage` (hostPressureDismissals.ts).
    public static func macOSMemoryMessage(_ memory: HostPressure.MacOSMemory, bytes: (Double) -> String) -> String {
        guard let agentBytes = memory.agentBytes else { return "macOS can include local agents and their tools in T3 Code’s memory total." }
        return "Local agents and their tools use about \(bytes(agentBytes)). macOS can include this in T3 Code’s memory total."
    }

    /// `useThreadHostPressureNote` (SidebarThreadHostPressure.tsx:14-33): each culprit thread's note on a connected
    /// machine, keyed by the scoped thread id.
    public static func threadNotes(_ pressures: [(environmentId: String, pressure: HostPressure)],
                                   bytes: (Double) -> String) -> [ThreadId: String] {
        var notes: [ThreadId: String] = [:]
        for (env, pressure) in pressures {
            for agent in pressure.heaviestAgents {
                guard let id = agent.threadId, pressure.culprit(threadId: id) != nil else { continue }
                let use = usage(agent, rankedByMemory: pressure.rankedByMemory, bytes: bytes)
                notes[ThreadId(id).scoped(to: env)] = pressure.rankedByMemory
                    ? "Using \(use) while this machine is low on memory. Stopping it helps the rest."
                    : "Using \(use) while this machine is overloaded. Stopping it helps the rest."
            }
        }
        return notes
    }

    /// `hostPressureAgentUsage`: memory or cores, whichever the server ranked by.
    public static func usage(_ agent: HostPressure.Agent, rankedByMemory: Bool, bytes: (Double) -> String) -> String {
        guard !rankedByMemory, let cores = agent.cpuCores else { return bytes(agent.memoryBytes) }
        let n = cores.rounded() == cores ? String(Int(cores)) : String(format: "%g", cores)
        return cores == 1 ? "\(n) core" : "\(n) cores"
    }
}

/// The footer's warning button: `SidebarMenuButton size="icon"` with `TriangleAlertIcon` in `text-warning-foreground`.
public final class SidebarHostPressureButton: DSView {
    /// A "Dismiss notice" choice, for the kinds the popover showed.
    public var onHide: ((HostPressureDismissal.Hide) -> Void)?
    public var threads = HostPressureWarning.Threads()
    public private(set) var strained: [HostPressureWarning.Strained] = []
    private let button = SidebarMenuButtonView("", size: .icon)
    private let glyph = IconView(name: .triangleAlert, size: 16)
    private var popup: OpenPopup?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(button)
        button.addSubview(glyph)
        button.action = { [weak self] in self?.togglePopover() }
        isHidden = true
        restyle()
    }

    public func update(_ strained: [HostPressureWarning.Strained]) {
        guard strained != self.strained else { return }
        self.strained = strained
        if isHidden != strained.isEmpty {
            isHidden = strained.isEmpty
            superview?.needsLayout = true
        }
        let title = strained.isEmpty ? "" : HostPressureWarning.title(strained)
        button.setAccessibilityLabel(title)
        button.setTooltip(title)
        if strained.isEmpty { closePopover() }
    }

    public override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() { glyph.strokeColor = Themed.color(\.warningForeground) }

    public override func layout() {
        super.layout()
        button.frame = bounds
        glyph.frame = NSRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    // MARK: Popover (`PopoverPopup side="top" align="end" padding="compact" width="md"`)

    func togglePopover() {
        if popup != nil { closePopover(); return }
        guard !strained.isEmpty, let host = popupHost else { return }
        let body = HostPressurePopoverView(strained, canHideUntilClear: HostPressureDismissal.canHideUntilClear(strained.map(\.pressure)),
                                           threads: threads)
        body.onHide = { [weak self] choice in
            self?.closePopover()
            self?.onHide?(choice)
        }
        body.onOpen = { [weak self] env, thread in
            self?.closePopover()
            self?.threads.open?(env, thread)
        }
        popup = host.open(PopoverView(content: body, padding: .compact, width: .md), trigger: button,
                          placement: PopupPlacement(side: .top, align: .end, sideOffset: 4), motion: .popover)
        popup?.onClose = { [weak self] in self?.popup = nil }
    }

    func closePopover() {
        guard let open = popup else { return }
        popup = nil
        window.map { PopupHost.host(for: $0).close(open, returnFocus: false) }
    }

    /// The open popover's lines, for tests.
    var popoverTexts: [String]? { popoverBody?.texts }
    var popoverBody: HostPressurePopoverView? { (popup?.content as? PopoverView)?.content as? HostPressurePopoverView }
}

/// `InlineButton` (ui/button.tsx:111-129 at 6316) in a `text-xs` line: medium weight, underlined on hover, `tone`
/// `default` in the foreground or `muted` turning foreground on hover, and 64% while disabled.
final class HostPressureInlineButton: ControlView {
    let label = LabelView("", font: DSFont.ui(12, weight: .medium))
    private let muted: Bool
    var title: String {
        get { label.text }
        set { label.text = newValue; setAccessibilityLabel(newValue); needsLayout = true }
    }

    init(_ title: String, muted: Bool) {
        self.muted = muted
        super.init(frame: .zero)
        scalesWhenPressed = false
        label.lineHeight = 16
        label.truncates = true
        addSubview(label)
        setAccessibilityRole(.button)
        self.title = title
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var naturalWidth: CGFloat { ceil(label.textWidth) + 1 }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    private func restyle() {
        let hot = state.hovered && state.enabled
        label.color = Themed.color(muted && !hot ? \.mutedForeground : \.popoverForeground)
        label.underlineDecoration = hot || state.focusVisible ? (2, 1) : nil
        alphaValue = state.enabled ? 1 : 0.64
    }
    override func layout() { super.layout(); label.frame = bounds }
    override func resetCursorRects() { if state.enabled { addCursorRect(bounds, cursor: .pointingHand) } }
}

/// The popover's body, 294pt wide (`width="md"` less its border and `px-3`): the explanations, each machine's agents, then the
/// "Dismiss notice" group.
final class HostPressurePopoverView: DSView {
    var onHide: ((HostPressureDismissal.Hide) -> Void)?
    var onOpen: ((_ environmentId: String, _ threadId: String) -> Void)?
    private(set) var texts: [String] = []
    /// Each agent row's Force stop, by thread, for tests.
    private(set) var forceStops: [String: HostPressureInlineButton] = [:]
    private var rows: [(NSView, CGFloat)] = []
    private let width: CGFloat = 320 - 2 - 24

    init(_ strained: [HostPressureWarning.Strained], canHideUntilClear: Bool, threads: HostPressureWarning.Threads = .init()) {
        super.init(frame: .zero)
        let bytes = DiagnosticsFormat.bytes
        let fg = Themed.color(\.popoverForeground)
        let muted = Themed.color(\.mutedForeground)
        /// `title` is `PopoverTitle`'s `font-semibold leading-none`, explanations are `max-w-64`; the text block holds Redesign's chrome at 500.
        func text(_ s: String, size: CGFloat, medium: Bool = false, title: Bool = false, color: NSColor, line: CGFloat, gap: CGFloat, width: CGFloat? = nil) {
            let t = TextBlockView(s, font: DSFont.ui(size, weight: title ? .semibold : medium ? .medium : .regular), lineHeight: line, color: color)
            add(t, height: t.height(forWidth: width ?? self.width), gap: gap, width: width)
            texts.append(s)
        }
        func explain(_ kinds: [HostPressure.Kind], _ pressure: HostPressure?, _ name: String?) {
            for (i, kind) in kinds.enumerated() {
                let first = i == 0
                if first || HostPressureWarning.titleGroup(kinds[i - 1]) != HostPressureWarning.titleGroup(kind) {
                    text(HostPressureWarning.kindTitle(kind, name), size: 14, title: true, color: fg, line: 14, gap: first ? 0 : 12)
                }
                text(HostPressureWarning.explanation(kind, pressure, bytes: bytes), size: 11, color: muted, line: 16, gap: 4, width: 256)
            }
        }
        func agents(_ entry: HostPressureWarning.Strained) {
            // `flex items-center gap-2 text-xs`: the name (a link to its thread when it has one), the usage, then
            // Force stop (SidebarHostPressureWarning.tsx:301-330 at 6316).
            let env = entry.environmentId
            let canForceStop = threads.canForceStop(env) && threads.forceStop != nil
            for (i, agent) in entry.pressure.heaviestAgents.enumerated() {
                let row = DSView()
                let text = HostPressureWarning.agentName(agent, title: agent.threadId.flatMap { threads.title(env, $0) })
                let use = LabelView(HostPressureWarning.usage(agent, rankedByMemory: entry.pressure.rankedByMemory, bytes: bytes),
                                    font: DSFont.ui(12).monospacedDigits, color: muted)
                use.lineHeight = 16
                var right = width
                var stopText = ""
                if let thread = agent.threadId, canForceStop {
                    let stop = HostPressureInlineButton("Force stop", muted: true)
                    stop.action = { [weak stop] in
                        guard let stop, stop.isEnabled else { return }
                        stop.isEnabled = false
                        stop.title = "Force stopping..."
                        let w = stop.naturalWidth
                        stop.frame = NSRect(x: stop.frame.maxX - w, y: 0, width: w, height: 16)
                        threads.forceStop?(env, thread) { [weak stop] in
                            guard let stop else { return }
                            stop.isEnabled = true
                            stop.title = "Force stop"
                            let w = stop.naturalWidth
                            stop.frame = NSRect(x: stop.frame.maxX - w, y: 0, width: w, height: 16)
                        }
                    }
                    let sw = stop.naturalWidth
                    stop.frame = NSRect(x: right - sw, y: 0, width: sw, height: 16)
                    row.addSubview(stop)
                    forceStops[thread] = stop
                    right -= sw + 8
                    stopText = " Force stop"
                }
                let uw = ceil(use.textWidth)
                use.frame = NSRect(x: right - uw, y: 0, width: uw, height: 16)
                row.addSubview(use)
                let nameRoom = max(0, right - uw - 8)
                if let thread = agent.threadId {
                    let link = HostPressureInlineButton(text, muted: false)
                    link.action = { [weak self] in self?.onOpen?(env, thread) }
                    link.frame = NSRect(x: 0, y: 0, width: min(link.naturalWidth, nameRoom), height: 16)
                    row.addSubview(link)
                } else {
                    let name = LabelView(text, font: DSFont.ui(12), color: fg)
                    name.lineHeight = 16
                    name.truncates = true
                    name.frame = NSRect(x: 0, y: 0, width: nameRoom, height: 16)
                    row.addSubview(name)
                }
                add(row, height: 16, gap: i == 0 ? 8 : 4)
                texts.append(text + " " + use.text + stopText)
            }
        }
        if strained.count == 1, let only = strained.first {
            explain(only.kinds, only.pressure, only.label)
            agents(only)
        } else {
            let kinds = HostPressure.Kind.allCases.filter { kind in strained.contains { $0.kinds.contains(kind) } }
            explain(kinds, nil, nil)
            for entry in strained {
                divider()
                text(entry.label, size: 12, medium: true, color: fg, line: 16, gap: 8)
                if kinds.count > 1 {
                    var seen: [String] = []
                    for t in entry.kinds.map({ HostPressureWarning.kindTitle($0, nil) }) where !seen.contains(t) { seen.append(t) }
                    text(seen.joined(separator: " · "), size: 11, color: muted, line: 16, gap: 2)
                }
                if entry.kinds.contains(.memory), let macOS = entry.pressure.macOS {
                    text(HostPressureWarning.macOSMemoryMessage(macOS, bytes: bytes), size: 11, color: muted, line: 16, gap: 4)
                }
                agents(entry)
            }
        }
        // `mt-3 border-t pt-2`, "Dismiss notice", then `-mx-2 mt-1` ghost compact buttons.
        divider()
        text("Dismiss notice", size: 12, color: muted, line: 16, gap: 8)
        var choices: [(HostPressureDismissal.Hide, IconName, String)] = []
        if canHideUntilClear { choices.append((.untilClear, .circleCheck, "Until it clears")) }
        choices += [(.hour, .clock, "For 1 hour"), (.tomorrow, .calendarClock, "Until tomorrow")]
        for (i, choice) in choices.enumerated() {
            let b = ButtonView(choice.2, icon: choice.1, variant: .ghost, size: .compact)
            b.justifiesBetween = true // the label is `me-auto`
            b.action = { [weak self] in self?.onHide?(choice.0) }
            add(b, height: 28, gap: i == 0 ? 4 : 0, inset: -8)
            texts.append(choice.2)
        }
    }

    /// `mt-3 border-t border-border/60`.
    private func divider() {
        let line = SeparatorView()
        line.alphaValue = 0.6
        add(line, height: 1, gap: 12)
    }

    private func add(_ view: NSView, height: CGFloat, gap: CGFloat, inset: CGFloat = 0, width: CGFloat? = nil) {
        let y = (rows.last.map { $0.0.frame.maxY } ?? 0) + (rows.isEmpty ? 0 : gap)
        view.frame = NSRect(x: inset, y: y, width: (width ?? self.width) - 2 * inset, height: height)
        addSubview(view)
        rows.append((view, height))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: rows.last.map { $0.0.frame.maxY } ?? 0) }
}
