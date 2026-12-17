import AppKit
import DesignSystem
import QuartzCore

/// The in-card Advanced fold (3814 AdvancedSettings.tsx:31-41).
final class SettingsAdvancedRows: DSView, SettingsGroupRow {
    private let trigger = Trigger()
    private let rows: [any SettingsGroupRow]
    /// Holds the rows, so the fold hides them without touching their own `isHidden`, which their page sets.
    private let content = DSView()
    var onHeightChange: (() -> Void)?
    private(set) var isOpen = false
    private var shown: [any SettingsGroupRow] { rows.filter { !$0.isHidden } }

    init(rows: [any SettingsGroupRow]) {
        self.rows = rows
        super.init(frame: .zero)
        addSubview(trigger)
        trigger.action = { [weak self] in guard let self else { return }; self.setOpen(!self.isOpen) }
        content.isHidden = true
        addSubview(content)
        rows.forEach { content.addSubview($0) }
    }

    func setOpen(_ open: Bool) {
        guard isOpen != open else { return }
        CollapseMotion.run(in: self) {
            isOpen = open
            trigger.open = open
            content.isHidden = !open
            needsLayout = true
            onHeightChange?()
            enclosingScrollView?.documentView?.needsLayout = true
            enclosingScrollView?.documentView?.layoutSubtreeIfNeeded()
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        40 + (isOpen ? shown.reduce(0) { $0 + 1 + $1.height(forWidth: width) } : 0)
    }
    override func layout() {
        super.layout()
        trigger.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 40)
        // Below the trigger, so the container never takes the trigger's clicks; rows sit in its coordinates.
        content.frame = NSRect(x: 0, y: 40, width: bounds.width, height: max(0, bounds.height - 40))
        var y: CGFloat = 0
        for row in shown where isOpen {
            y += 1
            let h = row.height(forWidth: bounds.width)
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h
        }
    }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard isOpen else { return }
        Themed.color(\.border, 0.5).setFill()
        for row in shown { NSRect(x: 0, y: 40 + row.frame.minY - 1, width: bounds.width, height: 1).fill() }
    }

    private final class Trigger: ControlView {
        let label = LabelView("Advanced", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
        let chevron = IconView(name: .chevronRight, size: 14)
        var open = false { didSet { setAccessibilityExpanded(open); needsLayout = true } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            scalesWhenPressed = false
            label.lineHeight = 16
            addSubview(label)
            addSubview(chevron)
            setAccessibilityRole(.button)
            setAccessibilityLabel("Advanced")
            setAccessibilityExpanded(false)
        }
        override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
        override func updateLayer() {
            label.color = Themed.color(state.hoverOrPressed ? \.foreground : \.mutedForeground)
            chevron.strokeColor = label.color
            layer?.borderWidth = state.focusVisible ? 2 : 0
            layer?.borderColor = Themed.color(\.ring).cgColor(in: self)
        }
        override func layout() {
            super.layout()
            chevron.frame = NSRect(x: 16, y: 13, width: 14, height: 14)
            label.frame = NSRect(x: 36, y: 12, width: max(0, bounds.width - 52), height: 16)
            // `group-data-panel-open:rotate-90 duration-150` (AdvancedSettings.tsx:40-42).
            chevron.setRotation(open ? 90 : 0)
        }
    }
}
