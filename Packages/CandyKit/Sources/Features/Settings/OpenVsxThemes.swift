import Compression
import CryptoKit
import DesignSystem
import Foundation

/// Community themes from Open VSX (apps/web/src/openVsxThemes.ts at 6360). Only palette data comes out of a package:
/// its manifest, the theme files it names and their includes. Every download, archive entry and file has a cap, and the
/// package must match its published SHA-256.
enum OpenVsxThemes {
    struct Extension: Equatable, Sendable {
        var id: String, collectionId: String, name: String, publisher: String, description: String
        var downloadCount: Double, iconURL: URL?, sourceURL: URL?
        var manifestURL: URL, sha256URL: URL, vsixURL: URL
        var version: String, license: String
    }

    enum Sort: String, CaseIterable, Sendable {
        case downloadCount, rating, timestamp, relevance
        var label: String {
            switch self {
            case .downloadCount: "Most downloaded"
            case .rating: "Best rated"
            case .timestamp: "Newest"
            case .relevance: "Most relevant"
            }
        }
    }

    struct Failure: LocalizedError, Equatable {
        var message: String
        var errorDescription: String? { message }
    }

    /// GETs (or HEADs) a URL and returns its status, Content-Length and at most `limit` bytes; more fails with `tooLarge`.
    typealias Fetch = @Sendable (_ url: URL, _ head: Bool, _ limit: Int, _ tooLarge: String) async throws -> (status: Int, length: Int?, body: Data)

    static let maxVsixBytes = 20 * 1024 * 1024
    static let maxSearchBytes = 512 * 1024
    static let maxDetailBytes = 256 * 1024
    static let maxManifestBytes = 256 * 1024
    static let maxThemeBytes = 256 * 1024
    static let maxZipEntries = 5_000
    static let maxUncompressedBytes = 100 * 1024 * 1024
    static let maxCompressionRatio = 200
    static let maxThemesPerExtension = 40
    static let maxIncludeDepth = 8
    static let maxPackagePathLength = 1_024
    static let maxColorValueLength = 128
    static let searchTimeout: TimeInterval = 10

    static let supportedLicenses: Set<String> = ["0BSD", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "CC0-1.0", "ISC", "MIT", "MPL-2.0", "Unlicense"]
    /// `USED_WORKBENCH_COLORS`: the VS Code colors the palette is built from; the rest of a theme is dropped.
    static let usedWorkbenchColors: Set<String> = [
        "activityBar.background", "activityBarBadge.background", "badge.background", "button.background", "button.foreground",
        "contrastBorder", "descriptionForeground", "disabledForeground", "dropdown.background", "dropdown.border",
        "editor.background", "editor.foreground", "editor.findMatchBackground", "editor.findMatchForeground",
        "editor.findMatchHighlightBackground", "editor.findMatchHighlightForeground", "editor.selectionBackground",
        "editorCursor.foreground", "editorError.foreground", "editorGroup.border", "editorPane.background",
        "editorWarning.foreground", "editorWidget.background", "errorForeground", "focusBorder", "foreground",
        "input.background", "input.border", "input.placeholderForeground", "list.activeSelectionBackground",
        "list.hoverBackground", "list.inactiveSelectionBackground", "menu.background", "panel.background", "panel.border",
        "progressBar.background", "quickInput.background", "scrollbarSlider.background", "sideBar.background",
        "sideBar.border", "sideBar.foreground", "terminal.background", "terminal.foreground", "terminal.selectionBackground",
        "terminalCursor.foreground", "textCodeBlock.background", "textLink.foreground",
    ]

    // MARK: Network

    static let liveFetch: Fetch = { url, head, limit, tooLarge in
        var request = URLRequest(url: url, timeoutInterval: searchTimeout)
        if head { request.httpMethod = "HEAD" }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let http = response as? HTTPURLResponse
        let length = http.flatMap { $0.value(forHTTPHeaderField: "Content-Length") }.flatMap { Int($0) }
        guard !head, (200..<300).contains(http?.statusCode ?? 0) else { return (http?.statusCode ?? 0, length, Data()) }
        if let length, length > limit { throw Failure(message: tooLarge) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw Failure(message: tooLarge) }
        }
        return (http?.statusCode ?? 0, length, data)
    }

    // MARK: Search

    static func hashHex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func shortHash(_ value: String) -> String { String(hashHex(Data(value.utf8)).prefix(12)) }
    static func themeId(extension id: String, source: String) -> String { "ovx-theme-" + shortHash("\(id):\(source)") }
    static func collectionId(_ extensionId: String) -> String {
        let normalized = "open-vsx:" + extensionId.lowercased()
        return normalized.wholeMatch(of: #/[a-z0-9][a-z0-9.:-]{0,127}/#) != nil ? normalized : "open-vsx:" + shortHash(extensionId)
    }

    static func trustedURL(_ value: Any?) -> URL? {
        guard let s = value as? String, let url = URL(string: s), url.scheme == "https", url.host?.lowercased() == "open-vsx.org" else { return nil }
        return url
    }

    static func publicSourceURL(_ value: Any?) -> URL? {
        let raw = value as? String ?? (value as? [String: Any])?["url"] as? String
        guard let raw, let url = URL(string: raw), url.scheme == "https", url.user == nil, url.password == nil, url.host != nil else { return nil }
        return url
    }

    static func themeContributions(_ manifest: [String: Any]) -> [[String: Any]] {
        ((manifest["contributes"] as? [String: Any])?["themes"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    static func licenseMatches(_ manifest: [String: Any], _ license: String) -> Bool {
        (manifest["license"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == license.lowercased()
    }

    /// `extensionFromDetail`: nil for a license we can't redistribute themes under.
    static func extensionFromDetail(_ value: Any?) throws -> Extension? {
        let malformed = Failure(message: "Open VSX returned malformed theme details.")
        guard let v = value as? [String: Any], let files = v["files"] as? [String: Any] else { throw malformed }
        func text(_ key: String) -> String { (v[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let namespace = text("namespace"), name = text("name"), version = text("version"), license = text("license")
        let display = text("displayName").isEmpty ? name : text("displayName")
        guard !namespace.isEmpty, !name.isEmpty, !version.isEmpty, let manifest = trustedURL(files["manifest"]),
              let sha = trustedURL(files["sha256"]), let vsix = trustedURL(files["download"]) else { throw malformed }
        guard supportedLicenses.contains(license) else { return nil }
        let id = "\(namespace).\(name)"
        let downloads = (v["downloadCount"] as? NSNumber)?.doubleValue ?? 0
        return Extension(id: id, collectionId: collectionId(id), name: display, publisher: namespace,
                         description: v["description"] as? String ?? "", downloadCount: downloads.isFinite ? downloads : 0,
                         iconURL: trustedURL(files["icon"]),
                         sourceURL: publicSourceURL(v["repository"]) ?? publicSourceURL(v["homepage"]) ?? publicSourceURL(v["url"]),
                         manifestURL: manifest, sha256URL: sha, vsixURL: vsix, version: version, license: license)
    }

    static func jsonc(_ data: Data, _ description: String) throws -> [String: Any] {
        guard let v = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else {
            throw Failure(message: "\(description) is not valid JSON.")
        }
        return v
    }

    /// `searchOpenVsxThemes`: up to 16 hits, each checked for a theme contribution, a license that matches and a package
    /// under 20 MB; the first 8 that pass.
    static func search(_ query: String, sort: Sort, fetch: @escaping Fetch = liveFetch) async throws -> [Extension] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var components = URLComponents(string: "https://open-vsx.org/api/-/search")!
        components.queryItems = [.init(name: "query", value: text), .init(name: "category", value: "Themes"),
                                 .init(name: "sortBy", value: sort.rawValue), .init(name: "sortOrder", value: "desc"),
                                 .init(name: "size", value: "16")]
        let url = components.url!
        let reply = try await timed { try await fetch(url, false, maxSearchBytes, "Open VSX returned an unexpectedly large response.") }
        guard (200..<300).contains(reply.status) else { throw Failure(message: "Open VSX search is unavailable right now.") }
        guard let json = try? JSONSerialization.jsonObject(with: reply.body) else { throw Failure(message: "Open VSX returned an unreadable response.") }
        guard let list = (json as? [String: Any])?["extensions"] as? [Any] else {
            throw Failure(message: "Open VSX returned an unreadable search response.")
        }
        let identities = list.compactMap { c -> (String, String)? in
            guard let c = c as? [String: Any], let ns = c["namespace"] as? String, let n = c["name"] as? String, !ns.isEmpty, !n.isEmpty else { return nil }
            return (ns, n)
        }.prefix(16)
        let results = await withTaskGroup(of: (Int, Result<Extension?, Error>).self) { group in
            for (i, identity) in identities.enumerated() {
                group.addTask {
                    do { return (i, .success(try await timed { try await detail(identity.0, identity.1, fetch: fetch) })) }
                    catch { return (i, .failure(error)) }
                }
            }
            var out: [(Int, Result<Extension?, Error>)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        let done = results.compactMap { try? $0.get() }
        if !identities.isEmpty, done.isEmpty { throw Failure(message: "Open VSX theme details are unavailable right now.") }
        return Array(done.compactMap { $0 }.prefix(8))
    }

    private static func detail(_ namespace: String, _ name: String, fetch: Fetch) async throws -> Extension? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let ns = namespace.addingPercentEncoding(withAllowedCharacters: allowed), let n = name.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://open-vsx.org/api/\(ns)/\(n)") else { return nil }
        let reply = try await fetch(url, false, maxDetailBytes, "Open VSX returned an unexpectedly large detail response.")
        guard (200..<300).contains(reply.status) else { throw Failure(message: "Open VSX theme details are unavailable.") }
        do {
            guard let ext = try extensionFromDetail(try? JSONSerialization.jsonObject(with: reply.body)) else { return nil }
            async let manifestReply = fetch(ext.manifestURL, false, maxManifestBytes, "Open VSX returned an unexpectedly large manifest.")
            async let packageReply = fetch(ext.vsixURL, true, 0, "")
            let (m, p) = try await (manifestReply, packageReply)
            guard (200..<300).contains(m.status) else { throw Failure(message: "manifest unavailable") }
            guard (200..<300).contains(p.status) else { return nil }
            if let length = p.length, length > maxVsixBytes { return nil }
            let manifest = try jsonc(m.body, "Extension manifest")
            return !themeContributions(manifest).isEmpty && licenseMatches(manifest, ext.license) ? ext : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure(message: "Open VSX returned unreadable theme details.")
        }
    }

    private static func timed<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: .seconds(searchTimeout))
                throw Failure(message: "Open VSX took too long to respond.")
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    // MARK: Install

    /// `importOpenVsxThemeExtension`: the package's color themes, light and dark pairs joined, as one collection.
    static func importExtension(_ ext: Extension, fetch: Fetch = liveFetch) async throws -> [ThemeDefinition] {
        let m = try await fetch(ext.manifestURL, false, maxManifestBytes, "That Open VSX extension manifest is too large.")
        guard (200..<300).contains(m.status) else { throw Failure(message: "That Open VSX extension has no readable manifest.") }
        let advertised = themeContributions(try jsonc(m.body, "Extension manifest"))
        if advertised.isEmpty { throw Failure(message: "That extension does not contain color themes.") }
        if advertised.count > maxThemesPerExtension { throw Failure(message: "That extension contains too many color themes to import safely.") }

        let pkg = try await fetch(ext.vsixURL, false, maxVsixBytes, "That theme extension is too large to import safely.")
        guard (200..<300).contains(pkg.status) else { throw Failure(message: "That Open VSX theme could not be downloaded.") }
        try Task.checkCancellation()
        let sum = try await fetch(ext.sha256URL, false, 256, "That Open VSX checksum response is invalid.")
        guard (200..<300).contains(sum.status) else { throw Failure(message: "That Open VSX theme has no readable checksum.") }
        let expected = String(decoding: sum.body, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard expected.wholeMatch(of: #/(?i)[a-f0-9]{64}/#) != nil else { throw Failure(message: "That Open VSX theme has an invalid checksum.") }
        guard hashHex(pkg.body) == expected.lowercased() else { throw Failure(message: "That Open VSX theme failed its integrity check.") }
        try Task.checkCancellation()
        return try themes(fromPackage: pkg.body, extension: ext)
    }

    /// The part after the checksum: open the archive and read its themes.
    static func themes(fromPackage bytes: Data, extension ext: Extension) throws -> [ThemeDefinition] {
        let zip = try Zip(bytes)
        let manifest = try jsonc(try zip.read("extension/package.json", description: "Extension manifest", limit: maxThemeBytes), "Extension manifest")
        guard let publisher = manifest["publisher"] as? String, publisher.lowercased() == ext.publisher.lowercased(),
              let name = manifest["name"] as? String, "\(publisher).\(name)".lowercased() == ext.id.lowercased(),
              manifest["version"] as? String == ext.version else {
            throw Failure(message: "That extension package does not match the selected Open VSX theme.")
        }
        guard licenseMatches(manifest, ext.license) else { throw Failure(message: "That extension package does not match its advertised license.") }
        let contributions = themeContributions(manifest)
        if contributions.isEmpty { throw Failure(message: "That extension does not contain color themes.") }
        if contributions.count > maxThemesPerExtension { throw Failure(message: "That extension contains too many color themes to import safely.") }

        var loader = ThemeLoader(zip: zip)
        var parsed: [(theme: ThemeDefinition, sourceName: String?, path: String)] = []
        var failed = false
        for contribution in contributions {
            guard let raw = contribution["path"] as? String else { failed = true; continue }
            do {
                let path = try normalizePackagePath(raw)
                var value = try loader.load(path, ancestors: [])
                let label = (contribution["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                value["displayName"] = label?.isEmpty == false ? label! : ext.name
                if let type = contributionType(contribution["uiTheme"]) { value["type"] = type }
                guard ThemeVSCodeImport.isTheme(value) else { throw Failure(message: "not a VS Code color theme") }
                parsed.append((try ThemeVSCodeImport.parse(value), path.split(separator: "/").last.map(String.init), path))
            } catch {
                failed = true
            }
        }
        if failed { throw Failure(message: "One or more color themes in that extension could not be imported safely.") }
        if parsed.isEmpty { throw Failure(message: "That extension has no compatible color themes.") }

        // Ids come from the package and theme path, so reinstalling or updating keeps them.
        let extensionId = ext.id.lowercased()
        var pathCounts: [String: Int] = [:], seen: [String: Int] = [:]
        for p in parsed { pathCounts[p.path, default: 0] += 1 }
        let identities = parsed.map { p -> String in
            guard pathCounts[p.path] != 1 else { return p.path }
            let n = seen[p.path, default: 0]
            seen[p.path] = n + 1
            return n == 0 ? p.path : "\(p.path)\u{0}\(n)"
        }
        let resolved = ThemeImport.resolveCollisions(parsed.map { ($0.theme, $0.sourceName) }).enumerated().map { i, theme in
            var t = theme
            t.id = themeId(extension: extensionId, source: identities[i])
            return t
        }
        let paired = ThemeImport.pair(resolved) { light, dark in
            themeId(extension: extensionId, source: [light.id, dark.id].sorted().joined(separator: ":"))
        }
        let label = ThemeImport.truncate(ext.name).trimmingCharacters(in: .whitespacesAndNewlines)
        let collection = ThemeDefinition.Collection(id: ext.collectionId, label: label.isEmpty ? String(ext.collectionId.prefix(48)) : label)
        // A second pass with ids taken from names would undo the stable ids, so only labels are deduplicated here.
        return ThemeImport.resolveCollisions(paired.map { ($0, nil) }).map { var t = $0; t.collection = collection; return t }
    }

    static func contributionType(_ uiTheme: Any?) -> String? {
        switch uiTheme as? String {
        case "vs": "light"
        case "vs-dark": "dark"
        case "hc-black": "hc-black"
        case "hc-light": "hc-light"
        default: nil
        }
    }

    /// `normalizePackagePath`: a path inside `extension/`, relative to the file that names it.
    static func normalizePackagePath(_ path: String, relativeTo: String = "extension/") throws -> String {
        if path.utf16.count > maxPackagePathLength || path.contains("\0") || path.hasPrefix("/") || path.firstMatch(of: #/^[a-zA-Z]:/#) != nil {
            throw Failure(message: "Theme path is not a safe relative package path.")
        }
        var segments = Array(relativeTo.components(separatedBy: "/").dropLast())
        for segment in path.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/") {
            if segment.isEmpty || segment == "." { continue }
            if segment == ".." {
                if segments.count <= 1 { throw Failure(message: "Theme path escapes the extension package.") }
                segments.removeLast()
                continue
            }
            segments.append(segment)
        }
        if segments.first != "extension" { segments.insert("extension", at: 0) }
        return segments.joined(separator: "/")
    }

    /// `loadThemeObject`: a theme file with its `include`s merged under it, its colors cut to the ones we use.
    struct ThemeLoader {
        let zip: Zip
        var cache: [String: [String: Any]] = [:]
        var textMate: [String: [Any]] = [:]
        var files = 0

        mutating func load(_ path: String, ancestors: [String]) throws -> [String: Any] {
            if ancestors.count >= maxIncludeDepth { throw Failure(message: "Theme includes are nested too deeply.") }
            if ancestors.contains(path) { throw Failure(message: "Theme includes contain a cycle.") }
            if let cached = cache[path] { return cached }
            try count()
            var value = sanitize(try jsonc(try zip.read(path, description: path, limit: maxThemeBytes), path))
            if let tokenPath = value["tokenColors"] as? String {
                let resolved = try normalizePackagePath(tokenPath, relativeTo: path)
                let rules: [Any]
                if let known = textMate[resolved] { rules = known } else {
                    try count()
                    rules = try textMateRules(try zip.read(resolved, description: resolved, limit: maxThemeBytes))
                    textMate[resolved] = rules
                }
                value["tokenColors"] = rules
                // VS Code turns a token file's unscoped rule into this file's editor foreground.
                let unscoped = rules.last { ($0 as? [String: Any]).map { $0["scope"] == nil && $0["settings"] is [String: Any] } ?? false }
                if let fg = ((unscoped as? [String: Any])?["settings"] as? [String: Any])?["foreground"] as? String, fg.utf16.count <= maxColorValueLength {
                    var colors = value["colors"] as? [String: Any] ?? [:]
                    colors["editor.foreground"] = fg
                    value["colors"] = colors
                }
            }
            guard let include = value["include"] as? String else { cache[path] = value; return value }
            let base = try load(try normalizePackagePath(include, relativeTo: path), ancestors: ancestors + [path])
            var merged = base.merging(value) { $1 }
            merged["colors"] = (base["colors"] as? [String: Any] ?? [:]).merging(value["colors"] as? [String: Any] ?? [:]) { $1 }
            merged["tokenColors"] = (base["tokenColors"] as? [Any] ?? []) + (value["tokenColors"] as? [Any] ?? [])
            cache[path] = merged
            return merged
        }

        private mutating func count() throws {
            files += 1
            if files > maxThemesPerExtension * maxIncludeDepth { throw Failure(message: "That extension references too many theme files.") }
        }
    }

    /// `sanitizeThemeObject`.
    static func sanitize(_ value: [String: Any]) -> [String: Any] {
        var colors: [String: String] = [:]
        for (key, color) in value["colors"] as? [String: Any] ?? [:] {
            if usedWorkbenchColors.contains(key), let c = color as? String, c.utf16.count <= maxColorValueLength { colors[key] = c }
        }
        var out: [String: Any] = ["colors": colors]
        if let include = value["include"] as? String { out["include"] = include }
        if let rules = value["tokenColors"] as? [Any] { out["tokenColors"] = Array(rules.prefix(2_000)) }
        else if let path = value["tokenColors"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out["tokenColors"] = path }
        return out
    }

    /// `parseTextMateTokenColors`: a `.tmTheme` plist's `settings`.
    static func textMateRules(_ data: Data) throws -> [Any] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let settings = plist["settings"] as? [Any] else { throw Failure(message: "not a TextMate theme") }
        return Array(settings.prefix(2_000))
    }

    /// A read-only ZIP archive that checks its directory before any entry is read (`inspectZipDirectory`): at most 5,000
    /// entries, 100 MB unpacked in all, no entry packed more than 200 to 1, no ZIP64, and no path that leaves the package.
    struct Zip {
        struct Entry { var method: UInt16; var compressed: Int; var uncompressed: Int; var localOffset: Int }
        let bytes: Data
        private(set) var entries: [String: Entry] = [:]

        init(_ data: Data) throws {
            bytes = data
            let n = data.count
            func u16(_ o: Int) -> Int { Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8 }
            func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
            let invalid = Failure(message: "That extension package has an invalid ZIP directory.")
            var end = n - 22
            let minimum = max(0, n - 65_557)
            while end >= minimum, u32(end) != 0x0605_4b50 || end + 22 + u16(end + 20) != n { end -= 1 }
            guard end >= minimum, n >= 22 else { throw Failure(message: "That extension package has no ZIP directory.") }
            let size = u32(end + 12), start = u32(end + 16)
            guard start + size == end else { throw invalid }
            var offset = start, total = 0
            while offset < end {
                guard offset + 46 <= end, u32(offset) == 0x0201_4b50 else { throw invalid }
                if entries.count >= maxZipEntries { throw Failure(message: "That extension package has too many files.") }
                let compressed = u32(offset + 20), uncompressed = u32(offset + 24)
                if compressed == 0xFFFF_FFFF || uncompressed == 0xFFFF_FFFF { throw Failure(message: "That extension package has unsupported ZIP64 metadata.") }
                total += uncompressed
                if total > maxUncompressedBytes { throw Failure(message: "That extension package expands beyond the safe import limit.") }
                if uncompressed > 0, compressed == 0 || uncompressed / compressed > maxCompressionRatio {
                    throw Failure(message: "That extension package has an unsafe compression ratio.")
                }
                let nameLength = u16(offset + 28), extra = u16(offset + 30), comment = u16(offset + 32)
                guard offset + 46 + nameLength <= end else { throw invalid }
                let nameData = data.subdata(in: data.startIndex + offset + 46 ..< data.startIndex + offset + 46 + nameLength)
                let name = String(decoding: nameData, as: UTF8.self)
                _ = try normalizePackagePath(name)
                entries[name] = Entry(method: UInt16(u16(offset + 10)), compressed: compressed, uncompressed: uncompressed, localOffset: u32(offset + 42))
                offset += 46 + nameLength + extra + comment
            }
            guard offset == end else { throw invalid }
        }

        /// One entry's bytes, failing past `limit` whatever its header claims.
        func read(_ path: String, description: String, limit: Int) throws -> Data {
            guard let e = entries[path] else { throw Failure(message: "\(description) is missing from the extension package.") }
            if e.uncompressed > limit { throw Failure(message: "\(description) is too large.") }
            let s = bytes.startIndex
            func u16(_ o: Int) -> Int { Int(bytes[s + o]) | Int(bytes[s + o + 1]) << 8 }
            guard e.localOffset + 30 <= bytes.count, u16(e.localOffset) | u16(e.localOffset + 2) << 16 == 0x0403_4b50 else {
                throw Failure(message: "\(description) has unreadable size metadata.")
            }
            let dataStart = e.localOffset + 30 + u16(e.localOffset + 26) + u16(e.localOffset + 28)
            guard dataStart + e.compressed <= bytes.count else { throw Failure(message: "\(description) has unreadable size metadata.") }
            let packed = bytes.subdata(in: s + dataStart ..< s + dataStart + e.compressed)
            switch e.method {
            case 0:
                guard packed.count <= limit else { throw Failure(message: "\(description) is too large.") }
                return packed
            case 8:
                if e.uncompressed == 0 || packed.isEmpty { return Data() }
                // One byte past the limit tells a file that inflates past it from one that fills it exactly.
                let capacity = limit + 1
                var out = Data(count: capacity)
                let written = out.withUnsafeMutableBytes { dst in
                    packed.withUnsafeBytes { src in
                        compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                                  src.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
                    }
                }
                guard written <= limit else { throw Failure(message: "\(description) is too large.") }
                guard written > 0 || e.uncompressed == 0 else { throw Failure(message: "\(description) could not be read.") }
                return out.prefix(written)
            default:
                throw Failure(message: "\(description) uses an unsupported compression method.")
            }
        }
    }
}
