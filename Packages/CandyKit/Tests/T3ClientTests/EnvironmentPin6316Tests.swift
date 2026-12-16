import Foundation
import Testing
@testable import T3Client

/// The device-local pin (6316 connection/storage.ts:791-834) and the label a rename leaves.
struct EnvironmentPin6316Tests {
    @Test func pinAndLabelPersistAndOldDocumentsReadUnpinned() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "cw-pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let catalog = EnvironmentCatalog(file: dir.appending(path: "environments.json"), credentials: .inMemory())
        try catalog.add(EnvironmentRegistration(environmentId: "env", label: "Studio", httpBaseURL: URL(string: "https://studio.example")!),
                        token: "t")
        #expect(catalog.load().first?.pinned == false)
        try catalog.setPinned(true, environmentId: "env")
        try catalog.setLabel("Render box", environmentId: "env")
        let reread = EnvironmentCatalog(file: catalog.file, credentials: catalog.credentials).load().first
        #expect(reread?.pinned == true)
        #expect(reread?.label == "Render box")
        // A later pairing keeps the pin.
        try catalog.add(EnvironmentRegistration(environmentId: "env", label: "Render box", httpBaseURL: URL(string: "https://studio.example")!),
                        token: "t")
        #expect(catalog.load().first?.pinned == true)

        // A document written before the flag existed reads as unpinned.
        let old = #"{"environmentId":"x","label":"X","httpBaseURL":"https://x.example","alternateRoutes":[],"enabled":true,"createdAt":0}"#
        let decoded = try JSONDecoder().decode(EnvironmentRegistration.self, from: Data(old.utf8))
        #expect(!decoded.pinned)
    }
}
