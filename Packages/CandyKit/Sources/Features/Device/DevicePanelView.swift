import AppKit
import CoreImage
import CoreVideo
import DesignSystem
import T3Protocol

/// DevicePanel.tsx:203-310 and DeviceSetup.tsx:108-239, using the shared native controls.
public final class DevicePanelView: DSView {
    public let viewer = DevicePanelStreamView()
    public var onToolsClosed: (() -> Void)?
    public var onReadDetail: (() -> Void)?
    public var onFloat: (() -> Void)?
    public private(set) var toolsDrawer: DeviceToolsDrawerView?
    private var toolsDeviceKey: String?
    public func closeTools() { onToolsClosed?(); toolsDrawer?.removeFromSuperview(); toolsDrawer = nil; toolsDeviceKey = nil; needsLayout = true }
    public var onHostRequest: (([String: JSONValue]) -> Void)?
    private var hostRows: [DeviceHostStatusView] = []
    public var onRefresh: (() -> Void)?
    public var onConfigure: (([String: JSONValue]) -> Void)?
    public var onOpen: ((DevicePanelDevice) -> Void)?
    public var onSelect: ((DevicePanelDevice) -> Void)?
    public var onClose: ((DevicePanelDevice) -> Void)?
    /// Powers off simulators and emulators (DevicePanel.tsx:174-198). The caller clears `stopping` as each settles.
    public var onStop: (([DevicePanelDevice]) -> Void)?
    public var stopping: Set<String> = [] { didSet { if stopping != oldValue { apply(state, thread: thread, selected: selectedKey) } } }
    private var thread = ""
    private var selectedKey: String?
    private let stopAll = ButtonView("Stop all devices", variant: .outline, size: .sm)
    private var stopButtons: [ButtonView] = []
    public var onButton: ((String) -> Void)?
    public var onAction: (([String: JSONValue]) -> Void)?
    private let heading = LabelView("Devices", font: DSFont.ui(14, weight: .medium))
    private let message = TextBlockView("Finding devices…", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let empty = DevicePanelEmptyView()
    private let refresh = ButtonView("Refresh devices", variant: .outline, size: .sm)
    private let setup = ButtonView("Enable the device hub", variant: .outline, size: .sm)
    private let agent = ButtonView("Allow agent control", variant: .outline, size: .sm)
    private let done = ButtonView("Done", variant: .outline, size: .sm)
    private let tools = ButtonView("Tools", variant: .ghost, size: .sm)
    private var rows: [ButtonView] = []
    private var rail: [ButtonView] = []
    private var state: DevicePanelState?
    private var active: DevicePanelDevice?
    public override init(frame: NSRect) {
        super.init(frame: frame)
        message.alignment = .center
        [empty, heading, message, refresh, stopAll, setup, agent, done, viewer, tools].forEach(addSubview)
        refresh.action = { [weak self] in self?.onRefresh?() }
        stopAll.action = { [weak self] in
            guard let self else { return }
            let devices = Self.stoppable(state?.devices ?? []).filter { !stopping.contains($0.key) }
            if !devices.isEmpty { onStop?(devices) }
        }
        empty.refresh.action = { [weak self] in self?.onRefresh?() }
        setup.action = { [weak self] in self?.onConfigure?(["enabled": .bool(true)]) }
        agent.action = { [weak self] in guard let self else { return }; self.onConfigure?(["agentAccessEnabled": .bool(!(self.state?.agentAccessEnabled ?? false))]) }
        done.action = { [weak self] in self?.onConfigure?(["onboardingCompleted": .bool(true)]) }
        tools.action = { [weak self] in self?.showTools() }
        apply(nil, thread: "", selected: nil)
    }
    public func showError(_ text: String) { empty.isHidden = true; message.text = text; message.isHidden = false }
    /// `stoppable` (DevicePanel.tsx:117): a physical phone has no power-off.
    public static func stoppable(_ devices: [DevicePanelDevice]) -> [DevicePanelDevice] { devices.filter { $0.booted && !$0.physical } }
    /// A device row: its name, version, `Physical` for a real phone (DevicePanel.tsx:415), and the action the row takes.
    public static func rowTitle(_ device: DevicePanelDevice) -> String {
        "\(device.name) · \(device.version)\(device.physical ? " · Physical" : "") · \(device.booted ? "Open" : "Start")"
    }
    public func apply(_ state: DevicePanelState?, thread: String, selected: String?) {
        self.state = state
        self.thread = thread; selectedKey = selected
        rows.forEach { $0.removeFromSuperview() }; rows = []
        stopButtons.forEach { $0.removeFromSuperview() }; stopButtons = []
        hostRows.forEach { $0.removeFromSuperview() }; hostRows = []
        rail.forEach { $0.removeFromSuperview() }; rail = []
        let sessions = state?.sessions.filter { $0.threadId == thread } ?? []
        let opened = state?.devices.filter { device in sessions.contains { $0.key == device.key } } ?? []
        active = opened.first { $0.key == selected } ?? opened.first
        if toolsDeviceKey != nil && toolsDeviceKey != active?.key { closeTools() }
        if active?.platform != "android" { viewer.setThreeD(false) }
        let setupNeeded = state?.onboardingCompleted == false
        let busy = state?.hostStatus == "installing" || state?.hostStatus == "starting"
        setup.isEnabled = !busy; agent.isEnabled = !busy; done.isEnabled = !busy; refresh.isEnabled = !busy
        setup.title = busy ? "Installing device support…" : "Enable the device hub"
        viewer.isHidden = active == nil || setupNeeded
        tools.isHidden = viewer.isHidden
        setup.isHidden = !setupNeeded || state?.hostStatus == "ready"
        agent.isHidden = !setupNeeded || state?.hostStatus != "ready"
        done.isHidden = agent.isHidden
        agent.title = state?.agentAccessEnabled == true ? "Disable agent control" : "Allow agent control"
        heading.text = setupNeeded ? "Set up devices" : active?.name ?? "Devices"
        message.isHidden = !viewer.isHidden
        if let state {
            if setupNeeded {
                message.text = [state.hostStatusDetail, state.platformMessage("ios"), state.platformMessage("android")].compactMap { $0 }.joined(separator: "\n\n")
            } else {
                message.text = state.hostStatusDetail ?? (state.hostStatus == "installing" ? "Installing device support…" : state.devices.isEmpty ? "No simulators or emulators were found on this environment." : "")
            }
            if active == nil {
                for host in state.hosts {
                    let row = DeviceHostStatusView(host: host, state: state)
                    row.onRequest = { [weak self] in self?.onHostRequest?($0) }
                    hostRows.append(row); addSubview(row)
                }
            }
            if !setupNeeded {
                for device in state.devices {
                    let isOpen = opened.contains { $0.key == device.key }
                    let row = ButtonView(isOpen ? device.name : Self.rowTitle(device), variant: active?.key == device.key ? .secondary : .ghost, size: .sm)
                    row.action = { [weak self] in if isOpen { self?.onSelect?(device) } else { self?.onOpen?(device) } }
                    row.isEnabled = !stopping.contains(device.key)
                    rows.append(row); addSubview(row)
                    // DevicePanel.tsx:419-440: a running simulator or emulator gets its own Stop.
                    let stop = ButtonView(nil, icon: .square, variant: .outline, size: .iconSm)
                    stop.setAccessibilityLabel("Stop \(device.name)")
                    stop.setTooltip("Stop")
                    stop.isHidden = !(device.booted && !device.physical)
                    stop.isEnabled = !stopping.contains(device.key)
                    stop.action = { [weak self] in self?.onStop?([device]) }
                    stopButtons.append(stop); addSubview(stop)
                }
            }
        } else { message.text = "Finding devices…" }
        if let active, !viewer.isHidden {
            let buttons: [(String, IconName)] = active.platform == "ios" ? [("home", .home), ("appSwitcher", .square), ("power", .power)] : [("home", .home), ("back", .arrowLeft), ("recents", .square), ("power", .power)]
            for (name, icon) in buttons {
                let button = ButtonView(nil, icon: icon, variant: .ghost, size: .iconSm)
                button.setAccessibilityLabel(name)
                let spoken = ["home": "Home", "back": "Back", "recents": "Recent apps", "appSwitcher": "App switcher", "power": "Power"][name] ?? name
                TooltipController.redesign(button, spoken)
                button.action = { [weak self] in self?.onButton?(name) }
                rail.append(button); addSubview(button)
            }
            if active.platform == "android" {
                let threeD = ButtonView(nil, icon: .box, variant: .ghost, size: .iconSm)
                threeD.setAccessibilityLabel("3D view")
                threeD.isEnabled = viewer.hasFrame
                threeD.action = { [weak self] in self?.viewer.setThreeD(true) }
                rail.append(threeD); addSubview(threeD)
                let flat = ButtonView(nil, icon: .smartphone, variant: .ghost, size: .iconSm)
                flat.setAccessibilityLabel("Flat view"); flat.isEnabled = viewer.hasFrame
                flat.action = { [weak self] in self?.viewer.setThreeD(false) }
                rail.append(flat); addSubview(flat)
                viewer.onFrameAvailability = { [weak threeD, weak flat] available in threeD?.isEnabled = available; flat?.isEnabled = available }
                let reset = ButtonView(nil, icon: .rotateCcw, variant: .ghost, size: .iconSm)
                reset.setAccessibilityLabel("Restore 3D view")
                reset.action = { [weak self] in self?.viewer.threeDView?.resetPose() }
                rail.append(reset); addSubview(reset)
            }
            let floating = ButtonView(nil, icon: .pictureInPicture2, variant: .ghost, size: .iconSm)
            floating.setAccessibilityLabel("Float device over chat")
            floating.action = { [weak self] in self?.onFloat?() }
            rail.append(floating); addSubview(floating)
            let close = ButtonView(nil, icon: .x, variant: .ghost, size: .iconSm)
            close.setAccessibilityLabel("Close device")
            close.action = { [weak self] in self?.onClose?(active) }
            rail.append(close); addSubview(close)
            // Redesign names every icon button; the default themes keep T3's bare rail.
            for button in rail.suffix(rail.count - buttons.count) {
                if let label = button.accessibilityLabel() { TooltipController.redesign(button, label) }
            }
        }
        empty.isHidden = state == nil || setupNeeded || !(state?.devices.isEmpty ?? true) || state?.hostStatus == "installing" || state?.hostStatus == "starting"
        if !empty.isHidden {
            empty.detail = state?.hostStatusDetail ?? "No simulators or emulators were found on this environment."
            message.isHidden = true
        }
        if !hostRows.isEmpty { empty.isHidden = true; message.isHidden = true }
        refresh.isHidden = !empty.isHidden
        // DevicePanel.tsx:498-507: beside Refresh while the picker shows and something can be stopped.
        let stoppable = Self.stoppable(state?.devices ?? [])
        stopAll.isHidden = refresh.isHidden || !viewer.isHidden || setupNeeded || stoppable.isEmpty
        stopAll.isEnabled = !stoppable.allSatisfy { stopping.contains($0.key) }
        if let toolsDrawer { addSubview(toolsDrawer, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }
    private func showTools() {
        guard let active else { return }
        if toolsDrawer != nil { closeTools(); return }
        let drawer = DeviceToolsDrawerView()
        drawer.configure(platform: active.platform)
        drawer.onAction = { [weak self] in self?.onAction?($0) }
        drawer.onClose = { [weak self] in self?.closeTools() }
        toolsDrawer = drawer; toolsDeviceKey = active.key
        addSubview(drawer); onReadDetail?(); needsLayout = true
    }
    public override func layout() {
        super.layout()
        empty.frame = NSRect(x: 0, y: 40, width: bounds.width, height: max(0, bounds.height - 40))
        heading.frame = NSRect(x: 16, y: 8, width: max(0, bounds.width - 110), height: 24)
        tools.frame = NSRect(x: bounds.width - 70, y: 8, width: 60, height: 24)
        var y: CGFloat = setup.isHidden && agent.isHidden ? 44 : 120
        for row in hostRows {
            let width = max(0, bounds.width - 32), height = row.height(forWidth: max(1, bounds.width - 32))
            row.frame = NSRect(x: 16, y: y, width: width, height: height); y += height + 8
        }
        for (row, stop) in zip(rows, stopButtons) {
            let stopW: CGFloat = stop.isHidden ? 0 : 28 + 6
            row.frame = NSRect(x: 16, y: y, width: max(0, bounds.width - 32 - stopW), height: 28)
            stop.frame = NSRect(x: bounds.width - 16 - 28, y: y, width: 28, height: 28)
            y += 30
        }
        viewer.frame = NSRect(x: 16, y: y + 8, width: max(0, bounds.width - 72), height: max(0, bounds.height - y - 58))
        for (i, button) in rail.enumerated() { button.frame = NSRect(x: bounds.width - 44, y: y + 12 + CGFloat(i) * 36, width: 28, height: 28) }
        message.frame = NSRect(x: 24, y: max(y + 16, bounds.height / 2 - 65), width: max(0, bounds.width - 48), height: 130)
        let pairW: CGFloat = stopAll.isHidden ? 150 : 150 + 8 + 140
        refresh.frame = NSRect(x: max(16, (bounds.width - pairW) / 2), y: bounds.height - 42, width: 150, height: 28)
        stopAll.frame = NSRect(x: refresh.frame.maxX + 8, y: refresh.frame.minY, width: 140, height: 28)
        setup.frame = NSRect(x: 24, y: 48, width: min(250, bounds.width - 48), height: 28)
        agent.frame = setup.frame
        toolsDrawer?.frame = NSRect(x: max(0, bounds.width - 320), y: 40, width: min(320, bounds.width), height: max(0, bounds.height - 40))
        done.frame = NSRect(x: bounds.width - 84, y: 84, width: 60, height: 28)
    }
    public override func updateLayer() { layer?.backgroundColor = Themed.color(\.background).cgColor(in: self) }
}

/// Frames have already been decoded. The layer retains only the newest image.
public final class DevicePanelStreamView: DSView {
    public var onTouch: ((String, Double, Double) -> Void)?
    public var onKey: ((UInt16, String?, Bool) -> Void)?
    public var orientation = "portrait" { didSet { needsLayout = true } }
    public override var acceptsFirstResponder: Bool { true }
    public override func keyDown(with event: NSEvent) { onKey?(event.keyCode, event.modifierFlags.intersection([.command, .control]).isEmpty ? event.characters : nil, true) }
    public override func keyUp(with event: NSEvent) { onKey?(event.keyCode, event.characters, false) }
    public override func flagsChanged(with event: NSEvent) {
        let flag: NSEvent.ModifierFlags?
        switch event.keyCode {
        case 59, 62: flag = .control
        case 56, 60: flag = .shift
        case 58, 61: flag = .option
        case 55, 54: flag = .command
        default: flag = nil
        }
        if let flag { onKey?(event.keyCode, nil, event.modifierFlags.contains(flag)) }
    }
    public var onFrameAvailability: ((Bool) -> Void)?
    public var hasFrame: Bool { latestImage != nil || latestSurface != nil }
    public private(set) var threeDView: DeviceThreeDView?
    public var showsThreeD: Bool { threeDView != nil }
    public func setThreeD(_ enabled: Bool) {
        guard enabled != showsThreeD else { return }
        if enabled {
            let view = DeviceThreeDView(frame: bounds)
            view.onTouch = { [weak self] in self?.onTouch?($0, $1, $2) }
            view.onKey = { [weak self] in self?.onKey?($0, $1, $2) }
            threeDView = view; addSubview(view)
            if let image = latestImage ?? latestSurface.flatMap(Self.image) { view.present(image) }
        } else {
            threeDView?.releaseResources(); threeDView?.removeFromSuperview(); threeDView = nil
        }
        screen.isHidden = enabled
    }
    private var latestImage: CGImage?
    private var latestSurface: CVPixelBuffer?
    private let screen = CALayer()
    private var size = CGSize(width: 390, height: 844)
    private var touching = false
    public override init(frame: NSRect) {
        super.init(frame: frame)
        screen.contentsGravity = .resizeAspect
        screen.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(screen)
    }
    public func present(_ image: CGImage) {
        size = CGSize(width: image.width, height: image.height)
        if !hasFrame { onFrameAvailability?(true) }
        latestImage = image
        latestSurface = nil
        screen.contents = image
        threeDView?.present(image)
        needsLayout = true
    }
    /// A decoded JPEG frame in an IOSurface: the layer shows the surface with no decode on the main thread.
    public func present(surface buffer: CVPixelBuffer) {
        size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        if !hasFrame { onFrameAvailability?(true) }
        latestSurface = buffer
        latestImage = nil
        screen.contents = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
        // ponytail: the 3D view's SceneKit texture takes a CGImage, copied per frame on the main thread; feed it a Metal texture if 3D streaming shows in a profile
        if let threeDView, let image = Self.image(buffer) { threeDView.present(image) }
        needsLayout = true
    }
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])
    private static func image(_ buffer: CVPixelBuffer) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: buffer)
        return imageContext.createCGImage(ci, from: ci.extent)
    }
    public func clear() { setThreeD(false); onFrameAvailability?(false); latestImage = nil; latestSurface = nil; screen.contents = nil; touching = false }
    public override func layout() {
        super.layout()
        threeDView?.frame = bounds
        let rotate = size.width <= size.height
        let sideways = rotate && orientation.hasPrefix("landscape")
        let shown = sideways ? CGSize(width: size.height, height: size.width) : size
        let scale = min(bounds.width / shown.width, bounds.height / shown.height)
        screen.bounds = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
        screen.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let angle: CGFloat = !rotate ? 0 : orientation == "landscape_left" ? .pi / 2 : orientation == "landscape_right" ? -.pi / 2 : orientation == "portrait_upside_down" ? .pi : 0
        screen.setAffineTransform(CGAffineTransform(rotationAngle: angle))
    }
    public override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard screen.frame.contains(p) else { return }
        window?.makeFirstResponder(self)
        touching = true; touch("begin", event)
    }
    public override func mouseDragged(with event: NSEvent) { if touching { touch("move", event) } }
    public override func mouseUp(with event: NSEvent) { if touching { touch("end", event); touching = false } }
    private func touch(_ phase: String, _ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), f = screen.frame
        guard f.width > 0, f.height > 0 else { return }
        var x = Double((p.x - f.minX) / f.width), y = Double((p.y - f.minY) / f.height)
        if size.width <= size.height {
            switch orientation {
            case "landscape_left": (x, y) = (y, 1 - x)
            case "landscape_right": (x, y) = (1 - y, x)
            case "portrait_upside_down": (x, y) = (1 - x, 1 - y)
            default: break
            }
        }
        onTouch?(phase, x, y)
    }
}
