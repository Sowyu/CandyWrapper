import AppKit
import CoreText
import DesignSystem

/// `FontViewer` (FontViewer.tsx at 6360): a specimen of a `.ttf`, `.otf`, `.woff` or `.woff2` file in the theme's
/// colors, which follow theme changes (950e5cc357). Fonts are untrusted: the file must fit in 10 MB and load in 30 s,
/// and CoreText reads it from memory into a descriptor this view alone uses, so nothing is registered with the
/// system and nothing outlives the view.
final class FontFileView: DSView {
    /// `MAX_FONT_BYTES`.
    static let maxBytes = 10 * 1024 * 1024
    static let sample = "The quick brown fox jumps over the lazy dog."
    static let sizes: [CGFloat] = [12, 16, 24, 40, 64]

    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let spinner = SpinnerView(size: .lg, tone: .muted)
    private var failureView: FileNoPreviewView?
    private var task: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private(set) var descriptor: CTFontDescriptor?
    private(set) var failure: String?

    init(url: URL) {
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = text
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 32, height: 32)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        [scroll, spinner].forEach(addSubview)
        setAccessibilityLabel((url.lastPathComponent as NSString).removingPercentEncoding ?? url.lastPathComponent)
        show()
        load(url)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    isolated deinit { task?.cancel(); timeout?.cancel() }

    private func load(_ url: URL) {
        task = Task { [weak self] in
            let result = await ArchiveFileView.fetch(url, limit: Self.maxBytes)
            guard !Task.isCancelled, let self else { return }
            self.timeout?.cancel()
            switch result {
            case .failure(.tooLarge): self.fail("Font previews are limited to 10 MB.")
            case .failure(.unreadable): self.fail("The font could not be loaded.")
            case .success(let data):
                // Decoding a WOFF2 decompresses it, so it runs off the main thread.
                let decoded = await Task.detached(priority: .userInitiated) { Decoded(descriptor: Self.descriptor(data)) }.value
                guard !Task.isCancelled else { return }
                self.opened(decoded.descriptor)
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.descriptor == nil, self.failure == nil else { return }
            self.task?.cancel()
            self.fail("The font took too long to load.")
        }
    }

    /// The bytes as a font, or T3's message for bytes that aren't one.
    func opened(_ descriptor: CTFontDescriptor?) {
        guard let descriptor else { return fail("The font is damaged or unsupported.") }
        self.descriptor = descriptor
        show()
    }

    /// CoreText descriptors are immutable and safe to pass between threads, but the SDK doesn't mark them Sendable.
    private struct Decoded: @unchecked Sendable { let descriptor: CTFontDescriptor? }

    nonisolated static func descriptor(_ data: Data) -> CTFontDescriptor? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        return CTFontManagerCreateFontDescriptorFromData(data as CFData)
    }

    private func fail(_ message: String) {
        failure = message
        show()
    }

    private func show() {
        let loading = descriptor == nil && failure == nil
        spinner.isHidden = !loading
        scroll.isHidden = descriptor == nil
        failureView?.removeFromSuperview()
        failureView = failure.map { FileNoPreviewView(detail: $0 + " Save it to open in another app.") }
        failureView.map(addSubview)
        if descriptor != nil { render() }
        needsLayout = true
    }

    /// The `srcDoc` page: `h1` "Font preview" at 40, the alphabet and digits at 24, then the sample at each size under
    /// its `12px monospace` label at 60%. Lines are 1.4 high and paragraphs keep `1em` between them.
    private func render() {
        guard let descriptor else { return }
        let foreground = NSColor(cgColor: Themed.color(\.foreground).cgColor(in: self)) ?? .labelColor
        let muted = foreground.withAlphaComponent(0.6)
        func font(_ size: CGFloat) -> NSFont { CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont }
        func style(_ size: CGFloat, lineHeight: CGFloat?, before: CGFloat, after: CGFloat) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            if let lineHeight { p.minimumLineHeight = lineHeight; p.maximumLineHeight = lineHeight }
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            return p
        }
        let page = NSMutableAttributedString()
        func add(_ string: String, font: NSFont, color: NSColor, paragraph: NSParagraphStyle) {
            page.append(NSAttributedString(string: string + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]))
        }
        // `h1`: 0.67em margins, the first one inside the body's padding.
        add("Font preview", font: font(40), color: foreground, paragraph: style(40, lineHeight: nil, before: 26.8, after: 26.8))
        let alphabet = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", "0123456789 !?&@#%(){}[]"]
        for (i, line) in alphabet.enumerated() {
            add(line, font: font(24), color: foreground,
                paragraph: style(24, lineHeight: 24 * 1.4, before: i == 0 ? 0 : 0, after: i == alphabet.count - 1 ? 24 : 0))
        }
        let label = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for size in Self.sizes {
            add("\(Int(size)) px", font: label, color: muted, paragraph: style(12, lineHeight: 12 * 1.4, before: size, after: 8))
            add(Self.sample, font: font(size), color: foreground, paragraph: style(size, lineHeight: size * 1.4, before: 0, after: size))
        }
        text.textStorage?.setAttributedString(page)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if descriptor != nil { render() }
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = Themed.color(\.background).cgColor(in: self)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        text.frame.size.width = scroll.contentSize.width
        spinner.frame = NSRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20)
        failureView?.frame = bounds
    }
}
