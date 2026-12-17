import AppKit
import DesignSystem
import ImageIO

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

    init(text: String, sizeBytes: Int) {
        self.sizeBytes = sizeBytes
        super.init(frame: .zero)
        status.lineHeight = 16
        for l in [statusBorder] { l.actions = ["frame": NSNull(), "hidden": NSNull()]; layer?.addSublayer(l) }
        scroll.documentView = document
        scroll.useT3Scrollbars(.overlay)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        [scroll, status, notice].forEach(addSubview)
        [empty, more].forEach { $0.isHidden = true; document.addSubview($0) }
        more.action = { [weak self] in self?.showMore() }
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Notebook, Notebook.Failure> in
                do throws(Notebook.Failure) { return .success(try Notebook.open(Data(text.utf8))) } catch { return .failure(error) }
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
            view.document = MarkdownDocument(parsing: cell.source, math: ClientSettingsStore.shared.current.bool("mathRenderingEnabled")).inert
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

    private func outputHeight(_ view: NSView, width: CGFloat) -> CGFloat {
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
            view.frame = NSRect(x: 17, y: y + 1 + 16, width: max(0, w - 34), height: h - 32)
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
