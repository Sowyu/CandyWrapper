import AppKit
import DesignSystem
import T3Protocol
import T3Store

/// The composer footer's model, traits and access controls and their popups. The composer drops
/// `controlsView` (or the three buttons) into its footer, sets `draftKey` and `context` whenever the
/// thread or the server config changes, and reads `current` when it sends:
/// `current.modelSelection` goes into `message.dispatch` / `launchThread`, `current.runtimeModeToPersist`
/// becomes `thread.runtime-mode.set` before the send (or `launchThread.runtimeMode` for a new thread),
/// `current.interactionMode` goes into the dispatch. After a successful send call `store.didSend(key)`.
@MainActor
public final class ComposerPickers {
    public let store: ComposerSelectionStore
    public let modelButton = ComposerControlView()
    public let traitsButton = ComposerControlView(icon: IconView(name: .brain, size: 16))
    public let accessButton = ComposerControlView()
    /// Model, separator, traits, separator, access with T3's gaps. 28 tall; put its left edge 6pt
    /// from the composer's left edge (footer `px-4` plus the model trigger's `-ms-2.5`).
    public let controlsView: PickerControlsView

    /// The draft key: the thread id, or a new-thread draft id.
    public private(set) var draftKey: String
    public private(set) var context: ComposerSelectionContext
    /// The composer's text, read for the Ultrathink rules. Set it on every edit.
    public var prompt = "" { didSet { if ModelTraits.isUltrathinkPrompt(prompt) != ModelTraits.isUltrathinkPrompt(oldValue) { refresh(notify: false) } } }
    public private(set) var current: ResolvedComposerSelection

    /// Called after any pick with the new values.
    public final var onChange: (@MainActor (ResolvedComposerSelection) -> Void)?
    /// Choosing or leaving Ultrathink rewrites the prompt (`Ultrathink:\n` prefix); apply the text.
    public final var onPromptChange: (@MainActor (String) -> Void)?
    /// A started thread refused the model change; show the text as a toast.
    public final var onBlocked: (@MainActor (String) -> Void)?
    /// Redesign's model picker card "Manage": open that provider's settings.
    public final var onManageProvider: (@MainActor (ProviderInstanceId) -> Void)?
    /// The model picker rail's Add provider, shown while `canAddProvider` says so when the picker opens.
    public final var onAddProvider: (@MainActor () -> Void)?
    public final var canAddProvider: @MainActor () -> Bool = { false }
    /// The model picker opened, from any trigger (ProviderModelPicker.tsx:149 at 4928).
    public final var onModelPickerOpen: (@MainActor () -> Void)?
    /// CandyWrapper's Unrestricted access for a Claude instance on the open environment; nil hides it (`UnrestrictedAccess`).
    public var unrestrictedAccess: (ProviderInstanceId) -> UnrestrictedAccess.State? = { _ in nil }
    /// Unrestricted picked (true) or turned off (false). The app confirms, writes the instance and, for true,
    /// calls `chooseFullAccess()`.
    public final var onUnrestricted: (@MainActor (Bool) -> Void)?
    /// The open draft's Unrestricted state: a Claude instance that offers Full access.
    public var unrestricted: UnrestrictedAccess.State? {
        guard let id = current.instanceId, current.entry?.driver == "claudeAgent", current.runtimeModeOptions.contains(.fullAccess) else { return nil }
        return unrestrictedAccess(id)
    }
    /// The draft runs Full access with Unrestricted on for its instance.
    public var isUnrestricted: Bool { current.runtimeMode == .fullAccess && unrestricted?.on == true }
    /// Sets the draft to Full access, after the app turned Unrestricted on.
    public func chooseFullAccess() {
        if current.runtimeMode != .fullAccess { store.setRuntimeMode(draftKey, .fullAccess) }
        refresh(notify: true)
    }

    /// Whether the draft may fan out to several models (a new thread on a server with
    /// `requiredWorktreeBootstrap`); the app sets it per draft.
    public var supportsMultipleModels = false
    /// The fan-out's models per draft key; nil is a single model.
    public private(set) var multipleSelections: [String: [ModelSelection]] = [:]
    /// The open draft's fan-out.
    /// Set by the app while the composer's provider scans this project's workspace, so an empty list says so.
    public var workspaceModelsScanning = false { didSet { if workspaceModelsScanning != oldValue { modelPicker?.workspaceModelsScanning = workspaceModelsScanning } } }

    public var currentMultiple: [ModelSelection]? { supportsMultipleModels ? multipleSelections[draftKey] : nil }
    /// What a held send compares: a change to any of it cancels the send (`holdComposerSend`,
    /// preparingComposerImages.ts:193-205 at 5258, and the fan-out at ChatComposer.tsx:763-768).
    public struct HeldSendSelection: Equatable {
        let instanceId: ProviderInstanceId?
        let modelSelection: ModelSelection?
        let runtimeMode: RuntimeMode
        let interactionMode: InteractionMode
        let multiple: [ModelSelection]?
    }
    public var heldSendSelection: HeldSendSelection {
        HeldSendSelection(instanceId: current.instanceId, modelSelection: current.modelSelection, runtimeMode: current.runtimeMode,
                          interactionMode: current.interactionMode, multiple: currentMultiple)
    }
    /// The fan-out changed (models added, removed or cleared).
    public final var onMultipleChange: (@MainActor () -> Void)?

    /// Drops the draft's fan-out (after a send, or keeping only the failed models).
    public func setMultiple(_ selections: [ModelSelection]?, for key: String) {
        // A partial fan-out failure may retain one target. Keep its worktree and retry route;
        // explicit single-model picks clear fan-out with nil in the picker handlers.
        multipleSelections[key] = selections.flatMap { $0.isEmpty ? nil : $0 }
        refresh(notify: false)
        onMultipleChange?()
    }

    /// The open environment's favorites and `providerModelPreferences`, from the server when it owns
    /// them (`ModelPreferences`). The app replaces these; the defaults are this client's own.
    public var favorites: () -> [ModelFavorite]
    public var modelPreferences: () -> JSONValue = { ClientSettingsStore.shared.current["providerModelPreferences"] }
    public var toggleFavorite: (ProviderInstanceId, String) -> Void

    private weak var modelPicker: ModelPickerView?
    private var openPopup: OpenPopup?

    public init(store: ComposerSelectionStore, draftKey: String, context: ComposerSelectionContext) {
        self.store = store
        self.draftKey = draftKey
        self.context = context
        current = store.resolve(draftKey, context)
        favorites = { [unowned store] in store.favorites }
        toggleFavorite = { [unowned store] id, model in store.toggleFavorite(id, model) }
        controlsView = PickerControlsView(model: modelButton, traits: traitsButton, access: accessButton)
        modelButton.tintsIcon = false
        modelButton.minimumWidth = 52
        modelButton.action = { [weak self] in self?.toggleModelPicker() }
        traitsButton.action = { [weak self] in self?.openTraits() }
        accessButton.action = { [weak self] in self?.openAccessMode() }
        controlsView.overflow.action = { [weak self] in self?.toggleOverflowMenu() }
        controlsView.onFitChange = { [weak self] in self?.closeHiddenPopup() }
        refresh(notify: false)
    }

    /// Switches to another thread or draft, or follows a new server config or thread snapshot.
    public func update(draftKey: String? = nil, context: ComposerSelectionContext? = nil) {
        if let draftKey { self.draftKey = draftKey }
        if let context { self.context = context }
        refresh(notify: false)
        if let picker = modelPicker {
            picker.catalog = self.context.catalog
            // 2994 servers share favorites and model preferences, so another client's edit lands here.
            let favorites = favorites(), preferences = modelPreferences()
            if picker.favorites != favorites { picker.favorites = favorites }
            if picker.preferences != preferences { picker.preferences = preferences }
        }
    }

    private struct ControlsState: Equatable {
        var catalog: ProviderCatalog
        var entry: ProviderInstanceEntry?
        var modelTitle: String
        var triggerLabel: String
        var traitsLabel: String
        var showsTraits: Bool
        var runtimeMode: RuntimeMode
        var defaultRuntimeMode: RuntimeMode
        var interactionMode: InteractionMode
        var themeGeneration: Int
        var appearance: NSAppearance.Name
        var effortDisplay: String
        var unrestricted: UnrestrictedAccess.State?
    }
    public var permissionsShownInStrip = false { didSet { if permissionsShownInStrip != oldValue { controlsState = nil; refresh(notify: false) } } }
    private var controlsState: ControlsState?

    private func refresh(notify: Bool) {
        current = store.resolve(draftKey, context)
        // Always resolve the latest send values, but only redraw changed controls.
        defer { if notify { onChange?(current) } }
        let spoken = true
        var modelTitle = current.modelTriggerLabel(spoken: spoken)
        if let multiple = currentMultiple {
            modelTitle = ModelFanout.triggerLabel(multiple.map { s in
                context.catalog.entry(s.instanceId)?.model(s.model).map { ModelNames.trigger($0, driver: context.catalog.entry(s.instanceId)?.driver, spoken: spoken) } ?? s.model
            })
        }
        let label = ModelTraits.triggerLabel(current.descriptors, ultrathink: ultrathinkControlled, provider: current.entry?.driver)
        let state = ControlsState(catalog: context.catalog, entry: current.entry, modelTitle: modelTitle,
                                  triggerLabel: current.triggerLabel, traitsLabel: label,
                                  showsTraits: !current.descriptors.isEmpty, runtimeMode: current.runtimeMode,
                                  defaultRuntimeMode: context.projectDefaultRuntimeMode ?? context.serverDefaults.defaultRuntimeMode,
                                  interactionMode: current.interactionMode,
                                  themeGeneration: ThemeRuntime.generation, appearance: modelButton.effectiveAppearance.name, effortDisplay: ClientSettingsStore.shared.current.string("effortDisplay"),
                                  unrestricted: unrestricted)
        syncDocked()
        guard state != controlsState else { return }
        controlsState = state
        modelButton.title = modelTitle
        // ProviderModelPicker.tsx:95-96, 248-262: the `h-3` badge two points past the 16pt glyph, ringed in `contrast-input`.
        let glyph = current.entry.map { e in
            ProviderIcon.make(driver: e.driver, displayName: e.displayName, size: 16, color: Themed.color(\.contrastMutedForeground),
                              model: true, badge: ProviderBadge.make(e, in: context.catalog, size: .small, overhang: 2, ring: Themed.color(\.contrastInput)))
        }
        modelButton.icon = glyph
        // The tab sits beside the logo and pushes the label over (061c2f5bc0, ProviderModelPicker.tsx `h-4`).
        modelButton.iconTrailingRoom = ProviderIcon.trailingRoom(glyph)
        modelButton.setTooltip(spoken ? nil : current.triggerLabel, shortcut: "⇧⌘M")
        traitsButton.icon = IconView(name: spoken ? .gauge : .brain, size: 16)
        traitsButton.title = label
        controlsView.showsTraits = !current.descriptors.isEmpty
        let unrestrictedOn = isUnrestricted
        let mode = unrestrictedOn ? ComposerPermissionsView.info(nil, unrestricted: nil) : Self.modes[current.runtimeMode] ?? Self.modes[.fullAccess]!
        accessButton.title = mode.label
        accessButton.icon = IconView(name: mode.icon, size: 16)
        accessButton.setTooltip(mode.description)
        if spoken {
            // 4928 picks the model and its effort from one control (#28057): the effort follows the model's name
            // (ComposerControlsBar.tsx:167, 218-219) and the traits trigger leaves the footer.
            let bars = ClientSettingsStore.shared.current.string("effortDisplay") == "bars"
            let suffix = ComposerModelSuffix(current.descriptors, ultrathink: ultrathinkControlled, bars: bars)
            modelButton.adornment = suffix.isEmpty ? nil : ComposerModelSuffixView(suffix)
            modelButton.setAccessibilityLabel(label.isEmpty ? modelTitle : "\(modelTitle), \(label)")
            controlsView.showsTraits = false
            traitsButton.adornment = nil
            accessButton.paddingOverride = (6, 8)
            modelButton.textOnly = true; traitsButton.textOnly = true
            // 4928's trigger keeps the control's `px-2` on both sides (ProviderModelPicker.tsx:373-379, ComposerControl.tsx:11-24).
            modelButton.paddingOverride = (8, ComposerDesign.uses3814(dark: modelButton.effectiveAppearance.isDark) ? 8 : 4)
            modelButton.maximumLabelWidth = 224
            accessButton.icon = IconView(definition: current.runtimeMode == .fullAccess && !unrestrictedOn ? Self.fullAccessIcon(dark: modelButton.effectiveAppearance.isDark) : mode.icon.definition, size: 16)
            accessButton.iconFollowsLabel = true
            // The picker's footer holds Permissions, so the chip shows only off the default (composerControlsOwnership.ts:1-31),
            // except in Redesign's detail picker, whose footer leaves it out.
            let defaultMode = context.projectDefaultRuntimeMode ?? context.serverDefaults.defaultRuntimeMode
            // Redesign draws access as a square icon chip in every mode; the tooltip and VoiceOver name the mode (the user,
            // 2026-11-21: "just have it be like a small icon").
            let iconOnly = ThemeRuntime.isDither(dark: modelButton.effectiveAppearance.isDark)
            controlsView.permissionsIconOnly = iconOnly
            if iconOnly {
                accessButton.paddingOverride = (5, 5)
                accessButton.setTooltip(mode.label)
                accessButton.setAccessibilityLabel(mode.label)
            } else {
                accessButton.setAccessibilityLabel(nil)
            }
            // Unrestricted always shows its chip, so the danger stays visible. Redesign's detail picker has no Permissions
            // in its footer, so there the chip shows in every mode.
            let pickerHasAccess = !ThemeRuntime.isDither(dark: modelButton.effectiveAppearance.isDark) || RedesignPickerSettings.stacked
            controlsView.hidesPermissions = (pickerHasAccess && current.runtimeMode == defaultMode && !unrestrictedOn) || permissionsShownInStrip
        } else {
            accessButton.iconFollowsLabel = false
            controlsView.permissionsIconOnly = false
            traitsButton.adornment = nil
            modelButton.adornment = nil
            modelButton.maximumLabelWidth = .infinity
            modelButton.setAccessibilityLabel(nil)
            traitsButton.compactIcon = nil
            accessButton.paddingOverride = nil
            modelButton.textOnly = false; traitsButton.textOnly = false
            modelButton.paddingOverride = nil; traitsButton.paddingOverride = nil
            traitsButton.mutedLabel = false; controlsView.hidesPermissions = false
        }
        controlsView.needsLayout = true
        controlsView.invalidateIntrinsicContentSize()
    }

    // MARK: Model picker

    private weak var docked: DockedModelPickerView?

    /// Where `composer.effort` and `composer.mode` aim an open docked picker (`takeOpenTarget`, composerEventScope.ts:79-92).
    enum PickerTarget { case effort, permissions }

    /// `composer.effort` or `composer.mode` aimed at the picker: opens it, or moves within it when open
    /// (ProviderModelPicker.tsx:215-223, 345-372).
    func openModelPicker(to target: PickerTarget) {
        if docked?.window == nil { toggleModelPicker() }
        guard let docked else { return }
        switch target {
        case .effort: docked.focusEffort(levelsOnly: false)
        case .permissions:
            docked.focusPermissions()
            if let trigger = docked.footer.permissions { openFooterPermissions(trigger) }
        }
    }

    /// Rebuilds the open docked picker's column and footer for the current model.
    private func syncDocked() {
        guard let docked, docked.window != nil else { return }
        if let id = current.instanceId { docked.picker.active = id }
        docked.picker.activeModel = current.model?.slug ?? current.modelSlug ?? ""
        docked.column.update(descriptors: current.descriptors, ultrathink: ultrathinkControlled,
                             locked: ultrathinkControlled && ModelTraits.ultrathinkInBody(prompt),
                             // A model the catalog lacks shows no name in the header (6316 ComposerModelEffort.tsx:570, #57290).
                             model: current.model == nil && current.modelSlug != nil ? "" : current.modelTriggerLabel(spoken: true))
        docked.footer.update(descriptors: current.descriptors, runtimeMode: current.runtimeMode, unrestricted: isUnrestricted)
    }

    /// The new-thread strip's permissions control opens the access menu above itself, top and end aligned
    /// (ComposerContextPermissions.tsx at 4928, #30275).
    public func openPermissions(from trigger: NSView) {
        if closeIfOpen(trigger) { return }
        guard let host = trigger.popupHost else { return }
        let menu = ComposerPermissionsMenu(modes: current.runtimeModeOptions, selected: current.runtimeMode, unrestricted: unrestricted,
                                           denials: current.runtimeModeDenials, onUnrestricted: { [weak self] on in self?.onUnrestricted?(on) }) { [weak self] mode in
            guard let self, mode != self.current.runtimeMode else { return }
            store.setRuntimeMode(draftKey, mode)
            refresh(notify: true)
        }
        let popup = host.open(PickerPopupView(menu), trigger: trigger, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4),
                              swallowsOutsideClick: true)
        menu.onClose = { [weak self] in self?.closeOpenPopup() }
        track(popup)
    }

    private func openFooterPermissions(_ trigger: NSView) {
        guard let host = trigger.popupHost, let parent = openPopup else { return }
        if let open = host.popups.first(where: { $0.trigger === trigger }) { host.close(open); return }
        let menu = ComposerPermissionsMenu(modes: current.runtimeModeOptions, selected: current.runtimeMode, unrestricted: unrestricted,
                                           denials: current.runtimeModeDenials, onUnrestricted: { [weak self] on in self?.onUnrestricted?(on) }) { [weak self] mode in
            guard let self, mode != self.current.runtimeMode else { return }
            store.setRuntimeMode(draftKey, mode)
            refresh(notify: true)
        }
        let popup = host.open(PickerPopupView(menu), trigger: trigger, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4),
                              swallowsOutsideClick: true, parent: parent)
        menu.onClose = { [weak host, weak popup] in if let host, let popup { host.close(popup) } }
    }

    /// `modelPicker.toggle`.
    public func toggleModelPicker() {
        if closeIfOpen(modelButton) { return }
        guard let host = modelButton.popupHost, let instance = current.instanceId else { return }
        let view = ModelPickerView(catalog: context.catalog, favorites: favorites(), active: instance,
                                   activeModel: current.model?.slug ?? current.modelSlug ?? "", preferences: modelPreferences())
        view.jumpLabel = { index in
            ActiveKeymap.label(for: Keymap.modelPickerJumpCommands[index], context: KeybindingContext(["modelPickerOpen": true]))
        }
        if let manage = onManageProvider {
            view.onManage = { [weak self] id in
                self?.closeOpenPopup()
                manage(id)
            }
        }
        if let add = onAddProvider, canAddProvider() {
            view.onAddProvider = { [weak self] in
                self?.closeOpenPopup()
                add()
            }
        }
        view.onSelect = { [weak self] id, slug in
            guard let self else { return }
            if self.currentMultiple != nil { self.setMultiple(nil, for: self.draftKey) }
            // Docked, the picker stays open until dismissed and focus moves to the new model's levels (#28076).
            self.pickModel(id, slug, close: false)
            self.docked?.focusEffort(levelsOnly: true)
        }
        if supportsMultipleModels {
            view.selectedKeys = currentMultiple.map { Set($0.map(ModelFanout.key)) }
            view.onToggle = { [weak self, weak view] id, slug in
                guard let self, let base = self.current.modelSelection else { return }
                let (multiple, single) = ModelFanout.toggle(self.currentMultiple, base: base, instance: id, model: slug)
                if let multiple {
                    self.setMultiple(multiple, for: self.draftKey)
                } else if let single {
                    self.setMultiple(nil, for: self.draftKey)
                    if let reason = self.store.pickModel(self.draftKey, instance: single.instanceId, model: single.model, self.context) {
                        self.onBlocked?(reason)
                    }
                    self.refresh(notify: true)
                }
                view?.selectedKeys = self.currentMultiple.map { Set($0.map(ModelFanout.key)) }
            }
        }
        view.workspaceModelsScanning = workspaceModelsScanning
        view.onToggleFavorite = { [weak self, weak view] id, slug in
            guard let self else { return }
            self.toggleFavorite(id, slug)
            view?.favorites = self.favorites()
        }
        let dock = DockedModelPickerView(picker: view)
        dock.column.onSelect = { [weak self] d, value in self?.pickSelect(d, value) }
        dock.column.onBoolean = { [weak self] id, on in self?.pickBoolean(id, on) }
        dock.column.onOpenOption = { [weak self] d, row in self?.openOptionMenu(d, from: row) }
        dock.footer.onSelect = { [weak self] d, value in self?.pickSelect(d, value) }
        dock.footer.onBoolean = { [weak self] id, on in self?.pickBoolean(id, on) }
        dock.footer.onPermissions = { [weak self] trigger in self?.openFooterPermissions(trigger) }
        dock.footer.onOpenOption = { [weak self] d, chip in self?.openOptionMenu(d, from: chip, side: .top) }
        dock.footer.onOpenOptions = { [weak self] descriptors, chip in self?.openOptionsMenu(descriptors, from: chip) }
        docked = dock
        let body: PickerPopupBody = dock
        // Docked, the popup opens above the composer and slides over it when that space is short
        // (ProviderModelPicker.tsx:462-467); the trigger grows away from its end edge (ComposerControlsBar.tsx:191-192).
        let placement = PopupPlacement(side: .top, align: .end, sideOffset: 4, fallbackAxisSide: .none, collision: .shift)
        // The new-thread page centres its composer, so when the room above is short the picker opens on the side with
        // more room, under the chip there.
        // It sits just above the model chip, as T3's does (the user, 2026-11-27: "whys the popup all the way up there and
        // not above the model text and effort"); 1.21.0 measured from the composer's top edge instead.
        var side = placement
        if ThemeRuntime.isDither(dark: modelButton.effectiveAppearance.isDark),
           let composer = sequence(first: modelButton.superview, next: { $0?.superview }).first(where: { $0 is ComposerView }) ?? nil,
           let content = composer.window?.contentView {
            let inWindow = modelButton.convert(modelButton.bounds, to: nil)
            let need = body.naturalSize.height + placement.sideOffset + placement.collisionPadding
            let above = content.bounds.height - inWindow.maxY - DitherChrome.band, below = inWindow.minY
            if above < need && below > above { side.side = .bottom }
            // Where neither side holds it, the host caps it to the side's room and the details card scrolls. Shifting
            // it to fit slid it over the prompt on the new-thread page and ran its bottom row to the window's edge
            // (C7, round 2).
            side.collision = .flip
            side.fallbackAxisSide = .none
        }
        let popup = host.open(PickerPopupView(body), trigger: modelButton, placement: side, motion: .popover)
        track(popup)
        modelPicker = view
        syncDocked()
        modelButton.window?.makeFirstResponder(view.search)
        onModelPickerOpen?()
    }

    /// The model picker's provider rail (`modelPicker.previousProvider` / `nextProvider`) while it is open.
    public func selectAdjacentProvider(_ direction: Int) {
        modelPicker?.selectAdjacentProvider(direction)
    }

    /// `modelPickerOpen` for the keybinding context.
    public var isModelPickerOpen: Bool { modelPicker?.window != nil }

    /// `modelPicker.jump.N` while the picker is open.
    public func jumpModel(_ index: Int) { modelPicker?.jump(index) }

    /// A pick made for the user, like a prompt link's model.
    public func select(_ id: ProviderInstanceId, model slug: String) { pickModel(id, slug) }

    private func pickModel(_ id: ProviderInstanceId, _ slug: String, close: Bool = true) {
        if close { closeOpenPopup() }
        if let reason = store.pickModel(draftKey, instance: id, model: slug, context) {
            onBlocked?(reason)
            return
        }
        refresh(notify: true)
    }

    // MARK: Traits

    private var ultrathinkControlled: Bool {
        let primary = current.descriptors.first { $0.type == .select }
        return (primary?.promptInjectedValues?.isEmpty == false) && ModelTraits.isUltrathinkPrompt(prompt)
    }

    /// `composer.effort`: opens the model picker on its effort column (#28057).
    public func openTraits() {
        openModelPicker(to: .effort)
    }

    /// The menu content (TraitsPicker.tsx:390-486): one radio group per select descriptor, then
    /// On and Off groups for boolean descriptors.
    func traitsEntries(_ descriptors: [ProviderOptionDescriptor]? = nil) -> [PickerMenuEntry] {
        let descriptors = descriptors ?? current.descriptors
        let selects = descriptors.filter { $0.type == .select }, booleans = descriptors.filter { $0.type == .boolean }
        let primary = current.descriptors.first { $0.type == .select }?.id
        let controlled = ultrathinkControlled
        let locked = controlled && ModelTraits.ultrathinkInBody(prompt)
        let redesign = ThemeRuntime.isDither(dark: modelButton.effectiveAppearance.isDark)
        var out: [PickerMenuEntry] = []
        for (i, d) in selects.enumerated() {
            if i > 0 { out.append(.separator) }
            out.append(.label(d.label))
            if locked && d.id == primary {
                out.append(PickerMenuEntry(kind: .label, title: "Your prompt contains \"ultrathink\" in the text. Remove it to change this option."))
            }
            let selected = controlled && d.id == primary ? "ultrathink" : ModelTraits.currentValue(d)?.string
            for (j, o) in d.options.enumerated() {
                // Redesign: sentence case ("Extra high"), and a rule between the effort levels and a value the prompt
                // carries (Ultrathink), which is a different kind of choice.
                if redesign, j > 0, d.promptInjectedValues?.contains(o.id) == true,
                   d.promptInjectedValues?.contains(d.options[j - 1].id) == false { out.append(.separator) }
                out.append(.option(redesign ? ComposerEffortColumnView.sentenceCase(o.label) : o.label, badge: o.isDefault == true ? "Default" : nil, description: o.description,
                                   checked: o.id == selected, disabled: locked && d.id == primary) { [weak self] in
                    self?.pickSelect(d, o.id)
                })
            }
        }
        for (i, d) in booleans.enumerated() {
            if i > 0 || !selects.isEmpty { out.append(.separator) }
            out.append(.label(d.label, even: true))
            let on = d.currentValue?.bool == true
            for value in [true, false] {
                out.append(.option(value ? "On" : "Off", checked: value == on) { [weak self] in
                    guard let self else { return }
                    self.store.setOptions(self.draftKey, ModelTraits.pick(self.current.descriptors, id: d.id, value: .bool(value)), self.context)
                    self.refresh(notify: true)
                })
            }
        }
        return out
    }

    /// `handleSelectChange` (TraitsPicker.tsx:342-360).
    private func pickSelect(_ d: ProviderOptionDescriptor, _ value: String) {
        if d.promptInjectedValues?.contains(value) == true {
            onPromptChange?(ModelTraits.applyUltrathinkPrefix(prompt))
            return
        }
        let primary = current.descriptors.first { $0.type == .select }?.id
        if ultrathinkControlled && d.id == primary {
            if ModelTraits.ultrathinkInBody(prompt) { return }
            onPromptChange?(ModelTraits.stripUltrathinkPrefix(prompt))
        }
        store.setOptions(draftKey, ModelTraits.pick(current.descriptors, id: d.id, value: .string(value)), context)
        refresh(notify: true)
    }

    private func pickBoolean(_ id: String, _ on: Bool) {
        store.setOptions(draftKey, ModelTraits.pick(current.descriptors, id: id, value: .bool(on)), context)
        refresh(notify: true)
    }

    /// `OptionMenuRow` (ComposerModelEffort.tsx:385-485): the option's choices beside the column; a pick closes it.
    /// Redesign's footer chips open it above the chip, end aligned, as the Permissions chip does.
    private func openOptionMenu(_ d: ProviderOptionDescriptor, from row: NSView, side: PopupPlacement.Side = .right) {
        guard let host = row.popupHost, let parent = openPopup else { return }
        if side == .top, let open = host.popups.first(where: { $0.trigger === row }) { host.close(open); return }
        let value = ModelTraits.currentValue(d)?.string
        let entries = ComposerEffortControls.choices(d).map { choice in
            PickerMenuEntry.option(choice.label, badge: choice.isDefault == true ? "Default" : nil, description: choice.description,
                                   checked: choice.id == value) { [weak self] in
                guard let self, choice.id != value else { return }
                pickSelect(d, choice.id)
            }
        }
        let menu = PickerMenuView(entries: entries, style: .menu, minimumWidth: 160)
        let placement = side == .top ? PopupPlacement(side: .top, align: .end, sideOffset: 4) : PopupPlacement(side: .right, align: .start, sideOffset: 6)
        let popup = host.open(PickerPopupView(menu), trigger: row, placement: placement, swallowsOutsideClick: true, parent: parent)
        menu.onClose = { [weak host, weak popup] in if let host, let popup { host.close(popup) } }
        menu.highlightedIndex = menu.selectableIndices.first { menu.entry($0).checked }
    }

    /// Redesign's collapsed "Options" chip: every option on the row in one menu, grouped as the traits menu groups them.
    private func openOptionsMenu(_ descriptors: [ProviderOptionDescriptor], from chip: NSView) {
        guard let host = chip.popupHost, let parent = openPopup else { return }
        if let open = host.popups.first(where: { $0.trigger === chip }) { host.close(open); return }
        let menu = PickerMenuView(entries: traitsEntries(descriptors), style: .menu, minimumWidth: 160)
        let popup = host.open(PickerPopupView(menu), trigger: chip, placement: PopupPlacement(side: .top, align: .end, sideOffset: 4),
                              swallowsOutsideClick: true, parent: parent)
        menu.onClose = { [weak host, weak popup] in if let host, let popup { host.close(popup) } }
    }

    /// `composer.increaseEffort` and `composer.decreaseEffort` (ChatComposer.tsx:6054-6082): stores the
    /// next reasoning option without a popup and returns the step, whose prompt and caret the caller
    /// applies when the Ultrathink prefix changed. Nil when nothing changes.
    @discardableResult
    public func stepEffort(_ direction: Int, cursor: Int) -> ModelTraits.ReasoningStep? {
        guard let step = ModelTraits.reasoningStep(model: current.model, options: current.options,
                                                   prompt: prompt, cursor: cursor, direction: direction) else { return nil }
        if let options = step.options {
            store.setOptions(draftKey, options, context)
            refresh(notify: true)
        }
        return step
    }

    // MARK: Access

    /// lucide shield-off, used by 3824 for Full access.
    public static let fullAccessGlyph = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "m2 2 20 20")),
        IconElement(.path(d: "M5 5a1 1 0 0 0-1 1v7c0 5 3.5 7.5 7.67 8.94a1 1 0 0 0 .67.01c2.35-.82 4.48-1.97 5.9-3.71")),
        IconElement(.path(d: "M9.309 3.652A12.252 12.252 0 0 0 11.24 2.28a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1v7a9.784 9.784 0 0 1-.08 1.264")),
    ])

    /// Full access's glyph: T3's crossed shield, or under Redesign the open lock its menu row already draws, since a
    /// struck-through shield reads as an error and Supervised's closed lock is its opposite.
    @MainActor static func fullAccessIcon(dark: Bool) -> IconDefinition {
        ThemeRuntime.isDither(dark: dark) ? IconName.lockOpen.definition : fullAccessGlyph
    }

    public struct ModeInfo { public let label: String; public let description: String; public let icon: IconName }

    /// `runtimeModeConfig` (chat/runtimeModeConfig.ts:4-28).
    public static let modes: [RuntimeMode: ModeInfo] = [
        .approvalRequired: ModeInfo(label: "Supervised", description: "Ask before commands and file changes.", icon: .lock),
        .autoAcceptEdits: ModeInfo(label: "Auto-accept edits", description: "Auto-approve edits, ask before other actions.", icon: .penLine),
        .auto: ModeInfo(label: "Auto", description: "Supported providers approve routine actions; others still ask.", icon: .shieldCheck),
        .fullAccess: ModeInfo(label: "Full access", description: "Allow commands and edits without prompts.", icon: .lockOpen),
    ]
    /// Full access with `UnrestrictedAccess` on, for the new-thread strip and other labels outside the picker.
    public static let unrestrictedMode = ModeInfo(label: UnrestrictedAccess.label, description: UnrestrictedAccess.description, icon: .triangleAlert)

    /// `composer.mode`: opens the permissions in the model picker, the overflow menu or the options menu.
    public func openAccessMode() {
        // `pickerOwnsModeShortcut`: without a visible chip the model picker answers composer.mode.
        if controlsView.hidesPermissions { openModelPicker(to: .permissions) }
        else if controlsView.accessInOverflow { toggleOverflowMenu() }
        else { openOptions(traits: false, focusPermissions: true) }
    }

    func optionsMenu(includingTraits: Bool) -> ComposerOptionsMenu {
        ComposerOptionsMenu(entries: includingTraits ? traitsEntries() : nil, modes: current.runtimeModeOptions, selected: current.runtimeMode,
                            unrestricted: unrestricted, denials: current.runtimeModeDenials,
                            onUnrestricted: { [weak self] on in self?.onUnrestricted?(on) }) { [weak self] mode in
            guard let self else { return }; store.setRuntimeMode(draftKey, mode); refresh(notify: true)
        }
    }

    private func openOptions(traits: Bool, focusPermissions: Bool = false) {
        if traits && controlsView.traitsInOverflow { toggleOverflowMenu(); return }
        let trigger = traits ? traitsButton : accessButton
        if closeIfOpen(trigger) { return }
        guard let host = trigger.popupHost else { return }
        let body = optionsMenu(includingTraits: traits)
        if focusPermissions { body.focusPermissions() }
        body.onClose = { [weak self] in self?.closeOpenPopup() }
        let popup = host.open(PickerPopupView(body), trigger: trigger, placement: .dropdown, swallowsOutsideClick: true)
        track(popup)
    }

    func accessEntries() -> [PickerMenuEntry] {
        let unrestricted = unrestricted, on = isUnrestricted
        var out: [PickerMenuEntry] = current.runtimeModeOptions.map { mode in
            let info = Self.modes[mode] ?? ModeInfo(label: mode.rawValue, description: "", icon: .lock)
            let denial = current.runtimeModeDenials[mode]
            return .option(info.label, icon: info.icon, description: denial ?? info.description, checked: mode == current.runtimeMode && !on,
                           disabled: denial != nil) { [weak self] in
                guard let self else { return }
                self.store.setRuntimeMode(self.draftKey, mode)
                self.refresh(notify: true)
            }
        }
        if let unrestricted, current.runtimeModeDenials[.fullAccess] == nil {
            out += unrestrictedEntries(unrestricted, checked: on, icons: true)
        }
        return out
    }

    /// Unrestricted after Full access, and "Turn off Unrestricted" while it is on for the instance.
    func unrestrictedEntries(_ state: UnrestrictedAccess.State, checked: Bool, icons: Bool) -> [PickerMenuEntry] {
        let info = ComposerPermissionsView.info(nil, unrestricted: state)
        var out: [PickerMenuEntry] = [.option(info.label, icon: icons ? info.icon : nil, description: icons ? info.description : state.unsupportedHint, checked: checked) { [weak self] in self?.onUnrestricted?(true) }]
        if state.on {
            out += [.separator, .option("Turn off Unrestricted", description: icons ? "Turns it off for every Claude thread on this machine." : nil,
                                        checked: false) { [weak self] in self?.onUnrestricted?(false) }]
        }
        return out
    }

    // MARK: Overflow menu (CompactComposerControlsMenu.tsx)

    /// Opens the "..." menu below its trigger, start-aligned like the traits menu.
    public func toggleOverflowMenu() {
        let trigger = controlsView.overflow
        if closeIfOpen(trigger) { return }
        guard let host = trigger.popupHost else { return }
        let body = optionsMenu(includingTraits: controlsView.traitsInOverflow)
        body.onClose = { [weak self] in self?.closeOpenPopup() }
        track(host.open(PickerPopupView(body), trigger: trigger, placement: .dropdown, swallowsOutsideClick: true))
    }

    /// `useComposerMenuState(hidden)`: a menu whose trigger just hid closes.
    private func closeHiddenPopup() {
        guard let trigger = openPopup?.trigger as? ComposerControlView, trigger.isHidden else { return }
        closeOpenPopup()
    }

    // MARK: Popup bookkeeping

    private func track(_ popup: OpenPopup) {
        openPopup = popup
        popup.onClose = { [weak self, weak popup] in
            guard let self else { return }
            if self.openPopup === popup { self.openPopup = nil }
            // T3's composer menus hand focus back to the prompt when they close, whether a click or a
            // shortcut (`openControl`, ChatComposer.tsx:6449-6470) opened them; the trigger keeps none.
            if let trigger = popup?.trigger, trigger.window?.firstResponder === trigger { self.focusComposer?() }
        }
    }

    /// Focuses the prompt editor.
    public var focusComposer: (() -> Void)?

    /// Closes this control's popup when it is open; a second shortcut press toggles it closed.
    private func closeIfOpen(_ trigger: NSView) -> Bool {
        guard let popup = openPopup, popup.trigger === trigger, let host = trigger.popupHost, host.popups.contains(where: { $0 === popup }) else { return false }
        host.close(popup)
        return true
    }

    private func closeOpenPopup() {
        guard let popup = openPopup, let host = (popup.trigger ?? modelButton).popupHost else { return }
        host.close(popup)
    }
}

/// The footer's left cluster (`data-chat-composer-controls="left"`): model, then the trailing blocks
/// (traits, then access) 2pt apart, then the "..." overflow trigger when a
/// block moved there. Give it the whole width up to the right cluster: at narrow widths it drops the
/// access label, then the traits label, then moves access, then traits, into the overflow menu
/// (`resolveRestingComposerControlsLayout`, ChatComposer.tsx:5426-5636). After that the model label
/// shrinks, down to 52pt.
public final class PickerControlsView: DSView {
    public let model: ComposerControlView, traits: ComposerControlView, access: ComposerControlView
    /// "More composer controls" (CompactComposerControlsMenu.tsx:41-54).
    public let overflow = ComposerControlView(icon: IconView(name: .ellipsis, size: 16))
    /// False when the model has no trait descriptors (`shouldRenderTraitsControls`).
    public var permissionsIconOnly = false
    public var hidesPermissions = false { didSet { if hidesPermissions != oldValue { invalidateIntrinsicContentSize(); needsLayout = true } } }
    public var showsTraits = true { didSet { if showsTraits != oldValue { invalidateIntrinsicContentSize(); needsLayout = true } } }
    /// The current fit; kept between passes for the promotion slack.
    public private(set) var fit = ComposerFooterLayout.Fit()
    /// The blocks in the overflow menu changed; ComposerPickers closes a popup whose trigger hid.
    var onFitChange: (() -> Void)?
    /// No enabled provider: one plain button replaces the cluster (ChatComposer.tsx:5473-5487).
    public let unavailable = ComposerControlView(icon: IconView(name: .circleAlert, size: 16))
    /// "Open provider settings" or "No provider available"; nil shows the pickers.
    public var unavailableTitle: String? {
        didSet {
            guard unavailableTitle != oldValue else { return }
            unavailable.title = unavailableTitle ?? ""
            invalidateIntrinsicContentSize(); needsLayout = true
        }
    }

    init(model: ComposerControlView, traits: ComposerControlView, access: ComposerControlView) {
        self.model = model; self.traits = traits; self.access = access
        super.init(frame: .zero)
        overflow.showsChevron = false
        // The traits menu, the access select and the overflow menu open on press (TraitsPicker.tsx, CompactComposerControlsMenu.tsx).
        for trigger in [traits, access, overflow] { trigger.opensPopupOnPress = true; trigger.scalesWhenPressed = false }
        for trigger in [model, traits, access, overflow] { trigger.followsCapy = true }
        overflow.setAccessibilityLabel("More composer controls")
        // A plain button, not a popup trigger: no chevron, and it scales when pressed. Its lucide
        // icon keeps the `-mx-0.5` margins the model glyph drops.
        unavailable.showsChevron = false
        unavailable.iconOverhang = 2
        unavailable.scalesWhenPressed = true
        unavailable.setAccessibilityRole(.button)
        unavailable.isHidden = true
        for v in [model, traits, access, overflow, unavailable] as [NSView] { addSubview(v) }
    }

    /// The trailing blocks in order.
    private var blocks: [ComposerControlView] {
        (showsTraits ? [traits] : []) + (hidesPermissions ? [] : [access])
    }

    /// Whether the traits or access trigger sits in the overflow menu.
    public var traitsInOverflow: Bool { showsTraits && fit.hiddenCount >= (hidesPermissions ? 1 : 2) }
    public var accessInOverflow: Bool { fit.hiddenCount >= 1 }

    /// Each block is its trigger, 2pt apart.
    var measurement: ComposerFooterLayout.Measurement {
        let b = blocks
        // 3824 TraitsPicker.tsx:653-655: -ms-1 reduces the effort block's flow width too.
        func margin(_ control: ComposerControlView) -> CGFloat { control === traits ? -4 : 0 }
        return ComposerFooterLayout.Measurement(gap: 2, naturalFixedWidth: model.naturalWidth, minimumFixedWidth: model.minimumWidth,
                                                blockWidths: b.map { margin($0) + $0.width(showingLabel: !($0 === access && permissionsIconOnly)) },
                                                iconOnlyBlockWidths: b.map { margin($0) + $0.width(showingLabel: false) },
                                                overflowWidth: overflow.naturalWidth)
    }

    public override var intrinsicContentSize: NSSize {
        if unavailableTitle != nil { return NSSize(width: unavailable.naturalWidth, height: 28) }
        let m = measurement
        return NSSize(width: ComposerFooterLayout.width(m, hidden: 0, fixed: m.naturalFixedWidth, iconOnly: 0), height: 28)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    // Empty space in the cluster is not a control.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    public override func layout() {
        super.layout()
        unavailable.isHidden = unavailableTitle == nil
        model.isHidden = unavailableTitle != nil
        if unavailableTitle != nil {
            for v in [traits, access, overflow] as [NSView] { v.isHidden = true }
            let w = min(unavailable.naturalWidth, bounds.width)
            unavailable.frame = NSRect(x: 0, y: (bounds.height - 28) / 2, width: (w * 2).rounded() / 2, height: 28)
            return
        }
        let old = fit
        // The expanded footer never hides the cluster; the model keeps shrinking and then clips.
        fit = ComposerFooterLayout.resolve(measurement, hostWidth: bounds.width, previous: fit)
        let blocks = self.blocks
        let shown = blocks.count - fit.hiddenCount
        for (i, trigger) in blocks.enumerated() {
            trigger.showsLabel = i < blocks.count - fit.iconOnlyCount && !(trigger === access && permissionsIconOnly)
            trigger.isHidden = i >= shown
        }
        if !showsTraits { traits.isHidden = true }
        if hidesPermissions { access.isHidden = true }
        overflow.isHidden = fit.hiddenCount == 0
        var items: [ComposerControlView] = [model] + blocks.prefix(shown)
        if !overflow.isHidden { items.append(overflow) }
        // Default controls retain CSS fractions; Redesign keeps its backing-pixel grid.
        let fractions = ComposerDesign.uses3814(dark: effectiveAppearance.isDark)
        let gap: CGFloat = 2
        let fixed = items.dropFirst().map { $0.naturalWidth - ($0 === traits ? 4 : 0) }.reduce(0, +) + CGFloat(items.count - 1) * gap
        func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
        model.compactsAdornment = false
        if model.capy, model.naturalWidth > bounds.width - fixed + 0.5 { model.compactsAdornment = true }
        var x: CGFloat = max(0, bounds.width - min(model.shownWidth, max(0, bounds.width - fixed)) - fixed)
        for v in items {
            var w = v.naturalWidth
            if v === model { w = max(model.minimumWidth, min(model.shownWidth, bounds.width - fixed)) }
            let h: CGFloat = 28
            if v === traits { x -= 4 }
            v.frame = NSRect(x: fractions ? x : snap(x), y: (bounds.height - h) / 2, width: fractions ? w : snap(x + w) - snap(x), height: h)
            x += w + gap
        }
        if fit != old { onFitChange?() }
    }
}
