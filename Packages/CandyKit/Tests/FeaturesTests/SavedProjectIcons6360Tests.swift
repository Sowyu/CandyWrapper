import AppKit
import Testing
import T3Protocol
@testable import Features

/// 557823eb47 (projectFaviconCache.test.ts at 6360): saved project icons show before the server answers, and a
/// failed first read of the saved icons is tried again.
@MainActor
struct SavedProjectIcons6360Tests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "cw-icons-\(UUID().uuidString)")
    }

    @Test func savedIconsLoadAfterAFailedFirstRead() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = ProjectIconSource(title: "A", workspaceRoot: "/saved")
        // Save one icon the way a previous launch would have.
        let earlier = ProjectIconDisk(root: root)
        let image = try #require(ProjectIconStore.decode(ProjectIconTests.png(width: 64, height: 64)))
        await earlier.put(.init(environmentId: source.environmentId, cwd: "/saved", path: nil), image: image)
        // The index can't be read: a folder stands where the file belongs.
        let index = root.appending(path: "index.json")
        let saved = try Data(contentsOf: index)
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)

        let store = ProjectIconStore()
        store.disk = ProjectIconDisk(root: root)
        store.loader = { _, _, _ in throw CancellationError() }
        #expect(store.image(for: source) == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.image(for: source) == nil)

        // Storage works again: the next ask reads it.
        try FileManager.default.removeItem(at: index)
        try saved.write(to: index)
        #expect(await eventually { store.image(for: source) != nil })
        #expect(store.image(for: source, grayscale: true) != nil)
    }

    @Test func aMissingIconDropsItsSavedCopyAndNamesStayInTheFolder() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = ProjectIconDisk(root: root)
        let image = try #require(ProjectIconStore.decode(ProjectIconTests.png(width: 8, height: 8)))
        for i in 0..<(ProjectIconDisk.maxEntries + 3) { await disk.put(.init(environmentId: "", cwd: "/p\(i)", path: nil), image: image) }
        let listed = try await ProjectIconDisk(root: root).list()
        #expect(listed.count == ProjectIconDisk.maxEntries && !listed.contains { $0.0.cwd == "/p0" })
        #expect(ProjectIconDisk.isOurFile(ProjectIconDisk.fileName(.init(environmentId: "e", cwd: "/", path: nil))))
        #expect(!ProjectIconDisk.isOurFile("../../etc/passwd") && !ProjectIconDisk.isOurFile("index.json"))

        let store = ProjectIconStore()
        store.disk = ProjectIconDisk(root: root)
        let source = ProjectIconSource(title: "A", workspaceRoot: "/p5")
        _ = store.image(for: ProjectIconSource(title: "B", workspaceRoot: "/p6"))
        #expect(await eventually { store.image(for: ProjectIconSource(title: "B", workspaceRoot: "/p6")) != nil })
        // The server answers that /p5 has no icon now.
        store.loader = { _, _, _ in nil }
        _ = store.image(for: source)
        #expect(await eventually { store.image(for: source) == nil })
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await ProjectIconDisk(root: root).list().contains { $0.0.cwd == "/p5" } == false)
    }
}
