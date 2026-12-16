import Foundation
import T3Protocol
import T3Store

/// The composer's pure rules, ported from T3's web client. Spec: docs/research/I-composer-flow.md.
public enum ComposerLogic {
    /// Client setting `sendShortcut` (contracts settings.ts:455-457), default `enter`.
    public enum SendShortcut: String, Sendable, CaseIterable {
        case enter
        case modEnterMultiline = "mod-enter-multiline"
        case modEnter = "mod-enter"
    }

    /// What a keydown in the editor asks for.
    public enum SubmitIntent: Sendable, Equatable {
        case foreground
        /// Cmd/Ctrl+Enter while a turn runs: the follow-up action that isn't the default.
        case alternate
        /// `composer.sendBackground` (a draft) or `composer.sendAndNewThread` (a thread).
        case background
        /// `composer.sendAndNextThread`: send, then open the next thread in the sidebar (#45418, 6316).
        case next
    }

    /// One Return keydown, as `composerSubmissionIntentForKey` sees it.
    public struct Key: Sendable, Equatable {
        public var isReturn: Bool
        public var shift = false
        public var option = false
        /// Command (`mod` on macOS).
        public var mod = false
        public var control = false
        public var isRepeat = false
        public var composing = false
        public init(isReturn: Bool, shift: Bool = false, option: Bool = false, mod: Bool = false, control: Bool = false,
                    isRepeat: Bool = false, composing: Bool = false) {
            self.isReturn = isReturn; self.shift = shift; self.option = option; self.mod = mod; self.control = control
            self.isRepeat = isRepeat; self.composing = composing
        }
    }

    /// `composerSubmissionIntentForKey` (composer-logic.ts:39-72), pinned by composer-logic.test.ts:80-158.
    /// The keybindings decide first (`composer.sendAlternate`, `composer.sendBackground`,
    /// `composer.sendAndNewThread` in the composer's context); any other bound command is not a send.
    /// Nil means "not a send": the editor handles the key (a newline for Return).
    public static func submitIntent(_ key: Key, prompt: String, mode: SendShortcut, turnRunning: Bool,
                                    isDraft: Bool = false, keymap: Keymap = .default) -> SubmitIntent? {
        guard key.isReturn, !key.composing, !key.isRepeat else { return nil }
        let stroke = KeyStroke(key: "enter", meta: key.mod, ctrl: key.control, shift: key.shift, alt: key.option)
        let needsModifier = requiresModifier(mode, prompt: prompt)
        let context = KeybindingContext(["composerFocus": true, "draftThreadRoute": isDraft, "turnRunning": turnRunning,
                                         "composerRequiresModifier": needsModifier])
        let command = keymap.resolve(stroke, context: context)
        if command == "composer.sendAlternate", turnRunning { return .alternate }
        if command == "composer.sendBackground", isDraft { return .background }
        if command == "composer.sendAndNewThread", !isDraft { return .background }
        if command == "composer.sendAndNextThread", !isDraft { return .next }
        // The window's shortcut handler takes `thread.steerQueuedMessage` whenever something is queued, so here the queue
        // is empty and Ctrl+Enter sends (composer-logic.ts:115-117 at 6316).
        guard command == nil || command == "thread.steerQueuedMessage", !key.shift, !key.option else { return nil }
        if needsModifier, !key.mod, !key.control { return nil }
        return .foreground
    }

    /// `composerRequiresModifier` (composer-logic.ts:49-57).
    public static func requiresModifier(_ mode: SendShortcut, prompt: String) -> Bool {
        mode == .modEnter || (mode == .modEnterMultiline && (prompt.contains("\n") || prompt.contains("\r")))
    }

    // MARK: Approvals

    /// A send while approvals are pending declines them first, then goes only if every one was declined,
    /// the draft stayed as sent, no approval arrived meanwhile and the thread is still open
    /// (ChatView.tsx:5222-5263, a93b03c8a5). `toast` is the info toast's title when it stops for a reason
    /// the user can act on; its description is "Send again when it's ready."
    public static func approvalRedirect(declined: Bool, draftChanged: Bool, approvalResponding: Bool, approvalArrived: Bool,
                                        threadChanged: Bool) -> (sends: Bool, toast: String?) {
        if declined, !draftChanged, !approvalArrived, !threadChanged { return (true, nil) }
        guard draftChanged || approvalResponding || (declined && approvalArrived) else { return (false, nil) }
        let title = draftChanged
            ? declined ? "Approval declined. Your message changed, so it wasn't sent." : "Your message changed, so it wasn't sent."
            : approvalResponding ? "An approval is already being answered, so your message wasn't sent."
            : "Another approval arrived, so your message wasn't sent."
        return (false, title)
    }

    // MARK: Placeholder

    /// The states `ChatComposer.tsx:7482-7499` reads, in priority order.
    public struct PlaceholderInput: Sendable, Equatable {
        public var approvalPending = false
        /// nil: no question open. true: choice only. false: custom answers allowed.
        public var questionChoiceOnly: Bool?
        public var projectRequired = false
        public var noProvider = false
        /// T3's session phase `disconnected`: the thread has no runtime yet (a draft or an unstarted thread).
        public var disconnected = false
        /// The shown approval takes the message as decline feedback (ChatComposer.tsx:3782-3785).
        public var approvalFeedback = false
        public init(approvalPending: Bool = false, questionChoiceOnly: Bool? = nil, projectRequired: Bool = false,
                    noProvider: Bool = false, disconnected: Bool = false) {
            self.approvalPending = approvalPending; self.questionChoiceOnly = questionChoiceOnly
            self.projectRequired = projectRequired; self.noProvider = noProvider; self.disconnected = disconnected
        }
    }

    /// `composerPlaceholder.ts:1-2` and the rule list in I-composer-flow 7.2. The plan follow-up row is skipped (no plan mode yet).
    /// `suggestion` is the offered prompt suggestion (#28047): it takes the default placeholder's place only, so it
    /// never hides a pending question (ChatComposer.tsx:3745 at 4928).
    public static func placeholder(_ s: PlaceholderInput, modern: Bool = false, suggestion: String? = nil) -> String {
        // A send declines the approvals and redirects the agent (ChatComposer.tsx:6175-6177, a93b03c8a5).
        if s.approvalPending {
            return s.approvalFeedback ? "Send feedback to decline this request" : "Send a message to decline and redirect the agent"
        }
        if let choiceOnly = s.questionChoiceOnly {
            return choiceOnly ? "Choose an option above" : "Type your own answer, or leave this blank to use the selected option"
        }
        if s.projectRequired { return "Choose a project above to start a thread" }
        if s.noProvider { return "Enable a provider in Settings to send a message" }
        if let suggestion { return suggestion }
        if modern { return "Ask anything. @ files, $ skills, / commands" }
        if s.disconnected { return "Ask for changes, send follow-ups, or attach images" }
        return "Ask anything, @tag files/folders, $use skills, or / for commands"
    }

    // MARK: Text

    /// `parseCodexFeedbackCommand` (client-runtime threadFeedback.ts:22-29): `/feedback`, then optionally a reason.
    public static func isCodexFeedbackCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^/feedback(?:\s+[\s\S]*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `PROVIDER_SEND_TURN_MAX_INPUT_CHARS` (contracts chatAttachment.ts:13).
    public static let maxInputCharacters = 120_000

    /// `getComposerPromptLengthValidationMessage` (composerSubmission.ts:12-23), without citations.
    /// Counts UTF-16 units, like JavaScript's `length`.
    public static func lengthValidationMessage(_ prompt: String) -> String? {
        let over = prompt.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count - maxInputCharacters
        guard over > 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        let n = formatter.string(from: over as NSNumber) ?? "\(over)"
        let limit = formatter.string(from: maxInputCharacters as NSNumber) ?? "\(maxInputCharacters)"
        return "Prompt is \(n) character\(over == 1 ? "" : "s") over the \(limit)-character limit. Shorten or split it before sending."
    }

    /// `trimMessageText` (6316 packages/shared/src/model.ts:628-638, #49803): blank leading lines and trailing space go,
    /// but a message of several lines keeps its first line's indentation unless it starts with a slash command.
    public static func trimMessageText(_ text: String) -> String {
        var trimmed = Substring(text)
        // `^\s*\n`: the leading whitespace up to its last line break.
        if let cut = trimmed.prefix(while: \.isWhitespace).lastIndex(where: \.isNewline) {
            trimmed = trimmed[trimmed.index(after: cut)...]
        }
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        let body = trimmed.drop(while: \.isWhitespace)
        // `^\/[^\s/]+(?:\s|$)`
        let command = body.dropFirst().prefix(while: { !$0.isWhitespace })
        let slash = body.first == "/" && !command.isEmpty && !command.contains("/")
        return trimmed.contains(where: \.isNewline) && !slash ? String(trimmed) : String(body)
    }

    /// `deriveThreadTitleSeed` (client-runtime operations/threadTitle.ts:16-56): the prompt with context
    /// links as their labels and citations as plain text; image links only count. An image-only message
    /// is "Attached image" or "Attached images", a file-only one "File: <name>".
    public static func threadTitleSeed(_ prompt: String, attachments: [(isImage: Bool, name: String)]) -> String {
        func normalize(_ s: String) -> String {
            // Mentioned macOS paths can be NFD; titles show them composed (#39610, threadTitle.ts:17-19 at 5258).
            ComposerInlineTokens.citationsToPlainText(s).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .precomposedStringWithCanonicalMapping
        }
        let ns = NSMutableString(string: prompt)
        var imageIds = Set<String>()
        for t in ComposerInlineTokens.collect(prompt).reversed() {
            guard case .context(let kind, let id, let label) = t.kind else { continue }
            if kind == "image" { imageIds.insert(id) }
            ns.replaceCharacters(in: t.range, with: kind == "image" ? "" : label)
        }
        let text = normalize(ns as String)
        if !text.isEmpty { return titleSeed(text) }
        let images = imageIds.isEmpty ? attachments.filter(\.isImage).count : imageIds.count
        if images > 0 { return images == 1 ? "Attached image" : "Attached images" }
        let name = normalize(attachments.first?.name ?? "")
        return name.isEmpty ? "New thread" : titleSeed("File: " + name)
    }

    /// `truncate` (packages/shared/src/String.ts:1-8) for the title seed: trimmed, cut at 50
    /// UTF-16 units with `...`; empty becomes "New thread".
    public static func titleSeed(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "New thread" }
        let units = Array(trimmed.utf16)
        guard units.count > 50 else { return trimmed }
        let head = String(decoding: units.prefix(50), as: UTF16.self)
        return head.trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    /// The first send of a draft (`startThreadTurn` with `bootstrap.createThread`,
    /// client-runtime/src/operations/commands.ts:640-686). The workspace strategy comes from the branch
    /// toolbar (`BranchToolbarLogic.workspaceStrategy`); a draft in "Current checkout" mode with no picked
    /// branch is a bare `root`. The server stores exactly that branch (ThreadLaunchService.ts:764-784).
    /// Checked 2026-10-10 against the official web client on the sandbox: same keys, same values.
    public static func launchThreadPayload(commandId: String, threadId: String, projectId: String, title: String,
                                           modelSelection: JSONValue, runtimeMode: String, interactionMode: String,
                                           messageId: String, text: String, context: JSONValue? = nil,
                                           attachments: [JSONValue] = [],
                                           workspaceStrategy: JSONValue = .object(["type": .string("root")]),
                                           group: ThreadGroup? = nil) -> JSONValue {
        OrchestrationCommands.launchThread(commandId: commandId, threadId: threadId, projectId: projectId, title: title,
                                           modelSelection: modelSelection, runtimeMode: runtimeMode, interactionMode: interactionMode,
                                           messageId: messageId, text: text, context: context, attachments: attachments,
                                           workspaceStrategy: workspaceStrategy, group: group)
    }

    // MARK: Run state

    /// What the primary action and the editor read from the thread's runs.
    public struct RunState: Sendable, Equatable {
        /// The newest `preparing`, `starting` or `running` run: what Stop interrupts (`activeRunId`).
        public var activeRunId: RunId?
        /// `derivePhase` is `running` (a run is `running` or `waiting`).
        public var running = false
        /// The latest executed run was interrupted: Resume continues it.
        public var resumableRunId: RunId?
        /// Queued runs Stop held (`queueHeld`).
        public var hasHeldQueuedRuns = false
        /// A runtime request is pending: the server refuses the run's continuation until it settles.
        public var requestPending = false
        public init(activeRunId: RunId? = nil, running: Bool = false, resumableRunId: RunId? = nil, hasHeldQueuedRuns: Bool = false) {
            self.activeRunId = activeRunId; self.running = running
            self.resumableRunId = resumableRunId; self.hasHeldQueuedRuns = hasHeldQueuedRuns
        }

        /// `deriveCanInterruptRunningThread` (session-logic.ts:1087-1095).
        public var canInterrupt: Bool { running || activeRunId != nil }
        /// `canResumeThread` (client-runtime state/threadExecution.ts at 4928, #28810): the run's continuation, else
        /// the held queue. While a request is pending the queue must not be released in the continuation's place.
        public var canResume: Bool { resumableRunId != nil ? !requestPending : hasHeldQueuedRuns }

        public init(runs: [Run]) {
            let interruptible: Set<ThreadStatus> = [.preparing, .starting, .running]
            activeRunId = runs.last { interruptible.contains($0.status) }?.id
            running = runs.contains { $0.status == .running || $0.status == .waiting }
            hasHeldQueuedRuns = runs.contains { $0.status == .queued && $0.queueHeld == true }
            // `resolveResumableRun` (shared orchestrationV2ThreadError.ts:51-61): the latest run that
            // executed, skipping queued runs and runs cancelled before they started.
            // ponytail: no usage-limit failures yet (failed runs with a usage_limit error resume too); add with the usage panel
            let executed = runs.last { $0.status != .queued && !($0.status == .cancelled && $0.startedAt == nil) }
            resumableRunId = executed?.status == .interrupted ? executed?.id : nil
        }
    }

    /// Why the thread blocks a send, the `sendDisabledReason` ChatView passes the composer
    /// (ChatView.tsx:11618-11632), in T3's order. "This connection cannot change threads.",
    /// "Preparing machine" and "Sending feedback" are left out: CandyWrapper has no read-only
    /// pairings, machine switch or Codex feedback yet.
    public struct SendBlock: Sendable, Equatable {
        /// `isRevertingCheckpoint`: a rollback or prompt rewind is running.
        public var rewinding = false
        /// `threadDetailLoading`: the thread syncs with no detail yet (`resolveThreadSyncPhase` "loading").
        public var detailLoading = false
        /// `worktreeSetupBlocksSend` (ChatView.tsx:4024-4027).
        public var preparingWorktree = false
        /// `projectCloneSendBlockReason` (ChatView.tsx:2527-2533).
        public var projectClone: String?
        public init(rewinding: Bool = false, detailLoading: Bool = false, preparingWorktree: Bool = false, projectClone: String? = nil) {
            self.rewinding = rewinding; self.detailLoading = detailLoading
            self.preparingWorktree = preparingWorktree; self.projectClone = projectClone
        }
        /// `threadHandoffSendBlockReason` (6316 chat/ThreadHandoffBanner.tsx:39-48): the copy a move leaves
        /// behind takes no messages. Comes before every other reason but the missing workspace (ChatView.tsx:4409-4412).
        public var handoff: ThreadHandoff?
        public var reason: String? {
            if let handoff, handoff.closesComposer {
                return handoff.state == .departing ? "Moving to \(handoff.label)" : "Continues on \(handoff.label)"
            }
            return rewinding ? "Rewinding conversation" : detailLoading ? "Messages loading"
                : preparingWorktree ? "Preparing worktree" : projectClone
        }
    }

    /// `worktreeSetupBlocksSend` (ChatView.tsx:4024-4027 with `resolveWorktreeSetupProgress`,
    /// ChatView.logic.ts:271-288): a running setup blocks until its agent stage is done; with no
    /// snapshot, a run still preparing does.
    public static func worktreeSetupBlocksSend(phase: String?, agentDone: Bool, runPreparing: Bool) -> Bool {
        guard let phase else { return runPreparing }
        return phase == "running" && !agentDone
    }

    /// `projectCloneSendBlockReason` (ChatView.tsx:1339-1346 in 3473): nil without a clone (`running` nil), and
    /// "Copying files" while Add to another machine still copies ignored files into a finished clone.
    public static func projectCloneSendBlockReason(running: Bool?, done: Bool, copyingFiles: Bool = false) -> String? {
        if let running {
            if running { return "Cloning repository" }
            if !done { return "Repository not cloned" }
        }
        return copyingFiles ? "Copying files" : nil
    }

    /// `submitStatus` (ComposerPrimaryActions.tsx:292-304): the send button's tooltip and label while
    /// it cannot send. A lost environment wins over every other reason.
    /// `providerUnavailable`: connected, but blocked only by a missing provider, which says so instead.
    /// The held send banner's title (`HeldComposerSendStatus`, ComposerHeldSendBanner.tsx:12-23 at 5258).
    public static func heldSendTitle(preparing: Int) -> String {
        preparing == 0 ? "Sending message" : preparing == 1 ? "Sending once image is ready" : "Sending once \(preparing) images are ready"
    }

    /// `held`: a send waits for images to finish preparing, which reads before any other reason (5258, #40672).
    public static func submitStatus(environmentUnavailable: Bool, providerUnavailable: Bool = false, sendDisabledReason: String?,
                                    held: Bool = false, busy: Bool, editingQueued: Bool) -> String? {
        if environmentUnavailable { return providerUnavailable ? "Enable a provider to send a message" : "Environment disconnected" }
        if held { return "Sending when ready" }
        if let sendDisabledReason { return sendDisabledReason }
        return busy ? (editingQueued ? "Updating queued message" : "Submitting message") : nil
    }

    /// `useStopPhase` (ComposerPrimaryActions.tsx:95-136 at 4928, #20809, #35755): Stop reads "Stopping…" and takes no
    /// clicks until the run stops or 10 seconds pass; once it lands, the action that takes its place ignores clicks for
    /// 500 ms so a repeated Stop click can't resume. A new run starts over.
    public struct StopTracker: Sendable, Equatable {
        public enum Phase: Sendable, Equatable { case pending, timedOut, landed }
        public static let pendingLimit: TimeInterval = 10
        public static let landedGuard: TimeInterval = 0.5
        public private(set) var phase: Phase?
        private var runId: RunId?
        public init() {}

        /// Stop was clicked.
        public mutating func requested() { phase = .pending }
        /// The pending or landed timer ran out.
        public mutating func expired() {
            if phase == .pending { phase = .timedOut } else if phase == .landed { phase = nil }
        }
        /// The run state changed.
        public mutating func update(_ run: RunState) {
            if let id = run.activeRunId, id != runId {
                runId = id
                phase = nil
            } else if (phase == .pending || phase == .timedOut) && !run.canInterrupt {
                phase = .landed
            } else if phase == .landed && run.canInterrupt {
                phase = nil
            }
        }
        /// Stop still shows while it waits.
        public var holdsStop: Bool { phase == .pending || phase == .timedOut }
        public var stopDisabled: Bool { phase == .pending }
        /// The action in Stop's place ignores this click.
        public var swallowsClick: Bool { phase == .landed }
        /// How long until `expired()`, or nil when no timer runs.
        public var timer: TimeInterval? { phase == .pending ? Self.pendingLimit : phase == .landed ? Self.landedGuard : nil }
    }

    /// The primary action button's look.
    public enum PrimaryAction: Sendable, Equatable {
        /// `update`: saving an edited queued message (a check).
        case send, stop, queue, steer, resume, busy, update
    }

    /// `ComposerDispatchMode` without `restart`, which the stock composer never produces.
    public enum SendMode: Sendable, Equatable { case auto, queue, steer }

    /// `resolveComposerDispatchMode` (client-runtime composerDispatch.ts:13-23). `steerByDefault`
    /// is the `followUpBehavior` setting (default queue); `alternate` is Cmd/Ctrl held.
    public static func sendMode(running: Bool, alternate: Bool, steerByDefault: Bool, canSteer: Bool = true) -> SendMode {
        guard running else { return .auto }
        guard canSteer else { return .queue }
        return steerByDefault != alternate ? .steer : .queue
    }

    /// While a queued message is edited a submit updates it. Only the opposite action (⌘-click or the alternate
    /// shortcut) that resolves to a steer also steers it into the running turn after the save
    /// (ChatComposer.tsx:2226-2240 and useQueuedRunEdit.ts:350-374, 457-461 at 4928, #37507).
    public static func queuedEditSteers(running: Bool, alternate: Bool, steerByDefault: Bool, canSteer: Bool = true) -> Bool {
        alternate && sendMode(running: running, alternate: true, steerByDefault: steerByDefault, canSteer: canSteer) == .steer
    }

    /// `compactionBlocksSteering` (client-runtime composerDispatch.ts:18-41 at 4928, #24138). An explicit
    /// `/compact` always blocks a steer. Automatic compaction blocks it unless the provider session says a
    /// steer leaves the compaction running (`activeSteeringDuringCompaction`, Codex only at 4928).
    public static func compactionBlocksSteering(_ p: ThreadProjection?, compactCommandActive: Bool) -> Bool {
        if compactCommandActive { return true }
        guard let p else { return false }
        let active: Set<ThreadStatus> = [.preparing, .starting, .running, .waiting]
        guard let run = p.runs.last(where: { active.contains($0.status) }) else { return false }
        let compactionRunning = p.visibleTurnItems.contains {
            $0.item.type == .compaction && $0.item.runId == run.id && $0.item.status == .running
        }
        guard compactionRunning else { return false }
        let turns = QueueState.providerSession(p)?["capabilities"]?["turns"]
        guard turns?["activeSteeringDuringCompaction"] == .bool(true) else { return true }
        guard let message = p.messages.first(where: { $0.id == run.userMessageId }) else { return false }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactCommand = text.hasPrefix("/compact") && text.dropFirst(8).first.map(\.isWhitespace) != false
        return (message.attachments ?? []).isEmpty && compactCommand
    }

    /// `ComposerPrimaryActions.tsx:267-289`. While a queued message is being edited the button
    /// is the check, even with a run active (`isQueuing` is false while editing).
    /// `stopHeld`: Stop was clicked and the run hasn't stopped yet (`StopTracker.holdsStop`).
    public static func primaryAction(run: RunState, hasContent: Bool, busy: Bool, mode: SendMode, editingQueued: Bool = false,
                                     stopHeld: Bool = false) -> PrimaryAction {
        if busy { return .busy }
        if editingQueued { return .update }
        if run.canInterrupt || stopHeld, !hasContent { return .stop }
        if !hasContent, run.canResume { return .resume }
        switch mode {
        case .auto: return .send
        case .queue: return .queue
        case .steer: return .steer
        }
    }

    /// The `dispatchMode` and `deliveryIntent` for a send (I-composer-flow 1.3.1), assuming the
    /// server declares `serverResolvedCommandContext`: queue goes as `queue_after_active` without
    /// an intent, the rest start immediately and name the mode.
    public static func dispatch(_ mode: SendMode) -> (mode: JSONValue, deliveryIntent: String?) {
        switch mode {
        case .queue: OrchestrationCommands.dispatchMode(queue: true)
        case .auto: OrchestrationCommands.dispatchMode(queue: false)
        case .steer: OrchestrationCommands.dispatchMode(queue: false, intent: "steer")
        }
    }

    // MARK: Queue

    /// `deriveThreadQueueWorkflowState` (client-runtime threadWorkflows.ts:127-163) plus the
    /// optimistic queued messages the strip shows as "saving" (QueuedRunsControl.tsx:130-132).
    /// T3 3814 packages/client-runtime/src/queuedRunEdit.ts:72-76.
    public static func queuedEditBlockedReason(openQuestionCount: Int) -> String? {
        openQuestionCount > 0 ? "Answer the question to edit queued messages" : nil
    }

    /// `isSlashCommand(message) && parseGoalCommand(message) === null` (shared composerTrigger.ts:166-171,
    /// contracts orchestrationV2.ts:684-705).
    public static func movesCommandFirst(text: String, attachmentCount: Int) -> Bool {
        guard attachmentCount == 0 else { return false }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.range(of: #"^/[\w:-]+(?:\s|$)"#, options: .regularExpression) != nil else { return false }
        return t.range(of: #"^/goal(?:\s|$)"#, options: .regularExpression) == nil
    }

    /// The Send now tooltip of a queued row (QueuedRunsControl.tsx:324-347 at 5258).
    public static func queuedSteerTip(_ state: QueueState, _ item: QueueState.Item) -> String {
        state.canSendNow ? "Start a turn with this message"
            : state.promoteSkipsCompaction ? "Skip compaction and send this message"
            : item.movesCommandFirst ? "Move this command to the front of the queue" : "Send into the current turn"
    }

    public struct QueueState: Sendable, Equatable {
        public struct Item: Sendable, Equatable {
            /// Nil while the message is still optimistic: every action is disabled.
            public var runId: RunId?
            public var messageId: MessageId?
            public var text: String
            /// The original message carries the same attribution as a sent turn.
            public var message: ChatMessage?
            /// The owner can cancel a guest's queued message, but cannot rewrite it.
            public var guestName: String?
            /// Starts its own turn (`run.freshContext`), so it cannot steer into the running one.
            public var freshContext = false
            public var isEditable: Bool { guestName == nil }
            /// A slash command that isn't `/goal`: the server runs it after the turn, so Send now moves it to the
            /// front of the queue (QueuedRunsControl.tsx:281-283 at 5258, #40316).
            public var movesCommandFirst: Bool {
                ComposerLogic.movesCommandFirst(text: message?.text ?? text, attachmentCount: message?.attachments.count ?? 0)
            }
            public init(runId: RunId?, messageId: MessageId?, text: String, guestName: String? = nil, message: ChatMessage? = nil,
                        freshContext: Bool = false) {
                self.runId = runId; self.messageId = messageId; self.text = text; self.guestName = guestName; self.message = message
                self.freshContext = freshContext
            }
        }
        public var items: [Item] = []
        /// `resolveActiveThreadRun`: the last `preparing`, `starting`, `running` or `waiting` run.
        public var activeRunId: RunId?
        public var isHeld = false
        public var canReorder = false
        public var promoteSkipsCompaction = false
        public var canPromoteToSteer = false
        /// No run is active on a live thread, so a queued message can start its own turn with
        /// `queued-run.start` (threadWorkflows.ts:156-160, 96f09c6558).
        public var canSendNow = false
        public init(items: [Item] = [], activeRunId: RunId? = nil, isHeld: Bool = false, canReorder: Bool = false,
                    canPromoteToSteer: Bool = false, canSendNow: Bool = false) {
            self.items = items; self.activeRunId = activeRunId; self.isHeld = isHeld; self.canReorder = canReorder
            self.canPromoteToSteer = canPromoteToSteer; self.canSendNow = canSendNow
        }

        /// `optimistic`: sent messages the stream hasn't confirmed; the queued ones show as saving.
        /// `canStartQueuedRun`: the server takes `queued-run.start`, which servers before Nightly 3486 reject.
        public init(projection: ThreadProjection?, optimistic: [ChatMessage] = [], canStartQueuedRun: Bool = true, canSkipCompaction: Bool = false) {
            let saving = optimistic.filter { $0.inputIntent == .queuedTurn }
            guard let p = projection else {
                items = saving.map { Item(runId: nil, messageId: $0.id, text: $0.text) }
                return
            }
            let active: Set<ThreadStatus> = [.preparing, .starting, .running, .waiting]
            let activeRun = p.runs.last { active.contains($0.status) }
            activeRunId = activeRun?.id
            canSendNow = canStartQueuedRun && activeRun == nil && p.thread.archivedAt == nil && p.thread.deletedAt == nil
            let automatic = Set(p.messages.filter { $0.delegatedCompletion != nil || $0.notification != nil }.map(\.id))
            let queued = p.runs.filter { $0.status == .queued && !($0.userMessageId.map(automatic.contains) ?? false) }
                .sorted { ($0.queuePosition ?? $0.ordinal, $0.ordinal) < ($1.queuePosition ?? $1.ordinal, $1.ordinal) }
            let messages = Dictionary(p.messages.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
            let texts = messages.mapValues(\.text)
            items = queued.map { run in
                let message = run.userMessageId.flatMap { messages[$0] }
                // A queued guest message shows the guest's words; the agent still gets the attributed text
                // (threadWorkflows.ts:146-147 at 3669).
                let guest = GuestMessageAttribution(message?.context?["guest"])
                let original: ChatMessage? = message.map { (message: ConversationMessage) in ChatMessage(id: message.id, role: .user, text: message.text, runId: message.runId,
                    createdAt: message.createdAt, createdBy: message.createdBy, creationSource: message.creationSource,
                    senderThreadId: message.senderThreadId, scheduledTaskId: message.scheduledTaskId, context: message.context, attachments: message.attachments ?? []) }
                return Item(runId: run.id, messageId: run.userMessageId,
                            text: original.map { UserMessagePresentation.resolve($0).text } ?? "Queued message", guestName: guest?.name, message: original,
                            freshContext: run.freshContext == true)
            }
            // Optimistic queued sends the projection doesn't list yet go last.
            items += saving.filter { texts[$0.id] == nil }.map { Item(runId: nil, messageId: $0.id, text: $0.text) }
            isHeld = p.runs.contains { $0.status == .queued && $0.queueHeld == true }
            let turns = Self.providerSession(p)?["capabilities"]?["turns"]
            let steerable = activeRun?.status == .running && activeRun?.activeAttemptId != nil && p.providerTurns.contains {
                $0["runAttemptId"]?.stringValue == activeRun?.activeAttemptId?.rawValue && $0["status"]?.stringValue == "running"
            }
            // T3 3814 threadWorkflows.ts:130-142,170-174. Older runtimes silently ignore this command during compaction.
            promoteSkipsCompaction = canSkipCompaction && activeRun?.userMessageId.flatMap { messages[$0] }.map {
                ($0.attachments ?? []).isEmpty && $0.role == "user" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/compact"
            } == true
            canReorder = turns?["supportsQueuedMessages"] == .bool(true)
            let steers = Self.supportsSteering(turns)
            // A run still preparing its worktree takes the steer once it is ready (threadWorkflows.ts:184-189 at 4928, #34581).
            let preparing = activeRun?.status == .preparing || activeRun?.status == .starting
            canPromoteToSteer = promoteSkipsCompaction || preparing && (turns == nil || steers) || steerable && steers
        }

        /// `supportsSteering` (client-runtime threadWorkflows.ts at 5258, #40767): active steering, or an interrupt that
        /// restarts the turn with the steer. A restart without interrupt support no longer counts.
        public static func supportsSteering(_ turns: JSONValue?) -> Bool {
            turns?["supportsActiveSteering"] == .bool(true)
                || turns?["supportsInterrupt"] == .bool(true) && turns?["supportsSteeringByInterruptRestart"] == .bool(true)
        }

        /// `threadCanSteer`' first rule: a session that attached and cannot steer queues every send. A steer sent before
        /// the session attaches waits for its provider turn.
        public static func sessionCannotSteer(_ p: ThreadProjection?) -> Bool {
            guard let p, let turns = providerSession(p)?["capabilities"]?["turns"] else { return false }
            return !supportsSteering(turns)
        }

        /// `canSendRun` (QueuedRunsControl.tsx:123-127 at 4928): a fresh message may skip compaction, but not steer into a turn.
        public func canSend(_ item: Item) -> Bool {
            canSendNow || canPromoteToSteer && (!item.freshContext || promoteSkipsCompaction)
        }

        /// `queuedRunMoves` (client-runtime threadWorkflows.ts:247-261 at 6316, #50351): Move up inserts before the run
        /// above; Move down before the run two below, or appends (`.some(nil)`). `.none` disables the button. Empty when
        /// fewer than two runs are queued or the row is still saving.
        public func moves(_ index: Int) -> (up: RunId??, down: RunId??)? {
            let queued = items.compactMap(\.runId)
            guard queued.count > 1, items.indices.contains(index), items[index].runId != nil, index < queued.count else { return nil }
            let up: RunId?? = index > 0 ? .some(queued[index - 1]) : .none
            let down: RunId?? = index + 1 < queued.count ? .some(index + 2 < queued.count ? queued[index + 2] : nil) : .none
            return (up, down)
        }

        /// CandyWrapper's own themes keep the queue's manual reorder behavior.
        public static func reorderTarget(_ items: [Item], moving index: Int, to insert: Int) -> RunId?? {
            guard items.indices.contains(index), insert >= 0, insert <= items.count, insert != index, insert != index + 1 else { return .none }
            return .some(insert < items.count ? items[insert].runId : nil)
        }

        /// `resolveThreadProviderSession` (threadWorkflows.ts:64-88).
        static func providerSession(_ p: ThreadProjection) -> JSONValue? { ThreadRelationships.providerSession(p) }

        /// `threadSupportsProviderHandoff` (threadWorkflows.ts:90-108).
        public static func supportsProviderHandoff(_ p: ThreadProjection?) -> Bool {
            guard let p else { return false }
            if let session = providerSession(p) {
                return session["capabilities"]?["sessions"]?["supportsProviderSwitchingViaHandoff"] == .bool(true)
            }
            let active: Set<ThreadStatus> = [.preparing, .starting, .running, .waiting]
            if p.runs.contains(where: { active.contains($0.status) }) { return false }
            if p.thread.historyOrigin == "v1_import" || p.runs.isEmpty { return true }
            return p.providerThreads.contains { t in
                t["id"]?.stringValue == p.thread.activeProviderThreadId && t["appThreadId"]?.stringValue == p.thread.id.rawValue
                    && t["providerInstanceId"]?.stringValue == p.thread.raw["modelSelection"]?["instanceId"]?.stringValue
                    && t["nativeThreadRef"] != nil && t["nativeThreadRef"] != .null
            }
        }

        /// `hasStartedSession` is `activeRuntime !== null` (ChatView.tsx:10687): `deriveThreadRuntime`
        /// returns null only for a thread with no run and no active provider thread
        /// (client-runtime threadExecution.ts:248-255).
        // ponytail: ignores a pull request watch holding a run-less thread (backgroundWorkHoldsRun); add with PR watches
        public static func hasStartedSession(_ p: ThreadProjection?) -> Bool {
            guard let p else { return false }
            return !p.runs.isEmpty || p.thread.activeProviderThreadId != nil
        }

    }
}
