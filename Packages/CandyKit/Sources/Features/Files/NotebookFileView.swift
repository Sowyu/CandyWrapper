import AppKit
import DesignSystem
import ImageIO
import WebKit

/// A Jupyter notebook drawn natively (NotebookPreview.tsx at 6347): the cell count, language and size, the
/// "saved outputs only" notice, then each cell in a bordered section, 20 at a time. The file parses off the main
/// thread; Markdown cells are inert and nothing in the notebook runs or loads.
final class NotebookFileView: DSView {
    private let status = LabelView("", font: DSFont.ui(12), color: Themed.color(\.mutedForeground))
    private let statusBorder = CALayer()
    private let notice = FileNoticeView("Saved outputs only. Code is never executed.")
    let scroll = NSScrollView()
    private let document = FlippedFileView()
    private let empty = LabelView("This notebook is empty.", font: DSFont.ui(14), color: Themed.color(\.mutedForeground))
    private let more = ButtonView("", variant: .outline, size: .sm)
    private var notebook: Notebook?
    private var cells: [NotebookCellView] = []
    private var failure: FileFailureView?
    private var task: Task<Void, Never>?
    private let sizeBytes: Int

    init(text: String, sizeBytes: Int, allowLarge: Bool = false) {
        self.sizeBytes = sizeBytes
        super.init(frame: .zero)
        status.lineHeight = 16
        for l in [statusBorder] { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        scroll.documentView = document
        scroll.useT3Scrollbars(.overlay)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(mountVisibleOutputs), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        [scroll, status, notice].forEach(addSubview)
        [empty, more].forEach { $0.isHidden = true; document.addSubview($0) }
        more.action = { [weak self] in self?.showMore() }
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Notebook, Notebook.Failure> in
                do throws(Notebook.Failure) { return .success(try Notebook.open(Data(text.utf8), allowLarge: allowLarge)) } catch { return .failure(error) }
            }.value
            guard !Task.isCancelled, let self else { return }
            switch result {
            case .success(let notebook): self.show(notebook)
            case .failure(let error):
                let view = FileFailureView(message: error.message, attemptedPath: nil, cwd: nil)
                self.failure = view
                self.subviews.forEach { $0.isHidden = true }
                self.statusBorder.isHidden = true
                self.addSubview(view)
                self.needsLayout = true
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    private func show(_ notebook: Notebook) {
        self.notebook = notebook
        let count = notebook.cells.count
        status.text = "\(count.formatted()) \(count == 1 ? "cell" : "cells") · \(notebook.language)"
            + " · \(sizeBytes == 0 ? "0 bytes" : ComposerFileRow.formatSize(sizeBytes))"
        empty.isHidden = count > 0
        showMore()
    }

    private func showMore() {
        guard let notebook else { return }
        let start = cells.count
        for i in start..<min(notebook.cells.count, start + 20) {
            let view = NotebookCellView(notebook.cells[i], number: i + 1, language: notebook.language)
            cells.append(view)
            document.addSubview(view, positioned: .below, relativeTo: more)
        }
        let remaining = notebook.cells.count - cells.count
        more.isHidden = remaining <= 0
        more.title = "Show more cells (\(remaining.formatted()) remaining)"
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        if let failure { failure.frame = bounds; return }
        status.frame = NSRect(x: 12, y: 8, width: max(0, w - 24), height: 16)
        statusBorder.frame = CGRect(x: 0, y: 31, width: w, height: 1)
        let top = 32 + notice.height(forWidth: w)
        notice.frame = NSRect(x: 0, y: 32, width: w, height: top - 32)
        scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
        // `mx-auto max-w-4xl space-y-5 px-5 py-6`.
        let width = min(896, w)
        let x = (w - width) / 2 + 20, inner = max(0, width - 40)
        var y: CGFloat = 24
        for cell in cells {
            let h = cell.height(forWidth: inner)
            cell.frame = NSRect(x: x, y: y, width: inner, height: h)
            y += h + 20
        }
        if !empty.isHidden { empty.frame = NSRect(x: x, y: y, width: inner, height: 20); y += 40 }
        if !more.isHidden {
            let size = more.intrinsicContentSize
            more.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            y += size.height + 20
        }
        document.frame = NSRect(x: 0, y: 0, width: w, height: max(scroll.frame.height, y + 4))
        mountVisibleOutputs()
    }

    /// HTML outputs get their frame once they come within 800 px of the viewport, as T3 mounts them on sight.
    @objc private func mountVisibleOutputs() {
        let near = document.visibleRect.insetBy(dx: 0, dy: -800)
        for cell in cells where cell.frame.intersects(near) {
            for output in cell.htmlOutputs where output.convert(output.bounds, to: document).intersects(near) { output.wanted = true }
        }
    }

    override func updateLayer() {
        super.updateLayer()
        statusBorder.backgroundColor = Themed.color(\.border, 0.6).cgColor(in: self)
    }
}

/// One cell: a `rounded-md border border-border/60` section with a muted header bar, the source and its outputs.
final class NotebookCellView: DSView {
    private let header: LabelView
    private let headerBar = CALayer()
    private let headerLine = CALayer()
    private var markdown: MarkdownView?
    private var source: CodeFileView?
    private let sourceLines: Int
    /// Each output and the `border-t` line above it.
    private var outputs: [(view: NSView, border: CALayer)] = []
    private var imageTasks: [Task<Void, Never>] = []

    init(_ cell: Notebook.Cell, number: Int, language: String) {
        header = LabelView("\(cell.kind == .code ? language : cell.kind.rawValue) · \(number)", font: DSFont.ui(12),
                           color: Themed.color(\.mutedForeground))
        sourceLines = cell.source.split(separator: "\n", omittingEmptySubsequences: false).count
        super.init(frame: .zero)
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        header.lineHeight = 16
        for l in [headerBar, headerLine] { l.actions = ["frame": NSNull()]; layer?.addSublayer(l) }
        addSubview(header)
        if cell.kind == .markdown {
            let view = MarkdownView()
            view.diagramsEnabled = false
            // `parseRawHtml={false}` (6360 NotebookPreview.tsx:187).
            view.document = MarkdownDocument(parsing: cell.source, escapesHTML: true, math: ClientSettingsStore.shared.current.bool("mathRenderingEnabled")).inert
            markdown = view
            addSubview(view)
        } else if !cell.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let code = CodeFileView()
            code.wrap = true
            code.setText(cell.source, path: Self.fileName(cell.kind, language))
            code.isEditable = false
            source = code
            addSubview(code)
        }
        for output in cell.outputs {
            let border = CALayer()
            border.actions = ["frame": NSNull()]
            layer?.addSublayer(border)
            switch output {
            case .text(let text):
                let view = NotebookOutputText(text)
                addSubview(view)
                outputs.append((view, border))
            case .html(let html):
                let view = NotebookHTMLOutput(html, name: "Cell \(number) HTML output")
                view.onHeight = { [weak self] in
                    var up = self?.superview
                    while let next = up, !(next is NotebookFileView) { up = next.superview }
                    up?.needsLayout = true
                }
                addSubview(view)
                outputs.append((view, border))
            case .image(let data):
                let view = NSImageView()
                view.imageScaling = .scaleProportionallyDown
                view.imageAlignment = .alignTopLeft
                view.setAccessibilityLabel("Cell \(number) output")
                addSubview(view)
                outputs.append((view, border))
                imageTasks.append(Task { [weak view] in
                    let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                        return CGImageSourceCreateImageAtIndex(source, 0, nil)
                    }.value
                    guard !Task.isCancelled, let view, let image else { return }
                    view.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                    var up = view.superview
                    while let next = up, !(next is NotebookFileView) { up = next.superview }
                    up?.needsLayout = true
                })
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { imageTasks.forEach { $0.cancel() } }

    /// `notebookCellFileName`: the name whose extension picks the highlighting.
    static func fileName(_ kind: Notebook.CellKind, _ language: String) -> String {
        guard kind == .code else { return "cell.txt" }
        let lower = language.lowercased()
        if lower.hasPrefix("c++") { return "cell.cpp" }
        return "cell." + (["c#": "cs", "f#": "fs"][lower] ?? lower)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = 28
        if let markdown { h += markdown.height(forWidth: max(0, width - 32)) + 24 }
        if source != nil { h += sourceHeight(width) }
        for (view, _) in outputs { h += 1 + outputHeight(view, width: width) }
        return h + 2
    }

    /// `NotebookSource`: the wrapped editor's height, at most 360; before layout, T3's estimate from the line count.
    private func sourceHeight(_ width: CGFloat) -> CGFloat {
        guard let source, width > 2 else { return min(360, CGFloat(sourceLines) * CodeFileView.lineHeight + 16) }
        if source.frame.width != width - 2 {
            source.frame.size.width = width - 2
            source.layoutSubtreeIfNeeded()
        }
        guard let layout = source.textView.textLayoutManager else { return min(360, CGFloat(sourceLines) * CodeFileView.lineHeight + 16) }
        layout.ensureLayout(for: layout.documentRange)
        return min(360, ceil(layout.usageBoundsForTextContainer.height) + 16)
    }

    var htmlOutputs: [NotebookHTMLOutput] { outputs.compactMap { $0.view as? NotebookHTMLOutput } }

    private func outputHeight(_ view: NSView, width: CGFloat) -> CGFloat {
        if let html = view as? NotebookHTMLOutput { return html.height }
        if let text = view as? NotebookOutputText { return text.height(forWidth: max(0, width - 2 - 32)) + 32 }
        // `max-h-96 max-w-full p-4 object-contain`, padding inside the 384.
        guard let image = (view as? NSImageView)?.image else { return 32 }
        let maxW = max(0, width - 2 - 32), maxH: CGFloat = 384 - 32
        let scale = min(1, maxW / max(1, image.size.width), maxH / max(1, image.size.height))
        return image.size.height * scale + 32
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        headerBar.frame = CGRect(x: 0, y: 0, width: w, height: 28)
        headerLine.frame = CGRect(x: 0, y: 27, width: w, height: 1)
        header.frame = NSRect(x: 12, y: 6, width: max(0, w - 24), height: 16)
        var y: CGFloat = 28
        if let markdown {
            let h = markdown.height(forWidth: max(0, w - 32))
            markdown.frame = NSRect(x: 16, y: y + 12, width: max(0, w - 32), height: h)
            y += h + 24
        }
        if let source {
            let sh = sourceHeight(w)
            source.frame = NSRect(x: 1, y: y, width: max(0, w - 2), height: sh)
            y += sh
        }
        for (view, border) in outputs {
            border.frame = CGRect(x: 0, y: y, width: w, height: 1)
            let h = outputHeight(view, width: w)
            // The HTML frame is `block w-full`; its body has the 16 px padding.
            view.frame = view is NotebookHTMLOutput ? NSRect(x: 1, y: y + 1, width: max(0, w - 2), height: h)
                : NSRect(x: 17, y: y + 1 + 16, width: max(0, w - 34), height: h - 32)
            y += 1 + h
        }
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
        // The header's `border-b` and each output's `border-t` share one color.
        headerBar.backgroundColor = Themed.color(\.muted, 0.3).cgColor(in: self)
        headerBar.borderColor = nil
        let line = Themed.color(\.border, 0.6).cgColor(in: self)
        for (_, border) in outputs { border.backgroundColor = line }
        headerLine.backgroundColor = line
    }
}

/// A text output: `pre p-4 text-xs whitespace-pre-wrap break-words`, selectable.
// ponytail: each output lays out its text on the main thread when shown (at most 256,000 characters, 20 cells a
// page); lay out off the main thread if a notebook with huge logs stalls.
final class NotebookOutputText: NSTextView {
    private var measured: (width: CGFloat, height: CGFloat)?

    init(_ text: String) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 16
        style.maximumLineHeight = 16
        style.lineBreakMode = .byCharWrapping
        storage.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: DSFont.mono(12), .foregroundColor: Themed.color(\.foreground), .paragraphStyle: style,
        ]))
    }
    required init?(coder: NSCoder) { fatalError() }
    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) { super.init(frame: frameRect, textContainer: container) }

    func height(forWidth width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        guard let container = textContainer, let layout = layoutManager else { return 0 }
        container.size = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let h = ceil(layout.usedRect(for: container).height)
        measured = (width, h)
        return h
    }
}

/// A `text/html` output in its sandboxed frame (`DocumentPages` with `output`, 6360 DocumentPages.tsx): T3's sanitized
/// HTML on the app's colors, JavaScript off and a policy that loads nothing but data URL images. The web view exists
/// while the output is wanted and on screen; until it reports its height the output holds T3's 80 px estimate.
final class NotebookHTMLOutput: DSView, WKNavigationDelegate {
    private let html: String
    private var clean: String?
    private var cleaning: Task<Void, Never>?
    private let name: String
    private var web: NotebookHTMLWebView?
    private var measuredWidth: CGFloat = 0
    private(set) var height: CGFloat = 80
    var onHeight: (() -> Void)?
    /// Set once the output nears the viewport; it then keeps a frame whenever it is on screen.
    var wanted = false { didSet { if wanted != oldValue { sync() } } }

    init(_ html: String, name: String) {
        self.html = html
        self.name = name
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sync() }
    override func viewDidHide() { super.viewDidHide(); sync() }
    override func viewDidUnhide() { super.viewDidUnhide(); sync() }

    private func sync() {
        guard wanted, window != nil, !isHiddenOrHasHiddenAncestor else { tearDown(); return }
        guard web == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = NotebookHTMLWebView(frame: bounds, configuration: configuration)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        web.autoresizingMask = [.width, .height]
        web.setAccessibilityLabel(name)
        addSubview(web)
        self.web = web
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
        guard let web else { return }
        // The output is sanitized once, off the main thread; appearance changes only rewrap it.
        guard let clean else {
            guard cleaning == nil else { return }
            let html = html
            cleaning = Task { [weak self] in
                let clean = await Task.detached(priority: .userInitiated) { DocumentHTML.sanitize(html) }.value
                guard let self else { return }
                self.clean = clean
                self.cleaning = nil
                self.load()
            }
            return
        }
        var colors: [String] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = [Themed.color(\.background), Themed.color(\.foreground), Themed.color(\.card), Themed.color(\.border)].map(Self.css)
        }
        web.loadHTMLString(DocumentHTML.page(sanitized: clean, colors: colors, dark: effectiveAppearance.isDark, output: true), baseURL: nil)
    }

    static func css(_ color: NSColor) -> String {
        let s = color.usingColorSpace(.sRGB) ?? color
        func v(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return "rgb(\(v(s.redComponent)) \(v(s.greenComponent)) \(v(s.blueComponent)) / \(String(format: "%.3f", s.alphaComponent)))"
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        load()
    }

    override func layout() {
        super.layout()
        // The body reflows at a new width, so its height is measured again.
        if web != nil, bounds.width != measuredWidth { measure() }
    }

    /// The body's height plus a classic horizontal scrollbar's, which belongs to the frame outside the body (#53178).
    private func measure() {
        guard let web else { return }
        measuredWidth = bounds.width
        let script = "Math.ceil(document.body.getBoundingClientRect().height) + Math.max(0, innerHeight - document.documentElement.clientHeight)"
        web.evaluateJavaScript(script) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, let number = value as? NSNumber else { return }
                let h = number.doubleValue
                // An untrusted page reports this number: only a finite, sane height is taken.
                guard h.isFinite, h > 0, h < 1_000_000, CGFloat(h) != self.height else { return }
                self.height = CGFloat(h)
                self.onHeight?()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web else { return }
        measure()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Only our own page: the sanitized HTML has no links, and nothing else may navigate the frame.
        decisionHandler(webView === web && action.navigationType == .other && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }
}

/// A vertical wheel scrolls the notebook; a sideways one scrolls a wide table inside the frame.
final class NotebookHTMLWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}
