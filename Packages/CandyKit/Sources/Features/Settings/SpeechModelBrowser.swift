import AppKit
import DesignSystem
import T3Protocol

/// lucide icons the model browser uses that the generated set lacks (lucide-static 0.564.0).
enum SpeechBrowserIcons {
    static let languages = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "m5 8 6 6")), IconElement(.path(d: "m4 14 6-6 2-3")), IconElement(.path(d: "M2 5h12")),
        IconElement(.path(d: "M7 2h1")), IconElement(.path(d: "m22 22-5-10-5 10")), IconElement(.path(d: "M14 18h6")),
    ])
    static let audioLines = IconDefinition(viewBox: IconViewBox(x: 0, y: 0, width: 24, height: 24), elements: [
        IconElement(.path(d: "M2 10v3")), IconElement(.path(d: "M6 6v11")), IconElement(.path(d: "M10 3v18")),
        IconElement(.path(d: "M14 8v7")), IconElement(.path(d: "M18 5v13")), IconElement(.path(d: "M22 10v3")),
    ])
}

/// What a card can ask the page to do with its model.
struct SpeechModelActions {
    var download: (String) -> Void
    var select: (String) -> Void
    var cancel: (String) -> Void
    var remove: (String) -> Void
    var link: (String) -> Void
    /// Records until Stop and returns the environment's transcript, without cleanup.
    var transcribe: (([Float]) async throws -> String)?
    var makeSource: () -> DictationAudioSource
}

/// `SpeechModelBrowser` (VoiceSettingsPanel.tsx:1097-1270 at 6347): search, a language filter, the sort menu with
/// Downloaded only, the model cards in a scrolling box with the active model's transcription test, and "Use existing"
/// for a model file already on the environment. The list's state lives here, so a page refresh keeps it.
final class SpeechModelBrowserView: DSView, SettingsGroupRow {
    var models: [Speech.Model] = [] { didSet { if models != oldValue { rebuild() } } }
    var status: Speech.Status? { didSet { if status != oldValue { rebuild() } } }
    var requestedDownload: String? { didSet { if requestedDownload != oldValue { rebuild() } } }
    var busy = false { didSet { if busy != oldValue { rebuild() } } }
    /// Shows the path field (`supportsModelLinking` and filesystem read).
    var canLink = false { didSet { if canLink != oldValue { rebuild() } } }
    var actions: SpeechModelActions?
    var onHeightChange: (() -> Void)?

    private var search = ""
    private var sort = "recommended"
    private var downloadedOnly = false
    private var selection: [String]?
    private let preferred = Speech.preferredLanguages()

    private let searchField = InputGroupView(placeholder: "Search models", leading: .icon(.search))
    private let languageButton = ButtonView(nil, variant: .outline)
    private let sortButton = ButtonView(nil, icon: .arrowDownUp, variant: .outline)
    private let listDocument = DSView()
    private lazy var list = ScrollAreaView(documentView: listDocument)
    private let listBorder = CALayer()
    private let empty = LabelView("No models match.", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
    private var cards: [SpeechModelCardView] = []
    private let pathField = InputView(placeholder: "Already downloaded elsewhere? Paste the model file or folder path", size: .compact)
    private let useExisting = ButtonView("Use existing", variant: .outline, size: .sm)
    /// The active model's test, kept across rebuilds so a recording survives a catalog poll.
    let test = TranscriptionTestView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        searchField.input.size = .sm
        searchField.input.setAccessibilityLabel("Search transcription models")
        searchField.input.onChange = { [weak self] text in self?.search = text; self?.rebuild() }
        languageButton.iconDefinition = SpeechBrowserIcons.languages
        languageButton.action = { [weak self] in self?.openLanguages() }
        sortButton.action = { [weak self] in self?.openSort() }
        listBorder.cornerRadius = 8
        listBorder.borderWidth = 1
        listBorder.actions = ["bounds": NSNull(), "position": NSNull(), "borderColor": NSNull()]
        layer?.addSublayer(listBorder)
        list.scrollsHorizontally = false
        list.layer?.cornerRadius = 8
        list.layer?.masksToBounds = true
        pathField.setAccessibilityLabel("Path to a model file or folder already on this environment")
        pathField.onChange = { [weak self] _ in self?.syncPath() }
        pathField.onSubmit = { [weak self] in self?.submitPath() }
        useExisting.action = { [weak self] in self?.submitPath() }
        listDocument.addSubview(empty)
        test.onHeightChange = { [weak self] in self?.relayout() }
        [searchField, languageButton, sortButton, list, pathField, useExisting].forEach(addSubview)
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// ModelCatalogToolbar.tsx at 6360: "bokmal" finds Norwegian Bokmål (#52648). `needle` is already folded.
    static func languageMatches(_ code: String, _ needle: String) -> Bool {
        needle.isEmpty || code.lowercased().contains(needle) || SettingsScopeAxis.fold(VoiceSettingsView.languageName(code)).contains(needle)
    }

    private var supportedLanguages: [String] {
        var seen: [String] = []
        for m in models { for l in m.languages where !seen.contains(l) { seen.append(l) } }
        return seen
    }
    private var selectedLanguages: [String] {
        selection ?? preferred.first { supportedLanguages.contains($0) }.map { [$0] } ?? []
    }
    private var tier: String? { status?.supported == true ? status?.benchmarkTier : nil }
    static let allSortLabels: [(String, String)] = [("recommended", "Recommended"), ("size", "Smallest"), ("accuracy", "Most accurate"), ("speed", "Fastest")]
    /// Read aloud sorts only by Recommended and Smallest (`LocalModelSort`, ReadAloudSettingsSection.tsx at 6360).
    var sortLabels = SpeechModelBrowserView.allSortLabels
    /// The transcription test under the active model; read aloud has none.
    var showsTest = true

    private func rebuild() {
        let languages = selectedLanguages
        let roles = Speech.recommend(models, languages: languages, tier: tier)
        let shown = Speech.filterModels(models, search: search, languages: languages, downloadedOnly: downloadedOnly, sort: sort,
                                        accuracyLanguage: languages.first ?? "en", benchmarkTier: tier, recommendations: roles)
        var rendered = shown
        // The active model stays listed (hidden) so its running test keeps its place (`renderedModels`).
        let active = models.first(where: \.active)
        if let active, !shown.contains(where: { $0.id == active.id }) { rendered.insert(active, at: 0) }
        let label = languages.isEmpty ? "All languages" : languages.map(VoiceSettingsView.languageName).joined(separator: ", ")
        languageButton.setAccessibilityLabel("Filter by language: \(label)")
        languageButton.title = bounds.width >= 544 ? label : nil
        let sortLabel = sortLabels.first { $0.0 == sort }?.1 ?? ""
        sortButton.setAccessibilityLabel("Sort and filter models: \(sortLabel)" + (downloadedOnly ? ", downloaded only" : ""))
        sortButton.title = bounds.width >= 544 ? sortLabel : nil
        empty.isHidden = !shown.isEmpty
        // Cards are reused by position; each rebuild only refreshes their contents.
        while cards.count > rendered.count { cards.removeLast().removeFromSuperview() }
        while cards.count < rendered.count {
            let card = SpeechModelCardView()
            listDocument.addSubview(card)
            cards.append(card)
        }
        for (card, model) in zip(cards, rendered) {
            var m = model
            if m.id == requestedDownload, m.state == "downloadable" { m.state = "downloading" }
            card.isHidden = !shown.contains { $0.id == model.id }
            card.configure(model: m, recommendation: roles.first { $0.id == model.id }?.role, languages: languages, tier: tier,
                           busy: busy, actions: actions, test: model.active && showsTest ? test : nil)
        }
        if active == nil, test.superview != nil { test.cancel(); test.removeFromSuperview() }
        test.actions = actions
        pathField.isHidden = !canLink
        useExisting.isHidden = !canLink
        syncPath()
        relayout()
    }

    private func syncPath() { useExisting.isEnabled = !busy && !pathField.text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func submitPath() {
        let path = pathField.text.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty, !busy else { return }
        actions?.link(path)
        pathField.text = ""
        syncPath()
    }

    private func openLanguages() {
        let all = Speech.orderLanguages(supportedLanguages, preferred: preferred, name: VoiceSettingsView.languageName)
        let chosen = selectedLanguages
        let menu = MenuPopupView.show([], from: languageButton, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
        menu?.search = MenuSearch(placeholder: "Search languages") { [weak self] query in
            let needle = SettingsScopeAxis.fold(query.trimmingCharacters(in: .whitespaces))
            let visible = all.filter { Self.languageMatches($0, needle) }
            var items: [MenuItem] = []
            if needle.isEmpty {
                items.append(.checkbox("All languages", checked: chosen.isEmpty) { _ in self?.selection = []; self?.rebuild() })
            }
            items += visible.map { code in
                .checkbox(VoiceSettingsView.languageName(code), checked: chosen.contains(code)) { _ in
                    guard let self else { return }
                    let current = self.selectedLanguages
                    self.selection = current.contains(code) ? current.filter { $0 != code } : current + [code]
                    self.rebuild()
                }
            }
            if visible.isEmpty { items.append(.note("No languages match.")) }
            return items
        }
    }

    private func openSort() {
        let accuracy = "Most accurate in \(VoiceSettingsView.languageName(selectedLanguages.first ?? "en"))"
        var items: [MenuItem] = [.label("Sort by")]
        for (value, label) in sortLabels {
            var item = MenuItem.radio(value == "accuracy" ? accuracy : label, checked: sort == value) { [weak self] _ in
                self?.sort = value
                self?.rebuild()
            }
            item.closesOnClick = true
            items.append(item)
        }
        items.append(MenuItem("", kind: .separator))
        items.append(.checkbox("Downloaded only", checked: downloadedOnly) { [weak self] on in self?.downloadedOnly = on; self?.rebuild() })
        MenuPopupView.show(items, from: sortButton, placement: PopupPlacement(side: .bottom, align: .end, sideOffset: 4))
    }

    private func relayout() {
        invalidateIntrinsicContentSize()
        needsLayout = true
        onHeightChange?()
    }

    private func listHeight(_ width: CGFloat) -> (content: CGFloat, box: CGFloat) {
        var h: CGFloat = 0
        for card in cards where !card.isHidden { h += card.height(forWidth: width - 2) + (h > 0 ? 1 : 0) }
        if empty.isHidden == false { h = 44 }
        return (h, min(384, h) + 2)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        // mt-3 toolbar (32), mt-2 list, mb-2, then the path form and mb-2.
        12 + 32 + 8 + listHeight(width).box + 8 + (canLink ? 28 + 8 : 0)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: bounds.width)) }

    override func layout() {
        super.layout()
        let w = bounds.width
        let wide = w >= 544
        let label = selectedLanguages.isEmpty ? "All languages" : selectedLanguages.map(VoiceSettingsView.languageName).joined(separator: ", ")
        languageButton.title = wide ? label : nil
        sortButton.title = wide ? (sortLabels.first { $0.0 == sort }?.1) : nil
        let sw = sortButton.intrinsicContentSize.width
        let lw = min(224, languageButton.intrinsicContentSize.width)
        sortButton.frame = CGRect(x: w - sw, y: 12, width: sw, height: 32)
        languageButton.frame = CGRect(x: sortButton.frame.minX - 8 - lw, y: 12, width: lw, height: 32)
        searchField.frame = CGRect(x: 0, y: 12, width: max(0, languageButton.frame.minX - 8), height: 32)
        let (content, box) = listHeight(w)
        list.frame = CGRect(x: 1, y: 12 + 32 + 8 + 1, width: w - 2, height: box - 2)
        listBorder.frame = CGRect(x: 0, y: 12 + 32 + 8, width: w, height: box)
        listDocument.frame = CGRect(x: 0, y: 0, width: w - 2, height: max(content, box - 2))
        var y: CGFloat = 0
        for card in cards where !card.isHidden {
            let h = card.height(forWidth: w - 2)
            card.frame = CGRect(x: 0, y: y, width: w - 2, height: h)
            card.showsDivider = y > 0
            y += h + 1
        }
        empty.frame = CGRect(x: 12, y: 12, width: w - 24, height: 20)
        let formY = listBorder.frame.maxY + 8
        let bw = useExisting.intrinsicContentSize.width
        if w >= 448 {
            useExisting.frame = CGRect(x: w - bw, y: formY, width: bw, height: 28)
            pathField.frame = CGRect(x: 0, y: formY, width: max(0, w - bw - 8), height: 28)
        } else {
            pathField.frame = CGRect(x: 0, y: formY, width: w, height: 28)
            useExisting.frame = CGRect(x: 0, y: formY + 36, width: bw, height: 28)
        }
    }

    override func updateLayer() {
        super.updateLayer()
        listBorder.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }
}

/// `ModelCard` (VoiceSettingsPanel.tsx:204-363): the name with its badges, description, linked file, benchmark line,
/// download progress, and Download, Use model, Selected, cancel and delete. The active card carries the test.
final class SpeechModelCardView: DSView {
    var showsDivider = false { didSet { divider.isHidden = !showsDivider } }
    private let divider = CALayer()
    private let name = LabelView("", font: DSFont.ui(14, weight: .medium))
    private var badges: [BadgeView] = []
    private let detail = TextBlockView("", font: DSFont.ui(12), lineHeight: 18, color: Themed.color(\.mutedForeground))
    private let linked = TextBlockView("", font: DSFont.ui(11), lineHeight: 16, color: Themed.color(\.mutedForeground))
    private let benchmarks = TextBlockView("", font: DSFont.ui(12).monospacedDigits, lineHeight: 16, color: Themed.color(\.mutedForeground))
    private let track = CALayer()
    private let fill = CALayer()
    private let progress = LabelView("", font: DSFont.ui(11), color: Themed.color(\.mutedForeground))
    private let primary = ButtonView("Download", icon: .download, variant: .outline, size: .sm)
    private let cancelButton = ButtonView(nil, icon: .x, variant: .outline, size: .iconSm)
    private let remove = ButtonView(nil, icon: .trash2, variant: .outline, size: .iconSm)
    private var model: Speech.Model?
    private weak var test: TranscriptionTestView?
    private var percent = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for l in [divider, track, fill] { l.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()] }
        track.cornerRadius = 2
        fill.cornerRadius = 2
        [divider, track, fill].forEach { layer?.addSublayer($0) }
        [name, detail, linked, benchmarks, progress, primary, cancelButton, remove].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var downloading: Bool { model?.state == "downloading" || model?.state == "verifying" }

    func configure(model m: Speech.Model, recommendation: Speech.Role?, languages: [String], tier: String?, busy: Bool,
                   actions: SpeechModelActions?, test: TranscriptionTestView?) {
        model = m
        name.text = m.name
        var wanted: [(String, IconDefinition, String)] = []
        if let recommendation {
            let (label, tip) = switch recommendation {
            case .recommended: ("Recommended", "Balanced accuracy and speed for your selected languages on Handy’s reference benchmarks.")
            case .faster: ("Faster", "Quicker than Recommended on this reference tier, with useful accuracy.")
            case .accurate: ("More accurate", "Higher accuracy with a longer reference processing budget for your selected languages.")
            }
            wanted.append((label, IconName.star.definition, tip))
        }
        if m.supportsStreaming { wanted.append(("Streaming", SpeechBrowserIcons.audioLines, "This model can transcribe speech while you record.")) }
        if m.supportsTranslation {
            wanted.append(("Translate", SpeechBrowserIcons.languages, "Can write English text from speech in another language. Turn on Translate to English to use it."))
        }
        while badges.count > wanted.count { badges.removeLast().removeFromSuperview() }
        while badges.count < wanted.count {
            let b = BadgeView("", variant: .outline)
            addSubview(b)
            badges.append(b)
        }
        for (badge, w) in zip(badges, wanted) {
            badge.title = w.0
            badge.iconDefinition = w.1
            badge.setTooltip(w.2)
        }
        detail.text = m.description
        detail.isHidden = m.description.isEmpty
        linked.text = m.linkedFrom.map { "Using your file at \($0)" } ?? ""
        linked.isHidden = m.linkedFrom == nil
        benchmarks.text = Self.benchmarkLine(m, languages: languages, tier: tier)
        percent = Speech.downloadPercent(m.downloaded, m.size)
        progress.text = m.state == "verifying" ? "Verifying download…" : "\(percent)% downloaded"
        [track, fill].forEach { $0.isHidden = !downloading }
        progress.isHidden = !downloading
        progress.setAccessibilityLabel("\(m.name) download progress")
        cancelButton.isHidden = !downloading
        cancelButton.setAccessibilityLabel("Cancel \(m.name) download")
        cancelButton.isEnabled = true
        primary.isHidden = downloading
        if m.state == "downloadable" {
            primary.title = "Download"; primary.icon = .download; primary.variant = .outline; primary.isEnabled = !busy
            primary.action = { actions?.download(m.id) }
        } else if m.active {
            primary.title = "Selected"; primary.icon = .check; primary.variant = .secondary; primary.isEnabled = false
            primary.action = nil
        } else {
            primary.title = "Use model"; primary.icon = nil; primary.variant = .outline; primary.isEnabled = !busy
            primary.action = { actions?.select(m.id) }
        }
        cancelButton.action = { actions?.cancel(m.id) }
        let removeLabel = m.linkedFrom != nil ? "Stop using your \(m.name) file; the file stays on disk" : "Delete \(m.name)"
        remove.icon = m.linkedFrom != nil ? .unplug : .trash2
        remove.isHidden = m.state != "installed"
        remove.isEnabled = !busy
        remove.setAccessibilityLabel(removeLabel)
        remove.setTooltip(removeLabel)
        remove.action = { actions?.remove(m.id) }
        if let test {
            if test.superview !== self { test.addTo(self) }
            self.test = test
        } else if let old = self.test, old.superview === self {
            old.removeFromSuperview()
            self.test = nil
        }
        needsLayout = true
        needsDisplay = true
    }

    /// `ModelBenchmarks` and the facts after it (SpeechModelComparison.tsx:52-119), as one wrapped line.
    // ponytail: plain muted text; the grade and seconds aren't bolded in foreground as T3 does
    static func benchmarkLine(_ m: Speech.Model, languages: [String], tier: String?) -> String {
        var parts: [String] = []
        let hasBenchmark = !m.errorPercent.isEmpty || m.cpuSecondsPer30s != nil || m.acceleratedSecondsPer30s != nil
        if hasBenchmark {
            let visible = languages.isEmpty ? [m.languages.first { m.errorPercent[$0] != nil } ?? m.languages.first].compactMap { $0 } : languages
            for code in visible {
                let name = VoiceSettingsView.languageName(code)
                if let e = m.errorPercent[code] { parts.append("\(name): \(m.grade[code] ?? "") (\(decimal(e))% error)") }
                else { parts.append("\(name): not benchmarked") }
            }
            if let tier, let s = m.seconds(tier) { parts.append("Speed: \(decimal(s)) s / 30 s") }
            else if tier == "cpu", m.cpuSecondsPer30s == nil, m.acceleratedSecondsPer30s != nil { parts.append("Speed: update server for this benchmark") }
            else { parts.append("Speed: not benchmarked") }
        }
        if m.languages.count > 1 { parts.append("\(m.languages.count) languages") }
        else if !hasBenchmark { parts.append(VoiceSettingsView.languageName(m.languages.first ?? "")) }
        parts.append(Speech.sizeLabel(m.size))
        return parts.joined(separator: "   ")
    }

    private static func decimal(_ v: Double) -> String {
        let f = NumberFormatter()
        f.maximumFractionDigits = 2
        f.minimumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    private func stacked(_ width: CGFloat) -> Bool { width < 448 || test?.showsTranscript == true }

    private var controls: [NSView] {
        var c: [NSView] = []
        if let test, !test.controlView.isHidden { c.append(test.controlView) }
        c += [cancelButton, primary, remove].filter { !$0.isHidden }
        return c
    }

    private func controlsWidth() -> CGFloat {
        controls.reduce(0) { $0 + $1.intrinsicContentSize.width } + CGFloat(max(0, controls.count - 1)) * 6
    }

    private func textHeight(_ textWidth: CGFloat) -> CGFloat {
        var h: CGFloat = 20 // the name row
        if !detail.isHidden { h += 2 + detail.height(forWidth: textWidth) }
        if !linked.isHidden { h += 2 + linked.height(forWidth: textWidth) }
        h += 4 + benchmarks.height(forWidth: textWidth)
        if downloading { h += 8 + 4 + 4 + 16 }
        return h
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        let inner = width - 24
        var h: CGFloat
        if stacked(width) {
            h = textHeight(inner) + 10 + 28
        } else {
            h = max(textHeight(inner - controlsWidth() - 16), 28)
        }
        if let test, test.showsTranscript { h += 12 + test.transcriptHeight(forWidth: inner) }
        return 12 + h + 12
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        divider.frame = CGRect(x: 0, y: 0, width: w, height: 1)
        let inner = w - 24
        let isStacked = stacked(w)
        let cw = controlsWidth()
        let textWidth = isStacked ? inner : inner - cw - 16
        var x: CGFloat = 12
        let nw = min(name.intrinsicContentSize.width.rounded(.up), textWidth)
        name.frame = CGRect(x: x, y: 12, width: nw, height: 20)
        x += nw + 6
        for b in badges {
            let s = b.intrinsicContentSize
            b.frame = CGRect(x: x, y: 12 + (20 - s.height) / 2, width: s.width, height: s.height)
            b.isHidden = x + s.width > 12 + textWidth
            x += s.width + 6
        }
        var y: CGFloat = 32
        if !detail.isHidden {
            let h = detail.height(forWidth: textWidth)
            detail.frame = CGRect(x: 12, y: y + 2, width: textWidth, height: h); y += 2 + h
        }
        if !linked.isHidden {
            let h = linked.height(forWidth: textWidth)
            linked.frame = CGRect(x: 12, y: y + 2, width: textWidth, height: h); y += 2 + h
        }
        let bh = benchmarks.height(forWidth: textWidth)
        benchmarks.frame = CGRect(x: 12, y: y + 4, width: textWidth, height: bh); y += 4 + bh
        if downloading {
            track.frame = CGRect(x: 12, y: y + 8, width: textWidth, height: 4)
            fill.frame = CGRect(x: 12, y: y + 8, width: textWidth * CGFloat(percent) / 100, height: 4)
            progress.frame = CGRect(x: 12, y: y + 16, width: textWidth, height: 16)
            y += 8 + 4 + 4 + 16
        }
        var cx: CGFloat = isStacked ? 12 : w - 12 - cw
        let cy: CGFloat = isStacked ? 12 + y - 12 + 10 : 12
        for c in controls {
            let s = c.intrinsicContentSize
            c.frame = CGRect(x: cx, y: cy + (28 - s.height) / 2, width: s.width, height: s.height)
            cx += s.width + 6
        }
        if let test, test.showsTranscript {
            let top = (isStacked ? cy + 28 : max(y, 12 + 28)) + 12
            test.transcriptFrame = CGRect(x: 12, y: top, width: inner, height: test.transcriptHeight(forWidth: inner))
        }
        test?.layoutPanel()
    }

    override func updateLayer() {
        super.updateLayer()
        divider.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
        track.backgroundColor = Themed.color(\.muted).cgColor(in: self)
        fill.backgroundColor = Themed.color(\.primary).cgColor(in: self)
    }
}

/// `TranscriptionTest` (VoiceSettingsPanel.tsx:1272-1400): "Test model" records from the microphone until Stop, sends the
/// audio to the environment without cleanup, and shows what the model heard. The microphone opens on the press and
/// closes on Stop or the X, so nothing runs while the panel rests.
@MainActor
final class TranscriptionTestView: NSObject {
    enum Phase: Equatable { case idle, starting, recording, transcribing }
    private(set) var phase: Phase = .idle { didSet { sync() } }
    private(set) var showsTranscript = false
    private var transcript: String?
    private var error: String?
    var actions: SpeechModelActions?
    var onHeightChange: (() -> Void)?

    /// Test model, or Stop while recording; a spinner while it starts or transcribes.
    let controlView = ButtonView("Test model", variant: .outline, size: .sm)
    private let panel = DSView()
    private let text = TextBlockView("", font: DSFont.ui(14), lineHeight: 22)
    private let close = ButtonView(nil, icon: .x, variant: .ghostMuted, size: .iconSm)
    private var source: DictationAudioSource?
    private var samples: [Float] = []
    private var work: Task<Void, Never>?
    var transcriptFrame: CGRect = .zero

    var superview: NSView? { panel.superview }

    override init() {
        super.init()
        controlView.iconDefinition = DictationIcons.mic
        controlView.action = { [weak self] in self?.pressed() }
        close.setAccessibilityLabel("Close model test")
        close.action = { [weak self] in self?.cancel(); self?.showsTranscript = false; self?.sync() }
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 8
        panel.layer?.borderWidth = 1
        panel.addSubview(text)
        panel.addSubview(close)
        text.setAccessibilityLabel("Test transcript")
        sync()
    }

    func addTo(_ view: NSView) { view.addSubview(controlView); view.addSubview(panel) }
    func removeFromSuperview() { controlView.removeFromSuperview(); panel.removeFromSuperview() }

    private func pressed() {
        switch phase {
        case .idle:
            showsTranscript = true
            transcript = nil
            error = nil
            start()
        case .recording: finish()
        case .starting, .transcribing: return
        }
    }

    private func start() {
        guard let actions else { return }
        let source = actions.makeSource()
        self.source = source
        samples = []
        phase = .starting
        work = Task { @MainActor [weak self] in
            do {
                try await source.start(onSamples: { [weak self] chunk in
                    guard let self, self.phase == .recording else { return }
                    self.samples += chunk.prefix(max(0, Speech.maxRecordingSamples - self.samples.count))
                }, onEnd: { [weak self] _ in self?.finish() })
                guard let self, self.source === source else { source.stop(); return }
                self.phase = .recording
            } catch {
                guard let self else { return }
                self.source = nil
                self.error = (error as? DictationAudioError) == .microphoneBlocked ? "Microphone access is required for voice input." : "Could not start voice recording."
                self.phase = .idle
            }
        }
    }

    private func finish() {
        guard phase == .recording, let transcribe = actions?.transcribe else { return }
        source?.stop()
        source = nil
        let audio = samples
        samples = []
        phase = .transcribing
        work = Task { @MainActor [weak self] in
            let result: Result<String, Error>
            do { result = .success(try await transcribe(audio)) } catch { result = .failure(error) }
            guard let self, self.phase == .transcribing else { return }
            switch result {
            case .success(let t): self.transcript = t
            case .failure(let e): self.error = Speech.failureMessage(reason: (e as? LocalizedError)?.errorDescription)
            }
            self.phase = .idle
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        source?.stop()
        source = nil
        samples = []
        if phase != .idle { phase = .idle }
    }

    private func sync() {
        controlView.isHidden = phase == .transcribing || phase == .starting
        controlView.title = phase == .recording ? "Stop" : "Test model"
        if phase == .recording { controlView.iconDefinition = nil; controlView.icon = .square } else { controlView.icon = nil; controlView.iconDefinition = DictationIcons.mic }
        let shown: String
        let muted: Bool
        switch phase {
        case .starting: (shown, muted) = ("Starting…", true)
        case .recording: (shown, muted) = ("Recording", true)
        case .transcribing: (shown, muted) = ("Transcribing…", true)
        case .idle:
            if let error { (shown, muted) = (error, false) }
            else if let transcript { (shown, muted) = (transcript.isEmpty ? "No speech recognized. Try again." : transcript, false) }
            else { (shown, muted) = ("Say a sentence. Cleanup is skipped, so you see exactly what the model heard.", true) }
        }
        text.text = shown
        text.font = DSFont.ui(muted ? 12 : 14)
        text.lineHeight = muted ? 16 : 22
        text.color = muted ? Themed.color(\.mutedForeground) : Themed.color(\.foreground)
        panel.isHidden = !showsTranscript
        onHeightChange?()
    }

    func transcriptHeight(forWidth width: CGFloat) -> CGFloat {
        max(40, 4 + 6 + text.height(forWidth: width - 12 - 4 - 32 - 12) + 6 + 4)
    }

    func layoutPanel() {
        panel.frame = transcriptFrame
        let w = transcriptFrame.width
        close.frame = CGRect(x: w - 4 - 32, y: 4, width: 32, height: 32)
        text.frame = CGRect(x: 12, y: 10, width: max(0, w - 12 - 4 - 32 - 12), height: text.height(forWidth: max(0, w - 12 - 4 - 32 - 12)))
        panel.layer?.backgroundColor = Themed.color(\.muted, 0.3).cgColor(in: panel)
        panel.layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: panel)
    }
}
