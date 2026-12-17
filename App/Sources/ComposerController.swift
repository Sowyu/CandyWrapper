import AppKit
import DesignSystem
import UniformTypeIdentifiers
import Features
import T3Client
import T3Protocol
import T3Store

/// What the composer sends and where: `message.dispatch` on an open thread, `orchestration.launchThread`
/// for a new-thread draft's first send, `run.interrupt` for Stop, the continuation for Resume, and
/// the queue strip's commands. Keeps the prompt per thread and one draft session per project,
/// persisted like T3's composer draft store (I-composer-flow sections 1, 2, 4, 5 and 6).
///
/// The footer pickers' picks live in one place, `ComposerSelectionStore`, keyed by the same draft
/// key as the prompt; every send reads `pickers.current` and drops the picks after it succeeds.
///
/// Thread and project ids here are scoped (`EnvironmentScope`). Commands go to the target's own
/// environment session with the local ids.
@MainActor
final class ComposerController {
    enum Target: Equatable {
        case thread(ThreadId)
        case draft(DraftSession)
    }

    private let panel: ThreadPanelView
    private(set) weak var sidebar: SidebarContentView?
    var composer: ComposerView { panel.composer }
    let environments: Environments
    /// The dictation error pill's Settings: Settings, Voice.
    var openVoiceSettings: (() -> Void)?
    private var settingsWorkspaceTask: Task<Void, Never>?
    /// The last t3.json each environment and root answered with, `.some(nil)` when it had none.
    private var projectFileReads: [String: String?] = [:]
    private var settingsWorkspaceSendPending = false
    /// Pull request checkouts running for drafts, by draft id: a send from one waits for its gate
    /// (`trackPendingDraftCheckout`, 6316 lib/draftWorkspaceDefaults.ts:41-66).
    fileprivate var pendingCheckouts: [String: PullRequestCheckoutHandoff.Gate] = [:]
    fileprivate var checkoutSendPending = false
    private(set) var target: Target? { didSet {
        guard target != oldValue else { return }
        navigationGeneration += 1
        // Dialogs opened for one thread close when this window shows another (threadOverlayRetention.ts at 6347).
        ModalHost.retainThreadDialogs(in: panel.window, shown: openThreadId)
    } }
    private(set) var navigationGeneration = 0
    private var projection: ThreadProjection?
    /// Sent messages the stream hasn't confirmed, for the open thread.
    private var optimistic: [ChatMessage] = []
    /// A send whose message hasn't shown up in the projection yet.
    private var pendingMessageId: MessageId?
    private var uncertainFanout: [String: ThreadId] = [:]
    private var fanoutInFlight: Set<String> = []
    private var resuming = false
    private var threadRewindBusy = false
    /// `projectCloneSendBlockReason` for the open thread's or draft's project, set by the clone controller.
    var projectCloneSendBlock: String? { didSet { if projectCloneSendBlock != oldValue { syncSendBlock() } } }
    /// The "Not connected" toasts on screen, at most three (`ENVIRONMENT_UNAVAILABLE_SEND_TOAST_TRAIL_SIZE`).
    private var environmentToastIds: [Int] = []
    private var recoveryPending: Set<ThreadId> = []
    /// The user's `followUpBehavior` is steer; pending approvals steer regardless.
    private var followUpSteers = false
    /// A send is declining approvals before it goes (`sendInFlightRef` in T3).
    private var declineInFlight = false
    /// The background work Stop is stopping (`backgroundWorkStops`, useThreadLifecycle.tsx:426-473).
    private var backgroundWorkStop: BackgroundWorkPresentation.StopRequest?
    /// The thread whose background work details hang open under its status line (default themes, 6360 #57935),
    /// and what the open panel was built from, so it rebuilds only when that changes.
    private var inlineDetailsThread: ThreadId?
    private var inlineDetailsBuiltFrom: (BackgroundWorkDetails.Sections, [BackgroundWorkDetailsBody.ChildState], [ThreadPullRequestLink])?
    private var recoveryErrors: [ThreadId: String] = [:]
    private var recoveryResetWork: DispatchWorkItem?
    private var recoveryResetKey: String?
    private var threadWorktreeSetupTask: Task<Void, Never>?
    private var threadWorktreeSetupTarget: ThreadId?
    private var heldWorktreeSetup: ThreadWorktreeSetupSnapshot.Held?
    private var threadFindTask: Task<Void, Never>?
    private var threadFindRefreshTask: Task<Void, Never>?
    private var threadFindSearching = false
    private var threadFindRefreshPending = false
    private var threadFindResult: ThreadFindResult?
    private var threadFindGeneration = 0
    private var threadFindTarget: ThreadId?
    private var threadFindSessions = ThreadFindSessions()
    private var threadFindNeedsReveal = false
    /// Where the next find starts: the message a palette match came from (`PendingFind.start`).
    private var threadFindStartEntryId: String?

    /// A side chat's pane left (`init(embeddedIn:)`): its draft is saved and nothing it started keeps running.
    /// An upload still under way fails retryably, so the next send from the side chat uploads it again.
    // ponytail: the observers `environments` and `QuestionDraftResolution` keep a dead weak closure per pane; add tokens if panes churn
    func tearDown() {
        flushPrompt()
        saveWork?.cancel()
        save()
        if let settingsObserver { ClientSettingsStore.shared.removeObserver(settingsObserver) }
        settingsObserver = nil
        suggestionSubscription?.cancel()
        threadFindTask?.cancel()
        probeOutput(nil)
        setStashMenu(false)
        for (id, task) in attachmentTasks {
            task.cancel()
            for key in draftAttachments.keys where draftAttachments[key]?.contains(where: { $0.id == id }) == true {
                draftAttachments[key] = draftAttachments[key]?.map { a in
                    var a = a
                    if a.id == id, case .uploading = a.status { a.status = .failed("The upload stopped when the side chat closed.") }
                    return a
                }
            }
        }
        attachmentTasks = [:]
        persistDraftAttachments()
    }

    /// Opens a thread in the panel (the launch's new thread).
    var openThread: ((ThreadId) -> Void)?
    /// Links a pull request URL to a thread (`linkCheckoutPullRequest`).
    var linkPullRequest: ((String, ThreadId) -> Void)?
    /// Opens a linked pull request in the right panel (a watched one in Background work).
    var openPullRequest: ((ThreadPullRequestLink) -> Void)?
    /// "Open provider setup" on the provider status banner: Settings, Providers.
    var openProviderSetup: (() -> Void)?
    /// Opens the Add provider wizard over this window for an environment: its id, label and the instance ids it has.
    var presentAddProvider: ((_ environment: String, _ label: String, _ existing: Set<String>, _ window: NSWindow) -> Void)?
    /// Opens the Usage page, from a usage limit row in the thread details card.
    var openUsagePage: (() -> Void)?
    /// The provider status the user dismissed (`dismissedProviderStatusBannerKey`).
    private var dismissedProviderBannerKey: String?
    /// The move banner's buttons and X for the open thread, handled by `ThreadHandoffController`.
    var onHandoffAction: ((ThreadHandoffBanner.Action, ThreadId, ThreadHandoff?) -> Void)?
    /// The departed handoff the client last followed, so a shell update doesn't follow it again.
    private var followedHandoff: String?
    var handoffs: ThreadHandoffController?
    /// Opens a new thread in the open thread's project, leaving the thread (`handleNewThreadInActiveProject`).
    var onNewThread: (() -> Void)?
    /// The sidebar's send-and-next plan for a thread: open the next card, or a new thread at the end of the list.
    var planNextThread: ((ThreadId) -> (() -> Void)?)?
    /// Send-and-next sends waiting to land, by thread.
    private var advanceAfterSend: [ThreadId: () -> Void] = [:]
    /// The draft picker's "Add project" row.
    /// Add project, with the draft whose project picker asked for it (`OpenAddProject.draftId` at 5258, #42889).
    var onAddProject: ((String?) -> Void)?
    /// Dither's project popover: "No project" starts a draft in this machine's scratch project, nil hides the row.
    var scratchEnvironment: (() -> String?)?
    var onStartWithoutProject: ((String) -> Void)?
    /// `projects.ensureScratch` and the scratch project once the shell has it, nil after a failure (with its toast).
    var openScratchProject: ((String) async -> ProjectShell?)?
    /// Dither's project popover: "Manage projects" opens Settings, Projects.
    var onManageProjects: (() -> Void)?
    /// The open draft's project is a Git repository: the strip shows the run context and branch.
    var draftIsGitRepo = false { didSet { if draftIsGitRepo != oldValue { updateRunOn() } } }
    /// The draft's folder counts as a repository only because its Git status hasn't loaded yet.
    var draftGitStatusPending = false
    /// What a new worktree launch adds for a project that tracks folders (GitController keeps it current).
    struct WorktreeRepositoryLaunch: Equatable {
        /// `workspaceStrategy.repositories`, nil until the user chose, so the server applies its default.
        var repositories: [String]?
        /// A plain project folder has no branch: its repositories start from this, `HEAD` for each one's default.
        var plainBaseRef: String?
    }
    var draftWorktreeRepositories = WorktreeRepositoryLaunch()

    /// A worktree draft with no base branch sends while Git status loads, and the server checks the project and picks
    /// its base (`worktreeLaunchWithoutBaseRef`, useComposerSend.ts at 6347, #54929). Older servers still need a base.
    private func launchesWithoutBaseRef(_ d: DraftSession) -> Bool {
        guard draftGitStatusPending, d.envMode == .worktree, d.worktreePath == nil, d.branch == nil,
              let env = ProjectId(d.projectId).environmentId else { return false }
        return serverConfigs[env]?.capabilities.contains(BranchToolbarLogic.worktreeLaunchWithoutBaseRef) == true
    }
    /// The target changed (a thread or draft opened, or the draft's workspace changed).
    var onTargetChange: (() -> Void)?
    /// The provider or model pick changed: the pending handoff row follows it (ChatView.tsx:7744-7757).
    var onModelChange: (() -> Void)?
    /// Side chats (`SideChatController`): the `/side` menu rows, why one can't start, and the start itself.
    var sideChatSlash: (() -> ComposerMenus.SideChatSlash?)?
    var sideChatDisabledReason: (() -> String?)?
    var onSideChat: ((SideChatMessage?) async -> Bool)?
    /// The model the next send uses.
    var selectedModel: ModelSelection? { pickers.current.modelSelection }
    /// After thread state or prompt content presence changes: the branch notice follows the prompt.
    var onRefresh: (() -> Void)?
    private var refreshedHasUserContent: Bool?
    /// `composerDraftHasUserContent` (composerDraftStore.ts:426-441): typed text or an attachment.
    var hasUserContent: Bool { !composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !currentAttachments.isEmpty }

    /// The open draft, if the panel shows one.
    var currentDraft: DraftSession? { if case .draft(let s) = target { s } else { nil } }
    /// The open server thread.
    var openThreadId: ThreadId? { if case .thread(let id) = target { id } else { nil } }

    func focusComposer() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !AppRouteModalView.isPresented(in: self.composer.window) else { return }
            self.composer.focus()
        }
    }

    // MARK: Prompt links (promptLinks/linkedPrompt.ts, NewThreadLinkView.tsx in T3 3105)

    private var linkedPromptToast: Int?

    /// `warnAboutHiddenCharacters`: stays until dismissed.
    func warnAboutHiddenCharacters(_ prompt: PromptLinks.Prompt) {
        let n = prompt.hiddenCharacters
        guard n > 0 else { return }
        panel.toasts.show(ToastView(title: "This prompt had hidden characters, it may be malicious",
                                    message: "CandyWrapper removed \(n) hidden character\(n == 1 ? "" : "s"). Read the prompt before you send it.",
                                    kind: .warning), timeout: 0)
    }

    /// A prepared triage prompt only seeds an empty draft, as useHandleNewThread.ts:337-349 (3814).
    func seedTriagePrompt(_ text: String) {
        guard case .draft = target, composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              currentAttachments.isEmpty, queuedEdit == nil, questionRequestId == nil else { return }
        composer.text = text
        remember(text)
        focusComposer()
    }

    /// `placeLinkedPrompt`: the open thread's or draft's composer takes the prompt to read and send. Text the user
    /// already typed there is replaced only from the toast's "Replace draft". `notes` say what the link didn't get.
    func placeLinkedPrompt(_ prompt: PromptLinks.Prompt, notes: [String] = []) {
        warnAboutHiddenCharacters(prompt)
        guard let key = draftKey else { return }
        flushPrompt()
        let place = { [weak self] in
            guard let self else { return }
            if self.draftKey == key, self.questionRequestId == nil, self.queuedEdit == nil {
                self.composer.text = prompt.text
                self.remember(prompt.text)
                self.focusComposer()
            } else {
                self.prompts[key] = prompt.text
                self.scheduleSave()
            }
            self.panel.toasts.show(ToastView(title: "Prompt added from a link",
                                             message: (["Read it before you send."] + notes).joined(separator: " "), kind: .info))
        }
        let existing = prompts[key] ?? ""
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || existing == prompt.text { place(); return }
        if let old = linkedPromptToast { panel.toasts.dismiss(old) }
        linkedPromptToast = panel.toasts.show(ToastView(
            title: "Linked prompt ready", message: "This thread already has a draft. Replace it with the linked prompt?", kind: .info,
            actionTitle: "Replace draft", action: { [weak self] in
                if let id = self?.linkedPromptToast { self?.panel.toasts.dismiss(id) }
                place()
            }), timeout: 0)
    }

    /// `composerPromptLink` (copyPromptLink.ts at 6316): the open composer's prompt as a hosted-app link, with context
    /// chips as their labels, and with `repository` the composer's model too. Nil when the prompt can't make a link.
    func promptLink(repository: String?, withContext: Bool) -> String? {
        let raw = ComposerInlineTokens.contextLabels(composer.text)
        let prompt = UserMessagePresentation.isAttachmentOnlyBootstrapPrompt(raw) ? "" : ComposerLogic.trimMessageText(raw)
        guard withContext else { return PromptLinks.newThreadLink(prompt: prompt) }
        let selection = pickers.current
        let driver = selection.entry?.driver
        return PromptLinks.newThreadLink(prompt: prompt, repository: repository, provider: driver, model: driver == nil ? nil : selection.modelSlug)
    }

    /// `resolvePromptLinkModelSelection` (client-runtime promptLinks.ts:72-105) picked into the open draft. Returns
    /// the note when the link's model isn't used (NewThreadLinkView.tsx:121-127).
    func pickLinkedModel(provider: String, model: String?) -> String? {
        let driver = provider == "claude" ? "claudeagent" : provider
        let usable = pickers.context.catalog.entries.map(\.provider)
            .filter { $0.driver.lowercased() == driver && $0.enabled && $0.availability != "unavailable" }
        // Ready instances, then warning ones, are searched for the requested model; else the first one's
        // default stands in (promptLinks.ts at 6347, #44672).
        let candidates = usable.filter { $0.status == .ready } + usable.filter { $0.status == .warning }
        if let model {
            for candidate in candidates {
                if let slug = ThreadRelationships.resolveModel(candidate.models, model)?.slug {
                    pickers.select(candidate.instanceId, model: slug)
                    return nil
                }
            }
        }
        guard let instance = candidates.first,
              let slug = (instance.models.first { $0.isDefault == true } ?? instance.models.first)?.slug else {
            return "The link asked for \(provider), which is not set up here, so your default model is used."
        }
        pickers.select(instance.instanceId, model: slug)
        guard let model else { return nil }
        return "The link asked for \(model), which \(provider) does not offer here, so its default model is used."
    }

    /// Changes a draft's workspace picks and stores them: the open draft, or the stored draft `draftId` when
    /// another one is open (T3 writes by draft id, `setDraftThreadContext`, composerDraftStore.ts:2617). A gone
    /// draft is skipped.
    func updateDraft(id draftId: String? = nil, _ change: (inout DraftSession) -> Void) {
        if let draftId, currentDraft?.draftId != draftId {
            guard let key = sessions.first(where: { $0.value.draftId == draftId })?.key else { return }
            change(&sessions[key]!)
            scheduleSave()
            return
        }
        guard case .draft(var session) = target else { return }
        change(&session)
        if let key = sessions.first(where: { $0.value.draftId == session.draftId })?.key { sessions[key] = session }
        target = .draft(session)
        scheduleSave()
        onTargetChange?()
    }

    /// What every composer in the window shares: the thread panel's and an open side chat's
    /// (`init(embeddedIn:)`, SideChatPane.tsx renders the full ChatView composer). One copy, so neither
    /// overwrites the other's saved drafts and only the panel's controller follows the server configs.
    @MainActor final class Shared {
        var prompts: [String: String] = [:]
        var sessions: [String: DraftSession] = [:]
        var replyTargets: [String: JSONValue] = [:]
        var draftAttachments: [String: [ComposerAttachment]] = [:]
        var savedDraftAttachments: [DraftAttachmentRecord] = []
        var restoredUploads: [String: DraftAttachmentRecord.Pending] = [:]
        var unverifiedUploads: Set<String> = []
        var serverConfigs: [String: ServerProviderConfig] = [:]
        var workspaceSnapshots: [String: ProviderWorkspaceSnapshots] = [:]
        var capabilities: [String: (questionAttachments: Bool, uploadLimit: Int?, threadStop: Bool, queuedRunStart: Bool, compactionSteer: Bool)] = [:]
        let selections = ComposerSelectionStore()
        lazy var stash = PromptStashStore(directory: ComposerController.supportDirectory.appendingPathComponent("PromptStash", isDirectory: true))
    }
    private let shared: Shared
    /// The thread panel's controller, for a side chat's; it saves and syncs the sidebar for both.
    private weak var host: ComposerController?
    /// The open side chat's controller, refreshed when a config or capability it reads changes.
    private weak var embedded: ComposerController?
    private var settingsObserver: Int?

    /// Model, traits and access: the footer controls and the per-draft picks they own.
    let pickers: ComposerPickers
    /// `server.getConfig` providers and settings per environment, followed through `subscribeServerConfig`
    /// on each environment's session (T3 follows every environment's config, CR/state/server.ts:437).
    private var serverConfigs: [String: ServerProviderConfig] { get { shared.serverConfigs } _modify { yield &shared.serverConfigs } }
    private var workspaceSnapshots: [String: ProviderWorkspaceSnapshots] { get { shared.workspaceSnapshots } _modify { yield &shared.workspaceSnapshots } }
    private var configSubscriptions: [String: (shell: ShellSession, task: Task<Void, Never>)] = [:]
    /// The project's default model, unless the user hid it in its environment's picker (#23615).
    private func visibleProjectDefault(_ project: ProjectShell) -> ModelSelection? {
        let settings = (project.id.environmentId.flatMap { serverConfigs[$0] } ?? serverConfig).settings.raw
        return ComposerSelectionContext.visibleProjectDefault(project.defaultModelSelection, settings: settings)
    }

    private var serverConfig: ServerProviderConfig {
        targetEnvironmentId.flatMap { serverConfigs[$0] } ?? ServerProviderConfig(providers: [])
    }
    /// An environment's providers as its server config last reported them.
    func providers(_ environmentId: String) -> [ServerProvider] { serverConfigs[environmentId]?.providers ?? [] }

    /// A queued message open in the composer (`beginEditingQueuedRun`, ChatView.tsx:4673-4699).
    /// Its text lives here, not in the thread's prompt, which comes back on save or cancel.
    private typealias QueuedEdit = QueuedRunEdits.Edit
    private var queuedEdits = QueuedRunEdits()
    private var queuedEdit: QueuedEdit? {
        guard case .thread(let id) = target else { return nil }
        return queuedEdits.edit(id)
    }
    private var queuedEditWatches: [ThreadId: Task<Void, Never>] = [:]
    private var queuedEditRuns: [ThreadId: Set<RunId>] = [:]
    /// Server copies of queued messages' images, by attachment id.
    private var queuedImageFiles: [String: URL] = [:]
    /// A queue command is in flight: the strip's actions wait (`busyRunId`).
    private var queueBusy = false

    /// The open thread's pending approvals and questions (`derivePendingThreadRequests`).
    private var requests = PendingRequests()
    /// Requests with a respond or dismiss in flight (`respondingRequestIds`): their actions are disabled.
    private var responding: Set<String> = []
    /// The question whose custom answer the editor holds. The thread's prompt waits in `prompts`
    /// until it closes (ChatComposer.tsx shows `activePendingProgress.customAnswer` in place of the prompt).
    private var questionRequestId: String?
    /// Thread errors by draft key and their session dismissals (the banner over the timeline).
    private var threadErrors = ThreadErrorState()
    /// Threads whose Compact chip is off (`fullHistoryThreadKeys`, ChatView.tsx:7711-7726), in memory like T3's.
    /// A send that starts its turn clears its thread's entry; a failed send keeps it.
    private var fullHistoryThreadKeys: Set<String> = []
    /// One wakeup at the moment the open thread's resume compaction offer becomes due. T3 re-renders on a
    /// minute clock; this waits for that one moment and nothing ticks before or after.
    private var resumeOfferWork: (due: Date, work: DispatchWorkItem)?
    /// The open thread's context window (`activeContextWindow`), whether or not the meter shows.
    private var contextWindow: ThreadContextWindowUsage?
    /// `compactThreadUnavailable` as the last refresh found it; the `/compact` slash item reads it.
    private var compactUnavailable = true
    /// The `/`, `@`, `$` and `#` menus' searches and the chips' context records (extension below).
    private var menuState = MenuState()

    /// Files attached to question answers, by `questionKey` (T3's `questionAttachmentDraftId`).
    fileprivate var questionFiles: [String: [QuestionFile]] = [:]
    /// Each environment's `questionAttachments` capability and upload limit (`fileAttachmentStagingLimit`),
    /// read from `/.well-known/t3/environment` when its session changes.
    fileprivate var capabilities: [String: (questionAttachments: Bool, uploadLimit: Int?, threadStop: Bool, queuedRunStart: Bool, compactionSteer: Bool)] {
        get { shared.capabilities } _modify { yield &shared.capabilities }
    }
    /// Redesign's "+" > Threads set it: the bare `@` it inserts lists threads, not files.
    fileprivate var browsingThreads = false
    fileprivate var supportsQuestionAttachments: Bool { targetEnvironmentId.flatMap { capabilities[$0]?.questionAttachments } ?? false }
    fileprivate var fileUploadLimit: Int? { targetEnvironmentId.flatMap { capabilities[$0]?.uploadLimit } }
    /// `fileStagingLimit !== null` (ChatComposer.tsx:2285), for dictation's Raw audio.
    var fileStagingKnown: Bool {
        guard let env = targetEnvironmentId else { return false }
        return fileStagingLimit(env) != nil
    }
    /// `fileAttachmentStagingLimit` over `environmentFileAttachmentBytes` (6347 composerAttachmentFiles.ts:34-45).
    fileprivate func fileStagingLimit(_ env: String) -> Int? {
        ComposerAttachmentRules.stagingLimit(capabilityKnown: capabilities[env] != nil, maxUploadBytes: capabilities[env]?.uploadLimit,
                                             directBytes: directUploadBytes(env))
    }
    /// `isDirectUploadConnection` (6347 routes.ts:160-179): the server's larger offer counts only on a bearer route to
    /// this machine or over Tailscale, never through T3 Connect or an SSH forward. The server makes that offer only
    /// in `server.getConfig` for a socket it sees arrive directly, so an older server never lifts the cap.
    private func directUploadBytes(_ env: String) -> Int? {
        guard let config = serverConfigs[env], let offered = config.fileUploadBytes, let session = environments.session(env), !session.isRelay,
              environments.saved.first(where: { $0.environmentId == env })?.sshTarget == nil else { return nil }
        let kind = EnvironmentRoute.kind(session.http.baseURL)
        return kind == .loopback || kind == .tailnet || config.tailscalePeer ? offered : nil
    }
    var questionIsOpen: Bool { questionRequestId != nil }
    var toasts: ToastViewport { panel.toasts }
    private var capabilityTasks: [String: Task<Void, Never>] = [:]

    /// Draft attachments by draft key (extension "Attachments" below), saved with the drafts
    /// (`DraftAttachmentRecord`). Restored ones wait here for their environment to connect.
    private var restoredUploads: [String: DraftAttachmentRecord.Pending] { get { shared.restoredUploads } _modify { yield &shared.restoredUploads } }
    /// Restored files whose upload the server has not confirmed yet: they keep their upload id when saved.
    private var unverifiedUploads: Set<String> { get { shared.unverifiedUploads } _modify { yield &shared.unverifiedUploads } }
    /// #32910: ready uploads checked against the server for the send in progress, by attachment id and when.
    private var sendVerified: [String: Date] = [:]
    private var verifyingForSend: Set<String> = []
    private var savedDraftAttachments: [DraftAttachmentRecord] { get { shared.savedDraftAttachments } _modify { yield &shared.savedDraftAttachments } }
    private var draftAttachments: [String: [ComposerAttachment]] { get { shared.draftAttachments } _modify { yield &shared.draftAttachments } }
    private var attachmentTasks: [String: Task<Void, Never>] = [:]
    /// A send that is retrying failed uploads, by draft key; it goes once they are all ready.
    private var sendAfterRetry: [String: (text: String, mode: ComposerLogic.SendMode, background: Bool)] = [:]
    /// Images still being prepared per draft key: they hold their attachment slots.
    private var preparingImages: [String: Int] = [:]
    /// A sent draft's key to its thread's, so a SnapShot captured while the first message went out lands in the
    /// thread (`getPromotedDraftRedirect`, SnapShotCoordinator.tsx at 6347, #51821). A failed launch takes it back.
    private var promotedDrafts: [String: String] = [:]
    /// Drafts with a `:skill` file read in flight; a send waits until it lands.
    private var skillReads: Set<String> = []
    /// Bumped when a draft is discarded, so images it was still preparing are dropped (#36732).
    private var preparingGenerations: [String: Int] = [:]
    /// `/clear` armed per thread key (freshSessionArms.ts at 4928): the next message starts a fresh provider session.
    /// The value tells a send's arm from one made while it was in flight.
    private var freshSessionArms: [String: UUID] = [:]
    /// The response each thread's draft replies to (`replyTo` in composerDraftStore.ts at 4928), saved to `composer.replyTo.v1`.
    private var replyTargets: [String: JSONValue] { get { shared.replyTargets } _modify { yield &shared.replyTargets } }
    /// A send made while images were being prepared, by draft key; it goes with the composer's text once they join.
    private var sendAfterPreparing: [String: (mode: ComposerLogic.SendMode, background: Bool, selection: ComposerPickers.HeldSendSelection)] = [:]
    /// Finished images are going into the draft, which is not an edit that cancels a held send (`joinPreparedImagesToDraft`).
    private var joiningPreparedImages = false
    /// Uploaded attachment ids to their local file, so a sent image shows before the server copy is fetched.
    private var sentFiles: [String: URL] = [:]
    /// Attachments a sent message took while their upload ran (#33092): the upload writes its outcome here once the
    /// draft lets go of it, and the message's dispatch waits on it (`awaitAttachmentUploads`, attachmentUploadQueue.ts:548-553).
    private var sendingUploads: [String: ComposerAttachment] = [:]
    /// The thread a Force stop is running for (`stoppingThreadId`).
    fileprivate var forceStopping: ThreadId?
    private var sendingUploadWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Server copies being fetched, so a cell and a chip asking for one image share one download.
    private var attachmentFetches: [String: Task<URL?, Never>] = [:]
    /// The prompt stash (`usePromptStashStore`), shared by every thread and environment like T3's.
    private var stash: PromptStashStore { shared.stash }
    private var stashInFlight: Set<String> = []
    private var stashPulseWork: DispatchWorkItem?
    private var stashKeyMonitor: Any?
    /// The open stash delete confirmation's Delete action, nil while none is up.
    private var stashDeleteConfirm: (@MainActor () -> Void)?
    /// `useDelayedStatus` for the thread's sync row: the phase, when it was asked for and shown.
    private var syncStatus = DelayedStatus()
    /// The attachments the chips were last drawn for; chips rebuild only when these change.
    private var chipAttachments: [ComposerAttachment] = []

    // Persisted like T3's `t3code:composer-drafts:v1`: prompts by draft key, sessions by scoped project id.
    // v2 sessions hold scoped ids; v1 (one environment) is read once and scoped by its key's prefix.
    private static let promptsKey = "composer.prompts.v1", sessionsKey = "composer.draftSessions.v2"
    private static let sessionsKeyV1 = "composer.draftSessions.v1"
    private var prompts: [String: String] { get { shared.prompts } _modify { yield &shared.prompts } }
    private var sessions: [String: DraftSession] { get { shared.sessions } _modify { yield &shared.sessions } }
    private var saveWork: DispatchWorkItem?
    private lazy var refreshes = ComposerRefreshCoordinator(
        threadState: { [weak self] in self?.refreshThreadState() },
        promptState: { [weak self] in self?.refreshPromptState() })

    /// `host` set: a side chat's composer in `panel`, sharing the host's drafts, uploads, picks and configs.
    init(panel: ThreadPanelView, sidebar: SidebarContentView, environments: Environments, embeddedIn host: ComposerController? = nil) {
        self.panel = panel
        self.sidebar = sidebar
        self.environments = environments
        self.host = host
        shared = host?.shared ?? Shared()
        pickers = ComposerPickers(store: shared.selections, draftKey: "", context: ComposerSelectionContext(catalog: ProviderCatalog([])))
        if let host {
            menuState.records = host.menuState.records
            menuState.pullRequestsSupported = host.menuState.pullRequestsSupported
            menuState.peerLinks = host.menuState.peerLinks
            openThread = host.openThread
            openProviderSetup = host.openProviderSetup
            openVoiceSettings = host.openVoiceSettings
            presentAddProvider = host.presentAddProvider
            openUsagePage = host.openUsagePage
            host.embedded = self
        } else {
            let defaults = UserDefaults.standard
            prompts = defaults.dictionary(forKey: Self.promptsKey) as? [String: String] ?? [:]
            replyTargets = defaults.data(forKey: "composer.replyTo.v1").flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
            func decode(_ key: String) -> [String: DraftSession]? {
                defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: DraftSession].self, from: $0) }
            }
            sessions = decode(Self.sessionsKey) ?? Self.scopeV1(decode(Self.sessionsKeyV1) ?? [:])
            restoreDraftAttachments(defaults)
            if let data = defaults.data(forKey: "composer.identities.v1"),
               let records = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
                menuState.records.merge(ComposerContext.persistedIdentityRecords(prompts: Array(prompts.values), records: records)) { current, _ in current }
            }
            if let data = defaults.data(forKey: "composer.reviewComments.v1"),
               let records = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
                menuState.records.merge(records.filter { $0.value["kind"]?.stringValue == "review-comment" }) { current, _ in current }
            }
        }
        applyClientSettings()
        pickers.favorites = { [unowned self] in self.modelPreferences(self.targetEnvironmentId).favorites }
        pickers.modelPreferences = { [unowned self] in self.modelPreferences(self.targetEnvironmentId).providers }
        pickers.toggleFavorite = { [unowned self] id, model in self.toggleModelFavorite(self.targetEnvironmentId, id, model) }
        settingsObserver = ClientSettingsStore.shared.observe { [weak self] keys in
            guard let self else { return }
            self.applyClientSettings()
            if keys.contains("effortDisplay") { self.refresh() }
        }
        composer.onSend = { [weak self] text, mode, background in
            if case .thread(let id) = self?.target { self?.advanceAfterSend[id] = nil }
            self?.send(text, mode: mode, background: background)
        }
        // `composer.sendAndNextThread`: the next card is planned before the send, since starting a turn can move this
        // thread in the list, and opens once the turn is under way (useComposerSend.ts:1605-1610 at 6316).
        composer.onSendAndNext = { [weak self] text, mode in
            guard let self else { return }
            if case .thread(let id) = target { advanceAfterSend[id] = planNextThread?(id) }
            send(text, mode: mode)
        }
        composer.onSteerNextQueued = { [weak self] in
            guard let self, case .thread = target else { return false }
            let queue = self.panel.queue.state
            guard let item = queue.items.first, let first = item.runId, queue.canSend(item), !queueBusy else { return false }
            sendQueued(first)
            return true
        }
        // `compactThreadContext` (ChatComposer.tsx:4315-4330) then `onCompactContext` (ChatView.tsx:8651-8654):
        // `/compact` runs as its own turn and the draft stays.
        composer.contextWindowMeter.onCompact = { [weak self] in
            guard let self, !self.composer.contextWindowMeter.compactDisabled, self.requests.isEmpty,
                  !self.composer.runState.canInterrupt, !self.composer.isBusy else { return }
            self.sendThreadStandalone("/compact", failure: "Failed to compact context.")
        }
        composer.onToggleKeepFullHistory = { [weak self] in
            guard let self, let key = self.draftKey else { return }
            if self.fullHistoryThreadKeys.remove(key) == nil { self.fullHistoryThreadKeys.insert(key) }
            self.refresh()
        }
        composer.onStop = { [weak self] in self?.stop() }
        composer.onImplementInNewThread = { [weak self] in self?.implementPlanInNewThread() }
        composer.onResume = { [weak self] in self?.resume() }
        composer.onTextChange = { [weak self] text in self?.remember(text) }
        composer.onHeldSendEscape = { [weak self] in
            guard let self, let key = draftKey else { return false }
            return cancelHeldSend(key)
        }
        panel.hero.onPickProject = { [weak self] anchor in self?.pickProject(from: anchor) }
        panel.hero.onStartWithoutProject = { [weak self] in self?.startDraftWithoutProject() }
        panel.contextStrip.runOn.onAutoBalance = { [weak self] in self?.chooseAutomaticEnvironment() }
        panel.contextStrip.runOn.onChange = { [weak self] env in self?.changeEnvironment(env) }
        // `useSetEnvironmentPinned`: a device-local flag; a failure says so and the list re-reads the saved pins.
        panel.contextStrip.runOn.onPin = { [weak self] env, pinned in
            Task { [weak self] in
                guard let self else { return }
                do { try await self.environments.setPinned(env, pinned) } catch {
                    self.toast(.error, pinned ? "Could not pin environment" : "Could not unpin environment", "\(error)")
                }
                // The open list keeps its order until it closes (`useOrderWhileOpen`).
                if !self.panel.contextStrip.runOn.isListOpen { self.updateRunOn() }
            }
        }
        composer.stageArt = sidebar.stage != .none && ClientSettingsStore.shared.current.string("environmentIdentificationMode") == "artwork"
        composer.footerControls = [pickers.controlsView]
        pickers.onPromptChange = { [weak self] text in
            guard let self else { return }
            composer.text = text
            remember(text)
        }
        pickers.focusComposer = { [weak self] in self?.composer.focus() }
        pickers.onBlocked = { [weak self] reason in self?.report(.modelChangeBlocked(reason), key: nil) }
        // ponytail: Settings has no page per provider, so Manage lands on Providers; deep-link when it gets one
        pickers.onManageProvider = { [weak self] _ in self?.openProviderSetup?() }
        // The rail's Add provider needs `providers:manage` (ChatComposer.tsx:1215-1226 at 6316). T3's `allowedDrivers`
        // gate never closes, since the contract makes the list non-empty; the wizard offers only allowed drivers.
        pickers.onAddProvider = { [weak self] in self?.openAddProvider() }
        pickers.canAddProvider = { [weak self] in
            guard let self, presentAddProvider != nil, let env = targetEnvironmentId else { return false }
            return environments.authSession(env).map { $0.grants(AuthScopes.providersManage) } ?? true
        }
        // #33511: an opened picker asks a 4928 server for newly released models; older servers would drop the
        // field and probe every provider, so they get nothing (ProviderModelPicker.tsx:139-150).
        pickers.onModelPickerOpen = { [weak self] in
            guard let supervisor = self?.shell?.supervisor, self?.serverConfig.capabilities.contains("modelCatalogRefresh") == true else { return }
            Task { _ = try? await supervisor.request("server.refreshProviders", payload: .object(["modelCatalogOnly": .bool(true)])) }
        }
        // CandyWrapper-only Unrestricted access (UnrestrictedAccess, docs/decisions.md 2026-11-20).
        pickers.unrestrictedAccess = { [weak self] id in
            guard let self, let env = targetEnvironmentId else { return nil }
            let provider = serverConfig.providers.first { $0.instanceId == id }
            return UnrestrictedAccess.state(settings: serverConfig.settings.raw, instanceId: id.rawValue, driver: provider?.driver,
                                            version: provider?.version,
                                            canManage: environments.authSession(env).map { $0.grants(AuthScopes.providersManage) } ?? true)
        }
        pickers.onUnrestricted = { [weak self] on in self?.setUnrestricted(on) }
        panel.errorBanner.onDismiss = { [weak self] in self?.dismissThreadError() }
        // ThreadErrorBanner.tsx:17-27: the admin request goes to the clipboard with a toast either way.
        panel.errorBanner.onCopyAdminRequest = { [weak self] in
            let board = NSPasteboard.general
            board.clearContents()
            let toast = board.setString(UsageLimitsLogic.chatGptWorkspaceAdminRequest, forType: .string)
                ? ToastView(title: "Request copied", message: "Send it to your workspace admin.", kind: .success)
                : ToastView(title: "Could not copy the request", kind: .error)
            self?.panel.toasts.show(toast)
        }
        panel.errorBanner.onOpenURL = { url in NSWorkspace.shared.open(url) }
        composer.historyMessages = { [weak self] in self?.historyMessages() ?? [] }
        pickers.onChange = { [weak self] _ in
            // A model, provider, access or plan mode change drops a held send (preparingComposerImages.ts:193-205).
            if let self, let key = self.draftKey, let held = self.sendAfterPreparing[key], self.pickers.draftKey == key,
               held.selection != self.pickers.heldSendSelection {
                self.cancelHeldSend(key)
            }
            self?.updateStripPermissions()
            // A mode picked under the administrator's ceiling lifts its send block.
            self?.syncSendBlock()
            self?.composer.needsLayout = true
            self?.onTargetChange?()
            self?.onModelChange?()
            self?.applyThreadModelPick()
        }
        let queue = panel.queue
        queue.threadTitle = { [weak panel] in panel?.model.linkedThread?($0)?.title }
        queue.onOpenThread = { [weak panel] in panel?.model.onOpenThread?($0) }
        queue.onOpenScheduledTask = { [weak panel] in panel?.model.onOpenScheduledTask?($0) }
        queue.onRemove = { [weak self] runId in self?.queueCommand("queued-run.cancel", ["runId": .string(runId.rawValue)]) }
        queue.onReorder = { [weak self] runId, before in
            self?.queueCommand("queued-run.reorder", ["runId": .string(runId.rawValue), "beforeRunId": before.map { .string($0.rawValue) } ?? .null]) {
                .queueReorder(Self.message($0))
            }
        }
        queue.onSteer = { [weak self] runId in self?.sendQueued(runId) }
        queue.onEdit = { [weak self] item in self?.beginEdit(item) }
        queue.onCancelEdit = { [weak self] in self?.endEdit() }
        panel.model.onRespondToApproval = { [weak self] payload in
            guard let self, self.environments.canOperate(self.targetEnvironmentId),
                  let requestId = payload["requestId"]?.stringValue,
                  self.requests.approvals.contains(where: { $0.requestId == requestId && $0.canRespond }) else { return }
            self.respond(payload, failure: ComposerFeedback.Failure.approval)
        }
        panel.lazyQuestionPanel.configure { [weak self] question in
            question.onSubmit = { [weak self] payload in self?.submitAnswers(payload) }
            question.onDismiss = { [weak self] payload in self?.respond(payload, failure: ComposerFeedback.Failure.dismissQuestion) }
            question.onDisplacedAnswer = { [weak self] text in self?.carryDisplaced(text) }
            question.setAttachmentsAside = { [weak self] questionId in self?.setQuestionFilesAside(questionId) ?? true }
            question.onChange = { [weak self] in self?.syncQuestion() }
        }
        composer.onAttach = { [weak self] in self?.attachPressed() }
        setUpDictation()
        composer.onInsertRejected = { [weak self] in
            self?.toast(.error, "Unable to add to chat", "The composer is busy; try again once it is ready.")
        }
        composer.fileList.onRemove = { [weak self] id in self?.removeQuestionFile(id) }
        composer.fileList.onOpen = { [weak self] id in self?.expandQuestionFile(id) }
        composer.fileList.onRetry = { [weak self] id in self?.retryQuestionFile(id) }
        composer.onQuestionAdvance = { [weak self] in self?.panel.lazyQuestionPanel.loaded?.advance() }
        composer.onQuestionPrevious = { [weak self] in self?.panel.lazyQuestionPanel.loaded?.previous() }
        panel.lazyGoalBanner.configure { [weak self] banner in banner.onAction = { [weak self] index in
            guard let self, let goal = self.shellThread?.goal, let index else { return }
            let controls = self.goalControls(goal)
            guard controls.canClear else { return }
            let resume = index == 0 && controls.canResume
            // ChatView.tsx:7526, 7534.
            self.sendThreadStandalone(resume ? "/goal resume" : "/goal clear", failure: resume ? "Failed to resume goal." : "Failed to clear goal.")
        } }
        panel.lazyRecoveryBanner.configure { [weak self] banner in banner.onAction = { [weak self] index in self?.updateThreadRecovery(index) } }
        panel.model.onEditPrompt = { [weak self] message in self?.editEarlierPrompt(message) }
        panel.header.onEmptyTitle = { [weak self] in self?.toast(.warning, "Thread title cannot be empty") }
        panel.header.onRenameThread = { [weak self] title in
            guard let self, let id = self.openThreadId else { return }
            Task {
                do { try await self.environments.dispatch(id, ThreadCommands.rename(id.localId, title: title)) }
                catch { self.toast(.error, "Failed to rename thread", error.localizedDescription) }
            }
        }
        panel.lazyFindBar.configure { [weak self] bar in
            bar.input.onChange = { [weak self] _ in self?.searchThread() }
            bar.onStep = { [weak self] delta in self?.searchThread(delta: delta) }
            bar.onRetry = { [weak self] in self?.searchThread() }
            bar.onClose = { [weak self] in self?.closeThreadFind() }
        }
        panel.onEscapeFind = { [weak self] in self?.closeThreadFind() }
        setUpMenus()
        setUpAttachments()
        // The send gate follows the connection, not only the session (`activeEnvironmentUnavailable`).
        environments.observe { [weak self] in self?.syncSendBlock() }
        refresh()
        QuestionDraftResolution.observe { [weak self] threadId, pending, unanswered in
            guard let self else { return }
            for key in ThreadRequestResolutionTracker.resolvedDraftKeys(Array(self.questionFiles.keys), threadId: threadId, pending: pending) {
                // Stop or a timeout never sent the answer, so its files go back to the thread's own draft (#39569).
                if let request = ThreadRequestResolutionTracker.requestId(ofDraftKey: key, threadId: threadId), unanswered.contains(request) {
                    self.returnQuestionFiles(key, to: threadId.rawValue)
                } else {
                    self.releaseQuestionFiles(key)
                }
            }
            if self.openThreadId == threadId {
                self.panel.lazyQuestionPanel.loaded?.clearResolvedSession(pendingRequestIds: pending)
            }
        }
    }

    /// v1 sessions were keyed `environmentId:projectId` with unscoped ids inside.
    static func scopeV1(_ v1: [String: DraftSession]) -> [String: DraftSession] {
        var out: [String: DraftSession] = [:]
        for (key, var s) in v1 {
            guard let env = EnvironmentScope.environmentId(of: key), !env.isEmpty else { continue }
            s.projectId = EnvironmentScope.key(env, s.projectId)
            s.threadId = EnvironmentScope.key(env, s.threadId)
            out[key] = s
        }
        return out
    }

    /// The session (shell) of the target's environment. Nil without a session; a session stays while it
    /// reconnects, so `connected` says whether a send can go out.
    private var shell: ShellSession? { environments.session(targetEnvironmentId) }

    /// `activeEnvironmentConnectionPhase === "connected"` (ChatView.tsx:2676-2677). A send while the socket
    /// is down would fail at once and only put the text back, so T3 refuses it with a toast instead.
    private var connected: Bool { shell != nil && targetEnvironmentId.flatMap { environments.state($0) }?.status == .connected }

    var targetEnvironmentId: String? {
        switch target {
        case .thread(let id): id.environmentId
        case .draft(let s): ProjectId(s.projectId).environmentId
        case nil: nil
        }
    }

    /// An environment's session started, was replaced or ended: its config stream and capabilities follow.
    func sessionChanged(_ environmentId: String) {
        let shell = environments.session(environmentId)
        if shell !== configSubscriptions[environmentId]?.shell {
            menuState.peerLinkTasks.removeValue(forKey: environmentId)?.cancel()
            menuState.peerLinks[environmentId] = nil
            configSubscriptions[environmentId]?.task.cancel()
            configSubscriptions[environmentId] = shell.map { ($0, subscribeConfig($0)) }
            readCapabilities(shell, environmentId: environmentId)
            if shell == nil, environmentId == environments.primaryId {
                ThemeLibrary.shared.setEnvironmentThemes([])
            }
        }
        // Restored attachments upload or verify once the new session has connected (requests are not queued).
        var restored: [(key: String, id: String, pending: DraftAttachmentRecord.Pending)] = []
        for (key, attachments) in draftAttachments where shell != nil {
            for attachment in attachments where attachment.environmentId == environmentId {
                if let pending = restoredUploads.removeValue(forKey: attachment.id) { restored.append((key, attachment.id, pending)) }
            }
        }
        if let supervisor = shell?.supervisor, !restored.isEmpty {
            Task { [weak self] in
                guard await supervisor.waitForConnection(after: -1) != nil, let self else { return }
                for r in restored {
                    switch r.pending {
                    case .upload: startUpload(r.id, key: r.key)
                    case .verify: verifyRestoredUpload(r.id, key: r.key)
                    case .reattach: break
                    }
                }
            }
        }
        refresh()
    }

    /// `subscribeServerConfig`: a snapshot first, then provider and settings updates (protocol.md 1562).
    private func subscribeConfig(_ shell: ShellSession) -> Task<Void, Never> {
        let env = shell.environmentId
        return Task { [weak self] in
            for await event in await shell.configFeed.events() {
                if Task.isCancelled { return }
                guard case .value(let json) = event, let change = try? json.decode(as: ServerConfigEvent.self) else { continue }
                self?.configChanged(change, environmentId: env)
            }
        }
    }

    private var keybindingsNotice = KeybindingsUpdateNotice()
    /// Host freezes already toasted, as environment and detection time (HostFreezeToastCoordinator.tsx:13-31).
    private var shownStalls: Set<String> = []

    func applyProviderUpdateReply(_ providers: [ServerProvider], environmentId: String) {
        let current = serverConfigs[environmentId]?.providers ?? []
        let reconciled = providers.map { provider in
            // A later attempt may already have arrived on the push stream before this reply.
            if let newer = current.first(where: { $0.instanceId == provider.instanceId }),
               let started = newer.updateState?.startedAt, let returnedStart = provider.updateState?.startedAt, started > returnedStart {
                return newer
            }
            return provider
        }
        configChanged(.providerStatuses(reconciled), environmentId: environmentId)
    }

    private func configChanged(_ event: ServerConfigEvent, environmentId: String) {
        var config = serverConfigs[environmentId] ?? ServerProviderConfig(providers: [])
        let previousProviders = config.providers
        var refreshComposer = true
        switch event {
        case .snapshot(let snapshot):
            // A host that froze reports it on reconnect for a few minutes: say why it dropped, once per stall. The
            // label is the environment's, else its descriptor's (HostFreezeToastCoordinator.tsx:22-24).
            if let stall = snapshot.lastEventLoopStall, shownStalls.insert("\(environmentId):\(stall.detectedAt)").inserted {
                let notice = stall.notice(hostLabel: environments.label(environmentId) ?? snapshot.environmentLabel ?? "This environment")
                toast(.warning, notice.title, notice.description)
            }
            if environmentId == environments.primaryId {
                let problem = snapshot.keybindingIssues.first { $0["kind"]?.stringValue?.hasPrefix("keybindings.") == true }
                    .map { $0["message"]?.stringValue ?? "Invalid keybindings configuration" }
                if keybindingsNotice.snapshotWarns(problem, snapshot: true), let problem { showKeybindingsWarning(problem, config: snapshot) }
            }
            // Hub snapshots never ride in a config snapshot; keep the last ones.
            let themes = config.environmentThemes
            let sources = config.usageLimitSources
            let pressure = config.hostPressure
            config = snapshot
            config.usageLimitSources = sources
            config.environmentThemes = themes
            config.hostPressure = pressure
        case .environmentThemesUpdated(let themes): config.environmentThemes = themes
        case .hostPressureUpdated(let pressure):
            guard config.hostPressure != pressure else { return }
            config.hostPressure = pressure
            refreshComposer = false
        case .usageLimitSourcesUpdated(let sources): config.usageLimitSources = sources
        case .providerStatuses(let providers):
            guard config.providers != providers else { return }
            var next = config
            next.providers = providers
            let merged = workspaceSnapshots[environmentId]?.merging(next) ?? next
            let unchanged = config.providers.count == merged.providers.count
                && zip(config.providers, merged.providers).allSatisfy { $0.hasSamePresentation(as: $1) }
            config.providers = merged.providers
            refreshComposer = !unchanged
        case .settingsUpdated(let settings): config.settings = settings
        case .keybindingsUpdated(let rules):
            config.keybindings = rules
            if environmentId == environments.primaryId { _ = keybindingsNotice.snapshotWarns(nil, snapshot: false) }
            if environmentId == environments.primaryId, keybindingsNotice.shouldShowSuccess(now: Date.timeIntervalSinceReferenceDate) {
                toast(.success, "Keybindings updated", "Keybindings configuration reloaded successfully.")
            }
        case .keybindingsInvalid(let rules, let message):
            config.keybindings = rules
            if environmentId == environments.primaryId {
                _ = keybindingsNotice.snapshotWarns(message, snapshot: false)
                showKeybindingsWarning(message, config: config)
            }
        case .other: return
        }
        let merged = workspaceSnapshots[environmentId]?.merging(config) ?? config
        if merged.capabilities.contains("providerWorkspaceSnapshotsOnDemand") {
            for previous in previousProviders {
                let current = merged.providers.first { $0.instanceId == previous.instanceId }
                for snapshot in previous.workspaceSnapshots ?? [] where current?.workspaceSnapshot(snapshot.cwd) == nil {
                    menuState.workspaceRefresh.removeValue(forKey: "\(environmentId)|\(previous.instanceId.rawValue)|\(snapshot.cwd)")
                }
            }
        }
        serverConfigs[environmentId] = merged
        // App shortcuts follow the primary environment's keybindings (`primaryServerKeybindingsAtom`).
        if environmentId == environments.primaryId {
            ActiveKeymap.setServerRules(config.keybindings)
            ThemeLibrary.shared.setEnvironmentThemes(config.environmentThemes)
        }
        environments.setIconOverride(environmentId, config.settings.environmentIcon)
        switch event {
        case .snapshot, .settingsUpdated: migrateModelPreferences(environmentId); adoptAgentSidebarRowLayout()
        default: break
        }
        if refreshComposer && environmentId == targetEnvironmentId { refresh() }
        if environmentId == embedded?.targetEnvironmentId { embedded?.refresh() }
        onConfigChange?(environmentId)
        configObservers.forEach { $0(environmentId) }
        let snapshot: Bool = if case .snapshot = event { true } else { false }
        configEventObservers.forEach { $0(environmentId, snapshot) }
    }

    /// An environment's live shell: a thread draft whose model pick the thread now runs drops it, so the
    /// composer follows later changes made on other clients (composerDraftStore.ts:4152-4219, T3 2767012996).
    func liveShell(_ environmentId: String, _ snapshot: ShellSnapshot?) {
        // The server owns a launch once its message persisted or its run started (composerDraftStore.ts:4757-4770 at 4928).
        if let snapshot, let launching = sidebar?.state.launchingThreadIds, !launching.isEmpty {
            let owned = snapshot.threads.filter { $0.latestRunId != nil || $0.latestUserMessageAt != nil }
                .map { $0.id.scoped(to: environmentId) }.filter(launching.contains)
            if !owned.isEmpty { sidebar?.state.launchingThreadIds.subtract(owned) }
        }
        guard let snapshot, !pickers.store.drafts.isEmpty else { return }
        var models: [String: ModelSelection] = [:]
        for thread in snapshot.threads { models[thread.id.scoped(to: environmentId).rawValue] = thread.modelSelection }
        if pickers.store.reconcileThreadModels({ models[$0] }), environmentId == targetEnvironmentId { refresh() }
    }

    /// Applies the newest sidebar row layout an agent set on any connected server, once per set
    /// (6316 client-runtime/threadRowLayout.ts:299-318, web useSidebarRowLayout). A 5258 server sends none.
    private func adoptAgentSidebarRowLayout() {
        let store = ClientSettingsStore.shared
        let sets = serverConfigs.values.map { config in
            let settings = ServerSettingsValues(config.settings.raw)
            return (layout: SidebarRowLayouts.stored(settings["defaultSidebarRowLayout"]), setAt: settings.string("defaultSidebarRowLayoutSetAt"))
        }
        guard let newest = SidebarRowLayouts.newestAgentLayout(sets, localSetAt: store.current.string("sidebarRowLayoutSetAt")) else { return }
        store.update(["sidebarRowLayout": SidebarRowLayouts.json(newest.layout), "sidebarRowLayoutSetAt": .string(newest.setAt)])
    }

    /// `sendShortcut` and `followUpBehavior` (client settings) drive the composer's Enter and follow-up rules.
    private func applyClientSettings() {
        let c = ClientSettingsStore.shared.current
        composer.stageArt = (sidebar?.stage ?? .none) != .none && c.string("environmentIdentificationMode") == "artwork"
        composer.sendShortcut = ComposerLogic.SendShortcut(rawValue: c.string("sendShortcut")) ?? .enter
        composer.richTextEnabled = c.bool("composerRichTextEnabled")
        followUpSteers = c.string("followUpBehavior") == "steer"
        composer.steerByDefault = followUpSteers || !requests.approvals.isEmpty
    }

    /// `activeProjectSettings.settings.newWorktreesStartFromOrigin` for the open draft: the project's
    /// override, else the environment's setting (default on).
    var newWorktreesStartFromOrigin: Bool {
        guard case .draft(let session) = target, let env = targetEnvironmentId, let raw = serverConfigs[env]?.settings.raw else { return true }
        let projectLocalId = ProjectId(session.projectId).localId.rawValue
        return raw["projectSettingsOverrides"]?[projectLocalId]?["newWorktreesStartFromOrigin"]?.boolValue
            ?? raw["newWorktreesStartFromOrigin"]?.boolValue ?? true
    }

    /// Called after an environment's server config changed (the Settings pages follow it).
    var onConfigChange: ((String) -> Void)?
    /// More listeners for config changes (the Usage page's limits).
    var configObservers: [(String) -> Void] = []
    /// Config listeners that also need to distinguish a fresh snapshot from a push or RPC reply.
    var configEventObservers: [(String, Bool) -> Void] = []
    /// A question is about to take the editor: an open citation comment saves into the prompt first
    /// (T3 3105 9fb4ddb2d, ComposerPromptEditorTiptap.tsx `saveCitationDraft`).
    var onEditorTaken: (() -> Void)?
    /// Every environment's config, for the Usage page.
    var allConfigs: [String: ServerProviderConfig] { serverConfigs }
    /// An environment's last `server.getConfig` snapshot with its updates.
    func config(_ environmentId: String) -> ServerProviderConfig? { serverConfigs[environmentId] }

    /// `isScratchProject`: the project sits at its environment's scratch folder.
    func isScratch(_ project: ProjectShell) -> Bool {
        guard let env = project.id.environmentId, let root = config(env)?.scratchWorkspaceRoot else { return false }
        return SidebarModel.normalizeProjectPath(root) == SidebarModel.normalizeProjectPath(project.workspaceRoot)
    }

    /// An environment's grants arrived: the send button may now say it can't change threads, and background work may now be stoppable.
    func grantsChanged() { syncSendBlock(); updateBackgroundWorkBanner(shellThread) }

    /// Turns Unrestricted on (after the once-per-instance confirm, then Full access) or off for the open draft's
    /// Claude instance. The reply and `settingsUpdated` redraw the menu and Settings.
    private func setUnrestricted(_ on: Bool) {
        guard let env = targetEnvironmentId, let id = pickers.current.instanceId else { return }
        let machine = environments.label(env) ?? "this machine", provider = pickers.current.entry?.displayName ?? "Claude"
        // Already on: someone who confirmed the older dialog confirms the one that covers CandyWrapper's approvals.
        if on, pickers.unrestricted?.on == true {
            return UnrestrictedAccess.confirm(in: composer.window, environment: env, instance: id.rawValue, machine: machine, provider: provider) { [weak self] in
                self?.pickers.chooseFullAccess()
            }
        }
        let write: @MainActor () -> Void = { [weak self] in
            guard let self, let raw = serverConfigs[env]?.settings.raw else { return }
            if on { pickers.chooseFullAccess() }
            let payload = UnrestrictedAccess.payload(raw, instanceId: id.rawValue, driver: "claudeAgent", on: on)
            Task { [weak self] in
                do {
                    if let result = try await self?.environments.request(env, "server.updateSettings", payload) { self?.applySettings(env, result) }
                } catch {
                    self?.toast(.error, on ? "Could not turn on Unrestricted" : "Could not turn off Unrestricted", "\(error)")
                }
            }
        }
        guard on else { return write() }
        UnrestrictedAccess.confirm(in: composer.window, environment: env, instance: id.rawValue, machine: machine, provider: provider, then: write)
    }

    /// Applies the settings a `server.updateSettings` reply returned, before `settingsUpdated` arrives.
    func applySettings(_ environmentId: String, _ raw: JSONValue) {
        guard serverConfigs[environmentId] != nil, let settings = try? raw.decode(as: ServerThreadDefaults.self) else { return }
        configChanged(.settingsUpdated(settings), environmentId: environmentId)
    }

    // MARK: Model preferences

    /// Favorites and `providerModelPreferences` for an environment: the server's from 2994 on
    /// (f84589527), else this client's UserDefaults favorites and client setting.
    func modelPreferences(_ environmentId: String?) -> (favorites: [ModelFavorite], providers: JSONValue) {
        let raw = environmentId.flatMap { serverConfigs[$0]?.settings.raw } ?? .null
        let local = pickers.store.favorites, localPrefs = ClientSettingsStore.shared.current["providerModelPreferences"]
        return (ModelPreferences.favorites(raw, local: local), ModelPreferences.providerPreferences(raw, local: localPrefs))
    }

    func toggleModelFavorite(_ environmentId: String?, _ provider: ProviderInstanceId, _ model: String) {
        guard let env = environmentId, let raw = serverConfigs[env]?.settings.raw, ModelPreferences.serverOwned(raw) else {
            pickers.store.toggleFavorite(provider, model)
            return
        }
        let (patch, next) = ModelPreferences.favoritePatch(raw, local: pickers.store.favorites,
                                                           localPreferences: ClientSettingsStore.shared.current["providerModelPreferences"],
                                                           provider: provider, model: model)
        writeModelPreferences(env, patch, shown: ModelPreferences.applying(raw, favorites: next), failure: "Favorites not saved")
    }

    func writeModelPreferences(_ environmentId: String, instanceId: String, hidden: [String], order: [String]) {
        let localPrefs = ClientSettingsStore.shared.current["providerModelPreferences"]
        guard let raw = serverConfigs[environmentId]?.settings.raw, ModelPreferences.serverOwned(raw) else {
            // Before 2994: this client's setting, the instance dropped when both lists are empty.
            var all = localPrefs.objectValue ?? [:]
            if hidden.isEmpty && order.isEmpty { all.removeValue(forKey: instanceId) } else {
                all[instanceId] = .object(["hiddenModels": .array(hidden.map(JSONValue.string)), "modelOrder": .array(order.map(JSONValue.string))])
            }
            ClientSettingsStore.shared.update(["providerModelPreferences": .object(all)])
            return
        }
        let patch = ModelPreferences.preferencesPatch(raw, local: pickers.store.favorites, localPreferences: localPrefs,
                                                      instanceId: instanceId, hidden: hidden, order: order)
        writeModelPreferences(environmentId, patch, shown: ModelPreferences.applying(raw, instanceId: instanceId, hidden: hidden, order: order,
                                                                                    localPreferences: localPrefs),
                              failure: "Model preferences not saved")
    }

    /// Shows `shown` at once, then sends the patch; the reply (or the next `settingsUpdated`) replaces it.
    private func writeModelPreferences(_ env: String, _ patch: JSONValue, shown: JSONValue, failure: String) {
        applySettings(env, shown)
        Task { [weak self] in
            do {
                let result = try await self?.environments.request(env, "server.updateSettings", .object(["patch": patch]))
                if let result { self?.applySettings(env, result) }
            } catch {
                self?.toast(.error, failure, "\(error)")
            }
        }
    }

    /// The connection generation each environment's migration was last sent in (`attemptedMigrationGenerations`).
    private var migrationGenerations: [String: Int] = [:]

    /// `useMigrateModelPreferences` (useSettings.ts:328-368): copies this client's favorites and model preferences
    /// to a 2994 server that has none yet, once per connection. A server that predates the migration drops it and
    /// keeps reporting no favorites, so a retry waits for the next connection (T3 b34501a466). The local copies stay.
    private func migrateModelPreferences(_ env: String) {
        let generation = environments.state(env)?.generation ?? 0
        guard migrationGenerations[env] != generation, let raw = serverConfigs[env]?.settings.raw,
              let patch = ModelPreferences.migrationPatch(raw, local: pickers.store.favorites,
                                                          localPreferences: ClientSettingsStore.shared.current["providerModelPreferences"])
        else { return }
        migrationGenerations[env] = generation
        Task { [weak self] in
            if let result = try? await self?.environments.request(env, "server.updateSettings", .object(["patch": .object(patch)])) {
                self?.applySettings(env, result)
            }
        }
    }

    /// Sends one settings patch and applies the reply; a failure shows `failure` as a toast.
    func patchSettings(_ env: String, _ patch: [String: JSONValue], failure: String) {
        Task { [weak self] in
            do {
                let result = try await self?.environments.request(env, "server.updateSettings", .object(["patch": .object(patch)]))
                if let result { self?.applySettings(env, result) }
            } catch {
                self?.toast(.error, failure, "\(error)")
            }
        }
    }

    /// Applies the rules a keybinding upsert or removal returned.
    func applyKeybindings(_ environmentId: String, _ rules: [ResolvedKeybindingRule]) {
        guard serverConfigs[environmentId] != nil else { return }
        configChanged(.keybindingsUpdated(rules), environmentId: environmentId)
    }

    /// The checkout of the same project group that stays when `removed` go, for `moveDrafts(from:to:)`. Ask before the
    /// delete: afterwards the shell no longer has the removed checkouts.
    func remainingCheckout(after removed: Set<ProjectId>) -> ProjectShell? {
        guard let first = removed.first, let group = group(of: first) else { return nil }
        return group.members.first { !removed.contains($0.id) && $0.archivedAt == nil } ?? group.members.first { !removed.contains($0.id) }
    }

    /// Removing a checkout moves its ordinary draft and every thread-group draft to the checkout that stays, with
    /// their text, dropping the old machine's branch and worktree (ProjectSettingsPanel.tsx at 6347, #51481). A draft
    /// whose launch is in flight is out of `sessions` and stays with its launch. With no checkout left nothing moves.
    func moveDrafts(from removed: Set<ProjectId>, to remaining: ProjectShell) {
        flushPrompt()
        var moved = false
        for (key, var session) in sessions where removed.contains(ProjectId(session.projectId)) {
            session.environmentSelection = "manual"; session.loadBalancedEnvironmentId = nil
            session.branch = nil; session.worktreePath = nil
            Self.retarget(&session, to: remaining)
            sessions[key] = session
            if case .draft(let open) = target, open.draftId == session.draftId { target = .draft(session) }
            moved = true
        }
        guard moved else { return }
        scheduleSave()
        refresh()
        syncSidebarDrafts()
    }

    /// A removed environment: its drafts, prompts, picks, question files, config and capabilities go
    /// (T3's `clearComposerDraftsEnvironment`, composerDraftStore.ts:4419-4450, plus the rest).
    func environmentRemoved(_ environmentId: String) {
        let prefix = environmentId + ":"
        configSubscriptions.removeValue(forKey: environmentId)?.task.cancel()
        menuState.peerLinks[environmentId] = nil
        menuState.peerLinkTasks.removeValue(forKey: environmentId)?.cancel()
        capabilityTasks.removeValue(forKey: environmentId)?.cancel()
        serverConfigs[environmentId] = nil
        workspaceSnapshots[environmentId] = nil
        capabilities[environmentId] = nil
        migrationGenerations[environmentId] = nil
        // Sessions are keyed by project group; the environment is in the session's project id.
        let removed = sessions.filter { ProjectId($0.value.projectId).environmentId == environmentId }
        let draftIds = Set(removed.values.map(\.draftId))
        for key in removed.keys { sessions[key] = nil }
        prompts = prompts.filter { !$0.key.hasPrefix(prefix) && !draftIds.contains($0.key) }
        pickers.store.removeDrafts { $0.hasPrefix(prefix) || draftIds.contains($0) }
        for key in questionFiles.keys where key.hasPrefix(prefix) { releaseQuestionFiles(key) }
        if targetEnvironmentId == environmentId { target = nil; projection = nil; requests = PendingRequests() }
        save()
        refresh()
    }

    // MARK: Shortcuts

    /// The composer's keybindings, run by the app's dispatcher (ChatView.tsx:8030-8255).
    func registerShortcuts(_ shortcuts: Shortcuts) {
        registerDictationShortcuts(shortcuts)
        shortcuts.on("chat.find") { [weak self] _ in self?.openThreadFind() ?? false }
        // Bindable, with no default keys (ChatView.tsx at 6347, #57270).
        shortcuts.on("thread.previousTurn") { [weak self] _ in self.map { $0.isActive && $0.panel.timeline.stepTurn(-1) } ?? false }
        shortcuts.on("thread.nextTurn") { [weak self] _ in self.map { $0.isActive && $0.panel.timeline.stepTurn(1) } ?? false }

        shortcuts.onKey { [weak self, weak shortcuts] event in
            guard let self, self.isActive else { return false }
            // ChatView's keybindings listen in the capture phase (ChatView.tsx:8277), ahead of the editor, so
            // a bound key such as Mod+Shift+S (`thread.settle`) beats the editor's strikethrough. Only Mod+B
            // over selected text stays with the editor (AppSidebarLayout.tsx:149-157).
            if let shortcuts, let command = ActiveKeymap.resolve(event, context: shortcuts.context()), command != "sidebar.toggle" {
                return false
            }
            return self.panel.composer.handleFormattingKey(event)
        }
        // Mod+G and Mod+Shift+G step an open find from anywhere in the chat, ahead of the branch picker's
        // Mod+Shift+G; in another text field they do nothing (`handleFindShortcut`, useChatShortcuts.ts at 6347, #55353).
        shortcuts.onKey { [weak self] event in
            guard let self, self.isActive, self.panel.findOpen,
                  event.modifierFlags.intersection([.command, .control, .option]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "g" else { return false }
            var focused = event.window?.firstResponder as? NSView
            if let editor = focused as? NSTextView, editor.isFieldEditor { focused = editor.delegate as? NSView }
            let inBar = focused.map { $0.isDescendant(of: self.panel.findBar) } ?? false
            let inComposer = focused.map { $0.isDescendant(of: self.panel.composer) } ?? false
            if focused is NSTextView || focused is NSTextField, !inBar, !inComposer { return true }
            self.searchThread(delta: event.modifierFlags.contains(.shift) ? -1 : 1)
            return true
        }
        // Digits 1 to 9 pick a question's option unless focus is in an editable field
        // (ComposerPendingUserInputPanel.tsx:157-182, a document-level listener, not a keybinding).
        shortcuts.onKey { [weak self] event in
            guard let self, self.isActive, self.panel.drawer == .question,
                  let question = self.panel.lazyQuestionPanel.loaded, !question.isHidden,
                  !Shortcuts.editableFocused(in: event.window) else { return false }
            return question.handleKey(event)
        }
        // `modelPicker.toggle`, `composer.effort`, `composer.mode`: swallowed, repeats ignored.
        shortcuts.on(["modelPicker.toggle", "composer.effort", "composer.mode"]) { [weak self] call in
            guard let self, self.isActive else { return false }
            if !call.isRepeat {
                switch call.command {
                case "modelPicker.toggle": self.pickers.toggleModelPicker()
                case "composer.effort": self.pickers.openTraits()
                default: self.pickers.openAccessMode()
                }
            }
            return true
        }
        // `composer.increaseEffort` and `composer.decreaseEffort` (no default keys, ChatView.tsx:5563-5568):
        // one reasoning step per press, repeats ignored. Nothing happens with no provider, an open question
        // or a queued edit (ChatComposer.tsx:6055-6063; approvals stopped counting in a93b03c8a5).
        shortcuts.on(["composer.increaseEffort", "composer.decreaseEffort"]) { [weak self] call in
            guard let self, self.isActive else { return false }
            if !call.isRepeat, !self.noProviderAvailable, self.questionRequestId == nil, self.queuedEdit == nil,
               let step = self.pickers.stepEffort(call.command == "composer.increaseEffort" ? 1 : -1, cursor: self.composer.expandedCaret),
               step.prompt != self.composer.text {
                self.composer.text = step.prompt
                self.composer.expandedCaret = step.cursor
                self.remember(step.prompt)
            }
            return true
        }
        // `composer.host`: opens "Run on" when it can choose (ChatView.tsx:8183-8192).
        shortcuts.on("composer.host") { [weak self] call in
            guard let self, self.isActive else { return false }
            // Only the machine picker carries `composer.host`, and only with a choice of machines on an
            // unlocked draft (BranchToolbar.tsx:297-299, 697-699); otherwise the key does nothing.
            guard case .draft = self.target, !self.panel.contextStrip.runOn.locked else { return true }
            if !call.isRepeat, ThemeRuntime.isDither(dark: self.panel.effectiveAppearance.isDark) {
                if !self.panel.deviceRow.isHidden { self.panel.deviceRow.performAction() }
            } else if !call.isRepeat, !self.panel.contextStrip.isHidden {
                if self.panel.contextStrip.showsGitControls { self.panel.contextStrip.runContext.performAction() } else { self.panel.contextStrip.runOn.open() }
            }
            return true
        }
        // `composer.cycleHost` (no default key, ChatView.tsx:8195-8208): a draft moves to the next machine
        // of its project group, wrapping; locked drafts and single-machine groups leave the key alone.
        shortcuts.on("composer.cycleHost") { [weak self] call in
            guard let self, self.isActive, case .draft(let session) = self.target, self.pendingMessageId == nil,
                  let group = self.group(of: ProjectId(session.projectId)) else { return false }
            let targets = self.runOnTargets(group)
            guard targets.count > 1 else { return false }
            if !call.isRepeat {
                let current = ProjectId(session.projectId).environmentId
                let index = targets.firstIndex { $0.option.environmentId == current } ?? -1
                self.changeEnvironment(targets[(index + 1) % targets.count].option.environmentId)
            }
            return true
        }
        // `modelPicker.jump.N` while the picker is open (ModelPickerContent.tsx:797-811).
        shortcuts.on(Keymap.modelPickerJumpCommands) { [weak self] call in
            guard let self, self.pickers.isModelPickerOpen,
                  let index = Keymap.jumpIndex(call.command, prefix: "modelPicker.jump.") else { return false }
            if !call.isRepeat { self.pickers.jumpModel(index) }
            return true
        }
        // `thread.steerQueuedMessage`: sends the first queued message, as a steer or, on a stopped thread,
        // as its own turn (`steerNext`, QueuedRunsControl.tsx:197-202). Repeats are swallowed; with nothing
        // to send the key falls through. A draft leaves the key alone.
        shortcuts.on("thread.steerQueuedMessage") { [weak self] call in
            guard let self, self.isActive, case .thread = self.target else { return false }
            let queue = self.panel.queue.state
            guard let item = queue.items.first, let first = item.runId, queue.canSend(item) else { return false }
            if !call.isRepeat, !self.queueBusy { self.sendQueued(first) }
            return true
        }
        // `thread.editQueuedMessage` (alt+arrowup while the composer has focus, ChatView.tsx:8232-8241):
        // only from the very start of the draft; opens the latest queued run (`editLatest`,
        // QueuedRunsControl.tsx:216-231), which declines while an edit is open or a command runs.
        shortcuts.on("thread.editQueuedMessage") { [weak self] call in
            guard let self, self.isActive, case .thread = self.target, self.composer.isCaretAtStart,
                  let latest = self.panel.queue.state.items.last(where: { $0.runId != nil }), latest.isEditable,
                  self.queuedEdit == nil, !self.queueBusy,
                  ComposerLogic.queuedEditBlockedReason(openQuestionCount: self.requests.userInputs.count) == nil else { return false }
            if !call.isRepeat {
                self.panel.queue.expand()
                self.beginEdit(latest)
            }
            return true
        }
        // The stash menu's keys while it is open (`ComposerStashMenu`, a capture-phase listener).
        shortcuts.onKey { [weak self] event in self?.handleStashMenuKey(event) ?? false }
        // `composer.stash` is always claimed, so the key never reaches anything else.
        shortcuts.on("composer.stash") { [weak self] call in
            guard let self else { return false }
            guard self.isActive else { return false }
            if !call.isRepeat, !self.stashShortcutBlocked { self.stashShortcut() }
            return true
        }
        // `thread.stop` (Escape by default since 6316, sh/keybindings.ts:103-107): interrupts a running turn, else leaves
        // the key alone. T3 runs the Escape binding only when nothing else took the key (useChatShortcuts.ts:225, 257-270,
        // #57030), so an open menu, popover, find bar, stash list, queued edit or input method composition keeps it.
        shortcuts.on("thread.stop") { [weak self] call in
            guard let self, self.isActive, self.composer.runState.canInterrupt else { return false }
            if NSApp.currentEvent?.keyCode == 53, self.escapeBelongsElsewhere { return false }
            if !call.isRepeat, !self.composer.requestStop() { self.stop() }
            return true
        }
    }

    /// Something open would close on Escape, so the key is not a stop (`deferEscapeStop`, `ESCAPE_LAYER_SELECTOR`).
    private var escapeBelongsElsewhere: Bool {
        let window = composer.window
        return panel.menus.isOpen || panel.stashMenuOpen || panel.findOpen || queuedEdit != nil
            || composer.editorHasMarkedText || PopupHost.hasOpenLayer(in: window) || ModalHost.isPresented(in: window)
            // An expanded image closes first (useChatShortcuts.ts at 6347, #47400).
            || window?.contentView?.subviews.contains { $0 is ExpandedImagePreviewView } == true
    }

    /// Mod+S is claimed but does nothing while a dialog or sheet is up, or while typing in a field outside the composer
    /// (6316 useComposerStash.ts:906-922, #46623, #46955).
    private var stashShortcutBlocked: Bool {
        let window = composer.window
        if ModalHost.isPresented(in: window) || window?.attachedSheet != nil { return true }
        guard let text = window?.firstResponder as? NSText else { return false }
        let editor = (text as? NSTextView).map { $0.isFieldEditor ? ($0.delegate as? NSView) ?? $0 : $0 } ?? text
        return !editor.isDescendant(of: composer)
    }

    // MARK: Type and paste to focus

    /// `shouldRedirectInputToComposer` (composerFocusRedirect.ts at 6360): no open menu, popover, dialog or picker, and
    /// focus on nothing editable or interactive, in no terminal or web view, and outside `excluded` (the sidebar, a
    /// side chat's pane). A focused button, row or field never passes its keys this far anyway.
    func strayInputComesHere(in window: NSWindow, excluding excluded: [NSView?]) -> Bool {
        guard isActive, composer.window === window, !composer.isHiddenOrHasHiddenAncestor, composer.acceptsInsertion,
              !panel.menus.isOpen, !panel.stashMenuOpen,
              !PopupHost.hasOpenLayer(in: window), !ModalHost.isPresented(in: window), window.attachedSheet == nil,
              !ThreadWebFrames.holdKeyboard(in: window) else { return false }
        guard let focused = window.firstResponder as? NSView else { return true }
        for view in sequence(first: focused, next: { $0.superview }) {
            if view is ControlView || view is NSControl || view is TerminalSurfaceView || (view as? NSTextView)?.isEditable == true
                || excluded.contains(where: { $0 === view }) { return false }
        }
        return true
    }

    /// `shouldTypeToFocusComposer`: one printable character with no Command, Control or Option goes to the prompt's end.
    func takeStrayKey(_ event: NSEvent, excluding excluded: [NSView?]) -> Bool {
        let flags = event.modifierFlags
        guard event.type == .keyDown, let window = event.window,
              ComposerLogic.typesToFocus(event.characters, command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option)),
              strayInputComesHere(in: window, excluding: excluded) else { return false }
        return composer.typeAtEnd(event)
    }

    /// `pasteTextToFocusComposer`: text only. A clipboard holding files or an image is left alone, as T3 skips one with
    /// `clipboardData.files`. With `perform` false it only answers whether the paste would land.
    func takeStrayPaste(in window: NSWindow?, asText: Bool, perform: Bool, excluding excluded: [NSView?]) -> Bool {
        guard let window, strayInputComesHere(in: window, excluding: excluded) else { return false }
        let pasteboard = NSPasteboard.general
        let types = pasteboard.types ?? []
        guard !types.contains(.fileURL), !types.contains(.tiff), !types.contains(.png),
              pasteboard.string(forType: .string)?.isEmpty == false else { return false }
        return !perform || composer.pasteAtEnd(asText: asText)
    }

    /// The composer shows for a thread or draft in this window.
    private var isActive: Bool { !composer.isHidden && target != nil && composer.window != nil }
    var isComposerActive: Bool { isActive }

    /// Keybinding context keys the composer owns.
    var shortcutContext: [String: Bool] {
        ["composerFocus": composer.isEditorFocused, "modelPickerOpen": pickers.isModelPickerOpen,
         "turnRunning": composer.runState.canInterrupt, "composerRequiresModifier": composer.requiresSendModifier,
         // A queued edit or a question's answer owns the composer even when its text is empty (ChatView.tsx:2909-2914 at 5258, #30644).
         "composerEmpty": queuedEdit == nil && requests.userInputs.isEmpty && composer.attachmentCount == 0
            && draftKey.map { replyTargets[$0] == nil } != false && composer.promptIsBlank]
    }

    /// The open draft's project, nil on a thread.
    var activeDraftProjectId: ProjectId? {
        if case .draft(let s) = target { return ProjectId(s.projectId) }
        return nil
    }

    /// The project the open thread or draft belongs to (`contextualProjectRef`).
    var activeProjectId: ProjectId? {
        switch target {
        case .thread(let id): sidebar?.snapshot?.threads.thread(id)?.projectId
        case .draft(let s): ProjectId(s.projectId)
        case nil: nil
        }
    }

    // MARK: Targets

    private var draftKey: String? {
        switch target {
        case .thread(let id): id.rawValue
        case .draft(let session): session.draftId
        case nil: nil
        }
    }

    /// The open thread moved to its own window (6316 ThreadPopoutHost.tsx): its draft is saved and this composer holds no
    /// thread, so a later switch here cannot write stale text over what the window's composer typed.
    func releaseThread() {
        flushPrompt()
        save()
        questionRequestId = nil
        target = nil
        projection = nil
        requests = PendingRequests()
        composer.text = ""
        pickers.prompt = ""
        onTargetChange?()
    }

    /// The panel switched to a thread. A launch's optimistic message travels with it.
    func showThread(_ id: ThreadId) {
        var carried: [ChatMessage] = []
        if case .draft(let s) = target, s.threadId == id.rawValue { carried = optimistic }
        flushPrompt()
        questionRequestId = nil
        target = .thread(id)
        panel.usageLimitsBanner = nil
        projection = nil
        requests = PendingRequests()
        optimistic = carried
        if carried.isEmpty { pendingMessageId = nil }
        resuming = false
        loadPrompt()
        syncSidebarDrafts()
        onTargetChange?()
    }

    /// Sidebar new-thread button (`handleNewThread`, useHandleNewThread.ts:64-390): the open
    /// thread's project, else the first project. Reuses the project's draft session, else mints one.
    @discardableResult
    func newThread(in chosen: ProjectShell? = nil, group threadGroup: ThreadGroup? = nil) -> Bool {
        guard let snapshot = sidebar?.snapshot, !snapshot.projects.isEmpty else { return false }
        var projectId: ProjectId?
        switch target {
        case .thread(let id): projectId = snapshot.threads.thread(id)?.projectId
        case .draft(let s): projectId = ProjectId(s.projectId)
        case nil: break
        }
        // With no current project, the first project's group starts in its root checkout on that environment
        // (`resolveGroupDefaultProject`, useHandleNewThread.ts at 5258, #37191).
        let project = chosen ?? snapshot.projects.first { $0.id == projectId } ?? {
            let first = snapshot.projects[0]
            let members = (group(of: first.id)?.members ?? []).filter { $0.id.environmentId == first.id.environmentId }
            return members.first(where: SidebarModel.isRepositoryRootProject) ?? first
        }()
        showDraft(project, threadGroup: threadGroup)
        return true
    }

    /// Opens the draft for `project`'s group, or `stored` as it is (a sidebar draft row). One draft per
    /// project group, like T3's `logicalProjectDraftThreadKeyByLogicalProjectKey`; the session's project is
    /// the member (and so the environment) the thread will be created in. An empty stored draft moves to
    /// the requested member (`setLogicalProjectDraftThreadId` in useHandleNewThread.ts:280-305).
    // ponytail: a draft with text is reused as is; T3 mints a fresh draft then (useHandleNewThread.ts:185-195)
    private func showDraft(_ project: ProjectShell, stored: DraftSession? = nil, workspace: DraftSession? = nil, threadGroup: ThreadGroup? = nil) {
        let group = group(of: project.id)
        // One draft per project group and thread group (`getDraftSessionByLogicalProjectKey(key, group?.id)`, useHandleNewThread.ts:277).
        let key = (threadGroup.map { "thread-group:\($0.id):" } ?? "") + (group?.key ?? project.id.rawValue)
        var session: DraftSession
        // The thread or draft on screen, whose model and interaction mode a new draft carries.
        let carry = pickers.store.carry(from: draftKey, thread: shellThread)
        let sourceDraftId: String? = if case .draft(let s) = target { s.draftId } else { nil }
        if let stored {
            session = stored
        } else if var existing = storedSession(key, members: Set(group?.memberProjectIds ?? [project.id]), groupId: threadGroup?.id) {
            // It also takes the group's current name (useHandleNewThread.ts:354-355).
            if let threadGroup, existing.group != threadGroup { existing.group = threadGroup; sessions[key] = existing }
            let alreadyOpen = sourceDraftId == existing.draftId
            let empty = (alreadyOpen ? composer.text : prompts[existing.draftId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !alreadyOpen, empty {
                if existing.projectId != project.id.rawValue { Self.retarget(&existing, to: project) }
                existing.resetWorkspace(to: workspace)
                sessions[key] = existing
            }
            session = existing
            if empty { pickers.store.seedNewDraft(existing.draftId, carry: carry, carriedFromSameDraft: alreadyOpen,
                                       projectDefault: visibleProjectDefault(project), alreadyOpen: alreadyOpen) }
        } else {
            let threadId = ThreadId(UUID().uuidString.lowercased()).scoped(to: project.id.environmentId ?? "")
            session = DraftSession(draftId: UUID().uuidString.lowercased(), threadId: threadId.rawValue,
                                   projectId: project.id.rawValue, createdAt: Date(), envMode: workspace?.envMode,
                                   branch: workspace?.branch, worktreePath: workspace?.worktreePath, startFromOrigin: workspace?.startFromOrigin)
            session.group = threadGroup
            session.workspaceExplicit = DraftSession.explicit(workspace)
            sessions[key] = session
            pickers.store.seedNewDraft(session.draftId, carry: carry, carriedFromSameDraft: false,
                                       projectDefault: visibleProjectDefault(project), alreadyOpen: false)
        }
        flushPrompt()
        questionRequestId = nil
        target = .draft(session)
        loadSettingsWorkspaceDefault(project, session: session)
        panel.usageLimitsBanner = nil
        projection = nil
        requests = PendingRequests()
        optimistic = []
        pendingMessageId = nil
        sidebar?.state.activeThreadId = nil
        // The hero names the group (`activeProjectDisplayName`, DraftHeroHeadline.tsx:143-144).
        panel.setDraft(projectTitle: group?.label ?? project.title, isScratch: isScratch(project))
        // T3 keeps the right panel per thread (rightPanelStore.ts); a draft opens with it closed.
        // ponytail: drafts don't remember an opened panel; key the state by draft id if that shows
        panel.setRightPanelOpen(false)
        loadPrompt()
        scheduleSave()
        syncSidebarDrafts()
        onTargetChange?()
    }

    /// Read once when an unresolved draft opens; never override a subsequent workspace choice.
    private func loadSettingsWorkspaceDefault(_ project: ProjectShell, session: DraftSession) {
        settingsWorkspaceTask?.cancel(); settingsWorkspaceTask = nil
        settingsWorkspaceSendPending = false
        guard session.envMode == nil, let environment = project.id.environmentId else { return }
        let environments = environments
        settingsWorkspaceTask = Task { [weak self] in
            // A refresh that fails, or stalls on a reconnecting host for 5 s, keeps the last file read
            // (t3ProjectFileDefaults.ts at 6347, #47044).
            let key = environment + "\u{0}" + project.workspaceRoot
            let lastRead = self?.projectFileReads[key]
            let input: JSONValue = .object(["cwd": .string(project.workspaceRoot), "relativePath": .string("t3.json")])
            let reply = lastRead == nil
                ? try? await environments.request(environment, "projects.readFile", input)
                : try? await environments.request(environment, "projects.readFile", input, timeout: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.settingsWorkspaceTask = nil
            let contents: String?
            if let reply {
                contents = reply["truncated"]?.boolValue == true ? nil : reply["contents"]?.stringValue
                self.projectFileReads[key] = .some(contents)
            } else {
                contents = lastRead ?? nil
            }
            guard case .draft(let current) = self.target, current.draftId == session.draftId,
                  current.projectId == session.projectId, current.envMode == nil else { return }
            let settings = ServerSettingsValues(self.serverConfigs[environment]?.settings.raw)
            let configured = SettingsProjectWorkspaceDefaults.resolveWithSource(settings: settings, projectId: project.id.localId.rawValue,
                legacy: .init(defaultThreadEnvMode: project.defaultThreadEnvMode),
                contents: contents)
            let mode = SettingsProjectWorkspaceDefaults.newThreadEnvMode(
                configured: configured.mode, source: configured.source, workspaceRoot: project.workspaceRoot,
                newProjectsRoot: self.serverConfigs[environment]?.newProjectsRoot,
                projectHasThreads: self.sidebar?.snapshot?.threads.contains { $0.projectId == project.id } ?? false)
            self.updateDraft { $0.envMode = mode == "worktree" ? .worktree : .local }
        }
    }

    /// The group's session. Sessions saved under a project id (before groups) move to the group key.
    private func storedSession(_ key: String, members: Set<ProjectId>, groupId: String? = nil) -> DraftSession? {
        if let session = sessions[key] { return session }
        // A group's draft stays that group's draft, and an ordinary draft never becomes one (useHandleNewThread.ts:384-386).
        guard let (old, session) = sessions.first(where: { members.contains(ProjectId($0.value.projectId)) && $0.value.group?.id == groupId })
        else { return nil }
        sessions[old] = nil
        sessions[key] = session
        return session
    }

    /// The merged shell changed: a group may have gained or lost a machine.
    /// After every shell update. "Run on" depends only on the projects and environments, so a thread
    /// change (most updates) skips the regrouping.
    func projectsChanged() {
        guard case .draft = target else { return }
        let inputs = RunOnInputs(projects: sidebar?.snapshot?.projects ?? [], environments: sidebarEnvironments)
        guard inputs != lastRunOnInputs else { return }
        lastRunOnInputs = inputs
        updateRunOn()
    }

    private struct RunOnInputs: Equatable {
        var projects: [ProjectShell]
        var environments: SidebarEnvironments
    }
    private var lastRunOnInputs: RunOnInputs?
    private var loadBalanceTask: Task<Void, Never>?

    /// The pre-send machine recheck in flight, and whether the send it resumes already passed it.
    private var loadBalanceRecheckTask: Task<Void, Never>?
    private var loadBalanceRechecked = false

    /// Drafts whose automatic sample ran and found no machine (`loadBalancing.failed`), so they do not poll.
    private var loadBalanceFailed: Set<String> = []

    /// `automaticEnvironment` for the open draft.
    private func isAutomatic(_ session: DraftSession, machines: Int) -> Bool {
        ProviderLoadBalanceLogic.isAutomatic(enabled: ClientSettingsStore.shared.current.bool("loadBalancingEnabled"), canBalance: machines > 1,
                                             locked: pendingMessageId != nil, selection: session.environmentSelection,
                                             resolved: session.loadBalancedEnvironmentId, hasAttachments: !currentAttachments.isEmpty,
                                             branch: session.branch, worktreePath: session.worktreePath)
    }

    /// Points a draft at another member: same draft and local thread id, the member's environment.
    static func retarget(_ session: inout DraftSession, to project: ProjectShell) {
        if session.projectId != project.id.rawValue { session.worktreeRepositories = nil }
        session.projectId = project.id.rawValue
        session.threadId = ThreadId(EnvironmentScope.localId(of: session.threadId)).scoped(to: project.id.environmentId ?? "").rawValue
    }

    private var sidebarEnvironments: SidebarEnvironments { sidebar?.state.environments ?? SidebarEnvironments() }

    /// The project group holding `projectId` (`buildProjectGroups`, the sidebar's grouping).
    private func group(of projectId: ProjectId) -> SidebarModel.ProjectGroup? {
        guard let projects = sidebar?.snapshot?.projects else { return nil }
        return SidebarModel.buildProjectGroups(projects, preferredEnvironmentId: sidebarEnvironments.primaryId)
            .first { $0.memberProjectIds.contains(projectId) }
    }

    /// `logicalProjectEnvironments` (ChatView.tsx:2758-2818): the first member per environment in project
    /// order, labelled by its environment (else the id), the primary first, then by label.
    private func runOnTargets(_ group: SidebarModel.ProjectGroup) -> [(option: RunOnOption, project: ProjectShell)] {
        let envs = sidebarEnvironments
        let members = Set(group.memberProjectIds)
        var seen = Set<String>()
        var out: [(option: RunOnOption, project: ProjectShell)] = []
        for project in sidebar?.snapshot?.projects ?? [] where members.contains(project.id) {
            guard let env = project.id.environmentId, seen.insert(env).inserted else { continue }
            let pinned = environments.saved.first { $0.environmentId == env }?.pinned ?? false
            out.append((RunOnOption(environmentId: env, label: envs.labels[env] ?? env, machine: envs.machine(env), pinned: pinned), project))
        }
        let order = RunOnOption.ordered(out.map(\.option), primaryId: envs.primaryId).map(\.environmentId)
        return out.sorted { (order.firstIndex(of: $0.option.environmentId) ?? 0) < (order.firstIndex(of: $1.option.environmentId) ?? 0) }
    }

    /// The draft's "Run on" control: shown with a choice of machines or on a machine other than this one
    /// (`shouldShowEnvironmentIndicator`, BranchToolbar.logic.ts:59-65), a static label without a choice.
    private func updateRunOn() {
        // An Auto balance draft leaves a machine that went offline, unless its attachments or a send in flight pin it
        // there (`needsLoadBalancing`, 6347 useDraftEnvironmentRouting.ts, #55121).
        if case .draft(var s) = target, let balanced = s.loadBalancedEnvironmentId, s.environmentSelection != "manual",
           currentAttachments.isEmpty, promotedDrafts[s.draftId] == nil, pendingMessageId == nil,
           environments.state(balanced)?.status != .connected {
            s.loadBalancedEnvironmentId = nil
            loadBalanceFailed.remove(s.draftId)
            if let key = sessions.first(where: { $0.value.draftId == s.draftId })?.key { sessions[key] = s }
            target = .draft(s)
        }
        guard case .draft(let session) = target, let group = group(of: ProjectId(session.projectId)) else {
            if case .thread = target { return } // GitController supplies the active thread's context.
            panel.showsContextStrip = false
            onRunOnUpdate?()
            return
        }
        let targets = runOnTargets(group)
        let env = ProjectId(session.projectId).environmentId
        let runOn = panel.contextStrip.runOn
        runOn.options = targets.map(\.option)
        runOn.offersAutoBalance = targets.count > 1 && ClientSettingsStore.shared.current.bool("loadBalancingEnabled")
        // `autoEnvironmentLabel` (ChatView.tsx:4429-4437).
        let automatic = isAutomatic(session, machines: targets.count)
        runOn.autoBalanceLabel = !automatic ? nil : session.loadBalancedEnvironmentId != nil ? "Auto balance"
            : loadBalanceTask != nil ? "Checking machines…" : loadBalanceFailed.contains(session.draftId) ? "Auto balance unavailable" : "Auto balance"
        // An unresolved automatic draft samples the machines once (`useLoadBalancedEnvironment` is mounted only then).
        // ponytail: one sample per draft; T3 re-reads when candidates or weights change. Re-sample on provider or weight changes if drafts stay unresolved
        if automatic, session.loadBalancedEnvironmentId == nil, loadBalanceTask == nil, !loadBalanceFailed.contains(session.draftId) {
            DispatchQueue.main.async { [weak self] in self?.sampleLoadBalance() }
        }
        runOn.selectedId = env
        let project = sidebar?.snapshot?.projects.first { $0.id.rawValue == session.projectId }
        runOn.addTargets = project.flatMap { addProjectTargets?($0, targets.map(\.option.environmentId)) } ?? []
        runOn.locked = (targets.count < 2 && runOn.addTargets.isEmpty) || pendingMessageId != nil
        // `shouldShowComposerContextStrip`: a Git project, or a machine to show.
        panel.contextStrip.showsGitControls = draftIsGitRepo
        panel.showsContextStrip = draftIsGitRepo || targets.count > 1 || (env != nil && env != sidebarEnvironments.primaryId)
        onRunOnUpdate?()
        panel.needsLayout = true
    }

    /// After the draft's "Run on" changes, so Redesign's machine row follows it.
    var onRunOnUpdate: (() -> Void)?

    /// `useAddProjectTargets` for the draft's project and the machines its group already runs on, set by the app.
    var addProjectTargets: ((ProjectShell, [String]) -> [AddProjectToMachine.Target])?

    /// A machine connected, dropped or changed its config: the draft's Add to another machine targets follow.
    func addTargetsMayHaveChanged() { updateRunOn() }

    /// After Add to another machine (AddProjectToMachineDialog.tsx:137-159): a draft open on the source project moves
    /// to the clone with whatever was typed in it, dropping the source machine's branch and worktree
    /// (`setDraftThreadContext` with a new project, composerDraftStore.ts:2637-2651). False when no such draft is open.
    func moveOpenDraft(from source: ProjectId, to project: ProjectShell) -> Bool {
        guard case .draft(var session) = target, session.projectId == source.rawValue, pendingMessageId == nil else { return false }
        flushPrompt()
        let key = sessions.first { $0.value.draftId == session.draftId }?.key ?? group(of: source)?.key ?? source.rawValue
        loadBalanceTask?.cancel(); loadBalanceTask = nil
        Self.retarget(&session, to: project)
        session.environmentSelection = "manual"; session.loadBalancedEnvironmentId = nil
        session.branch = nil; session.worktreePath = nil
        sessions[key] = session
        // AddProjectToMachineDialog.tsx:209 at 4928 re-seeds the model too (#37593).
        pickers.store.seedNewDraft(session.draftId, carry: (nil, nil), carriedFromSameDraft: true, projectDefault: nil, alreadyOpen: true)
        target = .draft(session)
        scheduleSave()
        refresh()
        syncSidebarDrafts()
        onTargetChange?()
        return true
    }

    /// The branch a new worktree starts from, which follows the draft to another machine when it exists there
    /// (`worktreeBase`, useDraftEnvironmentRouting.ts at 6347, #52182).
    static func worktreeBase(_ session: DraftSession) -> String? {
        session.envMode == .worktree && session.worktreePath == nil ? session.branch : nil
    }

    /// Drops a carried base the destination lacks, so the branch toolbar seeds that machine's default instead
    /// (`readWorktreeBase`, useDraftEnvironmentRouting.ts at 6347, #52182, #47714). A failed read keeps the base.
    private func confirmWorktreeBase(_ base: String, draftId: String, project: ProjectShell) {
        guard let environment = project.id.environmentId, !project.workspaceRoot.isEmpty else { return }
        let environments = environments, cwd = project.workspaceRoot
        Task { [weak self] in
            var cursor: Int?
            repeat {
                guard let reply = try? await environments.request(environment, VcsRPC.listRefs,
                                                                   VcsRPC.findRefInput(cwd: cwd, name: base, cursor: cursor), timeout: .seconds(5)),
                      let page = try? reply.decode(as: VcsListRefsResult.self) else { return }
                if page.refs.contains(where: { $0.name == base }) { return }
                cursor = page.nextCursor
            } while cursor != nil
            self?.updateDraft(id: draftId) { draft in
                if draft.projectId == project.id.rawValue, draft.worktreePath == nil, draft.branch == base { draft.branch = nil }
            }
        }
    }

    /// "Auto balance" picked (`onAutoEnvironment`, ChatView.tsx:4398-4428): the draft drops its machine, branch and
    /// worktree, keeping a new worktree's base (#52182), and samples again.
    private func chooseAutomaticEnvironment() {
        guard case .draft(var session) = target, pendingMessageId == nil, let group = group(of: ProjectId(session.projectId)) else { return }
        guard currentAttachments.isEmpty else {
            toast(.warning, "Keep attachments on this machine", "Remove attachments before choosing automatic routing, then attach them on the selected machine.")
            return
        }
        loadBalanceTask?.cancel(); loadBalanceTask = nil
        loadBalanceFailed.remove(session.draftId)
        session.environmentSelection = "auto"; session.loadBalancedEnvironmentId = nil
        session.branch = Self.worktreeBase(session); session.worktreePath = nil
        let key = sessions.first { $0.value.draftId == session.draftId }?.key ?? group.key
        sessions[key] = session; target = .draft(session)
        sampleLoadBalance()
    }

    /// ChatView.tsx:4344-4397: samples each eligible host once and moves the draft to the best one; resolved drafts do
    /// no idle work.
    /// `loadBalancingCandidates` (useDraftEnvironmentRouting.ts:116-149 at 4928): the group's machines that are
    /// connected, weighted above zero, can read every attached thread and run the picked instance.
    private func loadBalanceCandidates(_ group: SidebarModel.ProjectGroup, selection: ModelSelection) -> [(option: RunOnOption, project: ProjectShell)] {
        let weights = LoadBalancingLogic.weights(ClientSettingsStore.shared.current["loadBalancingWeights"])
        let threads = ComposerContext.referencedIds(composer.text).compactMap { menuState.records[$0] }
            .filter { $0["kind"]?.stringValue == "thread" }.compactMap { $0["environmentId"]?.stringValue }
        return runOnTargets(group).filter { candidate in
            let env = candidate.option.environmentId
            guard environments.state(env)?.status == .connected, (weights[env] ?? 50) > 0, threads.allSatisfy({ $0 == env }) else { return false }
            return providers(env).contains { p in
                p.instanceId == selection.instanceId && p.enabled && p.installed && p.status != .error
                    && p.auth?["status"]?.stringValue != "unauthenticated" && p.availability != "unavailable"
            }
        }
    }

    /// One `server.getHostResources` read per machine, in parallel, each given up after 5 s
    /// (`refreshSelection`, useLoadBalancedEnvironment.ts at 4928).
    private func hostSnapshots(_ environmentIds: [String]) async -> [ProviderLoadBalanceLogic.Candidate] {
        let weights = LoadBalancingLogic.weights(ClientSettingsStore.shared.current["loadBalancingWeights"])
        // Started together, read in order: every machine is asked at once.
        let reads = environmentIds.map { env in
            (env, Task { [environments] in try await environments.request(env, "server.getHostResources", .object([:]), timeout: .seconds(5)) })
        }
        var out: [ProviderLoadBalanceLogic.Candidate] = []
        for (env, read) in reads {
            guard let value = try? await read.value else { continue }
            out.append(.init(id: env, resources: value, receivedAt: Date().timeIntervalSince1970 * 1000, weight: Double(weights[env] ?? 50)))
        }
        return out
    }

    private func sampleLoadBalance() {
        guard case .draft(let session) = target, pendingMessageId == nil, loadBalanceTask == nil, session.loadBalancedEnvironmentId == nil,
              let group = group(of: ProjectId(session.projectId)), let selection = pickers.current.modelSelection else { return }
        let key = sessions.first { $0.value.draftId == session.draftId }?.key ?? group.key
        let candidates = loadBalanceCandidates(group, selection: selection)
        let draftID = session.draftId
        loadBalanceTask = Task { [weak self] in
            guard let self else { return }
            let snapshots = await self.hostSnapshots(candidates.map(\.option.environmentId))
            guard !Task.isCancelled else { return }
            self.loadBalanceTask = nil
            guard case .draft(var current) = self.target, current.draftId == draftID, current.environmentSelection != "manual" else { return }
            if let chosen = ProviderLoadBalanceLogic.choose(snapshots, now: Date().timeIntervalSince1970 * 1000),
               let project = candidates.first(where: { $0.option.environmentId == chosen })?.project {
                let moved = project.id.rawValue != current.projectId
                self.flushPrompt(); Self.retarget(&current, to: project)
                current.environmentSelection = "auto"; current.loadBalancedEnvironmentId = chosen
                self.sessions[key] = current; self.target = .draft(current); self.syncSidebarDrafts(); self.onTargetChange?()
                if moved, let base = Self.worktreeBase(current) { self.confirmWorktreeBase(base, draftId: draftID, project: project) }
            } else {
                self.loadBalanceFailed.insert(draftID)
            }
            self.scheduleSave(); self.refresh()
        }
        scheduleSave(); refresh()
    }

    /// A machine switch still waiting on the target machine's triage session.
    private var environmentChangeTask: Task<Void, Never>?

    /// `onEnvironmentChange` (useDraftEnvironmentRouting.ts:301-392 at 4928): the open draft moves to the group's
    /// member on that machine, keeping its prompt, draft id, thread id and multi-model pick, which is keyed by draft
    /// id (#37208). A triage draft first asks the target machine for its own session and takes that playbook link
    /// (#33782); a failure keeps the draft where it was.
    private func changeEnvironment(_ environmentId: String) {
        guard case .draft(let session) = target, pendingMessageId == nil,
              let group = group(of: ProjectId(session.projectId)),
              let project = runOnTargets(group).first(where: { $0.option.environmentId == environmentId })?.project,
              (project.id.rawValue != session.projectId || session.environmentSelection == "auto") else { return }
        environmentChangeTask?.cancel(); environmentChangeTask = nil
        // The playbook and context files exist only on the machine that prepared them. A 3824 server has no `triage`.
        guard TriageLogic.isTriagePrompt(composer.text), config(environmentId)?.capabilities.contains("triage") == true else {
            return retargetDraft(session, to: project, key: group.key)
        }
        let original = session
        environmentChangeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.environmentChangeTask = nil }
            do {
                let client = TriageLogic.clientMetadata(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
                let reply = try await self.environments.request(environmentId, "server.prepareTriage", .object(["client": client]))
                guard !Task.isCancelled, case .draft(let current) = self.target, current == original, self.pendingMessageId == nil else { return }
                if let prepared = reply["prompt"]?.stringValue {
                    // Read now, so text typed while the machine prepared the session is kept.
                    let next = TriageLogic.replacePlaybookLink(self.composer.text, with: prepared)
                    if next != self.composer.text { self.composer.text = next; self.remember(next) }
                }
                self.retargetDraft(current, to: project, key: group.key)
            } catch is CancellationError {
            } catch {
                let message = (error as? RPCClientError)?.typedError?.message ?? error.localizedDescription
                self.toast(.error, "Could not switch machine", message.isEmpty ? "An error occurred." : message)
            }
        }
    }

    /// The manual half of a machine switch. A draft without an explicit model pick re-seeds from what a new thread
    /// on that machine starts with (`seedDraftModelSelection`, seedDraftModelSelection.ts:12-37 at 4928, #37593):
    /// clearing the seed lets resolution read the new project's default, the sticky pick, the server default and its
    /// usage fallback.
    private func retargetDraft(_ session: DraftSession, to project: ProjectShell, key groupKey: String) {
        var session = session
        flushPrompt()
        let key = sessions.first { $0.value.draftId == session.draftId }?.key ?? groupKey
        loadBalanceTask?.cancel(); loadBalanceTask = nil
        session.environmentSelection = "manual"; session.loadBalancedEnvironmentId = nil
        // Another project drops the old machine's branch and worktree; only a new worktree's base goes along (#52182).
        let moved = project.id.rawValue != session.projectId
        let base = moved ? Self.worktreeBase(session) : nil
        // A workspace the user didn't pick takes the destination's default (useDraftEnvironmentRouting.ts at 6347, #43394).
        let takesDefault = moved && session.workspaceExplicit != true && session.worktreePath == nil
        if moved { session.branch = base; session.worktreePath = nil }
        if takesDefault { session.envMode = nil; session.startFromOrigin = nil }
        Self.retarget(&session, to: project)
        sessions[key] = session
        // The machine the draft is already on keeps its model (useDraftEnvironmentRouting.ts at 6347, #44945).
        if moved { pickers.store.seedNewDraft(session.draftId, carry: (nil, nil), carriedFromSameDraft: true, projectDefault: nil, alreadyOpen: true) }
        target = .draft(session)
        if takesDefault { loadSettingsWorkspaceDefault(project, session: session) }
        if let base { confirmWorktreeBase(base, draftId: session.draftId, project: project) }
        scheduleSave()
        refresh()
        syncSidebarDrafts()
        onTargetChange?()
    }

    /// The hero's project menu (DraftHeroHeadline.tsx:236-310): one radio row per project group, the open
    /// one first and checked, each with the machine badge while projects span environments. Picking a group
    /// opens its draft on the member in the current draft's environment, else its representative
    /// (`buildSidebarProjectPickerEntries`, sidebarProjectGrouping.ts:136-176).
    // ponytail: no "No project" or "Add project" rows; add them with scratch threads and Add Project
    private func pickProject(from anchor: NSView) {
        guard let snapshot = sidebar?.snapshot, case .draft(let current) = target else { return }
        if ThemeRuntime.isDither(dark: anchor.effectiveAppearance.isDark) { return pickProjectDither(from: anchor, snapshot: snapshot, current: current) }
        let envs = sidebarEnvironments
        let currentId = ProjectId(current.projectId)
        // The command palette's order, manual order included (`useSortedProjectGroups`, DraftHeroHeadline.tsx:96 at 4928, #29846).
        let groups = SidebarProjectOrder.pickerGroups(snapshot, primaryId: envs.primaryId, current: currentId)
        let active = groups.first { $0.memberProjectIds.contains(currentId) }
        // `onValueChange` (DraftHeroHeadline.tsx:282-295 in 2994): "Add project" opens the add flow, the current
        // project does nothing, another opens its draft.
        let actions = sidebar?.actions
        DraftHeroView.showProjectPicker(groups: groups, selectedKey: active?.key, environments: envs, from: anchor,
                                        canPin: { actions?.canPinProject($0) ?? false },
                                        onTogglePin: { actions?.setProjectPinned($0, $1) }) { [weak self] key in
            guard let self else { return }
            guard let key else { self.onAddProject?(current.draftId); return }
            guard key != active?.key, let group = groups.first(where: { $0.key == key }) else { return }
            self.openPickedGroup(group, key: key, currentEnvironment: currentId.environmentId)
        }
    }

    /// Dither's project popover (Capy's): the projects without the scratch one, "No project" (the scratch draft,
    /// `startScratchThread`), "New project" (Add project) and "Manage projects" (Settings, Projects).
    private func pickProjectDither(from anchor: NSView, snapshot: ShellSnapshot, current: DraftSession) {
        let envs = sidebarEnvironments
        let currentId = ProjectId(current.projectId)
        let groups = SidebarModel.buildProjectGroups(snapshot.projects, preferredEnvironmentId: envs.primaryId)
            .filter { !isScratch($0.representative) }
        let scratch = snapshot.projects.first { $0.id == currentId }.map(isScratch) ?? false
        let scratchEnv = scratchEnvironment?()
        let active = groups.first { $0.memberProjectIds.contains(currentId) }
        DitherProjectPopoverView.show(groups: groups, selectedKey: active?.key, noProjectMachine: scratchEnv.map { envs.labels[$0] ?? "This device" },
                                      isScratch: scratch, from: anchor) { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .project(let key):
                guard key != active?.key || scratch, let group = groups.first(where: { $0.key == key }) else { return }
                self.openPickedGroup(group, key: key, currentEnvironment: currentId.environmentId)
            case .noProject:
                if !scratch, let scratchEnv { self.onStartWithoutProject?(scratchEnv) }
            case .newProject: self.onAddProject?(current.draftId)
            case .manageProjects: self.onManageProjects?()
            }
        }
    }

    /// `selectProject` (DraftHeroHeadline.tsx:211-247 in 2994, 38571328a): an empty draft opens the project's own
    /// draft; one with content moves there and keeps its prompt.
    private func openPickedGroup(_ group: SidebarModel.ProjectGroup, key: String, currentEnvironment: String?) {
        let project = group.members.first { $0.id.environmentId == currentEnvironment } ?? group.representative
        guard case .draft(let open) = target, hasUserContent(open, prompt: composer.text) else { return showDraft(project) }
        let r = DraftProjectMove.move(open, to: project.id, key: key, in: sessions) {
            self.hasUserContent($0, prompt: self.prompts[$0.draftId] ?? "")
        }
        sessions = r.sessions
        showDraft(project, stored: r.moved)
    }

    /// "or start without a project" (DraftHeroHeadline.tsx:189-203 at 4928): the scratch project becomes this draft's
    /// project, keeping what was typed, unless the user moved to another draft meanwhile.
    // ponytail: T3 then focuses the project trigger; the hero's picker takes no focus here, so the composer keeps it
    private func startDraftWithoutProject() {
        guard case .draft(let original) = target, let env = scratchEnvironment?(), let open = openScratchProject else { return }
        Task { [weak self] in
            guard let project = await open(env), let self, case .draft(let current) = self.target, current.draftId == original.draftId,
                  let group = SidebarModel.buildProjectGroups([project]).first else { return }
            self.openPickedGroup(group, key: group.key, currentEnvironment: env)
        }
    }

    /// `moveDraftToAddedProject` (CommandPalette.tsx at 5258, #42889, lib/moveDraftToProject.ts): after Add project from
    /// a draft's picker, a draft the user wrote in moves to the added project. False for an empty or gone draft, which
    /// leaves the caller to open the project's own draft.
    // ponytail: a just-created project may not be in the shell yet, so the draft keys by its project id until it is;
    // T3 waits up to 3 s for the project record
    func moveDraft(_ draftId: String, toAdded project: ProjectShell) -> Bool {
        flushPrompt()
        guard let draft = sessions.values.first(where: { $0.draftId == draftId }),
              hasUserContent(draft, prompt: prompts[draftId] ?? "") else { return false }
        let key = group(of: project.id)?.key ?? project.id.rawValue
        let r = DraftProjectMove.move(draft, to: project.id, key: key, in: sessions) {
            self.hasUserContent($0, prompt: self.prompts[$0.draftId] ?? "")
        }
        sessions = r.sessions
        showDraft(project, stored: r.moved)
        return true
    }

    /// Puts `text` in a thread's saved draft before its composer shows it (a side chat opened from a selection).
    func seedPrompt(_ threadKey: String, _ text: String) {
        prompts[threadKey] = text
        scheduleSave()
    }

    private func hasUserContent(_ session: DraftSession, prompt: String) -> Bool {
        DraftProjectMove.hasUserContent(prompt: prompt, attachmentCount: draftAttachments[session.draftId]?.count ?? 0)
    }

    // MARK: Prompts

    private func loadPrompt() {
        attachmentsTargetChanged()
        composer.resetPromptHistory()
        // A queued edit is its own text, so it keeps no draft's undo history.
        composer.showDraft(queuedEdit?.text ?? draftKey.flatMap { prompts[$0] } ?? "", key: queuedEdit == nil ? draftKey : nil)
        pickers.prompt = composer.text
        loadComposerPeerLinks()
        refresh()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusesOnLoad, !SidebarRenameFocus.isActive(in: self.composer.window) else { return }
            self.composer.focus()
        }
    }
    /// A thread's composer takes the keyboard as it loads. Off for an agent's thread over its workflow run, where the
    /// viewer has it, so Esc goes back (6316 WorkflowInbox.tsx:519-530).
    var focusesOnLoad = true

    /// `/side` and `/btw` start a side chat with the rest as its message, ahead of an open question or a plan follow-up
    /// (useComposerSend.ts:436-680 at 4928). True when the text was handled here. The draft's attachments, chips
    /// and reply go with it once their uploads are ready (:580-690); only an answer refuses them, since its files
    /// live in the question's draft (:595-612).
    private func sendSideChat(_ prompt: String, text: String, mode: ComposerLogic.SendMode) -> Bool {
        guard let onSideChat else { return false }
        if queuedEdit != nil {
            // A queued message stays in its thread, so saving `/side` would send it to main (:790-797).
            toast(.warning, "Side chat not started", "A queued message can't move to a side chat. Remove /side or /btw to save it.")
            return true
        }
        if let reason = sideChatDisabledReason?() {
            toast(.warning, "Side chat not started", reason)
            return true
        }
        let key = draftKey
        let attachments = currentAttachments
        let reply = replyAvailable ? key.flatMap { replyTargets[$0] } : nil
        let records = contextRecords(for: prompt)
        if questionRequestId != nil, !attachments.isEmpty || reply != nil || !ComposerContext.referencedIds(prompt).isEmpty {
            toast(.warning, "Side chat not started", "Remove the attachments and context, then send it again.")
            return true
        }
        // Uploads finish first, as a plain send's do: the send comes back here once they are ready.
        if let key, !attachments.isEmpty {
            let failed = ComposerAttachmentRules.retryableFailures(attachments)
            if !failed.isEmpty {
                sendAfterRetry[key] = (text, mode, false)
                for a in failed { retryAttachment(a.id) }
                return true
            }
            if let reason = ComposerAttachmentRules.sendBlockReason(attachments, redirectsApproval: false) {
                threadErrors.set(key, reason)
                refresh()
                return true
            }
            if ComposerAttachmentRules.uploadBlockReason(attachments) != nil {
                sendAfterRetry[key] = (text, mode, false)
                refresh()
                return true
            }
        }
        var messageText = prompt
        var context = ComposerContext.referencedIds(prompt).compactMap { records[$0] }
        if let reply, let id = reply["contextId"]?.stringValue {
            messageText = ComposerReply.prompt(messageText, replyingTo: reply)
            context.insert(reply, at: 0)
            menuState.records[id] = reply
        }
        context += attachments.compactMap(\.contextRecord)
        let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        let message: SideChatMessage? = trimmed.isEmpty && attachments.isEmpty ? nil : SideChatMessage(
            text: trimmed.isEmpty ? ComposerAttachmentRules.attachmentOnlyPrompt : trimmed,
            attachments: attachments.compactMap(\.chatAttachment),
            context: context.isEmpty ? nil : .object(["version": .number(1), "records": .array(context)]))
        // Cleared at send like a regular message, so nothing in it changes mid-start; a failed start puts it back.
        if let key {
            draftAttachments[key] = nil
            if replyTargets.removeValue(forKey: key) != nil { updateReplyBanner() }
        }
        composer.text = ""
        remember("")
        // The text may already be empty, so redraw the attachment chips here (useComposerSend.ts:631-636).
        refresh()
        Task { [weak self] in
            let started = await onSideChat(message)
            guard let self else { return }
            if started {
                sentSnapShots(attachments)
                return
            }
            // A start that failed gives the draft back, unless something new was typed meanwhile.
            guard draftKey == key, composer.text.isEmpty else { return }
            composer.text = text
            remember(text)
            restoreAttachments(attachments, key: key)
            if let key, let reply { replyTargets[key] = reply; updateReplyBanner() }
        }
        return true
    }

    private func remember(_ text: String) {
        // An open question: the editor is its custom answer, not the prompt.
        if questionRequestId != nil {
            if let question = panel.lazyQuestionPanel.loaded, text != question.customAnswer { question.setCustomAnswer(text) }
            return
        }
        pickers.prompt = text
        // An open queued edit keeps its text out of the thread's prompt.
        if let edit = queuedEdit {
            queuedEdits.update(edit.threadId, text: text)
            // Deleting a queued file's last chip removes it, an undo brings it back. Parsed only when chips are bound.
            let staged = draftAttachments[edit.pickerKey]
            pruneUnreferencedFiles(text, key: edit.pickerKey)
            let reconciled = edit.hasBoundChips && queuedEdits.reconcile(edit.threadId, referenced: Set(ComposerContext.referencedIds(text)))
            if reconciled || staged != draftAttachments[edit.pickerKey] { refresh() }
            return
        }
        guard let key = draftKey else { return }
        // Editing the draft cancels a held send (`composerDraftContentChanged`, preparingComposerImages.ts:195-205 at 5258).
        if !joiningPreparedImages, sendAfterPreparing[key] != nil { cancelHeldSend(key) }
        let attachments = currentAttachments
        pruneUnreferencedFiles(text, key: key)
        if panel.stashMenuOpen { setStashMenu(false) }
        prompts[key] = text.isEmpty ? nil : text
        scheduleSave()
        // Removing a file chip changes attachment-dependent send and plan state. Ordinary
        // typing only changes prompt links, menus and the branch notice.
        if attachments != currentAttachments { refresh() } else { refreshes.promptChanged() }
    }


    private func flushPrompt() {
        if let edit = queuedEdit { queuedEdits.update(edit.threadId, text: composer.text); return }
        guard questionRequestId == nil else { return }
        if let key = draftKey { prompts[key] = composer.text.isEmpty ? nil : composer.text }
    }

    /// T3 debounces draft writes by 300ms (COMPOSER_PERSIST_DEBOUNCE_MS).
    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func save() {
        // A side chat's records and drafts are saved with the panel's, from the one copy.
        if let host {
            host.menuState.records.merge(menuState.records) { _, new in new }
            host.save()
            return
        }
        // ponytail: prompts of threads deleted elsewhere stay stored; prune against the shell if it grows
        UserDefaults.standard.set(prompts, forKey: Self.promptsKey)
        UserDefaults.standard.set(try? JSONEncoder().encode(sessions), forKey: Self.sessionsKey)
        let referenced = Set(prompts.values.flatMap { ComposerContext.referencedIds($0) })
        let reviews = menuState.records.filter { referenced.contains($0.key) && $0.value["kind"]?.stringValue == "review-comment" }
        UserDefaults.standard.set(try? JSONEncoder().encode(reviews), forKey: "composer.reviewComments.v1")
        let identities = ComposerContext.persistedIdentityRecords(prompts: Array(prompts.values), records: menuState.records)
        UserDefaults.standard.set(try? JSONEncoder().encode(identities), forKey: "composer.identities.v1")
        UserDefaults.standard.set(try? JSONEncoder().encode(replyTargets), forKey: "composer.replyTo.v1")
        syncSidebarDrafts()
    }

    // MARK: Agent session

    /// `stopThreadSession` for the open thread: one `provider-session.detach` per provider session in its projection.
    func stopSessions(_ thread: ThreadShell) async throws {
        guard target == .thread(thread.id) else { return }
        let sessions = projection?.providerSessions.compactMap { $0["id"]?.stringValue } ?? []
        for payload in ThreadCommands.detachSessions(thread.id.localId, sessionIds: sessions) {
            try await environments.dispatch(thread.id, payload)
        }
    }

    /// "Restart agent session" on the open thread (CommandPalette.tsx:1999-2033): detach every provider
    /// session when the thread has a runtime, toast, then `server.refreshProviders {instanceId, cwd, fresh}`.
    func restartAgentSession(_ thread: ThreadShell, cwd: String?) async throws {
        let id = thread.id
        let runtime = SidebarModel.shellRuntime(thread)
        if runtime != nil { try await stopSessions(thread) }
        // CommandPalette.tsx:1601-1605 at 5258 (#42880): the conversation is kept.
        panel.toasts.show(ToastView(title: "Agent session will restart", message: "Your next message restarts the agent. This conversation is kept.",
                                    kind: .success))
        guard let env = id.environmentId, let cwd else { return }
        let instance = runtime != nil ? thread.providerInstanceId.rawValue : thread.modelSelection.instanceId.rawValue
        let basis = serverConfigs[env]?.providers.first { $0.instanceId.rawValue == instance }
        let reply = try await environments.request(env, "server.refreshProviders",
                                                   workspaceRefreshInput(env: env, instance: instance, cwd: cwd, fresh: true))
        if let providers = try? reply["providers"]?.decode(as: [ServerProvider].self) {
            applyWorkspaceReply(providers, env: env, instance: instance, cwd: cwd, fresh: true, basis: basis)
        }
    }

    // MARK: Stream

    /// Every thread store update for the open thread.
    /// A streaming update that only grew an answer's or reasoning text: keeps the projection
    /// current and refreshes an open find, without the pickers, queue and request passes.
    func projectionTextChanged(_ projection: ThreadProjection?, threadId: ThreadId) {
        guard target == .thread(threadId) else { return }
        self.projection = projection
        if panel.findOpen, !panel.findBar.input.text.isEmpty {
            threadFindRefreshPending = true
            scheduleThreadFindRefresh()
        }
    }

    func projectionChanged(_ projection: ThreadProjection?, threadId: ThreadId) {
        guard target == .thread(threadId) else { return }
        self.projection = projection
        if panel.findOpen, !panel.findBar.input.text.isEmpty {
            threadFindRefreshPending = true
            scheduleThreadFindRefresh()
        }
        requests = projection.map(PendingRequests.derive) ?? PendingRequests()
        // A pending approval or question settles the local send (ChatView.logic.ts:1236-1238).
        if !requests.isEmpty { pendingMessageId = nil }
        // Only while something waits for confirmation: a long thread has thousands of messages.
        if !optimistic.isEmpty || pendingMessageId != nil {
            let confirmed = TimelineEntries.acknowledgedUserMessageIds(projection)
            optimistic.removeAll { confirmed.contains($0.id) }
            if let id = pendingMessageId, confirmed.contains(id) { pendingMessageId = nil }
        }
        // Resume is done once a run is active again.
        if resuming, let projection, ComposerLogic.RunState(runs: projection.runs).canInterrupt { resuming = false }
        if let projection { settleQueuedEdit(threadId, runs: Set(projection.runs.filter { $0.status == .queued }.map(\.id))) }
        refresh()
    }

    private func refresh() { refreshes.refresh() }

    private func refreshPromptState() {
        panel.lazyDiffPanel.set(\.reviewComments, contextRecords(for: composer.text).values.filter { $0["kind"]?.stringValue == "review-comment" }.sorted { ($0["contextId"]?.stringValue ?? "") < ($1["contextId"]?.stringValue ?? "") })
        if panel.menus.isOpen { panel.menus.reload() }
        let content = hasUserContent
        if refreshedHasUserContent != content {
            refreshedHasUserContent = content
            onRefresh?()
        }
    }

    private func refreshThreadState() {
        syncDictation()
        panel.model.commandOutputEnabled = targetEnvironmentId.flatMap { serverConfigs[$0] }?.capabilities.contains("commandOutputStreaming") == true
        panel.model.inlineSkills = menuProvider?.skills(cwd: menuCwd) ?? []
        composer.attachOffersFolder = canPickFolder && !ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark)
        restoreThreadFindForRoute()

        syncWorktreeSetup()
        panel.tasksView.steps = ThreadTaskStep.derive(projection)
        contextWindow = ThreadContextWindowUsage.derive(projection)
        refreshDetailsUsage()
        composer.contextWindowMeter.usage = meterEnabled ? contextWindow : nil
        composer.needsLayout = true
        let runs = projection?.runs ?? []
        var runState = ComposerLogic.RunState(runs: runs)
        // The server refuses a continuation while a request is pending (threadExecution.ts `canResumeThread` at 4928).
        runState.requestPending = projection?.runtimeRequests.contains { $0.status == "pending" } ?? false
        if let thread = shellThread, thread.status == .failed, thread.lastErrorClass == .usageLimit {
            runState.resumableRunId = thread.latestRunId
        }
        // 5258 `deriveResumableRunId` (threadExecution.ts:436-444): a session without native resume can only resend
        // a message the provider never received.
        if let id = runState.resumableRunId, let projection, RunStartup.resumeUnavailable(id, in: projection) {
            runState.resumableRunId = nil
        }
        composer.isCompacting = ComposerLogic.QueueState.sessionCannotSteer(projection) || ComposerLogic.compactionBlocksSteering(projection, compactCommandActive: projection.map {
            let state = TimelineRunState(projection: $0)
            return state.isWorking && TimelineRunState.compactRequestActive($0, latestRun: state.latestRun)
        } ?? false)
        composer.runState = runState
        composer.isDraftRoute = panel.isDraft
        // A rewind is no busy spinner in T3: the arrow stays, disabled with "Rewinding conversation".
        composer.isBusy = pendingMessageId != nil || resuming || draftKey.map { fanoutInFlight.contains($0) } == true
        updatePickers()
        var placeholder = ComposerLogic.PlaceholderInput()
        placeholder.noProvider = pickers.controlsView.unavailableTitle != nil
        // T3's `phase === "disconnected"` means the thread has no runtime (`derivePhase(activeRuntime)`,
        // session-logic.ts:1069-1078), not a lost connection: drafts and unstarted threads get it.
        // ponytail: ignores the PR-watch background work that also creates a runtime; add it with PR watches
        placeholder.disconnected = !ComposerLogic.QueueState.hasStartedSession(projection)
        placeholder.approvalPending = requests.activeApproval != nil
        placeholder.approvalFeedback = requests.activeApproval?.supportsFeedback == true
        // A send declines the shown approvals, so it steers the waiting turn instead of queueing behind it
        // (`followUpBehavior`, ChatComposer.tsx:2286-2292).
        composer.steerByDefault = followUpSteers || !requests.approvals.isEmpty
        composer.placeholderInput = placeholder
        updatePromptSuggestion()
        updateRequests()
        syncSendBlock()
        syncAttachmentViews()
        composer.editingQueued = queuedEdit != nil
        panel.model.startingInstanceId = pickers.current.modelSelection?.instanceId.rawValue
        panel.model.optimisticMessages = optimistic
        panel.queue.state = target == nil || panel.isDraft ? ComposerLogic.QueueState()
            : ComposerLogic.QueueState(projection: projection, optimistic: optimistic,
                                       canStartQueuedRun: targetEnvironmentId.flatMap { capabilities[$0]?.queuedRunStart } ?? false,
                                       canSkipCompaction: (targetEnvironmentId.flatMap { capabilities[$0]?.compactionSteer } ?? false)
                                        && !ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark)
                                       )
        var queuedSenderTitles: [String: String] = [:]
        for item in panel.queue.state.items {
            if let sender = item.message?.senderThreadId, let title = panel.model.linkedThread?(ThreadId(sender))?.title {
                queuedSenderTitles[sender] = title
            }
        }
        panel.queue.senderThreadTitles = queuedSenderTitles
        panel.queue.scheduledTaskTitles = panel.model.scheduledTaskTitles
        panel.queue.editingRunId = queuedEdit?.runId
        panel.queue.editBlockedReason = ComposerLogic.queuedEditBlockedReason(openQuestionCount: requests.userInputs.count)
        panel.queue.isBusy = queueBusy
        let plan = ThreadPlanFollowUp.activePlan(projection)
        let showPlan = pickers.current.interactionMode == .plan && plan != nil && requests.isEmpty && currentAttachments.isEmpty && !composer.isBusy
        composer.planFollowUp = showPlan
        updateCompaction(showPlan: showPlan)
        panel.showsPlanFollowUp = showPlan
        if let markdown = plan?.markdown, showPlan {
            let title = markdown.components(separatedBy: .newlines).first(where: { $0.hasPrefix("# ") }).map { String($0.dropFirst(2)) }
            panel.planFollowUpBanner.apply(.init(variant: .neutral, icon: .listTodo, title: "Plan ready", description: title))
        }
        updateThreadBanners()
        updateRunOn()
        refreshWorkspaceSnapshot()
        composer.threadTitle = shellThread?.title
        let banner = draftKey.flatMap { threadErrors.visible($0, shell: shellThread) }
        if banner != panel.errorBanner.banner {
            panel.errorBanner.banner = banner
            panel.needsLayout = true
        }
        // The provider status banner (ChatView.tsx:4206-4221): the composer's provider instance; a
        // dismissal holds until the status key changes, and a cleared key forgets it.
        let provider = targetEnvironmentId.flatMap { config($0) }?.providers.first { $0.instanceId == pickers.current.instanceId }
        let providerKey = ProviderStatusBannerLogic.key(provider)
        if providerKey == nil { dismissedProviderBannerKey = nil }
        let providerBanner = ProviderStatusBannerLogic.banner(provider, dismissedKey: dismissedProviderBannerKey)
        if providerBanner != panel.providerBanner.banner {
            panel.providerBanner.banner = providerBanner
            panel.providerBanner.onDismiss = { [weak self] in
                self?.dismissedProviderBannerKey = providerKey
                self?.refresh()
            }
            panel.providerBanner.setup.action = { [weak self] in self?.openProviderSetup?() }
            // Refresh probes that instance again (ProviderStatusBanner.tsx at 4928, #24861).
            let refreshEnv = targetEnvironmentId, instance = provider?.instanceId
            panel.providerBanner.refresh.action = { [weak self] in
                guard let self, let refreshEnv, let instance, let supervisor = self.environments.session(refreshEnv)?.supervisor,
                      self.environments.canOperate(refreshEnv), !self.panel.providerBanner.refreshing else { return }
                self.panel.providerBanner.refreshing = true
                Task { [weak self] in
                    _ = try? await supervisor.request("server.refreshProviders", payload: .object([
                        "instanceId": .string(instance.rawValue), "refreshModels": .bool(true)]))
                    self?.panel.providerBanner.refreshing = false
                }
            }
            panel.needsLayout = true
        }
        panel.updateComposerShown()
        refreshedHasUserContent = hasUserContent
        onRefresh?()
    }

    // MARK: Requests

    /// The top drawer (ChatComposer.tsx:6727-6781): the oldest approval, else the oldest question.
    private func updateRequests() {
        guard case .thread(let threadId) = target else {
            leaveQuestion()
            panel.drawer = .none
            composer.pending = .none
            return
        }
        panel.model.respondingApprovalRequestIds = responding
        panel.model.canOperateThread = environments.canOperate(threadId.environmentId)
        panel.model.canRememberApproval = threadId.environmentId.flatMap { environments.authSession($0) }?.grants(AuthScopes.settingsWrite) ?? false
        panel.model.canSignInMcp = threadId.environmentId.flatMap { environments.authSession($0) }.map { $0.grants(AuthScopes.providersManage) } ?? true
        // 6316 McpSignInAction.tsx:44-52 and McpSignInCard.tsx:44-52: Turn off and Don't ask again read the settings.
        panel.model.mcpEnvironment = threadId.environmentId
        panel.model.mcpSettings = threadId.environmentId.flatMap { config($0)?.settings.raw.objectValue }
        panel.model.canWriteMcpSettings = panel.model.canRememberApproval
        if let input = requests.activeUserInput {
            let question = panel.questionPanel
            question.markdownCwd = menuCwd
            question.configure(input, threadId: threadId.localId)
            question.isResponding = responding.contains(input.requestId)
            if questionRequestId == nil {
                // The editor becomes the answer field; an open queued edit closes first.
                if queuedEdit != nil { endEdit() }
                onEditorTaken?()
                flushPrompt()
            }
            questionRequestId = input.requestId
            panel.drawer = .question
            syncQuestion()
        } else {
            leaveQuestion()
            panel.drawer = .none
            composer.pending = requests.approvals.isEmpty ? .none : .approval
        }
    }

    /// The question closed: the thread's prompt comes back to the editor.
    private func leaveQuestion() {
        guard let requestId = questionRequestId else { return }
        // A question that closed unanswered (Stop, a timeout) never sent what was typed (#23617).
        if let status = projection?.runtimeRequests.first(where: { $0.id == requestId })?.status, status == "cancelled" || status == "expired",
           let session = panel.lazyQuestionPanel.loaded?.session, session.request.requestId == requestId, let key = draftKey {
            let next = UserInputAnswers.returningUnsent(prompts[key] ?? "", questions: session.request.questions, drafts: session.drafts)
            prompts[key] = next.isEmpty ? nil : next
            scheduleSave()
        }
        questionRequestId = nil
        composer.fileRows = []
        composer.text = queuedEdit?.text ?? draftKey.flatMap { prompts[$0] } ?? ""
        pickers.prompt = composer.text
    }

    /// The question card changed (pick, typing, next, previous): the editor, placeholder and
    /// footer follow its active question.
    private func syncQuestion() {
        guard questionRequestId != nil, panel.lazyQuestionPanel.loaded?.session != nil else { return }
        // Files first: their state feeds the session that the footer reads below.
        syncQuestionFiles()
        guard let session = panel.lazyQuestionPanel.loaded?.session else { return }
        let question = panel.questionPanel
        if composer.text != question.customAnswer { composer.text = question.customAnswer }
        var placeholder = composer.placeholderInput
        placeholder.questionChoiceOnly = !question.editorEnabled
        composer.placeholderInput = placeholder
        let responding = question.isResponding
        let footer = ComposerView.QuestionFooter(
            label: session.primaryLabel(compact: false, responding: responding),
            compactLabel: session.primaryLabel(compact: true, responding: responding),
            enabled: session.canPressPrimary && !responding && shell != nil,
            showsPrevious: session.showsPrevious, responding: responding,
            showsAttach: question.editorEnabled && supportsQuestionAttachments && fileUploadLimit != nil)
        composer.pending = .question(footer)
        question.actions = footer
        panel.needsLayout = true
    }

    /// An option pick replaced typed text: it goes to the end of the thread's prompt (ChatView.tsx:10253-10270).
    private func carryDisplaced(_ text: String) {
        guard let key = draftKey else { return }
        let current = prompts[key] ?? ""
        let next = UserInputAnswers.carryDisplaced(current, text)
        prompts[key] = next.isEmpty ? nil : next
        scheduleSave()
        // #24331 (usePendingThreadRequests.ts at 4928): the moved text is out of sight until the question is answered.
        if next != current { toast(.info, "Your typed text was set aside", "It will be back in the composer once the question is answered.") }
    }

    /// `runtime-request.respond` or `thread.user-input.dismiss` (ChatView.tsx:10114-10230). The
    /// actions stay disabled until the call returns; the request leaves the composer when the
    /// stream marks it resolved, not on the reply.
    /// `done` gets whether the server accepted the answer.
    private func respond(_ payload: JSONValue, failure: @escaping (String?) -> ComposerFeedback.Failure,
                         done: (@MainActor (Bool) -> Void)? = nil) {
        guard let shell, case .string(let requestId)? = payload["requestId"], !responding.contains(requestId) else { done?(false); return }
        let key = draftKey
        responding.insert(requestId)
        refresh()
        let supervisor = shell.supervisor
        Task { [weak self] in
            var accepted = false
            do { _ = try await supervisor.request("orchestration.dispatchCommand", payload: payload); accepted = true } catch {
                if let rpc = error as? RPCClientError, rpc.isTransport {} else {
                    self?.report(failure(Self.message(error)), key: key)
                }
            }
            self?.responding.remove(requestId)
            self?.refresh()
            done?(accepted)
        }
    }

    /// `declinePendingApprovals` (threadRequests.ts:18-29): declines every approval a redirect replaces, in turn.
    /// One the provider can no longer answer is skipped; one that is gone or refused stops it.
    private func declineApprovals(_ approvals: [PendingApproval], threadId: ThreadId) async -> Bool {
        for approval in approvals where approval.canRespond {
            // `onRespondToApproval` answers only a live request still pending (usePendingThreadRequests.ts:304-310):
            // the agent may have resolved it while the send got here.
            guard requests.approvals.contains(where: { $0.requestId == approval.requestId && $0.canRespond }) else { return false }
            let payload = RuntimeRequestCommands.respond(threadId: threadId.localId, requestId: approval.requestId, decision: .decline)
            let accepted = await withCheckedContinuation { continuation in
                respond(payload, failure: ComposerFeedback.Failure.approval) { continuation.resume(returning: $0) }
            }
            if !accepted { return false }
        }
        return true
    }

    /// The pickers follow the draft key, the server config and the open thread.
    /// The new-thread strip's access chip. A model pick changes it too: a Codex draft is never Unrestricted.
    private func updateStripPermissions() {
        let unrestricted = pickers.isUnrestricted
        let mode = unrestricted ? ComposerPickers.unrestrictedMode
            : ComposerPickers.modes[pickers.current.runtimeMode] ?? ComposerPickers.modes[.fullAccess]!
        let strip = panel.contextStrip
        strip.permissions.text = mode.label
        strip.permissions.glyphs = [pickers.current.runtimeMode == .fullAccess && !unrestricted ? ComposerPickers.fullAccessGlyph : mode.icon.definition]
    }

    private func updatePickers() {
        dropUsageLimitsIfStale(instance: pickers.current.instanceId?.rawValue)
        let snapshot = sidebar?.snapshot
        let thread = shellThread
        let projectId: ProjectId? = switch target {
        case .draft(let s): ProjectId(s.projectId)
        case .thread: thread?.projectId
        case nil: nil
        }
        let project = snapshot?.projects.first { $0.id == projectId }
        var context = ComposerSelectionContext(
            catalog: ProviderCatalog(serverConfig.providers.map { $0.resolved(cwd: menuCwd) }, settings: ServerSettingsValues(serverConfig.settings.raw),
                                     projectId: projectId?.localId.rawValue),
            thread: thread, projectDefaultModel: project.flatMap(visibleProjectDefault),
            serverDefaults: serverConfig.settings,
            hasStartedSession: ComposerLogic.QueueState.hasStartedSession(projection),
            supportsProviderHandoff: thread == nil || ComposerLogic.QueueState.supportsProviderHandoff(projection))
        context.policy = serverConfig.policy
        // Shift-click fan-out: a new thread on a server that bootstraps worktrees (ChatView.tsx:11584-11587).
        if case .draft = target { pickers.supportsMultipleModels = serverConfig.capabilities.contains("requiredWorktreeBootstrap") } else { pickers.supportsMultipleModels = false }
        let strip = panel.contextStrip
        let modern = !ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark)
        strip.showsPermissions = modern && thread == nil
        // Redesign's strip never holds Permissions, so the composer keeps its chip there.
        pickers.permissionsShownInStrip = thread == nil && panel.showsContextStrip && strip.showsPermissions
        pickers.workspaceModelsScanning = workspaceSkillsScanning
        // A queued edit picks its own model, apart from the thread's (`queuedRunEditDraftId`, useQueuedRunEdit.ts at 5258).
        pickers.update(draftKey: queuedEdit?.pickerKey ?? draftKey ?? "", context: context)
        updateStripPermissions()
        panel.hero.offersScratch = scratchEnvironment?() != nil
        strip.permissions.action = { [weak self, weak strip] in if let strip { self?.pickers.openPermissions(from: strip.permissions) } }
        panel.model.providers = serverConfig.providers
        onModelChange?()
        // No enabled provider (ChatComposer.tsx:2140-2153): sending stays blocked, and once the catalog
        // is known one button replaces the cluster (:5473-5487). It opens setup for the requested
        // instance, else (on an unstarted thread) for the first instance that can install or sign in.
        noProviderAvailable = target != nil && pickers.current.entry == nil && pickers.currentMultiple == nil
        let catalogKnown = targetEnvironmentId.map { serverConfigs[$0] != nil } == true
        let requested = [draftKey.flatMap { pickers.store.drafts[$0]?.activeInstance }, thread?.providerInstanceId,
                         thread?.modelSelection.instanceId, project.flatMap(visibleProjectDefault)?.instanceId].compactMap { $0 }.first
        let canSetUp = requested != nil || (!context.hasStartedSession && serverConfig.providers.contains(where: ProviderStatusBannerLogic.hasSetup))
        let controls = pickers.controlsView
        controls.unavailableTitle = noProviderAvailable && catalogKnown ? (canSetUp ? "Open provider settings" : "No provider available") : nil
        controls.unavailable.isEnabled = canSetUp
        if controls.unavailable.action == nil { controls.unavailable.action = { [weak self] in self?.openProviderSetup?() } }
        var placeholder = composer.placeholderInput
        placeholder.noProvider = controls.unavailableTitle != nil
        composer.placeholderInput = placeholder
        // A new label (config arrived, thread switched) changes the controls' width.
        composer.needsLayout = true
    }

    /// A worktree command approval is being read or asked for this composer's send (`sendInFlightRef`).
    private var layoutApprovalInFlight = false

    /// `ensureWorktreeLayoutApproved` (worktreeLayoutApproval.ts at 5258, #42386). The server refuses unapproved
    /// commands either way, so a read that fails lets the send go on to that answer.
    private func ensureWorktreeLayoutApproved(projectId: String, projectTitle: String) async -> WorktreeLayoutApprovalView.Outcome {
        let scoped = ProjectId(projectId)
        guard let env = scoped.environmentId, let session = environments.session(env) else { return .proceed }
        let auth = environments.authSession(env)
        if let auth, !auth.grants(AuthScopes.filesystemRead) { return .proceed }
        let project = WorkspaceRPC.project(ProjectId(EnvironmentScope.localId(of: projectId)))
        guard let read = try? await session.supervisor.request(WorkspaceRPC.layoutCommands, payload: project),
              let all = try? (read["commands"] ?? .array([])).decode(as: [WorktreeLayoutCommand].self) else { return .proceed }
        let commands = all.filter { !$0.approved }
        guard !commands.isEmpty else { return .proceed }
        // An approval would change nothing; the server's refusal names the policy (worktreeLayoutApproval.ts:103-107).
        if serverConfigs[env]?.policy.denial(.worktreeLayoutCommands) != nil { return .proceed }
        if let auth, !auth.grants(AuthScopes.terminalOperate) { return .blocked(WorktreeLayoutApprovalView.cannotApproveMessage) }
        guard let window = panel.window else { return .cancelled }
        let approved = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            WorktreeLayoutApprovalView.present(projectTitle: projectTitle, commands: commands, in: window) { done.resume(returning: $0) }
        }
        guard approved else { return .cancelled }
        let input = WorkspaceRPC.approveInput(projectId: ProjectId(EnvironmentScope.localId(of: projectId)),
                                              approvals: commands.map { (kind: $0.kind, command: Optional($0.command)) })
        do {
            _ = try await session.supervisor.request(WorkspaceRPC.approveLayoutCommands, payload: input)
            return .proceed
        } catch {
            return .blocked(Self.message(error) ?? "Could not approve the worktree layout command.")
        }
    }

    /// `noProviderAvailable`, the catalog still loading included: the send button is blocked.
    private var noProviderAvailable = false

    // MARK: Commands

    /// Read on every refresh of the open thread, so by index (`[ThreadShell].thread(_:)`).
    private var shellThread: ThreadShell? {
        guard case .thread(let id) = target else { return nil }
        return sidebar?.snapshot?.threads.thread(id)
    }

    /// `background`: a draft starts in the background behind a fresh draft (`beginBackgroundDraftSubmission`,
    /// ChatView.tsx:9905-10032); a thread sends and then opens a new thread in its project.
    /// `redirecting`: the pending approvals were just declined for this send, which now goes.
    /// `layoutApproved`: the project's worktree commands were just checked or approved for this send.
    private func send(_ text: String, mode: ComposerLogic.SendMode, background: Bool = false, redirecting: Bool = false, compactConfirmed: Bool = false,
                      layoutApproved: Bool = false) {
        guard !threadRewindBusy, !declineInFlight else { return }
        let sentText = text
        // A `:skill` read still running would leave its instructions out (pendingDraftWork.ts:77-89 at 6316).
        if let key = attachmentKey, skillReads.contains(key) {
            toast(.info, "Still inserting skill instructions into this message.", "Send again once they appear in the draft.")
            return
        }
        // A send now would leave a still-compressing image out of the turn, so it waits and goes once they finish
        // (#37547, ChatComposer.tsx `useSubmitAfterPreparingImages` at 4928).
        if let key = draftKey, (preparingImages[key] ?? 0) > 0 {
            sendAfterPreparing[key] = (mode, background, pickers.heldSendSelection)
            updateHeldSend()
            return
        }
        if case .thread = target, let prompt = SideChats.parseCommand(text), sendSideChat(prompt, text: text, mode: mode) { return }
        // A pull request checkout running for this draft: the send goes once the draft has the checkout's workspace,
        // and a failed or dismissed checkout keeps the prompt unsent (`onSendWithRouting`, useComposerSend.ts:2025-2034
        // at 6316, #43855).
        if case .draft(let draft) = target, let gate = pendingCheckouts[draft.draftId] {
            guard !checkoutSendPending else { return }
            checkoutSendPending = true
            Task { [weak self] in
                let outcome = await gate.wait()
                guard let self else { return }
                self.checkoutSendPending = false
                let sameDraft = self.currentDraft?.draftId == draft.draftId
                switch PullRequestCheckoutHandoff.afterWait(outcome, sameDraft: sameDraft, sameText: sameDraft && self.composer.text == text) {
                case .send: self.send(text, mode: mode, background: background)
                case .reportChanged: self.toast(.error, PullRequestCheckoutHandoff.changedBeforeSend, nil)
                case .keep: break
                }
            }
            return
        }
        if case .draft(let draft) = target, draft.envMode == nil, let task = settingsWorkspaceTask {
            guard !settingsWorkspaceSendPending else { return }
            settingsWorkspaceSendPending = true
            Task { [weak self] in
                await task.value
                guard let self else { return }
                self.settingsWorkspaceSendPending = false
                guard case .draft(let current) = self.target, current.draftId == draft.draftId, current.projectId == draft.projectId else { return }
                self.send(text, mode: mode, background: background)
            }
            return
        }
        // `needsLoadBalancing` (ChatView.tsx:8785-8796).
        if case .draft(let draft) = target, draft.loadBalancedEnvironmentId == nil,
           let group = group(of: ProjectId(draft.projectId)), isAutomatic(draft, machines: runOnTargets(group).count) {
            if loadBalanceTask != nil {
                toast(.warning, "Checking machine resources", "Resource checks are still running. You can choose a machine in the composer.")
            } else {
                // ChatView.tsx:4686-4695: attached threads no single machine can read.
                let threads = ComposerContext.referencedIds(text).compactMap { menuState.records[$0] }
                    .filter { $0["kind"]?.stringValue == "thread" }.compactMap { $0["environmentId"]?.stringValue }
                let readable = runOnTargets(group).contains { t in threads.allSatisfy { $0 == t.option.environmentId } }
                toast(.warning, "Choose a machine to continue", !threads.isEmpty && !readable
                      ? "No machine can read every attached thread. Choose a machine in the composer or remove the threads."
                      : "No eligible machine has available resources. Choose a machine in the composer to override.")
            }
            return
        }
        // An automatic draft asks the machines again right before it sends and moves to the best one
        // (`refreshBeforeSend`, useDraftEnvironmentRouting.ts:151-207, and `onSendWithRouting`, useComposerSend.ts at 4928, #35658).
        if !loadBalanceRechecked, !redirecting, case .draft(let draft) = target, draft.loadBalancedEnvironmentId != nil,
           currentAttachments.isEmpty, pendingMessageId == nil, environmentChangeTask == nil,
           let group = group(of: ProjectId(draft.projectId)), isAutomatic(draft, machines: runOnTargets(group).count),
           let selection = pickers.current.modelSelection {
            guard loadBalanceRecheckTask == nil else { return }
            let candidates = loadBalanceCandidates(group, selection: selection)
            let threads = ComposerContext.referencedIds(text).compactMap { menuState.records[$0] }
                .filter { $0["kind"]?.stringValue == "thread" }.compactMap { $0["environmentId"]?.stringValue }
            let typed = composer.text, weights = ClientSettingsStore.shared.current["loadBalancingWeights"]
            loadBalanceRecheckTask = Task { [weak self] in
                guard let self else { return }
                let snapshots = await self.hostSnapshots(candidates.map(\.option.environmentId))
                self.loadBalanceRecheckTask = nil
                // Anything the user changed meanwhile drops this send, as T3's comparisons do.
                guard !Task.isCancelled, case .draft(var current) = self.target, current == draft, self.composer.text == typed,
                      self.currentAttachments.isEmpty, self.pickers.current.modelSelection == selection,
                      ClientSettingsStore.shared.current["loadBalancingWeights"] == weights else { return }
                guard let chosen = ProviderLoadBalanceLogic.choose(snapshots, now: Date().timeIntervalSince1970 * 1000),
                      let project = candidates.first(where: { $0.option.environmentId == chosen })?.project else {
                    let readable = candidates.contains { t in threads.allSatisfy { $0 == t.option.environmentId } }
                    self.toast(.warning, "Choose a machine to continue", !threads.isEmpty && !readable
                               ? "No machine can read every attached thread. Choose a machine in the composer or remove the threads."
                               : "No eligible machine has available resources. Choose a machine in the composer to override.")
                    return
                }
                if chosen != ProjectId(current.projectId).environmentId {
                    // The branch stays; the multi-model pick is keyed by draft id and follows.
                    self.flushPrompt(); Self.retarget(&current, to: project)
                    current.environmentSelection = "auto"; current.loadBalancedEnvironmentId = chosen
                    let key = self.sessions.first { $0.value.draftId == current.draftId }?.key ?? group.key
                    self.sessions[key] = current; self.target = .draft(current)
                    self.scheduleSave(); self.refresh(); self.syncSidebarDrafts(); self.onTargetChange?()
                }
                self.loadBalanceRechecked = true
                defer { self.loadBalanceRechecked = false }
                self.send(text, mode: mode, background: background, redirecting: redirecting, compactConfirmed: compactConfirmed)
            }
            return
        }
        // `activeEnvironmentUnavailable` (ChatView.tsx:8797-8811).
        if !connected, target != nil, pendingMessageId == nil {
            toastEnvironmentUnavailable()
            return
        }
        let identityRecords = contextRecords(for: text)
        let machines = identityRecords.values.filter { $0["kind"]?.stringValue == "environment" }
        let foreignThreads = identityRecords.values.contains { $0["kind"]?.stringValue == "thread" && $0["environmentId"]?.stringValue != targetEnvironmentId }
        if composerOffersLinks, (!machines.isEmpty || foreignThreads), let env = targetEnvironmentId, menuState.peerLinks[env] == nil {
            loadComposerPeerLinks()
            if let loading = menuState.peerLinkTasks[env] {
                let key = draftKey
                Task { [weak self] in
                    await loading.value
                    guard let self, draftKey == key, targetEnvironmentId == env, composer.text == text else { return }
                    send(text, mode: mode, background: background, redirecting: redirecting, compactConfirmed: compactConfirmed)
                }
                return
            }
        }
        if machines.contains(where: { !composerOffersLinks || composerLinkedNames[$0["environmentId"]?.stringValue ?? ""] == nil }) {
            toast(.warning, "Machine is not linked", "Link this machine in Settings or remove it from the message.")
            return
        }
        // ChatView.tsx:4780-4796 (c1377176b1): this machine's agent can't read a thread from another one.
        if let env = targetEnvironmentId,
           let stranded = ComposerContext.threadsOutsideEnvironment(text, records: contextRecords(for: text), environmentId: env, linkedEnvironments: Set(composerLinkedNames.keys)).first {
            let owner = stranded["environmentId"]?.stringValue.flatMap { sidebarEnvironments.labels[$0] } ?? "its machine"
            let title = stranded["title"]?.stringValue ?? ""
            toast(.warning, "Attached thread is on another machine",
                  "This machine's agent can't read \"\(title)\". Remove it, or switch back to \(owner) to send.")
            return
        }
        var text = text
        var implementationPlan: PlanArtifact?
        var planFollowUp = false
        if composer.planFollowUp, let plan = ThreadPlanFollowUp.activePlan(projection), let markdown = plan.markdown, let key = draftKey {
            planFollowUp = true
            let next = ThreadPlanFollowUp.submission(draft: text, markdown: markdown)
            text = next.text
            if next.mode == .default { implementationPlan = plan }
            pickers.store.setInteractionMode(key, next.mode)
            updatePickers()
        }
        guard let shell, pendingMessageId == nil, let target else { return }
        // The reply leads the message, so its card sits above the text it is about (useComposerSend.ts:785-792 at 4928).
        if queuedEdit == nil, case .thread = target, replyAvailable, let key = draftKey, let reply = replyTargets[key],
           let id = reply["contextId"]?.stringValue {
            menuState.records[id] = reply
            text = ComposerReply.prompt(text, replyingTo: reply)
        }
        // A message of several lines keeps its first line's indentation (`trimMessageText`, 6316 ChatView.logic.ts, #49803).
        let trimmed = ComposerLogic.trimMessageText(text)
        // An edit with only attachments left still saves (useQueuedRunEdit.ts:475-481 at 5258).
        if let edit = queuedEdit {
            if !trimmed.isEmpty || !edit.existingAttachments.isEmpty || !(draftAttachments[edit.pickerKey] ?? []).isEmpty {
                saveEdit(edit, text: trimmed, steer: mode == .steer)
            }
            return
        }
        let attachments = currentAttachments
        // Typed in full, `/usage-limits` is answered here from the Limits snapshot; the agent never sees it.
        if attachments.isEmpty, usageLimitsOffered, UsageLimitsLogic.isUsageLimitsCommand(trimmed) {
            if openUsageLimits() { composer.text = ""; remember("") }
            return
        }
        // `/clear` alone arms a fresh session for the next message and empties the composer (useComposerSend.ts at 4928).
        if freshSessionCommandAvailable, attachments.isEmpty, ComposerContext.referencedIds(trimmed).isEmpty,
           ComposerMenus.isClearCommand(trimmed), let key = draftKey {
            armFreshSession(key)
            composer.text = ""
            remember("")
            return
        }
        // The panel closes when the next message goes.
        if !trimmed.isEmpty || !attachments.isEmpty { panel.usageLimitsBanner = nil }
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        // Send retries failed uploads and goes once they finish (ChatView.tsx:6438-6446, 073734c1e9).
        let failed = ComposerAttachmentRules.retryableFailures(attachments)
        if let key = draftKey, !failed.isEmpty {
            // The editor's text as sent, before any plan follow-up wrapping, which the resumed send repeats.
            sendAfterRetry[key] = (sentText, mode, background)
            // `retryAttachmentUpload` (attachmentUploadQueue.ts:556-572) deletes the failed server copy first.
            for a in failed { retryAttachment(a.id) }
            return
        }
        // A long-lived draft can outlive the server's upload sweep, so a send first checks each ready upload
        // (`refreshExpiredAttachmentUploads`, attachmentUploadQueue.ts at 4928, f2c944947d #32910).
        if let key = draftKey {
            let now = Date()
            let unchecked = attachments.filter { a in
                a.status == .ready && a.attachmentId != nil && !unverifiedUploads.contains(a.id)
                    && (sendVerified[a.id].map { now.timeIntervalSince($0) > 60 } ?? true)
            }
            if !unchecked.isEmpty {
                sendAfterRetry[key] = (sentText, mode, background)
                for a in unchecked { verifyUploadBeforeSend(a.id, key: key) }
                return
            }
        }
        // A plain send waits for running uploads and goes once they land (#33092, useComposerSend.ts:838-916 at
        // 4928); an approval redirect needs them first. Interrupted files block.
        guard ComposerAttachmentRules.sendBlockReason(attachments, redirectsApproval: !requests.approvals.isEmpty) == nil else { return }
        // In a thread the message shows as sending and the composer clears at once; the dispatch waits for the
        // uploads (useComposerSend.ts:1061-1062, 1314-1344 at 4928).
        var awaitingUploads = false
        if let key = draftKey, ComposerAttachmentRules.uploadBlockReason(attachments) != nil {
            if case .thread = target, pickers.currentMultiple == nil {
                awaitingUploads = true
            } else {
                // ponytail: a new thread's first send still waits in the composer; echo it too if drafts with big files feel slow
                sendAfterRetry[key] = (sentText, mode, background)
                refresh()
                return
            }
        }
        if let limit = ComposerAttachmentRules.providerLimitError(attachments.map { ($0.kind == .image, $0.sizeBytes) }) {
            if let key = draftKey { threadErrors.set(key, limit) }
            refresh()
            return
        }
        let uploaded = attachments.compactMap(\.chatAttachment)
        // A message with only attachments carries T3's bootstrap text (ChatView.tsx:9282).
        let messageText = trimmed.isEmpty ? ComposerAttachmentRules.attachmentOnlyPrompt : trimmed
        let messageId = MessageId(UUID().uuidString.lowercased())
        let commandId = UUID().uuidString.lowercased()
        let now = T3Timestamp(Date())
        let picks = pickers.current
        let picksKey = draftKey
        guard let selection = picks.modelSelection else {
            report(.noModel, key: picksKey)
            return
        }
        if case .draft(let session) = target {
            guard !fanoutInFlight.contains(session.draftId) else { return }
            // A failed fan-out can leave one model selected and enter the single-send path.
            let retryKey = fanoutRetryKey(session.draftId, selection, text: messageText)
            if let thread = uncertainFanout[retryKey] {
                showFanoutRetry(retryKey, thread: thread, model: selection.model)
                return
            }
        }
        // Models picked on a server that bootstraps worktrees, sent where it can't (ChatView.tsx:8826-8832).
        if case .draft = target, let picksKey, pickers.multipleSelections[picksKey] != nil, !pickers.supportsMultipleModels {
            threadErrors.set(picksKey, "Update this server before starting multiple models.")
            refresh()
            return
        }
        // `/feedback` to Codex needs a started provider thread (ChatView.tsx:9043-9062).
        // ponytail: only the guard; on a started thread the command goes out as a message where T3 uploads feedback
        // (`submitCodexFeedback`). Port the upload if Codex users ask for it
        if pickers.current.entry?.driver == "codex", attachments.isEmpty, ComposerContext.referencedIds(trimmed).isEmpty,
           pickers.currentMultiple == nil, ComposerLogic.isCodexFeedbackCommand(trimmed),
           shellThread?.activeProviderThreadId == nil {
            toast(.warning, "Start a Codex thread first", "Send a message before you submit feedback.")
            return
        }
        // The draft's project was removed (ChatView.tsx:9205-9214).
        let sendProjectId: ProjectId? = switch target {
        case .draft(let d): ProjectId(d.projectId)
        case .thread: shellThread?.projectId
        }
        if let sendProjectId, let projects = sidebar?.snapshot?.projects, !projects.contains(where: { $0.id == sendProjectId }) {
            toast(.warning, "Choose a project first", "This draft no longer points to an available project.")
            return
        }
        // In worktree mode a base branch is required (ChatView.tsx:9223-9230).
        if case .draft(let d) = target, d.envMode == .worktree, d.worktreePath == nil, d.branch == nil, draftIsGitRepo,
           draftWorktreeRepositories.plainBaseRef == nil, !launchesWithoutBaseRef(d) {
            if let picksKey { threadErrors.set(picksKey, "Select a base branch before sending in New worktree mode.") }
            refresh()
            return
        }
        // A project may set its worktrees up with its own commands, which run only once a person approved their text.
        // Asking takes as long as the user does, so the draft is compared across the wait (useComposerSend.ts:1041-1071 at 5258, #42386).
        if !layoutApproved, case .draft(let d) = target,
           (d.envMode == .worktree && d.worktreePath == nil && draftIsGitRepo) || pickers.currentMultiple != nil {
            guard !layoutApprovalInFlight else { return }
            let typed = composer.text, attachmentIds = currentAttachments.map(\.id)
            let title = sidebar?.snapshot?.projects.first { $0.id == ProjectId(d.projectId) }?.title ?? "This project"
            layoutApprovalInFlight = true
            Task { [weak self] in
                guard let self else { return }
                let outcome = await self.ensureWorktreeLayoutApproved(projectId: d.projectId, projectTitle: title)
                self.layoutApprovalInFlight = false
                switch outcome {
                case .cancelled: return
                case .blocked(let message):
                    if let picksKey { self.threadErrors.set(picksKey, message) }
                    self.refresh()
                    return
                case .proceed: break
                }
                guard case .draft(let now) = self.target, now.draftId == d.draftId else { return }
                guard self.composer.text == typed, self.currentAttachments.map(\.id) == attachmentIds else {
                    if let picksKey { self.threadErrors.set(picksKey, "Draft changed while preparing this message. Review it and send again.") }
                    self.refresh()
                    return
                }
                self.send(text, mode: mode, background: background, redirecting: redirecting, compactConfirmed: compactConfirmed, layoutApproved: true)
            }
            return
        }
        // Several models picked: one thread and worktree each, the draft stays (ChatView.tsx:8824-8845, 9464-9680).
        if case .draft(let session) = target, let multiple = pickers.currentMultiple {
            sendFanout(multiple, session: session, text: text, messageText: messageText, trimmed: trimmed, attachments: attachments,
                       uploaded: uploaded, picks: picks, supervisor: shell.supervisor)
            return
        }
        // A message sent while approvals are pending redirects the agent. They are declined only here, after
        // everything above accepted the send, and the send goes once they are (ChatView.tsx:5181-5263, a93b03c8a5).
        if case .thread(let threadId) = target, !redirecting, !requests.approvals.isEmpty {
            let approvals = requests.approvals
            let promptAtSend = composer.text, attachmentIds = attachments.map(\.id), key = draftKey
            // A draft edited since send, or a paste still landing in it, is no longer the message the user sent.
            let changed = { [weak self] () -> Bool in
                guard let self else { return true }
                if let key, (self.preparingImages[key] ?? 0) > 0 { return true }
                let now = self.currentAttachments
                return ComposerAttachmentRules.uploadBlockReason(now) != nil || self.composer.text != promptAtSend || now.map(\.id) != attachmentIds
            }
            let changedBefore = changed()
            let answering = approvals.contains { responding.contains($0.requestId) }
            // The shown approval takes the message as decline feedback when its provider supports it
            // (useComposerSend.ts:481-484,991-1027, `sendApprovalFeedback` threadRequests.ts:21-30).
            if let feedbackTarget = requests.activeApproval, feedbackTarget.supportsFeedback, feedbackTarget.canRespond {
                if !attachments.isEmpty || !ComposerContext.referencedIds(trimmed).isEmpty {
                    if let picksKey { threadErrors.set(picksKey, "Send approval feedback without attachments or added context.") }
                    return
                }
                guard !changedBefore, !answering, !trimmed.isEmpty else { return }
                let payload = RuntimeRequestCommands.respond(threadId: threadId.localId, requestId: feedbackTarget.requestId,
                                                             decision: .decline, feedback: messageText.trimmingCharacters(in: .whitespacesAndNewlines))
                declineInFlight = true
                respond(payload, failure: ComposerFeedback.Failure.approval) { [weak self] sent in
                    guard let self else { return }
                    self.declineInFlight = false
                    guard sent, !changed(), self.target == .thread(threadId) else { return }
                    self.composer.text = ""
                    self.remember("")
                }
                return
            }
            let before = Set(requests.approvals.map(\.requestId))
            declineInFlight = true
            Task { [weak self] in
                guard let self else { return }
                let declined = !changedBefore && !answering ? await self.declineApprovals(approvals, threadId: threadId) : false
                self.declineInFlight = false
                let outcome = ComposerLogic.approvalRedirect(
                    declined: declined, draftChanged: changedBefore || changed(), approvalResponding: answering,
                    // An approval that arrived during the decline would block the redirect; the draft stays for the next send.
                    approvalArrived: self.requests.approvals.contains { !before.contains($0.requestId) },
                    threadChanged: self.target != .thread(threadId))
                if let title = outcome.toast { self.toast(.info, title, "Send again when it's ready.") }
                if outcome.sends { self.send(sentText, mode: mode, background: background, redirecting: true) }
            }
            return
        }
        // The send goes ahead: the thread's local error clears (ChatView.tsx:9782).
        if let picksKey { threadErrors.set(picksKey, nil) }
        // A stale Claude session compacts first and the message queues behind the `/compact` run, since
        // steering into it is rejected (`compactBeforeSend`, ChatView.tsx:9267-9276).
        var compactFirst = false
        // Read once: an arm made while this send is in flight belongs to the next message.
        let freshArm = freshSessionAvailable ? picksKey.flatMap { freshSessionArms[$0] } : nil
        if case .thread = target, freshArm == nil {
            compactFirst = ComposerCompaction.compactsBeforeSend(resumeTokens: composer.compactBeforeSendTokens,
                                                                 keepFullHistory: composer.keepFullHistory, text: trimmed)
        }
        // A compaction below 500k asks first; above it, it just goes (the user's call, a difference from T3).
        if compactFirst, !compactConfirmed, ComposerCompaction.confirmsCompaction(tokens: composer.compactBeforeSendTokens),
           let window = composer.window {
            let alert = NSAlert()
            alert.messageText = "Compact before sending?"
            alert.informativeText = "This thread uses \(composer.compactBeforeSendTokens.map(ThreadContextWindowUsage.tokens) ?? "") tokens. Compacting summarizes the history first."
            alert.addButton(withTitle: "Compact and send")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                MainActor.assumeIsolated { self?.send(sentText, mode: mode, background: background, redirecting: redirecting, compactConfirmed: true) }
            }
            return
        }
        // A fresh session neither compacts first nor steers (`resolveSendDispatchPlan`, ChatView.logic.ts at 4928).
        let mode: ComposerLogic.SendMode = compactFirst || (freshArm != nil && mode == .steer) ? .queue : mode
        // Optimistic echo, then clear the composer before the command returns (ChatView.tsx:9763-9793).
        let intent: InputIntent? = mode == .queue ? .queuedTurn : mode == .steer ? .steer : nil
        // Every attachment rides as a record bound to its upload (`buildMessageContext`).
        let referenced = contextRecords(for: trimmed)
        let records = ComposerContext.referencedIds(trimmed).compactMap { referenced[$0] } + attachments.compactMap(\.contextRecord)
        let context: JSONValue? = records.isEmpty ? nil : .object(["version": .number(1), "records": .array(records)])
        // While uploads run, the echo binds each attachment to the id it has and a file isn't downloadable yet
        // (`optimisticMessageAttachments`, ChatView.logic.ts:1463-1487).
        let echoed = awaitingUploads ? attachments.map(Self.sendingEcho) : []
        let echoContext: JSONValue? = awaitingUploads
            ? .object(["version": .number(1), "records": .array(ComposerContext.referencedIds(trimmed).compactMap { referenced[$0] } + echoed.compactMap(\.record))])
            : context
        optimistic.append(ChatMessage(id: messageId, role: .user, text: messageText, createdAt: now, inputIntent: intent,
                                      context: echoContext, attachments: awaitingUploads ? echoed.map(\.attachment) : uploaded))
        pendingMessageId = messageId
        for a in attachments { sentFiles[a.attachmentId ?? a.id] = a.fileURL }
        if awaitingUploads {
            for a in attachments where a.chatAttachment == nil { sendingUploads[a.id] = a }
        }
        // The draft's attachments leave with the message; the server claims their uploads.
        if let key = draftKey {
            draftAttachments[key] = nil
            if replyTargets.removeValue(forKey: key) != nil { updateReplyBanner() }
        }
        composer.text = ""
        remember("")
        // `deriveThreadTitleSeed` (ChatView.tsx:5538-5542); records ride as `context`.
        let title = ComposerLogic.threadTitleSeed(trimmed, attachments: attachments.map { ($0.kind == .image, $0.name) })
        let selectionJSON = ThreadSession.encode(selection)
        let supervisor = shell.supervisor
        let hostLabel = environments.label(shell.environmentId) ?? "The environment"

        switch target {
        case .draft(let stored):
            // First send of a draft: one launchThread; the thread exists after the reply (05-composer.jsonl).
            // The launch takes a thread id of its own and the draft leaves the store (`NewThreadDraftLaunch`).
            let withoutBaseRef = launchesWithoutBaseRef(stored)
            let (session, sessionKey) = NewThreadDraftLaunch.begin(stored, in: &sessions)
            promotedDrafts[session.draftId] = session.threadId
            // The sidebar shows the new thread as Setting up until the server owns the send (#33783).
            sidebar?.state.launchingThreadIds.insert(ThreadId(session.threadId))
            self.target = .draft(session)
            scheduleSave()
            panel.setDraft(projectTitle: nil)
            refresh()
            let payload = ComposerLogic.launchThreadPayload(
                commandId: commandId, threadId: EnvironmentScope.localId(of: session.threadId),
                projectId: EnvironmentScope.localId(of: session.projectId), title: title,
                modelSelection: selectionJSON, runtimeMode: picks.runtimeMode.rawValue,
                interactionMode: picks.interactionMode.rawValue, messageId: messageId.rawValue, text: messageText, context: context,
                attachments: uploaded,
                workspaceStrategy: WorktreeRepositories.applying(draftWorktreeRepositories.repositories, to: BranchToolbarLogic.workspaceStrategy(
                    mode: draftIsGitRepo ? session.envMode ?? .local : .local,
                    branch: session.envMode == .worktree ? draftWorktreeRepositories.plainBaseRef ?? session.branch : session.branch,
                    worktreePath: session.worktreePath, startFromOrigin: session.startFromOrigin ?? false,
                    withoutBaseRef: withoutBaseRef)),
                group: ThreadGroupNewThread.sendGroup(
                    session.group,
                    groupsEnabled: sidebar?.state.threadGroupEnvironments.contains(ProjectId(session.projectId).environmentId ?? "") ?? false,
                    threads: sidebar?.snapshot?.threads ?? []))
            // Started in the background: a fresh draft in the same project, with the same workspace
            // picks (`resolveBackgroundDraftWorkspaceOptions`), replaces the composer at once.
            if background, let project = sidebar?.snapshot?.projects.first(where: { $0.id.rawValue == session.projectId }) {
                var workspace = session
                workspace.worktreePath = nil
                workspace.startFromOrigin = session.envMode == .worktree && session.startFromOrigin == true
                showDraft(project, workspace: workspace)
            }
            Task { [weak self] in
                do {
                    _ = try await supervisor.request("orchestration.launchThread", payload: payload)
                    guard let self else { return }
                    // The URL is read from the session sent, since the draft leaves the store once the thread exists.
                    if let url = session.checkoutPullRequestUrlToLink { linkPullRequest?(url, ThreadId(session.threadId)) }
                    sentSnapShots(attachments)
                    pickers.store.didSend(session.draftId)
                    prompts[session.draftId] = nil
                    scheduleSave()
                    if background {
                        let id = ThreadId(session.threadId)
                        panel.toasts.show(ToastView(title: "Started in background", kind: .success, actionTitle: "Open",
                                                    action: { [weak self] in self?.openThread?(id) }), timeout: 5)
                    } else {
                        openThread?(ThreadId(session.threadId))
                    }
                } catch {
                    guard let self else { return }
                    sidebar?.state.launchingThreadIds.remove(ThreadId(session.threadId))
                    // A fresh draft took the composer (`backgroundDraftOpened`), so the failed one comes back on its own.
                    if background, self.target != .draft(session) {
                        backgroundSendFailed(error, session: session, key: sessionKey, text: text, attachments: attachments)
                        return
                    }
                    // The draft comes back with another thread id: the server may have created this one. When a newer
                    // draft holds the project's key, the failed one keeps its own id so its prompt has a home.
                    let restored = NewThreadDraftLaunch.restore(session, key: sessionKey, in: &sessions)
                        ?? NewThreadDraftLaunch.restore(session, key: session.draftId, in: &sessions)
                    self.promotedDrafts[session.draftId] = nil
                    if let restored, self.target == .draft(session) { self.target = .draft(restored) }
                    scheduleSave()
                    restoreAttachments(attachments, key: picksKey)
                    sendFailed(error, messageId: messageId, text: text, draft: restored ?? session, key: picksKey)
                    syncSidebarDrafts()
                }
            }
        case .thread(let threadId):
            let (dispatchMode, deliveryIntent) = ComposerLogic.dispatch(mode)
            var command: [String: JSONValue] = [
                "type": .string("message.dispatch"), "commandId": .string(commandId), "createdBy": .string("user"),
                "creationSource": .string("web"), "threadId": .string(threadId.localId.rawValue), "messageId": .string(messageId.rawValue),
                "text": .string(messageText), "attachments": .array(uploaded), "titleSeed": .string(title),
                "modelSelection": selectionJSON, "dispatchMode": dispatchMode,
            ]
            if let deliveryIntent { command["deliveryIntent"] = .string(deliveryIntent) }
            if let context { command["context"] = context }
            if freshArm != nil { command["freshContext"] = .bool(true) }
            if let plan = implementationPlan {
                command["sourcePlanRef"] = .object(["threadId": .string(threadId.localId.rawValue), "planId": .string(plan.id.rawValue)])
            }
            let runtimeChange = picks.runtimeModeToPersist, interactionChange = picks.interactionModeToPersist
            let referencedRecords = ComposerContext.referencedIds(trimmed).compactMap { referenced[$0] }
            // The agent reloads its skills on `/reload-skills`; the menu's cached list needs a fresh scan too
            // (useComposerSend.ts:1745-1753, providerSkills.ts:165-170 at 6316, #31309).
            let reloadSkills = ComposerMenus.isSkillReloadCommand(trimmed) ? pickers.current.instanceId.map { ($0, menuCwd) } : nil
            Task { [weak self, command] in
                var attachments = attachments, command = command
                if awaitingUploads {
                    guard let self else { return }
                    attachments = await self.settleSendingUploads(attachments)
                    // A failed upload sends nothing: the message leaves and the draft gets its text and files back.
                    guard attachments.allSatisfy({ $0.chatAttachment != nil }) else {
                        self.restoreAttachments(attachments, key: picksKey)
                        self.sendFailed(CancellationError(), messageId: messageId, text: text, draft: nil, key: picksKey, planFollowUp: planFollowUp)
                        if let picksKey { self.threadErrors.set(picksKey, "Retry or remove failed uploads before sending.") }
                        self.refresh()
                        return
                    }
                    for a in attachments { if let id = a.attachmentId { self.sentFiles[id] = a.fileURL } }
                    command["attachments"] = .array(attachments.compactMap(\.chatAttachment))
                    let records = referencedRecords + attachments.compactMap(\.contextRecord)
                    command["context"] = records.isEmpty ? nil : .object(["version": .number(1), "records": .array(records)])
                }
                do {
                    // Changed access and interaction modes are persisted before the message, each
                    // aborting the send on failure (persistThreadSettingsForNextTurn, ChatView.tsx:6267-6340).
                    if let runtimeChange {
                        _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object([
                            "type": .string("thread.runtime-mode.set"), "commandId": .string(UUID().uuidString.lowercased()),
                            "threadId": .string(threadId.localId.rawValue), "runtimeMode": .string(runtimeChange.rawValue)]))
                    }
                    if let interactionChange {
                        _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object([
                            "type": .string("thread.interaction-mode.set"), "commandId": .string(UUID().uuidString.lowercased()),
                            "threadId": .string(threadId.localId.rawValue), "interactionMode": .string(interactionChange.rawValue)]))
                    }
                    if compactFirst {
                        // `/compact` starts its own turn with the same model and modes, marked as compacting on return so
                        // the timeline shows one working row for it (useComposerSend.ts:1197-1209).
                        _ = try await supervisor.request("orchestration.dispatchCommand", payload: Self.standaloneCommand(
                            threadId: threadId, messageId: MessageId(UUID().uuidString.lowercased()), text: "/compact",
                            selection: selection, queue: false, idleCompaction: "onReturn"))
                    }
                    let message = command
                    _ = try await supervisor.resendAfterSocketLoss {
                        try await supervisor.dispatchMessage(.object(message), hostLabel: hostLabel)
                    }
                    // The turn is under way: the chip's off state for this thread is spent (ChatView.tsx:9984-9986).
                    if let picksKey { self?.fullHistoryThreadKeys.remove(picksKey) }
                    if let picksKey, let freshArm { self?.disarmFreshSession(picksKey, arm: freshArm) }
                    self?.sentSnapShots(attachments)
                    if let picksKey { self?.pickers.store.didSend(picksKey) }
                    if let (instance, cwd) = reloadSkills {
                        var payload: [String: JSONValue] = ["instanceId": .string(instance.rawValue), "fresh": .bool(true)]
                        if let cwd { payload["cwd"] = .string(cwd) }
                        Task { _ = try? await supervisor.request("server.refreshProviders", payload: .object(payload)) }
                    }
                    self?.refresh()
                    // `composer.sendAndNewThread`: the thread keeps running; a fresh composer opens
                    // in its project while the user still looks at it (ChatView.tsx:10020-10027).
                    if background, self?.target == .thread(threadId) { self?.onNewThread?() }
                    if let advance = self?.advanceAfterSend.removeValue(forKey: threadId), self?.target == .thread(threadId) { advance() }
                } catch {
                    self?.advanceAfterSend[threadId] = nil
                    self?.restoreAttachments(attachments, key: picksKey)
                    self?.sendFailed(error, messageId: messageId, text: text, draft: nil, key: picksKey, planFollowUp: planFollowUp)
                }
            }
        }
    }

    private var implementInFlight = false

    /// The inspector's Roll back (`onRollbackCheckpoint`, ChatView.tsx:8543-8590): refused while a turn runs,
    /// confirmed through `requestConfirmDialog`, then `checkpoint.rollback` for that checkpoint.
    private func rollBack(checkpointId: String, scopeId: String) {
        guard case .thread(let id) = target, !threadRewindBusy, let window = panel.window, let key = draftKey else { return }
        if composer.runState.running || composer.isBusy {
            threadErrors.set(key, "Interrupt the current turn before reverting checkpoints.")
            refresh()
            return
        }
        let dialog = DialogView(kind: .alertDialog, title: "Roll back this thread to the selected checkpoint?", message: "This action cannot be undone.")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Confirm", variant: .destructive)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak self, weak host] in
            host?.close()
            guard let self, self.openThreadId == id, let supervisor = self.shell?.supervisor else { return }
            self.threadRewindBusy = true
            self.threadErrors.set(key, nil)
            self.refresh()
            Task { [weak self] in
                do {
                    _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object([
                        "type": .string("checkpoint.rollback"), "commandId": .string(UUID().uuidString.lowercased()),
                        "threadId": .string(id.localId.rawValue), "scopeId": .string(scopeId), "checkpointId": .string(checkpointId)]))
                } catch {
                    self?.threadErrors.set(key, "\(error)")
                }
                self?.threadRewindBusy = false
                self?.refresh()
            }
        }
    }

    /// "Implement in a new thread" (`onImplementPlanInNewThread`, ChatView.tsx:10522-10668): `thread.create` in the
    /// same project, branch and worktree with the default access mode, then the plan prompt with `sourcePlanRef`
    /// pointing at the plan. A failure deletes the new thread and toasts; success opens it.
    private func implementPlanInNewThread() {
        guard !implementInFlight, pendingMessageId == nil, !composer.isBusy, case .thread(let sourceId) = target,
              let shell, let thread = shellThread, let env = sourceId.environmentId,
              let plan = ThreadPlanFollowUp.activePlan(projection), let markdown = plan.markdown else { return }
        guard let selection = pickers.current.modelSelection else { report(.noModel, key: draftKey); return }
        // `getSendContext()` (ChatView.tsx:10537-10540): no write without a provider entry (a nil
        // selection above) or with interaction mode off.
        // ponytail: T3's Antigravity send block (getAntigravitySendBlockReason) is not ported; add it with that driver
        guard pickers.context.interactionModeEnabled(menuProvider) else { return }
        implementInFlight = true
        let supervisor = shell.supervisor
        let newLocal = UUID().uuidString.lowercased()
        let title = ProposedPlanText.implementationThreadTitle(markdown)
        let runtime = pickers.context.projectDefaultRuntimeMode ?? pickers.context.serverDefaults.defaultRuntimeMode
        let selectionJSON = ThreadSession.encode(selection)
        var create: [String: JSONValue] = [
            "type": .string("thread.create"), "commandId": .string(UUID().uuidString.lowercased()), "createdBy": .string("user"),
            "creationSource": .string("web"), "threadId": .string(newLocal),
            "projectId": .string(EnvironmentScope.localId(of: thread.projectId.rawValue)), "title": .string(title),
            "modelSelection": selectionJSON, "runtimeMode": .string(runtime.rawValue), "interactionMode": .string("default"),
        ]
        create["branch"] = thread.branch.map(JSONValue.string) ?? .null
        create["worktreePath"] = thread.worktreePath.map(JSONValue.string) ?? .null
        let (dispatchMode, deliveryIntent) = ComposerLogic.dispatch(.auto)
        var message: [String: JSONValue] = [
            "type": .string("message.dispatch"), "commandId": .string(UUID().uuidString.lowercased()), "createdBy": .string("user"),
            "creationSource": .string("web"), "threadId": .string(newLocal), "messageId": .string(UUID().uuidString.lowercased()),
            "text": .string(ProposedPlanText.implementationPrompt(markdown)), "attachments": .array([]), "titleSeed": .string(title),
            "modelSelection": selectionJSON, "dispatchMode": dispatchMode,
            "sourcePlanRef": .object(["threadId": .string(sourceId.localId.rawValue), "planId": .string(plan.id.rawValue)]),
        ]
        if let deliveryIntent { message["deliveryIntent"] = .string(deliveryIntent) }
        Task { [weak self] in
            var created = false
            do {
                _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object(create))
                created = true
                _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object(message))
                guard let self else { return }
                self.implementInFlight = false
                self.openThread?(ThreadId(newLocal).scoped(to: env))
            } catch {
                if created {
                    _ = try? await supervisor.request("orchestration.dispatchCommand", payload: .object([
                        "type": .string("thread.delete"), "commandId": .string(UUID().uuidString.lowercased()), "threadId": .string(newLocal)]))
                }
                guard let self else { return }
                self.implementInFlight = false
                self.toast(.error, "Could not start implementation thread", "\(error)")
            }
        }
    }

    /// The multi-model send: every selection gets `orchestration.launchThread` with its own thread id
    /// and a `worktree` strategy on the draft's base branch, as `startThreadTurn` builds it from
    /// `bootstrap.prepareWorktree` (client-runtime commands.ts:626-680). The draft keeps the
    /// composer; models that failed stay picked and the text comes back.
    private func sendFanout(_ selections: [ModelSelection], session: DraftSession, text: String, messageText: String, trimmed: String,
                            attachments: [ComposerAttachment], uploaded: [JSONValue], picks: ResolvedComposerSelection,
                            supervisor: ConnectionSupervisor) {
        guard draftIsGitRepo, let branch = draftWorktreeRepositories.plainBaseRef ?? session.branch, !selections.isEmpty else {
            panel.toasts.show(ToastView(title: "Choose models and a base branch",
                                        message: "Multiple models need a new thread in a Git project. Each gets its own worktree.", kind: .warning))
            return
        }
        let key = session.draftId
        guard !fanoutInFlight.contains(key) else { return }
        for selection in selections {
            let retryKey = fanoutRetryKey(key, selection, text: messageText)
            if let thread = uncertainFanout[retryKey] {
                showFanoutRetry(retryKey, thread: thread, model: selection.model)
                return
            }
        }
        // The project's provider switches apply to the fan-out too (ChatView.tsx:3245-3249).
        let catalog = ProviderCatalog(serverConfig.providers.map { $0.resolved(cwd: menuCwd) }, settings: ServerSettingsValues(serverConfig.settings.raw),
                                      projectId: ProjectId(session.projectId).localId.rawValue)
        for s in selections where catalog.entry(s.instanceId)?.isReady != true {
            threadErrors.set(key, "Provider for \(s.model) is unavailable.")
            refresh()
            return
        }
        threadErrors.set(key, nil)
        let referenced = contextRecords(for: trimmed)
        let records = ComposerContext.referencedIds(trimmed).compactMap { referenced[$0] } + attachments.compactMap(\.contextRecord)
        let context: JSONValue? = records.isEmpty ? nil : .object(["version": .number(1), "records": .array(records)])
        let title = ComposerLogic.threadTitleSeed(trimmed, attachments: attachments.map { ($0.kind == .image, $0.name) })
        let strategy = WorktreeRepositories.applying(draftWorktreeRepositories.repositories, to: BranchToolbarLogic.workspaceStrategy(
            mode: .worktree, branch: branch, worktreePath: nil, startFromOrigin: session.startFromOrigin ?? false))
        if let draftKey { draftAttachments[draftKey] = nil }
        composer.text = ""
        remember("")
        let projectId = EnvironmentScope.localId(of: session.projectId)
        fanoutInFlight.insert(key); refresh()
        Task { [weak self] in
            var failed: [ModelSelection] = []
            await withTaskGroup(of: (ModelSelection, String, Error?).self) { group in
                for s in selections {
                    let threadId = UUID().uuidString.lowercased()
                    let payload = ComposerLogic.launchThreadPayload(
                        commandId: UUID().uuidString.lowercased(), threadId: threadId, projectId: projectId, title: title,
                        modelSelection: ThreadSession.encode(s), runtimeMode: picks.runtimeMode.rawValue,
                        interactionMode: picks.interactionMode.rawValue, messageId: UUID().uuidString.lowercased(), text: messageText,
                        context: context, attachments: uploaded, workspaceStrategy: strategy)
                    group.addTask {
                        do { _ = try await supervisor.request("orchestration.launchThread", payload: payload); return (s, threadId, nil) } catch { return (s, threadId, error) }
                    }
                }
                for await (s, threadId, error) in group {
                    guard let error else { continue }
                    failed.append(s)
                    guard let self else { continue }
                    let retryKey = self.fanoutRetryKey(key, s, text: messageText)
                    let thread = ThreadId(threadId).scoped(to: ProjectId(session.projectId).environmentId ?? "")
                    self.uncertainFanout[retryKey] = thread
                    self.showFanoutRetry(retryKey, thread: thread, model: s.model, message: Self.message(error))
                }
            }
            guard let self else { return }
            let started = selections.count - failed.count
            if started > 0 {
                panel.toasts.show(ToastView(title: "Started \(started) \(started == 1 ? "thread" : "threads") in background", kind: .success))
            }
            fanoutInFlight.remove(key)
            if !failed.isEmpty {
                // `restoreFailedDraft` (ChatView.tsx:9653-9680): the failed models, the text and the attachments.
                let restore = { [weak self] in
                    guard let self else { return }
                    pickers.setMultiple(failed, for: key)
                    if draftKey == key { composer.text = text; remember(text) } else { prompts[key] = text; scheduleSave() }
                    restoreAttachments(attachments, key: key)
                    syncSidebarDrafts()
                    refresh()
                }
                // `canRestoreDraft` (:9494-9498): still on the draft, which nothing changed since the send.
                if draftKey == key, composer.text.isEmpty, currentAttachments.isEmpty, pickers.currentMultiple == selections {
                    restore()
                } else {
                    showFailedPromptRecovery(key: key, restore: restore)
                }
            } else if started > 0 {
                sentSnapShots(attachments)
                pickers.setMultiple(nil, for: key)
            }
            refresh()
        }
    }

    /// ChatView.tsx:9684-9712: the failed prompt waits behind a toast until its draft is empty again.
    private func showFailedPromptRecovery(key: String, restore: @escaping () -> Void) {
        var id = 0
        id = panel.toasts.show(ToastView(title: "A background prompt could not be sent",
            message: "Your newer draft is unchanged. Restore the failed prompt when this composer is empty.", kind: .error,
            actionTitle: "Restore prompt", action: { [weak self] in
                guard let self else { return }
                let prompt = draftKey == key ? composer.text : prompts[key] ?? ""
                let hasContent = !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(draftAttachments[key] ?? []).isEmpty
                if !hasDraft(key) || fanoutInFlight.contains(key) || hasContent {
                    panel.toasts.update(id, title: "A background prompt could not be sent",
                                        message: "Return to the original draft and send or clear its current prompt before restoring.")
                    return
                }
                restore()
                openDraft(key)
                panel.toasts.dismiss(id)
            }), timeout: 0)
    }

    /// A new prompt is a new start, so a failed launch blocks only the same text, whose context tokens carry their
    /// ids (useMultipleModelSend.ts at 6347, #44454).
    private func fanoutRetryKey(_ draft: String, _ selection: ModelSelection, text: String) -> String {
        // Length-delimited fields avoid collisions in user-defined model ids.
        [draft, selection.instanceId.rawValue, selection.model, text].map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// ChatView.tsx:9503-9616. Any sent request can have succeeded despite a missing response.
    private func showFanoutRetry(_ key: String, thread: ThreadId, model: String, message: String? = nil) {
        panel.toasts.show(ToastView(title: "Could not start \(model)",
            message: message ?? "The previous request may have started. Open its thread to check before sending again.",
            kind: .error, actionTitle: "Allow retry", action: { [weak self] in
                guard let self, let window = self.panel.window else { return }
                let dialog = DialogView(kind: .alertDialog, title: "Allow retry?", message: "The previous request may already be running. Check its thread first. Allow another send that could create a duplicate thread?")
                let open = ButtonView("Open thread", variant: .outline), cancel = ButtonView("Cancel", variant: .ghost), allow = ButtonView("Allow retry")
                dialog.footerButtons = [open, cancel, allow]
                let modal = ModalHost.present(dialog, in: window)
                open.action = { [weak self, weak modal] in modal?.close(); self?.openThread?(thread) }
                cancel.action = { [weak modal] in modal?.close() }
                allow.action = { [weak self, weak modal] in
                    if self?.uncertainFanout[key] == thread { self?.uncertainFanout[key] = nil }
                    modal?.close()
                }
            }), timeout: 0)
    }

    /// I-composer-flow 1.7: drop the optimistic row, restore the text if its draft is still
    /// empty, and show the server's message (transport errors stay silent).
    /// `planFollowUp`: the plan card's refine or implement send (`onSubmitPlanFollowUp`, ChatView.tsx:10508-10516).
    private func sendFailed(_ error: Error, messageId: MessageId, text: String, draft: DraftSession?, key: String?, planFollowUp: Bool = false) {
        // The reply returns above the composer, not in its text (`draftText`, ChatView.logic.ts at 4928).
        var text = text
        if let key, let reply = ComposerContext.referencedIds(text).compactMap({ menuState.records[$0] }).first(where: { $0["kind"]?.stringValue == "response" }),
           let id = reply["contextId"]?.stringValue {
            text = ComposerReply.draftText(text, contextId: id)
            if replyTargets[key] == nil { replyTargets[key] = reply; scheduleSave(); updateReplyBanner() }
        }
        optimistic.removeAll { $0.id == messageId }
        if pendingMessageId == messageId { pendingMessageId = nil }
        if let draft, target == .draft(draft) || target == nil {
            // Back to the draft page with its text.
            if let project = sidebar?.snapshot?.projects.first(where: { $0.id.rawValue == draft.projectId }) {
                panel.setDraft(projectTitle: ThreadSession.crumbTitle(project, sidebar: sidebar), isScratch: isScratch(project))
            }
        }
        // The text goes back to the thread or draft it was sent from, and only if that one has no newer
        // prompt; the editor follows only while it still shows it (useComposerSend.ts:1366-1390).
        var kept = false
        if let key {
            if draftKey == key, queuedEdit == nil, questionRequestId == nil {
                if composer.text.isEmpty { composer.text = text; remember(text) } else { kept = true }
            } else if (prompts[key] ?? "").isEmpty {
                prompts[key] = text
                scheduleSave()
            } else {
                kept = true
            }
        }
        refresh()
        let transport = (error as? RPCClientError)?.isTransport == true
        // A draft typed meanwhile keeps the composer; the toast holds the only copy of the failed text, so it
        // stays until dismissed (useComposerSend.ts:1389-1422 at 4928, #35102).
        if kept, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            panel.toasts.show(ToastView(title: transport ? "Message may not have been sent" : "Message not sent",
                                        message: "Your new draft was kept. Copy the failed message to send it again.", kind: .error,
                                        actionTitle: "Copy message", action: {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(text, forType: .string)
                                        }), timeout: 0)
        }
        if transport { return }
        report(planFollowUp ? .command(Self.message(error), fallback: "Failed to send plan follow-up.") : .send(Self.message(error)), key: key)
    }

    /// A background start failed after a fresh draft took the composer (ChatView.tsx:10029-10101): the
    /// failed draft comes back as its own draft (`restoreFailedBackgroundDraftThread`) with its prompt
    /// if it has none, its error banner, and a "Background task failed" toast that opens it.
    private func backgroundSendFailed(_ error: Error, session: DraftSession, key: String?, text: String, attachments: [ComposerAttachment]) {
        // The group's key usually holds the fresh draft by now; the failed one then keeps its own id as key.
        let restored = NewThreadDraftLaunch.restore(session, key: key, in: &sessions)
            ?? NewThreadDraftLaunch.restore(session, key: session.draftId, in: &sessions)
        let draftId = session.draftId
        promotedDrafts[draftId] = nil
        if (prompts[draftId] ?? "").isEmpty { prompts[draftId] = text }
        restoreAttachments(attachments, key: draftId)
        scheduleSave()
        syncSidebarDrafts()
        let message = Self.message(error)
        if !((error as? RPCClientError)?.isTransport ?? false) { report(.send(message), key: draftId) }
        guard restored != nil else { return }
        panel.toasts.show(ToastView(title: "Background task failed", message: message ?? "Failed to send message.", kind: .error,
                                    actionTitle: "Open draft", action: { [weak self] in _ = self?.openDraft(draftId) }))
    }

    /// Shows a failure where T3 does: the thread error banner for `key` (the thread or draft the
    /// command ran for), a toast, or nothing (`ComposerFeedback.surface`).
    private func report(_ failure: ComposerFeedback.Failure, key: String?) {
        switch ComposerFeedback.surface(for: failure) {
        case .none: return
        case .banner(let message):
            guard let key else { return }
            threadErrors.set(key, message)
            refresh()
        case .toast(let kind, let title, let description):
            panel.toasts.show(ToastView(title: title, message: description, kind: kind))
        }
    }

    /// The banner's X (ChatView.tsx:11369-11373).
    private func dismissThreadError() {
        guard let key = draftKey else { return }
        threadErrors.dismiss(key, shell: shellThread)
        refresh()
    }

    /// The thread's timeline messages for prompt history (`timelineMessages`, ChatView.tsx:3960):
    /// the projection's timeline plus sends the stream hasn't confirmed, without queued ones.
    private func historyMessages() -> [PromptHistory.Message] {
        var messages: [ChatMessage] = []
        if let projection {
            for entry in TimelineRowsInput(projection: projection).entries {
                if case .message(let message, _) = entry.kind { messages.append(message) }
            }
        }
        let shown = Set(messages.map(\.id))
        messages += optimistic.filter { $0.inputIntent != .queuedTurn && !shown.contains($0.id) }
        // Recall skips messages sent by automations and other agents (composerPromptHistory.ts:131-132).
        return messages.map { PromptHistory.Message(id: $0.id.rawValue, isUser: UserMessagePresentation.isTypedByUser($0), text: $0.text) }
    }

    /// The server's message for a failed command, else nil for the caller's fallback.
    // MARK: Fresh session (`/clear`, #30325)

    /// `freshSessionAvailable` (ChatView.tsx:2578-2579 at 4928): a server that honors `freshContext`, on a thread with messages.
    private var freshSessionAvailable: Bool {
        guard case .thread = target, serverConfig.capabilities.contains("freshContext") else { return false }
        return !(projection?.messages.isEmpty ?? true)
    }

    /// While a question, approval or queued edit owns the composer, its text belongs to that, not the next send
    /// (ChatView.tsx at 6347, #45021).
    private var freshSessionCommandAvailable: Bool {
        freshSessionAvailable && requests.approvals.isEmpty && requests.userInputs.isEmpty && queuedEdit == nil
    }

    private func armFreshSession(_ key: String) {
        freshSessionArms[key] = UUID()
        updateFreshSessionBanner()
        refresh()
        // The pending handoff footer reads `freshSessionArmed` (handoff.ts at 6347, #51434).
        onModelChange?()
    }

    /// With `arm`, clears only that arm, so a send never consumes one made while it was in flight.
    private func disarmFreshSession(_ key: String, arm: UUID? = nil) {
        guard let current = freshSessionArms[key], arm == nil || arm == current else { return }
        freshSessionArms[key] = nil
        updateFreshSessionBanner()
        refresh()
        onModelChange?()
    }

    /// `/clear` armed the next message on this thread: no context is handed off to its fresh session.
    var freshSessionArmed: Bool { draftKey.map { freshSessionArms[$0] != nil } ?? false }

    /// `freshSessionBannerItem` (ComposerFreshSession.tsx at 4928); an approval's feedback goes to that approval, so
    /// the banner waits while one shows (ChatView.tsx:2691-2695).
    private func updateFreshSessionBanner() {
        let key = draftKey.flatMap { freshSessionArms[$0] == nil ? nil : $0 }
        let shown = freshSessionAvailable && requests.approvals.isEmpty ? key : nil
        if let shown, panel.freshSessionKey != shown {
            let banner = panel.lazyFreshSessionBanner.view
            banner.apply(.init(variant: .neutral, icon: .eraser, // `info` draws as neutral (ComposerBanner.tsx:29-35)
                               title: "Your next message starts a fresh session",
                               description: "The agent won't see earlier messages in this thread.",
                               dismissLabel: "Keep the current session"))
            banner.onAction = { [weak self] index in if index == nil { self?.disarmFreshSession(shown) } }
        }
        panel.freshSessionKey = shown
    }

    // MARK: Provider fallback (#26164)

    private var dismissedFallbackWindow: String?

    /// `modelFallbackBannerItem` (ComposerUsageLimits.tsx:80-126 at 4928) on a new thread that starts on the fallback
    /// because its default provider is out of usage (ChatView.tsx:2635-2680): "Use <default>" switches back.
    private func updateFallbackBanner() {
        var key: String?
        if case .draft = target, pickers.currentMultiple == nil, let fallback = pickers.current.fallback {
            let window = fallback.provider.instanceId.rawValue + ":" + (fallback.resetsAt ?? "")
            if window != dismissedFallbackWindow {
                key = window
                let providers = serverConfig.providers
                let fallbackName = providers.first { $0.instanceId == fallback.selection.instanceId }?.models
                    .first { $0.slug == fallback.selection.model }?.name ?? fallback.selection.model
                let defaultModel = fallback.provider.models.first { $0.slug == fallback.defaultSelection.model }?.name ?? fallback.defaultSelection.model
                let providerName = fallback.provider.displayName ?? fallback.provider.driver
                let resets = fallback.resetsAt.map { UsageTime.upcoming($0, nowMs: Int64(Date().timeIntervalSince1970 * 1000)) }
                let banner = panel.lazyFallbackBanner.view
                banner.apply(.init(variant: .neutral, icon: .gauge, title: "Using \(fallbackName)",
                                   description: resets.map { "\(providerName) is out of usage · resets \($0)" } ?? "\(providerName) is out of usage",
                                   actions: ["Use \(defaultModel)"], dismissLabel: "Dismiss fallback model notice"))
                let selection = fallback.defaultSelection
                banner.onAction = { [weak self] index in
                    guard let self else { return }
                    if index == 0 { pickers.select(selection.instanceId, model: selection.model) } else { dismissedFallbackWindow = window }
                    updateFallbackBanner()
                }
            }
        }
        panel.fallbackKey = key
    }

    // MARK: Prompt suggestions (#28047, #33706)

    private var suggestionSubscription: Task<Void, Never>?
    /// The lone running command whose output has printed, so its line offers Details (BackgroundWorkDetails.tsx:190),
    /// and the output subscription that waits for that (`probeOutput`).
    var outputSeenFor: String?
    var outputProbe: (probe: BackgroundWorkDetails.Sections.Probe, task: Task<Void, Never>)?
    private var suggestionThread: ThreadId?
    private var suggestion: ComposerPromptSuggestion.Suggestion?

    /// `usePromptSuggestion` (usePromptSuggestion.ts:55-88 at 4928): one stream for the open thread once it has a run,
    /// while the server's `promptSuggestionsEnabled` is on. Older servers lack the setting, so true also proves the method.
    private func updatePromptSuggestionSubscription() {
        let enabled = serverConfig.settings.raw["promptSuggestionsEnabled"]?.boolValue == true
        let thread = enabled && shellThread?.latestRunId != nil ? openThreadId : nil
        guard thread != suggestionThread else { return }
        suggestionSubscription?.cancel()
        suggestionSubscription = nil
        suggestionThread = thread
        suggestion = nil
        guard let thread, let supervisor = shell?.supervisor else { return }
        suggestionSubscription = supervisor.subscribe("orchestration.subscribePromptSuggestion", payload: {
            .object(["threadId": .string(thread.localId.rawValue)])
        }, handler: { [weak self] event in
            guard case .value(let value) = event else { return }
            let next = ComposerPromptSuggestion.decode(value)
            await MainActor.run {
                guard let self, self.suggestionThread == thread, self.suggestion != next else { return }
                self.suggestion = next
                self.updatePromptSuggestion()
            }
        })
    }

    /// `offeredPromptSuggestion` (ChatComposer.tsx:2375-2386 at 4928): only where the default placeholder would show,
    /// never while a turn runs, a send is busy, `/clear` is armed or context is attached.
    private func updatePromptSuggestion() {
        updatePromptSuggestionSubscription()
        var text: String?
        if let thread = suggestionThread, thread == openThreadId, let env = thread.environmentId,
           let offered = ComposerPromptSuggestion.offered(suggestion, latestRunId: shellThread?.latestRunId, runs: projection?.runs ?? []),
           !ComposerPromptSuggestion.dismissed.contains(ComposerPromptSuggestion.key(environmentId: env, runId: offered.runId)),
           !composer.runState.running, !composer.isBusy, queuedEdit == nil, questionRequestId == nil,
           draftKey.map({ freshSessionArms[$0] == nil && replyTargets[$0] == nil }) ?? false,
           currentAttachments.isEmpty, requests.activeApproval == nil, requests.userInputs.isEmpty,
           !composer.placeholderInput.noProvider, !composer.placeholderInput.projectRequired {
            text = offered.text
            composer.onDismissSuggestion = { [weak self] in
                ComposerPromptSuggestion.dismissed.insert(ComposerPromptSuggestion.key(environmentId: env, runId: offered.runId))
                self?.updatePromptSuggestion()
            }
        }
        composer.promptSuggestion = text
    }

    // MARK: Reply to a response (#33124)

    /// A 4928 server reads `response` records; 3824 rejects an unknown kind without `payload`.
    /// No capability names response records. `shellThreadFamilies` (#35071) is the first one every server sends that
    /// landed after #33124; `serverUpdateStaging` came only from boot-service installs (ServerEnvironment.ts:293), so
    /// Reply did nothing on a plain `t3 serve`.
    // ponytail: keyed on a neighbouring capability, use a dedicated flag if T3 adds one
    private var replyAvailable: Bool { serverConfig.capabilities.contains("shellThreadFamilies") }

    /// `replyToResponse` (ChatComposer.tsx at 4928) behind `replyToResponseStable` (ChatView.tsx): an open question
    /// owns the composer and its answer would not carry the reply, so the reply waits with a toast.
    private func replyToResponse(_ message: ChatMessage, _ projected: ProjectedTurnItem) {
        guard replyAvailable, case .thread(let threadId) = target, let key = draftKey, let env = threadId.environmentId else { return }
        guard requests.userInputs.isEmpty, questionRequestId == nil, queuedEdit == nil else {
            toast(.warning, "The composer is not ready", "Try replying after the connection or pending input is resolved.")
            return
        }
        let subagents = projection.map { projection in
            ComposerReply.subagents(projection, itemId: projected.sourceItemId) { [weak self] env, thread in
                self?.sidebar?.snapshot?.threads.first { $0.id.localId.rawValue == thread && (env == nil || $0.id.environmentId == env) }?.title
            }
        } ?? []
        guard let record = ComposerReply.record(environmentId: env, threadId: threadId.localId.rawValue, messageId: message.id.rawValue,
                                                text: message.text, itemId: projected.sourceItemId.rawValue, subagents: subagents) else { return }
        replyTargets[key] = record
        scheduleSave()
        updateReplyBanner()
        composer.focus()
    }

    /// `replyBannerItems` (ChatComposer.tsx at 4928): "Replying to", the response's opening as a link to it, and Cancel reply.
    private func updateReplyBanner() {
        let key = draftKey
        // A queued edit shows its own reply (useQueuedRunEdit.ts:321 at 5258).
        let editing = queuedEdit
        let record = editing.map { $0.reply } ?? key.flatMap { replyTargets[$0] }
        let shown = record.flatMap { $0["contextId"]?.stringValue }
        if let record, let shown, let key, panel.replyKey != shown, let citation = ComposerReply.citation(record) {
            let banner = panel.lazyReplyBanner.view
            banner.apply(.init(variant: .neutral, icon: .reply, title: ComposerReply.bannerTitle(record), dismissLabel: "Cancel reply",
                               descriptionParts: [.init(text: citation.label, link: citation.label)]))
            banner.onLink = { _ in MarkdownView.onOpenCitation?(citation) }
            banner.onAction = { [weak self] index in
                guard index == nil, let self else { return }
                if let editing, self.queuedEdit?.id == editing.id {
                    self.queuedEdits.cancelReply(editing.threadId)
                } else {
                    self.replyTargets[key] = nil
                    self.scheduleSave()
                }
                self.updateReplyBanner()
            }
        }
        panel.replyKey = shown
    }

    /// #31739: a model or effort pick on a started thread saves on the thread at once, so the next turn from any
    /// client runs on it (useApplyThreadModelPick.ts at 4928). Draft reconciliation drops the pick once it lands.
    private func applyThreadModelPick() {
        // A queued edit's pick rides on its `queued-run.edit`, never on the thread (#41814).
        guard queuedEdit == nil, let id = openThreadId, let supervisor = shell?.supervisor,
              let pick = pickers.store.modelPickToApply(pickers.draftKey, pickers.context) else { return }
        Task { [weak self] in
            do {
                _ = try await supervisor.request("orchestration.dispatchCommand",
                                                 payload: ThreadCommands.setModelSelection(id.localId, ThreadSession.encode(pick)))
            } catch {
                let detail = Self.message(error) ?? "Try again."
                self?.panel.toasts.show(ToastView(title: "Could not apply model selection",
                                                  message: "This model pick was not saved. \(detail)", kind: .error))
            }
        }
    }

    private static func message(_ error: Error) -> String? {
        (error as? RPCClientError)?.typedError?.message
    }

    /// Stop (`interruptThreadTurn`, commands.ts:767-858). A server with `threadStop` takes
    /// `thread.stop` and finds what to stop itself, including background work and commands left
    /// from earlier turns. Older servers get `run.interrupt` with `holdQueue` on the active run
    /// (I-composer-flow 2.1). No local "stopping" state; the button stays until the run settles.
    /// `done` runs once the server answered, or at once when there was nothing to send.
    /// `done` learns whether the server accepted the command.
    private func stop(done: (@MainActor (_ accepted: Bool) -> Void)? = nil) {
        guard let shell, case .thread(let threadId) = target, let projection else { done?(false); return }
        let commandId = JSONValue.string(UUID().uuidString.lowercased())
        let payload: JSONValue
        if let env = threadId.environmentId, capabilities[env]?.threadStop == true {
            payload = .object(["type": .string("thread.stop"), "commandId": commandId, "threadId": .string(threadId.localId.rawValue)])
        } else {
            let state = ComposerLogic.RunState(runs: projection.runs)
            // The shell's activeRunId skips `waiting`; T3's helper falls back to the projection's last live run, then
            // to the latest run while background work is pending (commands.ts:813-835).
            let background = shellThread?.backgroundTasks.isEmpty == false ? projection.runs.last?.id : nil
            guard let runId = state.activeRunId ?? projection.runs.last(where: { $0.status == .waiting })?.id ?? background else { done?(false); return }
            payload = .object([
                "type": .string("run.interrupt"), "commandId": commandId,
                "threadId": .string(threadId.localId.rawValue), "runId": .string(runId.rawValue), "holdQueue": .bool(true),
            ])
        }
        let supervisor = shell.supervisor
        let key = draftKey
        Task { [weak self] in
            var accepted = false
            defer { done?(accepted) }
            do { _ = try await supervisor.request("orchestration.dispatchCommand", payload: payload); accepted = true } catch {
                if let rpc = error as? RPCClientError, rpc.isTransport { return }
                self?.report(.interrupt(Self.message(error)), key: key)
            }
        }
    }

    /// Resume (ChatView.tsx:8656-8730): continue an interrupted run, then release held queued runs.
    private func resume() {
        guard let shell, case .thread(let threadId) = target, let projection, !resuming else { return }
        let state = composer.runState
        guard state.canResume, let selection = pickers.current.modelSelection else { return }
        resuming = true
        let key = draftKey
        if let key { threadErrors.set(key, nil) }
        refresh()
        let supervisor = shell.supervisor
        var continuation: JSONValue?
        if let runId = state.resumableRunId {
            continuation = .object([
                "type": .string("message.dispatch"), "commandId": .string(UUID().uuidString.lowercased()),
                "createdBy": .string("user"), "creationSource": .string("web"), "threadId": .string(threadId.localId.rawValue),
                "messageId": .string(UUID().uuidString.lowercased()), "text": .string("Continue where you left off."),
                "attachments": .array([]), "modelSelection": ThreadSession.encode(selection),
                "dispatchMode": .object(["type": .string("start_immediately")]), "manualContinuationOfRunId": .string(runId.rawValue),
            ])
        }
        let release: JSONValue? = state.hasHeldQueuedRuns ? .object([
            "type": .string("queue.resume"), "commandId": .string(UUID().uuidString.lowercased()), "threadId": .string(threadId.localId.rawValue),
        ]) : nil
        Task { [weak self] in
            do {
                if let continuation { _ = try await supervisor.request("orchestration.dispatchCommand", payload: continuation) }
                if let release {
                    _ = try await supervisor.resendAfterSocketLoss { try await supervisor.request("orchestration.dispatchCommand", payload: release) }
                }
                // Only held runs: nothing starts until the queue drains, so don't wait for a run.
                if continuation == nil { self?.resuming = false; self?.refresh() }
            } catch {
                self?.resuming = false
                self?.refresh()
                if let rpc = error as? RPCClientError, rpc.isTransport { return }
                self?.report(.resume(Self.message(error)), key: key)
            }
        }
    }

    // MARK: Queue

    /// One queue command (`queued-run.cancel`, `queued-run.start`): the strip is busy until it returns.
    private func queueCommand(_ type: String, _ fields: [String: JSONValue],
                              failure: @escaping (Error) -> ComposerFeedback.Failure = { _ in .queueCommand }) {
        guard let shell, case .thread(let threadId) = target, !queueBusy else { return }
        var command = fields
        command["type"] = .string(type)
        command["commandId"] = .string(UUID().uuidString.lowercased())
        command["threadId"] = .string(threadId.localId.rawValue)
        queueBusy = true
        refresh()
        let supervisor = shell.supervisor
        // Send now and steer survive a dropped socket (`resumeThreadQueue`, `promoteQueuedRun`, commands.ts at 6347).
        let resends = ["queued-run.start", "queued-message.promote-to-steer"].contains(type) ? 2 : 0
        Task { [weak self, command] in
            defer { self?.queueBusy = false; self?.refresh() }
            do {
                _ = try await supervisor.resendAfterSocketLoss(maxResends: resends) {
                    try await supervisor.request("orchestration.dispatchCommand", payload: .object(command))
                }
            } catch {
                // T3 only logs these (QueuedRunsControl.tsx:168-245 through useAtomCommand), except Send now.
                self?.report(failure(error), key: nil)
            }
        }
    }

    /// `sendQueuedMessage` (QueuedRunsControl.tsx:175-192): a stopped thread starts the queued run as its
    /// own turn with `queued-run.start`; a running one steers it in.
    private func sendQueued(_ runId: RunId) {
        if panel.queue.state.canSendNow {
            queueCommand("queued-run.start", ["runId": .string(runId.rawValue)]) { .queueSendNow(Self.message($0)) }
        } else {
            promoteToSteer(runId)
        }
    }

    /// Steer now: the server cancels the queued run and steers the same message into the active run.
    private func promoteToSteer(_ runId: RunId) {
        let state = panel.queue.state
        guard let active = state.activeRunId, state.canPromoteToSteer,
              let item = state.items.first(where: { $0.runId == runId }), state.canSend(item) else { return }
        queueCommand("queued-message.promote-to-steer", ["queuedRunId": .string(runId.rawValue), "targetRunId": .string(active.rawValue)]) {
            .queueSendNow(Self.message($0))
        }
    }

    private func beginEdit(_ item: ComposerLogic.QueueState.Item) {
        guard let runId = item.runId, case .thread(let threadId) = target, queuedEdit == nil, !queueBusy,
              ComposerLogic.queuedEditBlockedReason(openQuestionCount: requests.userInputs.count) == nil else { return }
        flushPrompt()
        // The edit opens on the run's model unless its message followed the thread's pick (useQueuedRunEdit.ts:306-312 at 5258).
        let message = projection?.messages.first(where: { $0.id == item.messageId })
        let follows = message?.followsThreadSelection == true
        let runModel = projection?.runs.first(where: { $0.id == runId })?.modelSelection
        // A reply shows above the composer while its message is edited, not as a chip in the text. Only the reply the
        // text still points at (useQueuedRunEdit.ts:296-301 at 5258).
        let referenced = Set(ComposerContext.referencedIds(item.text))
        let reply = (message?.context?["records"]?.arrayValue ?? []).first {
            $0["kind"]?.stringValue == "response" && $0["contextId"]?.stringValue.map(referenced.contains) == true
        }
        // An attachment-only message opens with an empty prompt (`stripAttachmentOnlyBootstrapPrompt`, useQueuedRunEdit.ts:291).
        let sent = item.text.trimmingCharacters(in: .whitespacesAndNewlines) == ComposerAttachmentRules.attachmentOnlyPrompt ? "" : item.text
        let text = reply.flatMap { $0["contextId"]?.stringValue }.map { ComposerReply.draftText(sent, contextId: $0) } ?? sent
        let edit = queuedEdits.begin(thread: threadId, run: runId, text: text, followsThreadSelection: follows,
                                     originalModel: follows ? shellThread?.modelSelection : runModel, reply: reply)
        queuedEdits.setAttachments(threadId, message?.attachments ?? item.message?.attachments ?? [],
                                   records: (message?.context ?? item.message?.context)?["records"]?.arrayValue ?? [])
        fetchQueuedImages(threadId)
        if !follows, let runModel { pickers.store.setExplicitSelection(edit.pickerKey, runModel) } else { pickers.store.didSend(edit.pickerKey) }
        watchQueuedEdit(threadId)
        if let message {
            for record in message.context?["records"]?.arrayValue ?? [] {
                if let id = record["contextId"]?.stringValue { menuState.records[id] = record }
            }
        }
        composer.resetPromptHistory()
        composer.text = text
        pickers.prompt = text
        refresh()
        updateReplyBanner()
        composer.focus()
    }

    /// The server copies of the edited message's images, for its shelf. A tile shows the name until its copy arrives.
    private func fetchQueuedImages(_ threadId: ThreadId) {
        guard let edit = queuedEdits.edit(threadId) else { return }
        for a in edit.originalAttachments where a["type"]?.stringValue == "image" {
            guard let id = a["id"]?.stringValue, queuedImageFiles[id] == nil else { continue }
            Task { [weak self] in
                guard let url = await self?.attachmentSource(id, environmentId: threadId.environmentId), let self,
                      queuedEdits.edit(threadId)?.id == edit.id else { return }
                queuedImageFiles[id] = url
                if queuedEdit?.id == edit.id { syncAttachmentViews() }
            }
        }
    }

    /// The edited message's kept attachments as shelf tiles.
    private var queuedTiles: [ComposerImageShelfView.Tile] {
        guard let edit = queuedEdit else { return [] }
        return edit.existingAttachments.compactMap { a in
            guard let id = a["id"]?.stringValue else { return nil }
            return ComposerImageShelfView.Tile(id: id, name: a["name"]?.stringValue ?? "Attachment", status: .ready,
                                               fileURL: a["type"]?.stringValue == "image" ? queuedImageFiles[id] : nil)
        }
    }

    /// `removeEditingAttachment` (useQueuedRunEdit.ts:390-410 at 5258): local until the save, with its chips.
    private func removeQueuedAttachment(_ id: String) {
        guard let edit = queuedEdit else { return }
        let chips = queuedEdits.removeAttachment(edit.threadId, id: id)
        let prompt = chips.reduce(composer.text) { Self.removingReferences(to: $1, in: $0) }
        if prompt != composer.text { composer.text = prompt; remember(prompt) }
        refresh()
    }

    /// The kept queued attachment a chip of the edit's text points at.
    private func queuedAttachment(contextId: String) -> JSONValue? {
        guard let edit = queuedEdit else { return nil }
        return edit.existingAttachments.first { a in
            a["id"]?.stringValue.flatMap { edit.attachmentContextIds[$0] }?.contains(contextId) == true
        }
    }

    /// Cancel: back to the thread's own prompt (`cancelEditingQueuedRun`).
    private func endEdit() {
        guard let edit = queuedEdit else { return }
        // Nothing reached the server: the message keeps its text and attachments. A save in flight still sends its
        // uploads, so they are released only once it fails (`clearEditDraft`, useQueuedRunEdit.ts:262-270 at 5258).
        if !queuedEdits.isSaving(edit.threadId) { discardStagedAttachments(edit.pickerKey) }
        queuedEdits.end(edit.threadId)
        pickers.store.didSend(edit.pickerKey)
        stopQueuedEditWatch(edit.threadId)
        loadPrompt()
        updateReplyBanner()
    }

    /// Keep observing an edit when navigation closes the panel (queuedRunEdit.ts:143-157, 3814).
    private func watchQueuedEdit(_ id: ThreadId) {
        stopQueuedEditWatch(id)
        guard let editId = queuedEdits.edit(id)?.id, let env = id.environmentId, let session = environments.session(env) else { return }
        let store = ThreadStore(threadId: id.localId, environmentId: env, onChange: {})
        let subscription = UUID()
        queuedEditWatches[id] = session.supervisor.subscribe("orchestration.subscribeThread", keepsRetryingServerFailures: true, payload: {
            ThreadSession.encode(await store.subscribeInput(subscription: subscription))
        }, handler: { [weak self] event in
            guard case .value(let json) = event else { return }
            try await ThreadSession.applyWire(json, to: store, subscription: subscription)
            guard let projection = await store.takeUpdate()?.projection else { return }
            let runs = Set(projection.runs.filter { $0.status == .queued }.map(\.id))
            await MainActor.run {
                guard let self, self.queuedEdits.edit(id)?.id == editId else { return }
                self.settleQueuedEdit(id, runs: runs)
            }
        })
    }

    private func stopQueuedEditWatch(_ id: ThreadId) {
        queuedEditWatches.removeValue(forKey: id)?.cancel()
        queuedEditRuns[id] = nil
    }

    private func settleQueuedEdit(_ id: ThreadId, runs: Set<RunId>) {
        guard queuedEdits.edit(id) != nil else { return }
        queuedEditRuns[id] = runs
        if target == .thread(id), let edit = queuedEdit, questionRequestId == nil {
            queuedEdits.update(edit.threadId, text: composer.text)
        }
        guard let edit = queuedEdits.takeExited(id, queuedRuns: runs) else { return }
        stopQueuedEditWatch(id)
        let key = id.rawValue, saved = prompts[id.rawValue] ?? ""
        // queuedMessageEdit.ts:121-126, 150-154 at 5258: a changed model counts as an edit and moves to the thread's draft.
        let pick = pickers.store.pickedSelection(edit.pickerKey)
        let modelChanged = pick.map { p in edit.originalModel.map { !ComposerSelectionStore.pickMatchesThread(p, $0) } ?? true } ?? false
        pickers.store.didSend(edit.pickerKey)
        // The message's attachments left with the run, so their chips leave the recovered text; what the edit added
        // and its removals count as edits (queuedMessageEdit.ts:106-150 at 5258).
        let staged = draftAttachments.removeValue(forKey: edit.pickerKey) ?? []
        let boundChips = edit.attachmentContextIds.values.joined()
        let recovered = boundChips.reduce(edit.text) { Self.removingReferences(to: $1, in: $0) }
        let original = boundChips.reduce(edit.originalText) { Self.removingReferences(to: $1, in: $0) }
        let recovery = ComposerFeedback.recoverQueuedEdit(edited: recovered, original: original,
                                                          threadPrompt: replyTargets[key] == nil ? saved : "reply",
                                                          modelChanged: modelChanged || edit.replyChanged || !staged.isEmpty
                                                              || !edit.removedAttachments.isEmpty)
        // The added attachments move with the text when nothing is still uploading under the edit's key.
        let settled = staged.allSatisfy { if case .uploading = $0.status { false } else { true } }
        if recovery == .kept, settled, !staged.isEmpty, draftAttachments[key]?.isEmpty ?? true {
            draftAttachments[key] = staged
            persistDraftAttachments()
        } else if !staged.isEmpty {
            draftAttachments[edit.pickerKey] = staged
            discardStagedAttachments(edit.pickerKey)
        }
        if recovery == .kept {
            prompts[key] = recovered
            // The edit's reply moves to the thread's draft with its text (`moveComposerContent`).
            if let reply = edit.reply { replyTargets[key] = reply }
            if modelChanged, let pick { pickers.store.setExplicitSelection(key, pick) }
            scheduleSave()
        }
        if target == .thread(id), questionRequestId == nil { loadPrompt(); updateReplyBanner() }
        if recovery != .clean { report(.queuedEditLeft(kept: recovery == .kept), key: nil) }
    }

    /// Enter while editing saves with `queued-run.edit` and keeps the edit open on failure.
    /// `steer`: Cmd+Enter or ⌘-click resolved to a steer, so the saved run then goes into the running turn,
    /// as its row's "Send now" would (`steerSavedRun`, useQueuedRunEdit.ts:350-374 at 4928, #37507).
    private func saveEdit(_ edit: QueuedEdit, text: String, steer: Bool = false) {
        guard let shell, !queueBusy, let claim = queuedEdits.startSave(edit.threadId) else { return }
        // The reply goes back in front of the text, as a send leads with it (useQueuedRunEdit.ts:173 at 5258).
        var text = text
        if let reply = claim.reply, let id = reply["contextId"]?.stringValue {
            menuState.records[id] = reply
            text = ComposerReply.prompt(text, replyingTo: reply)
        }
        var fields: [String: JSONValue] = [
            "type": .string("queued-run.edit"), "commandId": .string(UUID().uuidString.lowercased()),
            "threadId": .string(edit.threadId.localId.rawValue), "runId": .string(edit.runId.rawValue), "text": .string(text),
        ]
        // The attachments replace the message's: the kept ones, then the new (useQueuedRunEdit.ts:150-196 at 5258).
        let promptRecords = ComposerContext.messageContext(prompt: text, records: contextRecords(for: text))?["records"]?.arrayValue ?? []
        let hasAttachments = !claim.existingAttachments.isEmpty || !(draftAttachments[edit.pickerKey] ?? []).isEmpty
        if text.isEmpty, hasAttachments { text = ComposerAttachmentRules.attachmentOnlyPrompt }
        fields["text"] = .string(text)
        // The model goes along unless the message follows the thread and the edit made no pick (useQueuedRunEdit.ts:505-508 at 5258).
        if !edit.followsThreadSelection || pickers.store.drafts[edit.pickerKey]?.explicit == true,
           pickers.draftKey == edit.pickerKey, let selection = pickers.current.modelSelection {
            fields["modelSelection"] = ThreadSession.encode(selection)
        }
        queueBusy = true
        refresh()
        let supervisor = shell.supervisor
        let key = draftKey, baseFields = fields
        Task { [weak self] in
            guard let self else { return }
            // New uploads finish first (`awaitAttachmentUploads`, useQueuedRunEdit.ts:136-141).
            let staged = await settledStagedUploads(edit.pickerKey)
            let failSave = { [weak self] (message: String?) in
                guard let self else { return }
                queueBusy = false
                _ = queuedEdits.finishSave(claim, succeeded: false)
                // A cancelled edit's uploads have no one left to send them.
                if !queuedEdits.isOpen(claim), queuedEdit?.pickerKey != edit.pickerKey { discardStagedAttachments(edit.pickerKey) }
                if let message, let key { threadErrors.set(key, message) }
                if let runs = queuedEditRuns[edit.threadId] { settleQueuedEdit(edit.threadId, runs: runs) }
                refresh()
            }
            // Cancelled while its uploads ran: nothing goes out, and the cancel already released them.
            guard queuedEdits.isOpen(claim) else { return failSave(nil) }
            guard let payload = QueuedRunEdits.savePayload(claim, staged: staged, promptRecords: promptRecords) else {
                return failSave("Retry or remove failed uploads before saving.")
            }
            var fields = baseFields
            fields["attachments"] = .array(payload.attachments)
            if !payload.records.isEmpty { fields["context"] = .object(["version": .number(1), "records": .array(payload.records)]) }
            do {
                _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object(fields))
                if let key { threadErrors.set(key, nil) }
                queueBusy = false
                // The server claimed the new uploads; the timeline shows the local copies until it serves its own.
                for a in staged { if let id = a.attachmentId { sentFiles[id] = a.fileURL } }
                let sent = Set(staged.map(\.id))
                draftAttachments[edit.pickerKey]?.removeAll { sent.contains($0.id) }
                let ended = queuedEdits.finishSave(claim, succeeded: true)
                if ended {
                    pickers.store.didSend(edit.pickerKey)
                    stopQueuedEditWatch(edit.threadId)
                    if target == .thread(edit.threadId) { loadPrompt(); updateReplyBanner() }
                }
                // Anything added during the save, or left by an edit cancelled meanwhile, is released.
                if ended || (!queuedEdits.isOpen(claim) && queuedEdit?.pickerKey != edit.pickerKey) { discardStagedAttachments(edit.pickerKey) }
                if steer, target == .thread(edit.threadId), panel.queue.state.activeRunId != nil { promoteToSteer(edit.runId) }
                refresh()
            } catch {
                failSave(nil)
                if let rpc = error as? RPCClientError, rpc.isTransport { return }
                report(.queuedEditSave, key: key)
            }
        }
    }

    /// Waits until each upload staged under `key` lands or fails, then returns them as they are.
    private func settledStagedUploads(_ key: String) async -> [ComposerAttachment] {
        for a in draftAttachments[key] ?? [] {
            if case .uploading = a.status, let task = attachmentTasks[a.id] { await task.value }
        }
        return draftAttachments[key] ?? []
    }

    /// Drops what an edit staged and deletes the pending uploads (`discardQueuedEditDraft`, queuedMessageEdit.ts:93-104
    /// at 5258). A preparing image's result is thrown away when it lands, and a late upload finds no row to join.
    private func discardStagedAttachments(_ key: String) {
        preparingGenerations[key, default: 0] += 1
        preparingImages[key] = nil
        for a in draftAttachments.removeValue(forKey: key) ?? [] {
            release(a)
            if a.kind == .image, a.fileURL.deletingLastPathComponent().standardizedFileURL == Self.attachmentWorkDirectory.standardizedFileURL {
                try? FileManager.default.removeItem(at: a.fileURL)
            }
        }
    }
}

// MARK: Sidebar draft rows (the sidebar's draft block reads and drives the draft sessions)

extension ComposerController {
    /// Drafts with a prompt, for `SidebarDraftBlock` (Sidebar.tsx:962-1066), and the open draft.
    func syncSidebarDrafts() {
        if let host { host.syncSidebarDrafts(); return }
        // Draft rows show for every environment in the merged shell, each under its own (scoped) project.
        let projects = Set(sidebar?.snapshot?.projects.map(\.id) ?? [])
        let drafts = sessions.values.compactMap { s -> SidebarDraft? in
            guard projects.contains(ProjectId(s.projectId)) else { return nil }
            // The open draft's prompt lives in the editor until the next save.
            let prompt = target == .draft(s) ? composer.text : prompts[s.draftId] ?? ""
            return prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil
                : SidebarDraft(id: s.draftId, projectId: ProjectId(s.projectId), prompt: prompt, createdAt: s.createdAt)
        }
        var active: String?
        if case .draft(let s) = target { active = s.draftId }
        sidebar?.setDrafts(drafts, activeDraftId: active)
    }

    /// A draft row's click: a plain navigation to the draft, which changes nothing in it. False when the
    /// draft or its project is gone.
    @discardableResult
    /// Whether a draft session still exists (it goes once its thread is sent or it is discarded).
    func hasDraft(_ draftId: String) -> Bool { sessions.values.contains { $0.draftId == draftId } }

    func openDraft(_ draftId: String) -> Bool {
        guard let session = sessions.values.first(where: { $0.draftId == draftId }),
              let project = sidebar?.snapshot?.projects.first(where: { $0.id.rawValue == session.projectId }) else { return false }
        if target == .draft(session) { return true }
        showDraft(project, stored: session)
        return true
    }

    /// `discardComposerDraft`: drops the session and its prompt. The open draft's route then has nothing
    /// to show, and like T3's index route the panel lands in a fresh draft for the same project.
    func discardDraft(_ draftId: String) {
        guard let (key, session) = sessions.first(where: { $0.value.draftId == draftId }) else { return }
        sessions[key] = nil
        prompts[draftId] = nil
        sendAfterPreparing[draftId] = nil
        updateHeldSend()
        sendAfterRetry[draftId] = nil
        preparingImages[draftId] = nil
        preparingGenerations[draftId, default: 0] += 1
        pickers.store.didSend(draftId)
        if target == .draft(session), let project = sidebar?.snapshot?.projects.first(where: { $0.id.rawValue == session.projectId }) {
            composer.text = ""
            showDraft(project)
        }
        scheduleSave()
        syncSidebarDrafts()
    }
}

// MARK: Question file answers (questionAttachments.ts, ChatComposer.tsx:5736-5880, ChatView.tsx:10148-10200)

/// One file attached to a question's answer: picked, uploaded through `attachments.createUploadUrl`
/// and the signed upload route, then sent in `attachmentsByQuestionId`.
fileprivate struct QuestionFile {
    let id: String
    let environmentId: String
    let url: URL
    let name: String
    let mimeType: String
    let sizeBytes: Int
    var status: ComposerFileRow.Status
    /// The pending upload the server minted; it becomes the attachment id on submit.
    var attachmentId: String?
    var task: Task<Void, Never>?
    /// A SnapShot: sent as an image with its source, and its local copy is the app's to delete.
    var snapShot = false
    var snapShotSource: JSONValue?

    var type: String { snapShot ? "image" : "file" }
    var row: ComposerFileRow { ComposerFileRow(id: id, name: name, sizeBytes: sizeBytes, status: status) }
    /// `ChatFileAttachment`: `{type, id, name, mimeType, sizeBytes}`, or `ChatImageAttachment` with its `source`.
    var attachment: JSONValue? {
        guard status == .ready, let attachmentId else { return nil }
        var fields: [String: JSONValue] = ["type": .string(type), "id": .string(attachmentId), "name": .string(name),
                                           "mimeType": .string(mimeType), "sizeBytes": .number(Double(sizeBytes))]
        if let snapShotSource { fields["source"] = snapShotSource }
        return .object(fields)
    }
}

/// Upload progress from the URL session, on the main actor.
private final class UploadProgress: NSObject, URLSessionTaskDelegate, Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { report(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}

extension ComposerController {
    /// `PROVIDER_SEND_TURN_MAX_ATTACHMENTS` across one set of answers.
    static let maxQuestionAttachments = 100

    /// Thread, request and question, like `questionAttachmentDraftId`.
    fileprivate static func questionKey(_ threadId: ThreadId, _ requestId: String, _ questionId: String) -> String {
        requestPrefix(threadId, requestId) + questionId
    }
    fileprivate static func requestPrefix(_ threadId: ThreadId, _ requestId: String) -> String { threadId.rawValue + "\u{0}" + requestId + "\u{0}" }

    fileprivate func readCapabilities(_ shell: ShellSession?, environmentId: String) {
        capabilityTasks[environmentId]?.cancel()
        capabilities[environmentId] = nil
        guard let http = shell?.http else { return }
        capabilityTasks[environmentId] = Task { [weak self] in
            guard let descriptor = try? await http.descriptor(), !Task.isCancelled, let self else { return }
            var limit: Int?
            if descriptor.capability("attachmentUploads"), case .number(let max)? = descriptor.capabilities["fileAttachments"]?["maxUploadBytes"] {
                limit = Int(max)
            }
            // `queued-run.start` arrived in Nightly 3486 (96f09c6558) with no capability to read, so the version decides.
            let queuedRunStart = !ServerVersionSkewLogic.serverIsBehind(descriptor.serverVersion, client: "0.1.2-nightly.20261021.3486")
            let compactionSteer = !ServerVersionSkewLogic.serverIsBehind(descriptor.serverVersion, client: "0.1.4-nightly.20261027.3766")
            capabilities[environmentId] = (descriptor.capability("questionAttachments"), limit, descriptor.capability("threadStop"), queuedRunStart, compactionSteer)
            menuState.pullRequestsSupported[environmentId] = descriptor.capability("pullRequests")
            refresh()
            embedded?.menuState.pullRequestsSupported[environmentId] = menuState.pullRequestsSupported[environmentId]
            embedded?.refresh()
        }
    }

    /// The active question's key, when it can take files.
    private var activeQuestionKey: String? {
        guard case .thread(let threadId) = target, let requestId = questionRequestId,
              let question = panel.lazyQuestionPanel.loaded?.session?.progress.activeQuestion else { return nil }
        return Self.questionKey(threadId, requestId, question.id)
    }

    /// Files across one request's questions, against `maxQuestionAttachments` (`countQuestionRequestAttachments`).
    private func questionRequestAttachmentCount(_ requestId: String) -> Int {
        guard case .thread(let threadId) = target else { return 0 }
        let prefix = Self.requestPrefix(threadId, requestId)
        return questionFiles.filter { $0.key.hasPrefix(prefix) }.reduce(0) { $0 + $1.value.count }
    }

    /// The question's file list and the attachment state the answer rules read. Files of requests
    /// that are no longer pending are released (ChatView.tsx:3374-3398).
    fileprivate func syncQuestionFiles() {
        composer.fileRows = activeQuestionKey.map { (questionFiles[$0] ?? []).map(\.row) } ?? []
        guard let session = panel.lazyQuestionPanel.loaded?.session, case .thread(let threadId) = target else { return }
        var states: [String: UserInputSession.AttachmentState] = [:]
        for q in session.request.questions {
            let files = questionFiles[Self.questionKey(threadId, session.request.requestId, q.id)] ?? []
            if !files.isEmpty {
                states[q.id] = .init(count: files.count, blocked: !supportsQuestionAttachments || files.contains { $0.status != .ready })
            }
        }
        panel.lazyQuestionPanel.loaded?.setAttachments(states)
    }

    private func releaseQuestionFiles(_ key: String) {
        for file in questionFiles[key] ?? [] { discard(file) }
        questionFiles[key] = nil
    }

    /// `returnUnsentAnswersToThreadDraft` (questionAttachments.ts:186-215 at 5258): the question's files and screenshots
    /// move to the thread's draft, `draft`, not to a queued edit the composer may show. An upload still running starts
    /// again from the draft. A screenshot still preparing finds the question closed and lands in the draft itself
    /// (`attachSnapShot`), so each picture ends up in one place.
    private func returnQuestionFiles(_ key: String, to draft: String) {
        let files = questionFiles.removeValue(forKey: key) ?? []
        guard !files.isEmpty else { return }
        let incoming = files.map { file in
            var a = ComposerAttachment(id: file.id, kind: file.snapShot ? .image : .file, name: file.name, mimeType: file.mimeType,
                                       sizeBytes: file.sizeBytes, fileURL: file.url, status: file.status, attachmentId: file.attachmentId,
                                       environmentId: file.environmentId)
            a.snapShotSource = file.snapShotSource
            return a
        }
        let draftCount = (draftAttachments[draft]?.count ?? 0) + (preparingImages[draft] ?? 0)
        let kept = ComposerAttachmentRules.returningQuestionFiles(incoming, draftCount: draftCount).kept
        let keptIds = Set(kept.map(\.id))
        for file in files {
            if !keptIds.contains(file.id) { discard(file); continue }
            // A ready upload moves with its server copy; any other is cancelled and its pending copy deleted.
            guard kept.first(where: { $0.id == file.id })?.status != .ready else { continue }
            file.task?.cancel()
            if let id = file.attachmentId, let supervisor = environments.session(file.environmentId)?.supervisor {
                Task { _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(id)])) }
            }
        }
        draftAttachments[draft, default: []].append(contentsOf: kept)
        for a in kept where a.status != .ready { startUpload(a.id, key: draft) }
        persistDraftAttachments()
        refresh()
    }

    /// `setQuestionAttachmentsAside` (questionAttachments.ts:337-365 at 6360): an option replaced the custom answer, so
    /// the question's files go to the thread's own draft, which a queued edit on screen doesn't share. Only that
    /// draft's count limits the move (4f6d4e2f3a): a queued edit's attachments live elsewhere. False when it lacks
    /// room for all of them, since a partial move would drop the rest.
    /// ponytail: a SnapShot still preparing for the question lands on it afterwards; move preparing captures too if
    /// that shows up in use.
    private func setQuestionFilesAside(_ questionId: String) -> Bool {
        guard let threadId = openThreadId, let requestId = questionRequestId else { return true }
        let key = Self.questionKey(threadId, requestId, questionId)
        let moving = questionFiles[key]?.count ?? 0
        guard moving > 0 else { return true }
        let draft = threadId.rawValue
        guard ComposerAttachmentRules.hasRoom(draftCount: (draftAttachments[draft]?.count ?? 0) + (preparingImages[draft] ?? 0), adding: moving) else {
            toast(.error, "The attachment limit has been reached.")
            return false
        }
        returnQuestionFiles(key, to: draft)
        syncQuestion()
        return true
    }

    /// Cancels an upload and deletes its pending server copy (`releaseAttachmentUpload`; a claimed
    /// upload is no longer pending, so the delete is a no-op).
    private func discard(_ file: QuestionFile) {
        file.task?.cancel()
        if file.snapShot { try? FileManager.default.removeItem(at: file.url) }
        guard let id = file.attachmentId, let supervisor = environments.session(file.environmentId)?.supervisor else { return }
        Task { _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(id)])) }
    }

    private func setThreadError(_ message: String) {
        guard let key = draftKey else { return }
        threadErrors.set(key, message)
        refresh()
    }

    /// The attach button while a question that takes a custom answer is open: an open panel, then
    /// T3's checks (count, empty, size) and an upload per accepted file.
    // ponytail: images go up as plain files without thumbnails, compression or the image type, and there is no paste or drop; add them with the composer's own attachments
    fileprivate func attachToQuestion() {
        guard let requestId = questionRequestId, let session = panel.lazyQuestionPanel.loaded?.session, let key = activeQuestionKey,
              session.progress.activeQuestion?.allowsCustomAnswer == true, supportsQuestionAttachments,
              !responding.contains(requestId), let window = composer.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated { self?.addQuestionFiles(panel.urls, key: key, requestId: requestId) }
        }
    }

    private func addQuestionFiles(_ urls: [URL], key: String, requestId: String) {
        guard let session = panel.lazyQuestionPanel.loaded?.session, session.request.requestId == requestId, case .thread(let threadId) = target else { return }
        var reserved = session.request.questions.reduce(0) { $0 + (questionFiles[Self.questionKey(threadId, requestId, $1.id)]?.count ?? 0) }
        var error: String?
        for url in urls {
            let name = url.lastPathComponent.contains { !$0.isWhitespace } ? url.lastPathComponent : "file"
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if reserved >= Self.maxQuestionAttachments {
                error = "You can attach up to \(Self.maxQuestionAttachments) files per message."
                continue
            }
            guard let limit = fileUploadLimit else { error = "This server does not support file attachments."; continue }
            if size <= 0 { error = "'\(name)' is empty or could not be read."; continue }
            if size > limit { error = Self.tooLargeMessage(name, limit); continue }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let file = QuestionFile(id: UUID().uuidString, environmentId: targetEnvironmentId ?? "", url: url, name: name, mimeType: mime.lowercased(), sizeBytes: size, status: .uploading(0))
            questionFiles[key, default: []].append(file)
            reserved += 1
            upload(file.id, key: key)
        }
        if let error { setThreadError(error) }
        syncQuestion()
    }

    /// `fileAttachmentTooLargeMessage` (packages/client-runtime/src/state/attachments.ts:228-236).
    static func tooLargeMessage(_ name: String, _ limit: Int) -> String {
        let mb = 1024 * 1024
        let size = limit >= mb && limit % mb == 0 ? "\(limit / mb) MB"
            : limit >= 1024 && limit % 1024 == 0 ? "\(limit / 1024) KB" : "\(limit) \(limit == 1 ? "byte" : "bytes")"
        return "'\(name)' exceeds the \(size) attachment limit."
    }

    private func updateFile(_ id: String, key: String, _ change: (inout QuestionFile) -> Void) {
        guard let i = questionFiles[key]?.firstIndex(where: { $0.id == id }) else { return }
        change(&questionFiles[key]![i])
        syncQuestion()
    }

    /// `runUpload` for a question's file (`uploadAttachment` below).
    private func upload(_ id: String, key: String) {
        guard let file = questionFiles[key]?.first(where: { $0.id == id }) else { return }
        guard let shell = environments.session(file.environmentId) else { updateFile(id, key: key) { $0.status = .failed("This connection cannot upload attachments.") }; return }
        let task = Task { [weak self] in
            let result = await Self.uploadAttachment(
                supervisor: shell.supervisor, base: shell.http.baseURL, type: file.type, name: file.name,
                mimeType: file.mimeType, sizeBytes: file.sizeBytes, file: file.url,
                onMinted: { minted in self?.updateFile(id, key: key) { $0.attachmentId = minted } },
                onProgress: { p in
                    self?.updateFile(id, key: key) { f in
                        if case .uploading(let old) = f.status, Int(old * 20) == Int(p * 20) { return }
                        f.status = .uploading(p)
                    }
                })
            switch result {
            case .uploaded: self?.updateFile(id, key: key) { $0.status = .ready }
            case .failed(let reason): self?.updateFile(id, key: key) { $0.status = .failed(reason) }
            case .cancelled: break
            }
        }
        updateFile(id, key: key) { $0.task = task }
    }


    private func fileKey(_ id: String) -> String? { questionFiles.first { $0.value.contains { $0.id == id } }?.key }

    fileprivate func removeQuestionFile(_ id: String) {
        guard let key = fileKey(id), let i = questionFiles[key]?.firstIndex(where: { $0.id == id }) else { return }
        discard(questionFiles[key]!.remove(at: i))
        if questionFiles[key]?.isEmpty == true { questionFiles[key] = nil }
        syncQuestion()
    }

    /// `retryAttachmentUpload`: drop the failed pending copy and upload again.
    fileprivate func retryQuestionFile(_ id: String) {
        guard let key = fileKey(id), let file = questionFiles[key]?.first(where: { $0.id == id }) else { return }
        discard(file)
        updateFile(id, key: key) { $0.attachmentId = nil; $0.task = nil; $0.status = .uploading(0) }
        upload(id, key: key)
    }

    /// `onRespondToUserInput`: every question's files must be uploaded; they ride along in
    /// `attachmentsByQuestionId`.
    fileprivate func submitAnswers(_ payload: JSONValue) {
        guard case .object(var fields) = payload, case .string(let requestId)? = payload["requestId"],
              case .thread(let threadId) = target else { return }
        let prefix = Self.requestPrefix(threadId, requestId)
        var byQuestion: [String: JSONValue] = [:]
        for (key, files) in questionFiles where key.hasPrefix(prefix) && !files.isEmpty {
            let uploaded = files.compactMap(\.attachment)
            guard uploaded.count == files.count else {
                setThreadError("Wait for attachments to finish uploading, or remove failed uploads.")
                return
            }
            byQuestion[String(key.dropFirst(prefix.count))] = .array(uploaded)
        }
        if !byQuestion.isEmpty { fields["attachmentsByQuestionId"] = .object(byQuestion) }
        if case .object(var answers)? = fields["answers"] {
            for (id, answer) in answers {
                guard case .string(let text) = answer else { continue }
                answers[id] = .string(ComposerContext.projectAnswer(text, records: contextRecords(for: text)))
            }
            fields["answers"] = .object(answers)
        }
        respond(.object(fields), failure: ComposerFeedback.Failure.userInput)
    }
}

// MARK: - Menus and chips

/// The composer's `/`, `@`, `$` and `#` menus (ChatComposer.tsx:2550-2930) and the records behind
/// its context chips (composerContextRecords.ts). Rows are built in `ComposerMenus`; this side runs
/// the server calls: `projects.searchEntries` for `@`, `pullRequests.list` for `#`, and
/// `server.refreshProviders` for the workspace's skills and commands.
extension ComposerController {
    struct MenuState {
        /// Context records by id, from picks and pastes. Thread records are also rebuilt from the
        /// shell, so a restored draft keeps its thread chips.
        var records: [String: JSONValue] = [:]
        var peerLinks: [String: (links: [PeerLinkSummary], loadedAt: Date)] = [:]
        var peerLinkTasks: [String: Task<Void, Never>] = [:]
        var paths: (key: String, entries: [(path: String, isDirectory: Bool)])?
        var pathTask: Task<Void, Never>?
        var threadMatches: (environment: String, key: String, threads: [(environmentId: String, thread: ThreadShell)])?
        var threadSearchTask: Task<Void, Never>?
        var pullRequests: (key: String, entries: [ComposerMenus.PullRequestEntry], failed: Bool)?
        var pullRequestTask: Task<Void, Never>?
        /// `#<number>` outside the listed rows: `pullRequests.detail` for it (ChatComposer.tsx:2615-2647), by key and number.
        var exactPullRequest: (key: String, number: Int, entry: ComposerMenus.PullRequestEntry?)?
        var exactPullRequestTask: Task<Void, Never>?
        /// `server.refreshProviders` requests by `env|instance|cwd`, at most one per TTL (5 minutes).
        var workspaceRefresh: [String: Date] = [:]
        /// Workspace snapshot asks still in flight (`isProviderWorkspaceSnapshotScanning`, #28209).
        var workspaceScanning: Set<String> = []
        var pullRequestsSupported: [String: Bool] = [:]
    }

    fileprivate func setUpMenus() {
        let menus = panel.menus
        menus.itemsProvider = { [weak self] trigger in
            self?.menuContent(trigger) ?? ComposerMenuController.Content(items: [], emptyText: "")
        }
        menus.onTriggerChange = { [weak self] trigger in
            if trigger?.kind != .path || trigger?.query.isEmpty == false { self?.browsingThreads = false }
            self?.startSearches(trigger)
        }
        menus.onPick = { [weak self] item in self?.picked(item) }
        menus.onExpandSkill = { [weak self] item, trigger, prompt in self?.expandSkill(item, trigger: trigger, prompt: prompt) }
        composer.chipLook = { [weak self] token in self?.chipLook(token) ?? ComposerChipLook.basic(token) }
        // `modelMentionKeysAtom` (ModelMentionChip.tsx at 4928): a reference chips while the server lists its model.
        composer.knownModel = { [weak self] instance, model in
            self?.serverConfig.providers.contains { $0.instanceId.rawValue == instance && $0.models.contains { $0.slug == model } } ?? false
        }
        composer.recordsForCopy = { [weak self] ids in
            guard let self, let env = targetEnvironmentId else { return nil }
            // `buildContextClipboardFragment` (ChatComposer.tsx:1319-1373): attachment chips copy their
            // record, and the copy remembers their files so another draft can take the bytes.
            let records = contextRecords(for: ids)
            var copied: [String: URL] = [:]
            let out: [JSONValue] = ids.compactMap { id in
                if let record = records[id] { return record }
                guard let a = currentAttachments.first(where: { $0.contextId == id }), !a.needsReattach else { return nil }
                let record = a.clipboardRecord
                if let attachmentId = record["attachmentId"]?.stringValue { copied[attachmentId] = a.fileURL }
                return record
            }
            if !out.isEmpty { ComposerCopiedAttachments.remember(environmentId: env, files: copied) }
            return (out, env)
        }
        composer.onPasteFragment = { [weak self] fragment in self?.importPastedContext(fragment) ?? [:] }
        composer.onTimelineScroll = { [weak self] selector in
            guard let timeline = self?.panel.timeline, !timeline.isHidden else { return false }
            timeline.doCommand(by: selector)
            return true
        }
        // `readThreadShell`: a pasted thread link takes the title of the thread this app has loaded.
        composer.pastedThreadTitle = { [weak self] env, threadId in
            guard let snapshot = self?.sidebar?.snapshot, let link = ThreadLink(href: "t3-thread://v2/\(env)/\(threadId)") else { return nil }
            return ThreadLinkResolution.resolve(link, messageEnvironmentId: env, threads: snapshot.threads + snapshot.archivedThreads)?.title
        }
    }

    // MARK: Inputs

    private var menuProject: ProjectShell? {
        let projectId: ProjectId? = switch target {
        case .draft(let s): ProjectId(s.projectId)
        case .thread: shellThread?.projectId
        case nil: nil
        }
        return sidebar?.snapshot?.projects.first { $0.id == projectId }
    }

    /// `gitCwd`: the thread's worktree, else the project root.
    private var menuCwd: String? { shellThread?.worktreePath ?? menuProject?.workspaceRoot }

    private var menuProvider: ServerProvider? {
        guard let instance = pickers.current.instanceId else { return nil }
        return serverConfig.providers.first { $0.instanceId == instance }
    }

    /// `sourceControlRepositorySelector` (shared/sourceControl.ts:287-300).
    private var menuRepository: String? {
        guard let identity = menuProject?.repositoryIdentity else { return nil }
        if identity.provider == "azure-devops" {
            let segments = (identity.displayName ?? "").split(separator: "/").filter { $0 != "_git" }
            return identity.name.flatMap { $0.isEmpty ? nil : $0 } ?? segments.last.map(String.init)
        }
        if let name = identity.displayName, !name.isEmpty { return name }
        if let owner = identity.owner, let name = identity.name, !owner.isEmpty, !name.isEmpty { return "\(owner)/\(name)" }
        return nil
    }

    /// T3 3814, client-runtime/src/composerThreadItems.ts:39-75 and state/peerLinks.ts:35-57.
    /// Read the list on demand; no idle timer probes linked machines.
    private var composerOffersLinks: Bool {
        guard let env = targetEnvironmentId, let config = serverConfigs[env] else { return false }
        return PeerLinks.offered(capabilities: config.capabilities, settings: config.settings.raw, policy: config.policy)
    }

    private var composerLinkedNames: [String: String] {
        guard composerOffersLinks, let env = targetEnvironmentId else { return [:] }
        let labels = Dictionary(environments.environmentIds.compactMap { id in environments.label(id).map { (id, $0) } }, uniquingKeysWith: { _, b in b })
        return PeerLinks.names(menuState.peerLinks[env]?.links ?? [], labels: labels)
    }

    /// After an answered link request, the machine @-mentions read the links again.
    func peerLinksChanged(_ env: String) {
        menuState.peerLinks[env] = nil
        if targetEnvironmentId == env { loadComposerPeerLinks() }
    }

    private func loadComposerPeerLinks() {
        guard composerOffersLinks, let env = targetEnvironmentId, let session = environments.session(env),
              menuState.peerLinkTasks[env] == nil,
              menuState.peerLinks[env].map({ Date().timeIntervalSince($0.loadedAt) >= 30 }) ?? true else { return }
        menuState.peerLinkTasks[env] = Task { [weak self] in
            let links = (try? PeerLinkSummary.list(try await session.supervisor.request("peerLinks.list", payload: .object([:])))) ?? []
            guard !Task.isCancelled, let self, environments.session(env) === session else { return }
            menuState.peerLinkTasks[env] = nil
            menuState.peerLinks[env] = (links, Date())
            if targetEnvironmentId == env {
                if panel.menus.isOpen { panel.menus.reload() }
                composer.refreshChips()
            }
        }
    }

    private var menuThreads: [ComposerMenus.ThreadCandidate] {
        guard let env = targetEnvironmentId else { return [] }
        let linked = composerLinkedNames
        // composerThreadItems.ts:49-54 at 5258 (#38323): this thread's own side chats, once they have a message, since
        // closing an unused one deletes it.
        let parent: String? = if case .thread(let id) = target { id.localId.rawValue } else { nil }
        func ownSideChat(_ t: ThreadShell, owner: String) -> Bool {
            t.lineage.sideChat == true && owner == env && parent != nil && t.lineage.parentThreadId?.rawValue == parent && t.latestUserMessageAt != nil
        }
        var candidates = (sidebar?.snapshot?.threads ?? []).compactMap { t -> ComposerMenus.ThreadCandidate? in
            guard let owner = t.id.environmentId, owner == env || linked[owner] != nil else { return nil }
            // 6316 composerThreadItems.ts:95: a moved thread's copy is not a target.
            guard t.handoff?.state != .departed else { return nil }
            return .init(id: t.id.rawValue, title: t.title, updatedAt: t.updatedAt.raw, archived: t.archivedAt != nil,
                         machine: owner == env ? nil : linked[owner], isSubagent: !t.lineage.isListed, isOwnSideChat: ownSideChat(t, owner: owner))
        }
        let known = Set(candidates.map(\.id))
        if let matches = menuState.threadMatches, matches.environment == env {
            candidates += matches.threads.filter { !known.contains($0.thread.id.scoped(to: $0.environmentId).rawValue) }.map { m in
                .init(id: m.thread.id.scoped(to: m.environmentId).rawValue, title: m.thread.title, updatedAt: m.thread.updatedAt.raw,
                      archived: m.thread.archivedAt != nil, machine: m.environmentId == env ? nil : linked[m.environmentId],
                      isSubagent: !m.thread.lineage.isListed, isOwnSideChat: ownSideChat(m.thread, owner: m.environmentId))
            }
        }
        return candidates
    }

    private var currentThreadScopedId: String? {
        guard case .thread(let id) = target else { return nil }
        return id.rawValue
    }

    private var currentThreadLocalId: String? {
        guard case .thread(let id) = target else { return nil }
        return EnvironmentScope.localId(of: id.rawValue)
    }

    private func pathKey(_ query: String) -> String? {
        guard let env = targetEnvironmentId, let cwd = menuCwd else { return nil }
        return "\(env)|\(cwd)|\(query.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// Numbers and an empty query list the project's pull requests; text asks the host.
    private func pullRequestKey(_ query: String) -> String? {
        guard let env = targetEnvironmentId, let project = menuProject else { return nil }
        let text = query.allSatisfy(\.isNumber) ? "" : query
        return "\(env)|\(project.id.rawValue)|\(text)"
    }

    // MARK: Rows

    private func menuContent(_ trigger: ComposerTrigger) -> ComposerMenuController.Content {
        let provider = menuProvider
        let providerKey = provider?.instanceId.rawValue ?? ""
        let cwd = menuCwd
        switch trigger.kind {
        case .slashCommand:
            // `/compact` only when the prompt is the command alone, with no attachments, on a thread that can
            // compact (`compactSlashCommandAvailable`, ChatComposer.tsx:2576-2585). Inline contexts live in
            // the prompt, so an otherwise empty prompt has none.
            let text = composer.displayText as NSString
            let before = text.substring(to: trigger.rangeStart), after = text.substring(from: trigger.rangeEnd)
            let compact = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !compactUnavailable && currentAttachments.isEmpty
            let items = ComposerMenus.slashItems(trigger: trigger, provider: providerKey, commands: provider?.slashCommands(cwd: cwd) ?? [],
                                                 skills: provider?.skills(cwd: cwd) ?? [],
                                                 showSkills: ClientSettingsStore.shared.current.bool("showSkillsInSlashMenu"),
                                                 compactAvailable: compact, freshSessionAvailable: freshSessionCommandAvailable,
                                                 sideChat: sideChatSlash?(), textBefore: before,
                                                 nativeCommandsShadowSkills: provider?.driver == "antigravity")
            return .init(items: items, emptyText: ComposerMenus.emptyText(kind: .slashCommand, loading: workspaceSkillsScanning))
        case .skill:
            let items = ComposerMenus.skillItems(query: trigger.query, provider: providerKey, skills: provider?.skills(cwd: cwd) ?? [])
            return .init(items: items, emptyText: ComposerMenus.emptyText(kind: .skill, loading: workspaceSkillsScanning))
        case .path:
            let threads = ComposerMenus.threadItems(query: trigger.query, threads: menuThreads,
                                                    excluding: currentThreadScopedId, browse: browsingThreads)
            // "+" > Threads: a bare `@` lists the newest threads alone, until the token changes.
            if browsingThreads, trigger.query.isEmpty {
                return .init(items: threads, emptyText: "No threads found.")
            }
            let key = pathKey(trigger.query)
            // A new query keeps the last entries from the same folder until its answer arrives (3fcd749fec,
            // queries.ts:353-377 at 6360).
            let entries = menuState.paths.map { ComposerMenus.shownPathEntries(key: key, source: pathKey(""), last: $0) } ?? []
            let loading = key != nil && menuState.paths?.key != key
            let machines = composerOffersLinks ? ComposerMenus.environmentItems(query: trigger.query,
                environments: environments.environmentIds.compactMap { id in
                    environments.label(id).map { .init(id: id, label: $0, machine: environments.machine(id) ?? "server") }
                },
                linked: composerLinkedNames.sorted { $0.key < $1.key }.map { .init(id: $0.key, label: $0.value) },
                excluding: targetEnvironmentId ?? "") : []
            // Models follow threads and machines, before files (useComposerMenuItems.ts:237-241 at 4928).
            let models = ComposerModelMentions.items(query: trigger.query, entries: pickers.context.catalog.entries)
            // Other projects on this machine, after models and before files (useComposerMenuItems.ts:254-262 at 6316).
            let projects = ComposerMenus.projectItems(query: trigger.query, projects: (sidebar?.snapshot?.projects ?? []).compactMap { p in
                guard let env = targetEnvironmentId, p.id.environmentId == env else { return nil }
                return .init(id: p.id.rawValue, title: p.title, workspaceRoot: p.workspaceRoot, archived: p.archivedAt != nil, isScratch: isScratch(p))
            })
            return .init(items: machines + threads + models + projects + ComposerMenus.pathItems(entries), emptyText: ComposerMenus.emptyText(kind: .path, loading: loading))
        case .pullRequest:
            let env = targetEnvironmentId ?? ""
            let linked = ThreadPullRequests.visible(shellThread?.pullRequests ?? [])
            let available = menuState.pullRequestsSupported[env] == true && menuProject != nil && menuRepository != nil
            let key = pullRequestKey(trigger.query)
            let listed = menuState.pullRequests.flatMap { $0.key == key ? $0 : nil }
            let exact = menuState.exactPullRequest.flatMap { $0.key == key && String($0.number) == trigger.query ? $0.entry : nil }
            let listedEntries = listed?.entries ?? []
            let entries = exact.map { e in [e] + listedEntries.filter { $0.reference.number != e.reference.number } } ?? listedEntries
            let linkedEntries = linked.map { link -> ComposerMenus.PullRequestEntry in
                let snapshot = link.snapshot
                let pr = PullRequestReference(number: link.number, title: snapshot?.title ?? "#\(link.number)", url: link.url,
                    headBranch: snapshot?.headBranch ?? "", baseBranch: snapshot?.baseBranch ?? "",
                    state: snapshot?.state.rawValue ?? "open", isDraft: snapshot?.isDraft ?? false)
                return .init(reference: pr, repository: link.repository, authorLogin: nil, updatedAt: snapshot?.updatedAt?.raw ?? "")
            }
            let items = ComposerMenus.pullRequestItems(query: trigger.query, entries: entries, linked: linkedEntries, hostSearched: true)
            return .init(items: items, emptyText: ComposerMenus.emptyText(kind: .pullRequest, loading: available && listed == nil, pullRequestsAvailable: available || !linked.isEmpty, pullRequestsFailed: listed?.failed == true,
                                                                           query: trigger.query))
        }
    }

    // MARK: Searches

    private func startSearches(_ trigger: ComposerTrigger?) {
        if trigger?.kind != .path {
            menuState.threadSearchTask?.cancel()
            menuState.threadMatches = nil
        }
        guard let trigger, let shell else {
            menuState.pathTask?.cancel()
            menuState.threadSearchTask?.cancel()
            menuState.pullRequestTask?.cancel()
            return
        }
        let supervisor = shell.supervisor
        switch trigger.kind {
        case .path:
            loadComposerPeerLinks()
            menuState.pathTask?.cancel()
            let query = trigger.query.trimmingCharacters(in: .whitespacesAndNewlines)
            searchMenuThreads(query, shell: shell)
            // A bare `@` lists the workspace's files too (#36435, useProjectPathSearch `allowEmptyQuery` at 4928).
            guard let cwd = menuCwd, let key = pathKey(query), menuState.paths?.key != key else { return }
            menuState.pathTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ComposerMenus.pathSearchDebounce))
                guard !Task.isCancelled else { return }
                let payload: JSONValue = .object(["cwd": .string(cwd), "query": .string(query), "limit": .number(Double(ComposerMenus.pathSearchLimit))])
                let reply = try? await supervisor.request("projects.searchEntries", payload: payload)
                guard !Task.isCancelled, let self else { return }
                var entries: [(path: String, isDirectory: Bool)] = []
                if case .array(let list)? = reply?["entries"] {
                    entries = list.compactMap { e in e["path"]?.stringValue.map { ($0, e["kind"]?.stringValue == "directory") } }
                }
                menuState.paths = (key, entries)
                panel.menus.reload()
            }
        case .pullRequest:
            menuState.pullRequestTask?.cancel()
            guard menuState.pullRequestsSupported[targetEnvironmentId ?? ""] == true, let project = menuProject,
                  let repository = menuRepository, let key = pullRequestKey(trigger.query) else { return }
            let text = trigger.query.allSatisfy(\.isNumber) ? "" : trigger.query
            let projectId = EnvironmentScope.localId(of: project.id.rawValue)
            // Numbers share the listed rows; a new number may still need its own lookup.
            if menuState.pullRequests?.key == key {
                lookUpExactPullRequest(trigger.query, key: key, projectId: projectId, repository: repository, supervisor: supervisor)
                return
            }
            menuState.pullRequestTask = Task { [weak self] in
                if !text.isEmpty { try? await Task.sleep(for: .seconds(ComposerMenus.pullRequestDebounce)) }
                guard !Task.isCancelled else { return }
                var input: [String: JSONValue] = ["state": .string("all"), "projectId": .string(projectId),
                                                  "limit": .number(Double(ComposerMenus.pullRequestListLimit))]
                if !text.isEmpty { input["query"] = .string(text) }
                let reply = try? await supervisor.request("pullRequests.list", payload: .object(input))
                guard !Task.isCancelled, let self else { return }
                menuState.pullRequests = (key, Self.pullRequestEntries(reply, projectId: projectId, repository: repository, query: text),
                                          reply == nil || Self.listFailed(reply, projectId: projectId))
                panel.menus.reload()
                lookUpExactPullRequest(trigger.query, key: key, projectId: projectId, repository: repository, supervisor: supervisor)
            }
        case .slashCommand, .skill:
            break
        }
    }

    /// Omitted settled threads remain available to `@`, without filling the shell on connect.
    /// T3 5b35402623, contracts/orchestrationV2.ts:3440-3462 (`titlesOnly`).
    /// Searched here and on the linked machines `@` lists (#37243, useComposerMenuItems.ts:126-132 at 4928).
    private func searchMenuThreads(_ query: String, shell: ShellSession) {
        menuState.threadSearchTask?.cancel()
        guard !query.isEmpty, let env = targetEnvironmentId else {
            menuState.threadMatches = nil
            return
        }
        let targets = ([env] + composerLinkedNames.keys.sorted()).compactMap { id in
            environments.session(id).flatMap { $0.omissions.omitOlderSettled ? (id, $0) : nil }
        }
        let key = "\(env)|\(targets.map(\.0).joined(separator: ","))|\(query)"
        guard !targets.isEmpty else {
            menuState.threadMatches = nil
            return
        }
        guard menuState.threadMatches?.key != key else { return }
        menuState.threadSearchTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ComposerMenus.pathSearchDebounce)) } catch { return }
            var found: [(environmentId: String, thread: ThreadShell)] = []
            for (id, session) in targets {
                let generation = await session.store.generation
                guard let cut = await session.store.snapshot?.olderSettled else { continue }
                let payload: JSONValue = .object(["query": .string(query), "titlesOnly": .bool(true),
                                                  "olderSettledBefore": .string(cut.before)])
                guard let json = try? await session.supervisor.request("orchestration.searchThreads", payload: payload),
                      generation == (await session.store.generation),
                      let result = try? json.decode(as: ThreadSearchResult.self) else { continue }
                found += (result.threads ?? []).map { (id, $0) }
            }
            guard !Task.isCancelled, let self, targetEnvironmentId == env, self.shell === shell else { return }
            menuState.threadMatches = (env, key, found)
            panel.menus.reload()
        }
    }

    /// `#<n>` that the listed rows lack: `pullRequests.detail` after the number settles for 180 ms
    /// (`exactPullRequestLookup`). A miss leaves the list as it is.
    private func lookUpExactPullRequest(_ query: String, key: String, projectId: String, repository: String, supervisor: ConnectionSupervisor) {
        menuState.exactPullRequestTask?.cancel()
        guard let number = Int(query), number > 0, menuState.exactPullRequest?.key != key || menuState.exactPullRequest?.number != number,
              menuState.pullRequests?.entries.contains(where: { $0.reference.number == number }) != true else { return }
        menuState.exactPullRequestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let payload: JSONValue = .object(["projectId": .string(projectId), "repository": .string(repository), "number": .number(Double(number))])
            let reply = try? await supervisor.request("pullRequests.detail", payload: payload)
            guard !Task.isCancelled, let self else { return }
            var entry: ComposerMenus.PullRequestEntry?
            if let d = reply, d["number"]?.intValue == number {
                let isDraft: Bool = if case .bool(let b)? = d["isDraft"] { b } else { false }
                let pr = PullRequestReference(number: number, title: d["title"]?.stringValue ?? "", url: d["url"]?.stringValue ?? "",
                                              headBranch: d["headBranch"]?.stringValue ?? "", baseBranch: d["baseBranch"]?.stringValue ?? "",
                                              state: d["state"]?.stringValue ?? "open", isDraft: isDraft)
                entry = ComposerMenus.PullRequestEntry(reference: pr, repository: d["repository"]?.stringValue ?? repository,
                                                       authorLogin: d["author"]?["login"]?.stringValue, updatedAt: d["updatedAt"]?.stringValue ?? "")
            }
            menuState.exactPullRequest = (key, number, entry)
            if entry != nil { panel.menus.reload() }
        }
    }

    /// `pullRequests.list` rows for this project and repository. With a text query a row stays when
    /// its host searched (`searchesOnHost`) or its own fields match (`matchesPullRequestQuery`).
    private static func pullRequestEntries(_ reply: JSONValue?, projectId: String, repository: String, query: String) -> [ComposerMenus.PullRequestEntry] {
        guard case .array(let list)? = reply?["entries"] else { return [] }
        var searchesOnHost: Set<String> = []
        if case .array(let providers)? = reply?["providers"] {
            for p in providers { if case .bool(true)? = p["searchesOnHost"], let host = p["host"]?.stringValue { searchesOnHost.insert(host) } }
        }
        let repo = repository.trimmingCharacters(in: .whitespaces).lowercased()
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return list.compactMap { e in
            guard e["projectId"]?.stringValue == projectId,
                  e["repository"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() == repo,
                  let n = e["number"]?.intValue else { return nil }
            let isDraft: Bool = if case .bool(let b)? = e["isDraft"] { b } else { false }
            let pr = PullRequestReference(number: n, title: e["title"]?.stringValue ?? "", url: e["url"]?.stringValue ?? "",
                                          headBranch: e["headBranch"]?.stringValue ?? "", baseBranch: e["baseBranch"]?.stringValue ?? "",
                                          state: e["state"]?.stringValue ?? "open", isDraft: isDraft)
            let entry = ComposerMenus.PullRequestEntry(reference: pr, repository: e["repository"]?.stringValue ?? "",
                                                       authorLogin: e["author"]?["login"]?.stringValue, updatedAt: e["updatedAt"]?.stringValue ?? "")
            if !needle.isEmpty, !searchesOnHost.contains(e["host"]?.stringValue ?? "") {
                let fields = "#\(pr.number) \(pr.title) \(entry.repository) \(pr.headBranch) \(entry.authorLogin ?? "")".lowercased()
                if !fields.contains(needle) { return nil }
            }
            return entry
        }
    }

    private static func listFailed(_ reply: JSONValue?, projectId: String) -> Bool {
        guard case .array(let errors)? = reply?["errors"] else { return false }
        return errors.contains { $0["projectId"]?.stringValue == projectId }
    }

    /// The skill and command menus say they are searching while this provider's workspace skills are asked for
    /// (#28209, ChatComposer.tsx and useProviderWorkspaceSnapshotRefresh.ts at 4928).
    private var workspaceSkillsScanning: Bool {
        guard let env = targetEnvironmentId, let cwd = menuCwd, let provider = menuProvider else { return false }
        return menuState.workspaceScanning.contains("\(env)|\(provider.instanceId.rawValue)|\(cwd)")
    }

    /// `server.refreshProviders` for the composer's provider and cwd when the workspace snapshot is
    /// missing or older than its TTL (ChatComposer.tsx:2214-2300). The reply carries the providers.
    fileprivate func refreshWorkspaceSnapshot() {
        guard let shell, let env = targetEnvironmentId, let cwd = menuCwd, let provider = menuProvider else { return }
        let key = "\(env)|\(provider.instanceId.rawValue)|\(cwd)"
        // A fallback snapshot lists another directory's skills because this cwd's folder was missing. Nothing announces
        // the folder's return, so it asks again after the 10s retry cooldown (providerSkills.ts:272-281 at 6360, #58233).
        let fallback = provider.workspaceSnapshot(cwd)?.fallbackCwd != nil
        let ttl: TimeInterval = fallback ? 10 : 5 * 60
        if let last = menuState.workspaceRefresh[key], Date().timeIntervalSince(last) < ttl { return }
        if !fallback, let snapshot = provider.workspaceSnapshot(cwd), !snapshot.isPending,
           let checked = T3Timestamp(snapshot.checkedAt).date, Date().timeIntervalSince(checked) < ttl { return }
        menuState.workspaceRefresh[key] = Date()
        menuState.workspaceScanning.insert(key)
        let supervisor = shell.supervisor
        let payload = workspaceRefreshInput(env: env, instance: provider.instanceId.rawValue, cwd: cwd)
        Task { [weak self] in
            let reply = try? await supervisor.request("server.refreshProviders", payload: payload)
            guard let self else { return }
            menuState.workspaceScanning.remove(key)
            pickers.workspaceModelsScanning = workspaceSkillsScanning
            if panel.menus.isOpen { panel.menus.reload() }
            guard environments.session(env) === shell else { return }
            guard let providers = try? reply?["providers"]?.decode(as: [ServerProvider].self) else {
                menuState.workspaceRefresh.removeValue(forKey: key)
                return
            }
            applyWorkspaceReply(providers, env: env, instance: provider.instanceId.rawValue, cwd: cwd, fresh: false, basis: provider)
            if panel.menus.isOpen { panel.menus.reload() }
            composer.refreshChips()
            // The project's own models join the picker's catalog (#24585). The TTL stamp keeps this from rescanning.
            refresh()
        }
    }

    private func workspaceRefreshInput(env: String, instance: String, cwd: String, fresh: Bool = false) -> JSONValue {
        var fields: [String: JSONValue] = ["instanceId": .string(instance), "cwd": .string(cwd)]
        if fresh { fields["fresh"] = .bool(true) }
        return ProviderWorkspaceSnapshots.refreshInput(.object(fields), capabilities: serverConfigs[env]?.capabilities ?? [])
    }

    private func applyWorkspaceReply(_ providers: [ServerProvider], env: String, instance: String, cwd: String,
                                     fresh: Bool, basis: ServerProvider?) {
        guard var config = serverConfigs[env] else { return }
        if config.capabilities.contains("providerWorkspaceSnapshotsOnDemand") {
            workspaceSnapshots[env, default: ProviderWorkspaceSnapshots()].record(instanceId: ProviderInstanceId(instance), cwd: cwd,
                                                                                 fresh: fresh, providers: providers, basis: basis)
            config = workspaceSnapshots[env]?.merging(config) ?? config
        } else {
            config.providers = providers
        }
        serverConfigs[env] = config
    }

    // MARK: Picks and chips

    /// `:name` picked (ChatComposer.tsx:2497-2545 and 2630-2652 at 6316): read the skill file and replace the token
    /// with its instructions, only if the draft, its prompt and the caret are where the pick left them.
    private func expandSkill(_ item: ComposerMenuItem, trigger: ComposerTrigger, prompt: String) {
        guard case .skill(let name, _, _) = item.kind, let env = targetEnvironmentId, let cwd = menuCwd,
              let key = attachmentKey, !skillReads.contains(key),
              let skill = menuProvider?.skills(cwd: cwd).first(where: { $0.name == name }) else { return }
        skillReads.insert(key)
        let environments = environments
        Task { [weak self] in
            let reply = try? await withThrowingTaskGroup(of: JSONValue?.self) { group in
                group.addTask { try await environments.request(env, "projects.readFile", .object(["cwd": .string(cwd), "relativePath": .string(skill.path)])) }
                group.addTask { try await Task.sleep(for: .seconds(15)); return nil }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
            guard let self else { return }
            skillReads.remove(key)
            guard attachmentKey == key, targetEnvironmentId == env, menuCwd == cwd,
                  composer.isUnchanged(expected: prompt, caretAt: trigger.rangeEnd) else { return }
            guard let reply, let instructions = ComposerMenus.skillInstructions(contents: reply["contents"]?.stringValue ?? "",
                                                                               exists: reply["exists"]?.boolValue ?? true,
                                                                               truncated: reply["truncated"]?.boolValue ?? false) else {
                toast(.error, "Couldn't insert skill instructions. Choose a complete, readable local skill file.", nil)
                return
            }
            composer.replace(NSRange(location: trigger.rangeStart, length: trigger.rangeEnd - trigger.rangeStart), with: instructions + "\n",
                             expected: prompt, caretAt: trigger.rangeEnd)
        }
    }

    private func picked(_ item: ComposerMenuItem) {
        switch item.kind {
        case .builtIn("model"):
            // The token goes and the model picker opens (ChatComposer.tsx:4003-4014).
            DispatchQueue.main.async { [weak self] in self?.pickers.toggleModelPicker() }
        case .providerCommand("usage-limits"):
            // Picking it is the action; the draft keeps nothing of it (ChatComposer.tsx:4026-4033).
            DispatchQueue.main.async { [weak self] in self?.openUsageLimits() }
        case .builtIn("clear"):
            // The token goes and the next message starts a fresh session (ChatComposer.tsx `item.command === "clear"`).
            if let key = draftKey, freshSessionCommandAvailable { armFreshSession(key) }
        case .builtIn(let mode):
            if let key = draftKey { pickers.store.setInteractionMode(key, mode == "plan" ? .plan : .default) }
            updatePickers()
        case .environment(let id, let label, _):
            guard composerOffersLinks, composerLinkedNames[id] != nil else { return }
            let record = ComposerContext.environmentRecord(environmentId: id, label: label)
            if let contextId = record["contextId"]?.stringValue { menuState.records[contextId] = record }
        case .thread(let id, let title):
            guard let env = EnvironmentScope.environmentId(of: id) ?? targetEnvironmentId else { return }
            let record = ComposerContext.threadRecord(threadId: EnvironmentScope.localId(of: id), title: title, environmentId: env)
            if let contextId = record["contextId"]?.stringValue { menuState.records[contextId] = record }
        case .pullRequest(let pr):
            menuState.records[ComposerContext.pullRequestReference(pr).contextId] = ComposerContext.pullRequestRecord(pr)
        default:
            break
        }
    }

    /// The records the prompt's links point at: picked or pasted ones, and threads rebuilt from the
    /// shell (`thread_<id>`).
    fileprivate func contextRecords(for prompt: String) -> [String: JSONValue] {
        contextRecords(for: ComposerContext.referencedIds(prompt))
    }

    fileprivate func contextRecords(for ids: [String]) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for id in ids {
            if let record = menuState.records[id] { out[id] = record; continue }
            if let record = rebuiltThreadRecord(id) { out[id] = record }
        }
        return out
    }

    private func rebuiltThreadRecord(_ contextId: String) -> JSONValue? {
        guard contextId.hasPrefix("thread_"), let env = targetEnvironmentId else { return nil }
        let local = String(contextId.dropFirst("thread_".count))
        guard let thread = sidebar?.snapshot?.threads.first(where: {
            $0.id.localId.rawValue == local && ($0.id.environmentId == env || composerLinkedNames[$0.id.environmentId ?? ""] != nil)
        }), let owner = thread.id.environmentId else { return nil }
        return ComposerContext.threadRecord(threadId: local, title: thread.title, environmentId: owner)
    }

    private func chipLook(_ token: ComposerInlineToken) -> ComposerChipLook {
        if case .context(let kind, let contextId, let label) = token.kind,
           let look = attachmentChipLook(kind: kind, contextId: contextId, label: label) { return look }
        let skills = menuProvider?.skills(cwd: menuCwd) ?? []
        let env = targetEnvironmentId ?? ""
        let threads = sidebar?.snapshot?.threads ?? [], projects = sidebar?.snapshot?.projects ?? []
        var look = ComposerChipLook.look(for: token, skillLabel: { name in
            skills.first { $0.name == name }.map(ProviderSkills.displayName) ?? ProviderSkills.displayName(name: name, displayName: nil)
        }, record: { id in menuState.records[id] ?? rebuiltThreadRecord(id) }, threadTitle: { record in
            // `ThreadContextChip` prefers the live title.
            guard let local = record["threadId"]?.stringValue else { return nil }
            return threads.first { $0.id.rawValue == EnvironmentScope.key(record["environmentId"]?.stringValue ?? env, local) }?.title
        }, threadProject: { record in
            // `ThreadContextChip` shows the thread's project icon (ThreadContextChip.tsx:18, 32-36).
            guard let local = record["threadId"]?.stringValue,
                  let shell = threads.first(where: { $0.id.rawValue == EnvironmentScope.key(record["environmentId"]?.stringValue ?? env, local) }),
                  let project = projects.first(where: { $0.id == shell.projectId }) else { return nil }
            return ProjectIconSource(project)
        }, threadUnreadable: { [composerLinkedNames] record in
            // composerContextPresentation.tsx:492-505 at 5258: neither this machine nor one it links to.
            guard !env.isEmpty, let owner = record["environmentId"]?.stringValue else { return false }
            return owner != env && composerLinkedNames[owner] == nil
        }, environment: { id in (environments.label(id), environments.machine(id)) }, model: { [serverConfig] instance, slug in
            // `modelMentionPresentationAtom`: the model's display name and its instance's driver.
            guard let provider = serverConfig.providers.first(where: { $0.instanceId.rawValue == instance }),
                  let model = provider.models.first(where: { $0.slug == slug }) else { return nil }
            return (ModelNames.display(model), provider.driver)
        })
        // fa2a49fe94: the tooltip's size is the exact file the mention names, read from the thread's checkout.
        if case .mention(let path) = look.kind, !env.isEmpty, let target = ComposerMentionMetadata.target(path: path, cwd: menuCwd) {
            look.statTarget = (env, target)
        }
        return look
    }
}

// MARK: - Attachments

/// `createDelayedStatus` (packages/client-runtime/src/delayedStatus.ts): a status shows once it has
/// lasted 400 ms and then stays at least 400 ms, so a short sync never flashes.
struct DelayedStatus {
    static let showDelay: TimeInterval = 0.4, minVisible: TimeInterval = 0.4
    var key = ""
    var value: ComposerActivityRowView.Phase?
    var shown: ComposerActivityRowView.Phase?
    var shownAt = Date.distantPast
    var timer: DispatchWorkItem?
}

/// The composer's own files and images (ChatComposer.tsx `addComposerAttachments`, :5762-5960):
/// the picker, drops and pastes, T3's checks, image preparation, the upload through
/// `attachments.createUploadUrl` and the signed route, chips, the image shelf and preview, and the
/// sent message's images. Then the prompt stash (promptStashStore.ts, ChatComposer.tsx:4536-5040)
/// and the thread's sync row (ComposerActivityStatus.tsx).
extension ComposerController {
    enum UploadResult { case uploaded(String), failed(String), cancelled }

    /// Test builds keep their own folder, so a test stash never lands in the user's real one.
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CandyWrapper", isDirectory: true)
        guard AppDelegate.isTestBuild, let id = Bundle.main.bundleIdentifier else { return base }
        return base.appendingPathComponent(id, isDirectory: true)
    }
    static var attachmentWorkDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CandyWrapperAttachments", isDirectory: true)
    }
    nonisolated static var attachmentCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CandyWrapper/attachments", isDirectory: true)
    }

    /// `runAttachmentUploadCycle` plus the byte transfer: mint a signed upload URL, POST the file
    /// with its content type and report progress, failing with T3's reasons. A cancel after the
    /// mint deletes the pending upload.
    static func uploadAttachment(supervisor: ConnectionSupervisor, base: URL, type: String, name: String, mimeType: String,
                                 sizeBytes: Int, file: URL, onMinted: @escaping @MainActor (String) -> Void,
                                 onProgress: @escaping @MainActor (Double) -> Void) async -> UploadResult {
        do {
            let minted = try await supervisor.request("attachments.createUploadUrl", payload: .object([
                "type": .string(type), "name": .string(name), "mimeType": .string(mimeType), "sizeBytes": .number(Double(sizeBytes))]))
            guard case .string(let attachmentId)? = minted["attachmentId"], case .string(let relative)? = minted["relativeUrl"],
                  let url = URL(string: relative, relativeTo: base)?.absoluteURL else { return .failed("Upload failed") }
            if Task.isCancelled {
                _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(attachmentId)]))
                return .cancelled
            }
            await onMinted(attachmentId)
            var request = URLRequest(url: url, timeoutInterval: 600)
            request.httpMethod = "POST"
            request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            let progress = UploadProgress { p in Task { @MainActor in onProgress(p) } }
            let (_, response) = try await URLSession.shared.upload(for: request, fromFile: file, delegate: progress)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { return .failed("Upload rejected (\(status))") }
            return .uploaded(attachmentId)
        } catch let error as URLError where error.code == .timedOut {
            return .failed("Upload timed out")
        } catch {
            return Task.isCancelled ? .cancelled : .failed("Upload failed")
        }
    }

    fileprivate func setUpAttachments() {
        composer.onFiles = { [weak self] files in self?.addFiles(files) }
        composer.onPullRequestDropped = { [weak self] pr in
            guard let self else { return false }
            let reference = ComposerContext.pullRequestReference(pr)
            let previous = self.menuState.records[reference.contextId]
            self.menuState.records[reference.contextId] = ComposerContext.pullRequestRecord(pr)
            guard self.composer.insertMentionAtEnd(ComposerContext.reference(reference)) else {
                self.menuState.records[reference.contextId] = previous
                return false
            }
            return true
        }
        composer.onThreadsDropped = { [weak self] ids in self?.dropThreads(ids) ?? false }
        composer.onPasteText = { [weak self] text, bypass in self?.foldPastedText(text, bypass: bypass) ?? false }
        composer.pasteDirectory = Self.attachmentWorkDirectory
        composer.imageShelf.onRemove = { [weak self] id in self?.removeImage(id) }
        composer.imageShelf.onRetry = { [weak self] id in self?.retryAttachment(id) }
        composer.imageShelf.onCopySnapshot = { [weak self] id in await self?.copySnapshot(id) ?? false }
        composer.onOpenChip = { [weak self] source in
            guard let self, let token = ComposerInlineTokens.collect(source + " ").first else { return false }
            let skillName: String? = switch token.kind {
            case .skill(let name): name
            case .context("skill", let id, _): self.menuState.records[id]?["name"]?.stringValue
            default: nil
            }
            // The model chip opens its details (`ModelMentionChip`'s ContextChipPopover, ModelMentionChip.tsx:100-125).
            if case .model(let instance, let slug) = token.kind,
               let provider = self.serverConfig.providers.first(where: { $0.instanceId.rawValue == instance }),
               let model = provider.models.first(where: { $0.slug == slug }) {
                let name = ProviderCatalog([provider]).entries.first?.displayName ?? provider.instanceId.rawValue
                ModelMentionDetailsView.show(label: ModelNames.display(model), provider: model.subProvider ?? name,
                                             source: source, from: self.composer.chipAnchor)
                return true
            }
            if let name = skillName, let skill = self.menuProvider?.skills(cwd: self.menuCwd).first(where: { $0.name == name }) {
                let open: (() -> Void)? = self.openThreadId == nil || skill.path.isEmpty ? nil : { [weak self] in
                    let path = skill.path
                    self?.panel.model.openFile?(FileLinkMeta(filePath: path, targetPath: path, workspaceRelativePath: path,
                        basename: (path as NSString).lastPathComponent, line: nil, column: nil), false)
                }
                SkillDetailsView.show(skill: skill, from: self.composer, onViewInstructions: open)
                return true
            }
            guard case .context(let kind, let contextId, _) = token.kind else { return false }
            // `ThreadContextChip` is a `Link` to the thread (ThreadContextChip.tsx:40-68 at 5258); a thread on a machine
            // the open thread's environment links to reads there read-only, like a message's chip (MarkdownThreadLink.tsx:84-115).
            if kind == "thread", let record = self.menuState.records[contextId],
               let owner = record["environmentId"]?.stringValue, let local = record["threadId"]?.stringValue {
                let via = self.openThreadId?.environmentId
                if let via, owner != via, let label = self.panel.model.linkedEnvironmentLabel?(owner) {
                    self.panel.model.onOpenLinkedThread?(LinkedThreadSurfaceTarget(
                        viaEnvironmentId: via, environmentId: owner, threadId: local, label: label, title: record["title"]?.stringValue))
                } else {
                    self.panel.model.onOpenThread?(ThreadId("t3-thread://v2/\(owner)/\(local)"))
                }
                return true
            }
            if let queued = self.queuedAttachment(contextId: contextId), let id = queued["id"]?.stringValue {
                if queued["type"]?.stringValue == "image" { self.expandQueuedImage(id) } else { self.openSentAttachment(queued, download: false) }
                return true
            }
            guard let attachment = self.currentAttachments.first(where: { $0.contextId == contextId }) else { return false }
            // A file to attach again has nothing to open (composerContextPresentation.tsx:237-242).
            if attachment.needsReattach { return true }
            if attachment.kind == .image { self.expandDraftImage(attachment.id) }
            else { self.expandDraftFile(attachment) }
            return true
        }
        composer.imageShelf.onExpand = { [weak self] id in
            guard let self else { return }
            if let video = currentAttachments.first(where: { $0.id == id && Self.isPreviewableVideo($0) }) { expandDraftFile(video) }
            else { expandDraftImage(id) }
        }
        composer.queuedShelf.onExpand = { [weak self] id in self?.expandQueuedImage(id) }
        composer.queuedShelf.onRemove = { [weak self] id in self?.removeQueuedAttachment(id) }
        panel.model.onOpenAttachment = { [weak self] file, download in self?.openSentAttachment(file, download: download) }
        panel.model.onRollbackCheckpoint = { [weak self] checkpoint, scope in self?.rollBack(checkpointId: checkpoint, scopeId: scope) }
        panel.model.onReplyToResponse = { [weak self] message, projected in self?.replyToResponse(message, projected) }
        panel.model.attachmentMediaURL = { [weak self] id in
            await self?.mediaAttachmentURL(id)
        }
        panel.queue.attachmentMediaURL = panel.model.attachmentMediaURL
        panel.queue.onExpandImage = { [weak self] items, index in self?.presentPreview(items, index: index) }
        // `replacePromptFromHistory` (ChatComposer.tsx, composerPromptHistory.ts at 4928, #31314): a recalled prompt
        // brings its thread and machine records, so its mentions stay chips for the machine they name.
        composer.runsDraftLocally = { [weak self] text in
            guard let self else { return false }
            if case .thread = target, onSideChat != nil, sideChatDisabledReason?() == nil, SideChats.parseCommand(text) != nil { return true }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // `holdsOnlyText`: no attachments, contexts or reply.
            guard currentAttachments.isEmpty, ComposerContext.referencedIds(trimmed).isEmpty,
                  draftKey.flatMap({ replyTargets[$0] }) == nil else { return false }
            // A queued edit saves `/usage-limits` as its text (ChatView.tsx at 6347, #45013).
            return (usageLimitsOffered && queuedEdit == nil && UsageLimitsLogic.isUsageLimitsCommand(trimmed))
                || (pickers.current.entry?.driver == "codex" && pickers.currentMultiple == nil && ComposerLogic.isCodexFeedbackCommand(trimmed))
                || (freshSessionCommandAvailable && ComposerMenus.isClearCommand(trimmed))
        }
        composer.onHistoryRecall = { [weak self] id in
            guard let self, let message = projection.flatMap({ p in TimelineRowsInput(projection: p).entries.lazy.compactMap { entry -> ChatMessage? in
                if case .message(let m, _) = entry.kind, m.id.rawValue == id { return m }
                return nil
            }.first }) ?? optimistic.first(where: { $0.id.rawValue == id }),
                  case .array(let records)? = message.context?["records"] else { return }
            for record in records where ["thread", "environment"].contains(record["kind"]?.stringValue ?? "") {
                if let contextId = record["contextId"]?.stringValue { menuState.records[contextId] = record }
            }
        }
        panel.model.attachmentImage = { [weak self] id, side, cover in
            guard let source = await self?.attachmentSource(id, queued: true) else { return nil }
            return await ComposerImageIO.thumbnail(source, side: side, cover: cover, measurementKey: id)
        }
        // c7a6f43eae: a sent video shows its frame from the local copy while that is still here, as T3 keeps the blob
        // preview through the upload; otherwise AVFoundation reads the signed asset by range, as `preload="metadata"` does.
        panel.model.attachmentVideoFrame = { [weak self] id, side in
            let local = await MainActor.run { self?.sentFiles[id].flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
            if let local { return await ComposerImageIO.videoFrame(local, side: side, cover: false) }
            guard let remote = await self?.mediaAttachmentURL(id) else { return nil }
            return await ComposerImageIO.videoFrame(remote, side: side, cover: false)
        }
        panel.model.onExpandImage = { [weak self] items, index in self?.presentPreview(items, index: index) }
        panel.stashBadge.onToggleMenu = { [weak self] in self?.toggleStashMenu() }
        panel.lazyStashMenu.configure { [weak self] menu in
            menu.imageURL = { [weak self] image in self?.stash.imageURL(image) ?? URL(fileURLWithPath: "/") }
            menu.onRestore = { [weak self] entry in self?.restoreStash(entry) }
            menu.onDelete = { [weak self] entry in self?.deleteStash(entry) }
            menu.onClose = { [weak self] in self?.setStashMenu(false) }
            menu.shortcutLabel = ActiveKeymap.label(for: "composer.stash")
        }
        stash.onChange = { [weak self] in self?.syncStashViews() }
        syncStashViews()
    }

    var currentAttachments: [ComposerAttachment] { attachmentKey.flatMap { draftAttachments[$0] } ?? [] }

    /// Where new attachments go: an open queued edit's own key, else the draft's (`attachmentDraftTarget`,
    /// useQueuedRunEdit.ts:239-240 at 5258). The edit's never persist, since the edit ends with the app.
    private var attachmentKey: String? { queuedEdit?.pickerKey ?? draftKey }

    /// The attachments a key holds, counting an edited queued message's kept ones (`existingAttachmentCount`).
    private func attachmentCount(_ key: String) -> Int {
        (draftAttachments[key]?.count ?? 0) + (queuedEdit?.pickerKey == key ? queuedEdit?.existingAttachments.count ?? 0 : 0)
    }

    /// The composer shows another thread or draft.
    fileprivate func attachmentsTargetChanged() {
        if panel.stashMenuOpen { setStashMenu(false) }
        let key = draftKey ?? ""
        // Only a new target waits for its store's status. Ending a queued edit reloads the same thread's prompt, and its
        // store sends no new status, so a reset here left "Loading messages..." up for good.
        if key != syncStatus.key {
            var phase: ComposerActivityRowView.Phase?
            if case .thread = target { phase = .loading }
            updateSyncPhase(phase, key: key)
        }
        syncAttachmentViews()
    }

    /// The server claimed the uploads. Local captures no longer back a draft.
    private func sentSnapShots(_ attachments: [ComposerAttachment]) {
        SnapShotPendingCapture.removeDeliveredFiles(attachments)
        for attachment in attachments where attachment.snapShotSource != nil {
            if let id = attachment.attachmentId { sentFiles[id] = nil }
        }
        persistDraftAttachments()
    }

    private static let draftAttachmentsKey = "composer.draftAttachments.v1"
    /// Copies of draft images the app owns, per bundle id so test builds keep their own.
    static var draftCopyDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "CandyWrapper")
            .appendingPathComponent("DraftAttachments", isDirectory: true)
    }

    /// Puts back the attachments saved with the drafts (`toHydratedThreadDraft`, composerDraftStore.ts:2510-2546),
    /// then deletes image copies no draft holds any more (sent, stashed or dropped while the app ran).
    private func restoreDraftAttachments(_ defaults: UserDefaults) {
        var records = defaults.data(forKey: Self.draftAttachmentsKey).flatMap { try? JSONDecoder().decode([DraftAttachmentRecord].self, from: $0) }
        if records == nil, let data = defaults.data(forKey: "snapShotPending.v1"),
           let captures = try? JSONDecoder().decode([SnapShotPendingCapture].self, from: data) {
            records = captures.map(DraftAttachmentRecord.init(capture:))
        }
        for record in records ?? [] {
            guard let (attachment, pending) = record.restore(fileExists: { FileManager.default.fileExists(atPath: $0.path) }) else { continue }
            draftAttachments[record.draftKey, default: []].append(attachment)
            if pending != .reattach { restoredUploads[attachment.id] = pending }
            if pending == .verify { unverifiedUploads.insert(attachment.id) }
        }
        let kept = Set(draftAttachments.values.joined().map { $0.fileURL.standardizedFileURL.path })
        let directory = Self.draftCopyDirectory
        Task.detached(priority: .utility) {
            let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for url in urls where !kept.contains(url.standardizedFileURL.path) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Saves every draft's attachments. An image gets a copy the app owns first (APFS clones it), since its
    /// file may be a temporary one or the user's own, which can move.
    private func persistDraftAttachments() {
        var records: [DraftAttachmentRecord] = []
        let directory = Self.draftCopyDirectory
        for key in draftAttachments.keys.sorted() where !key.contains("#queued-edit:") {
            guard var attachments = draftAttachments[key] else { continue }
            var copied = false
            for i in attachments.indices {
                let a = attachments[i]
                if a.kind == .image, a.snapShotSource == nil, a.fileURL.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL {
                    let copy = directory.appendingPathComponent(a.id + "-" + a.fileURL.lastPathComponent)
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    if (try? FileManager.default.copyItem(at: a.fileURL, to: copy)) != nil {
                        attachments[i].fileURL = copy; copied = true
                    }
                }
                records.append(DraftAttachmentRecord(draftKey: key, attachment: attachments[i]))
                if unverifiedUploads.contains(a.id), let id = a.attachmentId { records[records.count - 1].attachmentId = id }
            }
            if copied { draftAttachments[key] = attachments }
        }
        guard records != savedDraftAttachments else { return }
        savedDraftAttachments = records
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.draftAttachmentsKey)
            UserDefaults.standard.removeObject(forKey: "snapShotPending.v1")
        }
    }

    /// `verifyPersistedAttachmentUpload` (packages/client-runtime/src/state/attachments.ts:61-93, attachmentUploadQueue.ts:193-230):
    /// a restored file's upload is ready when the server still mints a URL for it. Pending uploads are swept after
    /// 24 hours, so a missing one asks for the file again; a failed check is retried.
    private func verifyRestoredUpload(_ id: String, key: String) {
        guard let a = draftAttachments[key]?.first(where: { $0.id == id }), let attachmentId = a.attachmentId,
              let shell = environments.session(a.environmentId) else { return }
        let supervisor = shell.supervisor
        updateAttachment(id, key: key) { $0.status = .uploading(0) }
        attachmentTasks[id]?.cancel()
        attachmentTasks[id] = Task { [weak self] in
            var missing = false, failed = false
            do {
                _ = try await supervisor.request("assets.createUrl", payload: .object([
                    "resource": .object(["_tag": .string("attachment"), "attachmentId": .string(attachmentId)])]))
            } catch let error as RPCClientError where error.typedError?.tag == "AssetAttachmentNotFoundError" {
                missing = true
            } catch {
                failed = true
            }
            guard let self, !Task.isCancelled else { return }
            attachmentTasks[id] = nil
            if failed {
                // Checked again on the next connection or by Retry.
                restoredUploads[id] = .verify
                updateAttachment(id, key: key) { $0.status = .failed("Upload failed") }
                return
            }
            unverifiedUploads.remove(id)
            updateAttachment(id, key: key) { a in
                if missing { a.attachmentId = nil; a.needsReattach = true; a.status = .failed("Attach the file again") } else { a.status = .ready }
            }
        }
    }

    fileprivate func syncAttachmentViews() {
        persistDraftAttachments()
        let attachments = currentAttachments
        let hidden = questionRequestId != nil
        // Videos follow the images in the media row with their first frame (`isPreviewableComposerVideo`,
        // composerAttachmentFiles.ts:199-204 at 6360): a draft restored after a relaunch reads the copy kept on disk.
        composer.imageTiles = hidden ? [] : attachments.filter { $0.kind == .image }.map {
            ComposerImageShelfView.Tile(id: $0.id, name: $0.name, status: $0.status, fileURL: $0.fileURL, source: $0.snapShotSource)
        } + attachments.filter(Self.isPreviewableVideo).map {
            ComposerImageShelfView.Tile(id: $0.id, name: $0.name, status: $0.status, fileURL: $0.fileURL, video: true)
        }
        composer.queuedTiles = hidden ? [] : queuedTiles
        composer.attachmentCount = questionRequestId == nil ? attachments.count : 0
        if attachments != chipAttachments {
            chipAttachments = attachments
            composer.refreshChips()
        }
        syncStashViews()
    }

    private func updateAttachment(_ id: String, key: String, _ change: (inout ComposerAttachment) -> Void) {
        guard let i = draftAttachments[key]?.firstIndex(where: { $0.id == id }) else {
            // The upload belongs to a message already sent: keep its outcome for the dispatch waiting on it.
            guard sendingUploads[id] != nil else { return }
            change(&sendingUploads[id]!)
            if case .uploading = sendingUploads[id]!.status { return }
            for waiter in sendingUploadWaiters.removeValue(forKey: id) ?? [] { waiter.resume() }
            return
        }
        change(&draftAttachments[key]![i])
        persistDraftAttachments()
        if key == attachmentKey { refresh() }
    }

    /// The paperclip: a question's answer takes the files while one is open, else the draft does.
    fileprivate func attachPressed() {
        if questionRequestId != nil { attachToQuestion(); return }
        if ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark) { openPlusMenu(); return }
        guard canPickFolder else { pickFiles(); return }
        // `ComposerAttachButton` (ComposerAttachmentStrip.tsx:805-875 at 6316): Files… or Folder…, from the button's
        // left edge (`MenuPopup align="start"`, :861).
        var placement = PopupPlacement.menu
        placement.align = .start
        MenuPopupView.show([
            MenuItem("Files…", icon: .file) { [weak self] in self?.pickFiles() },
            MenuItem("Folder…", icon: .folder) { [weak self] in self?.pickFolder() },
        ], from: composer.attach, placement: placement)
    }

    /// A folder is a path on this Mac, so only the local environment takes one (ChatComposer.tsx:3821-3833 at 6316).
    private var canPickFolder: Bool { questionRequestId == nil && targetEnvironmentId != nil && targetEnvironmentId == environments.primaryId }

    /// `openAddProvider` (ChatComposer.tsx:1215-1220 at 6316): the wizard over the chat, for the composer's environment.
    private func openAddProvider() {
        guard let env = targetEnvironmentId, let window = composer.window else { return }
        let existing = Set(config(env).flatMap { ServerSettingsValues($0.settings.raw)["providerInstances"].objectValue?.keys.map { $0 } } ?? [])
        presentAddProvider?(env, environments.label(env) ?? env, existing, window)
    }

    /// `pickComposerFolder` (ChatComposer.tsx:3834-3845 at 6316): the picker starts in the project's folder.
    private func pickFolder() {
        guard let window = composer.window, target != nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        if let cwd = menuCwd { picker.directoryURL = URL(fileURLWithPath: cwd, isDirectory: true) }
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = picker.url else { return }
            MainActor.assumeIsolated { self?.addFiles([ComposerIncomingFile(url: url)]) }
        }
    }

    /// Redesign's "+" menu, after Capy's: attach, then what the `@`, `#` and `$` menus insert, each hinted by
    /// its trigger. Capy's side threads, environment variables, people, subagents and devices have no
    /// composer action here, so they stay out.
    private func openPlusMenu() {
        func trigger(_ text: String, threads: Bool = false) -> @MainActor () -> Void {
            { [weak self] in
                guard let self else { return }
                composer.focus()
                browsingThreads = threads
                composer.insertAtCaret(text)
            }
        }
        var items = [ComposerPlusMenuItem("Upload attachment", icon: .paperclip) { [weak self] in self?.pickFiles() }]
        if canPickFolder { items.append(ComposerPlusMenuItem("Reference folder", icon: .folder) { [weak self] in self?.pickFolder() }) }
        items.append(ComposerPlusMenuItem("Threads", icon: .messagesSquare, shortcut: "@", startsGroup: true, action: trigger("@", threads: true)))
        if menuProject != nil { items.append(ComposerPlusMenuItem("Pull requests", icon: .gitPullRequestArrow, shortcut: "#", action: trigger("#"))) }
        if menuProvider?.skills(cwd: menuCwd).isEmpty == false {
            items.append(ComposerPlusMenuItem("Skills", icon: .package, shortcut: "$", action: trigger("$")))
        }
        items.append(ComposerPlusMenuItem("Files", icon: .file, shortcut: "@", action: trigger("@")))
        ComposerPlusMenu.toggle(from: composer.attach, items: items)
    }

    private func pickFiles() {
        guard let window = composer.window, target != nil else { return }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            let urls = picker.urls
            MainActor.assumeIsolated { self?.addFiles(urls.map { ComposerIncomingFile(url: $0) }) }
        }
    }

    /// `addComposerAttachments`: count, type and size checks in order, so concurrent adds see each
    /// other's slots; files get a chip at the caret and upload at once; images are prepared off the
    /// main thread first and get a chip only when the prompt already has prose.
    /// Files dropped on the open thread's sidebar row (`consumePendingFileDrop`, ChatView.tsx:10930-10950).
    func attachDroppedFiles(_ urls: [URL]) { addFiles(urls.map { ComposerIncomingFile(url: $0) }) }

    /// `resolveTarget` (SnapShotCoordinator.tsx:52-71, 251-299): the thread or draft on screen, or the thread
    /// a sent draft became, else the open project's draft (`handleNewThread`, which opens it). Nil without a project.
    /// `question` pins the open question that takes SnapShots at capture start, so a question that opens
    /// later never claims the capture (`resolveSnapShotAttachmentTarget`, SnapShotCoordinator.tsx:73-83).
    var snapShotDestination: (key: String, environment: String, question: String?)? {
        switch target {
        case .thread(let id):
            if let env = id.environmentId { return (queuedEdit?.pickerKey ?? id.rawValue, env, snapShotQuestionKey) }
        case .draft(let s):
            guard let env = ThreadId(s.threadId).environmentId else { break }
            if sessions.values.contains(where: { $0.draftId == s.draftId }) { return (s.draftId, env, nil) }
            if sidebar?.snapshot?.threads.contains(where: { $0.id.rawValue == s.threadId }) == true { return (s.threadId, env, nil) }
        case nil: break
        }
        guard newThread(), case .draft(let session) = target, let env = targetEnvironmentId else { return nil }
        return (session.draftId, env, nil)
    }

    /// The open question's key while it takes SnapShots (`questionTakesSnapShots`, ChatComposer.tsx:1715-1742).
    private var snapShotQuestionKey: String? {
        guard supportsQuestionAttachments, let requestId = questionRequestId, !responding.contains(requestId),
              panel.lazyQuestionPanel.loaded?.session?.progress.activeQuestion?.allowsCustomAnswer != false else { return nil }
        return activeQuestionKey
    }

    /// The capture's draft or thread comes forward after delivery, so its tile is on screen.
    func showSnapShotTarget(_ key: String) {
        guard draftKey != key, attachmentKey != key else { return }
        if sessions.values.contains(where: { $0.draftId == key }) { sidebar?.actions.openDraft(key) } else { openThread?(ThreadId(key)) }
    }

    func snapShotFrame(id: String, key: String) -> CGRect? {
        guard attachmentKey == key, let window = composer.window else { return nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let shelf = composer.imageShelf
        guard let index = shelf.tiles.firstIndex(where: { $0.id == id }), shelf.subviews.indices.contains(index) else { return nil }
        let tile = shelf.subviews[index]
        return window.convertToScreen(tile.convert(tile.bounds, to: nil))
    }

    /// Preserve the draft selected at capture start even if navigation changes during ScreenCaptureKit.
    func attachSnapShot(_ data: Data, source: JSONValue? = nil, destination: (key: String, environment: String, question: String?)) async throws -> String {
        let key = destination.key, env = destination.environment
        let composerFull = { self.attachmentCount(key) + (self.preparingImages[key] ?? 0) >= ComposerAttachmentRules.maxAttachments }
        guard destination.question != nil || !composerFull() else { throw CancellationError() }
        preparingImages[key, default: 0] += 1
        defer { preparingImages[key, default: 1] -= 1; resumeSendAfterPreparing(key) }
        // The pinned question gets the capture while it is still the open one (SnapShotCoordinator.tsx:175-197).
        var question: (key: String, requestId: String)? {
            guard let pinned = destination.question, pinned == snapShotQuestionKey, draftKey == key,
                  let requestId = questionRequestId else { return nil }
            return (pinned, requestId)
        }
        let work = URL.applicationSupportDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "CandyWrapper").appendingPathComponent("SnapShots")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let url = work.appendingPathComponent("snapshot-\(UUID().uuidString).png")
        try data.write(to: url, options: .atomic)
        var keepsSource = false
        defer { if !keepsSource { try? FileManager.default.removeItem(at: url) } }
        let prepared = try await ComposerImageIO.prepare(url, name: "Snapshot.png", mimeType: "image/png",
                                                        maxBytes: ComposerAttachmentRules.maxImageBytes, workDir: work,
                                                        resize: ClientSettingsStore.shared.current.bool("resizeImageAttachments"))
        keepsSource = prepared.url == url
        let snapShotSource = source.flatMap { source in
            ComposerImageIO.pixelSize(prepared.url).map { SnapShotSource.resized(source, width: Int($0.width), height: Int($0.height)) }
        }
        if let question {
            // Only question drafts skip the composer's own attachment checks; the request's cap still holds.
            guard questionRequestAttachmentCount(question.requestId) < Self.maxQuestionAttachments else {
                try? FileManager.default.removeItem(at: prepared.url)
                throw CancellationError()
            }
            var file = QuestionFile(id: UUID().uuidString, environmentId: targetEnvironmentId ?? "", url: prepared.url, name: prepared.name, mimeType: prepared.mimeType,
                                    sizeBytes: prepared.sizeBytes, status: .uploading(0))
            file.snapShot = true
            file.snapShotSource = snapShotSource
            questionFiles[question.key, default: []].append(file)
            upload(file.id, key: question.key)
            syncQuestion()
            return file.id
        }
        // A question that closed during the capture hands it back to the composer, under the composer's cap.
        if destination.question != nil, attachmentCount(key) + (preparingImages[key] ?? 0) > ComposerAttachmentRules.maxAttachments {
            try? FileManager.default.removeItem(at: prepared.url)
            throw CancellationError()
        }
        var attachment = ComposerAttachment(kind: .image, name: prepared.name, mimeType: prepared.mimeType,
                                            sizeBytes: prepared.sizeBytes, fileURL: prepared.url, environmentId: env)
        attachment.snapShotSource = snapShotSource
        // The draft may have been sent while the capture was read.
        let landing = promotedDrafts[key] ?? key
        draftAttachments[landing, default: []].append(attachment)
        persistDraftAttachments()
        startUpload(attachment.id, key: landing)
        refresh()
        return attachment.id
    }

    /// Sidebar threads dropped on the composer (ChatComposer.tsx:4039-4053 at 6360): a thread from a machine the agent
    /// can't read comes in as its transcript file; the rest become thread context references at the caret, once each.
    func dropThreads(_ ids: [ThreadId]) -> Bool {
        guard let env = targetEnvironmentId, !ids.isEmpty else { return false }
        let linked = composerLinkedNames
        let readable = { (id: ThreadId) in id.environmentId == env || linked[id.environmentId ?? ""] != nil }
        for id in ids where !readable(id) { importDroppedThread(id) }
        var known = Set(ComposerContext.referencedIds(composer.text))
        var references: [String] = []
        for id in ids where readable(id) {
            guard let shell = sidebar?.snapshot?.threads.first(where: { $0.id == id }) else { continue }
            let local = id.localId.rawValue
            let record = ComposerContext.threadRecord(threadId: local, title: shell.title, environmentId: id.environmentId ?? env)
            guard let contextId = record["contextId"]?.stringValue, known.insert(contextId).inserted else { continue }
            menuState.records[contextId] = record
            references.append(ComposerContext.reference(ComposerContext.threadReference(threadId: local, title: shell.title)))
        }
        guard !references.isEmpty else { return true }
        // An open question takes the chips into its answer, when it takes typed text (T3 3105 34f845832).
        if questionRequestId != nil, !panel.questionPanel.editorEnabled || panel.questionPanel.isResponding || shell == nil {
            _ = panel.toasts.show(ToastView(title: "Unable to add thread", message: "The composer is busy; try again once it is ready.", kind: .error))
            return true
        }
        composer.insertAtCaret(references.joined(separator: " ") + " ")
        composer.focus()
        return true
    }

    /// `importDroppedThread` (ChatComposer.tsx:3977-4036 and composerThreadImport.ts at 6360): the transcript loads
    /// from the thread's own machine under a reserved attachment slot, then attaches like a dropped file, unless
    /// the composer moved to another draft meanwhile.
    private func importDroppedThread(_ id: ThreadId) {
        guard let key = attachmentKey, let source = id.environmentId, let session = environments.session(source) else {
            toast(.error, "Unable to read the dropped thread", "Check that its environment is connected and up to date, then try again.")
            return
        }
        guard attachmentCount(key) + (preparingImages[key] ?? 0) < ComposerAttachmentRules.maxAttachments else {
            toast(.error, ComposerAttachmentRules.countMessage, nil)
            return
        }
        preparingImages[key, default: 0] += 1
        let loading = panel.toasts.show(ToastView(title: "Loading thread context\u{2026}", kind: .loading), timeout: 0)
        let http = session.http, token = session.token
        Task { [weak self] in
            var reply: Result<JSONValue, Error>
            do { reply = .success(try await http.get(ThreadTranscriptAttachment.path(threadId: id.localId.rawValue), token: token, as: JSONValue.self)) }
            catch { reply = .failure(error) }
            guard let self else { return }
            preparingImages[key, default: 1] -= 1
            defer { resumeSendAfterPreparing(key) }
            panel.toasts.dismiss(loading)
            let active = attachmentKey == key
            switch reply {
            case .success(let json):
                guard active else { return }
                let dir = Self.attachmentWorkDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    guard let file = ThreadTranscriptAttachment.file(environmentId: source, transcript: json) else { throw CocoaError(.fileReadCorruptFile) }
                    let url = dir.appendingPathComponent(file.name)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try file.data.write(to: url)
                    // addFiles applies the size limit and the attachment count, as `stageComposerAttachments` does.
                    addFiles([ComposerIncomingFile(url: url, name: file.name, mimeType: ThreadTranscriptAttachment.mimeType)])
                } catch {
                    toast(.error, "Unable to read the dropped thread", "Check that its environment is connected and up to date, then try again.")
                }
            case .failure(let error):
                guard active else { return }
                let tooLarge = if case EnvironmentHTTPError.status(_, let body?) = error { body.reason == "thread_transcript_too_large" } else { false }
                toast(.error, "Unable to read the dropped thread", tooLarge ? "This thread exceeds the attachment size limit. Try a shorter thread."
                      : "Check that its environment is connected and up to date, then try again.")
            }
        }
    }

    /// A side chat's "Add to chat" (SideThreadPane.tsx:99-108 at 5258, #38323): the side chat's thread record joins
    /// this thread's draft, its reference appended to the end of the prompt (`addThreadContexts` with
    /// `insertAtCaret: false`, composerDraftStore.ts:4216-4256; `inlineContextReferenceReplacement`,
    /// composerContextReferences.ts:44-57). Nothing moves the caret or the focus.
    func addSideChatContext(_ id: ThreadId, title: String) {
        guard case .thread(let parent) = target, let env = parent.environmentId, id.environmentId == env else { return }
        let local = id.localId.rawValue
        let record = ComposerContext.threadRecord(threadId: local, title: title, environmentId: env)
        // The composer shows the draft unless a queued edit or an open question holds it; then only the saved draft changes.
        let showsDraft = queuedEdit == nil && questionRequestId == nil
        if showsDraft { flushPrompt() }
        let text = prompts[parent.rawValue] ?? ""
        guard let contextId = record["contextId"]?.stringValue, !ComposerContext.referencedIds(text).contains(contextId) else { return }
        menuState.records[contextId] = record
        let lead = text.last.map { !$0.isWhitespace } ?? false ? " " : ""
        prompts[parent.rawValue] = text + lead + ComposerContext.reference(ComposerContext.threadReference(threadId: local, title: title)) + " "
        if showsDraft {
            composer.text = prompts[parent.rawValue] ?? ""
            pickers.prompt = composer.text
        }
        scheduleSave()
    }

    /// "Add to chat" from a terminal (`addTerminalContext`, ChatComposer.tsx:6502-6533): a new
    /// excerpt record and its chip at the caret. An open question takes no context.
    func addReviewComment(_ record: JSONValue) {
        guard target != nil, questionRequestId == nil, let id = record["contextId"]?.stringValue else { return }
        let exists = ComposerContext.referencedIds(composer.text).contains(id)
        menuState.records[id] = record
        if exists {
            // A comment that moved to other lines brings a new label, and its chips follow (composerDraftStore.ts, #51484).
            let reference = ComposerContext.reference(ComposerContext.Reference(kind: "review-comment", contextId: id, label: record["label"]?.stringValue ?? "Comment"))
            var text = composer.text as NSString
            for token in ComposerInlineTokens.collect(composer.text).reversed() {
                if case .context(_, id, _) = token.kind, token.source != reference { text = text.replacingCharacters(in: token.range, with: reference) as NSString }
            }
            if composer.text != text as String { composer.text = text as String }
            remember(composer.text); return
        }
        composer.insertAtCaret(ComposerContext.reference(ComposerContext.Reference(kind: "review-comment", contextId: id, label: record["label"]?.stringValue ?? "Comment")) + " ")
        if !panel.rightPanelSheetOpen { focusComposer() }
    }

    /// A pull request task joins the draft (`writeHandoffToComposer`, 4928 usePullRequestActions.ts:319-331):
    /// its prompt after what is there, its chips at the end. False while a question holds the editor.
    @discardableResult
    func appendHandoff(_ task: PullRequestHandoff.Task) -> Bool {
        guard target != nil, questionRequestId == nil else { return false }
        let existing = ComposerContext.referencedIds(composer.text).compactMap { menuState.records[$0] }
            .filter { $0["kind"]?.stringValue == "review-comment" }
        let next = PullRequestHandoff.append(prompt: composer.text, existing: existing, task)
        for r in next.records { if let id = r["contextId"]?.stringValue { menuState.records[id] = r } }
        composer.text = next.prompt
        remember(next.prompt)
        if !panel.rightPanelSheetOpen { focusComposer() }
        return true
    }

    /// The task joins `draftId`'s prompt, when that draft is still the open one.
    // ponytail: a draft the user left before its checkout finished gets no task; write `prompts[draftId]` and its records if that comes up
    func appendHandoff(_ task: PullRequestHandoff.Task, draftId: String) -> Bool {
        guard currentDraft?.draftId == draftId else { return false }
        return appendHandoff(task)
    }

    // MARK: Pull request checkout (6316 usePullRequestActions.ts:400-457, lib/draftWorkspaceDefaults.ts:41-66)

    func trackCheckout(draftId: String, gate: PullRequestCheckoutHandoff.Gate) { pendingCheckouts[draftId] = gate }
    func endCheckout(draftId: String, gate: PullRequestCheckoutHandoff.Gate) {
        if pendingCheckouts[draftId] === gate { pendingCheckouts[draftId] = nil }
    }

    /// The project a draft belongs to now, open or stored.
    func draftProjectId(_ draftId: String) -> String? {
        if let current = currentDraft, current.draftId == draftId { return current.projectId }
        return sessions.values.first { $0.draftId == draftId }?.projectId
    }

    /// `setDraftThreadContext` with the checkout (usePullRequestActions.ts:425-436): only the draft's workspace
    /// changes, so whatever was typed meanwhile stays (#43510, 001fa3e1ba). False once the draft left the project.
    func applyCheckout(draftId: String, projectId: String, branch: String, worktreePath: String?) -> Bool {
        guard draftProjectId(draftId) == projectId else { return false }
        updateDraft(id: draftId) { d in
            d.branch = branch
            d.worktreePath = worktreePath
            d.envMode = worktreePath == nil ? .local : .worktree
        }
        return true
    }

    /// A deleted thread's drafts go with it, its side chats' too (`releaseComposerDraftUploads` and
    /// `clearDraftThread`, 4928 useThreadActions.ts:493-504, 640-649): the prompt, reply target and
    /// attachments, whose uploads are released.
    func clearDrafts(threads ids: [ThreadId]) {
        for id in ids {
            let key = id.rawValue
            for a in draftAttachments.removeValue(forKey: key) ?? [] { release(a) }
            prompts[key] = nil
            replyTargets[key] = nil
            if draftKey == key { composer.text = ""; refresh() }
        }
        persistDraftAttachments()
        scheduleSave()
    }

    /// A moved file comment's new lines; one whose chip the user already removed stays removed.
    func updateReviewComment(_ record: JSONValue) {
        guard let id = record["contextId"]?.stringValue, ComposerContext.referencedIds(composer.text).contains(id) else { return }
        menuState.records[id] = record
        remember(composer.text)
    }

    func deleteReviewComment(_ id: String) {
        composer.text = Self.removingReferences(to: id, in: composer.text)
        menuState.records.removeValue(forKey: id)
        remember(composer.text)
    }

    func addTerminalContext(_ selection: ComposerContext.TerminalSelection) {
        guard target != nil, questionRequestId == nil else { return }
        let id = UUID().uuidString.lowercased()
        let record = ComposerContext.terminalRecord(id: id, selection)
        guard let contextId = record["contextId"]?.stringValue else { return }
        menuState.records[contextId] = record
        composer.insertAtCaret(ComposerContext.reference(ComposerContext.terminalReference(id: id, selection)) + " ")
        // After the terminal takes focus back (T3 focuses the editor on the next frame).
        focusComposer()
    }

    /// `importContextFragment` (useComposerContextImport.ts:292-458): pasted records join the draft
    /// under ids that can't collide with its own, and pasted attachment chips bring their bytes.
    fileprivate func importPastedContext(_ fragment: ComposerContextImport.Fragment) -> [String: String] {
        guard let key = attachmentKey, let env = targetEnvironmentId else { return [:] }
        var existing = menuState.records
        for a in currentAttachments { existing[a.contextId] = a.clipboardRecord }
        let attached = Set(currentAttachments.map(\.fileURL))
        let plan = ComposerContextImport.plan(
            fragment, existing: existing, environmentId: env, linkedEnvironments: Set(composerLinkedNames.keys),
            isQuestion: questionRequestId != nil,
            alreadyAttached: { record in
                guard let source = fragment.sourceEnvironmentId, let id = record["attachmentId"]?.stringValue,
                      let file = ComposerCopiedAttachments.file(environmentId: source, attachmentId: id) else { return false }
                return attached.contains(file)
            })
        menuState.records.merge(plan.records) { $1 }
        if let source = fragment.sourceEnvironmentId {
            for attachment in plan.attachments { importPastedAttachment(attachment, from: source, key: key, environmentId: env) }
        }
        return plan.rewritten
    }

    /// `runAttachmentImport` (useComposerContextImport.ts:157-270): the copied file when this app still
    /// has it, else a download from the environment that holds the upload.
    private func importPastedAttachment(_ attachment: ComposerContextImport.Attachment, from source: String, key: String, environmentId env: String) {
        let fail = { [weak self] (reason: String) -> Void in
            self?.toast(.error, "Couldn't bring \(attachment.name) into this message", "\(reason) Remove the chip or attach the file again.")
        }
        let local = ComposerCopiedAttachments.file(environmentId: source, attachmentId: attachment.attachmentId)
        let work = Self.attachmentWorkDirectory
        // Counted as a preparing image (`pendingDraftWork`), so a send waits for the bytes and the limit counts them.
        preparingImages[key, default: 0] += 1
        let done = { [weak self] in
            self?.preparingImages[key, default: 1] -= 1
            self?.resumeSendAfterPreparing(key)
        }
        Task { [weak self] in
            var file = local
            if file == nil {
                guard let self else { return }
                guard environments.session(source) != nil else {
                    done()
                    return fail("The environment it came from is not connected.")
                }
                file = await attachmentSource(attachment.attachmentId, environmentId: source)
            }
            // A private copy, so removing the chip in either draft never deletes the other's bytes.
            let copy: URL? = await Task.detached {
                guard let file else { return nil }
                try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let dest = work.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
                    .appendingPathComponent(attachment.name.replacingOccurrences(of: "/", with: "_"))
                do {
                    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: file, to: dest)
                    return dest
                } catch { return nil }
            }.value
            guard let self else { return }
            defer { done() }
            guard let copy else {
                return fail(local == nil ? "The original attachment is no longer available." : "Downloading it from the source failed.")
            }
            // The draft these bytes belong to may have been sent or switched away from meanwhile, and a
            // chip the user deleted while they downloaded stays out of the draft (#23447, :197-210).
            guard attachmentKey == key, ComposerContext.referencedIds(composer.text).contains(attachment.contextId) else {
                try? FileManager.default.removeItem(at: copy)
                return
            }
            // This import is still counted in `preparingImages`.
            guard attachmentCount(key) + (preparingImages[key] ?? 1) - 1 < ComposerAttachmentRules.maxAttachments else {
                try? FileManager.default.removeItem(at: copy)
                return fail("The attachment limit has been reached.")
            }
            let size = (try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var added = ComposerAttachment(id: attachment.localId, kind: attachment.kind == "image" ? .image : .file, name: attachment.name,
                                           mimeType: attachment.mimeType, sizeBytes: size, fileURL: copy, environmentId: env)
            added.snapShotSource = attachment.record["source"]
            draftAttachments[key, default: []].append(added)
            startUpload(added.id, key: key)
            refresh()
        }
    }

    /// `copyComposerSnapshot` and `copySnapshot` (ChatComposer.tsx:1374-1386, copySnapshot.ts at 4928): the
    /// image, its chip as text, and the fragment, so another composer pastes the snapshot as a chip.
    private func copySnapshot(_ id: String) async -> Bool {
        guard let a = currentAttachments.first(where: { $0.id == id && $0.kind == .image }), let env = targetEnvironmentId,
              let html = ComposerContext.clipboardHTML(text: a.reference, records: [a.clipboardRecord], environmentId: env) else { return false }
        let url = a.fileURL, isPNG = a.mimeType.lowercased() == "image/png"
        let png: Data? = await Task.detached {
            guard let data = try? Data(contentsOf: url) else { return nil }
            if isPNG { return data }
            return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        }.value
        guard let png else { return false }
        ComposerCopiedAttachments.remember(environmentId: env, files: [a.clipboardRecord["attachmentId"]?.stringValue ?? a.id: url])
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString(a.reference, forType: .string)
        item.setString(html, forType: .html)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([item])
    }

    fileprivate func addFiles(_ files: [ComposerIncomingFile], pastedText: Bool = false) {
        guard !files.isEmpty, let key = attachmentKey, let errorKey = draftKey, let env = targetEnvironmentId else { return }
        if questionRequestId != nil {
            guard let requestId = questionRequestId, let questionKey = activeQuestionKey, supportsQuestionAttachments,
                  panel.lazyQuestionPanel.loaded?.session?.progress.activeQuestion?.allowsCustomAnswer == true, !responding.contains(requestId) else {
                _ = panel.toasts.show(ToastView(title: "This question cannot accept attachments.", kind: .error))
                return
            }
            addQuestionFiles(files.map(\.url), key: questionKey, requestId: requestId)
            return
        }
        let imagesGetChips = !ComposerContext.stripReferences(composer.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var reserved = attachmentCount(key) + (preparingImages[key] ?? 0)
        let limit = fileStagingLimit(env)
        var images: [ComposerIncomingFile] = [], accepted: [ComposerAttachment] = []
        var reattached: [String] = []
        var error: String?
        // `addComposerFolders` (ChatComposer.tsx:5136-5173): dropped or pasted folders become file links at
        // the end, local environment only. A file URL always has a path and the editor is never busy, so
        // T3's other two toasts can't happen here.
        let isFolder = { (file: ComposerIncomingFile) in (try? file.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let folders = files.filter(isFolder)
        if !folders.isEmpty {
            if env != environments.primaryId {
                _ = panel.toasts.show(ToastView(title: "Folders can only be referenced in the local desktop environment", kind: .error))
            } else {
                for folder in folders {
                    let separator = composer.text.isEmpty || composer.text.last?.isWhitespace == true ? "" : " "
                    composer.text += separator + ComposerInlineTokens.fileLink(folder.url.path) + " "
                }
                if queuedEdit == nil { prompts[key] = composer.text; scheduleSave() } else { remember(composer.text) }
            }
            focusComposer()
        }
        for file in files where !isFolder(file) {
            if reserved >= ComposerAttachmentRules.maxAttachments { error = ComposerAttachmentRules.countMessage; continue }
            switch ComposerAttachmentRules.classify(name: file.name, mimeType: file.mimeType) {
            case .unsupportedImage:
                error = ComposerAttachmentRules.unsupportedImageMessage(file.name)
                continue
            case .image:
                var image = file
                if let inferred = ComposerAttachmentRules.imageMimeTypeOverride(name: file.name, mimeType: file.mimeType) { image.mimeType = inferred }
                images.append(image)
            case .file:
                let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])).flatMap { $0.isDirectory == true ? 0 : $0.fileSize } ?? 0
                // A file that can't upload goes in as its path when the agent can read this Mac's disk
                // (`canFallbackLocalFileToPath`, folderDrop.ts:72-85 and useComposerAttachmentIntake.ts:270-292 at 6316).
                // ponytail: no runtime-mode ceiling or limits are ported, add their checks when they are.
                // A file past the usual cap goes in as its path even when a direct route could upload it, which saves the
                // copy, unless it restores an attach-again marker (6347 useComposerAttachmentIntake.ts:266-288).
                let restoresMarker = draftAttachments[key]?.contains(where: {
                    $0.needsReattach && !reattached.contains($0.id)
                        && ComposerAttachmentRules.matchesReattachMarker($0, name: file.name, mimeType: file.mimeType, sizeBytes: size)
                }) == true
                let pathInstead = limit == nil || size > limit! || (size > ComposerAttachmentRules.maxFileBytes && !restoresMarker)
                if size > 0, pathInstead, env == environments.primaryId, pickers.current.runtimeMode == .fullAccess {
                    composer.insertAtCaret(ComposerInlineTokens.fileLink(file.url.path) + " ")
                    continue
                }
                guard let limit else { error = "This server does not support file attachments."; continue }
                if size <= 0 { error = "'\(file.name)' is empty or could not be read."; continue }
                if size > limit { error = ComposerAttachmentRules.tooLargeMessage(file.name, limit); continue }
                // The same file again replaces its attach-again marker in place, chip and all (composerDraftStore.ts:3530-3560).
                if let i = draftAttachments[key]?.firstIndex(where: {
                    $0.needsReattach && !reattached.contains($0.id)
                        && ComposerAttachmentRules.matchesReattachMarker($0, name: file.name, mimeType: file.mimeType, sizeBytes: size)
                }) {
                    draftAttachments[key]![i].needsReattach = false
                    draftAttachments[key]![i].fileURL = file.url
                    draftAttachments[key]![i].mimeType = file.mimeType
                    draftAttachments[key]![i].status = .uploading(0)
                    draftAttachments[key]![i].environmentId = env
                    reattached.append(draftAttachments[key]![i].id)
                    continue
                }
                var attachment = ComposerAttachment(kind: .file, name: file.name, mimeType: file.mimeType, sizeBytes: size,
                                                    fileURL: file.url, environmentId: env)
                attachment.pastedText = pastedText
                accepted.append(attachment)
            }
            reserved += 1
        }
        threadErrors.set(errorKey, error)
        for id in reattached { startUpload(id, key: key) }
        if !accepted.isEmpty {
            draftAttachments[key, default: []] += accepted
            composer.insertAtCaret(accepted.map(\.reference).joined(separator: " ") + " ")
            for a in accepted { startUpload(a.id, key: key) }
            if pastedText, let first = accepted.first {
                toast(.info, "Large paste attached as \(first.name)",
                      "\(ComposerFileRow.formatSize(first.sizeBytes)) · Use ⌘⇧V to keep a large paste inline.")
            }
        }
        refresh()
        guard !images.isEmpty else { return }
        // More images cancel a held send (`addPreparingComposerImages`, preparingComposerImages.ts:74-80 at 5258).
        cancelHeldSend(key)
        preparingImages[key, default: 0] += images.count
        // The chips go where the images were pasted, not where the caret is once they are ready (#35528, #37010).
        let mark = imagesGetChips ? composer.markInsertionPoint() : nil
        let work = Self.attachmentWorkDirectory
        let generation = preparingGenerations[key, default: 0]
        // Settings > Chat > Resize image attachments (6316 ChatComposer.tsx:1720-1722, #52130).
        let resize = ClientSettingsStore.shared.current.bool("resizeImageAttachments")
        Task { [weak self] in
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            var prepared: [ComposerAttachment] = []
            var failure: String?
            // A byte-for-byte repeat of an image the draft has, or of one before it here, is dropped (#37116).
            let sources = images.map { ($0.name, $0.mimeType, $0.url) }
            let keys = await Task.detached(priority: .userInitiated) {
                sources.map { ComposerAttachmentRules.imageDedupKey(name: $0.0, mimeType: $0.1, url: $0.2) }
            }.value
            let kept = Set(ComposerAttachmentRules.dedupedImages(keys.enumerated().map { ($0.element, $0.offset) },
                                                                 existing: (self?.draftAttachments[key] ?? []).map(\.dedupKey)))
            for (index, image) in images.enumerated() where kept.contains(index) {
                do {
                    let p = try await ComposerImageIO.prepare(image.url, name: image.name, mimeType: image.mimeType,
                                                              maxBytes: ComposerAttachmentRules.maxImageBytes, workDir: work, resize: resize)
                    var attachment = ComposerAttachment(kind: .image, name: p.name, mimeType: p.mimeType, sizeBytes: p.sizeBytes,
                                                        fileURL: p.url, environmentId: env)
                    attachment.dedupKey = keys[index]
                    prepared.append(attachment)
                } catch ComposerImageIO.PrepareFailure.unreadable {
                    failure = "'\(image.name)' could not be read as an image."
                } catch {
                    failure = "'\(image.name)' is too large to attach, even after compression."
                }
            }
            guard let self else { return }
            // `cancelPreparingComposerImages` (preparingComposerImages.ts at 4928): a discarded draft stays discarded.
            guard preparingGenerations[key, default: 0] == generation else {
                for a in prepared { try? FileManager.default.removeItem(at: a.fileURL) }
                if let mark { composer.dropInsertionMark(mark) }
                return
            }
            preparingImages[key, default: images.count] -= images.count
            draftAttachments[key, default: []] += prepared
            if let mark {
                if key == attachmentKey, !prepared.isEmpty {
                    joiningPreparedImages = true
                    defer { joiningPreparedImages = false }
                    composer.insert(prepared.map(\.reference).joined(separator: " ") + " ", at: mark)
                } else {
                    composer.dropInsertionMark(mark)
                }
            }
            for a in prepared { startUpload(a.id, key: key) }
            // Only failures are reported here, so a later error is never cleared by this one.
            if let failure { threadErrors.set(errorKey, failure) }
            refresh()
            resumeSendAfterPreparing(key)
        }
    }

    /// `foldPastedText` (ChatComposer.tsx:6033-6110): a large paste becomes `pasted-text.txt`, uploaded
    /// like any file, with a chip where the text would have gone. Question answers keep their text.
    fileprivate func foldPastedText(_ text: String, bypass: Bool) -> Bool {
        guard questionRequestId == nil, let key = attachmentKey, let env = targetEnvironmentId else { return false }
        let wouldExceed = ComposerAttachmentRules.pasteWouldExceedLimit(promptLength: composer.text.utf16.count,
                                                                        selectedLength: composer.selectedPromptLength, textLength: text.utf16.count)
        guard ComposerAttachmentRules.foldsPastedText(text, bypass: bypass, wouldExceedLimit: wouldExceed) else { return false }
        let limit = fileStagingLimit(env)
        let hasSlot = attachmentCount(key) + (preparingImages[key] ?? 0) < ComposerAttachmentRules.maxAttachments
        guard hasSlot, let limit else {
            if !wouldExceed { return false }
            toast(.error, "Pasted text is too large for this message", "Remove some text or an attachment, then paste again.")
            return true
        }
        let name = ComposerAttachmentRules.nextPastedTextFileName((draftAttachments[key] ?? []).map(\.name))
        let data = Data(text.utf8)
        if data.count > limit {
            if !wouldExceed { return false }
            toast(.error, "Pasted text is too large to attach", "Reduce the clipboard contents or save a smaller excerpt as a file.")
            return true
        }
        let dir = Self.attachmentWorkDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            return false
        }
        addFiles([ComposerIncomingFile(url: url, name: name, mimeType: "text/plain;charset=utf-8")], pastedText: true)
        return true
    }

    private func startUpload(_ id: String, key: String) {
        guard let a = draftAttachments[key]?.first(where: { $0.id == id }) else { return }
        guard let shell = environments.session(a.environmentId) else {
            updateAttachment(id, key: key) { $0.status = .failed("This connection cannot upload attachments.") }
            return
        }
        attachmentTasks[id]?.cancel()
        attachmentTasks[id] = Task { [weak self] in
            let result = await Self.uploadAttachment(
                supervisor: shell.supervisor, base: shell.http.baseURL, type: a.kind.rawValue, name: a.name, mimeType: a.mimeType,
                sizeBytes: a.sizeBytes, file: a.fileURL,
                onMinted: { minted in self?.updateAttachment(id, key: key) { $0.attachmentId = minted } },
                onProgress: { p in
                    self?.updateAttachment(id, key: key) { f in
                        if case .uploading(let old) = f.status, Int(old * 20) == Int(p * 20) { return }
                        f.status = .uploading(p)
                    }
                })
            guard let self else { return }
            attachmentTasks[id] = nil
            switch result {
            case .uploaded: updateAttachment(id, key: key) { $0.status = .ready }
            case .failed(let reason): updateAttachment(id, key: key) { $0.status = .failed(reason) }
            case .cancelled:
                // A sent message's upload has no draft row to restart it, so its dispatch stops waiting.
                if draftAttachments[key]?.contains(where: { $0.id == id }) != true, sendingUploads[id] != nil {
                    updateAttachment(id, key: key) { $0.status = .failed("Upload cancelled") }
                }
            }
            resumeSendAfterRetry(key)
        }
    }

    /// The attachment as a sending message shows it: bound to its minted id, else its local one, a file marked not
    /// downloadable so its card reads "Sending…".
    private static func sendingEcho(_ a: ComposerAttachment) -> (attachment: JSONValue, record: JSONValue?) {
        var bound = a
        bound.attachmentId = a.attachmentId ?? a.id
        bound.status = .ready
        guard case .object(var fields)? = bound.chatAttachment else { return (.null, bound.contextRecord) }
        if a.kind == .file, a.chatAttachment == nil { fields["downloadable"] = .bool(false) }
        return (.object(fields), bound.contextRecord)
    }

    /// Waits until each of a sent message's uploads lands, fails or is cancelled, then returns them as they ended.
    private func settleSendingUploads(_ attachments: [ComposerAttachment]) async -> [ComposerAttachment] {
        for a in attachments {
            guard let held = sendingUploads[a.id], case .uploading = held.status, attachmentTasks[a.id] != nil else { continue }
            await withCheckedContinuation { sendingUploadWaiters[a.id, default: []].append($0) }
        }
        return attachments.map { sendingUploads.removeValue(forKey: $0.id) ?? $0 }
    }

    /// One ready upload at send time (#32910): kept when the server still mints its URL, uploaded again from the local
    /// copy when the server swept it, and failed with T3's reason otherwise. The held send resumes after.
    private func verifyUploadBeforeSend(_ id: String, key: String) {
        guard let a = draftAttachments[key]?.first(where: { $0.id == id }), let attachmentId = a.attachmentId,
              let shell = environments.session(a.environmentId) else { sendVerified[id] = Date(); return }
        let supervisor = shell.supervisor
        verifyingForSend.insert(id)
        Task { [weak self] in
            var missing = false, failed = false
            do {
                _ = try await supervisor.request("assets.createUrl", payload: .object([
                    "resource": .object(["_tag": .string("attachment"), "attachmentId": .string(attachmentId)])]))
            } catch let error as RPCClientError where error.typedError?.tag == "AssetAttachmentNotFoundError" {
                missing = true
            } catch {
                failed = true
            }
            guard let self else { return }
            verifyingForSend.remove(id)
            // Removed or replaced while the check ran.
            guard draftAttachments[key]?.first(where: { $0.id == id })?.attachmentId == attachmentId else { resumeSendAfterRetry(key); return }
            if missing, FileManager.default.fileExists(atPath: a.fileURL.path) {
                sendVerified[id] = Date()
                updateAttachment(id, key: key) { $0.attachmentId = nil; $0.status = .uploading(0) }
                startUpload(id, key: key)
                return
            }
            if missing {
                updateAttachment(id, key: key) { f in
                    f.attachmentId = nil; f.needsReattach = true; f.status = .failed("Uploaded attachment expired. Remove it and attach it again.")
                }
            } else if failed {
                updateAttachment(id, key: key) { $0.status = .failed("Uploaded attachment could not be verified. Retry when the server reconnects.") }
            } else {
                sendVerified[id] = Date()
            }
            resumeSendAfterRetry(key)
        }
    }

    /// The held send goes once no image is being prepared, if its draft is still the open one.
    private func resumeSendAfterPreparing(_ key: String) {
        guard (preparingImages[key] ?? 0) == 0, key == draftKey, let pending = sendAfterPreparing.removeValue(forKey: key) else {
            if key == draftKey { updateHeldSend() } // the banner counts the images still preparing
            return
        }
        updateHeldSend()
        send(composer.text, mode: pending.mode, background: pending.background)
    }

    /// `heldComposerSendBannerItem` (ComposerHeldSendBanner.tsx at 5258, #40672) and the send button's held state, for
    /// the open draft. The info variant draws as neutral (ComposerBanner.tsx:29-35).
    private func updateHeldSend() {
        let key = draftKey.flatMap { sendAfterPreparing[$0] == nil ? nil : $0 }
        composer.isSendHeld = key != nil
        if let key {
            let banner = panel.lazyHeldSendBanner.view
            banner.apply(.init(variant: .neutral, icon: .info, title: ComposerLogic.heldSendTitle(preparing: preparingImages[key] ?? 0),
                               description: "Edit or press Esc to cancel", actions: ["Cancel"], spinner: true))
            banner.onAction = { [weak self] index in if index == 0 { self?.cancelHeldSend(key) } }
        }
        panel.heldSendKey = key
    }

    /// `cancelHeldComposerSend`: the images keep preparing, the send is dropped. True when a send was held.
    @discardableResult
    private func cancelHeldSend(_ key: String) -> Bool {
        guard sendAfterPreparing.removeValue(forKey: key) != nil else { return false }
        updateHeldSend()
        return true
    }

    /// Sends the retried message once no upload runs. A retry that failed again keeps the draft.
    private func resumeSendAfterRetry(_ key: String) {
        guard let pending = sendAfterRetry[key], let list = draftAttachments[key] else { sendAfterRetry[key] = nil; return }
        if list.contains(where: { if case .uploading = $0.status { true } else { false } }) { return }
        if list.contains(where: { verifyingForSend.contains($0.id) }) { return }
        sendAfterRetry[key] = nil
        guard key == draftKey else { return }
        guard ComposerAttachmentRules.retryableFailures(list).isEmpty else {
            // ChatView.tsx:5131-5135: the retry failed again, so the draft stays and says why.
            threadErrors.set(key, "Retry or remove failed uploads before sending.")
            refresh()
            return
        }
        // Typing during the upload wait is newer than the snapshot, which would go out and wipe it.
        guard composer.text == pending.text else {
            toast(.info, "Your message changed, so it wasn't sent.", "Send again when it's ready.")
            return
        }
        send(pending.text, mode: pending.mode, background: pending.background)
    }

    /// Cancels an upload and deletes its pending server copy (`releaseDraftAttachment`).
    private func release(_ a: ComposerAttachment) {
        attachmentTasks.removeValue(forKey: a.id)?.cancel()
        guard let id = a.attachmentId, let shell = environments.session(a.environmentId) else { return }
        let supervisor = shell.supervisor
        Task { _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(id)])) }
    }

    /// `retryAttachmentUpload`.
    private func retryAttachment(_ id: String) {
        guard let key = attachmentKey, let a = draftAttachments[key]?.first(where: { $0.id == id }), !a.needsReattach else { return }
        if unverifiedUploads.contains(id) {
            restoredUploads[id] = nil
            verifyRestoredUpload(id, key: key)
            return
        }
        release(a)
        updateAttachment(id, key: key) { $0.attachmentId = nil; $0.status = .uploading(0) }
        startUpload(id, key: key)
    }

    /// Files exist only as chips: deleting a file's last chip removes the file (docs/user/composer.md).
    fileprivate func pruneUnreferencedFiles(_ text: String, key: String) {
        guard let attachments = draftAttachments[key], attachments.contains(where: { $0.kind == .file }) else { return }
        let referenced = Set(ComposerContext.referencedIds(text))
        let gone = attachments.filter { $0.kind == .file && !referenced.contains($0.contextId) }
        guard !gone.isEmpty else { return }
        gone.forEach(release)
        draftAttachments[key] = attachments.filter { a in !gone.contains { $0.id == a.id } }
    }

    /// `removeComposerImage`: asks first when the text still mentions the image, then removes it
    /// with every chip that points at it.
    private func removeImage(_ id: String) {
        guard let key = attachmentKey, let image = draftAttachments[key]?.first(where: { $0.id == id }) else { return }
        let remove = { [weak self] in
            guard let self, let image = draftAttachments[key]?.first(where: { $0.id == id }) else { return }
            release(image)
            draftAttachments[key]?.removeAll { $0.id == id }
            if image.snapShotSource != nil || image.fileURL.deletingLastPathComponent().standardizedFileURL == Self.draftCopyDirectory.standardizedFileURL {
                try? FileManager.default.removeItem(at: image.fileURL)
            }
            persistDraftAttachments()
            if key == attachmentKey, ComposerContext.referencedIds(composer.text).contains(image.contextId) {
                composer.text = Self.removingReferences(to: image.contextId, in: composer.text)
                remember(composer.text)
            }
            refresh()
        }
        guard ComposerContext.referencedIds(composer.text).contains(image.contextId), let window = composer.window else { return remove() }
        let alert = NSAlert()
        alert.messageText = "Remove \(image.name) from the message?"
        alert.informativeText = "It is referenced in your text; removing it also removes every reference."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { remove() } }
        }
    }

    /// The prompt without the links to `contextId` (`removeInlineContextReference`).
    static func removingReferences(to contextId: String, in prompt: String) -> String {
        let ns = NSMutableString(string: prompt)
        for t in ComposerInlineTokens.collect(prompt).reversed() {
            if case .context(_, let id, _) = t.kind, id == contextId { ns.replaceCharacters(in: t.range, with: "") }
        }
        return ns as String
    }

    /// A failed send puts its attachments back when the draft took no new ones meanwhile.
    fileprivate func restoreAttachments(_ attachments: [ComposerAttachment], key: String?) {
        guard let key, !attachments.isEmpty, draftAttachments[key]?.isEmpty ?? true else { return }
        draftAttachments[key] = attachments
        refresh()
    }

    /// The chip for an attachment link: its icon, middle-truncated name and size, and the upload state.
    fileprivate func attachmentChipLook(kind: String, contextId: String, label: String) -> ComposerChipLook? {
        guard kind == "image" || kind == "file" else { return nil }
        guard let a = currentAttachments.first(where: { $0.contextId == contextId }) else {
            // A chip of the edited queued message resolves to its uploaded attachment (#40945, composerContextPresentation.tsx at 5258).
            guard let q = queuedAttachment(contextId: contextId), let name = q["name"]?.stringValue else { return nil }
            return ComposerChipLook(kind: q["type"]?.stringValue == "image" ? .image : .file(name: name),
                                    label: ComposerAttachmentRules.middleTruncate(name),
                                    detail: ComposerFileRow.formatSize((q["fullSizeBytes"] ?? q["sizeBytes"])?.intValue ?? 0), state: nil, previewSource: nil)
        }
        var detail = ComposerFileRow.formatSize(a.sizeBytes)
        // FileContextChip (composerContextPresentation.tsx:217-247): "attach again" on a dashed chip, a failed
        // upload in the destructive colors.
        var state: ComposerChipLook.State?
        if a.needsReattach {
            detail += " attach again"; state = .unresolved
        } else if case .uploading(let p) = a.status {
            detail += " " + ComposerFileRow.formatProgress(p)
        } else if case .failed = a.status {
            detail += " upload failed"; state = .invalid
        }
        return ComposerChipLook(kind: a.kind == .image ? .image : .file(name: a.name),
                                label: ComposerAttachmentRules.middleTruncate(a.name), detail: detail, state: state,
                                previewSource: ComposerAttachmentRules.isSvg(name: a.name, mimeType: a.mimeType) && !a.needsReattach ? a.fileURL : nil)
    }

    // MARK: Previews

    /// MessagesTimeline.tsx:2453-2490: Preview opens the file in the right panel as an attachment tab
    /// (`openAttachment`, rightPanelStore.ts:725-736); Download asks where to save it.
    private func openSentAttachment(_ file: JSONValue, download: Bool) {
        guard let id = file["id"]?.stringValue, file["downloadable"]?.boolValue != false, let window = panel.window else { return }
        let name = file["name"]?.stringValue ?? "Attachment"
        if !download {
            let surface = SentAttachmentSurface(id: id, name: name, mimeType: file["mimeType"]?.stringValue ?? "",
                                                sizeBytes: (file["fullSizeBytes"] ?? file["sizeBytes"])?.intValue ?? 0, htmlRender: file["htmlRender"]?.boolValue == true)
            panel.mutatePanel { $0.openAttachment(surface); return [] }
            return
        }
        let target = self.target
        Task { [weak self, weak window] in
            guard let self, let source = await attachmentSource(id), self.target == target, let window else { return }
            self.saveCopy(of: source, name: name, in: window)
        }
    }

    /// Saves a local copy where the user picks (the browser's download of the attachment).
    private func saveCopy(of source: URL, name: String, in window: NSWindow) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        let data = try Data(contentsOf: source)
                        try data.write(to: url, options: .atomic)
                    }.value
                } catch { self?.toast(.error, "Could not save file", error.localizedDescription) }
            }
        }
    }

    /// The draft file preview dialog (ChatComposer.tsx:7399-7434): `Draft › name`, Remove drops the file.
    static func isPreviewableVideo(_ a: ComposerAttachment) -> Bool {
        a.kind == .file && !a.needsReattach && isPlayableVideoMime(a.mimeType)
    }

    private func expandDraftFile(_ attachment: ComposerAttachment) {
        guard let window = panel.window else { return }
        var host: ModalHost?
        let preview = ComposerAttachmentPreview(
            name: attachment.name, file: attachment.fileURL, sizeBytes: attachment.sizeBytes,
            onSave: { [weak self, weak window] in
                guard let window else { return }
                self?.saveCopy(of: attachment.fileURL, name: attachment.name, in: window)
            },
            onRemove: { [weak self] in
                guard let self else { return }
                self.composer.text = Self.removingReferences(to: attachment.contextId, in: self.composer.text)
                host?.close()
            },
            onClose: { host?.close() })
        host = ComposerAttachmentPreview.present(preview, in: window)
    }

    /// A question answer's file opens the same dialog (its draft is the question's, ChatComposer.tsx:1829-1848).
    fileprivate func expandQuestionFile(_ id: String) {
        guard let window = panel.window, let key = fileKey(id), let file = questionFiles[key]?.first(where: { $0.id == id }) else { return }
        var host: ModalHost?
        let preview = ComposerAttachmentPreview(
            name: file.name, file: file.url, sizeBytes: file.sizeBytes,
            onSave: { [weak self, weak window] in
                guard let window else { return }
                self?.saveCopy(of: file.url, name: file.name, in: window)
            },
            onRemove: { [weak self] in self?.removeQuestionFile(id); host?.close() },
            onClose: { host?.close() })
        host = ComposerAttachmentPreview.present(preview, in: window)
    }

    private func expandDraftImage(_ id: String) {
        let images = currentAttachments.filter { $0.kind == .image }
        guard let index = images.firstIndex(where: { $0.id == id }) else { return }
        presentPreview(images.map(draftPreviewItem), index: index)
    }

    /// A draft image in the preview, with the pencil that draws on it (6316 ChatComposer.tsx:970-978).
    private func draftPreviewItem(_ image: ComposerAttachment) -> ExpandedImagePreviewView.Item {
        let url = image.fileURL, id = image.id
        var item = ExpandedImagePreviewView.Item(key: url.path, name: image.name, source: image.snapShotSource, cacheable: true) { side in
            await ComposerImageIO.thumbnail(url, side: side, cover: false, measurementKey: url.path)
        }
        item = composer.imagePreviewItem(item, for: id)
        item.edit = .init(fileURL: url, name: image.name, mimeType: image.mimeType, directory: Self.attachmentWorkDirectory) { [weak self] saved in
            await self?.replaceDraftImage(id, with: saved)
        }
        return item
    }

    /// `saveComposerImageEdit` (6316 ChatComposer.tsx:1718-1732, composerDraftStore.ts:3907-3940): the drawn copy goes
    /// through the same preparation as a new image, then takes the old one's place under the same id and uploads again.
    /// The old upload is deleted, and so is the old file when the composer made it.
    private func replaceDraftImage(_ id: String, with saved: ImageAnnotation.Saved) async -> ExpandedImagePreviewView.Item? {
        let work = Self.attachmentWorkDirectory
        let resize = ClientSettingsStore.shared.current.bool("resizeImageAttachments")
        guard let key = attachmentKey,
              let p = try? await ComposerImageIO.prepare(saved.url, name: saved.name, mimeType: saved.mimeType,
                                                         maxBytes: ComposerAttachmentRules.maxImageBytes, workDir: work, resize: resize) else {
            try? FileManager.default.removeItem(at: saved.url)
            return nil
        }
        if p.url != saved.url { try? FileManager.default.removeItem(at: saved.url) }
        guard let old = draftAttachments[key]?.first(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: p.url)
            return nil
        }
        release(old)
        restoredUploads[id] = nil; unverifiedUploads.remove(id); sendVerified[id] = nil
        if old.fileURL.deletingLastPathComponent().standardizedFileURL == work.standardizedFileURL {
            try? FileManager.default.removeItem(at: old.fileURL)
        }
        updateAttachment(id, key: key) { a in
            a.name = p.name; a.mimeType = p.mimeType; a.sizeBytes = p.sizeBytes; a.fileURL = p.url
            a.attachmentId = nil; a.status = .uploading(0); a.dedupKey = nil
        }
        startUpload(id, key: key)
        guard let updated = draftAttachments[key]?.first(where: { $0.id == id }) else { return nil }
        return draftPreviewItem(updated)
    }

    /// The edited queued message's images, from their server copies.
    private func expandQueuedImage(_ id: String) {
        let images = (queuedEdit?.existingAttachments ?? []).filter { $0["type"]?.stringValue == "image" }
        guard let index = images.firstIndex(where: { $0["id"]?.stringValue == id }) else { return }
        let env = openThreadId?.environmentId
        let items = images.map { image in
            let id = image["id"]?.stringValue ?? ""
            return ExpandedImagePreviewView.Item(key: "attachment:" + id, name: image["name"]?.stringValue ?? "Image", source: image["source"],
                                                 cacheable: true) { [weak self] side in
                guard let url = await self?.attachmentSource(id, environmentId: env) else { return nil }
                return await ComposerImageIO.thumbnail(url, side: side, cover: false, measurementKey: url.path)
            }
        }
        presentPreview(items, index: index)
    }

    private func presentPreview(_ items: [ExpandedImagePreviewView.Item], index: Int) {
        guard let window = panel.window, !items.isEmpty else { return }
        ExpandedImagePreviewView(items: items, index: index).present(in: window)
    }

    /// A sent image's bytes on disk: the file it was sent from, else the server copy, fetched once
    /// through `assets.createUrl` (resource `attachment`) into the cache directory. T3 leans on the
    /// browser's cache for the same bytes (`private, max-age=3600`, apps/server/src/http.ts:420-423).
    fileprivate func attachmentSource(_ attachmentId: String, environmentId: String? = nil, queued: Bool = false) async -> URL? {
        if let local = sentFiles[attachmentId], FileManager.default.fileExists(atPath: local.path) { return local }
        let safe = attachmentId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let cached = Self.attachmentCacheDirectory.appendingPathComponent(safe)
        if FileManager.default.fileExists(atPath: cached.path) { return cached }
        if let running = attachmentFetches[attachmentId] { return await running.value }
        let owner: String?
        if let environmentId { owner = environmentId } else if case .thread(let threadId) = target { owner = threadId.environmentId } else { owner = nil }
        guard let shell = owner.flatMap({ environments.session($0) }) else { return nil }
        let supervisor = shell.supervisor, base = shell.http.baseURL
        let fetch = Task<URL?, Never> {
            do {
                ImageTiming.mark("fetch", attachmentId)
                await ImageTiming.simulateLink()
                let sign = { try? await supervisor.request("assets.createUrl", payload: .object([
                    "resource": .object(["_tag": .string("attachment"), "attachmentId": .string(attachmentId)])])) }
                // The timeline's pictures wait their turn with reply images, on screen first; a click asks at once.
                let result = queued ? await MarkdownImages.withSigningTurn(attachmentId, sign) : await sign()
                guard case .string(let relative)? = result?["relativeUrl"], let url = URL(string: relative, relativeTo: base)?.absoluteURL else { return nil }
                let fetch = { try? await URLSession.shared.download(from: url) }
                guard let (temp, response) = queued ? await MarkdownImages.withDownloadTurn(attachmentId, fetch) : await fetch() else { return nil }
                guard ((response as? HTTPURLResponse)?.statusCode ?? 0) / 100 == 2 else { return nil }
                if ImageTiming.slowLink != nil {
                    await ImageTiming.simulateLink(bytes: (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                ImageTiming.mark("fetched", attachmentId)
                try? FileManager.default.createDirectory(at: Self.attachmentCacheDirectory, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: cached)
                try FileManager.default.moveItem(at: temp, to: cached)
                return cached
            } catch {
                return nil
            }
        }
        attachmentFetches[attachmentId] = fetch
        let url = await fetch.value
        attachmentFetches[attachmentId] = nil
        return url
    }

    /// Keeps the fetched attachment copies under `limit` bytes, dropping the least recently read first.
    /// Runs once at launch, off the main thread.
    nonisolated static func pruneAttachmentCache(limit: Int = 512 << 20) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: attachmentCacheDirectory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (url: URL, size: Int, read: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentAccessDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        entries.sort { $0.read < $1.read }
        for entry in entries where total > limit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    // MARK: Send blocks

    /// The send button's blocks (ChatView.tsx:11618-11632 and ChatComposer.tsx:2188-2193): the thread's
    /// reason, else the attachment upload's. A lost environment is separate (`isEnvironmentUnavailable`).
    private func syncSendBlock() {
        // `isEnvironmentUnavailable` covers a missing provider too (ChatComposer.tsx:7651-7655, ComposerPrimaryActions.tsx:290-291).
        composer.environmentUnavailable = !connected || noProviderAvailable
        composer.providerUnavailable = connected && noProviderAvailable
        var block = ComposerLogic.SendBlock(rewinding: threadRewindBusy, projectClone: projectCloneSendBlock)
        if case .thread(let id) = target {
            block.detailLoading = syncStatus.key == id.rawValue && syncStatus.value == .loading
            block.handoff = shellThread?.handoff
            let setup = panel.timeline.worktreeSetup.snapshot.flatMap { $0.threadId == id.localId.rawValue ? $0 : nil }
            block.preparingWorktree = ComposerLogic.worktreeSetupBlocksSend(phase: setup?.phase, agentDone: setup?.agentStarted == true,
                                                                            runPreparing: projection?.runs.last?.status == .preparing)
        }
        composer.sendDisabledReason = !environments.canOperate(targetEnvironmentId) ? "This connection cannot change threads." // ChatView.tsx:11619-11620
            : block.reason ?? (questionRequestId == nil
                ? ComposerAttachmentRules.sendBlockReason(currentAttachments, redirectsApproval: !requests.approvals.isEmpty) : nil)
                // A thread or draft above the administrator's ceiling would be refused (ChatComposer.tsx:1251-1270 at 6360).
                ?? pickers.current.runtimeModeCeilingDenial
        updateHandoffBanner()
    }

    /// `useThreadHandoffBannerItem` (ThreadHandoffBanner.tsx:83-256 at 6316) for the open thread's shell.
    private func updateHandoffBanner() {
        // `ThreadHandoffFollower` (6360 ThreadHandoffBanner.tsx:52-76): a departed thread takes the client to where it
        // continues, once, unless the user switched that machine off (#54732): this copy then stays.
        if case .thread(let id) = target, let handoff = shellThread?.handoff, handoff.state == .departed,
           followedHandoff != handoff.handoffId, !environments.turnedOff(handoff.environmentId) {
            followedHandoff = handoff.handoffId
            DispatchQueue.main.async { [weak self] in self?.onHandoffAction?(.openThere, id, handoff) }
        }
        guard case .thread(let id) = target, let shell = shellThread,
              let item = ThreadHandoffBanner.item(threadId: id.localId.rawValue, handoff: shell.handoff, linkOrigin: shell.linkOrigin,
                                                  canMove: handoffs?.canMove(id.environmentId) ?? false,
                                                  canAdopt: environments.canOperate(id.environmentId),
                                                  dismissed: handoffs?.dismissed ?? []) else {
            panel.handoffKey = nil
            return
        }
        if panel.handoffKey != item.id {
            let banner = panel.lazyHandoffBanner.view
            banner.apply(item.content)
            let handoff = shell.handoff
            banner.onAction = { [weak self] index in
                guard let self else { return }
                guard let index else { self.onHandoffAction?(.dismiss, id, handoff); return }
                if item.actions.indices.contains(index) { self.onHandoffAction?(item.actions[index], id, handoff) }
            }
        }
        panel.handoffKey = item.id
    }

    /// Enter while the environment is down (ChatView.tsx:8797-8811): a warning toast in one of three
    /// slots, so repeated presses replace the oldest instead of piling up.
    fileprivate func toastEnvironmentUnavailable() {
        environmentToastIds.removeAll { panel.toasts.toast($0) == nil }
        if environmentToastIds.count >= 3 { panel.toasts.dismiss(environmentToastIds.removeFirst()) }
        environmentToastIds.append(panel.toasts.show(ToastView(title: "Not connected: message not sent",
            message: "Reconnecting to the environment. Try again once it is connected.", kind: .warning)))
    }

    // MARK: Thread sync row

    /// The thread store's status (`resolveThreadSyncPhase`): empty or synchronizing is "loading"
    /// without a projection and "syncing" with one.
    func threadStatusChanged(_ status: ThreadSyncStatus, threadId: ThreadId) {
        guard target == .thread(threadId) else { return }
        let phase: ComposerActivityRowView.Phase? = switch status {
        case .empty, .synchronizing: projection == nil ? .loading : .syncing
        case .live, .deleted: nil
        }
        updateSyncPhase(phase, key: threadId.rawValue)
        syncSendBlock()
        updateMeterSlot()
    }

    private func updateSyncPhase(_ phase: ComposerActivityRowView.Phase?, key: String) {
        if key != syncStatus.key {
            syncStatus.timer?.cancel()
            syncStatus = DelayedStatus(key: key)
        }
        syncStatus.value = phase
        func schedule(_ delay: TimeInterval, _ body: @escaping @MainActor (ComposerController) -> Void) {
            syncStatus.timer?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { body(self) } } }
            syncStatus.timer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        if let phase {
            if syncStatus.shown != nil {
                syncStatus.timer?.cancel()
                syncStatus.shown = phase
            } else if syncStatus.timer == nil {
                schedule(DelayedStatus.showDelay) { c in
                    c.syncStatus.timer = nil
                    guard let value = c.syncStatus.value else { return }
                    c.syncStatus.shown = value
                    c.syncStatus.shownAt = Date()
                    c.applySyncPhase()
                }
            }
        } else if syncStatus.shown != nil {
            let remaining = DelayedStatus.minVisible - Date().timeIntervalSince(syncStatus.shownAt)
            if remaining <= 0 {
                syncStatus.shown = nil
            } else {
                schedule(remaining) { c in
                    c.syncStatus.timer = nil
                    if c.syncStatus.value == nil { c.syncStatus.shown = nil; c.applySyncPhase() }
                }
            }
        } else {
            syncStatus.timer?.cancel()
            syncStatus.timer = nil
        }
        applySyncPhase()
    }

    private func applySyncPhase() {
        if let shown = syncStatus.shown { panel.activityRow.phase = shown }
        panel.showsActivity = syncStatus.shown != nil
    }

    // MARK: Prompt stash

    fileprivate func syncStashViews() {
        panel.stashBadge.count = stash.entries.count
        panel.showsStashBadge = !stash.entries.isEmpty && target != nil
        panel.stashBadge.menuOpen = panel.stashMenuOpen
        let label = ActiveKeymap.label(for: "composer.stash")
        if let menu = panel.lazyStashMenu.loaded {
            if menu.shortcutLabel != label { menu.shortcutLabel = label }
            menu.entries = stash.entries
        }
        if panel.stashMenuOpen, panel.menus.isOpen { setStashMenu(false) }
    }

    private func toggleStashMenu() { setStashMenu(!panel.stashMenuOpen) }

    /// Opens or closes the menu; while open, a click outside it or the badge closes it.
    fileprivate func setStashMenu(_ open: Bool) {
        guard open != panel.stashMenuOpen else { return }
        panel.stashMenuOpen = open
        panel.stashBadge.menuOpen = open
        if let monitor = stashKeyMonitor { NSEvent.removeMonitor(monitor); stashKeyMonitor = nil }
        guard open else { return }
        panel.stashMenu.entries = stash.entries
        panel.stashMenu.reload()
        stashKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                guard let self, event.window === self.panel.window else { return }
                for view in [self.panel.lazyStashMenu.loaded, self.panel.stashBadge].compactMap({ $0 }) as [NSView] where !view.isHidden {
                    if view.bounds.contains(view.convert(event.locationInWindow, from: nil)) { return }
                }
                self.setStashMenu(false)
            }
            return event
        }
    }

    /// The menu's keys while it is open, before the composer's (a capture-phase listener in T3).
    func handleStashMenuKey(_ event: NSEvent) -> Bool {
        // A dialog over the menu owns the keyboard: Return is the delete confirmation's default button, Escape
        // reaches the dialog's Cancel, and nothing reaches the menu (no restore, no second confirmation).
        if ModalHost.isPresented(in: composer.window) {
            let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            if let confirm = stashDeleteConfirm, event.type == .keyDown, plain, event.keyCode == 36 || event.keyCode == 76 {
                confirm()
                return true
            }
            return false
        }
        guard panel.stashMenuOpen, let menu = panel.lazyStashMenu.loaded, !menu.isHidden else { return false }
        return menu.handleKey(event)
    }

    /// `composer.stash` (ChatComposer.tsx:5696-5720): always claimed; with a question open it toggles
    /// the menu, without a project it does nothing, else it stashes, approvals or not (a93b03c8a5).
    func stashShortcut() {
        if questionRequestId != nil { toggleStashMenu(); return }
        if target == nil { return }
        stashCurrentPrompt()
    }

    // MARK: /usage-limits (ChatView.tsx:3475-3570)

    /// T3 owns `/usage-limits` only where Limits has data for the selected provider.
    private var usageLimitsOffered: Bool {
        guard let p = menuProvider else { return false }
        return UsageLimitsLogic.hasLimits(driver: p.driver, providers: serverConfig.providers, sources: serverConfig.usageLimitSources)
    }

    /// The thread details card's Usage limits and Context window rows (4928 ThreadDetailsUsage.tsx, #27892, #38789).
    /// Built on the first open; refreshed with the thread state and the provider config.
    // ponytail: the rows' reset countdown and pace refresh with the thread or config, not each minute (T3 `useNowMinute`)
    func refreshDetailsUsage() {
        guard let card = panel.lazyDetailsCard.loaded else { return }
        card.context.rows = contextWindow.map { [ThreadDetailsUsageRow.context($0)] } ?? []
        card.usage.rows = ThreadDetailsUsageRow.limits(instanceId: pickers.current.instanceId?.rawValue, model: pickers.current.modelSelection?.model,
                                                       providers: serverConfig.providers,
                                                       sources: serverConfig.usageLimitSources, nowMs: TimestampFormat.nowMs(),
                                                       showUsed: ClientSettingsStore.shared.current.bool("usageLimitsShowUsed"))
        card.usage.onOpenUsage = { [weak self] in self?.openUsagePage?() }
        // The limits fold under the provider's name, stored per machine and instance (ThreadDetailsUsage.tsx:135-139 at 6316).
        // ponytail: one header for the instance and its HTTP quotas, where T3 groups quotas by account; split if quotas show up here
        let provider = serverConfig.providers.first { $0.instanceId == pickers.current.instanceId }
        card.usage.group = provider.map { p in
            let name = p.displayName?.trimmingCharacters(in: .whitespaces) ?? ""
            return ThreadDetailsUsageSectionView.Group(key: "\(targetEnvironmentId ?? "")|\(p.instanceId.rawValue)", driver: p.driver,
                                                       label: name.isEmpty ? ProviderStatusBannerLogic.driverLabel(p.driver) : name)
        }
        card.usage.onResize = { [weak card] in card?.usageChanged() }
        card.tasks.steps = panel.tasksView.steps
        // Machine load reads the thread's machine while connected (ThreadDetailsMachineLoad.tsx:146-200 at 6316).
        let env = targetEnvironmentId
        if card.machineLoadEnvironment != env { card.machineLoadEnvironment = env; card.machineLoad.reset() }
        card.machineLoad.pressure = env.flatMap { serverConfigs[$0]?.hostPressure }
        if let env {
            let environments = self.environments
            card.machineLoad.fetch = { @MainActor () async throws -> JSONValue in
                try await environments.request(env, "server.getHostResources", .object([:]), timeout: .seconds(5))
            }
        } else {
            card.machineLoad.fetch = nil
        }
        card.machineLoad.active = env.map { environments.state($0)?.phase == .connected } ?? false
        card.usageChanged()
    }

    /// Opens the panel from the last snapshot, or says the provider has none.
    @discardableResult
    func openUsageLimits() -> Bool {
        let nowMs = TimestampFormat.nowMs()
        guard let env = targetEnvironmentId, let instance = pickers.current.instanceId,
              let report = UsageLimitsLogic.report(instanceId: instance.rawValue, providers: serverConfig.providers,
                                                   sources: serverConfig.usageLimitSources, nowMs: nowMs) else {
            panel.usageLimitsBanner = nil
            toast(.info, "Usage limits are unavailable for this provider")
            return false
        }
        let banner = UsageLimitsBannerView(report: report)
        banner.onOpenURL = { url in if let u = SafeExternalURL.parse(url) { NSWorkspace.shared.open(u) } }
        for (account, view) in banner.resetViews {
            guard let target = account.resetCreditTarget ?? account.instanceId.map({ .instance($0) }) else { continue }
            view.onUse = { [weak self, weak view] in
                guard let self, let view else { return }
                UsageResetCredit.confirmAndUse(in: self.panel.window, environments: self.environments, environmentId: env, target: target, choice: view.chosen) { busy, status in
                    view.busy = busy
                    if let status { view.statusText = status }
                }
            }
        }
        panel.usageLimitsBanner = banner
        return true
    }

    /// The panel belongs to one thread and model; another thread or provider drops it.
    func dropUsageLimitsIfStale(instance: String?) {
        guard let banner = panel.usageLimitsBanner else { return }
        if banner.report.accounts.allSatisfy({ $0.instanceId != nil && $0.instanceId != instance }) { panel.usageLimitsBanner = nil }
    }

    func toastPublic(_ kind: ToastQueue.Kind, _ title: String, _ message: String? = nil) { toast(kind, title, message) }

    /// "Invalid keybindings configuration" with `KeybindingsConfigWarning` (KeybindingsConfigWarning.tsx:13-54): the
    /// server's message and "Open keybindings.json" in the preferred editor, disabled without a path or editors.
    private func showKeybindingsWarning(_ message: String, config: ServerProviderConfig) {
        let toast = ToastView(title: "Invalid keybindings configuration", message: message, kind: .warning)
        let open = ButtonView("Open keybindings.json", variant: .outline, size: .xs)
        let editor = OpenInEditors.preferred(available: config.availableEditors, last: UserDefaults.standard.string(forKey: OpenInEditors.lastEditorKey))
        open.isEnabled = config.keybindingsConfigPath != nil && editor != nil
        open.action = { [weak self] in
            guard let self, let path = config.keybindingsConfigPath, let editor, let env = self.environments.primaryId else { return }
            Task { [weak self] in
                do {
                    _ = try await self?.environments.request(env, "shell.openInEditor", OpenInEditors.launchInput(cwd: path, editor: editor))
                } catch {
                    let detail = (error as? RPCClientError)?.typedError?.fields["message"]?.stringValue ?? "Unknown error opening file."
                    self?.toast(.error, "Unable to open keybindings file", detail)
                }
            }
        }
        toast.descriptionButton = open
        _ = panel.toasts.show(toast)
    }

    private func toast(_ kind: ToastQueue.Kind, _ title: String, _ message: String? = nil) {
        _ = panel.toasts.show(ToastView(title: title, message: message, kind: kind))
    }

    private static func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }

    /// `stashCurrentPrompt`: an empty composer restores the only entry or opens the menu. Files must
    /// be uploaded and keep their reference; the entry is written before the composer clears, and
    /// images are encoded into it afterwards.
    private func stashCurrentPrompt() {
        guard let key = draftKey, let env = targetEnvironmentId else { return }
        // An edited queued message moves to the stash, and leaves the queue so it never sends
        // (`editingQueuedMessage`, 6316 useComposerStash.ts, useQueuedRunEdit.ts:277-287, #44881).
        let editing = queuedEdit
        if let editing, !editing.canMoveToStash { return }
        let attachKey = attachmentKey ?? key
        if (preparingImages[attachKey] ?? 0) > 0 {
            toast(.info, "Still bringing a pasted attachment into this message.", "Stash again once its chip resolves.")
            return
        }
        let trimmedPrompt = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A trailing chip parses only with whitespace after it, so one space stays to restore it (#28352 at 4928).
        let trimmedEnd = (String(composer.text.reversed().drop(while: \.isWhitespace).reversed()) as NSString).length
        let endsWithChip = ComposerInlineTokens.collect(composer.text).last.map { NSMaxRange($0.range) == trimmedEnd } ?? false
        let prompt = endsWithChip ? trimmedPrompt + " " : trimmedPrompt
        let attachments = currentAttachments
        let images = attachments.filter { $0.kind == .image }, files = attachments.filter { $0.kind == .file }
        if prompt.isEmpty, attachments.isEmpty {
            if editing != nil { return }
            if stash.entries.count == 1, let only = stash.entries.first, (only.pendingImageCount ?? 0) == 0 {
                restoreStash(only)
            } else {
                toggleStashMenu()
            }
            return
        }
        var stashedFiles: [PromptStashEntry.File] = []
        for file in files {
            guard file.status == .ready, let attachmentId = file.attachmentId, file.environmentId == env else {
                toast(.error, "Wait for file uploads before stashing this prompt")
                return
            }
            stashedFiles.append(.init(id: file.id, name: file.name, mimeType: file.mimeType, sizeBytes: file.sizeBytes,
                                      attachmentId: attachmentId, environmentId: env))
        }
        let snapshot = [key, prompt, attachments.map { "\($0.kind.rawValue):\($0.id)" }.joined(separator: ",")].joined(separator: "\n")
        guard stashInFlight.insert(snapshot).inserted else { return }
        let referenced = contextRecords(for: prompt)
        // The reply rides first, so it comes back with the prompt (useComposerStash.ts:518-530 at 4928).
        let reply = editing.map { $0.reply } ?? replyTargets[key]
        let records = (reply.map { [$0] } ?? []) + ComposerContext.referencedIds(prompt).compactMap { referenced[$0] }
        let entryId = UUID().uuidString.lowercased()
        let entry = PromptStashEntry(id: entryId, createdAt: Self.isoNow(), prompt: prompt, files: stashedFiles.isEmpty ? nil : stashedFiles,
                                     unreadableImageNames: [], pendingImageCount: images.count, records: records.isEmpty ? nil : records)
        let (full, written) = stash.stash(entry)
        if full {
            stashInFlight.remove(snapshot)
            toast(.warning, "Stash is full",
                  "The stash holds \(PromptStashStore.maxEntries) prompts. Restore or delete one to make room; the composer was left as-is.")
            return
        }
        guard written else {
            stashInFlight.remove(snapshot)
            toast(.error, "Could not stash this prompt", "The stash could not be written to disk, so the composer was left as-is.")
            return
        }
        // Everything the entry carries leaves the draft with it; images are uploaded again on restore.
        draftAttachments[attachKey] = nil
        if editing == nil, reply != nil { replyTargets[key] = nil; updateReplyBanner() }
        for image in images { release(image) }
        composer.text = ""
        remember("")
        if let editing {
            endEdit()
            queueCommand("queued-run.cancel", ["runId": .string(editing.runId.rawValue)])
        }
        // An image-only prompt leaves the text unchanged, so nothing else redraws the attachment chips.
        refresh()
        pulseStashBadge()
        guard !images.isEmpty else { stashInFlight.remove(snapshot); return }
        let directory = stash.directory
        Task { [weak self] in
            var candidates: [(image: PromptStashEntry.Image, chars: Int)] = [], unreadable: [String] = [], oversized: [String] = []
            for image in images {
                let file = "\(entryId)-\(image.id).img"
                switch await ComposerImageIO.stashCopy(image.fileURL, mimeType: image.mimeType, to: directory.appendingPathComponent(file)) {
                case .success(let copy):
                    candidates.append((.init(id: image.id, name: image.name, mimeType: copy.mimeType, sizeBytes: copy.bytes, file: file),
                                       ComposerImageIO.dataURLChars(bytes: copy.bytes, mimeType: copy.mimeType)))
                case .failure(.tooLarge): oversized.append(image.name)
                case .failure(.unreadable): unreadable.append(image.name)
                }
            }
            guard let self else { return }
            stashInFlight.remove(snapshot)
            let (kept, dropped) = PromptStashStore.partition(candidates)
            for c in candidates where !kept.contains(c.image) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(c.image.file)) }
            if !stash.finalizeImages(entryId, images: kept, dropped: oversized + dropped, unreadable: unreadable) {
                for image in kept { try? FileManager.default.removeItem(at: directory.appendingPathComponent(image.file)) }
                toast(.warning, "Stashed images were not saved", "The prompt was restored or deleted before its images finished saving.")
            }
        }
    }

    /// The badge lifts to full opacity and the count turns primary for 1.2 s (`pulseStashBadge`).
    private func pulseStashBadge() {
        stashPulseWork?.cancel()
        panel.stashBadge.pulse()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.panel.stashBadge.pulsing = false } }
        stashPulseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func deleteUpload(_ attachmentId: String, environmentId: String) {
        guard let supervisor = environments.session(environmentId)?.supervisor else { return }
        Task { _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(attachmentId)])) }
    }

    /// `restoreStashEntry`: files only in the environment that holds them, checked against the
    /// server first (uploads expire after 24 hours); the text joins the current prompt after a
    /// blank line; images upload again; anything that did not come back is listed in one warning.
    /// An answer to an agent's question carries no machines, so a stash with machine mentions waits for it
    /// (`refuseMachinesInAnswer`, useComposerStash.ts at 4928, #28780). Checked again after the file check.
    private func refusesMachinesInAnswer(_ entry: PromptStashEntry) -> Bool {
        guard !requests.userInputs.isEmpty, entry.records?.contains(where: { $0["kind"]?.stringValue == "environment" }) == true else { return false }
        toast(.error, "Stashed machines can't go in an answer", "Restore this prompt after the agent's question is answered.")
        return true
    }

    private func restoreStash(_ menuEntry: PromptStashEntry) {
        guard let key = draftKey, let env = targetEnvironmentId else { return }
        if refusesMachinesInAnswer(menuEntry) { return }
        let files = menuEntry.files ?? []
        if files.contains(where: { $0.environmentId != env }) {
            toast(.error, "Stashed files belong to another environment", "Restore this prompt in the environment that received its files.")
            return
        }
        setStashMenu(false)
        let supervisor = shell?.supervisor
        Task { [weak self] in
            var expired = Set<String>()
            for file in files {
                guard let supervisor else { break }
                do {
                    _ = try await supervisor.request("assets.createUrl", payload: .object([
                        "resource": .object(["_tag": .string("attachment"), "attachmentId": .string(file.attachmentId)])]))
                } catch let error as RPCClientError where error.typedError?.tag == "AssetAttachmentNotFoundError" {
                    expired.insert(file.attachmentId)
                } catch {}
            }
            // A target switch during the check leaves the entry for where the user is now.
            guard let self, draftKey == key, !refusesMachinesInAnswer(menuEntry) else { return }
            finishRestore(menuEntry.id, key: key, env: env, expired: expired)
        }
    }

    private func finishRestore(_ id: String, key: String, env: String, expired: Set<String>) {
        let (taken, durable) = stash.take(id)
        guard let entry = taken else { return }
        if !durable {
            toast(.warning, "Restored prompt may reappear in the stash", "The stash could not be updated on disk, so this entry could still be there after a relaunch.")
        }
        for record in entry.records ?? [] where record["kind"]?.stringValue != "response" {
            if let contextId = record["contextId"]?.stringValue { menuState.records[contextId] = record }
        }
        // A reply only makes sense in the thread that holds the response, and one already pending wins (useComposerStash.ts:243-253).
        if case .thread(let id) = target, replyTargets[key] == nil,
           let reply = entry.records?.first(where: { $0["kind"]?.stringValue == "response" }),
           let citation = reply["citation"], citation["environmentId"]?.stringValue == id.environmentId,
           [id.localId.rawValue, id.rawValue].contains(citation["threadId"]?.stringValue ?? "") {
            replyTargets[key] = reply
            updateReplyBanner()
        }
        var existing = draftAttachments[key] ?? []
        var reasons: [String] = []
        var expiredNames: [String] = [], unrestored: [String] = []
        var capacity = max(0, ComposerAttachmentRules.maxAttachments - existing.count)
        var restoredFiles: [ComposerAttachment] = []
        for file in entry.files ?? [] where !existing.contains(where: { $0.id == file.id }) {
            if expired.contains(file.attachmentId) { expiredNames.append(file.name); continue }
            guard capacity > 0 else { unrestored.append(file.name); deleteUpload(file.attachmentId, environmentId: env); continue }
            capacity -= 1
            restoredFiles.append(ComposerAttachment(id: file.id, kind: .file, name: file.name, mimeType: file.mimeType, sizeBytes: file.sizeBytes,
                                                    fileURL: Self.attachmentWorkDirectory, status: .ready, attachmentId: file.attachmentId,
                                                    environmentId: env))
        }
        var restoredImages: [ComposerAttachment] = []
        var unrestoredImages: [String] = []
        let work = Self.attachmentWorkDirectory
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for image in entry.attachments where !existing.contains(where: { $0.id == image.id }) {
            guard capacity > 0 else { unrestoredImages.append(image.name); continue }
            let copy = work.appendingPathComponent(UUID().uuidString + "-" + image.name)
            guard (try? FileManager.default.copyItem(at: stash.imageURL(image), to: copy)) != nil else { unrestoredImages.append(image.name); continue }
            capacity -= 1
            restoredImages.append(ComposerAttachment(id: image.id, kind: .image, name: image.name, mimeType: image.mimeType,
                                                     sizeBytes: image.sizeBytes, fileURL: copy, environmentId: env))
        }
        stash.removeImages(of: entry)
        existing += restoredFiles + restoredImages
        draftAttachments[key] = existing
        // An image-only stash adds no blank lines to what is already in the composer.
        let current = composer.text
        var next = entry.prompt.isEmpty ? current
            : current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? entry.prompt
            : current.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) + "\n\n" + entry.prompt
        // Restored files keep a chip (`appendReference`).
        let ids = Set(ComposerContext.referencedIds(next))
        let missing = restoredFiles.filter { !ids.contains($0.contextId) }.map(\.reference)
        if !missing.isEmpty { next += (next.isEmpty || next.hasSuffix(" ") || next.hasSuffix("\n") ? "" : " ") + missing.joined(separator: " ") + " " }
        if next != current {
            composer.text = next
            remember(next)
        }
        for image in restoredImages { startUpload(image.id, key: key) }
        if !entry.droppedImageNames.isEmpty { reasons.append("\(entry.droppedImageNames.joined(separator: ", ")) exceeded the stash size limit when this prompt was saved.") }
        if let unreadable = entry.unreadableImageNames, !unreadable.isEmpty { reasons.append("\(unreadable.joined(separator: ", ")) could not be read when this prompt was saved.") }
        let limited = unrestoredImages + unrestored
        if !limited.isEmpty { reasons.append("\(limited.joined(separator: ", ")) could not be restored: the composer is at its \(ComposerAttachmentRules.maxAttachments)-attachment limit.") }
        // ponytail: an expired file is dropped with this note; T3 keeps it as an "Attach again" row
        if !expiredNames.isEmpty { reasons.append("\(expiredNames.joined(separator: ", ")): stashed files are kept for 24 hours and this upload expired. Attach the file again.") }
        if !reasons.isEmpty { toast(.warning, "Some attachments were not restored", reasons.joined(separator: " ")) }
        refresh()
        composer.focus()
    }

    /// `deleteStashEntry`: the entry's file uploads go too.
    /// The x and Cmd-Backspace ask first: a stashed prompt can be long and is gone for good once deleted. CandyWrapper's
    /// own guard (the user lost a big prompt to one click); T3 deletes at once.
    private func deleteStash(_ entry: PromptStashEntry) {
        // No window to ask in: keep the prompt.
        guard let window = composer.window, stashDeleteConfirm == nil, !ModalHost.isPresented(in: window) else { return }
        let preview = entry.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = preview.count > 80 ? String(preview.prefix(80)) + "…" : preview
        let dialog = DialogView(kind: .alertDialog, title: "Delete this stashed prompt?",
                                message: excerpt.isEmpty ? "It can't be restored." : "\u{201C}\(excerpt)\u{201D} can't be restored.")
        let cancel = ButtonView("Cancel", variant: .outline)
        let ok = ButtonView("Delete", variant: .destructive)
        dialog.footerButtons = [cancel, ok]
        let host = ModalHost.present(dialog, in: window)
        host.onDismiss = { [weak self] in self?.stashDeleteConfirm = nil }
        cancel.action = { [weak host] in host?.close() }
        ok.action = { [weak self, weak host] in
            self?.stashDeleteConfirm = nil
            host?.close()
            self?.deleteStashNow(entry)
        }
        stashDeleteConfirm = ok.action
    }

    private func deleteStashNow(_ entry: PromptStashEntry) {
        let (removed, durable) = stash.take(entry.id)
        if stash.entries.isEmpty { setStashMenu(false) }
        if let removed {
            stash.removeImages(of: removed)
            if durable { for file in removed.files ?? [] { deleteUpload(file.attachmentId, environmentId: file.environmentId) } }
        }
        if !durable { toast(.warning, "Stash entry may come back", "The stash could not be updated on disk, so this prompt could reappear after a relaunch.") }
    }
}


// MARK: Find in thread
extension ComposerController {
    @discardableResult
    func openThreadFind() -> Bool {
        guard let id = openThreadId else { return false }
        guard serverConfig.capabilities.contains("threadFind") else {
            toast(.warning, "Thread search is unavailable on this server.", "Update the server to enable it.")
            return true
        }
        threadFindTarget = id
        panel.findOpen = true
        panel.timeline.releaseFollowForNavigation()
        panel.layoutSubtreeIfNeeded()
        panel.findBar.focus()
        return true
    }

    /// `requestThreadFindQuery` (chat/threadFindActionBus.ts): find opened on `query` in the thread just opened,
    /// starting at `startEntryId`, so a message match from the palette lands in view.
    func openThreadFind(_ id: ThreadId, query: String, startEntryId: String?) {
        guard openThreadId == id, openThreadFind(), panel.findOpen else { return }
        // Setting the text runs a search through the bar's change handler, so the start goes in after it.
        panel.findBar.input.text = query
        threadFindStartEntryId = startEntryId
        searchThread()
    }

    private func restoreThreadFindForRoute() {
        if threadFindTarget != openThreadId {
            if let previous = threadFindTarget, panel.findOpen {
                threadFindSessions[previous] = .init(query: panel.findBar.input.text, result: threadFindResult)
            }
            closeThreadFind(preserveSession: true, focus: false)
            if let id = openThreadId, let saved = threadFindSessions[id] {
                threadFindTarget = id
                panel.findOpen = true
                panel.findBar.input.text = saved.query
                threadFindResult = saved.result
                panel.timeline.threadFindQuery = saved.query
                panel.findBar.present(query: saved.query, index: saved.result?.activeIndex ?? 0, total: saved.result?.totalMatches ?? 0)
                panel.timeline.releaseFollowForNavigation()
                threadFindNeedsReveal = true
            }
        }
        if threadFindNeedsReveal, let id = openThreadId, projection?.thread.id == id.localId {
            threadFindNeedsReveal = false
            if let match = threadFindResult?.match { panel.revealThreadFind(match) }
            searchThread(preserveSelection: true)
        }
    }

    private func closeThreadFind(preserveSession: Bool = false, focus: Bool = true) {
        if !preserveSession, let id = threadFindTarget { threadFindSessions[id] = nil }
        threadFindNeedsReveal = false
        threadFindStartEntryId = nil
        let wasOpen = panel.findOpen
        threadFindGeneration += 1
        threadFindTask?.cancel(); threadFindTask = nil
        threadFindRefreshTask?.cancel(); threadFindRefreshTask = nil
        threadFindSearching = false; threadFindRefreshPending = false
        threadFindResult = nil; threadFindTarget = nil
        panel.findOpen = false
        panel.timeline.threadFindQuery = ""
        if let bar = panel.lazyFindBar.loaded, !bar.input.text.isEmpty { bar.input.text = "" }
        if wasOpen && focus { focusComposer() }
    }

    private func scheduleThreadFindRefresh() {
        guard !threadFindSearching, threadFindRefreshTask == nil, threadFindRefreshPending else { return }
        threadFindRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard let self else { return }
            self.threadFindRefreshTask = nil
            self.threadFindRefreshPending = false
            self.searchThread(preserveSelection: true)
        }
    }

    private func searchThread(delta: Int = 0, preserveSelection: Bool = false) {
        if delta != 0, threadFindResult?.complete == false { return }
        threadFindRefreshTask?.cancel(); threadFindRefreshTask = nil
        threadFindGeneration += 1
        threadFindTask?.cancel()
        let generation = threadFindGeneration
        guard panel.findOpen, let id = openThreadId, let shell else { return }
        let query = String(panel.findBar.input.text.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
        panel.timeline.threadFindQuery = query
        let old = threadFindResult
        if delta == 0 && !preserveSelection { threadFindResult = nil }
        threadFindSearching = !query.isEmpty
        panel.findBar.present(query: query, index: 0, total: 0, loading: !query.isEmpty)
        guard !query.isEmpty else { return }
        var payload: [String: JSONValue] = ["threadId": .string(id.localId.rawValue), "query": .string(query)]
        if delta != 0 || preserveSelection, let match = old?.match {
            payload["start"] = .object(["entryId": .string(match.entryId), "occurrence": .number(Double(match.occurrence))])
            payload["offset"] = .number(Double(delta))
        } else if let entryId = threadFindStartEntryId {
            payload["start"] = .object(["entryId": .string(entryId), "occurrence": .number(0)])
        }
        threadFindStartEntryId = nil
        let supervisor = shell.supervisor
        let progressive = serverConfig.capabilities.contains("threadFindProgressive")
        let requestPayload = JSONValue.object(payload)
        threadFindTask = Task { [weak self] in
            do {
                if delta == 0 { try await Task.sleep(for: .milliseconds(100)) }
                try Task.checkCancellation()
                guard let self, self.threadFindGeneration == generation else { return }
                if progressive {
                    self.threadFindTask = supervisor.subscribe("orchestration.searchThreadStream", payload: { requestPayload }) { [weak self] event in
                        await MainActor.run {
                            guard let self, self.threadFindGeneration == generation, self.openThreadId == id else { return }
                            switch event {
                            case .value(let json):
                                do { self.applyThreadFind(try json.decode(as: ThreadFindResult.self), query: query) }
                                catch { self.panel.findBar.present(query: query, index: 0, total: 0, failed: true) }
                            case .interrupted:
                                self.threadFindSearching = false
                                self.threadFindTask?.cancel()
                                self.panel.findBar.present(query: query, index: 0, total: 0, failed: true)
                            case .subscribed: break
                            }
                        }
                    }
                } else {
                    let json = try await supervisor.request("orchestration.searchThread", payload: requestPayload)
                    guard !Task.isCancelled, self.threadFindGeneration == generation, self.openThreadId == id else { return }
                    self.applyThreadFind(try json.decode(as: ThreadFindResult.self), query: query)
                }
            } catch {
                guard let self, !Task.isCancelled, self.threadFindGeneration == generation else { return }
                self.threadFindSearching = false
                self.panel.findBar.present(query: query, index: 0, total: 0, failed: true)
            }
        }
    }

    private func applyThreadFind(_ result: ThreadFindResult, query: String) {
        let changed = threadFindResult?.match != result.match
        threadFindResult = result
        threadFindSearching = result.complete == false
        panel.findBar.present(query: query, index: result.activeIndex, total: result.totalMatches, counting: threadFindSearching)
        if changed, let match = result.match { panel.revealThreadFind(match) }
        if !threadFindSearching { scheduleThreadFindRefresh() }
    }
}


// MARK: Edit from here
extension ComposerController {
    private func editEarlierPrompt(_ message: ChatMessage) {
        guard let id = openThreadId, let projection, let key = draftKey, let window = panel.window else { return }
        guard menuProvider?.supportsConversationRollback != false, menuProvider != nil else {
            toast(.warning, "This provider does not support reverting conversation history. Start a new thread instead."); return
        }
        guard !composer.runState.canInterrupt, pendingMessageId == nil, !threadRewindBusy else {
            toast(.warning, "Interrupt the current turn before reverting checkpoints."); return
        }
        guard ComposerAttachmentRules.uploadBlockReason(currentAttachments) == nil else {
            toast(.warning, "Wait for attachments to finish preparing before rewinding."); return
        }
        guard let checkpoint = ThreadPromptRewind.checkpoint(before: message, in: projection) else {
            toast(.warning, "No checkpoint is available before this message."); return
        }
        // `RevertConfirmHost` (ChatOverlayHosts.tsx:209-297 at 5258): "Revert files too" is always there, disabled
        // outside an isolated worktree or when the target's snapshot is missing or failed (#40745), which still
        // rewinds the conversation. CW has no task-folder repositories, so the "repositories" wording never applies.
        let revertsFiles = projection.thread.worktreePath != nil && ThreadPromptRewind.restoresFiles(checkpoint)
        let description = "Rewind chat to before this message. Your prompt and attachments return to the composer."
            + " \u{201C}Revert files too\u{201D} also undoes your own edits."
        let dialog = DialogView(kind: .alertDialog, title: "Edit from here?", message: description)
        let cancel = ButtonView("Cancel", variant: .outline)
        let keep = ButtonView("Revert and keep changes")
        let files = ButtonView("Revert files too", variant: .destructiveOutline)
        files.isEnabled = revertsFiles
        dialog.footerButtons = [cancel, files, keep]
        let host = ModalHost.present(dialog, in: window)
        cancel.action = { [weak host] in host?.close() }
        let perform: (Bool) -> Void = { [weak self, weak host] restoreFiles in
            host?.close()
            guard let self, self.openThreadId == id, let supervisor = self.shell?.supervisor else { return }
            self.threadRewindBusy = true; self.refresh()
            Task {
                defer { self.threadRewindBusy = false; self.refresh() }
                var staged: [ComposerAttachment] = []
                var minted: [String] = []
                var dispatched = false
                let observer = ThreadPromptRewindObserver(supervisor: supervisor, threadId: id.localId, messageId: message.id)
                defer { observer.stop() }
                do {
                    guard let sourceShell = self.environments.session(id.environmentId) else { throw RewindPreparationError("The environment is not connected.") }
                    if (self.draftAttachments[key]?.count ?? 0) + message.attachments.count > ComposerAttachmentRules.maxAttachments {
                        throw RewindPreparationError("Make room for this message's attachments in the composer before rewinding.")
                    }
                    for value in message.attachments {
                        guard let type = value["type"]?.stringValue, let kind = ComposerAttachment.Kind(rawValue: type),
                              let oldId = value["id"]?.stringValue, let name = value["name"]?.stringValue,
                              let mime = value["mimeType"]?.stringValue else { throw RewindPreparationError("This message has an attachment that cannot be restored.") }
                        let asset = try await supervisor.request("assets.createUrl", payload: .object(["resource": .object([
                            "_tag": .string("attachment"), "attachmentId": .string(oldId), "fileName": .string(name), "mimeType": .string(mime)])]))
                        guard let relative = asset["relativeUrl"]?.stringValue, let url = URL(string: relative, relativeTo: sourceShell.http.baseURL)?.absoluteURL else {
                            throw RewindPreparationError("The environment returned an invalid attachment URL.")
                        }
                        let (temp, response) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 30))
                        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                            throw RewindPreparationError("Could not restore attachment: " + name)
                        }
                        let file = Self.attachmentWorkDirectory.appendingPathComponent(UUID().uuidString)
                        try FileManager.default.createDirectory(at: Self.attachmentWorkDirectory, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: temp, to: file)
                        let bytes = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                        var attachment = ComposerAttachment(kind: kind, name: name, mimeType: mime, sizeBytes: bytes, fileURL: file, environmentId: sourceShell.environmentId)
                        staged.append(attachment)
                        let upload = await Self.uploadAttachment(supervisor: supervisor, base: sourceShell.http.baseURL, type: type, name: name, mimeType: mime,
                            sizeBytes: bytes, file: file, onMinted: { minted.append($0) }, onProgress: { _ in })
                        guard case .uploaded(let newId) = upload else { throw RewindPreparationError("Could not restore attachment: " + name) }
                        attachment.attachmentId = newId; attachment.status = .ready
                        staged[staged.count - 1] = attachment
                    }
                    try await observer.wait(present: true)
                    // Recheck mutable guards after staging; never rewind a turn started meanwhile.
                    guard self.openThreadId == id, !self.composer.runState.canInterrupt, self.pendingMessageId == nil,
                          (self.draftAttachments[key]?.count ?? 0) + staged.count <= ComposerAttachmentRules.maxAttachments else {
                        throw RewindPreparationError("The thread changed while preparing the rewind. Try again.")
                    }
                    dispatched = true
                    _ = try await supervisor.request("orchestration.dispatchCommand", payload: ThreadPromptRewind.command(threadId: id.localId, checkpoint: checkpoint, restoreFiles: restoreFiles))
                    try await observer.wait(present: false)
                    let recovery = ThreadPromptAttachmentRestore.restore(text: message.text, context: message.context, attachments: message.attachments, staged: staged)
                    self.draftAttachments[key, default: []] += staged
                    for record in recovery.records {
                        if let contextId = record["contextId"]?.stringValue { self.menuState.records[contextId] = record }
                    }
                    let restored = ThreadPromptRewind.restoredPrompt(draft: self.prompts[key] ?? "", message: recovery.text)
                    self.prompts[key] = restored; self.scheduleSave()
                    if self.draftKey == key { self.composer.text = restored; self.focusComposer() }
                } catch {
                    if dispatched {
                        // The server may have applied rollback before a transport error. Keep staged bytes recoverable.
                        self.draftAttachments[key, default: []] += staged
                        let recovery = ThreadPromptAttachmentRestore.restore(text: message.text, context: message.context, attachments: message.attachments, staged: staged)
                        self.prompts[key] = ThreadPromptRewind.restoredPrompt(draft: self.prompts[key] ?? "", message: recovery.text)
                        for record in recovery.records { if let contextId = record["contextId"]?.stringValue { self.menuState.records[contextId] = record } }
                        if self.draftKey == key { self.composer.text = self.prompts[key] ?? "" }
                        self.scheduleSave()
                    } else {
                        for upload in minted { _ = try? await supervisor.request("attachments.delete", payload: .object(["attachmentId": .string(upload)])) }
                        for attachment in staged { try? FileManager.default.removeItem(at: attachment.fileURL) }
                    }
                    self.toast(.error, "Failed to revert thread state.", error.localizedDescription)
                }
            }
        }
        keep.action = { perform(false) }
        files.action = { perform(true) }
    }
}


extension ComposerController {
    /// `sendStandaloneCommand` (ChatView.tsx:7419-7500): the command runs as its own turn with an optimistic
    /// echo; the draft stays. A failure drops the echo and shows the server's message, else `failure`, in
    /// the thread's error banner. Transport errors stay silent.
    private func sendThreadStandalone(_ text: String, failure: String) {
        guard let key = draftKey else { return }
        threadErrors.set(key, nil)
        Task { [weak self] in
            do { try await self?.dispatchThreadStandalone(text, queue: false, echo: true) }
            catch {
                guard let self else { return }
                if let rpc = error as? RPCClientError, rpc.isTransport { return }
                if error is RewindPreparationError { return } // a thread that can't send stays quiet
                self.threadErrors.set(key, Self.message(error) ?? failure)
                self.refresh()
            }
        }
    }
    func sendAppMessage(_ text: String) async throws { try await dispatchThreadStandalone(text, queue: true) }

    private func dispatchThreadStandalone(_ text: String, queue: Bool, echo: Bool = false) async throws {
        guard let id = openThreadId, let supervisor = shell?.supervisor, let selection = pickers.current.modelSelection,
              !threadRewindBusy, pendingMessageId == nil, queue || !composer.runState.canInterrupt else {
            throw RewindPreparationError("Messages from apps need an available started thread.")
        }
        let picks = pickers.current, picksKey = draftKey
        let messageId = MessageId(UUID().uuidString.lowercased())
        if echo { optimistic.append(ChatMessage(id: messageId, role: .user, text: text, createdAt: T3Timestamp(Date()))) }
        pendingMessageId = messageId; refresh()
        var sent = false
        defer {
            if pendingMessageId == messageId { pendingMessageId = nil }
            if !sent { optimistic.removeAll { $0.id == messageId } }
            refresh()
        }
        if let mode = picks.runtimeModeToPersist {
            _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object([
                "type": .string("thread.runtime-mode.set"), "commandId": .string(UUID().uuidString.lowercased()),
                "threadId": .string(id.localId.rawValue), "runtimeMode": .string(mode.rawValue)]))
        }
        if let mode = picks.interactionModeToPersist {
            _ = try await supervisor.request("orchestration.dispatchCommand", payload: .object([
                "type": .string("thread.interaction-mode.set"), "commandId": .string(UUID().uuidString.lowercased()),
                "threadId": .string(id.localId.rawValue), "interactionMode": .string(mode.rawValue)]))
        }
        _ = try await supervisor.request("orchestration.dispatchCommand", payload: Self.standaloneCommand(
            threadId: id, messageId: messageId, text: text, selection: selection, queue: queue))
        sent = true
        if let picksKey { pickers.store.didSend(picksKey) }
    }

    /// `startThreadTurn` with no dispatch mode for a standalone command (commands.ts:752-776): `auto`,
    /// which the server resolves (`start_immediately` plus `deliveryIntent: auto`); queued app messages
    /// go behind the active run.
    static func standaloneCommand(threadId: ThreadId, messageId: MessageId, text: String, selection: ModelSelection, queue: Bool,
                                  idleCompaction: String? = nil) -> JSONValue {
        OrchestrationCommands.message(threadId: threadId.localId.rawValue, messageId: messageId.rawValue, text: text, selection: selection,
                                      queue: queue, idleCompaction: idleCompaction)
    }

}


extension ComposerController {
    /// `runStopNowItem` (ThreadActivityBanners.tsx:154-195, useThreadLifecycle.tsx:602-616 at 4928): a Stop still
    /// winding down, or one the agent ignored with Force stop where the server has `threadForceStop`.
    private func updateRunStopBanner(_ thread: ThreadShell?) {
        let found = projection.flatMap(RunStop.present)
        // A background Stop matters only while that work is still pending.
        let stop = found?.background == true && (thread?.backgroundTasks.isEmpty ?? true) ? nil : found
        panel.runStopState = stop?.state
        guard let stop, let thread else { return }
        let unresponsive = stop.state == .unresponsive
        let canForce = unresponsive && serverConfig.capabilities.contains(ForceStopThread.capability) && environments.canOperate(thread.id.environmentId)
        let forcing = forceStopping == thread.id
        let banner = panel.lazyRunStopBanner.view
        banner.apply(.init(variant: unresponsive ? .warning : .neutral, icon: unresponsive ? .triangleAlert : .circleStop,
                           title: unresponsive ? "Agent not responding to Stop" : "Stopping",
                           description: unresponsive ? "It may be short on memory. Force stop kills its processes." : nil,
                           actions: canForce ? [forcing ? "Force stopping..." : "Force stop"] : [],
                           elapsedStartedAt: stop.requestedAt.date?.timeIntervalSince1970))
        banner.disabledActions = forcing ? [0] : []
        banner.onAction = { [weak self] index in if index == 0 { self?.forceStop(thread.id, runId: stop.runId) } }
    }

    /// `useForceStopThread` (useForceStopThread.ts:17-64): the run that ignored Stop rides along, so a Force stop left
    /// open can't hit a newer run; `releasing` and `shared` say what kept running.
    /// The machine load popover sends no run (SidebarHostPressureWarning.tsx:325), and `done` re-enables its button.
    func forceStop(_ threadId: ThreadId, runId: RunId?, done: (@MainActor () -> Void)? = nil) {
        guard forceStopping == nil, let supervisor = environments.session(threadId.environmentId)?.supervisor else { done?(); return }
        forceStopping = threadId
        updateThreadBanners()
        Task { [weak self] in
            do {
                let value = try await supervisor.request(ForceStopThread.method, payload: ForceStopThread.input(threadId: threadId.localId, runId: runId))
                guard let self else { return }
                let result = try? JSONDecoder().decode(ForceStopThread.Result.self, from: JSONEncoder().encode(value))
                let others = result?.sharedWithThreadIds.count ?? 0
                if result?.outcome == "releasing" { toast(.info, "Turn stopped; the agent is still shutting down", nil) }
                if result?.outcome == "shared" {
                    toast(.info, "Turn stopped; the agent process kept running",
                          others == 0 ? "It is shared with other working threads. Stop those to free it."
                              : others == 1 ? "It is shared with 1 working thread. Stop that thread to free it."
                              : "It is shared with \(others) working threads. Stop those to free it.")
                }
            } catch let error as RPCClientError where ForceStopThread.isSuperseded(error.typedError.map { .object($0.fields.merging(["_tag": .string($0.tag)]) { a, _ in a }) }) {
                // A newer run started: nothing was stopped and the banner follows the new run.
            } catch {
                self?.toast(.error, "Could not force stop the agent", Self.message(error))
            }
            self?.forceStopping = nil
            self?.updateThreadBanners()
            done?()
        }
    }

    /// `useForceStopThread`'s `canForceStop` for any machine: it advertises `threadForceStop` and this session may
    /// operate there (useForceStopThread.ts:20-26).
    func canForceStop(_ environmentId: String) -> Bool {
        config(environmentId)?.capabilities.contains(ForceStopThread.capability) == true && environments.canOperate(environmentId)
    }

    /// The background work line's Stop: it sends what the composer's Stop sends.
    private func stopBackgroundWork(_ thread: ThreadShell, stopping: Bool) {
        guard !stopping, openThreadId == thread.id else { return }
        let request = BackgroundWorkPresentation.StopRequest(threadId: thread.id, taskIds: Set(thread.backgroundTasks.map(\.taskId)))
        backgroundWorkStop = request
        updateThreadBanners()
        // Acceptance does not end the tasks: "Stopping..." stays while they are listed, and Stop comes back
        // after 10 s for a retry (useThreadLifecycle.tsx:436-473).
        stop { [weak self] accepted in
            guard let self, self.backgroundWorkStop == request else { return }
            if accepted {
                self.backgroundWorkStop?.retryAt = Date().addingTimeInterval(BackgroundWorkPresentation.stopRetryAfter)
                DispatchQueue.main.asyncAfter(deadline: .now() + BackgroundWorkPresentation.stopRetryAfter) { [weak self] in
                    guard let self, self.backgroundWorkStop?.taskIds == request.taskIds, self.backgroundWorkStop?.threadId == thread.id else { return }
                    self.backgroundWorkStop = nil
                    self.updateThreadBanners()
                }
            } else {
                self.backgroundWorkStop = nil
            }
            self.updateThreadBanners()
        }
    }

    /// Watches a lone running command's output until its first text, then lets go and shows Details
    /// (BackgroundWorkDetails.tsx:187-202 at 6316). Nothing is watched without a probe, so a silent command costs one
    /// subscription while it runs and nothing after.
    private func probeOutput(_ probe: BackgroundWorkDetails.Sections.Probe?) {
        guard probe != outputProbe?.probe else { return }
        outputProbe?.task.cancel()
        outputProbe = nil
        guard let probe, let subscribe = panel.model.commandOutput else { return }
        let task = subscribe(probe.threadId, probe.itemId) { [weak self] result in
            guard let self, case .success(let frame) = result, !frame.text.isEmpty, self.outputProbe?.probe == probe else { return }
            self.outputSeenFor = probe.itemId
            self.outputProbe?.task.cancel()
            self.outputProbe = nil
            self.updateBackgroundWorkBanner(self.shellThread)
        }
        outputProbe = (probe, task)
    }

    /// `backgroundWorkBannerItem` (ThreadActivityBanners.tsx:100-170, ChatView.tsx:3791-3819, 3930-3939): shown
    /// only while the thread isn't working. One subagent gets "Show", several get their titles as links; Stop
    /// sends what the composer's Stop sends and reads "Stopping..." until the server accepts it.
    private func updateBackgroundWorkBanner(_ thread: ThreadShell?) {
        let all = composer.runState.canInterrupt ? nil : thread.flatMap { BackgroundWorkPresentation.present($0.backgroundTasks, awaitedMarked: $0.marksAwaitedWork) }
        // The default timeline shows work waiting on the user on its own line (ThreadActivityBanners.tsx:231-250 at 6316).
        let plain = !ThemeRuntime.isDither(dark: panel.effectiveAppearance.isDark)
        let split = plain && all != nil ? thread.map { BackgroundWorkPresentation.split($0.backgroundTasks, awaitedMarked: $0.marksAwaitedWork) } : nil
        let presentation = split.map(\.background) ?? all
        var inlineDetails: (ThreadShell, BackgroundWorkDetails.Sections)?
        defer { showInlineDetails(inlineDetails) }
        panel.showsBackgroundWork = presentation != nil
        panel.showsUserAction = split?.userAction != nil
        guard let thread, all != nil else { probeOutput(nil); return }
        let stopping = BackgroundWorkPresentation.stopPending(backgroundWorkStop, threadId: thread.id, tasks: thread.backgroundTasks)
        if let userAction = split?.userAction {
            let banner = panel.lazyUserActionBanner.view
            // One Stop interrupts the whole run, so it shows here only without other work.
            let actions = presentation == nil ? [stopping ? "Stopping..." : "Stop"] : []
            // Tabler's user-exclamation in `text-info-foreground` (ThreadActivityBanners.tsx:310-311 at 6316).
            var content = ComposerNoticeBannerView.Content(variant: .neutral, icon: .userRound, title: userAction.title,
                                                           description: BackgroundWorkPresentation.compacted(userAction.items).map(\.label).joined(separator: ", "),
                                                           actions: actions)
            content.iconDefinition = .userExclamation
            content.iconTint = \.infoForeground
            banner.apply(content)
            banner.disabledActions = stopping || !environments.canOperate(thread.id.environmentId) ? [0] : []
            banner.onAction = { [weak self] index in if index != nil { self?.stopBackgroundWork(thread, stopping: stopping) } }
        }
        guard let presentation else { probeOutput(nil); return }
        let stopWork: @MainActor () -> Void = { [weak self] in self?.stopBackgroundWork(thread, stopping: stopping) }
        typealias Part = ComposerNoticeBannerView.Content.DescriptionPart
        var parts: [Part] = []
        // Pull request watches read as one label (threadExecution.ts:842-872 at 6316).
        let items = BackgroundWorkPresentation.compacted(presentation.items)
        if items.count > 1 || items.first?.childThreadId != nil {
            for (index, item) in items.enumerated() {
                let separator = index < items.count - 1 ? "," : ""
                if index > 0 { parts.append(Part(text: " ")) }
                if item.childThreadId == nil {
                    parts.append(Part(text: item.label + separator))
                } else {
                    let single = items.count == 1
                    parts.append(Part(text: single ? "Show" : item.label, link: (single ? "Show" : "Open") + " subagent " + item.label))
                    if !separator.isEmpty { parts.append(Part(text: separator)) }
                }
            }
        }
        // Merge neighbouring text so each run measures as one label.
        parts = parts.reduce(into: []) { merged, part in
            if part.link == nil, let last = merged.last, last.link == nil { merged[merged.count - 1].text += part.text } else { merged.append(part) }
        }
        let banner = panel.backgroundWorkBanner
        banner.apply(.init(variant: .neutral, icon: .info, title: presentation.title, actions: [stopping ? "Stopping..." : "Stop"],
                           priority: .activity, dot: presentation.waiting ? .pulsing : .still, descriptionParts: parts))
        banner.disabledActions = stopping || !environments.canOperate(thread.id.environmentId) ? [0] : []
        let links = parts.enumerated().compactMap { $0.element.link == nil ? nil : $0.offset }
        let children = items.compactMap(\.childThreadId)
        banner.onLink = { [weak self] index in
            guard let position = links.firstIndex(of: index), position < children.count else { return }
            self?.openThread?(children[position])
        }
        banner.onAction = { index in if index == 0 { stopWork() } }
        // "Details" opens the Background work dialog, unless it would only repeat a lone task's line
        // (6316 ThreadActivityBanners.tsx:360-367, BackgroundWorkDetails.tsx:145-205).
        let backgroundTasks = thread.backgroundTasks.filter { !$0.needsUserAction || split == nil }
        let details = BackgroundWorkDetails.make(tasks: backgroundTasks, turnItems: projection?.turnItems ?? [], threadId: thread.id.localId,
                                                 lineLabel: items.count == 1 ? items[0].label : nil,
                                                 streamsOutput: panel.model.commandOutputEnabled, outputSeenFor: outputSeenFor)
        probeOutput(details.probe)
        let openDetails: @MainActor () -> Void = { [weak self] in self?.presentBackgroundWorkDetails(thread, details) }
        if !ThemeRuntime.isDither(dark: panel.effectiveAppearance.isDark) {
            let activity = BackgroundWorkPresentation.activity(presentation, turnItems: projection?.turnItems ?? [])
            // No Open: the row's subagent link is enough (ThreadActivityBanners.tsx at 4928, #37079).
            // Details opens the work under the line and reads Hide while open (6360 BackgroundWorkDetails.tsx:178-260).
            let open = !details.repeatsLine && inlineDetailsThread == thread.id
            if open { inlineDetails = (thread, details) }
            let actions = (details.repeatsLine ? [] : [open ? "Hide" : "Details"]) + [stopping ? "Stopping..." : "Stop"]
            banner.apply(.init(variant: .neutral, icon: activity.commandsOnly ? .terminal : .circleDashed,
                               title: activity.title, description: activity.detail, actions: actions,
                               elapsedStartedAt: activity.startedAt?.date?.timeIntervalSince1970))
            banner.disabledActions = stopping || !environments.canOperate(thread.id.environmentId) ? [actions.count - 1] : []
            banner.onAction = { [weak self] index in
                guard let index, let self else { return }
                if index == actions.count - 1 { stopWork(); return }
                inlineDetailsThread = open ? nil : thread.id
                updateBackgroundWorkBanner(shellThread)
            }
        }
        // Redesign's indicator: the short label, and the banner's links and Stop in its menu.
        let canStop = !stopping && environments.canOperate(thread.id.environmentId)
        var menuLinks = items.compactMap { item in
            item.childThreadId.map { child in
                DitherWaitingView.Action(items.count == 1 ? "Show subagent" : item.label) { [weak self] in self?.openThread?(child) }
            }
        }
        if !details.repeatsLine { menuLinks.append(DitherWaitingView.Action("Details", run: openDetails)) }
        let waitsOnUser = thread.backgroundTasks.contains(where: \.needsUserAction)
        panel.waitingIndicator.waitsOnUser = waitsOnUser
        panel.waitingIndicator.configure(title: waitsOnUser ? "Waiting on you" : BackgroundWorkPresentation.shortTitle(presentation), waiting: presentation.waiting,
                                         header: presentation.title, links: menuLinks,
                                         stop: DitherWaitingView.Action(stopping ? "Stopping..." : "Stop", enabled: canStop, run: stopWork))
    }

    /// The "Background work" dialog (6316 BackgroundWorkDetails.tsx:207-356). Its command output streams only while
    /// a block shows, through the open thread's subscription, and stops when the dialog closes.
    private func detailsChildState() -> (ThreadId) -> BackgroundWorkDetailsBody.ChildState {
        let threads = sidebar?.snapshot?.threads ?? []
        return { child in
            let shell = threads.first { $0.id == child || $0.id.localId == child }
            let request: PendingSubagentRequest? = switch shell?.pendingRuntimeRequest?.kind {
            case .userInput?: .userInput
            case nil, .authRefresh?: nil
            default: .approval
            }
            return .init(status: (shell?.activityRunStatus ?? shell?.status)?.rawValue, request: request)
        }
    }

    /// The default themes' details under the status line. Rows open their thread in place; nil closes the panel.
    private func showInlineDetails(_ open: (ThreadShell, BackgroundWorkDetails.Sections)?) {
        guard let (thread, sections) = open else {
            inlineDetailsBuiltFrom = nil
            panel.backgroundWorkDetails = nil
            return
        }
        let childState = detailsChildState()
        let children = sections.agents.map { $0.childThreadId.map(childState) ?? .init() }
        let links = thread.pullRequests ?? []
        if let built = inlineDetailsBuiltFrom, panel.backgroundWorkDetails != nil,
           built.0 == sections, built.1 == children, built.2 == links { return }
        inlineDetailsBuiltFrom = (sections, children, links)
        let body = BackgroundWorkDetailsBody(sections: sections, childState: childState, watchLinks: links,
                                             subscribeOutput: panel.model.commandOutput, inline: true)
        body.onOpenWatch = { [weak self] link in self?.openPullRequest?(link) }
        body.onOpenThread = { [weak self] child in self?.openThread?(child) }
        panel.backgroundWorkDetails = body
    }

    private func presentBackgroundWorkDetails(_ thread: ThreadShell, _ sections: BackgroundWorkDetails.Sections) {
        guard let window = panel.window else { return }
        let sheet = BackgroundWorkDetailsDialog(sections: sections, childState: detailsChildState(),
                                                watchLinks: thread.pullRequests ?? [], subscribeOutput: panel.model.commandOutput)
        sheet.body.maxHeight = max(160, window.frame.height - 64 - 52 - 40)
        let host = ModalHost.present(sheet.dialog, in: window)
        sheet.body.onOpenWatch = { [weak self, weak host] link in
            host?.close()
            self?.openPullRequest?(link)
        }
        sheet.body.onOpenThread = { [weak self, weak host] child in
            host?.close()
            self?.openThread?(child)
        }
    }

    /// The goal controls the thread's provider accepts (`providerGoalControls`, ChatView.tsx at 6347).
    private func goalControls(_ goal: ProviderGoal) -> (canClear: Bool, canResume: Bool) {
        let instance = shellThread?.modelSelection.instanceId
        let driver = serverConfig.providers.first { $0.instanceId == instance }?.driver
        return ThreadGoalPresentation.controls(goal, driver: driver, busy: composer.runState.canInterrupt)
    }

    private func updateThreadBanners() {
        updateFreshSessionBanner()
        updateHeldSend()
        updateReplyBanner()
        updateFallbackBanner()
        let thread = shellThread
        panel.showsGoal = thread?.goal != nil
        if let goal = thread?.goal {
            // Clear stops goal work, so it shows while working; Resume would stop unrelated work, so it waits
            // (ThreadNow goal row, cc0b86ddf1 #25426 at 3814).
            let controls = goalControls(goal)
            let actions = (controls.canResume ? ["Resume"] : []) + (controls.canClear ? ["Clear"] : [])
            panel.goalBanner.apply(.init(variant: .neutral, icon: .target, title: ThreadGoalPresentation.title(goal, working: composer.runState.canInterrupt), description: goal.objective, actions: actions))
        }
        updateBackgroundWorkBanner(thread)
        updateRunStopBanner(thread)
        let limited = thread?.status == .failed && thread?.lastErrorClass == .usageLimit
        panel.showsRecovery = limited
        if let thread, limited {
            let reset = thread.usageLimitResetAt?.date
            let pending = recoveryPending.contains(thread.id)
            let description = recoveryErrors[thread.id] ?? ThreadUsageLimitRecovery.description(thread, requestPending: pending)
            var actions: [String] = []
            if ThreadUsageLimitRecovery.canSchedule(thread) {
                actions = [pending ? "Saving..." : ThreadUsageLimitRecovery.scheduled(thread) ? "Cancel auto-resume" : "Resume at reset"]
                // The snooze button stays as "Wake now" while snoozed (UsageLimitRecoveryBanner.tsx:95-102).
                actions.append(pending ? "Saving..." : ThreadUsageLimitRecovery.snoozed(thread) ? "Wake now" : "Snooze until reset")
            }
            panel.recoveryBanner.apply(.init(variant: .warning, icon: .gauge, title: "Usage limit reached", description: description, actions: actions))
            let resetPassed = (reset ?? .distantPast) <= Date()
            panel.recoveryBanner.disabledActions = pending ? Set(actions.indices) : resetPassed && !ThreadUsageLimitRecovery.snoozed(thread) ? [1] : []
        }
        let deadlines = limited ? thread.map(ThreadUsageLimitRecovery.copyDeadlines) ?? [] : []
        let resetKey = limited ? thread.map { $0.id.rawValue + ":" + deadlines.map { "\($0.timeIntervalSince1970)" }.joined(separator: ",") } : nil
        if resetKey != recoveryResetKey {
            recoveryResetWork?.cancel(); recoveryResetWork = nil; recoveryResetKey = resetKey
            if let next = deadlines.filter({ $0 > Date() }).min() { scheduleRecoveryResetWake(at: next, then: deadlines) }
        }
    }
    /// Snooze greys out at the reset and the copy changes at the reset and the resume time (`useDeadlinePassed`,
    /// UsageLimitRecoveryBanner.tsx:77-82 at 5258). A deadline weeks away wakes early at the timer's 2^31 s cap and
    /// re-arms for the rest, so the banner still updates exactly on time.
    private func scheduleRecoveryResetWake(at reset: Date, then deadlines: [Date]) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if reset > Date() { self.scheduleRecoveryResetWake(at: reset, then: deadlines); return }
            self.updateThreadBanners()
            if let next = deadlines.filter({ $0 > Date() }).min() { self.scheduleRecoveryResetWake(at: next, then: deadlines) }
        }
        recoveryResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(reset.timeIntervalSinceNow + 0.01, 2_147_483), execute: work)
    }

    private func updateThreadRecovery(_ index: Int?) {
        guard let index, let thread = shellThread, !recoveryPending.contains(thread.id), ThreadUsageLimitRecovery.canSchedule(thread), let supervisor = shell?.supervisor else { return }
        let snoozed = ThreadUsageLimitRecovery.snoozed(thread)
        if index == 1, !snoozed, (thread.usageLimitResetAt?.date ?? .distantPast) <= Date() {
            toast(.warning, "The reset time has passed. Retry the thread manually."); return
        }
        guard let payload = ThreadUsageLimitRecovery.update(thread: thread, autoResume: index == 0 ? !ThreadUsageLimitRecovery.scheduled(thread) : nil, snooze: index == 1 ? !snoozed : nil) else { return }
        recoveryPending.insert(thread.id); recoveryErrors[thread.id] = nil; updateThreadBanners()
        Task { [weak self] in
            do { _ = try await supervisor.request("orchestration.dispatchCommand", payload: payload) }
            catch { self?.recoveryErrors[thread.id] = error.localizedDescription }
            self?.recoveryPending.remove(thread.id); self?.updateThreadBanners()
        }
    }
}

/// A scoped observer stays alive across navigation until rollback is confirmed.
/// No polling: ThreadStore changes resume the pending continuation.
@MainActor
private final class ThreadPromptRewindObserver {
    private let store: ThreadStore
    private let messageId: MessageId
    private var subscription: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var waiting: (Bool, CheckedContinuation<Void, Error>)?
    private var present: Bool?
    init(supervisor: ConnectionSupervisor, threadId: ThreadId, messageId: MessageId) {
        self.messageId = messageId
        store = ThreadStore(threadId: threadId, onChange: {})
        let store = self.store
        let wireSubscription = UUID()
        subscription = supervisor.subscribe("orchestration.subscribeThread", keepsRetryingServerFailures: true, payload: {
            ThreadSession.encode(await store.subscribeInput(subscription: wireSubscription))
        }) { [weak self] event in
            guard case .value(let json) = event else { return }
            try await ThreadSession.applyWire(json, to: store, subscription: wireSubscription)
            guard let update = await store.takeUpdate(), let projection = update.projection else { return }
            let contains = projection.messages.contains { $0.id == messageId }
            await self?.received(contains)
        }
    }
    private func received(_ value: Bool) {
        present = value
        if let (expected, continuation) = waiting, expected == value {
            waiting = nil; deadline?.cancel(); deadline = nil; continuation.resume()
        }
    }
    func wait(present expected: Bool) async throws {
        if present == expected { return }
        try await withCheckedThrowingContinuation { continuation in
            waiting = (expected, continuation)
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, let (_, continuation) = waiting else { return }
                waiting = nil
                continuation.resume(throwing: NSError(domain: "ThreadPromptRewind", code: 1, userInfo: [NSLocalizedDescriptionKey: "The conversation has not confirmed the rewind."]))
            }
        }
    }
    func stop() { subscription?.cancel(); deadline?.cancel(); subscription = nil; deadline = nil }
}

private struct RewindPreparationError: LocalizedError { var errorDescription: String?; init(_ message: String) { errorDescription = message } }


extension ComposerController {
    fileprivate func mediaAttachmentURL(_ id: String) async -> URL? {
        guard let shell else { return nil }
        let base = shell.http.baseURL
        guard let result = try? await shell.supervisor.request("assets.createUrl", payload: .object([
            "resource": .object(["_tag": .string("attachment"), "attachmentId": .string(id)])])),
              let relative = result["relativeUrl"]?.stringValue else { return nil }
        return URL(string: relative, relativeTo: base)?.absoluteURL
    }
}


extension ComposerController {
    /// `useWorktreeSetup` (6347 useWorktreeSetup.ts:58-110): the subscription runs while the thread has a worktree, a run
    /// prepares one, or a held setup still runs (Stop settles the run before cleanup publishes the last snapshot). The
    /// card shows the held snapshot through `ThreadWorktreeSetupSnapshot.visible`, so it stays after the turn ends and
    /// after switching back (#47545, #52150) and shows a failure that ends after a follow-up (#47563).
    private func syncWorktreeSetup() {
        let heldRunning = heldWorktreeSetup.map { $0.snapshot.phase == "running" && $0.snapshot.threadId == openThreadId?.localId.rawValue } ?? false
        // A checkout that failed leaves no worktree path, so a run whose preparation can be retried also subscribes
        // (#47530). ponytail: any failed or unstarted interrupted preparing run, not T3's turn-item match.
        let retryable = projection?.runs.contains { $0.workspacePreparation != nil
            && ($0.status.rawValue == "failed" || ($0.status.rawValue == "interrupted" && $0.startedAt == nil)) } ?? false
        let setupApplies = projection?.thread.worktreePath != nil || projection?.runs.last?.status.rawValue == "preparing" || heldRunning || retryable
        let target = setupApplies ? openThreadId : nil
        guard threadWorktreeSetupTarget != target else { showWorktreeSetup(); return }
        threadWorktreeSetupTask?.cancel(); threadWorktreeSetupTask = nil
        // Switching threads drops the held snapshot (`routeChanged`).
        if heldWorktreeSetup?.snapshot.threadId != openThreadId?.localId.rawValue { heldWorktreeSetup = nil }
        threadWorktreeSetupTarget = target
        showWorktreeSetup()
        guard let target, let supervisor = shell?.supervisor else { return }
        panel.timeline.worktreeSetup.onCancel = { [weak self] in
            guard self?.openThreadId == target else { return }
            Task { do { _ = try await supervisor.request("worktreeSetup.cancel", payload: .object(["threadId": .string(target.localId.rawValue)])) }
                catch { self?.toast(.error, "Could not cancel worktree setup", error.localizedDescription) } }
        }
        // Older subscribers reject a snapshot holding the unknown `check-project` stage, so it is asked for (worktreeSetup.ts at 6347).
        let projectCheck = target.environmentId.flatMap { serverConfigs[$0]?.capabilities.contains(BranchToolbarLogic.worktreeLaunchWithoutBaseRef) } == true
        var setupInput: [String: JSONValue] = ["threadId": .string(target.localId.rawValue)]
        if projectCheck { setupInput["includeProjectCheck"] = .bool(true) }
        threadWorktreeSetupTask = supervisor.subscribe("subscribeWorktreeSetup", payload: { [setupInput] in .object(setupInput) }) { [weak self] event in
            guard case .value(let json) = event else { return }
            let snapshot = try? json.decode(as: ThreadWorktreeSetupSnapshot.self)
            await MainActor.run {
                guard let self, self.threadWorktreeSetupTarget == target else { return }
                if let snapshot, snapshot.threadId != target.localId.rawValue { return }
                self.heldWorktreeSetup = ThreadWorktreeSetupSnapshot.hold(self.heldWorktreeSetup, snapshot)
                self.showWorktreeSetup()
                // A held running setup that the server dropped can end the subscription.
                if snapshot == nil { self.syncWorktreeSetup() }
            }
        }
    }

    private func showWorktreeSetup() {
        let held = heldWorktreeSetup?.snapshot
        let shown = held?.threadId == openThreadId?.localId.rawValue ? held : nil
        let runs = (projection?.runs ?? []).map { (status: $0.status.rawValue, started: $0.startedAt != nil, userMessageId: $0.userMessageId?.rawValue,
                                                   requestedAtMs: $0.requestedAt.epochMs) }
        let messages = (projection?.messages ?? []).filter { $0.role == "user" }.map { (id: $0.id.rawValue, createdAtMs: $0.createdAt.epochMs) }
        let visible = ThreadWorktreeSetupSnapshot.visible(shown, runs: runs, messages: messages)
        guard panel.timeline.worktreeSetup.snapshot != visible else { return }
        panel.timeline.worktreeSetup.snapshot = visible
        syncSendBlock()
    }
}

// MARK: - Compaction

/// Manual compaction and the resume offer (ComposerCompaction): who may compact and why not, the
/// meter's popup state and slot, and the Compact chip that compacts a stale Claude session first.
extension ComposerController {
    fileprivate func updateCompaction(showPlan: Bool) {
        let meter = composer.contextWindowMeter
        let provider = menuProvider
        let thread = shellThread
        var gate = ComposerCompaction.Gate()
        gate.isServerThread = openThreadId != nil && projection != nil
        gate.hasCompactableConversation = ComposerCompaction.hasCompactableConversation(projection)
        gate.hasProject = menuProject != nil
        // The locked instance's continuation group bounds the choice once the thread has started.
        let started = ComposerLogic.QueueState.hasStartedSession(projection) || thread?.latestRunId != nil
        gate.providerAvailable = ComposerCompaction.hasAvailableProvider(
            serverConfig.providers, driver: provider?.driver, instanceId: pickers.current.instanceId,
            lockedInstanceId: started ? thread?.modelSelection.instanceId : nil)
        // Working (a run, a send, a rewind), the environment gone, a request open or the plan follow-up.
        gate.busyReason = composer.runState.canInterrupt ? "Wait for the current turn to finish"
            : composer.isBusy ? "Wait for the message to send"
            : shell == nil ? "This environment is unavailable"
            : !requests.isEmpty ? "Answer the open request first"
            : showPlan ? "Choose what to do with the plan first" : nil
        // A typed /compact queues behind a running turn, so the slash menu keeps it then; only the
        // immediate compaction waits for idle (`compactThreadUnavailable`, ChatView.tsx at 6347, #43595).
        var slashGate = gate
        if composer.runState.canInterrupt || composer.isBusy { slashGate.busyReason = nil }
        compactUnavailable = slashGate.disabled
        // ChatComposer.tsx:2154-2155, 7669-7673: no provider at all, a send or a connect also disable the button.
        let noProvider = provider == nil
        let selection = thread?.modelSelection ?? pickers.current.modelSelection
        // `resolveContextWindowModelDisplayName` (ContextWindowMeter.logic.ts:85-98).
        let modelName = selection.map { s in
            serverConfig.providers.first { $0.instanceId == s.instanceId }?.models.first { $0.slug == s.model }.map { ModelNames.trigger($0, driver: serverConfig.providers.first { $0.instanceId == s.instanceId }?.driver, spoken: !ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark)) } ?? s.model
        }
        meter.setCompactState(offered: ComposerCompaction.supportsManualCompaction(provider),
                              disabled: gate.disabled || noProvider || composer.isBusy,
                              reason: gate.reason(specific: ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark))
                                ?? (noProvider ? ComposerCompaction.Gate.unavailable : nil), model: modelName)
        updateMeterSlot()

        // The resume offer (ChatView.tsx:7692-7710). A "Don't ask again" answer to the server's own resume
        // question turns it off for this environment and provider, like the local dismissal (:4185-4204).
        var dismissed = false
        if let environmentId = targetEnvironmentId {
            let key = ComposerCompaction.dismissalKey(environmentId: environmentId, instanceId: pickers.current.instanceId)
            dismissed = UserDefaults.standard.bool(forKey: key)
            if !dismissed, let projection, ComposerCompaction.hasDismissedResume(projection.runtimeRequests) {
                UserDefaults.standard.set(true, forKey: key)
                dismissed = true
            }
        }
        let now = Date()
        let held = projection?.runs.contains { $0.status == .queued && $0.queueHeld == true } ?? false
        // The offer stays off while the resolved idle compaction mode is `off` (ChatView.tsx:2516-2522).
        if let environmentId = targetEnvironmentId,
           ServerSettingsValues(serverConfigs[environmentId]?.settings.raw).resolveIdleCompaction(instanceId: pickers.current.instanceId?.rawValue ?? "claudeAgent") == "off" {
            dismissed = true
        }
        // The fresh session `/clear` armed inherits no context window, so it offers no compaction (ChatView.tsx at 5258, #39133).
        let freshSessionPending = freshSessionAvailable && draftKey.map { freshSessionArms[$0] != nil } == true
        let tokens = ComposerCompaction.resumeTokens(usage: contextWindow, driver: provider?.driver, dismissed: dismissed || freshSessionPending,
                                                     compactDisabled: gate.disabled, hasHeldQueuedRuns: held,
                                                     multipleModels: pickers.currentMultiple != nil, now: now)
        composer.compactBeforeSendTokens = tokens
        composer.keepFullHistory = draftKey.map(fullHistoryThreadKeys.contains) ?? false
        // Not due yet: one wakeup at the moment it is.
        let due = tokens == nil && !dismissed
            ? ComposerCompaction.offerStart(driver: provider?.driver, usedTokens: contextWindow?.used, updatedAt: contextWindow?.updatedAt,
                                            promptCacheTtlMs: contextWindow?.promptCacheTtlMs).flatMap { $0 > now ? $0 : nil }
            : nil
        if resumeOfferWork?.due != due {
            resumeOfferWork?.work.cancel()
            resumeOfferWork = nil
            if let due {
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.resumeOfferWork = nil; self?.refresh() } }
                resumeOfferWork = (due, work)
                DispatchQueue.main.asyncAfter(wallDeadline: .now() + due.timeIntervalSince(now) + 1, execute: work)
            }
        }
    }

    /// #33131 removed T3's context window indicator; Redesign keeps its ring under the composer, as Capy does.
    fileprivate var meterEnabled: Bool { ThemeRuntime.isDither(dark: composer.effectiveAppearance.isDark) }

    /// `shouldReserveContextWindowMeter` (ChatComposer.tsx:2385-2392): the meter's slot stays while a started
    /// thread's detail loads.
    fileprivate func updateMeterSlot() {
        let meter = composer.contextWindowMeter
        let thread = shellThread
        let loading = openThreadId.map { syncStatus.key == $0.rawValue && syncStatus.value == .loading } ?? false
        let reserved = ComposerCompaction.reservesMeter(
            meterEnabled: meterEnabled, detailLoading: loading,
            threadStarted: thread?.latestRunId != nil || thread?.latestUserMessageAt != nil,
            providerReportsContextWindow: menuProvider.map { $0.reportsContextWindow == true })
        guard reserved != meter.reserved else { return }
        meter.reserved = reserved
        composer.needsLayout = true
    }
}

/// Only owned foreground and keep-alive subscriptions announce authoritative request state.
@MainActor
enum QuestionDraftResolution {
    /// The thread, its pending requests and the ones that closed unanswered.
    private static var observers: [(ThreadId, Set<String>, Set<String>) -> Void] = []
    static func observe(_ observer: @escaping (ThreadId, Set<String>, Set<String>) -> Void) { observers.append(observer) }
    static func sink(_ threadId: ThreadId) -> @Sendable (Set<String>, Set<String>) -> Void {
        { pending, unanswered in Task { @MainActor in for observer in observers { observer(threadId, pending, unanswered) } } }
    }
}
