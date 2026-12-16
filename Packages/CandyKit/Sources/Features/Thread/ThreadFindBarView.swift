import AppKit
import DesignSystem
import T3Protocol

/// ThreadFindBar.tsx:27-122. The owner cancels requests when this view closes.
public final class ThreadFindBarView: DSView {
    public let group: InputGroupView
    public var input: InputView { group.input }
    private let count = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let previous = ButtonView(icon: .chevronUp, variant: .ghost, size: .iconXs)
    private let next = ButtonView(icon: .chevronDown, variant: .ghost, size: .iconXs)
    private let close = ButtonView(icon: .x, variant: .ghost, size: .iconXs)
    private let retry = ButtonView("Retry", variant: .ghost, size: .xs)
    public var onStep: ((Int) -> Void)?
    public var onClose: (() -> Void)?
    public var onRetry: (() -> Void)?
    /// `label` names the bar: "Find in thread", or "Find in terminal" over a terminal (FindBar.tsx is shared).
    public init(frame: NSRect = .zero, label: String = "Find in thread") {
        group = InputGroupView(placeholder: label, variant: .popover, size: .lg)
        super.init(frame: frame)
        addSubview(group)
        [count, previous, next, close, retry].forEach(addSubview)
        previous.setAccessibilityLabel("Previous match")
        next.setAccessibilityLabel("Next match")
        close.setAccessibilityLabel("Close find")
        TooltipController.redesign(previous, "Previous match") { "⇧Return" }
        TooltipController.redesign(next, "Next match") { "Return" }
        TooltipController.redesign(close, "Close find") { "Esc" }
        input.setAccessibilityLabel(label)
        previous.action = { [weak self] in self?.onStep?(-1) }
        next.action = { [weak self] in self?.onStep?(1) }
        close.action = { [weak self] in self?.onClose?() }
        retry.action = { [weak self] in self?.onRetry?() }
        input.onSubmit = { [weak self] in self?.onStep?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
        input.onCommand = { [weak self] command in
            guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            self?.onClose?(); return true
        }
        present(query: "", index: 0, total: 0)
    }
    public func present(query: String, index: Int, total: Int, loading: Bool = false, failed: Bool = false, counting: Bool = false) {
        count.text = failed ? "Search failed" : counting ? "1/…" : loading ? "Searching…" : query.isEmpty ? "" : total == 0 ? "0/0" : "\(index + 1)/\(total)"
        count.color = !query.isEmpty && total == 0 && !loading && !failed && !counting ? Themed.color(\.destructive) : Themed.color(\.mutedForeground)
        previous.isEnabled = total > 0 && !loading && !failed && !counting
        next.isEnabled = previous.isEnabled
        retry.isHidden = !failed
        needsLayout = true
    }
    public func focus() {
        window?.makeFirstResponder(input)
        (window?.firstResponder as? NSTextView)?.selectAll(nil)
    }
    public override func layout() {
        super.layout()
        let classic = DesignGeometry.usesClassic(self)
        count.alignment = classic ? .left : .center
        let size: InputView.Size = classic ? .default : .sm
        if input.size != size { input.size = size }
        group.frame = bounds
        group.layoutSubtreeIfNeeded()
        var x = bounds.width - (classic ? 6 : 5)
        for button in [close, next, previous] {
            x -= 24; button.frame = NSRect(x: x, y: 6, width: 24, height: 24)
            if !classic { x -= 2 }
        }
        if !retry.isHidden { x -= 42; retry.frame = NSRect(x: x, y: 6, width: 42, height: 24) }
        let w = max(40, ceil(count.textWidth))
        x -= w + (classic ? 4 : 0)
        count.frame = NSRect(x: x, y: 10, width: w, height: 16)
        input.frame.size.width = max(0, x - 2)
    }
}

/// Server results identify entries, not native views (orchestrationV2.ts:3505-3551).
public struct ThreadFindResult: Decodable, Equatable, Sendable {
    public struct Match: Decodable, Equatable, Sendable {
        public var entryId: String
        public var runId: String?
        public var occurrence: Int
        public init(entryId: String, runId: String? = nil, occurrence: Int = 0) {
            self.entryId = entryId; self.runId = runId; self.occurrence = occurrence
        }
    }
    public var complete: Bool?
    public var snapshotSequence: Int?
    public var totalMatches: Int
    public var activeIndex: Int
    public var match: Match?
    public static func step(_ index: Int, count: Int, delta: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + delta) % count + count) % count
    }
}

/// index.css:2076-2084. Shared by messages and the composer.
public enum ThreadChatWidth {
    /// Redesign's Comfortable follows Capy's thread column (`mx-auto max-w-4xl px-4`, 864 inside), wider than T3's 736.
    /// Under Redesign, Comfortable takes Settings > Redesign > Reading width (`reading`), whose default is that column;
    /// Wide and Full keep T3's meaning.
    public static func maximum(_ setting: String, dither: Bool = false, reading: CGFloat = readingDefault) -> CGFloat {
        switch setting { case "wide": 1152; case "full": .greatestFiniteMagnitude; default: dither ? reading : 736 }
    }
    public static let readingDefault: CGFloat = 864
    public static let readingRange: ClosedRange<Double> = 520...1100
    /// The saved "Reading width".
    @MainActor public static var reading: CGFloat {
        CGFloat(ClientSettingsStore.shared.current["redesignReadingWidth"].doubleValue ?? Double(readingDefault))
    }
    /// The column's maximum from the saved settings.
    @MainActor public static func current(dither: Bool, reading: CGFloat = ThreadChatWidth.reading) -> CGFloat {
        maximum(ClientSettingsStore.shared.current.string("chatWidth"), dither: dither, reading: reading)
    }
}

/// T3 3814 threadFindStore.ts:74-104. Returning to an open find reveals its selection again.
public struct ThreadFindSessions {
    public struct State: Equatable {
        public var query: String
        public var result: ThreadFindResult?
        public init(query: String, result: ThreadFindResult?) { self.query = query; self.result = result }
    }
    private var states: [ThreadId: State] = [:]
    public init() {}
    public subscript(_ id: ThreadId) -> State? {
        get { states[id] }
        set { states[id] = newValue }
    }
}
