import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `ProjectFaviconStorage` (client-runtime projectFaviconCache.ts at 6360): project icons kept across launches as the
/// store's 32 px bitmaps, in PNG files with one `index.json` naming whose icon each file is. Runs off the main thread.
public actor ProjectIconDisk {
    struct Record: Codable, Equatable {
        var environmentId: String
        var cwd: String
        var faviconPath: String?
        var file: String
        var key: ProjectIconStore.Key { .init(environmentId: environmentId, cwd: cwd, path: faviconPath) }
    }

    /// `PROJECT_FAVICON_CACHE_MAX_ENTRIES`; the oldest go first.
    static let maxEntries = 128
    /// `PROJECT_FAVICON_MAX_DATA_URL_LENGTH`: a 32 px PNG is far smaller, so a larger file isn't ours.
    static let maxFileBytes = 32 * 1024

    let root: URL
    /// The saved records, oldest first; nil until a read succeeds.
    private var records: [Record]?

    public init(root: URL) { self.root = root }

    /// Every saved icon. Throws when the folder can't be read, so the store asks again later; a missing index is empty.
    func list() throws -> [(ProjectIconStore.Key, CGImage)] {
        let data: Data
        do {
            data = try Data(contentsOf: root.appending(path: "index.json"))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = []
            return []
        }
        let decoded = (try? JSONDecoder().decode([Record].self, from: data)) ?? []
        var kept: [Record] = []
        var out: [(ProjectIconStore.Key, CGImage)] = []
        for record in decoded.suffix(Self.maxEntries) where Self.isOurFile(record.file) {
            guard let png = try? Data(contentsOf: root.appending(path: record.file)), png.count <= Self.maxFileBytes,
                  let image = ProjectIconStore.decode(png) else { continue }
            kept.append(record)
            out.append((record.key, image))
        }
        records = kept
        return out
    }

    func put(_ key: ProjectIconStore.Key, image: CGImage) {
        guard var all = loadedRecords(), let png = Self.png(image), png.count <= Self.maxFileBytes else { return }
        let record = Record(environmentId: key.environmentId, cwd: key.cwd, faviconPath: key.path, file: Self.fileName(key))
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try png.write(to: root.appending(path: record.file), options: .atomic)
        } catch { return }
        all.removeAll { $0.file == record.file }
        all.append(record)
        while all.count > Self.maxEntries {
            try? FileManager.default.removeItem(at: root.appending(path: all.removeFirst().file))
        }
        save(all)
    }

    func remove(where matches: @Sendable (ProjectIconStore.Key) -> Bool) {
        guard let all = loadedRecords() else { return }
        let gone = all.filter { matches($0.key) }
        guard !gone.isEmpty else { return }
        for record in gone { try? FileManager.default.removeItem(at: root.appending(path: record.file)) }
        save(all.filter { !matches($0.key) })
    }

    /// The records, read first if needed; nil while the folder can't be read, so nothing overwrites the index.
    private func loadedRecords() -> [Record]? {
        if records == nil { _ = try? list() }
        return records
    }

    private func save(_ all: [Record]) {
        records = all
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: root.appending(path: "index.json"), options: .atomic)
    }

    static func fileName(_ key: ProjectIconStore.Key) -> String {
        let digest = SHA256.hash(data: Data([key.environmentId, key.cwd, key.path ?? ""].joined(separator: "\u{0}").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    /// Only names this cache writes: an edited index never reaches outside the folder.
    static func isOurFile(_ name: String) -> Bool {
        name.count == 36 && name.hasSuffix(".png") && name.dropLast(4).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
