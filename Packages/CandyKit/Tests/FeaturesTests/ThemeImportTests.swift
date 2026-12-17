import Compression
import Foundation
import Testing
@testable import DesignSystem
@testable import Features

/// ThemeImportDialog.browser.test.tsx, vscodeThemeImport.test.ts and openVsxThemes.test.ts at 6360.
@MainActor
struct ThemeImportTests {
    static func theme(_ name: String, canvas: String = "#ffffff", appearance: String = "light") throws -> ThemeDefinition {
        try ThemePalette.parseFile(["version": 1, "name": name, "appearance": appearance, "colors": ["canvas": canvas]])
    }

    /// #52347: a quote inside a comment never opens a string, so later keys keep their color.
    @Test func commentsDoNotFlipHighlighting() {
        let json = """
        {
          // Tuned for 16" MacBook display
          "$schema": "https://example.com/color-theme.json",
          /* "night" variant */
          "name": "JSONC Night",
          "colors": { "editor.background": "#002b36" },
          "tokenColors": [], "n": -1.5e3, "ok": true
        }
        """
        let ns = json as NSString
        let tokens = ThemeImport.tokens(json).map { (ns.substring(with: $0.range), $0.token) }
        #expect(tokens.map(\.0) == ["\"$schema\"", "\"https://example.com/color-theme.json\"", "\"name\"", "\"JSONC Night\"",
                                    "\"colors\"", "\"editor.background\"", "\"#002b36\"", "\"tokenColors\"", "\"n\"", "-1.5e3", "\"ok\"", "true"])
        #expect(tokens.map(\.1) == [.key, .string, .key, .string, .key, .key, .string, .key, .key, .number, .key, .literal])
        #expect(ThemeImport.tokens(String(repeating: " ", count: ThemeImport.maxHighlightedLength + 1)).isEmpty)
    }

    @Test func namesHumanizeTruncateAndNumber() {
        #expect(ThemeImport.humanize("tokyo-night_storm") == "Tokyo Night Storm")
        #expect(ThemeImport.humanize("One Dark Pro") == "One Dark Pro")
        #expect(ThemeImport.truncate(String(repeating: "a", count: 50)).count == 48)
        #expect(ThemeImport.numbered("Dracula", suffix: " 2") == "Dracula 2")
        // #43985: a long name is shortened so the copy's number survives in its id.
        let long = "İstanbul İncisi İzmir İskenderun İnegöl İpsala"
        let copy = ThemeImport.numbered(long, suffix: " (1)")
        #expect(copy == "İstanbul İncisi İzmir İskenderun İnegöl İpsa (1)")
        #expect(ThemePalette.themeId(fromName: copy) != ThemePalette.themeId(fromName: long))
    }

    @Test func keepBothMakesANumberedCopy() throws {
        let long = "İstanbul İncisi İzmir İskenderun İnegöl İpsala"
        let original = try Self.theme(long)
        let updated = try Self.theme(long, canvas: "#f97316")
        let copy = try ThemeImport.versionedCopy(updated, preferredName: nil, installed: [original])
        #expect(copy.label == "İstanbul İncisi İzmir İskenderun İnegöl İpsa (1)")
        #expect(copy.id != original.id)
        #expect(copy.colors == updated.colors)
        // A file name that differs from the label names the copy.
        #expect(try ThemeImport.versionedCopy(updated, preferredName: "Rosewood Night", installed: [original]).label == "Rosewood Night")
    }

    @Test func batchCollisionsTakeFileNamesThenNumbers() throws {
        let a = try Self.theme("Dracula", canvas: "#282a36", appearance: "dark"), b = try Self.theme("Dracula", canvas: "#22232e", appearance: "dark")
        let named = ThemeImport.resolveCollisions([(a, "dracula.json"), (b, "dracula-soft.json")])
        #expect(named.map(\.label) == ["Dracula", "Dracula Soft"])
        #expect(named.map(\.id) == ["dracula", "dracula-soft"])
        #expect(ThemeImport.resolveCollisions([(a, nil), (b, nil)]).map(\.label) == ["Dracula", "Dracula 2"])
    }

    @Test func lightAndDarkPairsJoin() throws {
        func make(_ raw: String, _ appearance: String) throws -> ThemeDefinition {
            try Self.theme(ThemeImport.humanize(raw), canvas: appearance == "dark" ? "#0d1117" : "#ffffff", appearance: appearance)
        }
        let paired = ThemeImport.pair([try make("github-dark", "dark"), try make("github-light", "light"),
                                       try make("github-dark-colorblind", "dark"), try make("github-light-colorblind", "light"),
                                       try make("github-dark-dimmed", "dark")])
        #expect(paired.map(\.label) == ["Github", "Github Colorblind", "Github Dark Dimmed"])
        #expect(paired[0].appearance == .light)
        #expect(paired[0].colors(for: .dark) != nil)
    }

    // MARK: Open VSX

    /// A ZIP with each entry deflated, the way `vsce` packs one.
    static func zip(_ files: [(String, Data)]) -> Data {
        var out = Data(), directory = Data()
        func le16(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
        func le32(_ v: Int) -> Data { le16(v & 0xffff) + le16(v >> 16 & 0xffff) }
        for (name, raw) in files {
            var packed = Data(count: raw.count + 1024)
            let n = packed.withUnsafeMutableBytes { dst in
                raw.withUnsafeBytes { src in
                    compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, raw.count + 1024,
                                              src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
                }
            }
            packed = packed.prefix(n)
            let offset = out.count, nameData = Data(name.utf8)
            let local: [Data] = [le32(0x0403_4b50), le16(20), le16(0), le16(8), le32(0), le32(0), le32(packed.count), le32(raw.count),
                                 le16(nameData.count), le16(0), nameData, packed]
            let central: [Data] = [le32(0x0201_4b50), le16(20), le16(20), le16(0), le16(8), le32(0), le32(0), le32(packed.count),
                                   le32(raw.count), le16(nameData.count), le16(0), le16(0), le16(0), le16(0), le32(0), le32(offset), nameData]
            local.forEach { out += $0 }
            central.forEach { directory += $0 }
        }
        let start = out.count
        out += directory
        out += le32(0x0605_4b50) + le16(0) + le16(0) + le16(files.count) + le16(files.count) + le32(directory.count) + le32(start) + le16(0)
        return out
    }

    static func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    static let ext = OpenVsxThemes.Extension(
        id: "acme.night", collectionId: "open-vsx:acme.night", name: "Acme Night", publisher: "acme", description: "",
        downloadCount: 12, iconURL: nil, sourceURL: nil, manifestURL: URL(string: "https://open-vsx.org/m")!,
        sha256URL: URL(string: "https://open-vsx.org/s")!, vsixURL: URL(string: "https://open-vsx.org/v")!, version: "1.0.0", license: "MIT")

    static let manifest: [String: Any] = [
        "publisher": "acme", "name": "night", "version": "1.0.0", "license": "MIT",
        "contributes": ["themes": [["label": "Acme Night", "uiTheme": "vs-dark", "path": "./themes/night.json"],
                                   ["label": "Acme Day", "uiTheme": "vs", "path": "./themes/day.json"]]],
    ]

    /// #47600 and #47051: `input.background` survives the color filter, and an `include` and a `.tmTheme` path resolve
    /// inside the package.
    @Test func packageThemesKeepInputColorsAndResolveIncludes() throws {
        let base = Self.json(["colors": ["editor.background": "#101820", "input.background": "#334455", "unused.color": "#ff0000"]])
        let night = Self.json(["include": "./base.json", "colors": ["focusBorder": "#ff9900"], "tokenColors": "../syntaxes/night.tmTheme"])
        let plist = try PropertyListSerialization.data(fromPropertyList: ["settings": [["settings": ["foreground": "#e0e0e0"]]]], format: .xml, options: 0)
        let day = Self.json(["colors": ["editor.background": "#fafafa"]])
        let pkg = Self.zip([("extension/package.json", Self.json(Self.manifest)), ("extension/themes/base.json", base),
                            ("extension/themes/night.json", night), ("extension/syntaxes/night.tmTheme", plist),
                            ("extension/themes/day.json", day)])
        let themes = try OpenVsxThemes.themes(fromPackage: pkg, extension: Self.ext)
        #expect(themes.map(\.label) == ["Acme Night", "Acme Day"])
        #expect(themes.allSatisfy { $0.collection == .init(id: "open-vsx:acme.night", label: "Acme Night") })
        #expect(themes.allSatisfy { $0.id.hasPrefix("ovx-theme-") })
        let colors = try #require(themes.first?.colors)
        #expect(ThemePalette.hex(colors[.input] ?? "") == "#334455")
        #expect(ThemePalette.hex(colors[.canvas] ?? "") == "#101820")
        // Stable ids: the same package gives the same ids.
        #expect(try OpenVsxThemes.themes(fromPackage: pkg, extension: Self.ext).map(\.id) == themes.map(\.id))
    }

    @Test func packagesAreCheckedBeforeAnythingIsRead() throws {
        let manifest = Self.json(Self.manifest)
        #expect(throws: OpenVsxThemes.Failure(message: "Theme path escapes the extension package.")) {
            _ = try OpenVsxThemes.Zip(Self.zip([("extension/../../etc/passwd", Data("x".utf8))]))
        }
        // Over 200 to 1.
        #expect(throws: OpenVsxThemes.Failure(message: "That extension package has an unsafe compression ratio.")) {
            _ = try OpenVsxThemes.Zip(Self.zip([("extension/package.json", Data(count: 300_000))]))
        }
        #expect(throws: OpenVsxThemes.Failure(message: "That extension package has no ZIP directory.")) { _ = try OpenVsxThemes.Zip(Data("nope".utf8)) }
        var other = Self.ext
        other.version = "2.0.0"
        #expect(throws: OpenVsxThemes.Failure(message: "That extension package does not match the selected Open VSX theme.")) {
            _ = try OpenVsxThemes.themes(fromPackage: Self.zip([("extension/package.json", manifest)]), extension: other)
        }
        let zip = try OpenVsxThemes.Zip(Self.zip([("extension/a.json", Data((0..<5_000).map { UInt8(($0 * 7919) % 251) }))]))
        #expect(throws: OpenVsxThemes.Failure(message: "a is too large.")) { _ = try zip.read("extension/a.json", description: "a", limit: 4_000) }
        #expect(try zip.read("extension/a.json", description: "a", limit: 5_000).count == 5_000)
        #expect(throws: OpenVsxThemes.Failure(message: "Theme path is not a safe relative package path.")) { _ = try OpenVsxThemes.normalizePackagePath("/etc/x") }
        #expect(try OpenVsxThemes.normalizePackagePath("../b.json", relativeTo: "extension/themes/a.json") == "extension/b.json")
    }

    @Test func installChecksTheChecksum() async throws {
        let manifest = Self.json(Self.manifest)
        let pkg = Self.zip([("extension/package.json", manifest)])
        let sum = OpenVsxThemes.hashHex(pkg)
        func fetch(checksum: String) -> OpenVsxThemes.Fetch {
            { url, _, _, _ in
                switch url.lastPathComponent {
                case "m": (200, nil, manifest)
                case "v": (200, nil, pkg)
                default: (200, nil, Data("\(checksum)  night.vsix\n".utf8))
                }
            }
        }
        await #expect(throws: OpenVsxThemes.Failure(message: "That Open VSX theme failed its integrity check.")) {
            _ = try await OpenVsxThemes.importExtension(Self.ext, fetch: fetch(checksum: String(repeating: "0", count: 64)))
        }
        // The checksum matches; the package then has no theme files, which fails later.
        await #expect(throws: OpenVsxThemes.Failure(message: "One or more color themes in that extension could not be imported safely.")) {
            _ = try await OpenVsxThemes.importExtension(Self.ext, fetch: fetch(checksum: sum))
        }
    }

    @Test func searchKeepsLicensedThemeExtensions() async throws {
        let results = Self.json(["extensions": [["namespace": "acme", "name": "night"], ["namespace": "evil", "name": "gpl"]]])
        func detail(_ gpl: Bool) -> Data {
            Self.json(["namespace": gpl ? "evil" : "acme", "name": gpl ? "gpl" : "night", "version": "1.0.0",
                       "license": gpl ? "GPL-3.0" : "MIT", "downloadCount": 1234,
                       "files": ["manifest": "https://open-vsx.org/m", "sha256": "https://open-vsx.org/s",
                                 "download": "https://open-vsx.org/v", "icon": "https://evil.example/i.png"]])
        }
        let acme = detail(false), gpl = detail(true), manifest = Self.json(Self.manifest)
        let fetch: OpenVsxThemes.Fetch = { url, head, _, _ in
            let path = url.path
            if path.hasSuffix("/-/search") { return (200, nil, results) }
            if head { return (200, 1_000, Data()) }
            if path == "/api/acme/night" { return (200, nil, acme) }
            if path == "/api/evil/gpl" { return (200, nil, gpl) }
            return (200, nil, manifest)
        }
        let found = try await OpenVsxThemes.search("night", sort: .downloadCount, fetch: fetch)
        #expect(found.map(\.id) == ["acme.night"])
        #expect(found.first?.iconURL == nil)
        #expect(try await OpenVsxThemes.search("  ", sort: .rating, fetch: fetch).isEmpty)
    }

    @Test func collectionsReplaceInPlace() throws {
        let defaults = UserDefaults(suiteName: "ThemeImportTests-\(UUID())")!
        let library = ThemeLibrary(defaults: defaults)
        try library.install(try Self.theme("Before"))
        var a = try Self.theme("Acme Night", appearance: "dark"), b = try Self.theme("Acme Day")
        a.collection = .init(id: "open-vsx:acme.night", label: "Acme Night"); b.collection = a.collection
        try library.replaceCollection("open-vsx:acme.night", with: [a, b], expected: [])
        try library.install(try Self.theme("After"))
        try library.replaceCollection("open-vsx:acme.night", with: [b], expected: [a, b])
        #expect(library.customThemes.map(\.label) == ["Before", "Acme Day", "After"])
        #expect(throws: ThemePalette.FileError(message: "Your installed themes changed while this package was downloading. Try again.")) {
            try library.replaceCollection("open-vsx:acme.night", with: [b], expected: [a, b])
        }
    }
}
