import AppKit
import DesignSystem
import T3Protocol

public enum ThreadServerPresentation {
    /// T3 3814 portDiscoveryState.ts: thread ownership can come from its terminal or agent.
    public static func servers(_ servers: [DiscoveredLocalServer], threadId: String) -> [DiscoveredLocalServer] {
        servers.filter { $0.terminal?.threadId == threadId || $0.agent?.threadId == threadId }
    }
    /// The forward comes first, so a narrow card truncates the less useful parts (ThreadServersPanel.tsx:300-316 at 6316).
    public static func source(_ server: DiscoveredLocalServer, forwardedTo: Int? = nil) -> String {
        ([forwardedTo.map { "Forwarded to :\($0)" }, server.terminal == nil ? "Agent" : "Terminal", server.processName] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }
    public static func opensExternally(modifiers: NSEvent.ModifierFlags, button: Int) -> Bool {
        modifiers.contains(.command) || modifiers.contains(.control) || button == 2
    }
    /// T3 3814 preview.ts:322-326. Never form a command for an unsupported host or an unknown process.
    public static func stopInput(_ server: DiscoveredLocalServer, supported: Bool, permitted: Bool) -> JSONValue? {
        guard supported, permitted, let pid = server.pid, pid > 0, (1...65535).contains(server.port) else { return nil }
        return .object(["pid": .number(Double(pid)), "port": .number(Double(server.port))])
    }
}

/// T3 3814 ThreadServersPanel.tsx:69-177. Source stays visible beside Stop, and Cmd-click opens externally.
public final class ThreadServersView: DSView {
    public var onOpen: ((DiscoveredLocalServer, Bool) -> Void)?
    public var onStop: ((DiscoveredLocalServer) -> Void)?
    /// Starts the server's forward, or stops the one it has.
    public var onToggleForward: ((DiscoveredLocalServer) -> Void)?
    public var onHeightChange: (() -> Void)?
    public private(set) var servers: [DiscoveredLocalServer] = []
    private var rows: [ThreadServerRow] = []
    private let heading = LabelView("Servers", font: DSFont.ui(11, weight: .medium), color: Themed.color(\.mutedForeground))
    public var isEmpty: Bool { servers.isEmpty }
    /// `SERVER_PAGE_COUNT` (4928 ThreadServersPanel.tsx, #28684): four rows, then "Show N more" pages four at a time.
    static let pageCount = 4
    private var visibleCount = ThreadServersView.pageCount
    private let pager = DetailsRowControl(kind: .row)
    private var shownRows: Int { min(rows.count, visibleCount) }
    private var showsPager: Bool { servers.count > Self.pageCount }
    /// The rows past the first page (`data-thread-details-server-overflow`), left out of the card's density fit.
    public var overflowHeight: CGFloat { CGFloat(max(0, shownRows - Self.pageCount)) * 44 }
    public var preferredHeight: CGFloat { isEmpty ? 0 : 8 + 20 + CGFloat(shownRows) * 44 + (showsPager ? 32 : 0) + 8 }
    private var supportsStop = false, canOpen = false, canStop = false
    private var stopping: String?
    private var forwarding = Forwarding()

    /// What the cable button needs: whether the thread's machine is another one that may forward, this Mac's port per
    /// forwarded one, and the port whose forward is starting or stopping.
    public struct Forwarding: Equatable {
        public var allowed: Bool
        public var localPorts: [Int: Int]
        public var busyPort: Int?
        public init(allowed: Bool = false, localPorts: [Int: Int] = [:], busyPort: Int? = nil) {
            self.allowed = allowed; self.localPorts = localPorts; self.busyPort = busyPort
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heading.lineHeight = 16
        addSubview(heading)
        pager.action = { [weak self] in
            guard let self else { return }
            let height = self.preferredHeight
            self.visibleCount = self.servers.count > self.visibleCount ? self.visibleCount + Self.pageCount : Self.pageCount
            self.updatePager()
            if self.preferredHeight != height { self.onHeightChange?() }
        }
        addSubview(pager)
    }

    private func updatePager() {
        let hidden = max(0, servers.count - visibleCount)
        pager.isHidden = !showsPager
        pager.icons = [(hidden > 0 ? IconName.chevronDown : .chevronUp).definition]
        pager.text = hidden > 0 ? "Show \(min(hidden, Self.pageCount)) more" : "Show less"
        for (i, row) in rows.enumerated() { row.isHidden = i >= visibleCount }
        needsLayout = true
    }
    public func configure(servers: [DiscoveredLocalServer], supportsStop: Bool, canOpen: Bool, canStop: Bool, stopping: String?,
                          forwarding: Forwarding = Forwarding()) {
        guard self.servers != servers || self.supportsStop != supportsStop || self.canOpen != canOpen || self.canStop != canStop || self.stopping != stopping
            || self.forwarding != forwarding else { return }
        let height = preferredHeight
        // Another thread's list starts at the first page again (`key` on the list).
        if servers.isEmpty { visibleCount = Self.pageCount }
        self.servers = servers; self.supportsStop = supportsStop; self.canOpen = canOpen; self.canStop = canStop; self.stopping = stopping
        self.forwarding = forwarding
        while rows.count > servers.count { rows.removeLast().removeFromSuperview() }
        while rows.count < servers.count { let row = ThreadServerRow(); rows.append(row); addSubview(row) }
        for (index, server) in servers.enumerated() {
            let row = rows[index]
            let stoppable = ThreadServerPresentation.stopInput(server, supported: supportsStop, permitted: canStop) != nil
            row.configure(server, canOpen: canOpen, stoppable: stoppable, busy: stopping != nil,
                          stopping: stopping == Self.key(server), forwarding: forwarding)
            row.open.onOpen = { [weak self] external in self?.onOpen?(server, external) }
            row.stop.action = { [weak self] in
                guard let self, self.stopping == nil, stoppable else { return }
                self.onStop?(server)
            }
            row.forward.action = { [weak self] in
                guard let self, self.forwarding.allowed, self.forwarding.busyPort == nil else { return }
                self.onToggleForward?(server)
            }
        }
        updatePager()
        if preferredHeight != height { onHeightChange?() }
    }
    public static func key(_ server: DiscoveredLocalServer) -> String { "\(server.pid ?? 0):\(server.port)" }
    public override func layout() {
        super.layout()
        heading.frame = NSRect(x: 18, y: 8, width: max(0, bounds.width - 36), height: 16)
        for (index, row) in rows.enumerated() { row.frame = NSRect(x: 8, y: 28 + CGFloat(index) * 44, width: max(0, bounds.width - 16), height: 44) }
        pager.frame = NSRect(x: 8, y: 28 + CGFloat(shownRows) * 44, width: max(0, bounds.width - 16), height: 32)
    }
}

private final class ServerOpenControl: ControlView {
    var onOpen: ((Bool) -> Void)?
    private var external = false
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        action = { [weak self] in guard let self else { return }; onOpen?(external) }
    }
    override func mouseDown(with event: NSEvent) {
        external = ThreadServerPresentation.opensExternally(modifiers: event.modifierFlags, button: event.buttonNumber)
        super.mouseDown(with: event)
        external = false
    }
    override func otherMouseDown(with event: NSEvent) {
        if isEnabled, event.buttonNumber == 2 { onOpen?(true) }
    }
    override func updateLayer() { layer?.backgroundColor = state.hovered ? detailsHoverFill().cgColor : nil; layer?.cornerRadius = 10 }
    override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
}

/// The cable and Stop buttons show while the pointer or the keyboard is in the row. A forwarded row keeps them, since
/// its forward holds a port on this Mac (ThreadServersPanel.tsx:326-411 at 6316).
private final class ThreadServerRow: DSView, FocusWithinObserver {
    let open = ServerOpenControl()
    let stop = ButtonView(icon: .square, variant: .ghostMuted, size: .iconXs)
    let forward = ButtonView(icon: .cable, variant: .ghostMuted, size: .iconXs)
    private let actions = DSView()
    private var forwardTip: TooltipController?
    private var forwarded = false, focusWithin = false
    private var hover: HoverGroup?
    private let icon = IconView(name: .globe, size: 16, strokeColor: Themed.color(\.mutedForeground))
    private let title = LabelView("", font: DSFont.ui(13, weight: .medium), color: Themed.color(\.foreground, 0.85))
    private let source = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground))
    private var spinner: SpinnerView?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(open)
        [icon, title, source].forEach(open.addSubview)
        addSubview(actions)
        [forward, stop].forEach(actions.addSubview)
        actions.alphaValue = 0
        title.lineHeight = 16; source.lineHeight = 16
        TooltipController.attach(to: open, text: "Open in the browser panel. ⌘-click for your browser.")
        TooltipController.attach(to: stop, text: "Stop server")
        forwardTip = TooltipController.attach(to: forward, text: "")
        hover = HoverGroup(self) { [weak self] _ in self?.reveal() }
    }
    func focusWithinChanged(_ focused: Bool) { focusWithin = focused; reveal() }
    private func reveal() { actions.alphaValue = forwarded || hover?.hovered == true || focusWithin ? 1 : 0 }
    func configure(_ server: DiscoveredLocalServer, canOpen: Bool, stoppable: Bool, busy: Bool, stopping: Bool,
                   forwarding: ThreadServersView.Forwarding) {
        let local = forwarding.localPorts[server.port]
        title.text = "localhost:\(server.port)"
        source.text = ThreadServerPresentation.source(server, forwardedTo: local)
        open.setAccessibilityLabel(title.text + ", " + source.text)
        open.isEnabled = canOpen
        stop.setAccessibilityLabel("Stop localhost:\(server.port)")
        stop.isHidden = !stoppable
        stop.isEnabled = !busy
        forward.isHidden = !forwarding.allowed
        forward.isEnabled = forwarding.busyPort == nil
        forward.showsSpinner = forwarding.busyPort == server.port
        forward.iconColor = local == nil ? nil : Themed.color(\.primary)
        forward.setAccessibilityLabel(local == nil ? "Forward localhost:\(server.port) to this machine" : "Stop forwarding localhost:\(server.port)")
        forwardTip?.text = local.map { "Forwarded to localhost:\($0) on this machine. Click to stop." } ?? "Forward to this machine, for any app here"
        forwarded = local != nil
        reveal()
        if stopping {
            if spinner == nil { let view = SpinnerView(size: .xs); spinner = view; actions.addSubview(view) }
            stop.alphaValue = 0
        } else { spinner?.removeFromSuperview(); spinner = nil; stop.alphaValue = 1 }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        open.frame = bounds
        let shown = [forward, stop].filter { !$0.isHidden }
        let right = 10 + CGFloat(shown.count) * 24 // `pe-6` a button
        icon.frame = NSRect(x: 10, y: 14, width: 16, height: 16)
        title.frame = NSRect(x: 36, y: 5, width: max(0, bounds.width - 36 - right), height: 16)
        source.frame = NSRect(x: 36, y: 23, width: title.frame.width, height: 16)
        let width = CGFloat(shown.count) * 26 - 2 // `gap-0.5`
        actions.frame = NSRect(x: max(0, bounds.width - 4 - width), y: 10, width: max(0, width), height: 24)
        for (i, button) in shown.enumerated() { button.frame = NSRect(x: CGFloat(i) * 26, y: 0, width: 24, height: 24) }
        spinner?.frame = NSRect(x: stop.frame.midX - 6, y: stop.frame.midY - 6, width: 12, height: 12)
    }
}
