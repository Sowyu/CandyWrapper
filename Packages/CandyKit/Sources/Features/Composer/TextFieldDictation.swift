import AppKit
import DesignSystem
import T3Protocol

/// What a recording writes into and reports to: the composer, or a plain text field (`useTextFieldSpeech`).
@MainActor
public protocol DictationTarget: AnyObject {
    var window: NSWindow? { get }
    /// The draft and caret, for the transcript cleanup's context.
    var dictationDraft: (text: String, caret: Int) { get }
    /// The phase and what floats beside the mic for it.
    func showDictation(_ phase: DictationPhase, pill: ComposerDictationPill.Content?)
    /// A level reading, or nil to clear the bars when a recording starts.
    func dictationLevel(_ level: Double?)
    func markDictationPoint() -> AnyObject
    func dropDictationMark(_ mark: AnyObject)
    /// False when the transcript was only silence.
    func insertDictationTranscript(_ transcript: String, at mark: AnyObject, locale: String) -> Bool
}

extension ComposerView: DictationTarget {
    public var dictationDraft: (text: String, caret: Int) { (text, expandedCaret) }
    public func showDictation(_ phase: DictationPhase, pill: ComposerDictationPill.Content?) {
        dictation.phase = phase
        setDictationPill(pill)
    }
    public func dictationLevel(_ level: Double?) {
        if let level { dictationPill.push(level: level) } else { dictationPill.resetLevels() }
    }
    public func markDictationPoint() -> AnyObject { markInsertionPoint() }
    public func dropDictationMark(_ mark: AnyObject) { (mark as? InsertionMark).map(dropInsertionMark) }
    public func insertDictationTranscript(_ transcript: String, at mark: AnyObject, locale: String) -> Bool {
        guard let mark = mark as? InsertionMark else { return false }
        return insertTranscript(transcript, at: mark, locale: locale)
    }
}

/// Dictation in a plain text field (useTextFieldSpeech.tsx and TextFieldDictationCover at 6360, c85d66e709): a compact
/// mic the host places among its buttons, which turns into Stop while it records. From the start of a recording until
/// its transcript lands, level bars stand in for an empty field, which keeps its place and height underneath. A field
/// that already had text stays readable, with the level capsule above it. The app's dictation session records.
@MainActor
public final class TextFieldDictation: DictationTarget {
    /// The app's session, set once at launch.
    public static var toggle: ((TextFieldDictation) -> Void)?
    /// Discards the recording `owner` holds.
    public static var cancel: ((String) -> Void)?
    public static var skip: (() -> Void)?
    public static var errorAction: (() -> Void)?
    /// A destination is set, so the mic shows (`available`).
    public static var available: () -> Bool = { false }
    /// The recording's owner and phase.
    public static var session: () -> (owner: String?, phase: DictationPhase) = { (nil, .idle) }
    private struct Weak { weak var value: TextFieldDictation? }
    private static var live: [Weak] = []

    /// Updates every field's mic after the session or the destination changed.
    public static func syncAll() {
        live.removeAll { $0.value == nil }
        live.forEach { $0.value?.sync() }
    }

    /// The field holding focus in `window`: the dictation shortcut targets it (`useDictationShortcut` `targetRef`).
    public static func focused(in window: NSWindow?) -> TextFieldDictation? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        live.removeAll { $0.value == nil }
        return live.lazy.compactMap(\.value).first { $0.field.map(responder.isDescendant) == true }
    }

    /// The draft the field writes; a new one drops a recording the old one held (`ownerChanged`).
    public var ownerKey: String {
        didSet { if ownerKey != oldValue, Self.session().owner == oldValue, Self.session().phase != .idle { Self.cancel?(oldValue) } }
    }
    public private(set) weak var field: TextareaView?
    public let button = ComposerDictationButton(compact: true)
    private let cover = ComposerDictationPill()
    private let pill = ComposerDictationPill()
    private var hadText = false
    public private(set) var phase: DictationPhase = .idle
    /// False while the host hides the field, as a mode switch does.
    public var offered = true { didSet { if offered != oldValue { sync() } } }
    /// The mic showed or hid, or the capsule changed: the host lays out again.
    public var onChange: (() -> Void)?

    /// `flush` lines the bars up with a bare textarea (`px-1`) instead of a framed one (`px-3`).
    public init(field: TextareaView, ownerKey: String, flush: Bool = false) {
        self.field = field
        self.ownerKey = ownerKey
        cover.row = true
        cover.rowInset = flush ? 4 : 12
        cover.isHidden = true
        pill.isHidden = true
        field.addSubview(cover)
        button.onStart = { [weak self] in self.map { Self.toggle?($0) } }
        button.onStop = { [weak self] in self.map { Self.toggle?($0) } }
        pill.onAction = { Self.errorAction?() }
        pill.onDismiss = { [weak self] in self.map { Self.cancel?($0.ownerKey) } }
        pill.onSkip = { Self.skip?() }
        Self.live.append(Weak(value: self))
        sync()
    }

    /// The field left its window: a recording it owns stops with it (a draft can't outlive its editor).
    public func detach() {
        if Self.session().owner == ownerKey, Self.session().phase != .idle { Self.cancel?(ownerKey) }
        pill.removeFromSuperview()
    }

    private func sync() {
        let session = Self.session()
        let owns = session.owner == ownerKey && session.phase != .idle
        if !owns, phase != .idle { showDictation(.idle, pill: nil) }
        // Another editor recording takes the mic away here (`busyElsewhere`).
        let shows = offered && (owns || (Self.available() && session.phase == .idle))
        button.shortcutLabel = ActiveKeymap.label(for: "composer.dictation")
        if button.isHidden == shows { button.isHidden = !shows; onChange?() }
    }

    /// Places the cover over the field and the capsule above it. The host calls this from its own layout, with the
    /// view the capsule floats in.
    public func layout(in host: NSView) {
        guard let field else { return }
        if pill.superview !== host { host.addSubview(pill, positioned: .above, relativeTo: nil) }
        cover.frame = field.bounds
        let redesign = ThemeRuntime.isDither(dark: field.effectiveAppearance.isDark)
        pill.redesign = redesign
        let size = pill.intrinsicContentSize
        let frame = host.convert(field.bounds, from: field)
        // `absolute inset-x-0 bottom-full mb-1 flex justify-center`.
        let y = host.isFlipped ? frame.minY - 4 - size.height : frame.maxY + 4
        pill.frame = CGRect(x: (frame.midX - size.width / 2).rounded(), y: y, width: size.width, height: size.height)
    }

    // MARK: DictationTarget

    public var window: NSWindow? { field?.window }
    public var dictationDraft: (text: String, caret: Int) {
        (field?.text ?? "", field?.selectedRange.location ?? 0)
    }

    public func showDictation(_ phase: DictationPhase, pill content: ComposerDictationPill.Content?) {
        let was = self.phase
        self.phase = phase
        button.phase = phase
        if was == .idle, phase != .idle { hadText = !(field?.text.isEmpty ?? true) }
        let heard = phase == .recording || phase == .transcribing || phase == .cleaning
        let covers = !hadText && heard
        cover.content = covers ? .level(live: phase == .recording) : nil
        cover.isHidden = !covers
        field?.hidesContent = covers
        // `readOnly={speech.freezesEditor}`: nothing edits the draft while its transcript is on the way.
        field?.isReadOnly = phase == .transcribing || phase == .cleaning
        // The capsule floats only over a field that had text; errors and cleanup float there either way.
        let floating: ComposerDictationPill.Content? = switch content {
        case .level?: hadText && phase != .cleaning ? content : nil
        default: content
        }
        pill.content = floating
        pill.isHidden = floating == nil
        onChange?()
        if let host = pill.superview { layout(in: host) }
    }

    public func dictationLevel(_ level: Double?) {
        if let level { cover.push(level: level); pill.push(level: level) } else { cover.resetLevels(); pill.resetLevels() }
    }

    private final class Mark {
        let location: Int, prefix: String, selection: NSRange, selected: String
        init(location: Int, prefix: String, selection: NSRange, selected: String) {
            self.location = location; self.prefix = prefix; self.selection = selection; self.selected = selected
        }
    }

    public func markDictationPoint() -> AnyObject {
        let text = (field?.text ?? "") as NSString
        let selection = field?.selectedRange ?? NSRange(location: text.length, length: 0)
        let safe = NSMaxRange(selection) <= text.length ? selection : NSRange(location: text.length, length: 0)
        return Mark(location: safe.location, prefix: text.substring(to: safe.location), selection: safe, selected: text.substring(with: safe))
    }

    public func dropDictationMark(_ mark: AnyObject) {}

    /// `resolveTranscriptCommit`: at the point the recording started, replacing the selection then if it is still
    /// there; at the caret if the text before that point changed.
    public func insertDictationTranscript(_ transcript: String, at mark: AnyObject, locale: String) -> Bool {
        guard let field, let mark = mark as? Mark else { return false }
        let ns = field.text as NSString
        let unchanged = mark.location <= ns.length && ns.substring(to: mark.location) == mark.prefix
        let selection = unchanged && mark.selection.length > 0 && NSMaxRange(mark.selection) <= ns.length
            && ns.substring(with: mark.selection) == mark.selected ? mark.selection
            : NSRange(location: unchanged ? mark.location : min(field.selectedRange.location, ns.length), length: 0)
        guard let result = Speech.commit(text: field.text, selection: selection, transcript: transcript, locale: locale) else { return false }
        // `commitDraft` focuses the field and puts the caret after the transcript.
        field.window?.makeFirstResponder(field)
        field.replaceText(in: NSRange(location: 0, length: ns.length), with: result.text, caret: result.caret)
        return true
    }
}
