import Foundation
import T3Protocol

// The composer's model, traits and access state per thread, and the exact values the next send
// carries. Nothing here talks to the server: a pick changes draft state only, and the next
// `message.dispatch` (or `launchThread`) sends the selection (I-composer-flow.md 5.3 to 5.7).
// Ported from apps/web/src/composerDraftStore.ts (modelSelectionByProvider, sticky state),
// components/ChatView.tsx:10698-10776 (onProviderModelSelect) and ChatView.logic.ts:1046-1092.

/// A model and its explicitly picked options for one provider instance.
public struct InstanceModelSelection: Codable, Hashable, Sendable {
    public var model: String
    public var options: [ProviderOptionSelection]?
    public init(model: String, options: [ProviderOptionSelection]? = nil) { self.model = model; self.options = options }
}

/// One thread's (or new-thread draft's) unsent picker state.
public struct ComposerModelDraft: Codable, Hashable, Sendable {
    public var activeInstance: ProviderInstanceId?
    public var selectionByInstance: [ProviderInstanceId: InstanceModelSelection] = [:]
    /// Set only when the user picked; seeded selections may be replaced later.
    public var explicit = false
    public var runtimeMode: RuntimeMode?
    public var interactionMode: InteractionMode?
    public init() {}
}

/// Client-global memory that seeds new drafts: the last model per instance, the last options per
/// instance and model, and the last active instance (`stickyModelSelectionByProvider` and friends).
public struct StickyModelState: Codable, Hashable, Sendable {
    public var modelByInstance: [ProviderInstanceId: InstanceModelSelection] = [:]
    public var optionsByModel: [ProviderInstanceId: [String: [ProviderOptionSelection]]] = [:]
    public var activeInstance: ProviderInstanceId?
    public init() {}
}

/// What the composer needs to know about the thread it edits.
public struct ComposerSelectionContext: Sendable {
    public var catalog: ProviderCatalog
    /// The server thread; nil for a new-thread draft.
    public var thread: ThreadShell?
    /// The project's `defaultModelSelection` and `defaultRuntimeMode` overrides.
    public var projectDefaultModel: ModelSelection?
    public var projectDefaultRuntimeMode: RuntimeMode?
    /// Server settings `defaultModelSelection` and `defaultRuntimeMode`.
    public var serverDefaults: ServerThreadDefaults
    /// The thread has a provider session (`activeRuntime !== null`); model changes may be blocked.
    public var hasStartedSession: Bool
    /// The session can hand off to another provider (`supportsProviderSwitchingViaHandoff`, true for Claude).
    public var supportsProviderHandoff: Bool
    /// The client setting `planModeEnabled` (default false). Off means interaction mode is always `default`.
    public var planModeEnabled: Bool
    /// The clock the usage fallback reads; nil is now.
    public var now: Date?
    /// The environment's managed policy: modes above its ceiling stay listed, disabled with the reason.
    public var policy: ManagedPolicy?

    public init(catalog: ProviderCatalog, thread: ThreadShell? = nil, projectDefaultModel: ModelSelection? = nil,
                projectDefaultRuntimeMode: RuntimeMode? = nil, serverDefaults: ServerThreadDefaults = ServerThreadDefaults(),
                hasStartedSession: Bool = false, supportsProviderHandoff: Bool = true, planModeEnabled: Bool = false) {
        self.catalog = catalog; self.thread = thread; self.projectDefaultModel = projectDefaultModel
        self.projectDefaultRuntimeMode = projectDefaultRuntimeMode; self.serverDefaults = serverDefaults
        self.hasStartedSession = hasStartedSession; self.supportsProviderHandoff = supportsProviderHandoff
        self.planModeEnabled = planModeEnabled
    }

    /// `resolveComposerInteractionMode(...).enabled` (ChatView.logic.ts:626-639): the setting is on and
    /// the selected provider exists and does not hide the toggle.
    public func interactionModeEnabled(_ provider: ServerProvider?) -> Bool {
        planModeEnabled && provider != nil && provider?.showInteractionModeToggle != false
    }
}

/// The selection the composer shows and the values its next send carries.
public struct ResolvedComposerSelection: Sendable {
    public let entry: ProviderInstanceEntry?
    public let instanceId: ProviderInstanceId?
    public let modelSlug: String?
    /// Nil when the slug is not in the instance's catalog (shown as is, "Unavailable").
    public let model: ServerProviderModel?
    /// The draft's explicit options (before the implicit fast mode default).
    public let options: [ProviderOptionSelection]?
    /// Descriptors with current values, for the traits menu and its label.
    public let descriptors: [ProviderOptionDescriptor]
    /// `message.dispatch.modelSelection` / `launchThread.modelSelection`. Nil when no provider is usable.
    public let modelSelection: ModelSelection?
    /// The effective mode the access control shows.
    public let runtimeMode: RuntimeMode
    public let runtimeModeOptions: [RuntimeMode]
    /// Why a listed mode can't be picked: above the administrator's ceiling (`resolveRuntimeModeOptions`,
    /// runtimeModeConfig.ts:121-158 at 6360).
    public var runtimeModeDenials: [RuntimeMode: String] = [:]
    /// The shown mode is above the ceiling: sends are refused with this, and `runtimeModeCeilingFallback` is the
    /// broadest mode left (ChatComposer.tsx:1251-1256).
    public var runtimeModeCeilingDenial: String? { runtimeModeDenials[runtimeMode] }
    public var runtimeModeCeilingFallback: RuntimeMode?
    /// Set when an existing thread's mode must change before the send: `thread.runtime-mode.set`.
    public let runtimeModeToPersist: RuntimeMode?
    /// `message.dispatch.interactionMode`; always `default` unless plan mode is on.
    public let interactionMode: InteractionMode
    public let interactionModeToPersist: InteractionMode?
    /// Set when a new thread starts on the fallback because the default's provider is out of usage (#26164).
    public var fallback: UsageFallback.Resolution? = nil

    /// The model trigger's label (`triggerTitle`, ProviderModelPicker.tsx:85-91).
    public var triggerLabel: String { modelTriggerLabel(spoken: true) }

    public func modelTriggerLabel(spoken: Bool) -> String {
        if let model { return ModelNames.trigger(model, driver: entry?.driver, spoken: spoken) }
        if let first = entry?.models.first, modelSlug == nil { return ModelNames.trigger(first, driver: entry?.driver, spoken: spoken) }
        return modelSlug ?? "Choose model"
    }
}

/// A new thread's models when the user shift-clicks several (`draftFanoutStateAtom`, ChatView.tsx:1990-2010):
/// each send starts one thread and worktree per model (docs/user/thread-sidebar.md "Start in the background").
public enum ModelFanout {
    /// `onToggleModel` (ChatComposer.tsx:5508-5533): a shift-click adds or removes the model. Two or
    /// more stay a fan-out; one left goes back to a single pick (`single`).
    public static func toggle(_ current: [ModelSelection]?, base: ModelSelection, instance: ProviderInstanceId, model: String)
        -> (selections: [ModelSelection]?, single: ModelSelection?) {
        let list = current ?? [base]
        let matches = { (s: ModelSelection) in s.instanceId == instance && s.model == model }
        let next = list.contains(where: matches) ? list.filter { !matches($0) } : list + [ModelSelection(instanceId: instance, model: model)]
        if next.count > 1 { return (next, nil) }
        return (nil, next.first ?? base)
    }

    /// `multipleLabel` (ProviderModelPicker.tsx:179-186): two names, then "N more"; "Choose models" when empty.
    public static func triggerLabel(_ names: [String]) -> String {
        guard !names.isEmpty else { return "Choose models" }
        return names.prefix(2).joined(separator: ", ") + (names.count > 2 ? ", \(names.count - 2) more" : "")
    }

    public static func key(_ s: ModelSelection) -> String { "\(s.instanceId.rawValue):\(s.model)" }
}

/// Per-thread drafts, sticky state and favorites, persisted in UserDefaults (T3 keeps the same data
/// in localStorage: `t3code:composer-drafts:v1` and the client setting `favorites`).
@MainActor
public final class ComposerSelectionStore {
    public private(set) var drafts: [String: ComposerModelDraft] = [:]
    public private(set) var sticky = StickyModelState()
    public private(set) var favorites: [ModelFavorite] = []

    private let defaults: UserDefaults?
    static let stateKey = "CandyWrapper.composerModelState.v1"
    static let favoritesKey = "CandyWrapper.modelFavorites.v1"

    private struct Persisted: Codable {
        var drafts: [String: ComposerModelDraft]
        var sticky: StickyModelState
    }

    /// `defaults` nil keeps everything in memory (tests, previews).
    public init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.stateKey), let p = try? JSONDecoder().decode(Persisted.self, from: data) {
            drafts = p.drafts
            sticky = p.sticky
        }
        if let data = defaults?.data(forKey: Self.favoritesKey), let f = try? JSONDecoder().decode([ModelFavorite].self, from: data) {
            favorites = f
        }
    }

    // ponytail: writes the whole state on every pick (a few KB); T3 debounces 300ms, debounce if drafts grow large
    private func save() {
        guard let defaults else { return }
        if let data = try? JSONEncoder().encode(Persisted(drafts: drafts, sticky: sticky)) { defaults.set(data, forKey: Self.stateKey) }
    }

    // MARK: Favorites

    public func isFavorite(_ instance: ProviderInstanceId, _ model: String) -> Bool {
        favorites.contains { $0.provider == instance && $0.model == model }
    }

    /// Adds or removes one favorite and writes the whole array, like `updateSettings({favorites})`.
    public func toggleFavorite(_ instance: ProviderInstanceId, _ model: String) {
        if let i = favorites.firstIndex(where: { $0.provider == instance && $0.model == model }) {
            favorites.remove(at: i)
        } else {
            favorites.append(ModelFavorite(provider: instance, model: model))
        }
        if let defaults, let data = try? JSONEncoder().encode(favorites) { defaults.set(data, forKey: Self.favoritesKey) }
    }

    // MARK: Resolution

    /// Section 5.3: draft, then thread, then project default, then (new drafts) sticky and server
    /// defaults, then the instance default.
    public func resolve(_ key: String, _ ctx: ComposerSelectionContext) -> ResolvedComposerSelection {
        var draft = drafts[key] ?? ComposerModelDraft()
        let thread = ctx.thread
        // A seeded model is what an unstarted thread sends; once the thread has run, its own selection wins unless the
        // user picked (`draftModelSelectionApplies` and `threadHasStarted`, chatThreadActions.ts at 4928, #24619).
        if let thread, !draft.explicit, thread.latestRunId != nil || thread.latestUserMessageAt != nil || ctx.hasStartedSession {
            draft.activeInstance = nil
            draft.selectionByInstance = [:]
        }
        let isNew = thread == nil
        var candidates: [ProviderInstanceId?] = [draft.activeInstance, thread?.providerInstanceId,
                                                 thread?.modelSelection.instanceId, ctx.projectDefaultModel?.instanceId]
        if isNew { candidates += [sticky.activeInstance, ctx.serverDefaults.defaultModelSelection?.instanceId] }
        // A new draft without a pick of its own starts on the fallback while the default's provider is out of usage
        // (useHandleNewThread.ts:171-189 at 4928): the configured default, else, without a sticky provider, the first
        // instance's default model.
        var fallback: UsageFallback.Resolution?
        if isNew, draft.activeInstance == nil, let backup = ctx.serverDefaults.fallbackModelSelection {
            let configured = ctx.projectDefaultModel ?? ctx.serverDefaults.defaultModelSelection
            let byDefault = configured ?? (sticky.activeInstance == nil ? UsageFallback.providerDefault(ctx.catalog) : nil)
            fallback = UsageFallback.resolve(defaultSelection: byDefault, fallback: backup, catalog: ctx.catalog, now: ctx.now ?? Date())
            if fallback != nil { candidates = [backup.instanceId] }
        }
        let entry = ctx.catalog.resolveInstance(candidates)

        var slug: String?, options: [ProviderOptionSelection]?
        if let id = entry?.id {
            var sources: [InstanceModelSelection?] = [draft.selectionByInstance[id]]
            func from(_ s: ModelSelection?) -> InstanceModelSelection? {
                guard let s, s.instanceId == id else { return nil }
                let o = s.optionSelections
                return InstanceModelSelection(model: s.model, options: o.isEmpty ? nil : o)
            }
            sources += [from(thread?.modelSelection), from(ctx.projectDefaultModel)]
            if isNew { sources += [sticky.modelByInstance[id], from(ctx.serverDefaults.defaultModelSelection)] }
            // The fallback's own model and options: an effort saved under an alias stays (#27859).
            if let fallback { sources = [from(fallback.selection)] }
            let found = sources.compactMap { $0 }
            slug = found.first?.model ?? entry?.defaultModel
            // Options follow the same chain but only from sources naming this model. A started thread's options, even
            // none, outrank the project's (#16546 at 4928, modelSelection.ts `selectionsByInstance(thread ?? project)`).
            let optionSources = fallback != nil || thread == nil ? found
                : ([draft.selectionByInstance[id], from(thread?.modelSelection)]).compactMap { $0 }
            // Options belong to their model, an alias counting as the model (`composerModelIdentity`, #36621,
            // composerDraftStore.ts at 4928): a pick of another model takes none of the thread's.
            let shown = slug.map { entry?.model($0)?.slug ?? $0 }
            options = optionSources.first { (entry?.model($0.model)?.slug ?? $0.model) == shown && $0.options != nil }?.options
            // A disabled instance falls back to another of its driver: with no pick of its own, the fallback shows the
            // model and options picked on the requested instance when it lists that model (`withFallbackInstanceOptions`,
            // #23957, composerDraftStore.ts at 4928). Options picked with another model stay behind.
            if fallback == nil, let requested = candidates.lazy.compactMap({ $0 }).first, requested != id,
               let entry, ctx.catalog.entry(requested)?.driver == entry.driver {
                func on(_ s: ModelSelection?) -> InstanceModelSelection? {
                    guard let s, s.instanceId == requested else { return nil }
                    return InstanceModelSelection(model: s.model, options: s.optionSelections.isEmpty ? nil : s.optionSelections)
                }
                let carried = [draft.selectionByInstance[requested], on(thread?.modelSelection), on(ctx.projectDefaultModel)].compactMap { $0 }
                if found.isEmpty, let m = carried.first?.model, entry.model(m) != nil { slug = m }
                if options == nil, let source = carried.first(where: { $0.options != nil }),
                   (entry.model(source.model)?.slug ?? source.model) == slug.map({ entry.model($0)?.slug ?? $0 }) {
                    options = source.options
                }
            }
        }
        var model = slug.flatMap { entry?.model($0) }
        // A session's default marker names its current model, not a missing one (`isRuntimeModelDefaultAlias`, #37528).
        if model == nil, let entry, ModelTraits.isRuntimeDefaultMarker(entry.driver, slug) { model = entry.models.first { $0.isDefault == true } }
        let descriptors = ModelTraits.descriptors(model, selections: options, includePlanAgent: false)
        // Drivers that list models at runtime can briefly leave out the chosen one; it keeps its options meanwhile
        // (`keepsUnavailableModelOptions`, providerModels.ts at 4928, #24872 and #37528).
        let keepsOptions = model == nil && entry.map { ModelTraits.keepsUnavailableModelOptions($0.driver, slug) } == true
        let selection = entry.flatMap { e in slug.map { ModelSelection(instanceId: e.id, model: model?.slug ?? $0,
                                                                        selections: keepsOptions ? options : ModelTraits.dispatchOptions(model, options)) } }

        // Runtime mode (ChatView.tsx:2200-2208), shown filtered by the provider's supported modes.
        let modes = entry?.runtimeModes ?? RuntimeMode.all
        let wanted = draft.runtimeMode ?? thread.map { RuntimeMode(rawValue: $0.runtimeMode) }
            ?? ctx.projectDefaultRuntimeMode ?? ctx.serverDefaults.defaultRuntimeMode
        let shown = modes.contains(wanted) ? wanted : (modes.first ?? wanted)
        let persistMode = thread.flatMap { t in draft.runtimeMode.flatMap { $0.rawValue != t.runtimeMode ? $0 : nil } }

        let interaction: InteractionMode = ctx.planModeEnabled ? (draft.interactionMode ?? thread?.interactionMode ?? .default) : .default
        let persistInteraction = thread.flatMap { t in interaction != t.interactionMode ? interaction : nil }

        var resolved = ResolvedComposerSelection(entry: entry, instanceId: entry?.id, modelSlug: slug, model: model, options: options,
                                                 descriptors: descriptors, modelSelection: selection, runtimeMode: shown,
                                                 runtimeModeOptions: modes, runtimeModeToPersist: persistMode,
                                                 interactionMode: interaction, interactionModeToPersist: persistInteraction,
                                                 fallback: entry?.id == fallback?.selection.instanceId ? fallback : nil)
        if let policy = ctx.policy {
            for mode in modes { resolved.runtimeModeDenials[mode] = policy.runtimeModeDenial(mode) }
            if resolved.runtimeModeCeilingDenial != nil { resolved.runtimeModeCeilingFallback = policy.clamp(shown, modes: modes) }
        }
        return resolved
    }

    // MARK: Picks

    /// `getStartedThreadModelChangeBlockReason`: the toast text when a started thread can't switch.
    public static func blockReason(from current: ResolvedComposerSelection, to instance: ProviderInstanceEntry, model: String,
                                   _ ctx: ComposerSelectionContext) -> String? {
        guard ctx.hasStartedSession, let currentEntry = current.entry else { return nil }
        if currentEntry.id != instance.id {
            return ctx.supportsProviderHandoff ? nil : "Start a new chat to switch providers"
        }
        if current.modelSlug != model,
           currentEntry.provider.requiresNewThreadForModelChange == true || instance.provider.requiresNewThreadForModelChange == true {
            return "Start a new chat to change models"
        }
        return nil
    }

    /// A model pick (`onProviderModelSelect`). Returns the block reason when the pick is refused.
    @discardableResult
    public func pickModel(_ key: String, instance: ProviderInstanceId, model slug: String, _ ctx: ComposerSelectionContext) -> String? {
        guard let entry = ctx.catalog.entry(instance), let model = entry.model(slug) else { return nil }
        if let reason = Self.blockReason(from: resolve(key, ctx), to: entry, model: model.slug, ctx) { return reason }
        // The new model starts from its remembered options, else its defaults.
        let selection = InstanceModelSelection(model: model.slug, options: sticky.optionsByModel[instance]?[model.slug])
        var draft = drafts[key] ?? ComposerModelDraft()
        draft.activeInstance = instance
        draft.selectionByInstance[instance] = selection
        draft.explicit = true
        drafts[key] = draft
        sticky.modelByInstance[instance] = selection
        sticky.activeInstance = instance
        save()
        return nil
    }

    /// A trait pick: `options` replace the current model's options (`setProviderModelOptions`, persistSticky).
    public func setOptions(_ key: String, _ options: [ProviderOptionSelection]?, _ ctx: ComposerSelectionContext) {
        let current = resolve(key, ctx)
        guard let id = current.instanceId, let slug = current.model?.slug ?? current.modelSlug else { return }
        let selection = InstanceModelSelection(model: slug, options: options)
        var draft = drafts[key] ?? ComposerModelDraft()
        draft.activeInstance = id
        draft.selectionByInstance[id] = selection
        draft.explicit = true
        drafts[key] = draft
        sticky.modelByInstance[id] = selection
        sticky.optionsByModel[id, default: [:]][slug] = options
        save()
    }

    /// An access pick. Persisted at the next send through `runtimeModeToPersist` or `launchThread.runtimeMode`.
    public func setRuntimeMode(_ key: String, _ mode: RuntimeMode) {
        drafts[key, default: ComposerModelDraft()].runtimeMode = mode
        save()
    }

    public func setInteractionMode(_ key: String, _ mode: InteractionMode) {
        drafts[key, default: ComposerModelDraft()].interactionMode = mode
        save()
    }

    /// The model and interaction mode a new thread carries from the thread or draft on screen
    /// (useHandleNewThread.ts:100-125): the composer's pick for its active instance, else the thread's.
    public func carry(from key: String?, thread: ThreadShell?) -> (model: ModelSelection?, interaction: InteractionMode?) {
        let draft = key.flatMap { drafts[$0] }
        var model = thread?.modelSelection
        if let id = draft?.activeInstance, let s = draft?.selectionByInstance[id] {
            model = ModelSelection(instanceId: id, model: s.model, selections: s.options)
        }
        return (model, draft?.interactionMode ?? thread?.interactionMode)
    }

    /// A new-thread surface opens draft `key` (useHandleNewThread.ts:236-275, 390-405). An explicit model pick
    /// stands while the draft is already open; otherwise the project default, else the carried model, replaces the seed, and with neither the
    /// sticky state applies (`resolveNewThreadModelSelectionOverride`, chatThreadActions.ts:47-57). The carried
    /// interaction mode applies, and a draft that wasn't already open goes back to the default access mode.
    public func seedNewDraft(_ key: String, carry: (model: ModelSelection?, interaction: InteractionMode?), carriedFromSameDraft: Bool,
                             projectDefault: ModelSelection?, alreadyOpen: Bool) {
        let before = drafts[key]
        var draft = before ?? ComposerModelDraft()
        // A draft reopened from elsewhere drops even an explicit pick (useHandleNewThread.ts:330-343 at 6347, #47951).
        if !draft.explicit || !alreadyOpen {
            draft.explicit = false
            draft.activeInstance = nil
            draft.selectionByInstance = [:]
            if let s = projectDefault ?? (carriedFromSameDraft ? nil : carry.model) {
                draft.activeInstance = s.instanceId
                let options = s.optionSelections
                draft.selectionByInstance[s.instanceId] = InstanceModelSelection(model: s.model, options: options.isEmpty ? nil : options)
            }
        }
        if let mode = carry.interaction { draft.interactionMode = mode }
        if !alreadyOpen { draft.runtimeMode = nil }
        guard draft != before else { return }
        drafts[key] = draft
        save()
    }

    /// After a successful send the thread carries the selection; drop the draft so the thread's
    /// values show again.
    public func didSend(_ key: String) {
        guard drafts.removeValue(forKey: key) != nil else { return }
        save()
    }

    /// Thread drafts whose model pick the thread already runs drop the pick, so the composer follows later
    /// model changes made on other clients (`subscribeComposerDraftModelReconciliation`, composerDraftStore.ts:4152-4219).
    /// Access and interaction mode picks stay. Returns whether anything changed.
    @discardableResult
    public func reconcileThreadModels(_ threadModel: (String) -> ModelSelection?) -> Bool {
        var changed = false
        for (key, draft) in drafts {
            guard let id = draft.activeInstance, let pick = draft.selectionByInstance[id], let thread = threadModel(key),
                  Self.pickMatchesThread(ModelSelection(instanceId: id, model: pick.model, selections: pick.options), thread) else { continue }
            var kept = ComposerModelDraft()
            kept.runtimeMode = draft.runtimeMode
            kept.interactionMode = draft.interactionMode
            drafts[key] = kept == ComposerModelDraft() ? nil : kept
            changed = true
        }
        if changed { save() }
        return changed
    }

    /// The pick a started server thread should take now, so the next turn from any client runs on it
    /// (`useApplyThreadModelPick`, useApplyThreadModelPick.ts at 4928, #31739). Only an explicit pick on the
    /// thread's own instance applies; another instance replaces the live session and waits for a send.
    public func modelPickToApply(_ key: String, _ ctx: ComposerSelectionContext) -> ModelSelection? {
        guard let thread = ctx.thread, let draft = drafts[key], draft.explicit, let id = draft.activeInstance,
              let pick = draft.selectionByInstance[id], id == thread.modelSelection.instanceId else { return nil }
        let selection = ModelSelection(instanceId: id, model: pick.model, selections: pick.options)
        return Self.pickMatchesThread(selection, thread.modelSelection) ? nil : selection
    }

    /// `draftModelPickMatchesThread` (packages/shared/src/model.ts:119-131): the same instance, model and options in
    /// any order, with `fastMode: false` counted as unset because mobile omits it.
    /// Readers use the first entry for an id, so options sort by id alone and same-id order survives; only the first
    /// `fastMode` counts (model.ts at 6347, #47083).
    public static func pickMatchesThread(_ pick: ModelSelection, _ thread: ModelSelection) -> Bool {
        // UTF-16 units, as JavaScript compares: "café" composed and decomposed are different ids.
        func options(_ s: ModelSelection) -> [[UInt16]] {
            let all = s.optionSelections
            let fast = all.first { $0.id == "fastMode" }.flatMap { $0.value == .bool(false) ? nil : $0 }
            let kept = all.filter { $0.id != "fastMode" } + (fast.map { [$0] } ?? [])
            return kept.enumerated().sorted { a, b in
                a.element.id.utf16.elementsEqual(b.element.id.utf16) ? a.offset < b.offset
                    : a.element.id.utf16.lexicographicallyPrecedes(b.element.id.utf16)
            }.map { _, o in
                let value = switch o.value { case .string(let v): "s" + v; case .bool(let b): b ? "b1" : "b0" }
                return Array((o.id + "\u{0}" + value).utf16)
            }
        }
        return pick.instanceId == thread.instanceId && pick.model == thread.model && options(pick) == options(thread)
    }

    /// A queued message's edit opens on the run's own model (`setModelSelection(target, run.modelSelection,
    /// { explicit: true, replaceOptions: true })`, useQueuedRunEdit.ts:311-312 at 5258, #41814).
    public func setExplicitSelection(_ key: String, _ selection: ModelSelection) {
        var draft = ComposerModelDraft()
        draft.activeInstance = selection.instanceId
        let options = selection.optionSelections
        draft.selectionByInstance[selection.instanceId] = InstanceModelSelection(model: selection.model, options: options.isEmpty ? nil : options)
        draft.explicit = true
        drafts[key] = draft
        save()
    }

    /// The draft's own pick for its active instance, if it has one.
    public func pickedSelection(_ key: String) -> ModelSelection? {
        guard let draft = drafts[key], let id = draft.activeInstance, let pick = draft.selectionByInstance[id] else { return nil }
        return ModelSelection(instanceId: id, model: pick.model, selections: pick.options)
    }

    /// Drops the picks of every key that matches, for a removed environment.
    public func removeDrafts(where matches: (String) -> Bool) {
        let before = drafts.count
        drafts = drafts.filter { !matches($0.key) }
        if drafts.count != before { save() }
    }

    /// A new-thread draft that became a server thread keeps its picks under the thread's key.
    public func moveDraft(from old: String, to new: String) {
        guard let d = drafts.removeValue(forKey: old) else { return }
        drafts[new] = d
        save()
    }
}

extension ComposerSelectionContext {
    /// `resolveProjectOverrides` (shared/projectSettings.ts:152-166 at 4928, #23615): a project default model the user
    /// hid is no override, so a new chat takes the global default. Custom models count as visible even when hidden.
    public static func visibleProjectDefault(_ selection: ModelSelection?, settings: JSONValue) -> ModelSelection? {
        guard let selection else { return nil }
        let id = selection.instanceId.rawValue
        let hidden = settings["providerModelPreferences"]?[id]?["hiddenModels"]?.arrayValue ?? []
        guard hidden.contains(.string(selection.model)) else { return selection }
        let custom = (settings["providerInstances"]?[id]?["config"]?["customModels"]?.arrayValue ?? []).contains {
            ($0.stringValue ?? $0["slug"]?.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines) == selection.model
        }
        return custom ? selection : nil
    }
}
