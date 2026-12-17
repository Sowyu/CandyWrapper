import AppKit
import DesignSystem
import T3Protocol

/// `ReadAloudBar` (chat/ReadAloudBar.tsx at 6347): tucked above the composer while a reply is read. Pause or resume,
/// what it is doing, the speed and Stop.
// ponytail: no loudness waveform and no "Jump to current"; add them with a level meter on the player and timeline follow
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
        for v in [toggle, title, speed, stop] as [NSView] { addSubview(v) }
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
        needsLayout = true
    }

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
        let x = toggle.frame.maxX + 6
        title.frame = NSRect(x: x, y: rowY, width: max(0, min(ceil(title.textWidth) + 1, right - 4 - x)), height: 24)
    }
}
