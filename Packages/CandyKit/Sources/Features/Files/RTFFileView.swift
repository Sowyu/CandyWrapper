import AppKit
import DesignSystem

/// An RTF file as a document page (OfficeViewer.tsx and DocumentPages.tsx at 6347): the notice, then the text on a
/// `card` sheet at most 860pt wide with 32pt padding. AppKit's RTF reader parses it off the main thread; it loads no
/// linked files or remote content, and the text is read-only.
// ponytail: no zoom bar; T3's toolbar zooms the page 50-200%. Add it if people read long RTF files here.
final class RTFFileView: DSView {
    private let notice = FileNoticeView("Text and images. Layout and embedded objects may differ from the original.")
    private let scroll = NSScrollView()
    private let document = FlippedFileView()
    private let page = CALayer()
    private let text = NSTextView()
    private var failure: FileFailureView?
    private var task: Task<Void, Never>?

    /// Carries the parsed text back to the main actor; the detached task drops its reference once it returns.
    private struct Parsed: @unchecked Sendable { let text: NSAttributedString? }

    /// `officePreviewMaxBytes("rtf")`.
    nonisolated static let maxBytes = 8 * 1024 * 1024

    init(source: String, allowLarge: Bool = false) {
        let limit = allowLarge ? Int.max : Self.maxBytes
        super.init(frame: .zero)
        page.actions = ["frame": NSNull()]
        document.wantsLayer = true
        document.layer?.addSublayer(page)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        document.addSubview(text)
        scroll.documentView = document
        scroll.useT3Scrollbars(.overlay)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        [scroll, notice].forEach(addSubview)
        task = Task { [weak self] in
            let parsed = await Task.detached(priority: .userInitiated) { () -> Parsed in
                guard source.utf8.count <= limit, let data = source.data(using: .utf8) else { return Parsed(text: nil) }
                return Parsed(text: Self.parse(data))
            }.value.text
            guard !Task.isCancelled, let self else { return }
            guard let parsed else {
                let view = FileFailureView(message: source.utf8.count > limit ? "This file is too large to preview." : "Could not parse this file.",
                                           attemptedPath: nil, cwd: nil)
                self.failure = view
                self.subviews.forEach { $0.isHidden = true }
                self.addSubview(view)
                self.needsLayout = true
                return
            }
            self.text.textStorage?.setAttributedString(parsed)
            self.needsLayout = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    /// The RTF's text as T3 draws it: the page's own font, size and color, keeping only bold, italic, underline,
    /// strike and super/subscript (extendedDocumentPreview.ts:974-977, 1197-1207 at 6347). Tabs and runs of spaces stay.
    nonisolated static func parse(_ data: Data) -> NSAttributedString? {
        // `openRtf` refuses a file that doesn't open with `{\rtf`.
        guard data.starts(with: Data(#"{\rtf"#.utf8)) else { return nil }
        guard let parsed = try? NSMutableAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                          documentAttributes: nil) else { return nil }
        let whole = NSRange(location: 0, length: parsed.length)
        let base = NSFont.systemFont(ofSize: 15)
        let line = NSMutableParagraphStyle()
        line.minimumLineHeight = 24
        line.maximumLineHeight = 24
        parsed.removeAttribute(.backgroundColor, range: whole)
        parsed.addAttributes([.foregroundColor: NSColor.textColor, .paragraphStyle: line], range: whole)
        parsed.enumerateAttribute(.font, in: whole) { value, range, _ in
            let traits = (value as? NSFont)?.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) ?? [] // redesign-weight-exempt: the file's own bold text, not app chrome
            let font = NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: 15) ?? base
            parsed.addAttribute(.font, value: font, range: range)
        }
        return parsed
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        if let failure { failure.frame = bounds; return }
        let top = notice.height(forWidth: w)
        notice.frame = NSRect(x: 0, y: 0, width: w, height: top)
        scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top))
        // `margin: 20px auto; padding: 32px; width: calc(100% - 40px); max-width: 860px`.
        let pageWidth = min(860, max(0, w - 40)), inner = max(1, pageWidth - 64)
        text.frame.size.width = inner
        text.textContainer?.containerSize = NSSize(width: inner, height: .greatestFiniteMagnitude)
        if let container = text.textContainer, let manager = text.layoutManager { manager.ensureLayout(for: container) }
        let textHeight = ceil(text.layoutManager.map { $0.usedRect(for: text.textContainer!).height } ?? 0)
        let pageHeight = max(scroll.frame.height - 40, textHeight + 64)
        let x = (w - pageWidth) / 2
        page.frame = CGRect(x: x, y: 20, width: pageWidth, height: pageHeight)
        text.frame = NSRect(x: x + 32, y: 52, width: inner, height: textHeight)
        document.frame = NSRect(x: 0, y: 0, width: w, height: pageHeight + 40)
    }

    override func updateLayer() {
        super.updateLayer()
        page.backgroundColor = Themed.color(\.card).cgColor(in: self)
    }
}
