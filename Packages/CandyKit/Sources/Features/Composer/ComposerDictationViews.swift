import AppKit
import DesignSystem
import QuartzCore

/// Where a composer's dictation stands (`VoiceInputState.phase`, client-runtime voice-input/controller.ts).
public enum DictationPhase: Equatable, Sendable {
    case idle
    /// "Starting…": the microphone opens or the environment's status loads.
    case starting
    case recording
    case transcribing
    /// "Cleaning up…" (`post-processing`): the cleanup model rewrites the transcript; Skip inserts it as heard.
    case cleaning
    /// `code` picks the pill's short label (VoiceInputErrorPill.tsx:11-25); `message` is its tooltip.
    case error(code: String, message: String, settings: Bool)

    public var isBusy: Bool { self == .starting || self == .transcribing || self == .cleaning }
}

/// lucide icons outside the generated set (lucide-static 0.564.0).
public enum DictationIcons {
    public static let mic = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M12 19v3")),
        IconElement(.path(d: "M19 10v2a7 7 0 0 1-14 0v-2")),
        IconElement(.rect(x: 9, y: 2, w: 6, h: 13, rx: 3, ry: 3)),
    ])
    public static let micOff = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M12 19v3")),
        IconElement(.path(d: "M15 9.34V5a3 3 0 0 0-5.68-1.33")),
        IconElement(.path(d: "M16.95 16.95A7 7 0 0 1 5 12v-2")),
        IconElement(.path(d: "M18.89 13.23A7 7 0 0 0 19 12v-2")),
        IconElement(.path(d: "m2 2 20 20")),
        IconElement(.path(d: "M9 9v3a3 3 0 0 0 5.12 2.12")),
    ])
    public static let volumeX = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M11 4.702a.705.705 0 0 0-1.203-.498L6.413 7.587A1.4 1.4 0 0 1 5.416 8H3a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h2.416a1.4 1.4 0 0 1 .997.413l3.383 3.384A.705.705 0 0 0 11 19.298z")),
        IconElement(.path(d: "m22 9-6 6")),
        IconElement(.path(d: "m16 9 6 6")),
    ])
    public static let circleAlert = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.circle(cx: 12, cy: 12, r: 10)),
        IconElement(.path(d: "M12 8v4")),
        IconElement(.path(d: "M12 16h.01")),
    ])
}

/// The composer's one dictation control (ComposerSpeechButton.tsx:96-170): a mic that becomes a red stop square while
/// it records and a spinner while dictation starts or the transcript is on its way. It never moves or grows.
public final class ComposerDictationButton: DSView {
    public let button = ButtonView(nil, variant: .ghost, size: .iconSm)
    /// `size="compact"`: the `icon-xs` mic beside a text field's `xs` buttons.
    public convenience init(compact: Bool) {
        self.init(frame: .zero)
        if compact { button.size = .iconXs }
    }
    private let stop = CAShapeLayer()
    private let spinner = SpinnerView(size: .sm, tone: .current)
    public var onStart: (() -> Void)?
    public var onStop: (() -> Void)?
    /// The dictation shortcut's label, like "⇧⌘D", shown in the tooltip while idle or recording.
    public var shortcutLabel: String? { didSet { applyTooltip() } }
    public var phase: DictationPhase = .idle { didSet { if phase != oldValue { apply() } } }
    /// Another draft records: this mic dims in place (`busyElsewhere`).
    public var isDisabled = false { didSet { if isDisabled != oldValue { apply() } } }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(button)
        button.iconDefinition = DictationIcons.mic
        stop.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(stop)
        spinner.isHidden = true
        addSubview(spinner)
        button.action = { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .recording: self.onStop?()
            case .idle, .error: if !self.isDisabled { self.onStart?() }
            default: break
            }
        }
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    private var idle: Bool { if case .error = phase { return true }; return phase == .idle }

    private func apply() {
        let recording = phase == .recording
        button.iconDefinition = idle ? DictationIcons.mic : nil
        button.isEnabled = !(idle && isDisabled)
        stop.isHidden = !recording
        spinner.isHidden = !phase.isBusy
        spinner.color = Themed.color(\.foreground)
        button.setAccessibilityLabel(label)
        applyTooltip()
        needsLayout = true
        needsDisplay = true
    }

    /// `label` (ComposerSpeechButton.tsx:110-125).
    var label: String {
        switch phase {
        case .idle, .error: "Start voice input"
        case .recording: "Stop voice input"
        case .starting: "Starting…"
        case .transcribing: "Transcribing…"
        case .cleaning: "Cleaning up…"
        }
    }

    private func applyTooltip() {
        let shows = idle || phase == .recording
        let text = phase == .recording ? "\(label)\nEsc discards the recording" : label
        button.setTooltip(text, shortcut: shows ? shortcutLabel : nil)
    }

    public override func updateLayer() {
        super.updateLayer()
        stop.fillColor = Themed.color(\.destructive).cgColor(in: self)
    }

    public override func layout() {
        super.layout()
        button.frame = bounds
        // `StopGlyph`: a 12pt box with an 8pt square at radius 1.5.
        let box = CGRect(x: bounds.midX - 4, y: bounds.midY - 4, width: 8, height: 8)
        stop.path = CGPath(roundedRect: box, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        stop.frame = bounds
        spinner.frame = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? button : nil
    }
}

/// What floats above the composer while it dictates: the level meter while recording and transcribing
/// (`ComposerDictationLevelPill`), or the error with its action (`VoiceInputErrorPill`). Default themes draw the
/// error and cleanup notes as `rounded-full bg-popover shadow-lg` around `p-0.5 ring-1 ring-inset bg-muted/48 h-8`, and
/// the level as the capsule `VOICE_LEVEL_PILL_SURFACE` (VoiceInputPill.tsx at 6360, #58154); Redesign uses its floating pill.
public final class ComposerDictationPill: DSView {
    /// `cleaning` is the post-processing notice (ComposerSpeechButton.tsx:356-374): a spinner, "Cleaning up…" and Skip.
    /// `download` is a first-use model download beside the mic (`ComposerSpeechDownload`, ComposerSpeechButton.tsx:223-255
    /// at 6347): X to cancel, a spinner and "Downloading model N%", or "Starting…" before the first byte.
    public enum Content: Equatable { case level(live: Bool), error(label: String, message: String, action: String?), cleaning, download(percent: Int?) }
    public var content: Content? {
        didSet {
            guard content != oldValue else { return }
            let appears = isLevel && !row && { if case .level? = oldValue { return false }; return true }()
            apply()
            if appears { riseIn() }
        }
    }
    private var isLevel: Bool { if case .level? = content { return true }; return false }
    public var onAction: (() -> Void)?
    public var onDismiss: (() -> Void)?
    public var onCancelDownload: (() -> Void)?
    public var onSkip: (() -> Void)?
    /// `ComposerDictationLevel` as a bare row (`h-8 w-full`, `fadeEdges`) over an empty text field
    /// (`TextFieldDictationCover`, useTextFieldSpeech.tsx at 6360): no capsule, the bars `rowInset` from each side.
    public var row = false { didSet { needsDisplay = true; needsLayout = true } }
    public var rowInset: CGFloat = 12 { didSet { needsLayout = true } }
    var redesign = false { didSet { if redesign != oldValue { surface.isHidden = !redesign; needsDisplay = true; needsLayout = true } } }

    private let surface = DitherPillSurface()
    private let tint = CALayer()
    private let bars = CALayer()
    private var barLayers: [CALayer] = []
    /// The newest levels, oldest first (`getLevelHistory`).
    private var levels: [Double] = []
    private let dismiss = ButtonView(nil, icon: .x, variant: .ghost, size: .iconXs)
    private let alertIcon = IconView(definition: DictationIcons.circleAlert, size: 14, color: Themed.color(\.destructive))
    private let errorLabel = LabelView("", font: DSFont.ui(14, weight: .medium), color: Themed.color(\.destructive))
    private let actionButton = ButtonView("Record again", variant: .outline, size: .xs)
    private let cleaningSpinner = SpinnerView(size: .sm, tone: .muted)
    private let cleaningLabel = LabelView("Cleaning up…", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
    /// `size="sm-pill"`: h-7, px-2.5, rounded-full.
    private let skip = ButtonView("Skip", variant: .ghost, size: .sm)
    /// The capsule's meter: `w-48 h-[22px] mx-0.5` inside `px-0.75`, one bar per 4pt (VoiceLevelLine.tsx at 6360).
    static let height: CGFloat = 32, levelWidth: CGFloat = 192, levelInset: CGFloat = 5, meterHeight: CGFloat = 22, barPitch: CGFloat = 4
    /// `[mask-image:linear-gradient(90deg,transparent,#000_15%,#000_85%,transparent)]`: the bars fade just before the ends.
    private let meterMask = CAGradientLayer()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        surface.isHidden = true
        addSubview(surface)
        tint.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(tint)
        layer?.addSublayer(bars)
        meterMask.startPoint = CGPoint(x: 0, y: 0.5)
        meterMask.endPoint = CGPoint(x: 1, y: 0.5)
        meterMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        meterMask.locations = [0, 0.15, 0.85, 1]
        meterMask.actions = ["bounds": NSNull(), "position": NSNull()]
        bars.mask = meterMask
        [dismiss, alertIcon, errorLabel, actionButton].forEach(addSubview)
        dismiss.setAccessibilityLabel("Dismiss voice input error")
        dismiss.setTooltip("Dismiss", shortcut: "Esc")
        dismiss.action = { [weak self] in
            if case .download? = self?.content { self?.onCancelDownload?() } else { self?.onDismiss?() }
        }
        actionButton.action = { [weak self] in self?.onAction?() }
        [cleaningSpinner, cleaningLabel, skip].forEach(addSubview)
        skip.cornerRadii = (14, 14, 14, 14)
        skip.action = { [weak self] in self?.onSkip?() }
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Adds a level reading (about ten a second) and redraws the bars; nothing animates between readings.
    public func push(level: Double) {
        levels.append(level)
        if levels.count > 256 { levels.removeFirst(levels.count - 256) }
        layoutBars()
    }
    public func resetLevels() { levels = []; layoutBars() }

    public override var intrinsicContentSize: NSSize {
        switch content {
        case .level?: return NSSize(width: Self.levelWidth + 2 * Self.levelInset, height: Self.height)
        case .error(let label, _, let action)?:
            let text = (label as NSString).size(withAttributes: [.font: DSFont.ui(14, weight: .medium)]).width.rounded(.up)
            // The same sums as layout(): X at 4, icon, label, then the action 4pt from the end (or 8pt of air).
            let act = action == nil ? 8 : 6 + actionButton.intrinsicContentSize.width + 4
            return NSSize(width: 4 + 24 + 6 + 14 + 6 + text + 1 + act, height: Self.height)
        case .cleaning?:
            // ps-3, the spinner, gap-2, the status, then Skip inside p-0.5.
            return NSSize(width: 2 + 10 + 16 + 8 + cleaningLabel.intrinsicContentSize.width.rounded(.up) + skip.intrinsicContentSize.width + 2,
                          height: Self.height)
        case .download?:
            // The X, then gap-2, the spinner, gap-2, the status and pe-2.5.
            return NSSize(width: 4 + 24 + 8 + 14 + 8 + cleaningLabel.intrinsicContentSize.width.rounded(.up) + 10, height: Self.height)
        case nil: return .zero
        }
    }

    private func apply() {
        let error: (String, String, String?)? = if case .error(let l, let m, let a)? = content { (l, m, a) } else { nil }
        let percent: Int?? = if case .download(let p)? = content { .some(p) } else { nil }
        let downloading = percent != nil
        [alertIcon, errorLabel].forEach { $0.isHidden = error == nil }
        dismiss.isHidden = error == nil && !downloading
        dismiss.setAccessibilityLabel(downloading ? "Cancel download" : "Dismiss voice input error")
        dismiss.setTooltip(downloading ? "Cancel download" : "Dismiss", shortcut: downloading ? nil : "Esc")
        actionButton.isHidden = error?.2 == nil
        let cleaning = content == .cleaning
        [cleaningSpinner, cleaningLabel].forEach { $0.isHidden = !cleaning && !downloading }
        skip.isHidden = !cleaning
        if let percent { cleaningLabel.text = percent.map { "Downloading model \($0)%" } ?? "Starting…" }
        else if cleaning { cleaningLabel.text = "Cleaning up…" }
        bars.isHidden = error != nil || cleaning || downloading
        if let error {
            errorLabel.text = error.0
            errorLabel.setTooltip(error.1)
            errorLabel.setAccessibilityLabel(error.1)
            actionButton.title = error.2 ?? ""
        }
        if case .level(let live)? = content { bars.opacity = live ? 1 : 0.5 }
        setAccessibilityElement(content != nil)
        setAccessibilityRole(.group)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        needsLayout = true
    }

    public override func updateLayer() {
        super.updateLayer()
        guard let layer else { return }
        let error = { if case .error? = content { return true }; return false }()
        tint.isHidden = redesign || row
        tint.cornerRadius = bounds.height / 2
        if redesign || row {
            layer.backgroundColor = nil
            layer.borderWidth = 0
            layer.shadowOpacity = 0
        } else if isLevel {
            // `VOICE_LEVEL_PILL_SURFACE`: 4.6% of the text color over the background, opaque, a 10% hairline and
            // `0 2px 8px #0001`.
            tint.isHidden = true
            layer.backgroundColor = Themed.color(\.foreground).blended(over: Themed.color(\.background), alpha: 0.046).cgColor(in: self)
            layer.borderWidth = 1
            layer.borderColor = Themed.color(\.foreground, 0.1).cgColor(in: self)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 1 / 15
            layer.shadowRadius = 4
            layer.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            // `bg-popover` under `bg-muted/48` (or `bg-destructive/6`) with the inset ring, and `shadow-lg`.
            layer.backgroundColor = Themed.color(\.popover).cgColor(in: self)
            tint.backgroundColor = Themed.color(error ? \.destructive : \.muted, error ? 0.06 : 0.48).cgColor(in: self)
            layer.borderWidth = 1
            layer.borderColor = (error ? Themed.color(\.destructive, 0.24) : Themed.color(\.border)).cgColor(in: self)
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.1
            layer.shadowRadius = 7.5
            layer.shadowOffset = CGSize(width: 0, height: -10)
        }
        layer.cornerRadius = redesign ? 0 : bounds.height / 2
        for bar in barLayers { bar.backgroundColor = Themed.color(\.foreground).cgColor(in: self) }
        errorLabel.color = Themed.color(\.destructive)
        alertIcon.strokeColor = Themed.color(\.destructive)
    }

    public override func layout() {
        super.layout()
        surface.frame = bounds
        tint.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
        let h = bounds.height
        // `size-6`-ish X at the start, then the alert icon, the short label and the action at the end.
        dismiss.frame = CGRect(x: 4, y: (h - 24) / 2, width: 24, height: 24)
        alertIcon.frame = CGRect(x: dismiss.frame.maxX + 6, y: (h - 14) / 2, width: 14, height: 14)
        let aw = actionButton.isHidden ? 0 : actionButton.intrinsicContentSize.width
        actionButton.frame = CGRect(x: bounds.width - 4 - aw, y: (h - 24) / 2, width: aw, height: 24)
        let labelX = alertIcon.frame.maxX + 6
        errorLabel.frame = CGRect(x: labelX, y: (h - 20) / 2, width: max(0, (actionButton.isHidden ? bounds.width - 8 : actionButton.frame.minX - 6) - labelX), height: 20)
        bars.frame = row ? CGRect(x: rowInset, y: (h - 32) / 2, width: max(0, bounds.width - 2 * rowInset), height: 32)
            : CGRect(x: Self.levelInset, y: (h - Self.meterHeight) / 2, width: max(0, bounds.width - 2 * Self.levelInset), height: Self.meterHeight)
        bars.mask = row ? nil : meterMask
        meterMask.frame = bars.bounds
        let sw = skip.intrinsicContentSize.width
        skip.frame = CGRect(x: bounds.width - 2 - sw, y: (h - 28) / 2, width: sw, height: 28)
        if case .download? = content {
            cleaningSpinner.frame = CGRect(x: dismiss.frame.maxX + 8, y: (h - 14) / 2, width: 14, height: 14)
            cleaningLabel.frame = CGRect(x: cleaningSpinner.frame.maxX + 8, y: (h - 20) / 2,
                                         width: max(0, bounds.width - 10 - cleaningSpinner.frame.maxX - 8), height: 20)
        } else {
            cleaningSpinner.frame = CGRect(x: 12, y: (h - 16) / 2, width: 16, height: 16)
            cleaningLabel.frame = CGRect(x: cleaningSpinner.frame.maxX + 8, y: (h - 20) / 2,
                                         width: max(0, skip.frame.minX - cleaningSpinner.frame.maxX - 8), height: 20)
        }
        layoutBars()
    }

    /// `VoiceLevelLine fadeEdges="symmetric"` (VoiceLevelLine.tsx:61-92 at 6360): an odd count of bars one per 4pt,
    /// the newest at the right, shortening toward the capsule's round ends, each as opaque as its level. Under Reduce
    /// Motion every bar holds 7pt and follows the newest level's opacity.
    private func layoutBars() {
        let width = bars.bounds.width, height = bars.bounds.height
        // The row: one 2pt bar per 5pt (`BAR_PITCH`), as many as fit.
        let count = row ? max(1, Int((width + 3) / 5)) : 2 * Int(width / (2 * Self.barPitch)) + 1
        let scale = window?.backingScaleFactor ?? 2
        // Hairlines on a high density screen read thinner, so the bars widen a touch there.
        let barWidth: CGFloat = row || scale < 2 ? 2 : 2.15
        let still = Motion.reduced
        let current = CGFloat(levels.last ?? 0)
        while barLayers.count < count {
            let bar = CALayer()
            bar.cornerRadius = 1
            bar.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
            bar.backgroundColor = Themed.color(\.foreground).cgColor(in: self)
            bars.addSublayer(bar)
            barLayers.append(bar)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in barLayers.enumerated() {
            // A wider earlier layout can leave more layers than bars; those stay hidden and read no level.
            bar.isHidden = i >= count
            guard i < count else { continue }
            let index = levels.count - count + i
            let level: CGFloat = still ? 0.4 : levels.indices.contains(index) ? CGFloat(levels[index]) : 0
            let position = count > 1 ? CGFloat(i) / CGFloat(count - 1) : 1
            if row {
                // `fadeEdges`: the bars dissolve over the oldest 28% and the newest 6% of the row.
                let barHeight = max(2, level * height)
                let edge = min(1, position / 0.28, (1 - position) / 0.06)
                bar.frame = CGRect(x: CGFloat(i) * 5, y: (height - barHeight) / 2, width: 2, height: barHeight)
                bar.cornerRadius = 1
                bar.opacity = Float((still ? 0.3 + current * 0.6 : 0.4 + level * 0.6) * edge)
                continue
            }
            // 0 at either end, 1 at the center.
            let center = max(0, 1 - abs(2 * position - 1))
            let barHeight = still ? 7 : 2 + (height - 3) * level * (0.33 + 0.67 * center.squareRoot())
            // Bars sit on whole device pixels so they stay crisp.
            let x = (position * (width - barWidth) * scale).rounded() / scale
            bar.frame = CGRect(x: x, y: (height - barHeight) / 2, width: barWidth, height: barHeight)
            bar.cornerRadius = barWidth / 2
            bar.opacity = Float(0.28 + 0.72 * (still ? current : level))
        }
        CATransaction.commit()
    }

    /// The capsule rises 3pt into place from 94% (`origin-bottom`, 260ms ease-out) and its bars grow in from 20% of
    /// their height (`voice-level-in`, 240ms ease-out). Both end on the resting frame; nothing runs afterwards.
    private func riseIn() {
        guard window != nil, !Motion.reduced, let layer else { return }
        let ease = CAMediaTimingFunction(name: .easeOut)
        func animate(_ target: CALayer, _ key: String, from: Any, duration: CFTimeInterval) {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from
            a.duration = duration
            a.timingFunction = ease
            target.add(a, forKey: "voice-in-\(key)")
        }
        // A layer-backed view's transform scales about its bottom-left; shift by half the shrink to keep the bottom
        // center fixed (AppKit layers have y up, so the bottom edge is y = 0).
        let w = bounds.width
        var start = CATransform3DMakeTranslation(w * 0.03, -3, 0)
        start = CATransform3DScale(start, 0.94, 0.94, 1)
        animate(layer, "transform", from: NSValue(caTransform3D: start), duration: 0.26)
        animate(layer, "opacity", from: 0, duration: 0.26)
        // A plain sublayer scales about its center, as CSS `scale` does.
        animate(bars, "transform", from: NSValue(caTransform3D: CATransform3DMakeScale(1, 0.2, 1)), duration: 0.24)
        animate(bars, "opacity", from: 0, duration: 0.24)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        switch content {
        case .error?, .cleaning?, .download?: return super.hitTest(point)
        default: return nil
        }
    }
}
