import AppKit
import DesignSystem
import T3Protocol
import WebKit

/// An EPUB reader (EpubViewer.tsx at 6347): the chapter picker between Previous and Next chapter, `Chapter N of M`
/// with the file's size and the reading size, then the chapter. The chapter is web content, so it shows in a
/// WKWebView that exists only while the view is on screen. JavaScript is off, a content rule list and a
/// Content-Security-Policy block every load that is not one of the book's own files, and the page can't navigate
/// away: a link to another chapter moves the reader, an http or https link opens in the browser.
final class EpubFileView: DSView, WKNavigationDelegate {
    nonisolated static let scheme = "cw-epub"

    private let previous = ButtonView(nil, icon: .chevronLeft, variant: .ghost, size: .iconSm)
    private let next = ButtonView(nil, icon: .chevronRight, variant: .ghost, size: .iconSm)
    private let picker = SelectView(options: [], size: .xs)
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let zoomOut = ButtonView(nil, icon: .minus, variant: .ghost, size: .iconSm)
    private let zoomIn = ButtonView(nil, icon: .plus, variant: .ghost, size: .iconSm)
    private let zoomReset = ButtonView(nil, icon: .rotateCcw, variant: .ghost, size: .iconSm)
    private let zoomLabel = LabelView("100%", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let lines = [CALayer(), CALayer()]
    private var body: NSView?
    private var web: WKWebView?
    private var handler: EpubSchemeHandler?
    private var task: Task<Void, Never>?
    private var narration: EpubNarrationView?
    private var narrationTask: Task<Void, Never>?
    private(set) var book: Epub?
    private var size = 0
    /// The reading position: the chapter and the anchor last opened in it.
    private(set) var location = Epub.Location(index: 0)
    private(set) var zoom: CGFloat = 1

    init(url: URL) {
        super.init(frame: .zero)
        for (button, label) in [(previous, "Previous chapter"), (next, "Next chapter"), (zoomOut, "Decrease reading size"),
                                (zoomIn, "Increase reading size"), (zoomReset, "Reset reading size")] {
            button.iconSize = 14
            button.setAccessibilityLabel(label)
            button.setTooltip(label)
            addSubview(button)
        }
        picker.setAccessibilityLabel("Chapter")
        picker.onChange = { [weak self] index in
            guard let self, let option = self.options[safe: index] else { return }
            self.go(option.location)
        }
        previous.action = { [weak self] in if let self, let to = self.book?.previous(self.location.index) { self.go(.init(index: to)) } }
        next.action = { [weak self] in if let self, let to = self.book?.next(self.location.index) { self.go(.init(index: to)) } }
        zoomOut.action = { [weak self] in self?.setZoom((self?.zoom ?? 1) - 0.25) }
        zoomIn.action = { [weak self] in self?.setZoom((self?.zoom ?? 1) + 0.25) }
        zoomReset.action = { [weak self] in self?.setZoom(1) }
        zoomLabel.alignment = .center
        [picker, status, zoomLabel].forEach(addSubview)
        for line in lines { line.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(line) }
        setChrome(hidden: true)
        load(url, allowLarge: false)
    }

    private func load(_ url: URL, allowLarge: Bool) {
        show(Centered(SpinnerView(size: .lg, tone: .muted), size: NSSize(width: 20, height: 20)))
        task?.cancel()
        task = Task { [weak self] in
            enum Outcome { case opened(Epub, Int), fetch(ArchiveFileView.FetchFailure), book(Epub.Failure) }
            let result = await Task.detached(priority: .userInitiated) { () -> Outcome in
                switch await ArchiveFileView.fetch(url, limit: allowLarge ? Int.max : Archive.maxBytes) {
                case .failure(let failure): return .fetch(failure)
                case .success(let data):
                    do throws(Epub.Failure) { return .opened(try Epub.open(data, allowLarge: allowLarge), data.count) } catch { return .book(error) }
                }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .opened(let book, let size): self.opened(book, size: size)
            case .fetch(let failure):
                self.show(ArchiveFileView.fetchFailure(failure, tooLarge: Epub.Failure.tooLarge.message) { [weak self] in self?.load(url, allowLarge: true) })
            case .book(let failure): self.show(Self.failure(failure.message))
            }
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    isolated deinit {
        task?.cancel()
        narrationTask?.cancel()
    }

    /// `No preview for this file` and the reason (OfficeViewer.tsx's error state).
    static func failure(_ message: String) -> NSView {
        FileFailureView(message: message, attemptedPath: nil, cwd: nil)
    }

    func opened(_ book: Epub, size: Int) {
        self.book = book
        self.size = size
        location = Epub.Location(index: book.first)
        picker.options = options.map(\.title)
        setChrome(hidden: false)
        show(nil)
        sync()
    }

    private func setChrome(hidden: Bool) {
        let paged = !hidden && ((book?.chapters.count ?? 0) > 1 || (book?.contents.count ?? 0) > 1)
        [previous, next, picker].forEach { $0.isHidden = !paged }
        [status, zoomOut, zoomIn, zoomReset, zoomLabel].forEach { $0.isHidden = hidden }
        lines[0].isHidden = !paged
        lines[1].isHidden = hidden
        needsLayout = true
    }

    private func show(_ view: NSView?) {
        body?.removeFromSuperview()
        body = view
        if let view { addSubview(view) }
        needsLayout = true
    }

    /// The open chapter's own title, which names it in the picker when the contents don't (#43747).
    private var page: (index: Int, title: String)?
    private var pageTitleTask: Task<Void, Never>?
    private var options: [Epub.Entry] { book?.options(page: page) ?? [] }

    private func loadPageTitle() {
        guard let book, page?.index != location.index, !book.contents.contains(where: { $0.location.index == location.index }) else { return }
        let index = location.index
        pageTitleTask?.cancel()
        pageTitleTask = Task { [weak self] in
            let title = await Task.detached(priority: .utility) { book.pageTitle(index) }.value
            guard !Task.isCancelled, let self, let title, self.location.index == index else { return }
            self.page = (index, title)
            self.picker.options = self.options.map(\.title)
            self.refreshChrome()
        }
    }

    /// Opens a chapter, or an anchor in it.
    func go(_ target: Epub.Location) {
        guard let book, book.chapters.indices.contains(target.index) else { return }
        location = target
        refreshChrome()
        load()
    }

    func setZoom(_ value: CGFloat) {
        zoom = min(2, max(0.5, value))
        web?.pageZoom = zoom
        refreshChrome()
    }

    private func refreshChrome() {
        guard let book else { return }
        loadPageTitle()
        let options = options
        let exact = options.firstIndex { $0.location == location }
        picker.selectedIndex = exact ?? options.firstIndex { $0.location.index == location.index }
        let ltr = !book.rtl
        previous.icon = ltr ? .chevronLeft : .chevronRight
        next.icon = ltr ? .chevronRight : .chevronLeft
        previous.isEnabled = book.previous(location.index) != nil
        next.isEnabled = book.next(location.index) != nil
        status.text = "Chapter \(location.index + 1) of \(book.chapters.count)" + (size > 0 ? " · " + ComposerFileRow.formatSize(size) : "")
        zoomLabel.text = "\(Int((zoom * 100).rounded()))%"
        zoomOut.isEnabled = zoom > 0.5
        zoomIn.isEnabled = zoom < 2
        zoomReset.isEnabled = zoom != 1
        needsLayout = true
    }

    // MARK: Web view, only while shown

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }
    override func viewDidHide() { super.viewDidHide(); sync() }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }

    private func sync() {
        let visible = window != nil && !isHiddenOrHasHiddenAncestor
        guard visible, let book else { tearDown(); return }
        refreshChrome()
        guard web == nil else { return }
        Self.rules { [weak self] rules in
            guard let self, self.web == nil, self.window != nil, !self.isHiddenOrHasHiddenAncestor else { return }
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
            if let rules { configuration.userContentController.add(rules) }
            let handler = EpubSchemeHandler(book: book)
            handler.dark = self.effectiveAppearance.isDark
            configuration.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
            let web = WKWebView(frame: .zero, configuration: configuration)
            web.navigationDelegate = self
            web.pageZoom = self.zoom
            web.allowsBackForwardNavigationGestures = false
            web.setAccessibilityLabel("\(self.book.map { $0.title(self.location.index) } ?? "")")
            self.handler = handler
            self.web = web
            self.show(web)
            self.load()
        }
    }

    private func tearDown() {
        narrationTask?.cancel()
        setNarration(nil)
        web?.navigationDelegate = nil
        web?.stopLoading()
        if body === web { show(nil) }
        web = nil
        handler = nil
    }

    static func url(_ path: String, anchor: String?) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "book"
        parts.path = "/" + path
        parts.fragment = anchor
        return parts.url
    }

    private func load() {
        guard let web, let book, let chapter = book.chapters[safe: location.index],
              let url = Self.url(chapter.path, anchor: location.anchor) else { return }
        web.setAccessibilityLabel(book.title(location.index))
        web.load(URLRequest(url: url))
        loadNarration()
    }

    /// Read aloud for a chapter with a media overlay; the SMIL parses off the main thread.
    private func loadNarration() {
        narrationTask?.cancel()
        setNarration(nil)
        guard let book, book.chapters[safe: location.index]?.narration != nil else { return }
        let index = location.index
        narrationTask = Task { [weak self] in
            let cues = await Task.detached(priority: .utility) { book.narration(index) }.value
            guard !Task.isCancelled, let self, !cues.isEmpty, self.web != nil, self.location.index == index else { return }
            self.setNarration(EpubNarrationView(book: book, cues: cues) { [weak self] anchor in
                self?.web?.callAsyncJavaScript(EpubNarrationView.markScript, arguments: ["anchor": anchor ?? NSNull()], in: nil, in: .defaultClient)
            })
        }
    }

    private func setNarration(_ view: EpubNarrationView?) {
        narration?.stop()
        narration?.removeFromSuperview()
        narration = view
        if let view { addSubview(view) }
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let handler, handler.dark != effectiveAppearance.isDark else { return }
        handler.dark = effectiveAppearance.isDark
        load()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard webView === web, let url = action.request.url, let book else { decisionHandler(.cancel); return }
        let current = book.chapters[safe: location.index]?.path
        if url.scheme == Self.scheme {
            let path = EpubSchemeHandler.path(url)
            // Our own load of the current chapter, or a jump within it.
            if action.navigationType != .linkActivated, action.targetFrame?.isMainFrame == true, path == current {
                decisionHandler(.allow); return
            }
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, let path, let index = book.chapters.firstIndex(where: { $0.path == path }) {
                go(Epub.Location(index: index, anchor: url.fragment.flatMap { $0.isEmpty ? nil : ($0.removingPercentEncoding ?? $0) }))
            }
            return
        }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, SafeExternalURL.isSafe(url) { NSWorkspace.shared.open(url) }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        let w = bounds.width
        if !picker.isHidden {
            // `min-h-10 px-3 gap-2`: Previous, the picker filling the row, Next.
            previous.frame = NSRect(x: 12, y: 6, width: 28, height: 28)
            next.frame = NSRect(x: w - 40, y: 6, width: 28, height: 28)
            picker.frame = NSRect(x: 48, y: 8, width: max(0, w - 96), height: 24)
            lines[0].frame = CGRect(x: 0, y: 39, width: w, height: 1)
            y = 40
        }
        if !status.isHidden {
            var x = w - 12
            for button in [zoomReset, zoomIn] { x -= 28; button.frame = NSRect(x: x, y: y + 6, width: 28, height: 28); x -= 4 }
            x -= 40; zoomLabel.frame = NSRect(x: x, y: y + 12, width: 40, height: 16); x -= 4
            x -= 28; zoomOut.frame = NSRect(x: x, y: y + 6, width: 28, height: 28)
            status.frame = NSRect(x: 12, y: y + 12, width: max(0, x - 16), height: 16)
            lines[1].frame = CGRect(x: 0, y: y + 39, width: w, height: 1)
            y += 40
        }
        if let narration {
            narration.frame = NSRect(x: 0, y: y, width: w, height: 44)
            y += 44
        }
        body?.frame = NSRect(x: 0, y: y, width: w, height: max(0, bounds.height - y))
    }

    override func updateLayer() {
        super.updateLayer()
        for line in lines { line.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self) }
    }

    // MARK: Content rules

    /// Blocks every load but the book's own scheme. Compiled once per run.
    @MainActor private static var compiled: WKContentRuleList?
    @MainActor private static var waiting: [(WKContentRuleList?) -> Void]?
    nonisolated static let ruleSource = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^cw-epub:"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#

    static func rules(_ done: @escaping @MainActor (WKContentRuleList?) -> Void) {
        if let compiled { done(compiled); return }
        if waiting != nil { waiting?.append(done); return }
        waiting = [done]
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "cw-epub-book-only", encodedContentRuleList: ruleSource) { list, _ in
            MainActor.assumeIsolated {
                compiled = list
                let callbacks = waiting ?? []
                waiting = nil
                callbacks.forEach { $0(list) }
            }
        }
    }
}

/// Serves a book's files to its chapter page, and nothing else.
final class EpubSchemeHandler: NSObject, WKURLSchemeHandler {
    let book: Epub
    var dark = false
    /// T3's chapter policy (epubSource.ts at 6347), with the book's own scheme in place of blob URLs.
    nonisolated static let policy = "default-src 'none'; img-src cw-epub: data:; font-src cw-epub: data:; media-src cw-epub: data:; style-src cw-epub: 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    init(book: Epub) { self.book = book }

    /// The book path a `cw-epub://book/...` URL names, or nil when it is not one.
    nonisolated static func path(_ url: URL) -> String? {
        guard url.scheme == EpubFileView.scheme, url.host == "book" else { return nil }
        return Archive.safePath(String(url.path.drop { $0 == "/" }))
    }

    /// Requests WebKit stopped while their file was still being read; they must get no reply.
    private var stopped = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let path = Self.path(url) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let book = book, dark = dark, id = ObjectIdentifier(task)
        // Inflating, parsing and rewriting a chapter (up to 8 MB) runs off the main thread.
        Task { [weak self] in
            let reply = await Task.detached(priority: .userInitiated) { Self.reply(book: book, path: path, dark: dark) }.value
            guard let self else { return }
            if self.stopped.remove(id) != nil { return }
            guard let (data, mime) = reply else { task.didFailWithError(URLError(.cannotDecodeContentData)); return }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": mime, "Content-Security-Policy": Self.policy, "Content-Length": "\(data.count)"])!
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    /// A book file as the page gets it, with its Content-Type, or nil when it can't be served.
    nonisolated static func reply(book: Epub, path: String, dark: Bool) -> (Data, String)? {
        guard var data = try? book.resource(path) else { return nil }
        var mime = book.chapters.first { $0.path == path }?.mime ?? Epub.mime(path)
        if mime == "application/ttml+xml" {
            // `captions` (6360 epubPreview.ts:765-792): TTML and DFXP captions reach WebKit's track as WebVTT, at most 1 MB.
            guard data.count <= 1024 * 1024, let root = try? XNode.parse(data), case let vtt = EpubMedia.ttmlCaptions(root), !vtt.isEmpty else {
                return nil
            }
            data = Data(vtt.utf8)
            mime = "text/vtt"
        }
        if mime == "application/xhtml+xml" { data = Epub.rewriteChapter(data) }
        if Epub.xhtmlTypes.contains(mime) { data = prepare(data, dark: dark) }
        return (data, mime)
    }

    /// T3's page style after `<head>`: no animation or transition, and a dark color scheme for a chapter without
    /// its own styles in a dark theme.
    nonisolated static func prepare(_ data: Data, dark: Bool) -> Data {
        guard var page = String(data: data, encoding: .utf8) else { return data }
        let styled = page.range(of: "<style", options: .caseInsensitive) != nil || page.range(of: "stylesheet", options: .caseInsensitive) != nil
        // The narration outline is epubSource.ts's; only a chapter with narration ever gets the class.
        let css = "*,*::before,*::after{animation:none!important;transition:none!important;scroll-behavior:auto!important}:root{color-scheme:\(dark && !styled ? "dark" : "light")}"
            + ".t3-epub-narration-active{outline:2px solid #3195ac!important;outline-offset:2px}"
        let style = "<style>\(css)</style>"
        if let head = page.range(of: #"<head(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            page.insert(contentsOf: style, at: head.upperBound)
        }
        return Data(page.utf8)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
