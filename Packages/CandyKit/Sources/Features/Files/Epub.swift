import Foundation

/// An EPUB's reading order, table of contents and files (`openEpub`, epubPreview.ts at 6347). The book stays a ZIP
/// in memory through `Archive`, which drops entries whose path would leave the book and stops at T3's entry count,
/// entry size and expanded size limits. Chapters render from the book's own files, as served by `resource`.
public struct Epub: Sendable {
    public struct Chapter: Equatable, Sendable {
        public var path: String
        public var mime: String
        public var linear: Bool
    }
    public struct Location: Equatable, Hashable, Sendable {
        public var index: Int
        public var anchor: String?
        public init(index: Int, anchor: String? = nil) { self.index = index; self.anchor = anchor }
    }
    public struct Entry: Equatable, Sendable {
        public var location: Location
        public var title: String
    }

    /// `previewFailureMessages.ts` at 6347.
    public enum Failure: Error, Equatable {
        case tooLarge, archive(Archive.Failure), drm, noPackage, chapterCount, noChapters
        public var message: String {
            switch self {
            case .tooLarge: "This file is too large to preview."
            case .archive(let failure): failure.message
            case .drm: "This ebook requires a reader that supports its DRM."
            case .noPackage: "This EPUB has no readable package."
            case .chapterCount: "This EPUB has no chapters or too many chapters to preview."
            case .noChapters: "This EPUB has no readable chapters or image pages."
            }
        }
    }

    public let chapters: [Chapter]
    /// The table of contents, from the nav document or else the NCX, at most 4,096 entries.
    public let contents: [Entry]
    /// The first linear chapter.
    public let first: Int
    /// `page-progression-direction="rtl"`: the chapter arrows swap.
    public let rtl: Bool
    private let archive: Archive
    private let titles: [Int: String]

    static let xhtmlTypes: Set<String> = ["application/xhtml+xml", "text/html", "application/xml", "text/xml"]
    static let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/svg+xml", "image/avif"]

    public static func open(_ data: Data) throws(Failure) -> Epub {
        let archive: Archive
        do throws(Archive.Failure) { archive = try Archive.open(data, name: "book.epub") } catch { throw .archive(error) }
        let paths = Set(archive.entries.map(\.path))
        if paths.contains("META-INF/license.lcpl") { throw .drm }
        func xml(_ path: String) -> XMLElement? {
            // 8 MB per XML file (`readXmlText`); external entities never load.
            guard let bytes = try? archive.entry(path), bytes.count <= 8 * 1024 * 1024 else { return nil }
            return (try? XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever]))?.rootElement()
        }
        if let encryption = xml("META-INF/encryption.xml") {
            // Font obfuscation is no DRM; any other algorithm is.
            let allowed = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
            for method in encryption.descendants("EncryptionMethod") where !allowed.contains(method.attr("Algorithm") ?? "") { throw .drm }
        }
        guard let container = xml("META-INF/container.xml"),
              let full = container.descendants("rootfile").first?.attr("full-path"),
              let rootfile = Self.resolve(base: "", href: full).path, let package = xml(rootfile) else { throw .noPackage }
        let spine = package.descendants("spine").first
        let refs = spine?.descendants("itemref") ?? []
        guard !refs.isEmpty, refs.count <= 4096 else { throw .chapterCount }
        var manifest: [String: XMLElement] = [:]
        for item in package.descendants("item") { if let id = item.attr("id"), manifest[id] == nil { manifest[id] = item } }
        func source(_ id: String?) -> (path: String, mime: String)? {
            var id = id, seen = Set<String>()
            // A spine item the reader can't show names a fallback in the manifest.
            while let current = id, !seen.contains(current), let item = manifest[current] {
                seen.insert(current)
                let mime = (item.attr("media-type") ?? "").lowercased()
                if let path = Self.resolve(base: rootfile, href: item.attr("href") ?? "").path, paths.contains(path),
                   xhtmlTypes.contains(mime) || imageTypes.contains(mime) { return (path, mime) }
                id = item.attr("fallback")
            }
            return nil
        }
        let chapters = refs.compactMap { ref -> Chapter? in
            source(ref.attr("idref")).map { Chapter(path: $0.path, mime: $0.mime, linear: ref.attr("linear") != "no") }
        }
        guard !chapters.isEmpty else { throw .noChapters }
        var index: [String: Int] = [:]
        for (i, chapter) in chapters.enumerated() where index[chapter.path] == nil { index[chapter.path] = i }

        var contents: [Entry] = []
        var seen = Set<Location>()
        var titles: [Int: String] = [:]
        func add(base: String, href: String?, title: String?) {
            guard let href, let title = title.flatMap(Self.shortTitle), let location = Self.location(base: base, href: href, chapters: index) else { return }
            guard contents.count < 4096, seen.insert(location).inserted else { return }
            contents.append(Entry(location: location, title: title))
            if titles[location.index] == nil { titles[location.index] = title }
        }
        let nav = manifest.values.first { ($0.attr("properties") ?? "").split(separator: " ").contains("nav") }
        let ncx = spine?.attr("toc").flatMap { manifest[$0] }
        if let nav, let path = Self.resolve(base: rootfile, href: nav.attr("href") ?? "").path, let root = xml(path),
           let toc = root.descendants("nav").first(where: { ($0.attr("epub:type") ?? $0.attr("type") ?? "").split(separator: " ").contains("toc") }) {
            for link in toc.descendants("a") {
                add(base: path, href: link.attr("href"), title: link.attr("aria-label") ?? link.stringValue ?? link.attr("title"))
            }
        }
        if contents.isEmpty, let ncx, let path = Self.resolve(base: rootfile, href: ncx.attr("href") ?? "").path, let root = xml(path) {
            for point in root.descendants("navPoint") {
                let children = point.children?.compactMap { $0 as? XMLElement } ?? []
                add(base: path, href: children.first { $0.localName == "content" }?.attr("src"),
                    title: children.first { $0.localName == "navLabel" }?.stringValue)
            }
        }
        let first = chapters.firstIndex(where: \.linear) ?? 0
        return Epub(chapters: chapters, contents: contents, first: first, rtl: spine?.attr("page-progression-direction") == "rtl",
                    archive: archive, titles: titles)
    }

    /// The chapter's title from the table of contents, else `Chapter N`.
    public func title(_ index: Int) -> String { titles[index] ?? "Chapter \(index + 1)" }

    /// The table of contents plus every chapter it leaves out, in reading order (EpubViewer.tsx `options`).
    public var options: [Entry] {
        let named = Set(contents.map(\.location.index))
        let rest = chapters.indices.filter { !named.contains($0) }.map { Entry(location: Location(index: $0), title: title($0)) }
        return (contents + rest).enumerated().sorted { a, b in
            a.element.location.index != b.element.location.index ? a.element.location.index < b.element.location.index : a.offset < b.offset
        }.map(\.element)
    }

    public func previous(_ index: Int) -> Int? { chapters.indices.last { $0 < index && chapters[$0].linear } }
    public func next(_ index: Int) -> Int? { chapters.indices.first { $0 > index && chapters[$0].linear } }

    /// A file of the book by its path inside it, at most 10 MB.
    public func resource(_ path: String) throws(Archive.Failure) -> Data { try archive.entry(path) }

    /// Where a link in `base` goes: a chapter and an anchor, or nil when it leaves the reading order.
    public func location(base: String, href: String) -> Location? {
        var index: [String: Int] = [:]
        for (i, chapter) in chapters.enumerated() where index[chapter.path] == nil { index[chapter.path] = i }
        return Self.location(base: base, href: href, chapters: index)
    }

    static func location(base: String, href: String, chapters: [String: Int]) -> Location? {
        let resolved = resolve(base: base, href: href)
        guard let path = resolved.path, let index = chapters[path] else { return nil }
        return Location(index: index, anchor: resolved.anchor)
    }

    /// `localPath`: `href` against the folder of `base`, inside the book, with its fragment apart. An absolute URL,
    /// or a path that climbs out of the book, has no path.
    static func resolve(base: String, href: String) -> (path: String?, anchor: String?) {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        var raw = String(parts.first ?? "")
        if let query = raw.firstIndex(of: "?") { raw = String(raw[..<query]) }
        let fragment = parts.count > 1 ? String(parts[1]) : nil
        let anchor = fragment.flatMap { $0.isEmpty ? nil : ($0.removingPercentEncoding ?? $0) }
        if raw.isEmpty { return (base.isEmpty ? nil : base, anchor) }
        if raw.hasPrefix("/") || raw.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil { return (nil, anchor) }
        let decoded = raw.removingPercentEncoding ?? raw
        var stack = base.split(separator: "/").map(String.init)
        if !stack.isEmpty { stack.removeLast() }
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { guard !stack.isEmpty else { return (nil, anchor) }; stack.removeLast(); continue }
            stack.append(String(part))
        }
        guard !stack.isEmpty else { return (nil, anchor) }
        return (Archive.safePath(stack.joined(separator: "/")), anchor)
    }

    /// One line of at most 300 characters, or nil when blank.
    static func shortTitle(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(300))
    }

    /// The Content-Type a book's file is served with, from its extension.
    static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "xhtml", "xht", "xml", "opf", "ncx": "application/xhtml+xml"
        case "html", "htm": "text/html"
        case "css": "text/css"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "svg": "image/svg+xml"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        case "mp3": "audio/mpeg"
        case "m4a", "mp4": "audio/mp4"
        default: "application/octet-stream"
        }
    }
}

private extension XMLElement {
    /// Elements under this one with the local name `name`, any namespace.
    func descendants(_ name: String) -> [XMLElement] {
        var found: [XMLElement] = []
        var stack: [XMLElement] = [self]
        while let node = stack.popLast() {
            if node.localName == name { found.append(node) }
            stack.append(contentsOf: (node.children ?? []).reversed().compactMap { $0 as? XMLElement })
        }
        return found
    }
    func attr(_ name: String) -> String? {
        attribute(forName: name)?.stringValue ?? attributes?.first { $0.localName == name || $0.name == name }?.stringValue
    }
}
