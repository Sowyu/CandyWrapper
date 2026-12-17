import AppKit
import DesignSystem
import T3Protocol

/// An image drawn from a loader that decodes off the main thread at display size (`object-cover`
/// by default). Nothing is decoded until the view sits in a window with a size, and a view that
/// leaves its window lets go of its pixels. A `cacheable` view keeps its decode in `memory`, so the
/// same image drawn again, say after switching threads and back, shows in the same frame.
public final class AsyncImageView: DSView {
    /// Decodes for a pixel side, with larger requests when the display grows.
    public typealias Loader = @Sendable (_ side: Int) async -> CGImage?
    public private(set) var key: String?
    private(set) var loader: Loader?
    private var failureText = ""
    private var pendingText = ""
    /// The image could not load and the fallback text shows.
    private(set) var failed = false
    private var task: Task<Void, Never>?
    public var cover = true {
        didSet {
            guard cover != oldValue else { return }
            layer?.contentsGravity = cover ? .resizeAspectFill : .resizeAspect
            reset(); start()
        }
    }
    /// Shown until the image arrives or when it fails (`fallback`).
    public let fallback = LabelView("", font: DSFont.ui(10), color: Themed.color(\.secondaryLabel))
    public private(set) var image: CGImage?
    public var onLoad: (() -> Void)?
    public var onContextMenu: ((NSEvent, NSView) -> Void)?
    public override func rightMouseDown(with event: NSEvent) { onContextMenu?(event, self) }
    /// The pixel side to decode at; by default the view's own size at the screen's scale.
    public var requestedSide: Int? { didSet { if requestedSide != oldValue { start() } } }
    /// Set when `key` always names the same pixels, like a sent attachment's id or a draft copy's
    /// path: decodes then go through `memory`. Leave it off for keys whose bytes can change, like a
    /// workspace file path.
    public var cacheable = false
    /// Where a `cacheable` view keeps its decodes; the full gallery's tiles have their own.
    var memoryCache = ImageDecodeCache.memory
    /// Redesign's loading skeleton: a soft fill, an image glyph and a shimmer sweep, only while a decode is in flight.
    public var skeleton = false { didSet { if skeleton != oldValue { updateSkeleton() } } }
    private var shimmer: CAGradientLayer?
    private var glyph: IconView?
    /// Redesign's failure state in place of the fallback text, while `skeleton` is on and the image failed.
    private(set) var failureState: EmptyView?
    /// How much of the download has arrived, nil when unknown. A 2px bar along the bottom shows it until pixels arrive,
    /// and takes over from Redesign's shimmer.
    public var progress: Double? { didSet { if progress != oldValue { updateSkeleton() } } }
    private var progressBar: CALayer?
    /// The attempted side also records failures, so layout never retries a failed request forever.
    private var attemptedSide = 0
    private(set) var loadedSide = 0
    private var generation = 0

    static var memory: NSCache<NSString, ImageDecodeCache.Cached> { ImageDecodeCache.memory }
    public static func clearMemory() { ImageDecodeCache.clear() }
    private var memoryKey: String? { key.map { "\($0)|\(cover ? "cover" : "fit")" } }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
        fallback.alignment = .center
        fallback.lineHeight = 14
        addSubview(fallback)
    }

    deinit { task?.cancel() }

    public func set(key: String?, fallbackText: String, loader: Loader?, preview: CGImage? = nil, loadingText: String? = nil) {
        failureText = fallbackText
        pendingText = loadingText ?? fallbackText
        fallback.text = failed ? failureText : pendingText
        guard key != self.key else { return }
        self.key = key
        self.loader = loader
        reset()
        if let preview { show(preview) }
        start()
    }

    /// Loads again with a new loader under the same key, when the source's bytes changed. The old picture stays until
    /// the new one is decoded, and stays if the new one fails.
    public func reload(loader: Loader?) {
        self.loader = loader
        let shown = image
        reset()
        if let shown { show(shown) }
        start()
    }

    private func reset() {
        generation += 1
        task?.cancel(); task = nil
        attemptedSide = 0; loadedSide = 0; failed = false
        fallback.text = pendingText
        show(nil)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let key, image != nil { ImageTiming.mark("drop", key) }
            reset()
        } else { start() }
        updateSkeleton()
    }

    public override func viewDidHide() { super.viewDidHide(); reset() }
    public override func viewDidUnhide() { super.viewDidUnhide(); start() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); start() }

    /// A view placed before its frame waits instead of retaining a tiny first decode.
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if failed { updateFailureState() }
        start()
    }

    var decodeSide: Int? {
        if let requestedSide { return min(4096, max(1, requestedSide)) }
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        return min(4096, Int((max(bounds.width, bounds.height, 16) * (window?.backingScaleFactor ?? 2)).rounded(.up)))
    }

    private func show(_ image: CGImage?) {
        self.image = image
        layer?.contents = image
        fallback.isHidden = image != nil
        updateSkeleton()
    }

    /// Shows the skeleton while loading and removes it the moment pixels or a failure arrive, so it only ever animates
    /// while something is on its way.
    private func updateSkeleton() {
        updateProgressBar()
        let loading = skeleton && image == nil && !failed && loader != nil && window != nil && !isHiddenOrHasHiddenAncestor && progress == nil
        updateFailureState()
        if !loading {
            shimmer?.removeFromSuperlayer(); shimmer = nil
            glyph?.removeFromSuperview(); glyph = nil
            if skeleton { fallback.alphaValue = 1 }
            return
        }
        fallback.alphaValue = 0
        if glyph == nil {
            let g = IconView(name: .image, size: 20)
            g.strokeColor = Themed.color(\.mutedForeground, 0.5)
            addSubview(g, positioned: .below, relativeTo: fallback)
            glyph = g
        }
        if shimmer == nil, let host = layer {
            let g = CAGradientLayer()
            g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            let base = Themed.color(\.foreground, 0.05).cgColor(in: self), lit = Themed.color(\.foreground, 0.12).cgColor(in: self)
            g.colors = [base, lit, base]
            g.locations = [-0.6, -0.3, 0]
            let sweep = CABasicAnimation(keyPath: "locations")
            sweep.fromValue = [-0.6, -0.3, 0]; sweep.toValue = [1, 1.3, 1.6]
            sweep.duration = 1.4; sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if !Motion.reduced { g.add(sweep, forKey: "sweep") }
            host.insertSublayer(g, at: 0)
            shimmer = g
        }
        needsLayout = true
    }

    /// "Image unavailable · alt · reason" as the state view: the title, the reason as its sentence, the alt text in
    /// the tooltip. A small slot gets the inline row.
    private func updateFailureState() {
        guard skeleton, failed, image == nil, !failureText.isEmpty else {
            failureState?.removeFromSuperview(); failureState = nil
            fallback.isHidden = image != nil
            return
        }
        let copy = Self.failureCopy(failureText)
        let size: EmptyView.Size = bounds.height >= 120 && bounds.width >= 200 ? .compact : .inline
        if failureState?.size != size {
            failureState?.removeFromSuperview()
            let v = EmptyView(title: copy.title, size: size)
            addSubview(v)
            failureState = v
        }
        failureState?.redesign = copy
        fallback.isHidden = true
        needsLayout = true
    }

    /// `MarkdownImages.unavailableLabel` split back into its parts.
    static func failureCopy(_ text: String) -> StateCopy {
        var parts = text.components(separatedBy: " · ")
        let title = parts.isEmpty ? text : parts.removeFirst()
        if title.hasPrefix("Image unavailable. ") {
            return StateCopy(title: "Image unavailable", detail: String(title.dropFirst("Image unavailable. ".count)), icon: .image)
        }
        let reason = parts.count > 1 || parts.first?.hasSuffix(".") == true ? parts.removeLast() : nil
        let alt = parts.first
        return StateCopy(title: title, detail: reason ?? "The file may have been moved or deleted.", icon: .image,
                         details: alt.map { "Alt text: \($0)" })
    }

    private func updateProgressBar() {
        guard let progress, image == nil, !failed, window != nil, let host = layer else {
            progressBar?.removeFromSuperlayer(); progressBar = nil
            return
        }
        let bar = progressBar ?? CALayer()
        if progressBar == nil {
            bar.backgroundColor = Themed.color(\.mutedForeground, 0.6).cgColor(in: self)
            host.addSublayer(bar)
            progressBar = bar
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: 0, y: bounds.height - 2, width: (bounds.width * CGFloat(max(0, min(1, progress)))).rounded(), height: 2)
        CATransaction.commit()
    }

    /// Tests: returns once no load is in flight, including the upgrade a finished load starts. Under a busy thread pool
    /// it only returns later, so a test awaits the work instead of a deadline.
    func waitUntilLoaded() async {
        while let task {
            await task.value
            if self.task == task { return }
        }
    }

    private func start() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, let loader, let key, let side = decodeSide,
              task == nil, side > max(attemptedSide, loadedSide) else { return }
        let memoryKey = cacheable ? memoryKey : nil
        if let memoryKey, let hit = memoryCache.object(forKey: memoryKey as NSString), hit.side > loadedSide {
            loadedSide = hit.side
            show(hit.image)
            ImageTiming.mark("memory", "\(key) \(hit.side)/\(side)")
            onLoad?()
            if hit.side >= side { return }
        }
        attemptedSide = side
        failed = false
        fallback.text = pendingText
        let generation = self.generation, cache = memoryCache
        ImageTiming.mark("request", "\(key) \(side)")
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result: ImageDecodeCache.Cached?
            if let memoryKey {
                result = await ImageDecodeCache.load(key: memoryKey, side: side, in: cache, loader: loader)
            } else {
                result = await loader(side).map { ImageDecodeCache.Cached($0, side: side) }
            }
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.task = nil
            ImageTiming.mark("pixels", "\(key) \(side)")
            // A failed upgrade keeps the smaller picture already on screen.
            if let result {
                self.loadedSide = result.side
                self.show(result.image)
            } else if self.image == nil {
                self.failed = true
                self.fallback.text = self.failureText
                self.updateSkeleton()
            }
            self.onLoad?()
            // Layout or backing scale may have changed during the decode. Upgrade once to its latest size.
            self.start()
        }
    }

    /// Offscreen snapshots have no window: decode every image under `root` now, at `scale`.
    static func loadAll(in root: NSView, scale: CGFloat = 2) async {
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            stack += view.subviews
            guard let image = view as? AsyncImageView, let loader = image.loader else { continue }
            let side = image.requestedSide ?? Int((max(image.bounds.width, image.bounds.height, 16) * scale).rounded(.up))
            image.reset()
            image.loadedSide = side
            image.attemptedSide = side
            image.show(await loader(side))
            if image.image == nil { image.failed = true; image.fallback.text = image.failureText; image.updateSkeleton() }
            image.onLoad?()
        }
    }

    public override func layout() {
        super.layout()
        fallback.frame = NSRect(x: 4, y: (bounds.height - 14) / 2, width: max(0, bounds.width - 8), height: 14)
        glyph?.frame = NSRect(x: (bounds.width - 20) / 2, y: (bounds.height - 20) / 2, width: 20, height: 20)
        if let failureState {
            let h = min(bounds.height, failureState.height(forWidth: bounds.width))
            failureState.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shimmer?.frame = bounds
        CATransaction.commit()
        updateProgressBar()
    }
}

/// The draft's images above the editor (ChatComposer.tsx:7062-7230): `mb-3 flex flex-wrap gap-2`,
/// each tile `h-16 w-16 rounded-lg border border-border/80 bg-background` with the image
/// `object-cover`, upload progress in a `bg-background/85 text-3xs` strip at the bottom, a retry
/// overlay button after a failed upload and a `media-close` remove button at the top right.
public final class ComposerImageShelfView: DSView {
    public struct Tile: Equatable, Sendable {
        public var id: String
        public var name: String
        public var status: ComposerFileRow.Status
        /// Nil draws the name in place of a picture: a queued message's file, or its image before the server copy
        /// arrives (`ComposerQueuedAttachmentRow`, ComposerAttachmentStrip.tsx at 5258).
        public var fileURL: URL?
        public var source: JSONValue?
        /// False hides the remove button.
        public var removable = true
        /// A video: its first frame on black under a gradient, with a play glyph (ComposerAttachmentStrip.tsx at 6360).
        public var video = false
        public init(id: String, name: String, status: ComposerFileRow.Status, fileURL: URL?, source: JSONValue? = nil, removable: Bool = true,
                    video: Bool = false) {
            self.id = id; self.name = name; self.status = status; self.fileURL = fileURL; self.source = source; self.removable = removable
            self.video = video
        }
    }

    func previewItem(_ item: ExpandedImagePreviewView.Item, for id: String) -> ExpandedImagePreviewView.Item {
        guard let view = views.first(where: { $0.id == id }) else { return item }
        return item.withPreview(from: view.image)
    }

    static let side: CGFloat = 64, gap: CGFloat = 8, marginBottom: CGFloat = 12

    public var tiles: [Tile] = [] { didSet { if tiles != oldValue { rebuild() } } }
    public var onRemove: ((String) -> Void)?
    public var onRetry: ((String) -> Void)?
    /// Copy snapshot in a snapshot's accessibility popover (#37771); true once the clipboard has it.
    public var onCopySnapshot: ((String) async -> Bool)?
    public var onExpand: ((String) -> Void)?
    private var views: [TileView] = []

    /// Rows that fit `width`, with the 12pt margin; 0 without images.
    public func preferredHeight(width: CGFloat) -> CGFloat {
        guard !tiles.isEmpty else { return 0 }
        return tileFrames(width: width).map(\.maxY).max().map { $0 + Self.marginBottom } ?? 0
    }
    private func tileFrames(width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return tiles.map { tile in
            let size = tile.source == nil ? CGSize(width: 64, height: 64) : CGSize(width: min(208, width), height: 112)
            if x > 0 && x + size.width > width { x = 0; y += height + Self.gap; height = 0 }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + Self.gap; height = max(height, size.height)
            return frame
        }
    }

    private func rebuild() {
        while views.count > tiles.count { views.removeLast().removeFromSuperview() }
        while views.count < tiles.count {
            let v = TileView()
            v.owner = self
            addSubview(v)
            views.append(v)
        }
        for (view, tile) in zip(views, tiles) { view.configure(tile) }
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        for (view, frame) in zip(views, tileFrames(width: bounds.width)) { view.frame = frame }
    }

    final class TileView: DSView, FocusWithinObserver {
        weak var owner: ComposerImageShelfView?
        /// Snap-shot frames reveal their remove button on hover or focus (ChatComposer.tsx:7198-7203):
        /// `opacity-0 transition-opacity group-hover/attachment:opacity-100 group-focus-within/attachment:opacity-100`.
        private var hover: HoverGroup?
        private var focusWithin = false
        private var isSnapShot = false
        /// The upload failed: Redesign rims the tile in the error color.
        private(set) var failed = false
        private var redesign: Bool { ThemeRuntime.isDither(dark: effectiveAppearance.isDark) }
        func focusWithinChanged(_ focused: Bool) { focusWithin = focused; revealRemove() }
        /// Redesign shows a tile's remove and retry on hover or focus only, as T3 does for a snapshot's remove, so
        /// they never sit over a picture at rest (round-1 review C4, 2026-11-26).
        private func revealRemove() {
            let lit = hover?.hovered == true || focusWithin
            HoverReveal.fade([remove], visible: !(isSnapShot || redesign) || lit)
            // A failed upload keeps its retry in sight: it is the tile's error cue (round-2 review C4).
            HoverReveal.fade([retry], visible: !redesign || lit || failed)
        }
        /// Redesign's corner controls: 18pt with a 12pt glyph, a quarter of a 64pt tile instead of most of its top.
        static let redesignControl: CGFloat = 18, redesignGlyph: CGFloat = 12
        private(set) var id = ""
        let image = AsyncImageView()
        /// A file's name, wrapped in the tile (ComposerAttachmentStrip.tsx:715):
        /// `flex items-center justify-center px-1 text-center text-3xs text-secondary-label`,
        /// centered and clipped by the tile's `overflow-hidden`.
        let nameBlock = TextBlockView()
        private var details: SnapShotAttachmentDetailsView?
        private let progressStrip = DSView()
        private let progress = LabelView("", font: DSFont.ui(10), color: Themed.color(\.foreground))
        let remove = ButtonView(nil, icon: .x, variant: .mediaClose, size: .iconXs)
        let retry = ButtonView(nil, icon: .refreshCw, variant: .overlay, size: .iconXs)
        private var video = false
        /// `bg-gradient-to-t from-black/70 via-black/10 to-black/10` over the frame.
        private let shade = GradientView()
        /// `PlayIcon size-4 fill-current drop-shadow-md`, white.
        let playGlyph = IconView(name: .play, size: 16, strokeColor: .white, fillColor: .white)
        private lazy var retryTip = TooltipController.attach(to: retry, text: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            layer?.cornerRadius = 10
            layer?.masksToBounds = true
            layer?.borderWidth = 1
            image.cacheable = true
            addSubview(image)
            shade.isHidden = true
            addSubview(shade)
            playGlyph.isHidden = true
            playGlyph.wantsLayer = true
            playGlyph.layer?.shadowColor = NSColor.black.cgColor
            playGlyph.layer?.shadowOpacity = 0.15
            playGlyph.layer?.shadowOffset = CGSize(width: 0, height: -3)
            playGlyph.layer?.shadowRadius = 3
            addSubview(playGlyph)
            nameBlock.font = DSFont.ui(10)
            nameBlock.lineHeight = 14
            nameBlock.alignment = .center
            nameBlock.color = Themed.color(\.secondaryLabel)
            nameBlock.isHidden = true
            addSubview(nameBlock)
            progress.alignment = .center
            progress.lineHeight = 14
            progressStrip.addSubview(progress)
            addSubview(progressStrip)
            addSubview(retry)
            addSubview(remove)
            remove.action = { [weak self] in guard let self else { return }; owner?.onRemove?(id) }
            retry.action = { [weak self] in guard let self else { return }; owner?.onRetry?(id) }
            hover = HoverGroup(self) { [weak self] _ in self?.revealRemove() }
        }

        func configure(_ tile: Tile) {
            id = tile.id
            if details?.source != tile.source {
                details?.removeFromSuperview(); details = nil
                if let source = tile.source {
                    let id = tile.id
                    let view = SnapShotAttachmentDetailsView(source: source, onCopy: { [weak self] in
                        await self?.owner?.onCopySnapshot?(id) ?? false
                    })
                    addSubview(view, positioned: .below, relativeTo: remove); details = view
                }
            }
            remove.isHidden = !tile.removable
            if video != tile.video {
                video = tile.video
                playGlyph.isHidden = !video
                shade.isHidden = !video
                needsDisplay = true
            }
            if tile.video {
                nameBlock.isHidden = true
                image.onContextMenu = nil
                if let url = tile.fileURL {
                    image.set(key: "video:" + url.path, fallbackText: "") { side in await ComposerImageIO.videoFrame(url, side: side) }
                } else {
                    image.set(key: "video:" + tile.id, fallbackText: "", loader: nil)
                }
                setAccessibilityLabel("Play \(tile.name)")
            } else if let url = tile.fileURL {
                nameBlock.isHidden = true
                image.set(key: url.path, fallbackText: tile.name) { side in await ComposerImageIO.thumbnail(url, side: side, cover: true, measurementKey: url.path) }
                image.onContextMenu = { event, view in
                    MediaAttachmentContextMenu.show(name: tile.name, load: { side in await ComposerImageIO.thumbnail(url, side: side, cover: false) }, event: event, view: view)
                }
            } else {
                image.set(key: "name:" + tile.id, fallbackText: "", loader: nil)
                nameBlock.text = tile.name
                nameBlock.isHidden = false
                image.onContextMenu = nil
            }
            if isSnapShot != (tile.source != nil) {
                isSnapShot = tile.source != nil
                HoverReveal.withoutAnimation { revealRemove() }
            }
            remove.setAccessibilityLabel("Remove \(tile.name)")
            TooltipController.redesign(remove, "Remove \(tile.name)")
            retry.setAccessibilityLabel("Retry upload for \(tile.name)")
            if !tile.video { setAccessibilityLabel("Preview \(tile.name)") }
            switch tile.status {
            case .uploading(let p):
                progressStrip.isHidden = false
                progress.text = ComposerFileRow.formatProgress(p)
                retry.isHidden = true
            case .failed(let reason):
                // Redesign names the failure in the progress strip's place, in the error color.
                progressStrip.isHidden = !redesign
                progress.text = "Failed"
                retry.isHidden = false
                retryTip.text = reason
            case .ready:
                progressStrip.isHidden = true
                retry.isHidden = true
            }
            if case .failed = tile.status { failed = true } else { failed = false }
            progress.color = Themed.color(failed ? \.destructive : \.foreground)
            HoverReveal.withoutAnimation { revealRemove() }
            needsDisplay = true
            needsLayout = true
        }

        override func updateLayer() {
            // Redesign's remove and retry are its solid resting control (the glass variant's Redesign look), not
            // translucent black over the picture.
            if remove.variant != (redesign ? .glass : .mediaClose) {
                remove.variant = redesign ? .glass : .mediaClose
                retry.variant = redesign ? .glass : .overlay
                for b in [remove, retry] { b.iconSize = redesign ? Self.redesignGlyph : nil }
                HoverReveal.withoutAnimation { revealRemove() }
                needsLayout = true
            }
            layer?.cornerRadius = ComposerDesign.uses3814(dark: effectiveAppearance.isDark) ? 8 : 10
            layer?.backgroundColor = video ? NSColor.black.cgColor : Themed.color(\.background).cgColor(in: self)
            layer?.borderColor = (redesign && failed ? Themed.color(\.destructive) : Themed.color(\.border, 0.8)).cgColor(in: self)
            if failed { progressStrip.isHidden = !redesign }
            progressStrip.layer?.backgroundColor = Themed.color(\.background, 0.85).cgColor(in: self)
        }

        override func layout() {
            super.layout()
            // Everything sits in the padding box, inside the 1px border.
            let inner = bounds.insetBy(dx: 1, dy: 1)
            image.frame = inner
            shade.frame = inner
            playGlyph.frame = NSRect(x: (inner.midX - 8).rounded(), y: (inner.midY - 8).rounded(), width: 16, height: 16)
            if !nameBlock.isHidden {
                let width = max(0, inner.width - 8)
                let height = nameBlock.height(forWidth: width)
                nameBlock.frame = NSRect(x: inner.minX + 4, y: inner.minY + ((inner.height - height) / 2).rounded(), width: width, height: height)
            }
            details?.frame = NSRect(x: inner.minX, y: inner.maxY - 66, width: inner.width, height: 66)
            progressStrip.frame = NSRect(x: inner.minX, y: inner.maxY - 14, width: inner.width, height: 14)
            progress.frame = NSRect(x: 4, y: 0, width: inner.width - 8, height: 14)
            // `absolute right-1 top-1` and `bottom-1 left-1`, inside the 1px border.
            remove.frame = NSRect(x: inner.maxX - 4 - 24, y: inner.minY + 4, width: 24, height: 24)
            retry.frame = NSRect(x: inner.minX + 4, y: inner.maxY - 4 - 24, width: 24, height: 24)
            if redesign {
                // Redesign keeps a tile's controls in one corner, small: retry beside remove at the top right.
                let s = Self.redesignControl, gap = RedesignTokens.Space.xs / 2
                remove.frame = NSRect(x: inner.maxX - gap - s, y: inner.minY + gap, width: s, height: s)
                retry.frame = NSRect(x: remove.isHidden ? remove.frame.minX : remove.frame.minX - gap - s, y: remove.frame.minY, width: s, height: s)
            }
        }

        // `cursor-zoom-in`: a click on the image opens the preview.
        override func resetCursorRects() { addCursorRect(bounds, cursor: .zoomIn) }
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { owner?.onExpand?(id) }
        }
        override func mouseDown(with event: NSEvent) {}
    }
}

/// A video tile's shade: black at 70% at the bottom, 10% from the middle up.
private final class GradientView: NSView {
    private let gradient = CAGradientLayer()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.colors = [NSColor.black.withAlphaComponent(0.7).cgColor, NSColor.black.withAlphaComponent(0.1).cgColor,
                           NSColor.black.withAlphaComponent(0.1).cgColor]
        gradient.locations = [0, 0.5, 1]
        layer = gradient
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        // Bottom up in the flipped tile.
        gradient.startPoint = CGPoint(x: 0.5, y: gradient.isGeometryFlipped ? 1 : 0)
        gradient.endPoint = CGPoint(x: 0.5, y: gradient.isGeometryFlipped ? 0 : 1)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension NSCursor {
    /// macOS has no public zoom-in cursor; the pointing hand stands in.
    // ponytail: pointing hand instead of CSS `zoom-in`; draw a magnifier cursor if the difference shows
    static var zoomIn: NSCursor { .pointingHand }
}
