import AppKit
import AVFoundation
import DesignSystem
import T3Protocol

/// `MicrophoneOrderList` (6316 components/settings/MicrophoneOrderList.tsx): the saved order, preferred first, in a
/// `rounded-lg border border-border/60` list divided by `divide-border/60`. Each row has its position, the name, "In
/// use" on the microphone dictation records from or "Not connected", and up, down and forget buttons. Keyboard and
/// pointer users reorder with the step buttons; the drag handle is left out.
// ponytail: step buttons only, no drag reorder; add the grip when someone reorders many microphones.
final class MicrophoneOrderListView: DSView, SettingsGroupRow {
    static let rowHeight: CGFloat = 36

    var order: [SpeechMicrophones.Entry] = [] { didSet { if order != oldValue { rebuild() } } }
    var devices: [SpeechMicrophones.Device] = [] { didSet { if devices != oldValue { rebuild() } } }
    var onChange: (([SpeechMicrophones.Entry]) -> Void)?

    private var rows: [Row] = []

    override var wantsUpdateLayer: Bool { false }

    /// The bordered list, then the wrapper's `pb-2` (VoiceSettingsPanel.tsx:1852).
    func height(forWidth width: CGFloat) -> CGFloat { CGFloat(order.count) * Self.rowHeight + 2 + 8 }

    private func rebuild() {
        rows.forEach { $0.removeFromSuperview() }
        let inUse = SpeechMicrophones.preferred(order, devices: devices).key
        rows = order.enumerated().map { index, entry in
            let name: String
            var notConnected = false
            switch entry {
            case .systemDefault: name = "System default"
            case .device(let id, let label):
                let device = devices.first { $0.id == id }
                name = label.isEmpty ? device?.label ?? "Saved microphone" : label
                notConnected = device == nil
            }
            let row = Row(position: index + 1, name: name, badge: entry.key == inUse ? .inUse : notConnected ? .notConnected : nil,
                          canForget: entry != .systemDefault)
            row.up.isEnabled = index > 0
            row.down.isEnabled = index < order.count - 1
            let key = entry.key
            // dnd-kit's vertical sort: the row follows the pointer and lands as many places away as it moved.
            row.grip.onDrag = { [weak self, weak row] dy in
                guard let self, let row else { return }
                let limit = (CGFloat(-index) * Self.rowHeight)...(CGFloat(self.order.count - 1 - index) * Self.rowHeight)
                row.frame.origin.y = 1 + CGFloat(index) * Self.rowHeight + min(max(dy, limit.lowerBound), limit.upperBound)
                row.lifted = true
            }
            row.grip.onDrop = { [weak self, weak row] dy in
                row?.lifted = false
                self?.needsLayout = true
                let steps = Int((dy / Self.rowHeight).rounded())
                if steps != 0 { self?.change { SpeechMicrophones.move($0, key: key, steps: steps) } }
            }
            row.up.action = { [weak self] in self?.change { SpeechMicrophones.move($0, key: key, steps: -1) } }
            row.down.action = { [weak self] in self?.change { SpeechMicrophones.move($0, key: key, steps: 1) } }
            row.forget?.action = { [weak self] in self?.change { SpeechMicrophones.forget($0, key: key) } }
            row.up.setAccessibilityLabel("Move \(name) up")
            row.down.setAccessibilityLabel("Move \(name) down")
            row.forget?.setAccessibilityLabel("Forget \(name)")
            addSubview(row)
            return row
        }
        setAccessibilityRole(.list)
        setAccessibilityLabel("Microphones, preferred first")
        needsLayout = true
        needsDisplay = true
    }

    private func change(_ body: ([SpeechMicrophones.Entry]) -> [SpeechMicrophones.Entry]) {
        let next = body(order)
        guard next != order else { return }
        order = next
        onChange?(next)
    }

    override func layout() {
        super.layout()
        for (i, row) in rows.enumerated() {
            row.frame = NSRect(x: 1, y: 1 + CGFloat(i) * Self.rowHeight, width: bounds.width - 2, height: Self.rowHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let border = Themed.color(\.border, 0.6)
        border.setStroke()
        let box = NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat(rows.count) * Self.rowHeight + 2)
        let outline = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        outline.lineWidth = 1
        outline.stroke()
        border.setFill()
        for i in 1..<max(1, rows.count) {
            NSRect(x: 1, y: CGFloat(i) * Self.rowHeight, width: bounds.width - 2, height: 1).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    final class Row: DSView {
        enum Badge { case inUse, notConnected }

        let position = LabelView()
        let name = LabelView()
        let badge = LabelView()
        let up = ButtonView(icon: .arrowUp, variant: .ghostMuted, size: .iconXs)
        let down = ButtonView(icon: .arrowDown, variant: .ghostMuted, size: .iconXs)
        let forget: ButtonView?
        let grip = Grip()
        /// `isDragging && "relative z-10 rounded-lg bg-background shadow-md"`.
        var lifted = false {
            didSet {
                guard lifted != oldValue else { return }
                if lifted, let superview { superview.addSubview(self, positioned: .above, relativeTo: nil) }
                needsDisplay = true
                restyle()
            }
        }
        private let kind: Badge?

        init(position index: Int, name text: String, badge kind: Badge?, canForget: Bool) {
            self.kind = kind
            forget = canForget ? ButtonView(icon: .x, variant: .ghostMuted, size: .iconXs) : nil
            super.init(frame: .zero)
            position.text = "\(index)"
            position.font = DSFont.ui(12).monospacedDigits
            position.color = Themed.color(\.mutedForeground)
            name.text = text
            name.font = DSFont.ui(14)
            name.lineHeight = 20
            badge.font = DSFont.ui(10)
            switch kind {
            case .inUse:
                badge.text = "In use"
                badge.color = Themed.color(\.successForeground)
                badge.wantsLayer = true
                badge.layer?.cornerRadius = 2
            case .notConnected:
                badge.text = "Not connected"
                badge.color = Themed.color(\.mutedForeground)
            case nil: badge.isHidden = true
            }
            setAccessibilityElement(true)
            setAccessibilityRole(.row)
            setAccessibilityLabel([text, badge.isHidden ? nil : badge.text].compactMap { $0 }.joined(separator: ", "))
            [position, name, badge, grip, up, down].forEach(addSubview)
            forget.map(addSubview)
            restyle()
        }
        required init?(coder: NSCoder) { fatalError() }

        private func restyle() {
            if kind == .inUse { badge.layer?.backgroundColor = Themed.color(\.success, 0.12).cgColor }
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.backgroundColor = lifted ? Themed.color(\.background).cgColor(in: self) : nil
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = lifted ? 0.1 : 0
            layer?.shadowRadius = 3
            layer?.shadowOffset = CGSize(width: 0, height: -4)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            restyle()
        }

        /// `py-1.5 ps-3 pe-1.5`, columns `1rem auto 1fr auto auto` with `gap-x-2`; buttons `gap-0.5`.
        override func layout() {
            super.layout()
            let h = bounds.height
            position.frame = NSRect(x: 12, y: (h - 16) / 2, width: 16, height: 16)
            let buttons: CGFloat = 24 * 3 + 2 * 2
            let buttonsX = bounds.width - 6 - buttons
            up.frame = NSRect(x: buttonsX, y: (h - 24) / 2, width: 24, height: 24)
            down.frame = NSRect(x: buttonsX + 26, y: (h - 24) / 2, width: 24, height: 24)
            forget?.frame = NSRect(x: buttonsX + 52, y: (h - 24) / 2, width: 24, height: 24)
            grip.frame = NSRect(x: buttonsX - 8 - 24, y: (h - 24) / 2, width: 24, height: 24)
            let nameX: CGFloat = 12 + 16 + 8
            let badgeWidth = badge.isHidden ? 0 : ceil(badge.intrinsicContentSize.width) + (kind == .inUse ? 8 : 0)
            let nameWidth = min(ceil(name.intrinsicContentSize.width), grip.frame.minX - 8 - nameX - (badgeWidth > 0 ? badgeWidth + 8 : 0))
            name.frame = NSRect(x: nameX, y: (h - 20) / 2, width: max(0, nameWidth), height: 20)
            badge.frame = NSRect(x: nameX + nameWidth + 8, y: (h - 15) / 2, width: badgeWidth, height: 15)
            badge.alignment = .center
        }
    }

    /// The drag handle: `size-6 text-muted-foreground/70 hover:text-foreground cursor-grab`, hidden from accessibility,
    /// which reorders with the arrow buttons instead.
    final class Grip: DSView {
        private let icon = IconView(name: .gripVertical, size: 14)
        private var hovered = false { didSet { needsDisplay = true } }
        private var start: CGFloat?
        var onDrag: ((CGFloat) -> Void)?
        var onDrop: ((CGFloat) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            addSubview(icon)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            icon.frame = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
        }
        override func updateLayer() {
            super.updateLayer()
            icon.strokeColor = hovered || start != nil ? Themed.color(\.foreground) : Themed.color(\.mutedForeground, 0.7)
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }
        override func cursorUpdate(with event: NSEvent) { (start == nil ? NSCursor.openHand : NSCursor.closedHand).set() }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow.y
            NSCursor.closedHand.set()
            needsDisplay = true
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            onDrag?(start - event.locationInWindow.y)
        }
        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            NSCursor.openHand.set()
            needsDisplay = true
            onDrop?(start - event.locationInWindow.y)
        }
    }
}

/// `MicrophoneTest` (6316 components/settings/MicrophoneTest.tsx): Record takes up to ten seconds from the preferred
/// microphone and plays them back here. No environment, transcriber or provider hears it, so a silent result points at
/// the microphone. The microphone opens on Record and closes on Stop, the ten seconds or the X.
final class MicrophoneTestPanel: DSView, SettingsGroupRow {
    static let loopbackSeconds = 10.0
    /// lucide `pause` (lucide-static 0.564.0), outside the generated icon set.
    static let pauseIcon = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.rect(x: 14, y: 3, w: 5, h: 18, rx: 1, ry: 1)),
        IconElement(.rect(x: 5, y: 3, w: 5, h: 18, rx: 1, ry: 1)),
    ])

    enum Phase: Equatable { case idle, starting, recording, ready }

    private(set) var phase: Phase = .idle { didSet { update() } }
    private(set) var error: String? { didSet { update() } }
    /// The Record, Stop and Record again button, which the row shows as its control.
    let control = ButtonView("Record", variant: .outline, size: .sm)
    var makeSource: (() -> DictationAudioSource)?
    var onHeightChange: (() -> Void)?

    private let dot = DSView()
    private let meter = LevelLine()
    private let time = LabelView()
    private let message = LabelView()
    private let play = ButtonView(icon: .play, variant: .outline, size: .iconSm)
    private let track = DSView()
    private let close = ButtonView(icon: .x, variant: .ghostMuted, size: .iconSm)
    private var source: DictationAudioSource?
    private var samples: [Float] = []
    private var startedAt: Date?
    private var ticker: Timer?
    private var player: AVAudioPlayer?
    private var duration: TimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        control.action = { [weak self] in self?.pressed() }
        close.action = { [weak self] in self?.cancel() }
        play.action = { [weak self] in self?.togglePlayback() }
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        time.font = DSFont.ui(12).monospacedDigits
        time.color = Themed.color(\.mutedForeground)
        message.font = DSFont.ui(12)
        track.wantsLayer = true
        track.layer?.cornerRadius = 2
        [dot, meter, time, message, play, track, close].forEach(addSubview)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    isolated deinit { ticker?.invalidate(); source?.stop() }

    /// The panel shows under the row only while it has something: `mt-3 mb-2 min-h-10`.
    func height(forWidth width: CGFloat) -> CGFloat { phase == .idle && error == nil ? 0 : 40 + 8 }

    private func pressed() {
        switch phase {
        case .starting: return
        case .recording: finish()
        case .idle, .ready: start()
        }
    }

    func start() {
        cancel()
        guard let source = makeSource?() else { return }
        self.source = source
        phase = .starting
        Task { @MainActor [weak self] in
            do {
                try await source.start(onSamples: { [weak self] chunk in self?.received(chunk) },
                                       onEnd: { [weak self] _ in
                                           self?.error = "The microphone disconnected."
                                           self?.finish()
                                       })
            } catch let failure as DictationAudioError {
                guard let self, self.source === source else { return }
                self.source = nil
                self.phase = .idle
                self.error = switch failure {
                case .microphoneBlocked: "Microphone access is required for voice input."
                case .microphoneMissing: "No microphone found."
                case .startFailed: "Could not access the microphone."
                }
                return
            } catch {
                guard let self, self.source === source else { return }
                self.source = nil
                self.phase = .idle
                self.error = "Could not access the microphone."
                return
            }
            guard let self, self.source === source else { source.stop(); return }
            self.startedAt = Date()
            self.phase = .recording
            // The elapsed time ticks only while recording.
            self.ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }
    }

    private func received(_ chunk: [Float]) {
        guard phase == .recording else { return }
        samples += chunk
        meter.push(chunk.dictationLevel)
        if Double(samples.count) >= Self.loopbackSeconds * Speech.sampleRate { finish() }
    }

    private func tick() {
        guard let startedAt else { return }
        let elapsed = min(Self.loopbackSeconds, Date().timeIntervalSince(startedAt))
        time.text = "\(Self.format(elapsed)) / \(Self.format(Self.loopbackSeconds))"
        if elapsed >= Self.loopbackSeconds { finish() }
    }

    private func finish() {
        guard phase == .recording else { return }
        let recorded = samples
        release()
        guard !recorded.isEmpty, let player = try? AVAudioPlayer(data: Speech.wav(samples: recorded)) else {
            if error == nil { error = "No audio was recorded. Try again." }
            phase = .idle
            return
        }
        player.prepareToPlay()
        self.player = player
        duration = Double(recorded.count) / Speech.sampleRate
        time.text = "0:00 / \(Self.format(duration))"
        phase = .ready
    }

    /// The X: drops the recording and releases the microphone.
    func cancel() {
        release()
        player?.stop()
        player = nil
        error = nil
        phase = .idle
    }

    private func release() {
        ticker?.invalidate()
        ticker = nil
        source?.stop()
        source = nil
        samples = []
        startedAt = nil
        meter.reset()
    }

    private func togglePlayback() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            ticker?.invalidate()
            ticker = nil
        } else {
            if player.currentTime >= player.duration - 0.01 { player.currentTime = 0 }
            player.play()
            // The position moves only while it plays.
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.playbackTick() }
            }
        }
        update()
    }

    private func playbackTick() {
        guard let player else { return }
        time.text = "\(Self.format(player.currentTime)) / \(Self.format(duration))"
        if !player.isPlaying { ticker?.invalidate(); ticker = nil; update() }
        needsLayout = true
    }

    static func format(_ seconds: TimeInterval) -> String {
        "\(Int(seconds) / 60):\(String(format: "%02d", Int(seconds) % 60))"
    }

    private func update() {
        let stopping = phase == .recording || phase == .starting
        control.title = stopping ? "Stop" : phase == .ready ? "Record again" : "Record"
        control.icon = stopping ? .square : phase == .ready ? .rotateCcw : nil
        control.iconDefinition = stopping || phase == .ready ? nil : DictationIcons.mic
        control.isEnabled = phase != .starting
        control.setAccessibilityLabel(stopping ? "Stop recording" : nil)
        let playing = player?.isPlaying == true
        play.icon = playing ? nil : .play
        play.iconDefinition = playing ? Self.pauseIcon : nil
        play.setAccessibilityLabel(player?.isPlaying == true ? "Pause recording" : "Play recording")
        close.setAccessibilityLabel(phase == .ready ? "Discard recording" : "Cancel microphone test")
        message.text = error ?? (phase == .starting ? "Opening microphone…" : "")
        message.color = error != nil ? Themed.color(\.destructiveForeground) : Themed.color(\.mutedForeground)
        let recording = phase == .recording && error == nil
        let ready = phase == .ready && error == nil
        dot.isHidden = !recording
        meter.isHidden = !recording
        time.isHidden = !(recording || ready)
        play.isHidden = !ready
        track.isHidden = !ready
        message.isHidden = recording || ready
        restyle()
        needsLayout = true
        needsDisplay = true
        onHeightChange?()
    }

    private func restyle() {
        dot.layer?.backgroundColor = Themed.color(\.destructive).cgColor
        track.layer?.backgroundColor = Themed.color(\.muted).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { false }

    /// `rounded-lg border border-border/60 bg-muted/30 py-1 pe-1`, `ps-3` (`ps-1` with the player), `gap-3`.
    override func draw(_ dirtyRect: NSRect) {
        guard phase != .idle || error != nil else { return }
        let box = NSRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: 39)
        let path = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        Themed.color(\.muted, 0.3).setFill()
        path.fill()
        Themed.color(\.border, 0.6).setStroke()
        path.stroke()
        if phase == .ready, let player, duration > 0 {
            // `linear-gradient(to right, var(--primary) p%, var(--muted) p%)` on the h-1 track.
            let filled = track.frame.width * min(1, player.currentTime / duration)
            Themed.color(\.primary).setFill()
            NSBezierPath(roundedRect: NSRect(x: track.frame.minX, y: track.frame.minY, width: filled, height: track.frame.height),
                         xRadius: 2, yRadius: 2).fill()
        }
    }

    override func layout() {
        super.layout()
        let mid: CGFloat = 20
        close.frame = NSRect(x: bounds.width - 4 - 28, y: mid - 14, width: 28, height: 28)
        let timeWidth = ceil(time.intrinsicContentSize.width)
        time.frame = NSRect(x: close.frame.minX - 12 - timeWidth, y: mid - 8, width: timeWidth, height: 16)
        if phase == .ready {
            play.frame = NSRect(x: 4, y: mid - 14, width: 28, height: 28)
            track.frame = NSRect(x: play.frame.maxX + 12, y: mid - 2, width: max(0, time.frame.minX - 12 - play.frame.maxX - 12), height: 4)
        } else {
            dot.frame = NSRect(x: 12, y: mid - 3, width: 6, height: 6)
            meter.frame = NSRect(x: dot.frame.maxX + 12, y: mid - 8, width: 96, height: 16)
        }
        message.frame = NSRect(x: 12, y: mid - 8, width: max(0, close.frame.minX - 24), height: 16)
    }

    /// `VoiceWaveform`: the latest levels as thin bars, newest at the right.
    final class LevelLine: DSView {
        private var levels: [Double] = []
        override var wantsUpdateLayer: Bool { false }
        func push(_ level: Double) {
            levels.append(level)
            if levels.count > 32 { levels.removeFirst(levels.count - 32) }
            needsDisplay = true
        }
        func reset() { levels = []; needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            let count = Int(bounds.width / 3)
            Themed.color(\.foreground, 0.5).setFill()
            for i in 0..<count {
                let index = levels.count - count + i
                let level = levels.indices.contains(index) ? levels[index] : 0
                let h = max(2, level * bounds.height)
                NSRect(x: CGFloat(i) * 3, y: (bounds.height - h) / 2, width: 2, height: h).fill()
            }
        }
    }
}
