import AppKit
import ImageIO
import DesignSystem
import T3Protocol

/// Where a Markdown image's bytes come from (`classifyMarkdownImageSource`, client-runtime/src/markdownImages.ts:34-73).
/// Host paths never load directly: they become signed asset URLs first.
enum MarkdownImageSource: Equatable, Sendable {
    /// http(s), `data:`, `blob:` and protocol-relative sources.
    case direct(String)
    /// An absolute path on the environment's host.
    case workspaceFile(String)
    case blocked

    /// `resolveChangeRequestMediaUrl` (6347 pullRequestReferences.ts:29-36): `/path` against the change request's origin.
    static func changeRequestMedia(_ value: String, base: String?) -> String {
        guard let base, value.hasPrefix("/"), !value.hasPrefix("//"), !value.hasPrefix("/\\"),
              let resolved = URL(string: value, relativeTo: URL(string: base))?.absoluteURL else { return value }
        return resolved.absoluteString
    }

    static func classify(_ value: String, workspaceRoot: String?) -> MarkdownImageSource {
        var source = value.trimmingCharacters(in: .whitespaces)
        if source.hasPrefix("<"), source.hasSuffix(">") { source = String(source.dropFirst().dropLast()) }
        if source.isEmpty || source.hasPrefix("#") || source.hasPrefix("?") { return .blocked }
        let lower = source.lowercased()
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("data:") || lower.hasPrefix("blob:") || source.hasPrefix("//") {
            return .direct(source)
        }
        if lower.hasPrefix("file:") {
            guard let parsed = FileLinks.parseLink(source) else { return .blocked }
            return .workspaceFile(FileLinks.stripSlashPrefixedWindowsDrive(parsed.path))
        }
        var path = source
        if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
        path = FileLinks.stripSlashPrefixedWindowsDrive(path.removingPercentEncoding ?? path)
        if path.isEmpty { return .blocked }
        if path.hasPrefix("/") || FileLinks.isWindowsAbsolutePath(path) { return .workspaceFile(path) }
        if path.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil || path.hasPrefix("~/") || path.hasPrefix("~\\") {
            return .blocked
        }
        guard let workspaceRoot, !workspaceRoot.isEmpty else { return .blocked }
        // `joinWorkspacePath`
        let windows = FileLinks.isWindowsAbsolutePath(workspaceRoot)
        var root = workspaceRoot
        while root.hasSuffix("/") || root.hasSuffix("\\") { root.removeLast() }
        var relative = path.replacingOccurrences(of: windows ? "/" : "\\", with: windows ? "\\" : "/")
        while relative.hasPrefix("/") || relative.hasPrefix("\\") { relative.removeFirst() }
        return .workspaceFile(root + (windows ? "\\" : "/") + relative)
    }

    /// The cache key: the file's identity, not the URL that loads it (ChatMarkdown.tsx:1393-1402).
    var key: String {
        switch self {
        case .direct(let uri): uri
        case .workspaceFile(let path): "media-file:" + path
        case .blocked: ""
        }
    }

    /// Workspace media draws in `rounded-lg border border-border/40` (`CHAT_MARKDOWN_WORKSPACE_IMAGE_CLASS_NAME`).
    var framed: Bool { if case .workspaceFile = self { true } else { false } }
}

/// Images in chat Markdown: their natural sizes, so a decoded image takes its own box instead of the 16:9
/// loading slot (ChatMarkdown.tsx:1386-1400, `max-h-[30rem] max-w-[min(100%,30rem)] w-auto h-auto`), and loaders
/// that decode off the main thread at a bounded size.
@MainActor
public enum MarkdownImages {
    /// A signed URL for a host file (`assets.createUrl`, resource `media-file` on the open thread) and the
    /// pixel size the server read from its header. Set by the app; nil without an open thread. It must sign through
    /// `signedURL(resource:)`, the one place that takes a turn of `MediaFetchQueue.signing`.
    public static var assetURL: ((_ path: String) async -> SignedAsset?)?
    /// A signed URL and pixel size for any `assets.createUrl` resource on the open thread's environment
    /// (`useAssetUrlState`, apps/web/src/assets/assetUrls.ts:20-41). Set by the app.
    public static var resourceURL: ((_ resource: JSONValue) async -> SignedAsset?)?
    /// A signed URL, the pixel size the server read from the file's header, and the file's revision
    /// (`fileRevision`, contracts assets.ts:103), absent on older servers and for resources that are not host files.
    public typealias SignedAsset = (url: URL, size: CGSize?, revision: String?)
    /// How long `resourceURL` waits for `assets.createUrl` before it gives up. T3 sets no limit and lets an unmounted
    /// image interrupt the call, but a reply that stays on screen would keep its turn of `MediaFetchQueue.signing` forever.
    // ponytail: one fixed limit for loopback and T3 Connect; scale it by route if slow relays fail images that would have loaded
    public static let signingTimeout: Duration = .seconds(30)
    /// CandyWrapper's kept copy of an image a tool item viewed (`AgentImageCache`), for when the file is gone. Set by the app.
    public static var keptCopy: ((_ thread: ThreadId, _ item: TurnItemId) async -> URL?)?
    /// Opens a workspace-relative file in the right panel's file viewer ("Open in file viewer").
    public static var openInFileViewer: ((_ relativePath: String) -> Void)?

    static func audioURL(_ path: String) async -> URL? { await assetURL?(path)?.url }

    /// Natural pixel sizes by source key. Posts `didMeasure` when one arrives.
    // ponytail: grows with every image seen this session (a few bytes each); cap it if threads show thousands of images
    private(set) static var sizes: [String: CGSize] = [:]
    /// Sources that failed to load: their slot shows the unavailable label.
    static var failed: Set<String> = []
    public static let didMeasure = Notification.Name("MarkdownImages.didMeasure")

    /// Force Reload: images measure and load again.
    static func clear() { sizes = [:]; failed = []; missingFileAccess = []; revalidated = []; forgetDownloads() }

    /// "Clear image cache": the kept files go, and every image loads from the server again.
    public static func clearDiskCache() async {
        await MediaDiskCache.shared?.clear()
        clear()
        ImageDecodeCache.clear()
    }

    /// Sizes the disk cache kept from earlier launches, before any reply lays out; posts nothing.
    public static func preload(_ kept: [String: CGSize]) {
        sizes.merge(kept) { current, _ in current }
    }

    static func record(_ size: CGSize, for key: String) {
        guard size.width > 0, size.height > 0, sizes[key] != size else { return }
        sizes[key] = size
        NotificationCenter.default.post(name: didMeasure, object: nil, userInfo: ["key": key])
    }

    /// The image's box: its natural size scaled down to at most 30rem and the message's width, ratio kept.
    /// `border` is added around the picture inside those limits (the workspace frame).
    /// `maxHeight` is a caller's height cap (`maxHeightRem`, ChatMarkdown.tsx:1608-1617).
    nonisolated static func displaySize(natural: CGSize, maxWidth: CGFloat, border: CGFloat, maxHeight: CGFloat = MarkdownStyle.imageMaxWidth) -> CGSize {
        let boxWidth = min(maxWidth, MarkdownStyle.imageMaxWidth)
        let scale = min(1, max(0, boxWidth - 2 * border) / natural.width, (maxHeight - 2 * border) / natural.height)
        return CGSize(width: natural.width * scale + 2 * border, height: natural.height * scale + 2 * border)
    }

    /// The box T3 gives an image: at most 30rem each way and `maxWidth` wide, and no larger than the size written on it
    /// (`authoredImageSizeStyle`, ChatMarkdownMedia.tsx:108-128). Nil until its own size is known, unless both sides are written.
    nonisolated static func boxSize(natural: CGSize?, authored: (width: CGFloat?, height: CGFloat?), maxWidth: CGFloat, border: CGFloat) -> CGSize? {
        let cap = MarkdownStyle.imageMaxWidth
        if let w = authored.width, let h = authored.height {
            let width = min(w, maxWidth, cap, cap * w / h)
            return CGSize(width: width, height: width * h / w)
        }
        return natural.map {
            displaySize(natural: $0, maxWidth: min(maxWidth, authored.width ?? .infinity), border: border, maxHeight: min(cap, authored.height ?? .infinity))
        }
    }

    /// What a picture alone in its block holds while it loads or once it failed: the written size, else 16:9 within
    /// whichever side is written (`CHAT_MARKDOWN_IMAGE_FRAME_CLASS_NAME`).
    nonisolated static func slotSize(authored: (width: CGFloat?, height: CGFloat?), maxWidth: CGFloat) -> CGSize {
        if let size = boxSize(natural: nil, authored: authored, maxWidth: maxWidth, border: 0) { return size }
        let w = min(maxWidth, MarkdownStyle.imageMaxWidth, authored.width ?? .infinity)
        return CGSize(width: w, height: min(w * 9 / 16, authored.height ?? .infinity))
    }

    /// The open thread's environment: the disk cache's scope for host files. Set by the app.
    public static var cacheScope: String?
    /// Kept copies checked against the server this session, by cache key.
    static var revalidated: Set<String> = []
    /// Posted with the source key when a kept copy turned out stale: views showing it load it again.
    public static let didChange = Notification.Name("MarkdownImages.didChange")
    /// Posted with the source key while a download moves; `progress` holds the fraction, nil once done.
    public static let didProgress = Notification.Name("MarkdownImages.didProgress")
    private(set) static var progress: [String: Double] = [:]

    nonisolated private static let progressLock = NSLock()
    nonisolated(unsafe) private static var progressPosted: [String: ContinuousClock.Instant] = [:]

    /// Ten updates a second at most per image, and one when it ends.
    nonisolated static func reportProgress(_ key: String, received: Int64, expected: Int64, done: Bool = false) {
        let fraction: Double? = done ? nil : (expected > 0 ? min(1, Double(received) / Double(expected)) : nil)
        if !done {
            guard fraction != nil else { return }
            let now = ContinuousClock.now
            let due = progressLock.withLock {
                if let last = progressPosted[key], now - last < .milliseconds(100) { return false }
                progressPosted[key] = now
                return true
            }
            guard due else { return }
        } else {
            progressLock.withLock { progressPosted[key] = nil }
        }
        Task { @MainActor in
            if progress[key] == fraction { return }
            progress[key] = fraction
            NotificationCenter.default.post(name: didProgress, object: nil, userInfo: ["key": key])
        }
    }

    /// The disk cache's handle on a host file of the open environment, nil for other sources and without a cache.
    struct Kept: Sendable {
        let cache: MediaDiskCache
        let id: String
        let scope: String
        let path: String
        init?(_ source: MarkdownImageSource, scope: String?) {
            guard case .workspaceFile(let path) = source, let scope, let cache = MediaDiskCache.shared else { return nil }
            self.cache = cache; self.scope = scope; self.path = path
            id = MediaDiskCache.key(scope: scope, path: path)
        }
    }

    /// Decodes `source` for a pixel side and records its natural size on the way. A host file of the open environment
    /// (`scope`) comes from the disk cache when it holds it, with no sign and no download: the timeline's own thumbnail
    /// when it is large enough, else the kept original. The kept copy is checked against the server once a session,
    /// behind the pictures still loading.
    nonisolated static func loader(_ source: MarkdownImageSource, scope: String? = nil) -> AsyncImageView.Loader {
        let key = source.key
        let kept = Kept(source, scope: scope)
        let download = sharedDownload("\(scope ?? "")|\(key)") { MarkdownImageDownload(grace: .seconds(2)) {
            if let kept, let hit = await kept.cache.lookup(kept.id) {
                ImageTiming.mark("disk", key)
                await revalidate(kept, key: key, entry: hit.entry)
                return ImageDownloadFile(hit.file, owned: false)
            }
            let url: URL
            var revision: String?
            var natural: CGSize?
            switch source {
            case .direct(let uri):
                guard let parsed = URL(string: uri.hasPrefix("//") ? "https:" + uri : uri) else { return nil }
                url = parsed
            case .workspaceFile(let path):
                guard let asset = await signedURL(path) else { return nil }
                if let size = asset.size { await record(size, for: key) }
                url = asset.url
                revision = asset.revision
                natural = asset.size
            case .blocked: return nil
            }
            guard await MediaFetchQueue.shared.acquire(key) else { return nil }
            ImageTiming.mark("download", key)
            let result = await MediaTransfer.shared.download(url) { received, expected in
                reportProgress(key, received: received, expected: expected)
            }
            await MediaFetchQueue.shared.release()
            reportProgress(key, received: 0, expected: 0, done: true)
            guard let result else { return nil }
            ImageTiming.mark("downloaded", "\(key) \(result.response.expectedContentLength)")
            if let kept, let file = await kept.cache.store(kept.id, scope: kept.scope, path: kept.path, file: result.file, revision: revision,
                                                             etag: result.response.value(forHTTPHeaderField: "ETag"), natural: natural) {
                return Task.isCancelled ? nil : ImageDownloadFile(file, owned: false)
            }
            let downloaded = ImageDownloadFile(result.file)
            return Task.isCancelled ? nil : downloaded
        } }
        return { side in
            let decoded: (image: CGImage, natural: CGSize)?
            if case .direct(let uri) = source, uri.lowercased().hasPrefix("data:") {
                decoded = await decodeData(uri, side: side)
            } else if let kept, let thumb = await kept.cache.thumbnail(kept.id, side: side), thumb.entry.width > 0,
                      let small = await decodeFile(thumb.url, side: side) {
                ImageTiming.mark("thumbnail", "\(key) \(thumb.entry.thumbSide)/\(side)")
                await revalidate(kept, key: key, entry: thumb.entry)
                decoded = (small.image, thumb.entry.natural)
            } else {
                guard let file = await download.value() else { return nil }
                defer { withExtendedLifetime(file) {} }
                decoded = await decodeFile(file.url, side: side)
                if let kept, let decoded {
                    await kept.cache.setNatural(kept.id, decoded.natural)
                    if side <= MediaDiskCache.thumbMaxSide {
                        let image = decoded.image
                        Task.detached(priority: .utility) { await kept.cache.storeThumbnail(kept.id, image: image, side: side) }
                    }
                }
            }
            guard !Task.isCancelled, let decoded else { return nil }
            await record(decoded.natural, for: key)
            return decoded.image
        }
    }

    /// Signs a tool output or host file for `assetDownload`. Tests replace it, and `transfer`, instead of the shared
    /// `resourceURL` other suites stub at the same time.
    nonisolated(unsafe) static var signAsset: @Sendable (JSONValue) async -> SignedAsset? = { await signedURL(resource: $0) }
    /// Fetches a signed asset URL to a file. Tests replace it to count transfers.
    nonisolated(unsafe) static var transfer: @Sendable (URL) async -> ImageDownloadFile? = { await MarkdownImageDownload.fetch($0) }

    /// `transfer` behind `MediaFetchQueue`, in `MediaPriority` order for `key`.
    nonisolated static func queuedTransfer(key: String, url: URL) async -> ImageDownloadFile? {
        guard await MediaFetchQueue.shared.acquire(key) else { return nil }
        let file = await transfer(url)
        await MediaFetchQueue.shared.release()
        return file
    }

    private final class WeakDownload: @unchecked Sendable { weak var value: MarkdownImageDownload? }
    nonisolated private static let downloadsLock = NSLock()
    nonisolated(unsafe) private static var downloads: [String: WeakDownload] = [:]

    /// One download per source while any loader holds it, so every view and every layout pass shares its progress.
    nonisolated static func sharedDownload(_ id: String, make: () -> MarkdownImageDownload) -> MarkdownImageDownload {
        downloadsLock.withLock {
            if let live = downloads[id]?.value { return live }
            if downloads.count > 256 { downloads = downloads.filter { $0.value.value != nil } }
            let made = make()
            let box = WeakDownload()
            box.value = made
            downloads[id] = box
            return made
        }
    }

    /// Drops the shared download for `id`, or every one: the next loader fetches again.
    nonisolated static func forgetDownloads(_ id: String? = nil) {
        downloadsLock.withLock { if let id { downloads[id] = nil } else { downloads = [:] } }
    }

    /// Checks a kept copy against the server once a session: the file's revision from a fresh sign, or its ETag from a
    /// `HEAD` when the server reports no revision. A changed file leaves the cache and its views load it again.
    @discardableResult
    nonisolated static func revalidate(_ kept: Kept, key: String, entry: MediaDiskCache.Entry) async -> Task<Void, Never>? {
        let first = await MainActor.run { cacheScope == kept.scope && revalidated.insert(kept.id).inserted }
        guard first else { return nil }
        return Task.detached(priority: .utility) {
            guard let asset = await signedURL(kept.path) else { return }
            if let size = asset.size { await record(size, for: key) }
            let fresh: Bool
            if let revision = asset.revision, entry.revision != nil || entry.etag == nil {
                fresh = revision == entry.revision
            } else if let etag = entry.etag {
                guard let head = await MediaTransfer.shared.download(asset.url, method: "HEAD") else { return }
                try? FileManager.default.removeItem(at: head.file)
                guard let current = head.response.value(forHTTPHeaderField: "ETag") else { return }
                fresh = current == etag
            } else {
                fresh = true
            }
            ImageTiming.mark(fresh ? "fresh" : "stale", key)
            guard !fresh else { return }
            await kept.cache.remove(kept.id)
            forgetDownloads("\(kept.scope)|\(key)")
            await MainActor.run {
                ImageDecodeCache.remove(key)
                NotificationCenter.default.post(name: didChange, object: nil, userInfo: ["key": key])
            }
        }
    }

    static func keptURL(thread: ThreadId, item: TurnItemId) async -> URL? {
        await keptCopy?(thread, item)
    }

    /// Decodes the kept copy of an item's viewed image, nil when there is none.
    /// `sizeKey` records its natural size, so a timeline slot takes the picture's own box.
    nonisolated static func keptLoader(thread: ThreadId, item: TurnItemId, sizeKey: String? = nil) -> AsyncImageView.Loader {
        { side in
            guard let url = await keptURL(thread: thread, item: item),
                  let decoded = await decodeFile(url, side: side), !Task.isCancelled else { return nil }
            if let sizeKey { await record(decoded.natural, for: sizeKey) }
            return decoded.image
        }
    }

    /// A viewed file, then the kept copy once the file is gone.
    nonisolated static func viewedLoader(_ path: String, thread: ThreadId?, item: TurnItemId?) -> AsyncImageView.Loader {
        let file = loader(.workspaceFile(path))
        guard let thread, let item else { return file }
        let kept = keptLoader(thread: thread, item: item, sizeKey: MarkdownImageSource.workspaceFile(path).key)
        return { side in
            if let image = await file(side) { return image }
            return Task.isCancelled ? nil : await kept(side)
        }
    }

    /// A tool output loader keeps the same signed resource and downloaded file across size changes.
    /// `onFile` sees the downloaded bytes once, while the file still exists (the gallery hashes them).
    /// The 2 s grace lets a tile rebuilt while it scrolls or the list changes pick its transfer up where it was.
    nonisolated static func assetLoader(key: String, resource: JSONValue, onFile: (@Sendable (URL) async -> Void)? = nil) -> AsyncImageView.Loader {
        let download = assetDownload(key: key, resource: resource)
        let seen = OnceFlag()
        return { side in
            guard let file = await download.value() else { return nil }
            defer { withExtendedLifetime(file) {} }
            if let onFile, seen.first() { await onFile(file.url) }
            guard let decoded = await decodeFile(file.url, side: side), !Task.isCancelled else { return nil }
            await record(decoded.natural, for: key)
            return decoded.image
        }
    }

    /// One download per signed resource while anything holds it: the gallery's tile, the timeline's and a remote kept
    /// copy (`AgentImageCache.keepRemote`) of the same file share its transfer.
    nonisolated static func assetDownload(key: String, resource: JSONValue) -> MarkdownImageDownload {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let id = "asset|" + ((try? encoder.encode(resource)).map { String(decoding: $0, as: UTF8.self) } ?? key)
        return sharedDownload(id) { MarkdownImageDownload(grace: .seconds(2)) {
            guard let asset = await MediaPriority.$signingKey.withValue(key, operation: { await signAsset(resource) }) else { return nil }
            if let size = asset.size { await record(size, for: key) }
            return await queuedTransfer(key: key, url: asset.url)
        } }
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// Takes no turn of `MediaFetchQueue.signing`: the app's `assetURL` signs through `signedURL(resource:)`, which takes it.
    /// Taking one here as well held six turns while six images each waited for a second one, forever.
    static func signedURL(_ path: String) async -> SignedAsset? {
        await assetURL?(path)
    }

    /// Waits for a turn in `MediaPriority` order: a host file ranks under its `media-file:` key, anything else under
    /// `MediaPriority.signingKey`.
    public static func signedURL(resource: JSONValue) async -> SignedAsset? {
        let path = resource["_tag"]?.stringValue == "media-file" ? resource["path"]?.stringValue : nil
        let key = MediaPriority.signingKey ?? path.map { MarkdownImageSource.workspaceFile($0).key } ?? ""
        guard let resourceURL, await MediaFetchQueue.signing.acquire(key) else { return nil }
        let name = resource["path"]?.stringValue.map { ($0 as NSString).lastPathComponent } ?? ""
        ImageTiming.mark("sign", name)
        await SlowLink.roundTrip()
        let result = await resourceURL(resource)
        ImageTiming.mark("signed", name)
        await MediaFetchQueue.signing.release()
        return result
    }

    /// Runs `body` with a turn of `MediaFetchQueue.signing` taken in `MediaPriority` order for `key`, for a sign that
    /// does not go through `signedURL(resource:)`, like the app's user attachments. Nil when cancelled while waiting.
    public static func withSigningTurn<T: Sendable>(_ key: String, _ body: () async -> T?) async -> T? {
        guard await MediaFetchQueue.signing.acquire(key) else { return nil }
        let result = await body()
        await MediaFetchQueue.signing.release()
        return result
    }

    /// Runs `body` with one of `MediaFetchQueue.shared`'s download slots, in `MediaPriority` order for `key`.
    public static func withDownloadTurn<T: Sendable>(_ key: String, _ body: () async -> T?) async -> T? {
        guard await MediaFetchQueue.shared.acquire(key) else { return nil }
        let result = await body()
        await MediaFetchQueue.shared.release()
        return result
    }

    nonisolated static func download(_ url: URL, side: Int) async -> (image: CGImage, natural: CGSize)? {
        guard let file = await MarkdownImageDownload.fetch(url) else { return nil }
        defer { withExtendedLifetime(file) {} }
        return await decodeFile(file.url, side: side)
    }

    nonisolated static func decodeFile(_ url: URL, side: Int) async -> (image: CGImage, natural: CGSize)? {
        let start = ContinuousClock.now
        let decoded = await ImageDecodeWorker.shared.run {
            CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                .flatMap { decode($0, side: side) }
        }
        ImageTiming.mark("decoded", "\(url.lastPathComponent) \(side) \(ContinuousClock.now - start)")
        return decoded
    }

    /// A `data:` URL; Foundation reads base64 and percent-encoded payloads.
    nonisolated static func decodeData(_ uri: String, side: Int) async -> (image: CGImage, natural: CGSize)? {
        await ImageDecodeWorker.shared.run {
            guard let url = URL(string: uri), let data = try? Data(contentsOf: url),
                  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            return decode(source, side: side)
        }
    }

    /// A thumbnail whose longer side is at most `side` (and 4096) pixels, orientation applied, plus the natural size.
    nonisolated static func decode(_ source: CGImageSource, side: Int) -> (image: CGImage, natural: CGSize)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(4096, max(1, side)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return (image, rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h))
    }

    /// The failed slot's label (`ChatMarkdownMediaUnavailableLabel`, ChatMarkdown.tsx:1345-1357).
    // ponytail: no TriangleAlert icon before the label; add it when the slot draws its own label
    /// With the reason when it is known, like a connection without `filesystem:read` (T3 3105 4cf8243f8).
    nonisolated static func unavailableLabel(_ alt: String, detail: String? = nil) -> String {
        (["Image unavailable", alt, detail ?? ""] as [String]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// `MISSING_FILE_ACCESS_MESSAGE` (packages/client-runtime/src/state/assets.ts:89).
    public static let missingFileAccessMessage = "This connection cannot read host files. Pair again with a new link to view it."
    /// Host file keys (`media-file:<path>`) the server refused because the session lacks `filesystem:read`.
    public static var missingFileAccess: Set<String> = []

    /// Why the last signed URL for a host file failed, by `media-file:<path>` key. Set by the app.
    public static var unavailableReasons: [String: String] = [:]
    /// Shows the "Media unavailable" toast with its description. Set by the app.
    public static var onMediaUnavailable: ((_ description: String) -> Void)?

    /// The "Media unavailable" toast's description (ChatMarkdown.tsx:541-565, T3 826ef55b74). A file missing on a
    /// remote host names the host and the path the server checked (`checkedPath`, contracts assets.ts:206-212, absent
    /// on older servers). Anything else shows the error's own message.
    public static func mediaUnavailableDescription(errorTag: String?, message: String?, checkedPath: String?, path: String,
                                                   remoteHost: String?) -> String {
        if errorTag == "AssetWorkspaceAssetNotFoundError" {
            if let remoteHost { return "The file was not found on \(remoteHost) at \(checkedPath ?? path)." }
            return "Media file was not found."
        }
        return message ?? "The file could not be loaded. It may have been moved or deleted."
    }
}

/// The authored media location behind an image, for its tooltip and menu (client-runtime/src/mediaReference.ts).
public enum MediaReference: Sendable, Equatable {
    case file(path: String, relativePath: String?)
    case url(String)

    /// `mediaFileReference`: the path relative to the workspace when it lies inside it (compared lexically).
    public static func file(_ path: String, workspaceRoot: String?) -> MediaReference {
        func parts(_ p: String) -> (root: String, segments: [String], windows: Bool)? {
            let windows = FileLinks.isWindowsAbsolutePath(p) || p.hasPrefix("//")
            let normalized = windows ? p.replacingOccurrences(of: "\\", with: "/") : p
            let prefix: String
            if windows {
                guard let match = normalized.range(of: #"^(?:[a-zA-Z]:/|//[^/]+/[^/]+(?:/|$))"#, options: .regularExpression) else { return nil }
                prefix = String(normalized[match])
            } else {
                guard normalized.hasPrefix("/") else { return nil }
                prefix = "/"
            }
            var segments: [String] = []
            for segment in normalized.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false) {
                if segment.isEmpty || segment == "." { continue }
                if segment == ".." { _ = segments.popLast() } else { segments.append(String(segment)) }
            }
            var root = prefix
            if root.hasSuffix("/") { root.removeLast() }
            return (windows ? root.lowercased() : root, segments, windows)
        }
        guard let target = parts(path), let root = workspaceRoot, let workspace = parts(root),
              target.windows == workspace.windows, target.root == workspace.root, target.segments.count > workspace.segments.count,
              zip(workspace.segments, target.segments).allSatisfy({ workspace.windows ? $0.lowercased() == $1.lowercased() : $0 == $1 })
        else { return .file(path: path, relativePath: nil) }
        return .file(path: path, relativePath: target.segments.dropFirst(workspace.segments.count).joined(separator: "/"))
    }

    /// `mediaUrlReference`: only http(s) and protocol-relative URLs; a `data:` image has no address to copy.
    public static func link(_ url: String) -> MediaReference? {
        let lower = url.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || url.hasPrefix("//") else { return nil }
        return .url(url)
    }
}

/// External link favicons (ChatMarkdown.tsx:1228-1270 `MarkdownLinkFavicon`): GitHub's mark in the link color,
/// Google's favicon service for public hosts, and lucide's globe when there is no favicon or it failed.
@MainActor
enum MarkdownFavicons {
    enum Face { case brand(IconName), image(CGImage), globe, loading }

    private static var images: [String: CGImage] = [:]
    /// `failedFaviconHosts`: hosts whose favicon failed this session go straight to the globe.
    private static var failed: Set<String> = []
    private static var waiting: [String: [@MainActor () -> Void]] = [:]

    /// Force Reload: favicons and failed hosts are asked for again. Loads in flight still land.
    static func clear() { images = [:]; failed = [] }

    /// The host of an http(s) or protocol-relative link (`resolveExternalWebLinkHost`).
    nonisolated static func host(_ url: URL) -> String? {
        let raw = url.absoluteString
        let scheme = url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" || (scheme == nil && raw.hasPrefix("//")) else { return nil }
        let host = url.host ?? URL(string: "https:" + raw)?.host
        return host?.isEmpty == false ? host : nil
    }

    /// What to draw for `host` now. A host not loaded yet starts loading and calls `ready` when it settles.
    static func face(_ host: String, ready: @escaping @MainActor () -> Void) -> Face {
        let lowered = host.lowercased()
        if lowered == "github.com" || lowered.hasSuffix(".github.com") { return .brand(.brandGitHub) }
        if let image = images[lowered] { return .image(image) }
        if failed.contains(lowered) { return .globe }
        guard let url = PreviewURL.faviconURL(for: "https://" + lowered) else { return .globe }
        if waiting[lowered] != nil { waiting[lowered]!.append(ready); return .loading }
        waiting[lowered] = [ready]
        Task {
            // 14px at 2x; Google answers with a 32px PNG.
            let decoded = await MarkdownImages.download(url, side: 32)
            if let image = decoded?.image { images[lowered] = image } else { failed.insert(lowered) }
            for callback in waiting.removeValue(forKey: lowered) ?? [] { callback() }
        }
        return .loading
    }
}
