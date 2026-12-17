import AppKit
import DesignSystem
import T3Protocol

/// `ReadAloudBar` (chat/ReadAloudBar.tsx at 6360): tucked above the composer while a reply is read. Pause or resume,
/// what it is doing, Jump to current while the word is scrolled away, the loudness, the speed and Stop.
public final class ReadAloudBarView: ComposerBannerView, ReadAloudListener {
    static let pauseGlyph = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.rect(x: 14, y: 3, w: 5, h: 18, rx: 1, ry: 1)),
        IconElement(.rect(x: 5, y: 3, w: 5, h: 18, rx: 1, ry: 1)),
    ])

    let toggle = ButtonView(nil, icon: .play, variant: .ghost, size: .iconXs)
    let title: LabelView
    let speed = SelectView(options: ReadAloudSettings.speeds.map(SettingsPageBase.speedLabel), variant: .ghost, size: .compact)
    let stop = ButtonView(nil, icon: .square, variant: .ghost, size: .iconXs)
    var controller = ReadAloudController.shared
    /// The owner lays the stack out again when the bar shows or hides.
    public var onShownChange: (() -> Void)?
    public private(set) var shown = false

    public init() {
        title = glassLabel(font: DSFont.ui(12, weight: .medium), color: Themed.color(\.foreground), lineHeight: 24)
        super.init(variant: .neutral)
        for b in [toggle, stop] { b.fillsIcon = true; b.iconSize = 16 }
        toggle.action = { [weak self] in
            guard let c = self?.controller else { return }
            c.status == .paused ? c.resume() : c.pause()
        }
        stop.setAccessibilityLabel("Stop reading")
        stop.setTooltip("Stop reading")
        stop.action = { [weak self] in self?.controller.stop() }
        speed.setAccessibilityLabel("Read-aloud speed")
        speed.onChange = { [weak self] i in self?.controller.setSpeed(ReadAloudSettings.speeds[i]) }
        jump.isHidden = true
        jump.action = { [weak self] in self?.controller.returnToCurrent() }
        for v in [toggle, title, jump, waveform, speed, stop] as [NSView] { addSubview(v) }
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Read aloud")
        controller.add(self)
        readAloudChanged()
    }

    public static let height: CGFloat = 5 + 24 + 5 + ComposerBannerView.overlap

    public func readAloudChanged() {
        let status = controller.status
        let isShown = status != .idle
        let paused = status == .paused
        toggle.icon = paused ? .play : nil
        toggle.iconDefinition = paused ? nil : Self.pauseGlyph
        let label = paused ? "Resume reading" : "Pause reading"
        toggle.setAccessibilityLabel(label)
        toggle.setTooltip(label)
        title.text = status == .loading ? "Preparing to read" : paused ? "Paused" : "Reading aloud"
        speed.selectedIndex = ReadAloudSettings.speeds.firstIndex(of: controller.settings.speed) ?? 1
        if shown != isShown { shown = isShown; onShownChange?() }
        // The meter follows only while audio plays, so a paused bar ticks nothing; paused reads flat (`level={0}`).
        if status == .playing, unlevel == nil {
            unlevel = controller.subscribeLevel { [weak self] level in self?.waveform.push(level) }
        } else if status != .playing, let stop = unlevel {
            unlevel = nil
            stop()
            waveform.push(0)
        }
        if !isShown { waveform.reset() }
        let away = isShown ? controller.away : nil
        jump.isHidden = away == nil
        jump.badge.icon = away == .above ? .arrowUp : .arrowDown
        needsLayout = true
    }

    private var unlevel: (() -> Void)?
    let waveform = ReadAloudWaveformView()
    let jump = JumpToCurrentButton()

    public override func layout() {
        super.layout()
        let rowY: CGFloat = placement == .floating ? ((bounds.height - 24) / 2).rounded() : 5
        // `px-1` with `gap-1.5` after the toggle; the actions sit at the right edge.
        let t = toggle.intrinsicContentSize
        toggle.frame = NSRect(x: 4, y: rowY + (24 - t.height) / 2, width: t.width, height: t.height)
        var right = bounds.width - 4
        let s = stop.intrinsicContentSize
        right -= s.width
        stop.frame = NSRect(x: right, y: rowY + (24 - s.height) / 2, width: s.width, height: s.height)
        // `w-18` holds the widest speed, so the button never moves.
        let sp = speed.intrinsicContentSize
        right -= 4 + 72
        speed.frame = NSRect(x: right + 72 - sp.width, y: rowY + (24 - sp.height) / 2, width: sp.width, height: sp.height)
        // `flex w-12 items-center` for the waveform, then the badge, `gap-1` apart (ComposerBanner.Actions).
        right -= 4 + 48
        waveform.frame = NSRect(x: right, y: rowY + 4, width: 48, height: 16)
        if !jump.isHidden {
            let j = jump.intrinsicContentSize
            right -= 4 + j.width
            jump.frame = NSRect(x: right, y: rowY + (24 - j.height) / 2, width: j.width, height: j.height)
        }
        let x = toggle.frame.maxX + 6
        title.frame = NSRect(x: x, y: rowY, width: max(0, min(ceil(title.textWidth) + 1, right - 4 - x)), height: 24)
    }
}

/// `VoiceWaveform` (VoiceInputPill.tsx:5-44 at 6360): 24 bars, 2 wide with 2 between, the newest at the right edge of a
/// 48pt box that clips the oldest. Each bar is `0.3 + level * 0.55` opaque and `max(0.2, level)` tall, eased over 100 ms;
/// with reduced motion every bar holds at 0.4.
final class ReadAloudWaveformView: DSView {
    static let barCount = 24
    private(set) var levels = [Double](repeating: 0, count: barCount)
    private var bars: [CALayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.masksToBounds = true
        bars = (0..<Self.barCount).map { _ in
            let bar = CALayer()
            bar.cornerRadius = 1
            layer?.addSublayer(bar)
            return bar
        }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func push(_ level: Double) {
        levels.removeFirst()
        levels.append(min(1, max(0, level)))
        apply(animated: true)
    }

    func reset() {
        levels = [Double](repeating: 0, count: Self.barCount)
        apply(animated: false)
    }

    override func layout() {
        super.layout()
        apply(animated: false)
    }

    override func updateLayer() { apply(animated: false) }

    private func apply(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || Motion.reduced)
        CATransaction.setAnimationDuration(0.1)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let color = Themed.color(\.foreground).cgColor(in: self)
        let h = bounds.height
        for (i, bar) in bars.enumerated() {
            // `justify-end`: the last bar's right edge meets the box's.
            let x = bounds.width - CGFloat(Self.barCount - i) * 4 + 2
            let scale = Motion.reduced ? 0.4 : max(0.2, levels[i])
            bar.backgroundColor = color
            bar.opacity = Float(0.3 + levels[i] * 0.55)
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: h * scale)
            bar.position = CGPoint(x: x + 1, y: h / 2)
        }
        CATransaction.commit()
    }
}

/// The `Jump to current` badge as a button: `Badge variant="info" size="control"` with the arrow toward the word.
final class JumpToCurrentButton: ControlView {
    let badge = BadgeView("Jump to current", variant: .info, size: .control, icon: .arrowDown)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scalesWhenPressed = false
        addSubview(badge)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Jump to current")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { badge.intrinsicContentSize }
    override func layout() {
        super.layout()
        badge.frame = bounds
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden ? nil : frame.contains(point) ? self : nil
    }
}
