import AppKit
import CoreText
import DesignSystem
import T3Protocol
import T3Store

/// Settings > Appearance (SettingsPanels.tsx `AppearanceSettingsPanel`, ThemeSettings.tsx `ThemeLibrary`'s
/// mode tiles). Every row is a client setting, so the page has no scope sentence
/// (`SETTINGS_DEVICE_ONLY_PATHS`).
public final class AppearanceSettingsView: SettingsPageBase {
    static let advancedKey = "settings.typographyAdvanced"
    private var advancedInterface: SettingsAdvancedRows?
    private let wholePage: Bool
    private var typography: SettingsSectionView?
    private var advancedSwitch = SwitchView(isOn: false, size: .default)
    /// T3 discovers installed families asynchronously and shares the result (FontFamilyPicker.tsx:48-61).
    /// Core Text avoids NSFontManager's localized descriptor scan, which stalls the first page open.
    private lazy var installedFamilies = Task.detached(priority: .userInitiated) {
        (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).sorted()
    }
    private lazy var simpleRows: [any SettingsGroupRow] = [interfaceFont(), fontRow("code-font", title: "Monospace font",
        detail: "Code blocks, diffs, file previews, and the terminal.", family: "fontFamilyCode", size: "fontSizeCode", range: 10...18,
        defaultFamily: "SF Mono", reset: "monospace font")]
    private lazy var advancedRows: [any SettingsGroupRow] = [interfaceFont(),
        fontRow("prompt-font", detail: "Only the box you write prompts in. Mono works well here.", family: "fontFamilyComposer", size: "fontSizePrompt",
                range: 12...20, defaultFamily: "SF Pro", reset: "prompt font"),
        fontRow("code-font", detail: "Code blocks, diffs, and file previews.", family: "fontFamilyCode", size: "fontSizeCode", range: 10...18,
                defaultFamily: "SF Mono", reset: "code font"),
        fontRow("terminal-font", detail: "Terminal output, independent from code blocks and diffs.", family: "fontFamilyTerminal",
                size: "fontSizeTerminal", range: 8...20, defaultFamily: "SF Mono", reset: "terminal font"),
        clientSwitch("font-smoothing", "Use thinner grayscale text smoothing instead of the macOS default.", key: "fontSmoothing", reset: "font smoothing")]
    private lazy var wordWrap = clientSwitch("word-wrap", ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        ? "Wrap long lines in code blocks, tables, diffs, and file previews by default." : "Wrap long lines in code blocks, diffs, and file previews by default.",
        key: "wordWrap", reset: "word wrapping", label: ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        ? "Wrap code, tables, diffs, and file previews by default" : "Wrap code, diffs, and file previews by default")

    public init(context: SettingsPageContext, groups: Set<String>? = nil) {
        wholePage = groups == nil
        super.init(context: context)
        var body: [NSView & SettingsGroupRow] = []
        if groups?.contains("appearance") != false { body.append(colorsSection()) }
        if groups?.contains("appearance-interface") != false { body.append(interfaceSection()) }
        if groups?.contains("motion") != false, ThemeRuntime.isDither(dark: effectiveAppearance.isDark) || !wholePage { body.append(motionSection()) }
        if groups?.contains("typography") != false { body.append(typographySection()) }
        items = body
    }

    /// Diff colors moved to Diffs & pull requests in 3814; keep the row factory for that page.
    public func splitDiffsPage() {
        guard let section = anchors["appearance-interface"] as? SettingsSectionView, let diff = anchors["diff-color-scheme"] else { return }
        section.group.rowFilter = { $0 !== diff }
    }

    /// A search jump to an advanced font row turns Advanced on first (`ADVANCED_TYPOGRAPHY_TARGET_IDS`).
    public override func anchor(_ id: String) -> NSView? {
        if ["panel-animations", "environment-identification", "appearance-interface", "composer-context"].contains(id) { advancedInterface?.setOpen(true) }
        if ["prompt-font", "terminal-font", "font-smoothing"].contains(id), !isAdvanced { setAdvanced(true) }
        if id == "code-font" || id == "interface-font" { _ = typography }
        return super.anchor(id)
    }

    // MARK: Colors & themes

    /// `ThemeLibrary` (ThemeSettings.tsx:420-1043): the mode tiles, the Theme heading with Create and Add,
    /// and the card grid (standard, built-ins, saved themes).
    private func colorsSection() -> SettingsPlainSectionView {
        let heading = SettingsSubheadingView(SettingsSearch.title("color-scheme"))
        let tiles = ModeTilesView()
        tiles.onPick = { [weak self] mode in self?.context.setAppearanceMode?(mode) }
        let themeHeading = SettingsSubheadingView(SettingsSearch.title("theme"))
        // `flex min-h-8 pt-2`: 8 of the 32 are the top padding.
        themeHeading.minHeight = 24
        themeHeading.modernMinimumHeight = 24
        themeHeading.topPadding = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? 8 : 20
        let buttons = ThemeHeaderButtonsView()
        themeHeading.trailing = buttons
        buttons.create.action = { [weak self] in self?.createTheme() }
        buttons.add.action = { [weak self] in self?.addTheme() }
        let grid = ThemeCardGridView()
        // While Redesign is on the cards pick the theme under it; Redesign itself is switched in Settings > Redesign.
        let redesignNotice = SettingsNoticeView("")
        // On the Themes heading's 16pt inset (SettingsSubheadingView), the button's label too.
        redesignNotice.inset = 16
        let openRedesign = ButtonView("Open Redesign settings", variant: .link, size: .sm)
        openRedesign.action = { [weak self] in self?.context.openSection?(.redesign) }
        redesignNotice.button = openRedesign
        var shown: ThemeGridContent?
        binder.add { [weak self, weak tiles, weak grid, weak redesignNotice] in
            guard let self else { return }
            let lib = self.themes
            if let redesignNotice {
                let message = Self.redesignNotice(lib.redesignAppearances, under: self.underlyingName())
                redesignNotice.isHidden = message == nil
                if let message, redesignNotice.message != message { redesignNotice.message = message; self.onHeightChange?() }
            }
            tiles?.mode = lib.appearanceMode
            let colors = ThemeAppearance.allCases.map { a in
                (lib.ownerCard(a).flatMap { lib.definition($0) }.map(ThemeCardDefinition.init) ?? .standard).colors(a)
            }
            if let tiles, tiles.wireframeColors.light != colors[0] || tiles.wireframeColors.dark != colors[1] {
                tiles.wireframeColors = (colors[0], colors[1])
            }
            // Rebuilt only when what the cards show changed. The cards are compared as values: a dictionary's
            // description changes order between equal instances, so a string key rebuilt them on every refresh.
            let custom = lib.customThemes + lib.environmentThemes.filter { theme in !lib.customThemes.contains { $0.id == theme.id } }
            let next = ThemeGridContent(picked: [self.ringed(nil)] + (Self.gridBuiltIns + custom).map { self.ringed($0.id) },
                                        custom: custom.map(ThemeCardDefinition.init), accent: ThemeRuntime.ditherAccent.id,
                                        redesign: Self.ordered(lib.redesignAppearances),
                                        collections: custom.map { $0.collection?.id }, variants: self.collectionVariant)
            guard next != shown, let grid else { return }
            shown = next
            grid.cards = self.themeCards(custom)
            self.onHeightChange?()
        }
        let s = SettingsPlainSectionView()
        s.body = [heading, tiles, themeHeading, redesignNotice, grid]
        anchors["appearance"] = s
        anchors["theme"] = themeHeading
        return s
    }

    /// Tests render the grid from their own library.
    var themes = ThemeLibrary.shared

    /// The grid's built-in cards: Redesign has none, since Settings > Redesign turns it on and off.
    static let gridBuiltIns = ThemeDefinition.pickerBuiltIns.filter { !$0.isDither }

    /// The line under the Theme heading while Redesign paints an appearance; nil while it is off. `under` names the
    /// theme that shows when Redesign is off, which no card rings while Redesign paints both appearances.
    static func redesignNotice(_ on: Set<ThemeAppearance>, under: String? = nil) -> String? {
        switch on.count {
        case 0: nil
        case 1: "Redesign is on in \(on.first!.rawValue) mode, so the theme you pick here shows in \(on.first!.other.rawValue) mode and when Redesign is off."
        default: under.map { "Redesign is on. When you turn it off, you get \($0). Pick a theme here to change that." }
            ?? "Redesign is on, so the theme you pick here shows when Redesign is off."
        }
    }

    static func ordered(_ modes: Set<ThemeAppearance>) -> [ThemeAppearance] { ThemeAppearance.allCases.filter(modes.contains) }

    /// A card's rings: the appearances it shows on screen, so none where Redesign paints.
    private func ringed(_ cardId: String?) -> [ThemeAppearance] {
        let on = themes.redesignAppearances
        return themes.pickedModes(cardId).filter { !on.contains($0) }
    }

    /// The theme or themes under Redesign, by card name: "Ocean", or "Ocean in light mode and Ember in dark mode".
    private func underlyingName() -> String {
        let names = ThemeAppearance.allCases.map { a in themes.underlyingOwnerCard(a).flatMap { themes.definition($0)?.label } ?? ThemeCardDefinition.standard.label }
        return names[0] == names[1] ? names[0] : "\(names[0]) in light mode and \(names[1]) in dark mode"
    }

    /// What the theme grid shows: each card's picked modes and the saved and published cards.
    struct ThemeGridContent: Equatable {
        var picked: [[ThemeAppearance]]
        var custom: [ThemeCardDefinition]
        var accent = ""
        /// The appearances Redesign paints, which take the cards' rings away.
        var redesign: [ThemeAppearance] = []
        /// Each card's collection and each collection card's shown variant.
        var collections: [String?] = []
        var variants: [String: Int] = [:]
    }

    /// The themes under Redesign. Redesign has no card here, on or off: the notice above the grid says it is on and
    /// links to Settings > Redesign, the one place that turns it on and off (round-1 review G2, 2026-11-26).
    private func themeCards(_ custom: [ThemeDefinition]) -> [ThemeLibraryCardView] {
        let lib = themes
        let appearance = lib.resolvedAppearance
        let editor = ThemeEditorController.shared
        var cards: [ThemeLibraryCardView] = []
        cards.append(ThemeLibraryCardView(card: .standard, picked: ringed(nil), actions: .init(
            use: { lib.keepingRedesign { lib.useStandard() } }, useMode: { a in lib.keepingRedesign { lib.assignHalf(a, nil) } },
            duplicate: { editor.open(.init(editingThemeId: nil, seedThemeId: nil, seedName: "T3 Code copy", initialAppearance: appearance)) })))
        for theme in Self.gridBuiltIns {
            cards.append(ThemeLibraryCardView(card: ThemeCardDefinition(theme), picked: ringed(theme.id), actions: .init(
                use: { lib.keepingRedesign { lib.setTheme(theme.id) } }, useMode: { a in lib.keepingRedesign { lib.assignHalf(a, theme.id) } },
                duplicate: { editor.open(.init(editingThemeId: nil, seedThemeId: theme.id, seedName: "\(theme.label) copy", initialAppearance: appearance)) })))
        }
        let saved = lib.customThemes
        func actions(_ theme: ThemeDefinition, group: [ThemeDefinition]) -> ThemeLibraryCardView.Actions {
            ThemeLibraryCardView.Actions(
                use: { lib.keepingRedesign { lib.use(theme) } }, useMode: { a in lib.keepingRedesign { lib.assignHalf(a, theme.id) } },
                duplicate: { editor.open(.init(editingThemeId: nil, seedThemeId: theme.id, seedName: "\(theme.label) copy", initialAppearance: appearance)) },
                edit: { editor.open(.init(editingThemeId: theme.id, seedThemeId: nil, seedName: nil, initialAppearance: appearance)) },
                export: { [weak self] in self?.exportTheme(theme) },
                remove: { [weak self] in self?.confirmRemoveTheme(theme, collection: group) })
        }
        // Published themes the user hasn't saved come first (ThemeSettings.tsx:815-842), with no edit, export or remove.
        for theme in custom where !saved.contains(where: { $0.id == theme.id }) {
            var a = actions(theme, group: [theme])
            a.edit = nil; a.export = nil; a.remove = nil
            cards.append(ThemeLibraryCardView(card: ThemeCardDefinition(theme), picked: ringed(theme.id), actions: a))
        }
        for group in Self.collectionGroups(saved) {
            guard group.count > 1, let collection = group[0].collection else {
                cards.append(ThemeLibraryCardView(card: ThemeCardDefinition(group[0]), picked: ringed(group[0].id), actions: actions(group[0], group: group)))
                continue
            }
            cards.append(collectionCard(group, collection: collection, actions: actions))
        }
        return cards
    }

    /// `customThemeCollections` (ThemeSettings.tsx:757-770): saved themes grouped by collection, in first-seen order.
    static func collectionGroups(_ themes: [ThemeDefinition]) -> [[ThemeDefinition]] {
        var order: [String] = [], groups: [String: [ThemeDefinition]] = [:]
        for theme in themes {
            let key = theme.collection.map { "collection:\($0.id)" } ?? "theme:\(theme.id)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(theme)
        }
        return order.compactMap { groups[$0] }
    }

    /// The variant each collection card shows, by collection id: `CustomThemeCollectionCard`'s `variantIndex`.
    private var collectionVariant: [String: Int] = [:]

    /// `CustomThemeCollectionCard` (ThemeSettings.tsx:462-527): the card's buttons act on the shown variant; the card
    /// itself uses the first light and first dark variants.
    private func collectionCard(_ themes: [ThemeDefinition], collection: ThemeDefinition.Collection,
                                actions: (ThemeDefinition, [ThemeDefinition]) -> ThemeLibraryCardView.Actions) -> ThemeLibraryCardView {
        let lib = self.themes
        let active = themes.firstIndex { !ringed($0.id).isEmpty } ?? 0
        let index = min(collectionVariant[collection.id] ?? active, themes.count - 1)
        let theme = themes[index]
        var a = actions(theme, themes)
        let firstLight = themes.first { $0.modes.contains(.light) }, firstDark = themes.first { $0.modes.contains(.dark) }
        a.use = { [weak self] in
            lib.keepingRedesign {
                lib.batch {
                    if let firstLight { lib.assignHalf(.light, firstLight.id) }
                    if let firstDark { lib.assignHalf(.dark, firstDark.id) }
                }
            }
            self?.collectionVariant[collection.id] = 0
            self?.binder.refresh()
        }
        let labels = ThemeVariantNavigation.variantLabels(themes.map(\.label))
        let nav = ThemeVariantNavigation(
            collectionId: collection.id,
            collectionLabel: collection.label,
            options: themes.enumerated().flatMap { i, variant in
                ThemeCardDefinition(variant).previews.map { .init(themeIndex: i, label: labels[i], activeModes: ringed(variant.id), preview: $0) }
            },
            onSelectAndUse: { [weak self] i, mode in
                guard i < themes.count else { return }
                self?.collectionVariant[collection.id] = i
                lib.keepingRedesign { lib.assignHalf(mode, themes[i].id) }
                self?.binder.refresh()
            })
        return ThemeLibraryCardView(card: ThemeCardDefinition(theme), picked: ringed(theme.id), actions: a, variants: nav)
    }

    /// "Create theme" starts from the theme on screen for the current appearance.
    private func createTheme() {
        let lib = themes
        let appearance = lib.resolvedAppearance
        let seed = lib.underlyingOwnerCard(appearance).flatMap { lib.definition($0) }?.id
        ThemeEditorController.shared.open(.init(editingThemeId: nil, seedThemeId: seed, seedName: nil, initialAppearance: appearance))
    }

    /// `downloadThemeFile(`${id}.json`, serializeThemeFile(theme))`, as a save panel.
    private func exportTheme(_ theme: ThemeDefinition) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(theme.id).json"
        panel.allowedContentTypes = [.json]
        let text = ThemePalette.serializeFile(theme)
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
                self?.context.toast?("Couldn’t export theme", error.localizedDescription, .error)
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// "Add theme": `ThemeImportDialog` with T3's `onImported` and `onImportedMany` (ThemeSettings.tsx:911-961 at 6360).
    private func addTheme() {
        let dialog = ThemeImportDialog(themes: themes)
        guard let host = context.presentDialog?(dialog) else { return }
        dialog.close = { [weak host] in host?.close() }
        let previous = host.onDismiss
        host.onDismiss = { [weak dialog] in dialog?.cancelWork(); previous?() }
        dialog.onImported = { [weak self] theme in
            guard let self else { return false }
            if let single = theme.singleAppearance {
                self.themes.keepingRedesign { self.themes.assignHalf(single, theme.id) }
                self.context.toast?("\(theme.label) added", "It’s now your \(single.rawValue) theme.", .success)
            } else {
                self.themes.keepingRedesign { self.themes.setTheme(theme.id) }
                self.context.toast?("\(theme.label) added", "It’s now active.", .success)
            }
            return true
        }
        dialog.onImportedMany = { [weak self] imported, updated in
            guard let self, let first = imported.first else { return }
            if updated { self.themes.apply() }
            let verb = updated ? "updated" : "added"
            let title = imported.count == 1 ? "\(first.label) \(verb)" : "\(imported.count) themes \(verb)"
            self.context.toast?(title, imported.map(\.label).joined(separator: ", "), .success)
        }
        dialog.confirmUpdate = { [weak dialog] name, answer in
            let alert = DialogView(kind: .alertDialog, title: "Update “\(name)”?",
                                   message: "This replaces its installed variants, including any local edits. Variants no longer in the extension will be removed.")
            let cancel = ButtonView("Cancel", variant: .outline), update = ButtonView("Update theme")
            alert.footerButtons = [cancel, update]
            // The Add a theme dialog holds the page's one modal slot, so the confirm nests over it.
            guard let window = dialog?.window else { return answer(false) }
            let host = ModalHost.present(alert, in: window)
            cancel.action = { [weak host] in host?.close(); answer(false) }
            update.action = { [weak host] in host?.close(); answer(true) }
        }
        dialog.window?.makeFirstResponder(dialog.searchField.input)
    }

    /// The removal dialog (ThemeSettings.tsx:965-1043): one theme, or a collection's variants to tick, none ticked.
    private func confirmRemoveTheme(_ theme: ThemeDefinition, collection: [ThemeDefinition]) {
        let many = collection.count > 1
        let label = theme.collection?.label ?? theme.label
        let dialog = DialogView(kind: .alertDialog, title: many ? "Remove themes from “\(label)”?" : "Remove “\(theme.label)”?",
                                message: many ? "Select the variants you want to remove. You can restore them by importing the extension again."
                                    : "You can bring it back anytime by importing its JSON file.")
        let cancel = ButtonView("Cancel", variant: .outline)
        let remove = ButtonView(many ? "Remove selected" : "Remove theme", variant: .destructive)
        var ids: Set<String> = many ? [] : [theme.id]
        if many {
            remove.isEnabled = false
            dialog.panelContent = [ThemeRemovalGridView(themes: collection) { [weak remove, weak dialog] picked in
                ids = picked
                remove?.isEnabled = !picked.isEmpty
                remove?.title = picked.isEmpty ? "Remove selected" : "Remove selected (\(picked.count))"
                dialog?.needsLayout = true
            }]
        }
        dialog.footerButtons = [cancel, remove]
        guard let host = context.presentDialog?(dialog) else { return }
        cancel.action = { [weak host] in host?.close() }
        remove.action = { [weak self, weak host] in
            guard !ids.isEmpty else { return }
            host?.close()
            guard let themes = self?.themes else { return }
            themes.keepingRedesign { themes.removeThemes(ids) }
        }
    }

    // MARK: Interface

    private func interfaceSection() -> SettingsSectionView {
        let contrast = sliderRow("setting-appearance-contrast", "Adjust the contrast of colors and borders across the interface.",
                                 key: "appearanceContrast", range: 50...200, step: 5, reset: "contrast")
        let glass = sliderRow("setting-glass-opacity", "Higher values make menus, dialogs, and the composer more solid.",
                              key: "glassOpacity", range: 10...100, step: 5, reset: "glass opacity")
        let modern = !ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let nightly = context.runtimeUpdate?.channel != .latest
        let artworkOptions: [(String, String)] = !modern ? [("artwork", "Artwork"), ("pill", "Version pill"), ("none", "None")]
            : nightly ? [("artwork", "Nightly artwork"), ("dev-artwork", "Dev artwork"), ("pill", "Version pill"), ("none", "None")]
            : [("artwork", "None"), ("nightly-artwork", "Nightly artwork"), ("dev-artwork", "Dev artwork")]
        let identification = clientSelect("environment-identification", modern && !nightly ? "Show Dev or Nightly artwork in the sidebar header." : "Choose how Dev and Nightly environments are identified.",
                                          key: "environmentIdentificationMode", options: artworkOptions,
                                          width: 160, reset: "environment identification")
        anchors["appearance-interface"] = nil
        let diff = clientSelect("diff-color-scheme", "Choose colors for additions and deletions, including change counts.", key: "diffColorScheme",
                                options: [("red-green", "Red & green (default)"), ("blue-orange", "Blue & orange")], width: 160, reset: "diff colors",
                                hideIndicator: false)
        if let select = diff.control as? SelectView {
            select.valueLabels = ["Red & green", "Blue & orange"]
            let dots = DiffDotsView()
            select.leading = dots
            binder.add { [weak self] in dots.swapped = self?.client.string("diffColorScheme") == "blue-orange" }
        }
        // Redesign has no strip: the switch adds the branch to the machine control under a thread's composer.
        let strip = clientSwitch("composer-context", ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
                                    ? "Show the branch beside the machine and worktree below the composer after a thread starts."
                                    : "Keep branch and worktree controls below the composer after a thread starts.",
                                 key: "persistComposerContextStrip", reset: "composer context", label: "Keep composer context visible in active threads")
        let width = clientSelect("chat-width", "Set how wide messages and the composer can grow on large screens.", key: "chatWidth",
                                 options: [("comfortable", "Comfortable (default)"), ("wide", "Wide"), ("full", "Full")], width: 160,
                                 reset: "chat width", hideIndicator: false)
        (width.control as? SelectView)?.valueLabels = ["Comfortable", "Wide", "Full"]
        // 5258 AppearanceSettingsPanel.tsx:304-345: right after Chat width.
        let htmlWidth = clientSelect("html-preview-width", "Let HTML previews in a chat grow wider than its messages, which stay centered.",
                                     key: "htmlPreviewWidth", options: [("chat", "Match chat (default)"), ("wide", "Wide"), ("full", "Full")],
                                     width: 160, reset: "HTML preview width", hideIndicator: false)
        (htmlWidth.control as? SelectView)?.valueLabels = ["Match chat", "Wide", "Full"]
        // AppearanceSettingsPanel.tsx:354-379.
        let math = clientSwitch("math-rendering", "Typeset LaTeX math, such as $x^2$ or \\[x^2\\], in messages and Markdown previews. The composer keeps TeX source editable.",
                                key: "mathRenderingEnabled", reset: "math rendering", label: "Render math")
        if modern, wholePage {
            let motion = motionSection()
            let rows = motion.group.rows
            motion.group.rows = []
            let advanced = SettingsAdvancedRows(rows: rows + [identification, strip])
            advanced.onHeightChange = { [weak self] in self?.onHeightChange?() }
            advancedInterface = advanced
            // AppearanceSettingsPanel.tsx:297 at 4928: Thread details follows the chat width.
            var interface: [NSView & SettingsGroupRow] = [contrast, glass, width, htmlWidth, threadDetailsRow(), sidebarRowLayoutRow()]
            if ComposerDesign.uses3814(dark: effectiveAppearance.isDark) {
                // AppearanceSettingsPanel.tsx:275-306 at 3824: the effort row sits between chat width and math.
                interface.append(effortRow())
            }
            interface += [math, appIconRow(), appIconAppearanceRow(), advanced]
            return section("appearance-interface", "Interface", interface)
        }
        var rows: [NSView & SettingsGroupRow] = [contrast, glass, identification, diff, strip, width, htmlWidth, threadDetailsRow(), math,
                                                 appIconRow(), appIconAppearanceRow()]
        // Redesign's composer uses the same model button, which reads Effort display (ComposerPickers.swift:192).
        if !modern { rows.insert(effortRow(), at: 8) }
        // Redesign keeps its own sidebar rows, so the row layout editor shows only in the default themes.
        if modern { rows.insert(sidebarRowLayoutRow(), at: 8) }
        // This branch also builds the default themes' partial pages, which keep every row.
        return section("appearance-interface", "Interface", modern ? rows : redesignRows(rows))
    }

    private func effortRow() -> SettingsRowView {
        let effort = clientSelect("effort-display", "Show reasoning effort in the composer as its name, such as High, or as bars.", key: "effortDisplay",
                                  options: [("label", "Word (default)"), ("bars", "Bars")], width: 160, reset: "effort display", hideIndicator: false)
        (effort.control as? SelectView)?.valueLabels = ["Word", "Bars"]
        return effort
    }

    /// Redesign leaves out the rows that change nothing on its surfaces (`SettingsSearch.hiddenUnderRedesign`), anchors
    /// too. Settings builds the page again when Redesign comes on or goes off, so a row comes back with its stored value.
    private func redesignRows(_ rows: [NSView & SettingsGroupRow]) -> [NSView & SettingsGroupRow] {
        let hidden = SettingsSearch.hiddenUnderRedesign.compactMap { anchors[$0] }
        SettingsSearch.hiddenUnderRedesign.forEach { anchors[$0] = nil }
        return rows.filter { row in !hidden.contains { $0 === row } }
    }

    /// `ThreadDetailsItemsRow` (4928 settings/ThreadDetailsItemsRow.tsx:17-63, #26904): "N of 12 on" opens the
    /// card's items menu, with a reset while any differs from the default.
    // ponytail: the row has no search entry until gen-settings-search.py reads 4928's `msg()` titles
    /// Redesign has no details card: the same items show and hide the header's actions menu, its change totals and the
    /// Thread details dropdown, so the row says that and counts only the items Redesign shows.
    private func threadDetailsRow() -> SettingsRowView {
        let redesign = ThemeRuntime.isDither(dark: effectiveAppearance.isDark)
        let offered = ThreadDetailsItems.items(redesign: redesign)
        let total = offered.count
        let trigger = ButtonView("", variant: .outline, size: .sm).menuTrigger()
        trigger.trailingIcon = .chevronDown
        trigger.justifiesBetween = true
        trigger.fixedWidth = 160  // `sm:w-40`
        let detail = redesign ? Self.redesignThreadDetailsDetail : "Choose what the thread details card shows. On the card, right-click for this list or drag an item to move it."  // 6316 ThreadDetailsItemsRow.tsx:28
        let r = row(nil, title: "Thread details", detail: detail, control: trigger)
        anchors["thread-details-items"] = r
        let slot = ResetSlot(label: "thread details")
        slot.tooltip = "Reset thread details to default"
        r.accessories = [slot]
        slot.action = { [weak self] in
            guard let self else { return }
            self.context.writeClient?(ThreadDetailsItems.reset(self.client, redesign: redesign))
        }
        trigger.action = { [weak self, weak trigger] in
            guard let self, let trigger else { return }
            let items = ThreadDetailsItems.menuItems(redesign: redesign, settings: { [weak self] in self?.client ?? .defaults },
                                                     write: { [weak self] patch in self?.context.writeClient?(patch) })
            MenuPopupView.show(items, from: trigger, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        }
        // The reset shows for a moved block too (ThreadDetailsItemsRow.tsx at 6360); the order rides along under a key no item has.
        binder.add(read: { [weak self] () -> [String: Bool] in
            guard let self else { return [:] }
            return ThreadDetailsItems.visibility(self.client)
                .merging(["\u{0}order": ThreadDetailsItems.Order.isDefault(ThreadDetailsItems.Order.resolve(self.client))]) { $1 }
        },
                   update: { [weak trigger, weak slot, weak r] shown in
            let enabled = offered.filter { shown[$0.id] == true }.count
            trigger?.title = "\(enabled) of \(total) on"
            trigger?.setAccessibilityLabel("Thread details: \(enabled) of \(total) on")
            slot?.isShown = !ThreadDetailsItems.isDefault(shown, redesign: redesign) || shown["\u{0}order"] == false
            r?.needsLayout = true
        })
        return r
    }

    /// `SidebarRowLayoutRow` (6316 settings/SidebarRowLayoutRow.tsx:124-191): Customize opens the dialog, with a reset
    /// while the layout differs from the default. AppearanceSettingsPanel.tsx:349 puts it after Thread details.
    private func sidebarRowLayoutRow() -> SettingsRowView {
        let customize = ButtonView("Customize", variant: .outline, size: .sm)
        customize.fixedWidth = 160  // `sm:w-40`
        let r = row("sidebar-row-layout", detail: "Choose what sidebar thread cards show, and where.", control: customize)
        let slot = ResetSlot(label: "sidebar thread rows")
        slot.tooltip = "Reset sidebar thread rows to default"
        r.accessories = [slot]
        slot.action = { [weak self] in
            guard let self else { return }
            self.context.writeClient?(SidebarRowLayoutEditor.patch(SidebarRowLayouts.default, self.client))
        }
        customize.action = { [weak self] in
            guard let self else { return }
            _ = self.context.presentDialog?(SidebarRowLayoutEditor.make(context: self.context))
        }
        binder.add(read: { [weak self] () -> Bool in self.map { SidebarRowLayouts.isDefault(SidebarRowLayoutEditor.layout($0.client)) } ?? true },
                   update: { [weak slot, weak r] isDefault in
            slot?.isShown = !isDefault
            r?.needsLayout = true
        })
        return r
    }

    static let redesignThreadDetailsDetail = "Choose what the header's actions menu, its change totals and the Thread details dropdown show. You can also right-click the dropdown."

    private func sliderRow(_ id: String, _ detail: String, key: String, range: ClosedRange<Double>, step: Double, reset: String,
                           unit: String = "%", outputWidth: CGFloat = 48) -> SettingsRowView {
        let control = SettingsSliderControl(value: Double(client.int(key)), range: range, step: step, outputWidth: outputWidth)
        control.format = unit == "%" ? { "\(Int($0))%" } : { "\(Int($0)) ms" }
        control.slider.setAccessibilityLabel(SettingsSearch.title(id))
        let r = row(id, detail: detail, control: control)
        let slot = ResetSlot(label: reset)
        r.accessories = [slot]
        slot.action = { [weak self] in self?.context.writeClient?([key: ClientSettings.fields[key]!.defaultValue]) }
        control.onChange = { [weak self] v in self?.context.writeClient?([key: .number(v)]) }
        binder.add { [weak self, weak control] in
            guard let self else { return }
            control?.value = Double(self.client.int(key))
            slot.isShown = !self.client.isDefault(key)
        }
        return r
    }

    // MARK: Motion

    /// Under Redesign, 0 ms keeps its own motion for the right panel and terminal (`RedesignMotion.panel`, ThreadPanelView
    /// `setPanelState` and `setTerminal`) and opens the sidebar at once; a longer time slides all three over it.
    static let redesignMotionDetail = "At 0 ms the right panel and terminal use Redesign's own motion and the sidebar opens at once. Longer times slide all three."

    private func motionSection() -> SettingsSectionView {
        let detail = ThemeRuntime.isDither(dark: effectiveAppearance.isDark) ? Self.redesignMotionDetail : "Set how fast panels open and close."
        let r = sliderRow("panel-animations", detail, key: "panelAnimationDurationMs", range: 0...400, step: 25,
                          reset: "panel animations", unit: "ms", outputWidth: 64)
        (r.control as? SettingsSliderControl)?.slider.setAccessibilityLabel("Panel animation duration")
        // `grid-cols-[7rem_13rem] gap-4` (SettingsPanels.tsx:1466): the preview, then the output and slider.
        let preview = SettingsPanelAnimationPreview(frame: NSRect(x: 0, y: 0, width: 112, height: 40))
        if let slider = r.control {
            // Detach the slider first: the row's `control` setter removes the old control from its superview,
            // which would take the slider back out of the group (the empty row the user saw).
            r.control = nil
            r.control = SettingsControlGroup([preview, slider], gap: 16)
        }
        return section("motion", "Motion", [r])
    }

    // MARK: Typography

    private var isAdvanced: Bool { UserDefaults.standard.bool(forKey: Self.advancedKey) }

    private func setAdvanced(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.advancedKey)
        SettingsFontRuntime.apply()
        advancedSwitch.isOn = on
        typography?.group.rows = (on ? advancedRows : simpleRows) + [wordWrap]
        binder.refresh()
        onHeightChange?()
    }

    private func typographySection() -> SettingsSectionView {
        let s = SettingsSectionView(title: "Typography", rows: (isAdvanced ? advancedRows : simpleRows) + [wordWrap])
        anchors["typography"] = s
        // "Separate fonts" is the Advanced switch in this section's header.
        anchors["separate-fonts"] = s
        let header = AdvancedToggleView(switchView: advancedSwitch)
        advancedSwitch.isOn = isAdvanced
        advancedSwitch.setAccessibilityLabel("Show advanced typography settings")
        advancedSwitch.onChange = { [weak self] on in self?.setAdvanced(on) }
        s.headerAction = header
        typography = s
        return s
    }

    private func interfaceFont() -> SettingsRowView {
        fontRow("interface-font", detail: "Everything outside code blocks and the terminal.", family: "fontFamilySans", size: "fontSizeInterface",
                range: 12...20, defaultFamily: "SF Pro", reset: "interface font")
    }

    /// `FontFamilySettingsRow`: a family input (the probed default as placeholder) and a size select, reset clears both.
    private func fontRow(_ id: String, title: String? = nil, detail: String, family: String, size: String, range: ClosedRange<Int>,
                         defaultFamily: String, reset: String) -> SettingsRowView {
        let picker = ComboboxView(options: [], placeholder: defaultFamily)
        let families = installedFamilies
        Task { [weak picker] in
            let options = await families.value
            // The default font comes first, found by its displayed name or by "default" (8cce58541c).
            picker?.optionKeys = ["default"] + options.map { _ in "" }
            picker?.optionTrailingDetails = ["default"] + options.map { _ in nil }
            picker?.options = [defaultFamily] + options
        }
        let input = picker.input
        input.size = .sm
        picker.frame.size = NSSize(width: 176, height: 28)
        picker.onChange = { [weak self, weak picker] i in
            guard let picker else { return }
            self?.context.writeClient?([family: .string(i == 0 ? "" : picker.options[i])])
        }
        input.frame.size = NSSize(width: 176, height: 28)
        input.setAccessibilityLabel("\(title ?? SettingsSearch.title(id)) family")
        let sizes = Array(range)
        let select = settingsSelect(sizes.map { "\($0) px" }, width: 88)
        select.setAccessibilityLabel("\(title ?? SettingsSearch.title(id)) size")
        let r = row(id, title: title, detail: detail, control: SettingsControlGroup([picker, select]))
        r.footer = SettingsFontPreviewView(family == "fontFamilyTerminal" ? .terminal : family == "fontFamilyCode" ? (title == "Monospace font" ? .codeAndTerminal : .code) : .prompt)
        let slot = ResetSlot(label: reset)
        r.accessories = [slot]
        slot.action = { [weak self] in
            self?.context.writeClient?([family: .string(""), size: ClientSettings.fields[size]!.defaultValue])
        }
        // The family commits when typing pauses or on Return, only for a font this Mac has (or an empty field).
        input.onCommit = { [weak self, weak input] text in
            let name = text.trimmingCharacters(in: .whitespaces)
            Task { [weak self, weak input] in
                let options = await families.value
                guard let self, let input, input.text.trimmingCharacters(in: .whitespaces) == name else { return }
                guard name.isEmpty || options.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                    input.isInvalid = true
                    return
                }
                input.isInvalid = false
                self.context.writeClient?([family: .string(name)])
            }
        }
        // Esc discards a typed family and stays in Settings; with nothing to discard it closes Settings (#42361,
        // FontFamilySettingsRow at 5258).
        input.takesEscape = { [weak self, weak input, weak picker] in
            guard let self, let input else { return false }
            let saved = self.client.string(family)
            // #45814: a saved name that only differs by spaces leaves nothing to discard.
            guard input.text.trimmingCharacters(in: .whitespaces) != saved else { return false }
            picker?.setValue(saved)
            input.isInvalid = false
            return true
        }
        select.onChange = { [weak self] i in self?.context.writeClient?([size: .number(Double(sizes[i]))]) }
        binder.add { [weak self, weak input, weak select, weak picker] in
            guard let self else { return }
            if let input, !input.state.focused { picker?.setValue(self.client.string(family)) }
            select?.selectedIndex = sizes.firstIndex(of: self.client.int(size))
            slot.isShown = !self.client.isDefault(family) || !self.client.isDefault(size)
        }
        return r
    }
}

/// The Typography header's "Advanced" label and switch (`text-xs font-medium text-muted-foreground gap-2`).
final class AdvancedToggleView: DSView {
    private let label = LabelView("Advanced", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))
    let switchView: SwitchView
    init(switchView: SwitchView) {
        self.switchView = switchView
        super.init(frame: .zero)
        label.lineHeight = 16
        addSubview(label)
        addSubview(switchView)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(label.textWidth) + 1 + 8 + switchView.intrinsicContentSize.width, height: 28)
    }
    override func layout() {
        super.layout()
        let s = switchView.intrinsicContentSize
        label.frame = NSRect(x: 0, y: (bounds.height - 16) / 2, width: ceil(label.textWidth) + 1, height: 16)
        switchView.frame = NSRect(x: bounds.width - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }
}

/// The diff colors select's two `size-2` dots (`bg-diff-deletion` then `bg-diff-addition`, reversed for blue and orange).
final class DiffDotsView: DSView {
    var swapped = false { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) { super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 8)) }
    override var wantsUpdateLayer: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let blue = swapped
        let deletion = blue ? NSColor(srgbRed: 0.98, green: 0.45, blue: 0.09, alpha: 1) : Themed.color(\.diffDeletion)
        let addition = blue ? NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1) : Themed.color(\.diffAddition)
        let (first, second) = blue ? (addition, deletion) : (deletion, addition)
        first.setFill(); NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 8, height: 8)).fill()
        second.setFill(); NSBezierPath(ovalIn: NSRect(x: 12, y: 0, width: 8, height: 8)).fill()
    }
}

/// The three appearance tiles (ThemeSettings.tsx:720-751): System, Light and Dark, each a 140pt wireframe
/// of the app above its label. The active tile has `bg-accent/30` and an inset 1px `ring`.
final class ModeTilesView: DSView, SettingsGroupRow {
    var mode = "system" { didSet { tiles.forEach { $0.isActive = $0.mode == mode } } }
    /// The preview colors of the theme that owns each appearance (`wireframeColors`).
    var wireframeColors: (light: [ThemeColorRole: String], dark: [ThemeColorRole: String]) = (ThemeCardDefinition.standard.colors(.light),
                                                                                              ThemeCardDefinition.standard.colors(.dark)) {
        didSet {
            let light = Wireframe.Colors(wireframeColors.light), dark = Wireframe.Colors(wireframeColors.dark)
            for t in tiles { t.wireframe.palettes = (light, dark) }
        }
    }
    var onPick: ((String) -> Void)?
    private var tiles: [Tile] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Appearance mode")
        for m in ["system", "light", "dark"] {
            let t = Tile(mode: m)
            t.action = { [weak self] in self?.onPick?(m) }
            tiles.append(t)
            addSubview(t)
        }
        tiles[0].isActive = true
    }

    func height(forWidth width: CGFloat) -> CGFloat { 8 + 140 + 6 + 16 + 8 + (DesignGeometry.usesClassic(self) ? 0 : 2) }

    override func layout() {
        super.layout()
        let w = (bounds.width - 24) / 3
        for (i, t) in tiles.enumerated() { t.frame = NSRect(x: CGFloat(i) * (w + 12), y: 0, width: w, height: bounds.height) }
    }

    final class Tile: ControlView {
        let mode: String
        var isActive = false { didSet { restyle(); setAccessibilityValue(isActive) } }
        private let decoration = BoxDecorationLayer()
        let wireframe: Wireframe
        private let label = LabelView("", font: DSFont.ui(12, weight: .medium), color: Themed.color(\.mutedForeground))

        init(mode: String) {
            self.mode = mode
            wireframe = Wireframe(mode: mode)
            super.init(frame: .zero)
            scalesWhenPressed = false
            transitions = .colors // ThemeSettings.tsx:729
            decoration.host = self
            layer?.addSublayer(decoration)
            label.text = mode == "system" ? "System" : mode == "light" ? "Light" : "Dark"
            label.lineHeight = 16
            label.alignment = .center
            addSubview(wireframe)
            addSubview(label)
            setAccessibilityRole(.button)
            setAccessibilityLabel(mode == "system" ? "Follow the system appearance" : "Use \(mode) mode")
            restyle()
        }

        override func stateDidChange(from old: State) { super.stateDidChange(from: old); restyle() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }

        private func restyle() {
            var box = BoxStyle()
            box.radius = 12
            if isActive {
                box.fill = Themed.color(\.accent, 0.3)
                box.border = .clear
                box.shadows = [BoxShadow(spread: DesignGeometry.usesClassic(self) ? 1 : 2, color: Themed.color(\.ring), inset: true)]
            } else {
                box.border = Themed.color(\.border, 0.7)
                box.fill = state.hovered ? Themed.color(\.accent, 0.1) : Themed.color(\.card, 0.6)
            }
            decoration.boxStyle = box
            label.color = isActive ? Themed.color(\.foreground) : Themed.color(\.mutedForeground)
        }

        override func layout() {
            super.layout()
            decoration.layout(boxSize: bounds.size)
            wireframe.frame = NSRect(x: 9, y: 9, width: bounds.width - 18, height: 140)
            label.frame = NSRect(x: 9, y: 9 + 140 + 6, width: bounds.width - 18, height: 16)
        }
    }

    /// `ThemeWireframe` (ThemeWireframe.tsx) painted with a theme card's preview colors (ThemePreviewCircles.tsx).
    final class Wireframe: DSView {
        let mode: String
        var palettes = (light: Colors(ThemeCardDefinition.standard.colors(.light)), dark: Colors(ThemeCardDefinition.standard.colors(.dark))) {
            didSet { needsDisplay = true }
        }
        init(mode: String) { self.mode = mode; super.init(frame: .zero) }
        override var wantsUpdateLayer: Bool { false }

        struct Colors {
            let canvas, sidebar, surface, accentSurface, messageSurface, messageAction: NSColor
            init(_ c: [ThemeColorRole: String]) {
                func color(_ r: ThemeColorRole) -> NSColor { ThemeCSSColor.nsColor(c[r] ?? "") ?? .clear }
                canvas = color(.canvas); sidebar = color(.sidebar); surface = color(.surface); accentSurface = color(.accentSurface)
                messageSurface = color(.messageSurface); messageAction = color(.messageAction)
            }
        }
        static func hex(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
        }

        override func draw(_ dirtyRect: NSRect) {
            let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip()
            if mode == "system" {
                NSGraphicsContext.saveGraphicsState()
                NSRect(x: 0, y: 0, width: bounds.width / 2 - 1, height: bounds.height).clip()
                pane(palettes.light)
                NSGraphicsContext.restoreGraphicsState()
                NSGraphicsContext.saveGraphicsState()
                NSRect(x: bounds.width / 2 + 1, y: 0, width: bounds.width / 2 - 1, height: bounds.height).clip()
                pane(palettes.dark)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                pane(mode == "dark" ? palettes.dark : palettes.light)
            }
            NSGraphicsContext.restoreGraphicsState()
            Themed.color(\.border, 0.6).setStroke()
            outer.lineWidth = 1
            outer.stroke()
        }

        private func pane(_ c: Colors) {
            let W = bounds.width, H = bounds.height
            let line = NSColor(srgbRed: 127 / 255, green: 127 / 255, blue: 127 / 255, alpha: 0.25)
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x * W, y: y * H, width: w * W, height: h * H) }
            func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 0, alpha: CGFloat = 1, ring: Bool = false) {
                let p = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                color.withAlphaComponent(color.alphaComponent * alpha).setFill(); p.fill()
                if ring { line.setStroke(); let i = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, radius - 0.5), yRadius: max(0, radius - 0.5)); i.lineWidth = 1; i.stroke() }
            }
            fill(bounds, c.canvas)
            fill(r(0, 0, 0.22, 1), c.sidebar)
            line.setFill(); NSRect(x: 0.22 * W - 1, y: 0, width: 1, height: H).fill()
            fill(r(0.03, 0.08, 0.16, 0.08), c.surface, radius: 6, ring: true)
            fill(r(0.03, 0.22, 0.16, 0.07), c.accentSurface, radius: 6)
            fill(r(0.03, 0.32, 0.16, 0.07), c.messageSurface, radius: 6, alpha: 0.7)
            fill(r(0.03, 0.42, 0.16, 0.07), c.messageSurface, radius: 6, alpha: 0.5)
            fill(r(1 - 0.28 - 0.24, 0.11, 0.24, 0.09), c.messageSurface, radius: 8)
            fill(r(0.27, 0.28, 0.34, 0.05), line, radius: 2)
            fill(r(0.27, 0.38, 0.26, 0.05), line, radius: 2)
            let composer = r(0.26, 1 - 0.08 - 0.15, 1 - 0.26 - 0.06, 0.15)
            fill(composer, c.surface, radius: 6, ring: true)
            let ch = composer.height
            fill(NSRect(x: composer.minX + 4, y: composer.midY - ch * 0.13, width: composer.width * 0.34, height: ch * 0.26), line, radius: ch * 0.13, alpha: 0.7)
            let dot = ch * 0.58
            fill(NSRect(x: composer.maxX - 4 - dot, y: composer.midY - dot / 2, width: dot, height: dot), c.messageAction, radius: dot / 2)
            let island = r(1 - 0.05 - 0.20, 0.08, 0.20, 0.46)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow(); shadow.shadowOffset = NSSize(width: 0, height: -2); shadow.shadowBlurRadius = 5
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.14); shadow.set()
            fill(island, c.surface, radius: 8)
            NSGraphicsContext.restoreGraphicsState()
            fill(island, c.surface, radius: 8, ring: true)
            for row in 0..<3 {
                let rowRect = NSRect(x: island.minX + island.width * 0.11, y: island.minY + island.height * (0.10 + CGFloat(row) * 0.30),
                                     width: island.width * 0.78, height: island.height * 0.20)
                let d = rowRect.height * 0.26
                let colors = [Self.hex(0x34d399), c.messageAction, Self.hex(0xfbbf24)]
                fill(NSRect(x: rowRect.minX, y: rowRect.midY - d / 2, width: d, height: d), colors[row], radius: d / 2, alpha: 0.55)
                fill(NSRect(x: rowRect.minX + d + 4, y: rowRect.midY - rowRect.height * 0.15, width: rowRect.width * 0.52, height: rowRect.height * 0.30), line, radius: 2)
            }
        }
    }
}
