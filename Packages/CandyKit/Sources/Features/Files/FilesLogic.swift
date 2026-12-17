import Foundation
import T3Protocol

/// A workspace entry from `projects.listEntries` and `projects.searchEntries`
/// (`ProjectEntry`, packages/contracts/src/project.ts:265-270).
public struct ProjectEntry: Sendable, Equatable, Hashable {
    public var path: String
    public var isDirectory: Bool
    public var ignored: Bool
    public init(path: String, isDirectory: Bool, ignored: Bool = false) {
        self.path = path; self.isDirectory = isDirectory; self.ignored = ignored
    }

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    /// The parent folder, "" at the root.
    public var parent: String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
}

// MARK: - Preview modes

/// What the file tab shows for a path (FilePreviewPanel.tsx:1063-1068, packages/shared/src/filePreview.ts,
/// delimitedPreview.ts `filePreviewDelimiter`).
public enum FilePreviewKind: Equatable, Sendable {
    case image, video, audio, pdf, html
    case markdown
    case table(delimiter: Character)
    /// A Jupyter notebook, always rendered (`binaryPreviewKind` "ipynb", packages/shared/src/filePreview.ts at 6347).
    case notebook
    /// ZIP, TAR and gzip listings (`binaryPreviewKind` "archive").
    case archive
    /// An RTF document page (`officePreviewKind` "rtf").
    case rtf
    /// A read-only SQLite table browser (`binaryPreviewKind` "sqlite").
    case sqlite
    /// Word, Excel, PowerPoint and OpenDocument, drawn by Quick Look (`officePreviewKind` docx to odp).
    case office
    /// A font specimen (`isWorkspaceFontPreviewPath`, packages/shared/src/filePreview.ts at 6360).
    case font
    /// An EPUB reader (`officePreviewKind` "epub").
    case epub
    case text

    /// `WORKSPACE_IMAGE_PREVIEW_EXTENSIONS`.
    public static let imageExtensions = [".avif", ".gif", ".ico", ".jpeg", ".jpg", ".png", ".svg", ".webp"]
    /// `AUDIO_MIME_TYPE_BY_EXTENSION`.
    static let audioExtensions = [".mp3", ".wav", ".ogg", ".oga", ".flac", ".aac", ".m4a", ".opus", ".aiff", ".webm-audio"]
    /// `videoMimeType` (packages/shared/src/video.ts).
    static let videoExtensions = [".mp4", ".m4v", ".webm", ".mov", ".ogv"]

    public static func of(_ path: String) -> FilePreviewKind {
        let lower = path.lowercased()
        let ext = lower.lastIndex(of: ".").map { String(lower[$0...]) } ?? ""
        if videoExtensions.contains(ext) { return .video }
        if audioExtensions.contains(ext) { return .audio }
        if imageExtensions.contains(where: { lower.hasSuffix($0) }) { return .image }
        if lower.hasSuffix(".pdf") { return .pdf }
        if lower.hasSuffix(".html") || lower.hasSuffix(".htm") { return .html }
        if lower.hasSuffix(".md") || lower.hasSuffix(".mdx") { return .markdown }
        if lower.hasSuffix(".csv") { return .table(delimiter: ",") }
        if lower.hasSuffix(".tsv") { return .table(delimiter: "\t") }
        if lower.hasSuffix(".ipynb") { return .notebook }
        if Archive.handles(lower) { return .archive }
        if lower.hasSuffix(".rtf") { return .rtf }
        if SQLitePreview.handles(lower) { return .sqlite }
        if lower.hasSuffix(".epub") { return .epub }
        if [".ttf", ".otf", ".woff", ".woff2"].contains(ext) { return .font }
        if NativeFilePreviewView.isOffice(lower) { return .office }
        return .text
    }

    /// Whether a file of no richer kind is text by its name (`filePreviewKind`'s generic branch, packages/shared/src/
    /// filePreview.ts:109-126 at 6360). A binary file that isn't gets "No preview for this file" (`unsupported`).
    public static func namesText(_ path: String) -> Bool {
        let name = path.lowercased()
        let base = name.split(separator: "/").last.map(String.init) ?? name
        let ext = base.lastIndex(of: ".").map { String(base[base.index(after: $0)...]) } ?? ""
        if textExtensions.contains(ext) { return true }
        let range = NSRange(base.startIndex..., in: base)
        return textNames.contains { $0.firstMatch(in: base, range: range) != nil }
    }

    private static let textExtensions: Set<String> = Set(("txt log json jsonc json5 jsonl ndjson yaml yml toml tf tfvars hcl proto thrift capnp fbs avsc pbtxt textproto kdl ron hjson dhall prisma ini conf config cfg env csv tsv xml css scss sass less js jsx mjs cjs ts tsx mts cts py pyi pyw pxd pxi rb rake gemspec podspec ru rbs erb go rs swift kt kts java c h cc cpp hpp cxx hxx hh ipp tpp inl cs php sh bash zsh fish ksh csh tcl awk sed coffee sql graphql gql vue svelte astro r lua ex exs erl hs lhs purs lean agda idr tla clj cljs cljc edn scala sc sbt groovy fs fsi fsx ml mli elm dart nix pl pm zig jl nim cr gleam sol gd gdshader glsl vert frag wgsl hlsl metal csproj fsproj vbproj props targets sln xaml resx vb xcconfig pbxproj entitlements plist storyboard xib m mm lisp scm rkt el vim nu cmake mk mak ninja gn gni gyp gypi bp cue jsonnet libsonnet rego v sv vhd vhdl s asm f90 f f95 f03 f08 for d pas ada adb ads cob cbl cabal hrl hbs handlebars mustache njk liquid pug haml slim twig ejs eex heex leex jinja j2 diff patch srt vtt ass ics vcf tex bib rst adoc org rmd qmd typ cls sty textile pod rdoc lock properties gradle bzl bazel ps1 psm1 psd1 bat cmd rtf").split(separator: " ").map(String.init))

    // Compiled once; the patterns are T3's, matched against the lowercased base name.
    private static let textNames: [NSRegularExpression] = [
        #"^(?:\.gitmodules|\.gitconfig|\.git-blame-ignore-revs|\.mailmap|\.node-version|\.python-version|\.ruby-version|\.tool-versions|\.java-version|\.go-version|\.terraform-version|\.bazelversion|\.php-version|\.swift-version|\.bun-version|\.deno-version|\.clang-format|\.clang-tidy|\.clangd|\.swift-format|\.yamllint|\.flake8|\.htaccess|rust-toolchain|codeowners|notice|authors|contributors|changelog|build|workspace|meson\.build|configure\.ac|snakefile|earthfile|dangerfile|guardfile|capfile|cartfile|berksfile|project\.godot)$"#,
        #"^\.(?:profile|bash_(?:profile|login|logout|aliases)|zprofile|zshenv|zlog(?:in|out)|log(?:in|out))$"#,
        #"^(dockerfile|containerfile|jenkinsfile|procfile|vagrantfile|brewfile|justfile|tiltfile|caddyfile|go\.(?:mod|sum|work)|(?:gnu)?makefile|gemfile|pipfile|podfile|rakefile|fastfile|appfile|licen[cs]e(?:-[\w.-]+)?|copying|readme|\.[a-z]*ignore|\.[a-z]+rc|\.gitattributes|\.editorconfig|\.env)(\.|$)"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Media and PDFs come from a signed asset URL; their text is never read (FilePreviewPanel.tsx:1072-1083).
    public var isAsset: Bool { [.image, .video, .audio, .pdf, .archive, .rtf, .sqlite, .office, .epub, .font].contains(self) }
    /// Markdown, tables and HTML toggle between rendered and source.
    public var renderedToggle: (rendered: String, source: String)? {
        switch self {
        case .markdown: ("Show markdown source", "Show rendered markdown")
        case .table: ("Show source", "Show table")
        case .html: ("Show HTML source", "Show rendered page")
        default: nil
        }
    }
}

/// `filePreviewReadErrorMessage` (filePreviewMode.ts:13-31) for a `ProjectReadFileError.failure`.
public func filePreviewReadErrorMessage(failure: String?, operation: String?, message: String) -> String {
    switch failure {
    case "path_not_file": "The path is a directory or special file, not a regular file."
    case "binary_file": "The file is binary and cannot be displayed as text."
    case "workspace_path_outside_root": "The requested path is outside the workspace."
    case "resolved_path_outside_root": "The path resolves to a location outside the workspace."
    case "operation_failed":
        operation == "realpath-workspace-root" ? "The workspace folder could not be accessed."
            : "The file could not be accessed or read. It may be missing or inaccessible."
    default: message
    }
}

// MARK: - CSV and TSV

/// `parseDelimitedPreview` (packages/shared/src/delimitedPreview.ts): quoted delimiters, escaped
/// quotes and multiline cells; at most 100 rows, 30 columns and 2,000 characters a cell.
public enum DelimitedTable {
    /// `createCsvPreviewDetector` over a whole sample (delimitedPreview.ts at 6347, #47342, #47254):
    /// blank records are skipped, every record is compared with the header, and a quoted first field
    /// is decided by the separator after its closing quote.
    public static func csvDelimiter(_ text: String) -> Character {
        let comma: UInt16 = 0x2C, semicolon: UInt16 = 0x3B, quoteMark: UInt16 = 0x22
        enum Quote { case plain, quoted, closed }
        var headerCommas = 0, headerSemicolons = 0, commas = 0, semicolons = 0
        var inHeader = true, dataRecords = 0, hasContent = false, afterCr = false
        var quote = Quote.plain
        var fieldSeparator: UInt16?, quotedDelimiter: UInt16?
        func character(_ c: UInt16) -> Character { c == semicolon ? ";" : "," }
        func endRecord() -> UInt16? {
            let content = hasContent, recordCommas = commas, recordSemicolons = semicolons
            hasContent = false; commas = 0; semicolons = 0
            guard content else { return nil }
            if inHeader {
                inHeader = false
                headerCommas = recordCommas; headerSemicolons = recordSemicolons
                return headerSemicolons == 0 ? comma : nil
            }
            dataRecords += 1
            if recordSemicolons != headerSemicolons { return comma }
            if headerCommas == 0 || recordCommas != headerCommas { return semicolon }
            return nil
        }
        var units = text.utf16.makeIterator()
        if text.utf16.first == 0xFEFF { _ = units.next() }
        while let c = units.next() {
            if afterCr {
                afterCr = false
                if c == 0x0A { continue }
            }
            switch quote {
            case .quoted:
                hasContent = true
                if c == quoteMark { quote = .closed }
                continue
            case .closed:
                if c == quoteMark { quote = .quoted; continue }
                quote = .plain
                if fieldSeparator == nil, c == comma || c == semicolon { return character(c) }
                if c == fieldSeparator || c == 0x0D || c == 0x0A { quotedDelimiter = quotedDelimiter ?? fieldSeparator }
            case .plain: break
            }
            if c == 0x0A || c == 0x0D {
                if let delimiter = endRecord() { return character(delimiter) }
                afterCr = c == 0x0D
                fieldSeparator = nil
                continue
            }
            let recordStart = !hasContent
            hasContent = true
            if c == quoteMark, recordStart || fieldSeparator != nil { quote = .quoted; continue }
            if c == comma { commas += 1 } else if c == semicolon { semicolons += 1 }
            fieldSeparator = c == comma || c == semicolon ? c : nil
        }
        // finish(inputComplete: true)
        if inHeader || hasContent, quote != .quoted {
            if quote == .closed { quotedDelimiter = quotedDelimiter ?? fieldSeparator }
            if let delimiter = endRecord() { return character(delimiter) }
        }
        if dataRecords > 0 { return character(quotedDelimiter ?? comma) }
        if inHeader { return "," }
        return character(quotedDelimiter ?? (headerSemicolons > headerCommas ? semicolon : comma))
    }

    public static func parse(_ text: String, delimiter: Character) -> (rows: [[String]], truncated: Bool) {
        let delimiter = delimiter == "," ? csvDelimiter(text) : delimiter
        let chars = Array(text.utf16)
        let delim = delimiter.utf16.first!
        var rows: [[String]] = []
        var row: [String] = []
        var cell: [UInt16] = []
        var quoted = false
        var truncated = false
        var index = chars.first == 0xFEFF ? 1 : 0
        // The first nonblank record is the header (#47254).
        while index < chars.count, chars[index] == 0x0A || chars[index] == 0x0D { index += 1 }
        var rowStart = index
        func endCell() {
            // A cell keeps one unit past the limit, so a surrogate pair across the cut is backed off whole
            // (4928 delimitedPreview.ts:31-43, #27497).
            if cell.count > 2000 {
                var end = 2000
                if (0xD800...0xDBFF).contains(cell[end - 1]), (0xDC00...0xDFFF).contains(cell[end]) { end -= 1 }
                cell.removeSubrange(end...)
                truncated = true
            }
            if row.count < 30 { row.append(String(decoding: cell, as: UTF16.self)) } else { truncated = true }
            cell.removeAll(keepingCapacity: true)
        }
        while index < chars.count {
            let c = chars[index]
            if c == 0x22 { // "
                if quoted, index + 1 < chars.count, chars[index + 1] == 0x22 {
                    if cell.count <= 2000 { cell.append(0x22) } else { truncated = true }
                    index += 2
                    continue
                }
                if quoted || cell.isEmpty {
                    quoted.toggle()
                    index += 1
                    continue
                }
            }
            if !quoted, c == delim || c == 0x0A || c == 0x0D {
                endCell()
                if c != delim {
                    rows.append(row)
                    row = []
                    if c == 0x0D, index + 1 < chars.count, chars[index + 1] == 0x0A { index += 1 }
                    rowStart = index + 1
                    if rows.count == 100 { return (rows, truncated || index < chars.count - 1) }
                }
            } else if cell.count <= 2000 {
                cell.append(c)
            } else {
                truncated = true
            }
            index += 1
        }
        if rowStart < chars.count {
            endCell()
            rows.append(row)
        }
        return (rows, truncated || quoted)
    }
}

// MARK: - Go to file

/// `getProjectFilePickerMatches` (ProjectFilePicker.logic.ts): the server already ranked the
/// entries, so this keeps its order, drops folders and marks the first ordered subsequence of the
/// query in the name and in the path (UTF-16 offsets).
public enum FilePicker {
    public static let resultLimit = 200

    public struct Match: Equatable, Sendable {
        public var name: String
        public var nameMatches: [Int]
        public var path: String
        public var pathMatches: [Int]
    }

    /// Compiled once: `normalize` runs on every keystroke of a file search.
    private static let leadingMarks = try! NSRegularExpression(pattern: "^[@./]+")

    public static func normalize(_ query: String) -> String {
        SearchRanking.normalize(query, trimLeading: leadingMarks).filter { !$0.isWhitespace }
    }

    /// Accents only: Indic and Thai vowel signs are letters and still have to match.
    private static func isAccent(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x300...0x36F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0xFE20...0xFE2F: true
        default: false
        }
    }

    /// `foldCharacter` (6347): drops accents and reads a final sigma as a medial one (#55652).
    static func fold(_ char: String) -> String {
        var scalars = String.UnicodeScalarView(char.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !isAccent($0) })
        if let i = scalars.firstIndex(of: "ς") { scalars.replaceSubrange(i...i, with: ["σ"]) }
        return String(scalars)
    }

    /// `composedCharacters`: a letter and the marks or jamo that compose onto it (NFD が, 한) are one character.
    /// Nothing below U+0300 composes onto the character before it.
    static func composedCharacters(_ text: String) -> [String] {
        var chars: [String] = []
        for scalar in text.unicodeScalars {
            let char = String(scalar)
            if let previous = chars.last, scalar.value >= 0x300,
               (previous + char).precomposedStringWithCanonicalMapping
                != previous.precomposedStringWithCanonicalMapping + char.precomposedStringWithCanonicalMapping {
                chars[chars.count - 1] = previous + char
            } else {
                chars.append(char)
            }
        }
        return chars
    }

    /// `findMatchIndices` (6347 ProjectFilePicker.logic.ts): folds accents, maps a lowercased "İ", which grows,
    /// back to the letter it came from (#41216), and widens each highlight to whole graphemes so 👍🏽 or किताबें
    /// is never cut (#57923). Offsets are UTF-16, as the label draws them.
    static func matchIndices(_ value: String, _ queryChars: [String]) -> [Int]? {
        if queryChars.isEmpty { return [] }
        // Whole-string lowercasing keeps context rules like the Greek final sigma.
        let normalized = value.lowercased()
        if value.utf16.allSatisfy({ $0 < 0x80 }) {
            // Each folded query character must match exactly one ASCII character.
            let units = Array(normalized.utf16)
            var out: [Int] = []
            var offset = 0
            for char in queryChars {
                guard char.utf16.count == 1, let c = char.utf16.first,
                      let i = units[offset...].firstIndex(of: c) else { return nil }
                out.append(i)
                offset = i + 1
            }
            return out
        }
        var spans: [(Int, Int)] = []
        if normalized.utf16.count != value.utf16.count {
            var source = 0
            for scalar in value.unicodeScalars {
                let span = (source, source + scalar.utf16.count)
                for _ in 0..<String(scalar).lowercased().utf16.count { spans.append(span) }
                source = span.1
            }
        }
        var out: [Int] = []
        var k = 0, offset = 0
        var highlighting = false
        for char in composedCharacters(normalized) {
            let folded = fold(char)
            let length = char.utf16.count
            let start = offset < spans.count ? spans[offset].0 : offset
            let end = offset + length - 1 < spans.count ? spans[offset + length - 1].1 : offset + length
            offset += length
            // An accent has no match of its own; it joins the highlight of the letter before it.
            if !folded.isEmpty && k == queryChars.count { break }
            if folded.isEmpty ? highlighting : folded == queryChars[k] {
                var i = max(start, (out.last ?? -1) + 1)
                while i < end { out.append(i); i += 1 }
                if !folded.isEmpty { k += 1 }
                highlighting = true
            } else if !folded.isEmpty {
                highlighting = false
            }
        }
        return k == queryChars.count ? wholeGraphemes(value, out) : nil
    }

    /// `wholeGraphemes`: a bold part is shaped alone, so a highlight inside a cluster takes the whole cluster.
    static func wholeGraphemes(_ value: String, _ indices: [Int]) -> [Int] {
        guard !indices.isEmpty else { return [] }
        var bounds: [Int] = [0]
        for c in value { bounds.append(bounds.last! + c.utf16.count) }
        // The cluster holding UTF-16 offset `x`: its start and end.
        func cluster(_ x: Int) -> (Int, Int) {
            var lo = 0, hi = bounds.count - 1
            while hi - lo > 1 { let mid = (lo + hi) / 2; if bounds[mid] <= x { lo = mid } else { hi = mid } }
            return (bounds[lo], bounds[hi])
        }
        var whole: [Int] = []
        var i = 0
        while i < indices.count {
            var j = i
            while j + 1 < indices.count && indices[j + 1] == indices[j] + 1 { j += 1 }
            let from = max(cluster(indices[i]).0, (whole.last ?? -1) + 1)
            let to = cluster(indices[j]).1
            var n = from
            while n < to { whole.append(n); n += 1 }
            i = j + 1
        }
        return whole
    }

    public static func matches(_ entries: [ProjectEntry], query rawQuery: String, limit: Int = resultLimit) -> [Match] {
        guard limit > 0 else { return [] }
        let queryChars = composedCharacters(normalize(rawQuery)).map(fold).filter { !$0.isEmpty }
        var out: [Match] = []
        for entry in entries where !entry.isDirectory {
            let nameMatches = matchIndices(entry.name, queryChars)
            // The path bolds the name's match, not the first letters it finds across folder names (#57924).
            let shift = entry.path.utf16.count - entry.name.utf16.count
            let pathMatches = nameMatches.map { $0.map { $0 + shift } } ?? matchIndices(entry.path, queryChars)
            out.append(Match(name: entry.name, nameMatches: nameMatches ?? [], path: entry.path, pathMatches: pathMatches ?? []))
            if out.count >= limit { break }
        }
        return out
    }
}

// MARK: - Breadcrumbs

/// `fileBreadcrumbs`, `fileBreadcrumbChildren` and `fileBreadcrumbParent` (components/files/filePath.ts).
public enum FileBreadcrumbs {
    public struct Crumb: Equatable, Sendable {
        public enum Kind: Sendable { case project, directory, file }
        public var label: String
        public var path: String
        public var kind: Kind
    }

    public static func crumbs(projectName: String, path: String) -> [Crumb] {
        let host = path.hasPrefix("/")
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        var out: [Crumb] = host ? [Crumb(label: "/", path: "/", kind: parts.isEmpty ? .file : .directory)] : [Crumb(label: projectName, path: "", kind: .project)]
        for (i, part) in parts.enumerated() {
            out.append(Crumb(label: part, path: (host ? "/" : "") + parts[...i].joined(separator: "/"),
                             kind: i == parts.count - 1 ? .file : .directory))
        }
        return out
    }

    /// A folder's direct children, folders first, then by name with numbers compared as numbers.
    public static func children(_ entries: [ProjectEntry], of directory: String) -> [ProjectEntry] {
        let prefix = directory.isEmpty ? "" : directory + "/"
        return entries.filter { e in
            guard e.path.hasPrefix(prefix) else { return false }
            let rest = e.path.dropFirst(prefix.count)
            return !rest.isEmpty && !rest.contains("/")
        }.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.compare(b.name, options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    public static func parent(_ directory: String) -> String? {
        guard !directory.isEmpty else { return nil }
        return directory.lastIndex(of: "/").map { String(directory[..<$0]) } ?? ""
    }
}

// MARK: - Line reveal

/// `clampFileLine` (FilePreviewPanel.tsx:381-393): CR, LF and CRLF each end a line.
public func clampFileLine(_ contents: String, _ requested: Int) -> Int {
    var count = 1
    var previousCR = false
    for c in contents.utf16 {
        if c == 0x0A { if !previousCR { count += 1 }; previousCR = false }
        else if c == 0x0D { count += 1; previousCR = true }
        else { previousCR = false }
    }
    return min(max(1, requested), count)
}

// MARK: - Saving

/// `FileSaveCoordinator` (components/files/fileSaveCoordinator.ts): debounced autosave, one write
/// at a time, newest contents win. A write that finishes after newer edits schedules the next one
/// for the rest of the debounce; `pending` turns false only when the newest revision is confirmed.
/// `onConfirmed` returning false (another editor holds newer unsaved text) keeps it pending.
@MainActor
public final class FileSaveCoordinator {
    /// `FILE_SAVE_DEBOUNCE_MS`.
    public static let debounce: TimeInterval = 0.5

    public let debounceInterval: TimeInterval
    private let persist: @MainActor (String) async -> Bool
    private let onPendingChange: (Bool) -> Void
    private let onConfirmed: (String) -> Bool
    private let canPersist: () -> Bool
    private var timer: Task<Void, Never>?
    private var latestContents = ""
    private var latestRevision = 0
    private var confirmedRevision = 0
    private var lastChangeAt = Date.distantPast
    private var saving = false
    private var disposed = false
    private var flushing = false
    /// Set when the editor flushes or closes during a write, so a failed write of the newest draft is retried once
    /// (6347 fileSaveCoordinator.ts, #46896, #48140).
    private var retryFailedWrite = false

    public init(debounce: TimeInterval = FileSaveCoordinator.debounce, canPersist: @escaping () -> Bool = { true },
                persist: @escaping @MainActor (String) async -> Bool, onPendingChange: @escaping (Bool) -> Void,
                onConfirmed: @escaping (String) -> Bool = { _ in true }) {
        debounceInterval = debounce
        self.persist = persist; self.onPendingChange = onPendingChange
        self.onConfirmed = onConfirmed; self.canPersist = canPersist
    }

    public var hasUnsaved: Bool { latestRevision != confirmedRevision }

    public func change(_ contents: String) {
        guard !disposed else { return }
        latestContents = contents
        latestRevision += 1
        lastChangeAt = Date()
        // An edit after a flush debounces again (#58094).
        flushing = false
        retryFailedWrite = false
        onPendingChange(true)
        schedule(debounceInterval)
    }

    /// Writes the newest contents now and stays the file's writer: later edits queue behind it.
    public func flush() {
        guard !disposed else { return }
        timer?.cancel()
        timer = nil
        flushing = true
        retryFailedWrite = saving
        Task { await persistLatest() }
    }

    /// Flushes the newest contents now (the tab closes or the thread changes).
    public func dispose() {
        disposed = true
        timer?.cancel()
        timer = nil
        retryFailedWrite = saving
        if latestRevision > 0 { Task { await persistLatest() } }
    }

    private func schedule(_ delay: TimeInterval) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.persistLatest()
        }
    }

    func persistLatest() async {
        guard !saving else { return }
        guard latestRevision != confirmedRevision, canPersist() else { flushing = false; retryFailedWrite = false; return }
        saving = true
        let contents = latestContents, revision = latestRevision
        let succeeded = await persist(contents)
        var confirmed = false
        if succeeded {
            confirmedRevision = revision
            confirmed = onConfirmed(contents)
        }
        saving = false
        let wroteLatest = revision == latestRevision
        let retry = retryFailedWrite && !succeeded && wroteLatest
        // Keep the retry for the newest draft when an older write finished first.
        if wroteLatest { retryFailedWrite = false }
        if wroteLatest && !retry {
            if confirmed { onPendingChange(false) }
            flushing = false
            return
        }
        let remaining = max(0, debounceInterval - Date().timeIntervalSince(lastChangeAt))
        if disposed || flushing { await persistLatest() } else { schedule(remaining) }
    }
}

/// T3 3814 contracts/assets.ts:25-29 and FilePreviewPanel.tsx:1356-1374. The server sends
/// no capability for arbitrary media downloads, so older and unknown versions retain their text error.
public enum FileAssetRules {
    public static func binaryResource(version: String?, threadId: String, path: String) -> JSONValue? {
        guard let version, let parsed = T3Version(version), parsed >= T3Version("0.1.4-nightly.20261028.3814")! else { return nil }
        return .object(["_tag": .string("media-file"), "threadId": .string(threadId), "path": .string(path), "disposition": .string("attachment")])
    }
}

/// The caps on a file read in full past the 1 MB preview (5258 largeTextProtocol.ts:8-11, fb4558d77d #40631).
public enum FullFileText {
    /// `FULL_TEXT_MAX_BYTES`.
    public static let maxBytes = 64 * 1024 * 1024
    /// `RENDERED_MAX_LINES`.
    public static let maxLines = 1_200_000
    /// Lines as `countLineBreaks` + 1: CR, LF and CRLF each end a line (6347 fullFileText.ts, #47453).
    public static func lineCount(_ data: Data) -> Int {
        data.withUnsafeBytes { raw in
            var lines = 1, prevCR = false
            for byte in raw {
                if byte == 0x0D || (byte == 0x0A && !prevCR) { lines += 1 }
                prevCR = byte == 0x0D
            }
            return lines
        }
    }
}
