import AppKit
import DesignSystem

/// `PullRequestMarkdown` (6360 PullRequestMarkdown.tsx:263-306): the body's segments `space-y-3`, prose through
/// the chat renderer and each lifted attachment as a player, an image or a link to the host.
final class PullRequestBodyView: DSView {
    var cwd: String? { didSet { for m in markdowns { m.cwd = cwd }; for c in cells { c.cwd = cwd } } }
    var changeRequestURL: String? {
        didSet { for m in markdowns { m.changeRequestURL = changeRequestURL }; for c in cells { c.changeRequestURL = changeRequestURL } }
    }
    /// Signs a `github-media` fetch URL (`assets.createUrl`), so the server reads it with the host's credential.
    var signMedia: ((_ fetchURL: String) async -> URL?)?
    var onHeightChange: (() -> Void)?
    /// A table's header cell: `font-medium`.
    fileprivate var medium = false
    private var parts: [NSView] = []
    private var markdowns: [MarkdownView] { parts.compactMap { $0 as? MarkdownView } }
    private var cells: [PullRequestBodyView] { parts.flatMap { ($0 as? PullRequestBodyTableView)?.cells.flatMap { $0 } ?? [] } }
    private var key: (String, Bool)?

    func setMarkdown(_ text: String, preservesLineBreaks: Bool) {
        guard key?.0 != text || key?.1 != preservesLineBreaks else { return }
        key = (text, preservesLineBreaks)
        show(PullRequestBodySegments.split(text), preservesLineBreaks)
    }

    fileprivate func show(_ segments: [PullRequestBodySegments.Segment], _ preservesLineBreaks: Bool) {
        parts.forEach { $0.removeFromSuperview() }
        parts = segments.map { segment -> NSView in
            switch segment {
            case .markdown(let t):
                return markdownPart(t, preservesLineBreaks)
            case .footnoted(let t, let mode):
                let m = markdownPart(t, preservesLineBreaks)
                m.document.blocks = MarkdownFootnotes.applying(mode, to: m.document.blocks)
                return m
            case .table(let rows):
                return PullRequestBodyTableView(rows.map { $0.map { cell in
                    let v = PullRequestBodyView()
                    v.cwd = cwd; v.changeRequestURL = changeRequestURL; v.signMedia = signMedia; v.medium = cell.header
                    v.onHeightChange = { [weak self] in self?.needsLayout = true; self?.onHeightChange?() }
                    v.show(cell.segments, preservesLineBreaks)
                    return v
                } })
            case .attachment(let url, let media, let label):
                let host = GitHubMedia.url(url)
                // An image the path names renders as Markdown; an upload is checked first (#44042).
                if media == .image { return markdownPart(Self.imageMarkdown(label, url), preservesLineBreaks) }
                if media == .unknown, host == nil { return PullRequestAttachmentLink(url: url, label: label) }
                return PullRequestHostMediaView(url: url, media: media, label: label, host: host, sign: signMedia,
                                                image: { [weak self] signed in
                                                    guard let self else { return MarkdownView() }
                                                    return self.markdownPart(Self.imageMarkdown(label, signed), preservesLineBreaks)
                                                }, onResize: { [weak self] in self?.needsLayout = true; self?.onHeightChange?() })
            }
        }
        parts.forEach(addSubview)
        needsLayout = true
    }

    /// `markdownImageCopy`: `![label](<url>)`.
    static func imageMarkdown(_ label: String?, _ url: String) -> String {
        let alt = (label ?? "").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "![\(alt)](<\(url.replacingOccurrences(of: ">", with: "%3E"))>)"
    }

    private func markdownPart(_ text: String, _ lineBreaks: Bool) -> MarkdownView {
        let m = MarkdownView()
        m.cwd = cwd
        m.changeRequestURL = changeRequestURL
        if medium { m.body.medium = true }
        m.setMarkdown(text, preservesLineBreaks: lineBreaks)
        m.onHeightChange = { [weak self] in self?.needsLayout = true; self?.onHeightChange?() }
        return m
    }

    private func partHeight(_ v: NSView, _ width: CGFloat) -> CGFloat {
        switch v {
        case let m as MarkdownView: m.height(forWidth: width)
        case let h as PullRequestHostMediaView: h.height(forWidth: width)
        case let t as PullRequestBodyTableView: t.height(forWidth: width)
        default: 38
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !parts.isEmpty else { return 0 }
        return parts.map { partHeight($0, width) }.reduce(0, +) + CGFloat(parts.count - 1) * 12
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for v in parts {
            let h = partHeight(v, bounds.width)
            v.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
            y += h + 12
        }
    }
}

/// A media table (6360 PullRequestMarkdown.tsx:117-148): rows `space-y-3`, each a grid of equal columns with
/// `gap-3`, and each cell its own segments `space-y-3`.
final class PullRequestBodyTableView: DSView {
    let cells: [[PullRequestBodyView]]

    init(_ cells: [[PullRequestBodyView]]) {
        self.cells = cells
        super.init(frame: .zero)
        cells.joined().forEach(addSubview)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func cellWidth(_ count: Int, _ width: CGFloat) -> CGFloat {
        max(0, (width - CGFloat(count - 1) * 12) / CGFloat(count))
    }

    private func rowHeight(_ row: [PullRequestBodyView], _ width: CGFloat) -> CGFloat {
        let w = Self.cellWidth(row.count, width)
        return row.map { $0.height(forWidth: w) }.max() ?? 0
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !cells.isEmpty else { return 0 }
        return cells.map { rowHeight($0, width) }.reduce(0, +) + CGFloat(cells.count - 1) * 12
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in cells {
            let w = Self.cellWidth(row.count, bounds.width), h = rowHeight(row, bounds.width)
            for (i, cell) in row.enumerated() {
                cell.frame = NSRect(x: CGFloat(i) * (w + 12), y: y, width: w, height: cell.height(forWidth: w))
            }
            y += h + 12
        }
    }
}

/// `PullRequestAttachmentLink`: a paperclip, the label or "Open attachment on GitHub", and the external mark
/// (`flex items-center gap-2 rounded-lg border border-border/60 bg-muted/30 px-3 py-2 text-sm hover:bg-muted/60`).
final class PullRequestAttachmentLink: ControlView {
    private let clip = IconView(name: .paperclip, size: 14)
    private let text: LabelView
    private let external = IconView(name: .externalLink, size: 12)
    let url: String

    init(url: String, label: String?) {
        self.url = url
        let host = GitHubMedia.url(url) != nil ? "GitHub" : (URL(string: url)?.host ?? url)
        text = LabelView(label ?? "Open attachment on \(host)", font: DSFont.ui(14))
        super.init(frame: .zero)
        text.lineHeight = 20
        text.truncation = .end
        [clip, text, external].forEach(addSubview)
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        setAccessibilityRole(.link)
        setAccessibilityLabel(text.text)
        action = { if let u = URL(string: url) { NSWorkspace.shared.open(u) } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func stateDidChange(from old: State) { super.stateDidChange(from: old); needsDisplay = true }
    override func updateLayer() {
        layer?.borderColor = Themed.color(\.border, 0.6).cgColor(in: self)
        layer?.backgroundColor = Themed.color(\.muted, state.hovered ? 0.6 : 0.3).cgColor(in: self)
        clip.strokeColor = Themed.color(\.mutedForeground)
        external.strokeColor = Themed.color(\.mutedForeground)
        text.color = Themed.color(\.foreground)
    }

    override func layout() {
        super.layout()
        clip.frame = NSRect(x: 13, y: (bounds.height - 14) / 2, width: 14, height: 14)
        external.frame = NSRect(x: bounds.width - 13 - 12, y: (bounds.height - 12) / 2, width: 12, height: 12)
        text.frame = NSRect(x: 13 + 14 + 8, y: 9, width: max(0, bounds.width - 35 - 8 - 12 - 13), height: 20)
    }
}

/// `PullRequestHostMedia` (6360 PullRequestMarkdown.tsx:38-91): media on the host, read through a signed
/// `github-media` asset. An upload (`unknown`) shows its link until a one-byte read of the signed URL says image or
/// video; the read goes to our server, which adds the host's credential, never to the host from here.
final class PullRequestHostMediaView: DSView {
    private let url: String
    private let label: String?
    private let host: GitHubMedia.Media?
    private let sign: ((String) async -> URL?)?
    private let image: (String) -> MarkdownView
    private let onResize: () -> Void
    private var content: NSView
    private var task: Task<Void, Never>?

    init(url: String, media: PullRequestBodySegments.Media, label: String?, host: GitHubMedia.Media?, sign: ((String) async -> URL?)?,
         image: @escaping (String) -> MarkdownView, onResize: @escaping () -> Void) {
        self.url = url; self.label = label; self.host = host; self.sign = sign; self.image = image; self.onResize = onResize
        content = media == .video ? NSView() : PullRequestAttachmentLink(url: url, label: label)
        super.init(frame: .zero)
        if media == .video { showVideo() } else { addSubview(content); probe() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    isolated deinit { task?.cancel() }

    private func signed() async -> URL? {
        guard let host else { return URL(string: url) }
        // `assetUrl._tag === "Failure" ? fetchUrl`: an unsigned read still works for a public repository.
        if let sign, let s = await sign(host.fetchURL) { return s }
        return URL(string: host.fetchURL)
    }

    private func showVideo() {
        content.removeFromSuperview()
        let name = label ?? "Pull request video"
        let v = ThreadMediaAttachmentView(id: url, name: name, audio: false, loader: { [weak self] _ in await self?.signed() })
        content = v
        addSubview(v)
        v.setVisible(true)
        needsLayout = true
    }

    private func probe() {
        guard let host, let sign else { return }
        task = Task { [weak self] in
            guard let s = await sign(host.fetchURL) else { return }
            let kind = await Self.contentKind(s)
            guard let self, !Task.isCancelled else { return }
            switch kind {
            case .image?:
                content.removeFromSuperview()
                let m = image(s.absoluteString)
                content = m
                addSubview(m)
            case .video?: showVideo()
            default: return
            }
            needsLayout = true
            onResize()
        }
    }

    /// `makePullRequestMediaKindAtom`: `Range: bytes=0-0`, then only the content type; the body is never read.
    nonisolated static func contentKind(_ url: URL) async -> PullRequestBodySegments.Media? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else { return nil }
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return kind(contentType: http.value(forHTTPHeaderField: "Content-Type"))
    }

    nonisolated static func kind(contentType: String?) -> PullRequestBodySegments.Media? {
        let t = contentType?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return t.hasPrefix("image/") ? .image : t.hasPrefix("video/") ? .video : nil
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        switch content {
        case let m as MarkdownView: m.height(forWidth: width)
        // `w-full` video at 16:9 under its Save row.
        case is ThreadMediaAttachmentView: (width * 9 / 16).rounded() + 28
        default: 38
        }
    }

    override func layout() {
        super.layout()
        content.frame = bounds
    }
}
