import Foundation
import Testing
@testable import Features

/// diskImage.test.ts at 6360, with the cases T3 dropped in #49319 (9936c8eca0, fe016ced2d, da4eae1e64) restored.
struct DiskImageTests {
    static func fixture(_ name: String) throws -> [UInt8] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/t3/\(name)")
        return [UInt8](try Data(contentsOf: url))
    }

    /// The image with its property list rewritten and the trailer pointed at the new length.
    static func withPlist(_ image: [UInt8], _ edit: (String) -> String) throws -> [UInt8] {
        var trailer = Array(image.suffix(512))
        let offset = try DiskImage.u64(trailer, 216), length = try DiskImage.u64(trailer, 224)
        let plist = Array(edit(String(decoding: image[offset..<(offset + length)], as: UTF8.self)).utf8)
        for index in 0..<8 { trailer[224 + index] = UInt8(truncatingIfNeeded: plist.count >> (8 * (7 - index))) }
        return Array(image[..<offset]) + plist + trailer
    }

    static func list(_ bytes: [UInt8]) async -> Result<DiskImage.Listing, DiskImage.Failure> {
        do throws(DiskImage.Failure) { return .success(try await DiskImage.list(DiskImage.Bytes(bytes: bytes))) } catch { return .failure(error) }
    }

    static func failure(_ bytes: [UInt8]) async -> DiskImage.Failure? {
        if case .failure(let failure) = await list(bytes) { return failure }
        return nil
    }

    @Test func listsAnHFSVolumeFromAZlibImageAndReadsItsFiles() async throws {
        let listing = try await Self.list(Self.fixture("demo.dmg")).get()
        #expect(listing.volume == "Demo 1.0")
        let rows = listing.entries.sorted { $0.path < $1.path }.map { "\($0.path)|\($0.directory)|\($0.link ?? "")" }
        #expect(rows == [
            ".background|true|", ".background/readme.txt|false|", "Applications|false|/Applications", "Demo.app|true|",
            "Demo.app/Contents|true|", "Demo.app/Contents/Info.plist|false|", "Demo.app/Contents/MacOS|true|",
            "Demo.app/Contents/MacOS/Demo|false|",
        ])
        let demo = try await listing.readFile("Demo.app/Contents/MacOS/Demo", limit: 1024)
        #expect(String(decoding: demo, as: UTF8.self) == "#!/bin/sh\necho demo\n")
        await #expect(throws: DiskImage.Failure.entryTooLarge) { try await listing.readFile("Demo.app/Contents/MacOS/Demo", limit: 4) }
        await #expect(throws: DiskImage.Failure.entryUnavailable) { try await listing.readFile("Missing", limit: 1024) }
    }

    /// Two quick clicks on entries leave the first read running while the second starts: both share the cache.
    @Test func concurrentReadsShareTheCache() async throws {
        let listing = try await Self.list(Self.fixture("demo.dmg")).get()
        let results = await withTaskGroup(of: String.self) { group in
            for index in 0..<32 {
                group.addTask {
                    let path = index % 2 == 0 ? "Demo.app/Contents/MacOS/Demo" : ".background/readme.txt"
                    return (try? await listing.readFile(path, limit: 1 << 20)).map { "\(path):\($0.count)" } ?? "\(path):failed"
                }
            }
            return await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(results.count == 2)
        #expect(results.contains("Demo.app/Contents/MacOS/Demo:20"))
        #expect(!results.contains { $0.hasSuffix(":failed") })
    }

    @Test func partitionLabelsWithoutATypeAreProbed() async throws {
        let image = try Self.fixture("demo.dmg")
        for name in ["Embrace 10 (Apple_HFS : 4)", "OS Patches (Apple_HFS : 4)", "Apple_APFS Guide (Apple_HFS : 4)", "DDM Backup",
                     "GPT Backup", "MBR Archive", "Driver Disk", "OS Patches"] {
            let renamed = try Self.withPlist(image) { $0.replacingOccurrences(of: "disk image (Apple_HFS : 4)", with: name) }
            #expect(try await Self.list(renamed).get().volume == "Demo 1.0", "\(name)")
        }
        let apfs = try Self.withPlist(image) { $0.replacingOccurrences(of: "disk image (Apple_HFS : 4)", with: "Container (Apple_APFS : 2)") }
        #expect(await Self.failure(apfs) == .apfs)
    }

    @Test func keepsLookingAfterAPartitionItCannotRead() async throws {
        // A 4-sector partition stored as one bzip2 chunk, which the reader does not decompress.
        var table = [UInt8](repeating: 0, count: 204 + 2 * 40)
        table.replaceSubrange(0..<4, with: Array("mish".utf8))
        table[203] = 2
        table.replaceSubrange(204..<208, with: [0x80, 0, 0, 0x06])
        table[204 + 23] = 4
        table[204 + 39] = 16
        table.replaceSubrange(244..<248, with: [0xff, 0xff, 0xff, 0xff])
        let bzip2 = Data(table).base64EncodedString()
        let image = try Self.fixture("demo.dmg")
        func unreadableFirst(_ volume: String) throws -> [UInt8] {
            try Self.withPlist(image) { plist in
                let renamed = plist.replacingOccurrences(of: "disk image (Apple_HFS : 4)", with: volume)
                let blkx = renamed.range(of: "<array>", range: renamed.range(of: "<key>blkx</key>")!.upperBound..<renamed.endIndex)!
                return renamed.replacingCharacters(in: blkx, with: "<array><dict><key>CFName</key><string>DDM</string><key>Data</key><data>\(bzip2)</data></dict>")
            }
        }
        #expect(try await Self.list(unreadableFirst("disk image")).get().volume == "Demo 1.0")
        #expect(await Self.failure(try unreadableFirst("free (Apple_Free : 4)")) == .compressionUnsupported)
    }

    @Test func keepsLookingAfterAnEmptyVolume() async throws {
        let image = try Self.fixture("empty-first-volume.dmg")
        let listing = try await Self.list(image).get()
        #expect(listing.volume == "Demo 1.0")
        #expect(listing.entries.contains { $0.path == "Demo.app/Contents/MacOS/Demo" })
        let freed = try Self.withPlist(image) { $0.replacingOccurrences(of: "Demo (Apple_HFS : 2)", with: "Demo (Apple_Free : 2)") }
        #expect(await Self.failure(freed) == .empty)
    }

    @Test func keepsLookingAfterACatalogItCannotRead() async throws {
        let image = try Self.fixture("unreadable-first-catalog.dmg")
        let listing = try await Self.list(image).get()
        #expect(listing.volume == "Demo 1.0")
        #expect(listing.entries.contains { $0.path == "Demo.app/Contents/MacOS/Demo" })
        let freed = try Self.withPlist(image) { $0.replacingOccurrences(of: "Demo (Apple_HFS : 2)", with: "Demo (Apple_Free : 2)") }
        #expect(await Self.failure(freed) == .damaged)
        // An empty volume must not turn a damaged catalog into an empty image.
        #expect(await Self.failure(try Self.fixture("empty-volume-then-unreadable-catalog.dmg")) == .damaged)
    }

    @Test func untrustedImages() async throws {
        #expect(await Self.failure([UInt8](repeating: 0, count: 100)) == .unsupported)
        #expect(await Self.failure(Array("encrcdsa".utf8) + [UInt8](repeating: 0, count: 1024)) == .encrypted)
        let image = try Self.fixture("demo.dmg")
        // A property list past the end of the file, and one with a huge length.
        var trailer = Array(image.suffix(512))
        trailer.replaceSubrange(216..<224, with: [0, 0x1f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
        #expect(await Self.failure(Array(image.dropLast(512)) + trailer) == .damaged)
        trailer = Array(image.suffix(512))
        trailer.replaceSubrange(224..<232, with: [0, 0, 0, 0, 0x7f, 0, 0, 0])
        #expect(await Self.failure(Array(image.dropLast(512)) + trailer) == .metadataTooLarge)
        // A block table claiming more chunks than it holds.
        let lying = try Self.withPlist(image) { plist in
            plist.replacingOccurrences(of: "<data>", with: "<data>bWlzaAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP////8=</data><data>")
        }
        #expect(await Self.failure(lying) != nil)
        // ADC back-references before the start, and inputs that run short.
        #expect(throws: DiskImage.Failure.damaged) { try DiskImage.decompressADC([0x00, 0x05], 3) }
        #expect(throws: DiskImage.Failure.damaged) { try DiskImage.decompressADC([0x83, 1], 4) }
        #expect(try DiskImage.decompressADC([0x80, 7, 0x00, 0x00], 4) == [7, 7, 7, 7])
        #expect(throws: DiskImage.Failure.damaged) { try DiskImage.inflate([1, 2, 3], 10) }
    }
}
