import Foundation
@testable import T3Protocol
import Testing
@testable import T3Store

/// The 6316 compact shell wire and `thread.patched` deltas (docs/research/nightly-diff-6316-perf.md P6), against
/// fixtures/transcripts/29-shellwire-6316.jsonl: the 6316 sandbox seen by a full subscription (request 1) and a compact one
/// with `acceptShellDeltas` (request 2) at once, every shell read in both forms, and one haiku turn.
struct ShellWireTests {
    struct Recording {
        /// Stream items per subscription request id, one array per Chunk.
        var chunks: [String: [[JSONValue]]] = [:]
        /// RPC results by request id.
        var exits: [String: JSONValue] = [:]
        /// HTTP shell bodies by path, in order.
        var http: [(path: String, body: JSONValue)] = []
    }

    static let recording: Recording = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try! String(contentsOf: root.appendingPathComponent("fixtures/transcripts/29-shellwire-6316.jsonl"), encoding: .utf8)
        var recording = Recording()
        for line in text.split(separator: "\n") {
            let record = try! JSONValue(parsing: Data(line.utf8))
            let body = record["body"]!
            if record["kind"]?.stringValue == "http", record["dir"]?.stringValue == "recv",
               let path = body["path"]?.stringValue, path.hasPrefix("api/orchestration/shell") {
                recording.http.append((path, body["body"]!))
            }
            guard record["kind"]?.stringValue == "ws", record["dir"]?.stringValue == "recv" else { continue }
            let messages = body.arrayValue ?? [body]
            for message in messages {
                guard let id = message["requestId"]?.stringValue else { continue }
                if message["_tag"]?.stringValue == "Chunk" { recording.chunks[id, default: []].append(message["values"]?.arrayValue ?? []) }
                if message["_tag"]?.stringValue == "Exit", let value = message["exit"]?["value"] { recording.exits[id] = value }
            }
        }
        return recording
    }()

    /// Applies one subscription's chunks and returns the shell after each chunk with its highest sequence.
    static func replay(_ id: String) throws -> [(sequence: Int, shell: ShellSnapshot)] {
        var reducer = ShellReducer()
        var states: [(Int, ShellSnapshot)] = []
        for chunk in recording.chunks[id] ?? [] {
            reducer.apply(try chunk.map { try $0.decode(as: ShellStreamItem.self) })
            if let shell = reducer.snapshot { states.append((shell.snapshotSequence, shell)) }
        }
        return states
    }

    @Test func theRecordingHoldsBothForms() throws {
        let compact = Self.recording.chunks["2"]!.joined()
        #expect(compact.contains { $0["kind"]?.stringValue == "thread.patched" })
        #expect(compact.contains { $0["compactShell"]?.boolValue == true })
        #expect(compact.contains { $0["kind"]?.stringValue == "snapshot" && $0["ids"] != nil })
        #expect(!Self.recording.chunks["1"]!.joined().contains { $0["kind"]?.stringValue == "thread.patched" || $0["compactShell"] != nil })
    }

    /// The compact stream with patches reaches the same rows as the full stream at every sequence both reached.
    @Test func compactStreamExpandsToTheFullStream() throws {
        let full = Dictionary(try Self.replay("1").map { ($0.sequence, $0.shell) }, uniquingKeysWith: { $1 })
        let compact = try Self.replay("2")
        var compared = 0
        for (sequence, shell) in compact {
            guard let reference = full[sequence] else { continue }
            #expect(shell.projects == reference.projects, "projects at \(sequence)")
            #expect(Dictionary(uniqueKeysWithValues: shell.threads.map { ($0.id, $0) })
                    == Dictionary(uniqueKeysWithValues: reference.threads.map { ($0.id, $0) }), "threads at \(sequence)")
            compared += 1
        }
        #expect(compared >= 8)
        // The renamed thread went through patches only after its first row.
        let last = try #require(compact.last?.shell)
        let renamed = try #require(last.threads.first { $0.id == ThreadId("7f87233a-b0b7-46f1-841e-4b42f234efff") })
        #expect(renamed.title == "Renamed thread")
        #expect(renamed.branch == nil)
        #expect(renamed.pinnedAt == nil)
        #expect(renamed.settledOverride == .settled)
        #expect(renamed.itemCount > 0)
        // And the server's own full shell, read after the stream, has the same row.
        let final = try Self.recording.http[2].body.decode(as: ShellHttpSnapshot.self).snapshot
        #expect(final.threads.first { $0.id == renamed.id } == renamed)
        #expect(!renamed.latestRunCompletedAt.isAbsent)
    }

    @Test func compactHttpShellExpandsToTheFullOne() throws {
        let bodies = Self.recording.http
        #expect(bodies.count == 4)
        for pair in stride(from: 0, to: bodies.count, by: 2) {
            #expect(!bodies[pair].path.contains("compact") && bodies[pair + 1].path.contains("compactShell=1"))
            #expect(bodies[pair + 1].body["ids"] != nil)
            let full = try bodies[pair].body.decode(as: ShellHttpSnapshot.self)
            let compact = try bodies[pair + 1].body.decode(as: ShellHttpSnapshot.self)
            #expect(compact.snapshot == full.snapshot)
            #expect(compact.projectIdentities == full.projectIdentities)
            // The same bytes through `JSONDecoder`, as `EnvironmentHTTP` never does but a test or cache might.
            let data = try JSONEncoder().encode(bodies[pair + 1].body)
            #expect(try JSONDecoder().decode(ShellHttpSnapshot.self, from: data).snapshot == full.snapshot)
        }
    }

    @Test func familyOlderSettledAndArchiveReadsExpand() throws {
        let exits = Self.recording.exits
        #expect(try exits["16"]!.decode(as: ShellThreadRead.self) == exits["13"]!.decode(as: ShellThreadRead.self))
        #expect(try exits["17"]!.decode(as: OlderSettledPage.self) == exits["14"]!.decode(as: OlderSettledPage.self))
        #expect(exits["17"]?["compactShell"] != nil && exits["18"]?["ids"] != nil)
        let archive = ShellWireFlags.expandedArchive(exits["18"]!)
        #expect(archive["ids"] == nil && archive["compactShell"] == nil)
        #expect(try archive.decode(as: ShellSnapshotArchive.self) == exits["15"]!.decode(as: ShellSnapshotArchive.self))
    }

    /// A cache written from expanded rows is the full form, which this and the previous build read alike.
    @Test func cachedShellFromCompactRowsHasNoCompactMarkers() throws {
        let compact = try Self.recording.http[1].body.decode(as: ShellHttpSnapshot.self).snapshot
        let data = try JSONEncoder().encode(compact)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("compactShell") && !text.contains("\"ids\""))
        #expect(try JSONDecoder().decode(ShellSnapshot.self, from: data) == compact)
    }

    /// Expansion leaves out the null keys whose field reads a missing key as null anyway. If a field starts telling them
    /// apart (`Tristate`, or no longer optional), its key belongs in `ShellWire.threadTristateNullKeys`.
    @Test func skippedNullKeysDecodeAlike() throws {
        guard case .object(var full) = try JSONValue(parsing: Data(baseThreadJSON.utf8)) else { throw CancellationError() }
        ShellWire.expandThread(&full, allNullKeys: true)
        let reference = try JSONValue.object(full).decode(as: ThreadShell.self)
        for key in ShellWire.threadNullKeys where !ShellWire.threadTristateNullKeys.contains(key) {
            var row = full
            row[key] = nil
            #expect(try JSONValue.object(row).decode(as: ThreadShell.self) == reference, "\(key)")
            #expect(try JSONDecoder().decode(ThreadShell.self, from: JSONEncoder().encode(JSONValue.object(row))) == reference, "\(key)")
        }
    }

    // MARK: Patches

    private func reducer(_ rows: [ThreadShell], sequence: Int = 1) -> ShellReducer {
        var reducer = ShellReducer()
        reducer.apply([.snapshot(ShellSnapshot(schemaVersion: 1, snapshotSequence: sequence, threads: rows, projects: [project()]),
                                 resolvedRepositoryIdentityRoots: nil)])
        return reducer
    }

    private func patch(_ sequence: Int, _ id: String, _ fields: [String: JSONValue], location: ShellLocation = .active) -> ShellStreamItem {
        .threadPatched(sequence: sequence, location: location, threadId: ThreadId(id), patch: fields)
    }

    /// A 5258 server sends full rows; a 6316 one sends full rows and patches. One connection takes both in turn.
    @Test func fullRowsAndPatchesMixOnOneConnection() {
        var r = reducer([thread("a")])
        r.apply([.threadUpdated(sequence: 2, location: .active, thread: thread("a") { $0.title = "Full" })])
        r.apply([patch(3, "a", ["title": .string("Patched"), "itemCount": .number(4)])])
        #expect(r.snapshot?.threads.first?.title == "Patched" && r.snapshot?.threads.first?.itemCount == 4)
        r.apply([.threadUpdated(sequence: 4, location: .active, thread: thread("a") { $0.title = "Full again" })])
        #expect(r.snapshot?.threads.first?.title == "Full again" && r.snapshot?.threads.first?.itemCount == 0)
        #expect(r.snapshot?.snapshotSequence == 4)
    }

    @Test func recorded5258ShellStillReduces() throws {
        var r = ShellReducer()
        for chunk in try recordedShellChunks("27-nightly-5258.jsonl") { r.apply(chunk) }
        #expect(r.snapshot?.threads.isEmpty == false)
    }

    @Test func nullClearsAField() {
        var r = reducer([thread("a") {
            $0.branch = "feature"
            $0.latestRunCompletedAt = .value(T3Timestamp("2026-06-20T00:00:01.000Z"))
            $0.pinnedAt = T3Timestamp("2026-06-20T00:00:02.000Z")
        }])
        r.apply([patch(2, "a", ["branch": .null, "latestRunCompletedAt": .null, "pinnedAt": .null])])
        let row = r.snapshot?.threads.first
        #expect(row?.branch == nil && row?.pinnedAt == nil && row?.latestRunCompletedAt == .null)
    }

    @Test func anArchivePatchTakesTheThreadOut() {
        var r = reducer([thread("a"), thread("b")])
        let changes = r.apply([patch(2, "a", ["archivedAt": .string("2026-06-21T00:00:00.000Z")], location: .archive)])
        #expect(r.snapshot?.threads.map(\.id) == [ThreadId("b")])
        #expect(r.snapshot?.archivedThreads.isEmpty == true && r.snapshot?.snapshotSequence == 2)
        #expect(changes.threadsRemoved == [ThreadId("a")] && changes.threadsActivityOnly.isEmpty)
    }

    /// T3 drops a patch for a thread it doesn't hold, cursor included (shellReducer.ts:204-205 at 6316).
    @Test func aPatchForAnUnknownThreadChangesNothing() {
        var r = reducer([thread("a")])
        let before = r.snapshot
        let changes = r.apply([patch(2, "nobody", ["title": .string("Ghost")])])
        #expect(r.snapshot == before && changes.isEmpty)
    }

    @Test func aPatchThatDoesNotDecodeIsDropped() {
        var r = reducer([thread("a")])
        let before = r.snapshot
        r.apply([patch(2, "a", ["itemCount": .string("many")])])
        #expect(r.snapshot == before)
    }

    @Test func aPatchOfUnmodeledFieldsWakesNothing() {
        var r = reducer([thread("a")])
        let changes = r.apply([patch(2, "a", ["toolOverrides": .object(["mcpServers": .object([:])])])])
        #expect(changes.isEmpty && r.snapshot?.snapshotSequence == 2)
    }

    /// Every field this build models takes a patch: a row patched with all of another row's fields becomes that row.
    @Test func everyModeledFieldTakesAPatch() throws {
        let rows = Self.recording.exits["13"]!["threads"]!.arrayValue!
        let target = try rows[0].decode(as: ThreadShell.self)
        let encoded = try JSONValueDecoder().decode([String: JSONValue].self, from: JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(target)))
        var row = thread(target.id.rawValue)
        for (key, value) in encoded where key != "id" {
            #expect(try row.apply(patchKey: key, value), "\(key) has no patch case")
        }
        #expect(row == target)
        #expect(try !row.apply(patchKey: "toolOverrides", .null))
    }

    // MARK: Activity ticks from patch keys (P1)

    @Test func activityPatchesSkipTheRowComparison() {
        let working = thread("a") { $0.status = .running; $0.latestRunCompletedAt = .null }
        var r = reducer([working, thread("b") { $0.latestRunCompletedAt = .null }])
        var changes = r.apply([patch(2, "a", ["itemCount": .number(3), "visibleItemCount": .number(3), "updatedAt": .string("2026-06-20T00:00:05.000Z")])])
        #expect(changes.threadsActivityOnly == [ThreadId("a")])
        changes.merge(r.apply([patch(3, "b", ["title": .string("Renamed")])]))
        #expect(changes.threadsActivityOnly == [ThreadId("a")])
        changes.merge(r.apply([patch(4, "a", ["status": .string("completed")])]))
        #expect(changes.threadsActivityOnly.isEmpty && changes.threadsUpdated == [ThreadId("a"), ThreadId("b")])
        // A full row in the same batch as an activity patch counts as structural.
        let mixed = r.apply([patch(5, "b", ["itemCount": .number(1)]), .threadUpdated(sequence: 6, location: .active, thread: thread("b") { $0.title = "Full" })])
        #expect(mixed.threadsActivityOnly.isEmpty)
    }

    @Test func patchKeysClassifyLikeRows() {
        let row = thread("a") { $0.latestRunCompletedAt = .null }
        #expect(ShellTick.classify(before: row, patchKeys: ["updatedAt", "itemCount", "visibleItemCount", "latestVisibleMessage"]) == .activity)
        #expect(ShellTick.classify(before: row, patchKeys: ["updatedAt", "status"]) == .structural)
        // Without `latestRunCompletedAt` the stamp is status, as `classify(before:after:)` says.
        #expect(ShellTick.classify(before: thread("old"), patchKeys: ["updatedAt"]) == .structural)
    }

    @Test func theMergeTakesTheHintForActivityRows() {
        let a = thread("a") { $0.latestRunCompletedAt = .null }
        var shell = ShellSnapshot(schemaVersion: 1, snapshotSequence: 1, threads: [a], projects: [project()])
        var merged = MergedShell()
        merged.set(shell, environmentId: "env")
        shell.threads[0].itemCount = 2
        merged.set(shell, environmentId: "env", activityOnly: [a.id])
        #expect(merged.lastActivityOnly)
        shell.threads[0].title = "Renamed"
        merged.set(shell, environmentId: "env")
        #expect(!merged.lastActivityOnly)
    }
}

/// The archived shell's rows, for comparing the two forms.
private struct ShellSnapshotArchive: Decodable, Equatable {
    var projects: [ProjectShell]
    var threads: [ThreadShell]
}
