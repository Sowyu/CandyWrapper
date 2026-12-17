import AppKit
import DesignSystem
import T3Protocol

/// `usePullRequestReviewStore` (pullRequestReviewStore.ts at 5258): the review being written, held until it is sent.
/// Line comments and the summary per pull request, kept under T3's storage key so they survive a relaunch (#42090).
@MainActor
public final class PullRequestReviewStore {
    public static let shared = PullRequestReviewStore(defaults: .standard)
    public static let didChange = Notification.Name("PullRequestReviewStore.didChange")
    static let storageKey = "t3code:pull-request-review-drafts:v1"
    public private(set) var drafts: [String: [PullRequestReviewCommentDraft]] = [:]
    public private(set) var summaries: [String: String] = [:]
    public private(set) var commentBodies: [String: String] = [:]
    private let defaults: UserDefaults?

    /// `defaults` nil keeps the drafts in memory only.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        restore()
    }

    /// `pullRequestReviewKey` (line 28): project, host and repository lower cased, number.
    public static func key(_ ref: PullRequestRef) -> String {
        "\(ref.projectId)\u{1f}\(ref.host?.lowercased() ?? "")\u{1f}\(ref.repository.lowercased())\u{1f}\(ref.number)"
    }

    /// `nextPendingReviewCommentId` (:11-14): a counter would restart below persisted ids.
    public func nextId() -> String { "pending-review-comment-\(UUID().uuidString.lowercased())" }

    public func comments(_ key: String) -> [PullRequestReviewCommentDraft] { drafts[key] ?? [] }
    public func summary(_ key: String) -> String { summaries[key] ?? "" }

    public func add(_ key: String, _ comment: PullRequestReviewCommentDraft) { drafts[key, default: []].append(comment); changed() }
    public func remove(_ key: String, ids: Set<String>) {
        let rest = (drafts[key] ?? []).filter { !ids.contains($0.id) }
        drafts[key] = rest.isEmpty ? nil : rest
        changed()
    }
    public func clear(_ key: String) { drafts[key] = nil; changed() }
    public func setSummary(_ key: String, _ body: String) { summaries[key] = body; changed() }
    /// The unsent comment lives here, not in the form, so leaving the pull request keeps it (#49137,
    /// pullRequestReviewStore.ts:101-112 at 6316).
    public func commentBody(_ key: String) -> String { commentBodies[key] ?? "" }
    public func setCommentBody(_ key: String, _ body: String) { commentBodies[key] = body.isEmpty ? nil : body; changed() }
    /// A form reopened while the post ran is editable, so only the exact text that went is dropped.
    public func clearCommentBody(_ key: String, submitted: String) {
        guard commentBodies[key] == submitted else { return }
        commentBodies[key] = nil
        changed()
    }
    /// Only the exact summary the host accepted goes (line 78): a revision typed meanwhile is new work.
    public func clearSummary(_ key: String, submitted: String) {
        guard summaries[key] == submitted else { return }
        summaries[key] = nil
        changed()
    }

    private func changed() {
        persist()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// `restoreReviewDrafts` (:45-58): entries that fail the draft schema are dropped, empty lists too.
    private func restore() {
        guard let data = defaults?.data(forKey: Self.storageKey), let json = try? JSONValue(parsing: data) else { return }
        for (key, list) in json["drafts"]?.objectValue ?? [:] {
            let valid = (list.arrayValue ?? []).compactMap(PullRequestReviewCommentDraft.init(stored:))
            if !valid.isEmpty { drafts[key] = valid }
        }
        for (key, body) in json["summaries"]?.objectValue ?? [:] {
            if let body = body.stringValue { summaries[key] = body }
        }
        for (key, body) in json["commentBodies"]?.objectValue ?? [:] {
            if let body = body.stringValue { commentBodies[key] = body }
        }
    }

    private func persist() {
        guard let defaults else { return }
        let json = JSONValue.object([
            "drafts": .object(drafts.mapValues { .array($0.map(\.stored)) }),
            "summaries": .object(summaries.mapValues { .string($0) }),
            "commentBodies": .object(commentBodies.mapValues { .string($0) }),
        ])
        defaults.set(json.utf8, forKey: Self.storageKey)
    }
}

/// `PullRequestComposer` (PullRequestComposer.tsx:102-186) with `PullRequestCommentForm` and
/// `PullRequestReviewForm`: the popover's mode toggle or title, discard and close buttons, then the
/// comment box (Close or Reopen with comment, Comment) or the review summary with the verdict select
/// and Submit review. Both drafts outlive the popover; the caller runs the requests and reports back
/// through `commentSubmitting` and `reviewPending`.
public final class PullRequestComposerView: DSView {
    static let width: CGFloat = 384 - 2 - 32

    public let reviewKey: String
    private let terminology: ChangeRequestTerminology
    private let canComment: Bool
    private let verdicts: [String]
    private let followUp: String?
    private let summaryRequired: Bool
    private let store: PullRequestReviewStore
    private let modeToggle: ToggleGroupView?
    private let titleLabel = LabelView("", font: DSFont.ui(14, weight: .semibold))
    private let discard = ButtonView(nil, icon: .trash2, variant: .ghost, size: .iconXs)
    private let close = ButtonView(nil, icon: .x, variant: .ghost, size: .iconXs)
    public let commentBox = TextareaView(placeholder: "Leave a comment")
    public let reviewBox = TextareaView()
    private let followUpButton: ButtonView?
    /// "Close with comment" asks first: one press relabels it "Confirm close?" (PullRequestCommentForm.tsx:116-139).
    private let closeConfirm = InlineActionConfirm()
    private var closeArmed = false
    private var submittedComment: String?
    private let commentButton = ButtonView("Comment", icon: .send, variant: .outline, size: .xs)
    private let verdictSelect: SelectView?
    private let submit = ButtonView("Submit review", variant: .default, size: .xs)
    private var observer: NSObjectProtocol?
    public private(set) var mode: String

    /// "comment", "close" or "reopen" while that request runs; the box locks.
    public var commentSubmitting: String? { didSet { update() } }
    /// The detail's own action is running (`actionPending`).
    public var actionPending = false { didSet { update() } }
    public var reviewPending = false { didSet { update() } }

    public var onComment: ((String) -> Void)?
    public var onCommentAction: ((_ body: String, _ action: String) -> Void)?
    public var onReview: ((_ verdict: String, _ body: String, _ comments: [PullRequestReviewCommentDraft]) -> Void)?
    public var onClose: (() -> Void)?

    public init(detail d: PullRequestDetail, reviewKey: String, store: PullRequestReviewStore = .shared,
                completionScope: (@MainActor () -> PullRequestCompletionScope?)? = nil) {
        self.terminology = ChangeRequestTerminology.of(kind: d.provider)
        self.reviewKey = reviewKey
        self.store = store
        let offer = PullRequestWriteLogic.composerOffer(d)
        canComment = offer.canComment
        verdicts = offer.verdicts
        followUp = PullRequestWriteLogic.commentFollowUp(d)
        summaryRequired = d.provider == "forgejo"
        modeToggle = canComment && !verdicts.isEmpty ? ToggleGroupView(variant: .segmented, items: [("Comment", nil), ("Review", nil)], selected: 0) : nil
        if let followUp {
            let b = ButtonView(followUp == "close" ? "Close with comment" : "Reopen with comment",
                               icon: followUp == "close" ? .gitPullRequestClosed : .gitPullRequestArrow,
                               variant: followUp == "close" ? .destructiveOutline : .outline, size: .xs)
            followUpButton = b
        } else {
            followUpButton = nil
        }
        let labels = verdicts.compactMap { v in PullRequestWriteLogic.verdicts.first { $0.value == v }?.label }
        verdictSelect = verdicts.isEmpty ? nil : SelectView(options: labels, selected: 0, size: .xs)
        let started = !store.comments(reviewKey).isEmpty || !store.summary(reviewKey).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        mode = PullRequestWriteLogic.composerMode(canComment: canComment, verdicts: verdicts, reviewStarted: started)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 160))
        titleLabel.lineHeight = 14
        [modeToggle, titleLabel, discard, close, commentBox, reviewBox, followUpButton, commentButton, verdictSelect, submit]
            .compactMap { $0 }.forEach(addSubview)
        for b in [discard, close] { b.iconSize = 14 }
        discard.setAccessibilityLabel("Discard pending line comments")
        discard.setTooltip("Discard pending line comments")
        close.setAccessibilityLabel("Close composer")
        commentBox.setAccessibilityLabel("Comment on this \(terminology.singular)")
        reviewBox.setAccessibilityLabel("Review summary")
        reviewBox.placeholder = summaryRequired && verdicts.contains("request-changes")
            ? "Summarize your review (required to request changes)" : "Summarize your review (optional)"
        reviewBox.text = store.summary(reviewKey)
        commentBox.text = store.commentBody(reviewKey)
        followUpButton?.iconSize = 14
        commentButton.iconSize = 14
        // The longest label holds the close button's width, so the confirming click lands on it.
        if followUp == "close" { followUpButton?.reservedTitles = ["Close with comment"] }
        if let verdictSelect {
            verdictSelect.fitsContent = true
            verdictSelect.alignItemWithTrigger = false
            verdictSelect.popupSide = .top
            verdictSelect.optionGlyphs = verdicts.map { Self.verdictIcon($0).definition }
            verdictSelect.setAccessibilityLabel("Review verdict")
            verdictSelect.onChange = { [weak self] _ in self?.update() }
        }
        modeToggle?.onChange = { [weak self] i in
            guard let self else { return }
            guard let i else { self.update(); return }
            self.mode = i == 1 ? "review" : "comment"
            self.update()
            self.focusBox()
        }
        close.action = { [weak self] in self?.onClose?() }
        discard.action = { [weak self] in guard let self else { return }; self.store.clear(self.reviewKey) }
        commentBox.onChange = { [weak self] text in guard let self else { return }; self.store.setCommentBody(self.reviewKey, text) }
        reviewBox.onChange = { [weak self] text in guard let self else { return }; self.store.setSummary(self.reviewKey, text) }
        commentBox.onCommand = { [weak self] sel in self?.commandEnter(sel, submit: { self?.sendComment("comment") }) ?? false }
        commentButton.action = { [weak self] in self?.sendComment("comment") }
        // The popover sits outside the detail panel, so the scope comes in (PullRequestComposer.tsx).
        PullRequestCompletion.attach(to: commentBox, scope: completionScope ?? { nil })
        PullRequestCompletion.attach(to: reviewBox, scope: completionScope ?? { nil })
        followUpButton?.action = { [weak self] in
            guard let self, let f = self.followUp else { return }
            guard f == "close" else { self.sendComment(f); return }
            let confirmed = self.closeConfirm.press("close", slot: "follow-up",
                                                    contains: { [weak self] e in InlineActionConfirm.hits(e, self?.followUpButton) },
                                                    onDisarm: { [weak self] in self?.closeArmed = false; self?.update() })
            self.closeArmed = !confirmed
            if confirmed { self.sendComment(f) }
            self.update()
        }
        submit.action = { [weak self] in self?.sendReview() }
        observer = NotificationCenter.default.addObserver(forName: PullRequestReviewStore.didChange, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        setAccessibilityLabel("\(terminology.title) composer")
        for d in [commentDictation, reviewDictation] {
            addSubview(d.button)
            d.onChange = { [weak self] in self?.needsLayout = true }
        }
        update()
    }

    /// Each box dictates on its own, the mic first in its button row (PullRequestCommentForm.tsx:168 and
    /// PullRequestReviewForm.tsx:202 at 6360, c85d66e709).
    private lazy var commentDictation = TextFieldDictation(field: commentBox, ownerKey: "pr-comment:" + reviewKey)
    private lazy var reviewDictation = TextFieldDictation(field: reviewBox, ownerKey: "pr-review:" + reviewKey)
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { commentDictation.detach(); reviewDictation.detach() }
    }

    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    static func verdictIcon(_ v: String) -> IconName { v == "approve" ? .check : v == "request-changes" ? .circleX : .messageSquare }

    private var pending: [PullRequestReviewCommentDraft] { store.comments(reviewKey) }
    private var selectedVerdict: String? { verdictSelect?.selectedIndex.flatMap { verdicts.indices.contains($0) ? verdicts[$0] : nil } }

    /// Opening picks the mode with work waiting in it (Composer line 76).
    public func prepareToOpen() {
        let started = !pending.isEmpty || !store.summary(reviewKey).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        mode = PullRequestWriteLogic.composerMode(canComment: canComment, verdicts: verdicts, reviewStarted: started)
        update()
    }

    public func focusBox() { window?.makeFirstResponder(mode == "review" ? reviewBox : commentBox) }

    /// ⌘Enter sends (CommentForm lines 98-110).
    private func commandEnter(_ sel: Selector, submit: () -> Void) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true else { return false }
        submit()
        return true
    }

    private func sendComment(_ action: String) {
        let trimmed = commentBox.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, commentSubmitting == nil, !actionPending else { return }
        commentSubmitting = action
        submittedComment = commentBox.text
        if action == "comment" { onComment?(trimmed) } else { onCommentAction?(trimmed, action) }
    }

    /// The comment landed: the box empties (CommentForm lines 80-83), unless it was edited meanwhile.
    public func commentPosted() {
        if let submittedComment { store.clearCommentBody(reviewKey, submitted: submittedComment) }
        submittedComment = nil
        commentBox.text = store.commentBody(reviewKey)
        commentSubmitting = nil
    }

    private func sendReview() {
        guard !reviewPending, let v = selectedVerdict else { return }
        let body = store.summary(reviewKey)
        guard PullRequestWriteLogic.canSubmitReview(verdict: v, body: body, pendingComments: pending.count, summaryRequired: summaryRequired) else { return }
        reviewPending = true
        onReview?(v, body, pending)
    }

    /// The review landed: drop what was sent (ReviewForm lines 107-113).
    public func reviewSubmitted(body: String, comments: [PullRequestReviewCommentDraft]) {
        store.remove(reviewKey, ids: Set(comments.map(\.id)))
        store.clearSummary(reviewKey, submitted: body)
        reviewBox.text = store.summary(reviewKey)
        reviewPending = false
    }

    private func update() {
        let review = mode == "review"
        let count = pending.count
        modeToggle?.selectedIndex = review ? 1 : 0
        if let t = modeToggle?.items.last { t.title = count > 0 ? "Review (\(count))" : "Review" }
        titleLabel.isHidden = modeToggle != nil
        titleLabel.text = review ? "Review \(terminology.singular)" : "Comment on \(terminology.singular)"
        discard.isHidden = !(review && count > 0)
        discard.isEnabled = !reviewPending
        commentBox.isHidden = review
        commentButton.isHidden = review
        followUpButton?.isHidden = review
        reviewBox.isHidden = !review
        verdictSelect?.isHidden = !review
        commentDictation.offered = !review
        reviewDictation.offered = review
        submit.isHidden = !review
        let locked = commentSubmitting != nil || actionPending
        commentBox.isEnabled = !locked
        let hasComment = !commentBox.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commentButton.isEnabled = hasComment && !locked
        commentButton.title = commentSubmitting == "comment" ? "Posting..." : "Comment"
        followUpButton?.isEnabled = hasComment && !locked
        if let f = followUp {
            followUpButton?.title = commentSubmitting == f ? (f == "close" ? "Closing..." : "Reopening...")
                : f == "close" ? (closeArmed ? "Confirm close?" : "Close with comment") : "Reopen with comment"
        }
        verdictSelect?.isEnabled = !reviewPending
        if let v = selectedVerdict, let select = verdictSelect {
            let icon = IconView(name: Self.verdictIcon(v), size: 12)
            select.leading = icon
        }
        submit.title = reviewPending ? "Submitting..." : "Submit review"
        submit.isEnabled = !reviewPending && selectedVerdict.map {
            PullRequestWriteLogic.canSubmitReview(verdict: $0, body: store.summary(reviewKey), pendingComments: count, summaryRequired: summaryRequired)
        } == true
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var boxHeight: CGFloat {
        let box = mode == "review" ? reviewBox : commentBox
        box.frame.size.width = Self.width
        return box.intrinsicContentSize.height
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width, height: headerHeight + 12 + boxHeight + 8 + 24)
    }

    /// The `mb-3` row: the mode toggle group (28) or the title beside the 24pt buttons.
    private var headerHeight: CGFloat { modeToggle.map { max(24, $0.intrinsicContentSize.height) } ?? 24 }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let hh = headerHeight
        if let modeToggle { modeToggle.frame = NSRect(x: 0, y: 0, width: modeToggle.intrinsicContentSize.width, height: modeToggle.intrinsicContentSize.height) }
        titleLabel.frame = NSRect(x: 0, y: (hh - 14) / 2, width: max(0, w - 56), height: 14)
        close.frame = NSRect(x: w - 24, y: (hh - 24) / 2, width: 24, height: 24)
        discard.frame = NSRect(x: w - 24 - 4 - 24, y: (hh - 24) / 2, width: 24, height: 24)
        let bh = boxHeight
        commentBox.frame = NSRect(x: 0, y: hh + 12, width: w, height: bh)
        reviewBox.frame = NSRect(x: 0, y: hh + 12, width: w, height: bh)
        let y = hh + 12 + bh + 8
        var r = w
        let cw = ceil(commentButton.intrinsicContentSize.width)
        commentButton.frame = NSRect(x: r - cw, y: y, width: cw, height: 24); r -= cw + 8
        if let f = followUpButton {
            let fw = ceil(f.intrinsicContentSize.width)
            f.frame = NSRect(x: r - fw, y: y, width: fw, height: 24)
            r -= fw + 8
        }
        commentDictation.button.frame = NSRect(x: r - 24, y: y, width: 24, height: 24)
        let sw = ceil(submit.intrinsicContentSize.width)
        submit.frame = NSRect(x: w - sw, y: y, width: sw, height: 24)
        reviewDictation.button.frame = NSRect(x: submit.frame.minX - 8 - 24, y: y, width: 24, height: 24)
        commentDictation.layout(in: self)
        reviewDictation.layout(in: self)
        if let verdictSelect {
            let vw = ceil(verdictSelect.intrinsicContentSize.width)
            verdictSelect.frame = NSRect(x: 0, y: y, width: vw, height: 24)
        }
    }

    public override func updateLayer() { titleLabel.color = Themed.color(\.popoverForeground) }
}
