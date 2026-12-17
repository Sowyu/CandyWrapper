import Foundation

/// An EPUB's reading order, table of contents and files (`openEpub`, epubPreview.ts at 6347). The book stays a ZIP
/// in memory through `Archive`, which drops entries whose path would leave the book and stops at T3's entry count,
/// entry size and expanded size limits. Chapters render from the book's own files, as served by `resource`.
public struct Epub: Sendable {
    public struct Chapter: Equatable, Sendable {
        public var path: String
        public var mime: String
        public var linear: Bool
        /// The SMIL media overlay that reads this chapter aloud.
        public var narration: String? = nil
    }
    /// `EpubNarrationCue`: a stretch of a book's audio file and the element it reads.
    public struct Cue: Equatable, Sendable {
        public var audio: String
        public var begin: Double
        public var end: Double?
        public var anchor: String?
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
    /// Chapter by path: spine item paths, then the files they render.
    private let index: [String: Int]

    static let xhtmlTypes: Set<String> = ["application/xhtml+xml", "text/html", "application/xml", "text/xml"]
    static let imageTypes: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/svg+xml", "image/avif"]

    public static func open(_ data: Data, allowLarge: Bool = false) throws(Failure) -> Epub {
        let archive: Archive
        do throws(Archive.Failure) { archive = try Archive.open(data, name: "book.epub", allowLarge: allowLarge) } catch { throw .archive(error) }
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
        func source(_ id: String?) -> (path: String, mime: String, narration: String?)? {
            var id = id, seen = Set<String>()
            // A spine item the reader can't show names a fallback in the manifest.
            while let current = id, !seen.contains(current), let item = manifest[current] {
                seen.insert(current)
                let mime = Self.normalizedMime(item.attr("media-type"))
                if let path = Self.resolve(base: rootfile, href: item.attr("href") ?? "").path, paths.contains(path),
                   xhtmlTypes.contains(mime) || imageTypes.contains(mime) {
                    let overlay = item.attr("media-overlay").flatMap { manifest[$0] }
                    let narration = Self.normalizedMime(overlay?.attr("media-type")) == "application/smil+xml"
                        ? overlay.flatMap { Self.resolve(base: rootfile, href: $0.attr("href") ?? "").path } : nil
                    return (path, mime, narration)
                }
                id = item.attr("fallback")
            }
            return nil
        }
        var spinePaths: [String?] = []
        let chapters = refs.compactMap { ref -> Chapter? in
            guard let found = source(ref.attr("idref")) else { return nil }
            spinePaths.append(ref.attr("idref").flatMap { manifest[$0] }.flatMap { Self.resolve(base: rootfile, href: $0.attr("href") ?? "").path })
            return Chapter(path: found.path, mime: found.mime, linear: ref.attr("linear") != "no", narration: found.narration)
        }
        guard !chapters.isEmpty else { throw .noChapters }
        // A link to a spine item reaches the chapter its fallback renders (#48740): spine paths first, then sources.
        var index: [String: Int] = [:]
        for (i, path) in spinePaths.enumerated() { if let path, index[path] == nil { index[path] = i } }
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
                let title = (link.attr("aria-label").flatMap(Self.shortTitle) ?? Self.shortTitle(Self.labelText(link)))
                    ?? link.attr("title").flatMap(Self.shortTitle)
                add(base: path, href: link.attr("href"), title: title)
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
                    archive: archive, titles: titles, index: index)
    }

    /// `normalizeImageMime`: media types compare case-insensitively, and `image/jpg` is JPEG (#52589, #57351).
    static func normalizedMime(_ mime: String?) -> String {
        let lower = (mime ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return lower == "image/jpg" ? "image/jpeg" : lower
    }

    /// What the page shows of a contents label or heading (`navLabelText`, 6360 epubPreview.ts:280-292): a line break
    /// is a space, an `epub:switch` its MathML or SVG case or else its default, ruby keeps its reading in brackets, an
    /// image its alt text or title, and what the page never shows (scripts, styles, MathML annotations, SVG metadata
    /// and descriptions) is left out (#57102, #57016, #53077, #53035, #52963, #52749, #52720, #52660).
    static func labelText(_ node: XMLNode) -> String {
        guard let element = node as? XMLElement else { return node.kind == .text ? node.stringValue ?? "" : "" }
        let name = element.name ?? "", local = element.localName ?? name
        if name == "br" { return " " }
        if name == "epub:switch" { return switchBranch(element)?.children?.map(labelText).joined() ?? "" }
        if name == "ruby" { return rubyText(element) }
        if ["head", "script", "style", "iframe", "embed", "foreignObject", "annotation", "annotation-xml", "template", "noscript",
            "metadata", "desc"].contains(local) { return "" }
        if name == "img" {
            let alt = element.attr("alt") ?? ""
            return alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? element.attr("title") ?? "" : alt
        }
        return element.children?.map(labelText).joined() ?? ""
    }

    /// `switchBranch`: the first `epub:case` for MathML or SVG with no required modules, else `epub:default`.
    static func switchBranch(_ element: XMLElement) -> XMLElement? {
        // The OPS namespace may go by any prefix, like `ops:case`.
        let children = element.children?.compactMap { $0 as? XMLElement }.filter { $0.uri == "http://www.idpf.org/2007/ops" || $0.name?.hasPrefix("epub:") == true } ?? []
        return children.first { child in
            guard child.localName == "case", (child.attr("required-modules") ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            let required = (child.attr("required-namespace") ?? "").trimmingCharacters(in: .whitespaces)
            return required == "http://www.w3.org/1998/Math/MathML" || required == "http://www.w3.org/2000/svg"
        } ?? children.first { $0.localName == "default" }
    }

    /// The two parts of T3's chapter `render` (6360 epubPreview.ts:950-985) that WebKit would get wrong from the book's
    /// own XHTML: an `epub:switch` shows only its chosen branch (#52791), and an `object` holding an image, by a data
    /// URL or a file of the book, becomes an `img`, since the page policy keeps `object-src 'none'` (#52797). Any other
    /// chapter, and one that doesn't parse, is served as it is.
    static func rewriteChapter(_ data: Data) -> Data {
        guard data.count <= 8 * 1024 * 1024, data.range(of: Data("switch".utf8)) != nil || data.range(of: Data("object".utf8)) != nil,
              let document = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace, .nodePreserveCDATA]),
              (document.dtd?.childCount ?? 0) == 0, let root = document.rootElement() else { return data }
        let ops = "http://www.idpf.org/2007/ops", xhtml = "http://www.w3.org/1999/xhtml"
        var switches: [XMLElement] = [], objects: [XMLElement] = []
        var stack: [XMLElement] = [root]
        while let element = stack.popLast() {
            let uri = element.uri ?? ""
            if uri == ops, element.localName == "switch" { switches.append(element) }
            // MathML and SVG have no object element of their own to keep.
            if element.localName == "object", uri.isEmpty || uri == xhtml { objects.append(element) }
            stack.append(contentsOf: (element.children ?? []).reversed().compactMap { $0 as? XMLElement })
        }
        guard !switches.isEmpty || !objects.isEmpty else { return data }
        for element in switches {
            guard let parent = element.parent as? XMLElement else { continue }
            let branch = switchBranch(element)?.children ?? []
            branch.forEach { $0.detach() }
            let at = element.index
            element.detach()
            parent.insertChildren(branch, at: at)
        }
        for object in objects where object.rootDocument === document {
            guard let parent = object.parent as? XMLElement else { continue }
            let source = (object.attr("data") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let type = normalizedMime(object.attr("type"))
            guard type.isEmpty || imageTypes.contains(type) else { continue }
            if source.lowercased().hasPrefix("data:") {
                let header = source.prefix { $0 != "," }.lowercased()
                let declared = normalizedMime(String(header.dropFirst(5).prefix { $0 != ";" }))
                guard imageTypes.contains(declared) else { continue }
            } else {
                guard !source.isEmpty, imageTypes.contains(mime(String(source.prefix { $0 != "#" && $0 != "?" }))) else { continue }
            }
            let image = XMLElement(name: "img", uri: object.uri)
            for name in ["id", "class", "style", "title", "width", "height", "lang", "xml:lang", "dir", "role", "aria-label"] {
                if let value = object.attribute(forName: name)?.stringValue { image.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode) }
            }
            let alt = object.attr("alt") ?? shortTitle(labelText(object)) ?? ""
            image.addAttribute(XMLNode.attribute(withName: "alt", stringValue: alt) as! XMLNode)
            image.addAttribute(XMLNode.attribute(withName: "src", stringValue: source) as! XMLNode)
            parent.replaceChild(at: object.index, with: image)
        }
        return document.xmlData(options: [.nodePreserveWhitespace, .nodePreserveCDATA])
    }

    /// `rubyText` (documentPreviewXml.ts:169-185): a reading goes in brackets unless the book gives `rp` brackets.
    static func rubyText(_ ruby: XMLElement) -> String {
        let children = ruby.children ?? []
        let parts = children.filter { !($0.kind == .text && ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        let place = Dictionary(parts.enumerated().map { (ObjectIdentifier($1), $0) }, uniquingKeysWith: { a, _ in a })
        return children.map { child in
            let value = labelText(child)
            let name = (child as? XMLElement)?.name
            let rtc = name == "rtc"
            guard name == "rt" || rtc, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return value }
            if rtc, (child.children ?? []).contains(where: { ($0 as? XMLElement)?.name == "rp" }) { return value }
            let at = place[ObjectIdentifier(child)] ?? 0
            let before = at > 0 && (parts[at - 1] as? XMLElement)?.name == "rp"
            let after = at + 1 < parts.count && (parts[at + 1] as? XMLElement)?.name == "rp"
            return (rtc ? before && after : before || after) ? value : "(\(value))"
        }.joined()
    }

    /// A chapter's own title, for one the contents leave unnamed: its head's `title`, else its first `h1`
    /// (EpubViewer.tsx `chapterLabel`, #43747). Read from the chapter's file, at most 8 MB.
    public func pageTitle(_ index: Int) -> String? {
        guard chapters.indices.contains(index), case let chapter = chapters[index], Self.xhtmlTypes.contains(chapter.mime),
              let bytes = try? archive.entry(chapter.path), bytes.count <= 8 * 1024 * 1024,
              let root = (try? XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever]))?.rootElement() else { return nil }
        let head = root.descendants("head").first
        let candidates = (head?.descendants("title") ?? []) + (root.descendants("body").first ?? root).descendants("h1")
        return candidates.lazy.compactMap { Self.shortTitle(Self.labelText($0)) }.first
    }

    /// The chapter's title from the table of contents, else `Chapter N`.
    public func title(_ index: Int) -> String { titles[index] ?? "Chapter \(index + 1)" }

    /// The table of contents plus every chapter it leaves out, in reading order (EpubViewer.tsx `options`).
    public var options: [Entry] { options(page: nil) }

    /// `page` is the open chapter's own title, which names it when the contents don't.
    public func options(page: (index: Int, title: String)?) -> [Entry] {
        let named = Set(contents.map(\.location.index))
        let rest = chapters.indices.filter { !named.contains($0) }.map { i in
            Entry(location: Location(index: i), title: titles[i] ?? (page?.index == i ? page?.title : nil) ?? title(i))
        }
        return (contents + rest).enumerated().sorted { a, b in
            a.element.location.index != b.element.location.index ? a.element.location.index < b.element.location.index : a.offset < b.offset
        }.map(\.element)
    }

    public func previous(_ index: Int) -> Int? { chapters.indices.last { $0 < index && chapters[$0].linear } }
    public func next(_ index: Int) -> Int? { chapters.indices.first { $0 > index && chapters[$0].linear } }

    /// A file of the book by its path inside it, at most 10 MB.
    public func resource(_ path: String) throws(Archive.Failure) -> Data { try archive.entry(path) }

    /// `narration` (6360 epubPreview.ts:794-819): the chapter's read-aloud cues from its media overlay, at most 4,096,
    /// keeping only pars that read this chapter from an audio file inside the book.
    public func narration(_ index: Int) -> [Cue] {
        guard chapters.indices.contains(index), let smil = chapters[index].narration, let data = try? archive.entry(smil),
              let overlay = try? XNode.parse(data) else { return [] }
        let path = chapters[index].path
        let files = Set(archive.entries.map(\.path))
        var cues: [Cue] = []
        for par in overlay.find("smil:par").prefix(4096) {
            let target = par.children.first { $0.name == "smil:text" }?.attrs["src"]
            guard let target, let audio = par.children.first(where: { $0.name == "smil:audio" }) else { continue }
            let text = Self.resolve(base: smil, href: target)
            guard text.path == path else { continue }
            let begin = EpubMedia.mediaTime(audio.attrs["clipBegin"]) ?? 0
            let end = EpubMedia.mediaTime(audio.attrs["clipEnd"])
            if let end, end <= begin { continue }
            guard let file = Self.resolve(base: smil, href: audio.attrs["src"] ?? "").path, files.contains(file) else { continue }
            cues.append(Cue(audio: file, begin: begin, end: end, anchor: text.anchor))
        }
        return cues
    }

    /// Where a link in `base` goes: a chapter and an anchor, or nil when it leaves the reading order.
    public func location(base: String, href: String) -> Location? {
        Self.location(base: base, href: href, chapters: index)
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

    /// `shortTitle` (6360 epubPreview.ts:260-268): one line of at most 120 UTF-16 units, cut between whole characters so
    /// a flag or joined emoji is never halved (#52949), or nil when blank.
    static func shortTitle(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var out = "", units = 0
        for character in line {
            units += character.utf16.count
            if units > 120 { break }
            out.append(character)
        }
        return out.isEmpty ? nil : out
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
        case "ttml", "dfxp": "application/ttml+xml"
        case "vtt": "text/vtt"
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
