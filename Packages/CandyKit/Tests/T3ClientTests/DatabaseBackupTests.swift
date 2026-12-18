import Foundation
import SQLite3
import Testing
@testable import T3Client

struct DatabaseBackupTests {
    /// A trial that migrated the database and left a WAL behind goes back to the exact files it started from.
    @Test func restoresTheSnapshotAndDropsSidecarsItDidNotHave() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(path: "home")
        let database = DatabaseBackup.database(home: home)
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("before".utf8).write(to: database)
        try Data("shm".utf8).write(to: URL(filePath: database.path + "-shm"))

        #expect(DatabaseBackup.blocker(database: database, root: root.appending(path: "backups")) == nil)
        let backup = try #require(try DatabaseBackup.make(database: database, in: root.appending(path: "backups/one")))

        try Data("migrated".utf8).write(to: database)
        try Data("wal".utf8).write(to: URL(filePath: database.path + "-wal"))
        try backup.restore()
        #expect(try String(contentsOf: database, encoding: .utf8) == "before")
        #expect(try String(contentsOf: URL(filePath: database.path + "-shm"), encoding: .utf8) == "shm")
        #expect(!FileManager.default.fileExists(atPath: database.path + "-wal"))

        try backup.discard()
        #expect(!FileManager.default.fileExists(atPath: backup.directory.path))
        // A home with no database yet has nothing to back up.
        #expect(try DatabaseBackup.make(database: root.appending(path: "none.sqlite"), in: root.appending(path: "backups/two")) == nil)
    }

    /// A database that links to its file elsewhere is saved and put back through the link, which stays a link.
    @Test func followsASymlinkedDatabase() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let real = root.appending(path: "elsewhere/state.sqlite")
        try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("before".utf8).write(to: real)
        let database = DatabaseBackup.database(home: root.appending(path: "home"))
        try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Relative, so a copied link would dangle in the backup folder.
        try fm.createSymbolicLink(atPath: database.path, withDestinationPath: "../../elsewhere/state.sqlite")

        let backup = try #require(try DatabaseBackup.make(database: database, in: root.appending(path: "backups/one")))
        try Data("migrated".utf8).write(to: real)
        try backup.restore()
        #expect(try String(contentsOf: real, encoding: .utf8) == "before")
        #expect(try fm.destinationOfSymbolicLink(atPath: database.path) == "../../elsewhere/state.sqlite")
    }

    /// Commits that are only in the WAL are in the backup, and nothing else can fold them away while it copies: a
    /// `t3` command closing the database mid-copy used to lose them (serviceLauncher.test.ts at 6360, #58112).
    @Test func keepsCommitsThatAreOnlyInTheWAL() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        // Through a symlink, whose WAL sits beside the real file.
        let real = root.appending(path: "elsewhere/state.sqlite")
        try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = DatabaseBackup.database(home: root.appending(path: "home"))
        try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: database, withDestinationURL: real)

        func sql(_ text: String, _ db: OpaquePointer?) { #expect(sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK) }
        func count(_ url: URL) -> Int32 {
            var db: OpaquePointer?, statement: OpaquePointer?
            defer { sqlite3_finalize(statement); sqlite3_close(db) }
            guard sqlite3_open(url.path, &db) == SQLITE_OK, sqlite3_prepare_v2(db, "SELECT count(*) FROM events", -1, &statement, nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_ROW else { return -1 }
            return sqlite3_column_int(statement, 0)
        }
        var server: OpaquePointer?
        #expect(sqlite3_open(real.path, &server) == SQLITE_OK)
        sql("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0; CREATE TABLE events (payload TEXT); INSERT INTO events VALUES ('a'); PRAGMA wal_checkpoint(TRUNCATE); INSERT INTO events VALUES ('only in WAL');", server)

        let directory = root.appending(path: "backups/one")
        let backup = try #require(try DatabaseBackup.make(database: database, in: directory))
        #expect(fm.fileExists(atPath: directory.appending(path: "database-wal").path))
        #expect(!fm.fileExists(atPath: directory.appending(path: "database-shm").path))

        sql("DELETE FROM events", server)
        sqlite3_close(server)
        #expect(count(real) == 0)
        try backup.restore()
        #expect(count(real) == 2)

        // After the rollback the copy stays until the next backup, out of recovery's way.
        try backup.retain()
        #expect(DatabaseBackup.pending(database: database, in: directory) == nil)
        #expect(fm.fileExists(atPath: directory.path + ".retained/database"))
        _ = try DatabaseBackup.make(database: database, in: directory)
        #expect(!fm.fileExists(atPath: directory.path + ".retained"))
    }

    /// A server that stopped cleanly leaves a WAL-mode database with no `-wal` or `-shm`, which the system's SQLite
    /// refuses to open read-only. 1.22.0 failed every update there with "unable to open database file".
    @Test func backsUpADatabaseItsServerClosedCleanly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let database = DatabaseBackup.database(home: root.appending(path: "home"))
        try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        var server: OpaquePointer?
        #expect(sqlite3_open(database.path, &server) == SQLITE_OK)
        #expect(sqlite3_exec(server, "PRAGMA journal_mode = WAL; CREATE TABLE events (payload TEXT); INSERT INTO events VALUES ('a'); PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(server)
        // T3's bundled SQLite deletes both on close; the system's keeps them.
        try? fm.removeItem(atPath: database.path + "-wal")
        try? fm.removeItem(atPath: database.path + "-shm")
        let before = try Data(contentsOf: database)

        let directory = root.appending(path: "backups/one")
        let backup = try #require(try DatabaseBackup.make(database: database, in: directory))
        #expect(try Data(contentsOf: directory.appending(path: "database")) == before)
        #expect(try Data(contentsOf: database) == before)
        try backup.restore()
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        #expect(sqlite3_prepare_v2(db, "SELECT count(*) FROM events", -1, &statement, nil) == SQLITE_OK)
        #expect(sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 1)
    }

    /// A backup that lost its main file must not delete the live database. One of a home without a database does.
    @Test func onlyABackupOfAnEmptyHomeRemovesTheDatabase() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let database = DatabaseBackup.database(home: root.appending(path: "home"))
        try fm.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        let empty = try #require(try DatabaseBackup.make(database: database, in: root.appending(path: "backups/empty"), includeMissing: true))
        try Data("new".utf8).write(to: database)
        try empty.restore()
        #expect(!fm.fileExists(atPath: database.path))

        try Data("live".utf8).write(to: database)
        let damaged = try #require(try DatabaseBackup.make(database: database, in: root.appending(path: "backups/damaged")))
        try fm.removeItem(at: damaged.directory.appending(path: "database"))
        #expect(throws: (any Error).self) { try damaged.restore() }
        #expect(try String(contentsOf: database, encoding: .utf8) == "live")
    }

    /// A restore that fails stays pending, so it runs again before a server starts, and no new backup replaces it.
    @Test func aFailedRestoreStaysPending() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "dbbackup-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let database = DatabaseBackup.database(home: root.appending(path: "home"))
        let userdata = database.deletingLastPathComponent()
        try fm.createDirectory(at: userdata, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: database)
        let directory = root.appending(path: "backups/one")
        let backup = try #require(try DatabaseBackup.make(database: database, in: directory))
        #expect(DatabaseBackup.pending(database: database, in: directory) == nil)

        try Data("migrated".utf8).write(to: database)
        // A folder that takes no new file fails the restore after it marked the backup.
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: userdata.path)
        #expect(throws: (any Error).self) { try backup.restore(previous: "0.0.46-nightly.20261011.2994") }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: userdata.path)
        #expect(try String(contentsOf: database, encoding: .utf8) == "migrated")

        let pending = try #require(DatabaseBackup.pending(database: database, in: directory))
        // The marker keeps the runtime to go back to for a restore that runs again after a crash.
        #expect(pending.previousRuntime == "0.0.46-nightly.20261011.2994")
        #expect(throws: (any Error).self) { try DatabaseBackup.make(database: database, in: directory) }
        try pending.restore()
        #expect(try String(contentsOf: database, encoding: .utf8) == "before")
        try pending.discard()
        #expect(DatabaseBackup.pending(database: database, in: directory) == nil)
        #expect(!fm.fileExists(atPath: directory.path))
    }
}
