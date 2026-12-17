import AppKit
import DesignSystem
import WebKit

/// A thread with room for the document parsers' recursion: the XML may nest 100 levels, and in a Debug build
/// `Odf.Renderer.html` needs more than the 512 KB a background thread or a task gets.
enum ParseThread {
    static let stackSize = 16 * 1024 * 1024

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { (done: CheckedContinuation<T, Never>) in
            let thread = Thread { done.resume(returning: work()) }
            thread.stackSize = stackSize
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}

/// A document preview read by our own parsers (OfficeViewer.tsx:288-374 and DocumentPages.tsx at 6360): Previous,
/// "Page 2 of 3" or "Slide 2 of 3" and Next when there is more than one page, the notice, the details line with the
/// reading size buttons, then the page's sanitized HTML in a frame with JavaScript off that loads nothing but data
/// URL images. The download and the parse run off the main thread; the web view exists only while the view is shown.
final class DocumentPagesView: DSView, WKNavigationDelegate {
    /// The file's bytes, whether Load anyway lifted the size limits, and the password the person typed, if any.
    typealias Parse = @Sendable (Data, Bool, String?) -> Result<DocumentPages, ParseFailure>
    struct ParseFailure: Error {
        let message: String
        /// Set when the file needs a password: false when none was given, true when the given one was wrong.
        var passwordIncorrect: Bool?
    }

    private let previous = ButtonView(nil, icon: .chevronLeft, variant: .ghost, size: .iconXs)
    private let next = ButtonView(nil, icon: .chevronRight, variant: .ghost, size: .iconXs)
    private let position = LabelView("", font: DSFont.ui(12))
    private let notice = FileNoticeView("Text and images. Layout and embedded objects may differ from the original.")
    private let details = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let smaller = ButtonView(nil, icon: .minus, variant: .ghost, size: .iconXs)
    private let larger = ButtonView(nil, icon: .plus, variant: .ghost, size: .iconXs)
    private let reset = ButtonView(nil, icon: .rotateCcw, variant: .ghost, size: .iconXs)
    private let zoomLabel = LabelView("100%", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let lines = [CALayer(), CALayer()]
    private var web: WKWebView?
    private var overlay: NSView?
    private let name: String
    private let limit: Int
    private let parse: Parse
    private var task: Task<Void, Never>?
    private(set) var document: DocumentPages?
    private(set) var page = 0
    private(set) var zoom = 1.0
    private var sizeBytes = 0

    init(url: URL, name: String, limit: Int, parse: @escaping Parse) {
        self.name = name
        self.limit = limit
        self.parse = parse
        super.init(frame: .zero)
        for l in lines { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        [position, details, zoomLabel].forEach { $0.lineHeight = 16 }
        position.alignment = .center
        zoomLabel.alignment = .center
        reset.isEnabled = false
        previous.action = { [weak self] in self.map { $0.select($0.page - 1) } }
        next.action = { [weak self] in self.map { $0.select($0.page + 1) } }
        for (button, label) in [(smaller, "Decrease reading size"), (larger, "Increase reading size"), (reset, "Reset reading size")] {
            button.setTooltip(label)
            button.setAccessibilityLabel(label)
        }
        smaller.action = { [weak self] in self.map { $0.setZoom(max(0.5, $0.zoom - 0.25)) } }
        larger.action = { [weak self] in self.map { $0.setZoom(min(2, $0.zoom + 0.25)) } }
        reset.action = { [weak self] in self?.setZoom(1) }
        [previous, next, position, notice, details, smaller, larger, reset, zoomLabel].forEach { $0.isHidden = true; addSubview($0) }
        lines.forEach { $0.isHidden = true }
        load(url, allowLarge: false)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    private enum Outcome: @unchecked Sendable {
        case opened(DocumentPages, Int), fetch(ArchiveFileView.FetchFailure), failed(String)
        /// The file needs a password; its bytes wait here while the prompt is open (`previewUnlock`).
        case locked(Data, incorrect: Bool)
    }

    private func load(_ url: URL, allowLarge: Bool) {
        show(overlay: Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        task?.cancel()
        let limit = allowLarge ? Int.max : limit, parse = parse
        run(url: url, allowLarge: allowLarge) {
            switch await ArchiveFileView.fetch(url, limit: limit) {
            case .failure(let failure): .fetch(failure)
            case .success(let data): await ParseThread.run { Self.outcome(parse, data, allowLarge: allowLarge, password: nil) }
            }
        }
    }

    private nonisolated static func outcome(_ parse: Parse, _ data: Data, allowLarge: Bool, password: String?) -> Outcome {
        switch parse(data, allowLarge, password) {
        case .success(var document):
            // Up to 16 MB of markup: sanitize it here, off the main thread and once, not on each zoom step.
            document.pages = document.pages.map { ($0.title, DocumentHTML.sanitize($0.html)) }
            return .opened(document, data.count)
        case .failure(let failure):
            if let incorrect = failure.passwordIncorrect { return .locked(data, incorrect: incorrect) }
            return .failed(failure.message)
        }
    }

    private func run(url: URL, allowLarge: Bool, _ work: @escaping @Sendable () async -> Outcome) {
        task?.cancel()
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated, operation: work).value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .fetch(let failure):
                self.show(overlay: ArchiveFileView.fetchFailure(failure, tooLarge: "This file is too large to preview.") { [weak self] in
                    self?.load(url, allowLarge: true)
                })
            case .failed(let message):
                self.show(overlay: FileFailureView(message: message, attemptedPath: nil, cwd: nil))
            case .opened(let document, let size):
                self.show(document, sizeBytes: size)
            case .locked(let data, let incorrect):
                let prompt = FilePasswordPromptView(incorrect: incorrect)
                let parse = self.parse
                prompt.onSubmit = { [weak self] password in
                    self?.run(url: url, allowLarge: allowLarge) {
                        await ParseThread.run { Self.outcome(parse, data, allowLarge: allowLarge, password: password) }
                    }
                }
                self.show(overlay: prompt)
            }
        }
    }

    func show(_ document: DocumentPages, sizeBytes: Int) {
        self.document = document
        self.sizeBytes = sizeBytes
        show(overlay: nil)
        let paged = document.pages.count > 1
        [previous, next, position].forEach { $0.isHidden = !paged }
        lines[0].isHidden = !paged
        lines[1].isHidden = false
        [notice, details, smaller, larger, reset, zoomLabel].forEach { $0.isHidden = false }
        let noun = document.navigation == .slide ? "slide" : "page"
        for (button, label) in [(previous, "Previous \(noun)"), (next, "Next \(noun)")] {
            button.setTooltip(label)
            button.setAccessibilityLabel(label)
        }
        let count = document.pages.count
        details.text = "\(count.formatted()) \(count == 1 ? noun : noun + "s") · "
            + (sizeBytes == 0 ? "0 bytes" : ComposerFileRow.formatSize(sizeBytes))
        select(0)
    }

    func select(_ index: Int) {
        guard let document, document.pages.indices.contains(index) else { return }
        page = index
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < document.pages.count
        position.text = "\(document.navigation == .slide ? "Slide" : "Page") \(index + 1) of \(document.pages.count)"
        load()
    }

    private func setZoom(_ value: Double) {
        zoom = value
        smaller.isEnabled = zoom > 0.5
        larger.isEnabled = zoom < 2
        reset.isEnabled = zoom != 1
        zoomLabel.text = "\(Int((zoom * 100).rounded()))%"
        load()
    }

    private func show(overlay view: NSView?) {
        overlay?.removeFromSuperview()
        overlay = view
        if let view {
            subviews.filter { $0 !== view }.forEach { $0.isHidden = true }
            lines.forEach { $0.isHidden = true }
            tearDown()
            addSubview(view)
        }
        needsLayout = true
    }

    /// The page T3 builds for the frame (`DocumentPages` srcDoc), on the app's colors.
    func pageSource() -> String? {
        guard let document, document.pages.indices.contains(page) else { return nil }
        var colors: [String] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = [Themed.color(\.background), Themed.color(\.foreground), Themed.color(\.card), Themed.color(\.border)]
                .map(NotebookHTMLOutput.css)
        }
        return DocumentHTML.page(sanitized: document.pages[page].html, colors: colors, dark: effectiveAppearance.isDark, output: false, zoom: zoom)
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }
    override func viewDidHide() { super.viewDidHide(); sync() }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); load() }

    private func sync() {
        guard document != nil, overlay == nil, window != nil, !isHiddenOrHasHiddenAncestor else { tearDown(); return }
        guard web == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        addSubview(web)
        self.web = web
        needsLayout = true
        load()
    }

    private func tearDown() {
        guard let web else { return }
        web.navigationDelegate = nil
        web.stopLoading()
        web.removeFromSuperview()
        self.web = nil
    }

    private func load() {
        guard let web else { sync(); return }
        guard let document, let source = pageSource() else { return }
        web.setAccessibilityLabel("\(name): \(document.pages[page].title ?? "Page \(page + 1)")")
        web.loadHTMLString(source, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Only our own page: the sanitized HTML has no links, and nothing else may navigate the frame.
        decisionHandler(webView === web && action.navigationType == .other && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        if let overlay { overlay.frame = bounds; return }
        var y: CGFloat = 0
        if !position.isHidden {
            // `flex h-10 items-center gap-2 border-b px-3`: Previous, the position (`flex-1 text-center`), Next.
            previous.frame = NSRect(x: 12, y: 8, width: 24, height: 24)
            next.frame = NSRect(x: max(44, w - 36), y: 8, width: 24, height: 24)
            position.frame = NSRect(x: 44, y: 12, width: max(0, w - 88), height: 16)
            lines[0].frame = CGRect(x: 0, y: 39, width: w, height: 1)
            y = 40
        }
        let noticeHeight = notice.isHidden ? 0 : notice.height(forWidth: w)
        notice.frame = NSRect(x: 0, y: y, width: w, height: noticeHeight)
        y += noticeHeight
        if !details.isHidden {
            // `flex min-h-10 items-center gap-1 border-b px-3 py-1`: the details (`flex-1`), -, the size, +, reset.
            var x = w - 12 - 24
            reset.frame = NSRect(x: x, y: y + 8, width: 24, height: 24)
            x -= 4 + 24
            larger.frame = NSRect(x: x, y: y + 8, width: 24, height: 24)
            x -= 4 + 40
            zoomLabel.frame = NSRect(x: x, y: y + 12, width: 40, height: 16)
            x -= 4 + 24
            smaller.frame = NSRect(x: x, y: y + 8, width: 24, height: 24)
            details.frame = NSRect(x: 12, y: y + 12, width: max(0, x - 4 - 12), height: 16)
            lines[1].frame = CGRect(x: 0, y: y + 39, width: w, height: 1)
            y += 40
        }
        web?.frame = NSRect(x: 0, y: y, width: w, height: max(0, bounds.height - y))
    }

    override func updateLayer() {
        super.updateLayer()
        for l in lines { l.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self) }
    }
}
