import Darwin
import Foundation
import SQLite3

/// A snapshot of a T3 home's database taken before CandyWrapper starts a newer runtime on it, so a
/// version that fails to start can go back without leaving a database it half migrated. Follows T3's
/// service launcher (serviceLauncher.ts:75-370, 3417bc385): the main file, WAL and shared-memory
/// file, cloned on APFS, checked for space before the server stops, restored over the live files.
public struct DatabaseBackup: Sendable {
    /// `DB_FILE_SUFFIXES`.
    static let suffixes = ["", "-wal", "-shm"]
    /// `RESTORE_MARKER`: a trial or restore remains pending. Removed first when the backup goes.
    /// Recovery must check that no process owns the home before restoring its files.
    static let restoreMarker = "restore-pending"
    /// In a backup of a home that had no database yet. Without it, a backup whose main file went missing would
    /// read the same, and the restore would delete the live database.
    static let absentMarker = "no-database"

    public let database: URL
    public let directory: URL

    /// `<home>/userdata/statev2.sqlite` (apps/server/src/config.ts:144).
    public static func database(home: URL) -> URL { home.appending(path: "userdata/statev2.sqlite") }

    /// `databaseBackupBlocker`: nil when a backup fits in `root`'s volume, else T3's reason. A clone on
    /// the same APFS volume needs room only for what the new server rewrites: a tenth of the database,
    /// at least 1 GiB. Anything else needs a full copy plus 5%.
    public static func blocker(database: URL, root: URL) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: database.path) else { return nil }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let files = suffixes.compactMap { info(database.path + $0) }
        let size = Double(files.reduce(0) { $0 + $1.size })
        guard let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map(Double.init) else { return nil }
        let full = size * 1.05
        if free >= full { return nil }
        let rootDevice = info(root.path)?.device
        let clones = files.allSatisfy { $0.device == rootDevice && $0.links == 1 }
        let needed = clones ? max(Double(1 << 30), size * 0.1) : full
        if free >= needed { return nil }
        let gb = { (bytes: Double) in String(format: "%.1f", bytes / Double(1 << 30)) }
        return "Not enough free disk space to back up the database before updating: \(gb(needed)) GB needed, \(gb(free)) GB free. Free up disk space and try again. The server was not stopped."
    }

    /// `backupDatabaseOnce`: copies the files that exist into `directory`, through a staging folder.
    /// Nil for a missing database unless `includeMissing` records its absence for a trial rollback.
    /// Call it only while no server runs on the home.
    public static func make(database: URL, in directory: URL, includeMissing: Bool = false) throws -> DatabaseBackup? {
        let fm = FileManager.default
        guard includeMissing || fm.fileExists(atPath: database.path) else { return nil }
        // A backup whose restore never finished is the only good copy left.
        if pending(database: database, in: directory) != nil {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: directory.path,
                NSLocalizedDescriptionKey: "The database saved before an earlier update is still waiting to be put back"])
        }
        try? fm.removeItem(at: directory)
        try? fm.removeItem(at: retained(directory))
        let staging = directory.deletingLastPathComponent().appending(path: directory.lastPathComponent + ".staging")
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            // SQLite keeps -wal and -shm beside the resolved file, not beside a symlink to it.
            let live = try restoreTarget(database.path)
            if fm.fileExists(atPath: live) {
                let snapshot = try openSnapshot(live)
                defer { sqlite3_close(snapshot) }
                for suffix in suffixes where fm.fileExists(atPath: live + suffix) {
                    if suffix == "-shm", snapshot != nil { continue }
                    // copyItem clones on APFS, so a large database takes no time and no space. It copies a symlink as
                    // a link, where `cp -c` follows it, so it gets the file a symlink resolves to.
                    try fm.copyItem(atPath: try restoreTarget(live + suffix), toPath: staging.appending(path: "database" + suffix).path)
                }
            } else {
                try Data().write(to: staging.appending(path: absentMarker))
            }
            try fm.moveItem(at: staging, to: directory)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        return DatabaseBackup(database: database, directory: directory)
    }

    /// `openDatabaseSnapshot` (serviceLauncher.ts at 6360, #58112, #58198): a read transaction held while the files
    /// are copied. Without it, a `t3` command that closes the database between two copies moves the WAL's commits
    /// into the main file and deletes the WAL, and the backup lacks them. `-shm` stays out of such a backup: its
    /// count could make SQLite trust pages the copy caught halfway. Nil for a file that isn't a database, which
    /// nothing can lock, so it's copied as it is.
    ///
    /// T3's server stops cleanly by deleting `-wal` and `-shm`, and the system's SQLite won't create them for a
    /// read-only connection: it answers "unable to open database file" (1.22.0 failed every update this way). Such a
    /// database opens read-write instead, as its server does. With no WAL there is nothing to fold on close, so the
    /// main file stays byte for byte. A WAL left without its `-shm` is folded on close, after the copy, which the
    /// next server start would do anyway.
    private static func openSnapshot(_ path: String) throws -> OpaquePointer? {
        var failure = ""
        for flags in [SQLITE_OPEN_READONLY, SQLITE_OPEN_READWRITE] {
            var db: OpaquePointer?
            var code = sqlite3_open_v2(path, &db, flags, nil)
            // Another process opening or closing the database holds its locks briefly.
            sqlite3_busy_timeout(db, 5_000)
            if code == SQLITE_OK { code = sqlite3_exec(db, "BEGIN; SELECT count(*) FROM sqlite_schema;", nil, nil, nil) }
            if code == SQLITE_OK { return db }
            failure = db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code)"
            sqlite3_close(db)
            if code == SQLITE_NOTADB { return nil }
            if code & 0xFF != SQLITE_CANTOPEN { break }
        }
        throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: path,
            NSLocalizedDescriptionKey: "The database could not be read for its backup: \(failure)"])
    }

    /// `restoreDatabaseBackup`: puts every saved file back and removes a sidecar the backup didn't have.
    /// Call it only once the server that used the database has exited. It marks the backup first, with
    /// `previous`, the runtime the failed update goes back to (nil for T3's own), so a restore that fails or
    /// is cut off shows up in `pending` and runs again, and goes back, before a server starts on the home.
    public func restore(previous: String? = nil) throws {
        let fm = FileManager.default
        try armRestore(previous: previous)
        let main = try Self.restoreTarget(database.path)
        for suffix in Self.suffixes {
            let live = suffix.isEmpty ? database.path : main + suffix, saved = directory.appending(path: "database" + suffix).path
            guard fm.fileExists(atPath: saved) else {
                if suffix.isEmpty, !fm.fileExists(atPath: directory.appending(path: Self.absentMarker).path) {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: saved,
                        NSLocalizedDescriptionKey: "The saved database is missing from \(directory.path)"])
                }
                // It must go: SQLite would replay the failed version's WAL over the old file.
                do { try fm.removeItem(atPath: live) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
                continue
            }
            // Into the file a symlinked database resolves to, keeping the link. Copied beside it, then renamed
            // over it, so a failed copy leaves the live file whole.
            let target = try Self.restoreTarget(live)
            let incoming = target + ".candy-restore"
            try? fm.removeItem(atPath: incoming)
            try fm.copyItem(atPath: saved, toPath: incoming)
            guard rename(incoming, target) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target]) }
        }
    }

    /// Arm recovery before the first start of a trial version, including a crash before it answers.
    public func armRestore(previous: String?) throws {
        let marker = directory.appending(path: Self.restoreMarker)
        if !FileManager.default.fileExists(atPath: marker.path) {
            try Data((previous ?? "").utf8).write(to: marker, options: .atomic)
        }
    }

    /// The backup in `directory` when a restore of it started and never finished (`databaseRestorePending`).
    public static func pending(database: URL, in directory: URL) -> DatabaseBackup? {
        FileManager.default.fileExists(atPath: directory.appending(path: restoreMarker).path)
            ? DatabaseBackup(database: database, directory: directory) : nil
    }

    /// The runtime the update that made this backup goes back to, from its restore marker: nil for T3's own.
    public var previousRuntime: String? {
        let text = (try? String(contentsOf: directory.appending(path: Self.restoreMarker), encoding: .utf8)) ?? ""
        return text.isEmpty ? nil : text
    }

    /// `restoreTarget`: where `path`'s symlinks lead, even when the last target is missing. Any other failure,
    /// a link loop included, throws rather than write over the link.
    static func restoreTarget(_ path: String) throws -> String {
        var current = path
        for _ in 0..<40 {
            if let real = realpath(current, nil) {
                defer { free(real) }
                return String(cString: real)
            }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard let link = try? FileManager.default.destinationOfSymbolicLink(atPath: current) else { return current }
            if link.hasPrefix("/") { current = link; continue }
            // Joined without normalizing, so a `..` follows directory links the way the filesystem does.
            guard let parent = realpath((current as NSString).deletingLastPathComponent, nil) else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            current = String(cString: parent) + "/" + link
            free(parent)
        }
        throw POSIXError(.ELOOP)
    }

    /// Removes the backup. The restore marker goes first and has to, so a backup that is only partly removed
    /// is never restored again over what a server wrote since.
    public func discard() throws {
        let fm = FileManager.default
        let marker = directory.appending(path: Self.restoreMarker)
        if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }
        try? fm.removeItem(at: directory)
    }

    /// `#retainDatabaseBackup` (6360, #57965): after a rollback the saved database stays, out of crash recovery's
    /// way, until the next update makes its own backup.
    public func retain() throws {
        let fm = FileManager.default
        let marker = directory.appending(path: Self.restoreMarker)
        if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }
        let kept = Self.retained(directory)
        try? fm.removeItem(at: kept)
        try? fm.moveItem(at: directory, to: kept)
    }

    static func retained(_ directory: URL) -> URL {
        directory.deletingLastPathComponent().appending(path: directory.lastPathComponent + ".retained")
    }

    private static func info(_ path: String) -> (size: Int64, device: dev_t, links: nlink_t)? {
        var s = stat()
        guard stat(path, &s) == 0 else { return nil }
        return (s.st_size, s.st_dev, s.st_nlink)
    }
}
