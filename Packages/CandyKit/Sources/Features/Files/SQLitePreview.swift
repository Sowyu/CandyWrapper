import Foundation
import SQLite3

/// A read-only SQLite database for the table viewer (binaryPreview.worker.ts at 6347). The bytes load into memory
/// with `sqlite3_deserialize` read-only, so nothing touches disk; queries run with `query_only` and an untrusted
/// schema, as T3's do, and skip virtual tables.
public final class SQLitePreview: @unchecked Sendable {
    public struct Table: Equatable, Sendable { public var name: String; public var count: Int }
    public struct Page: Equatable, Sendable { public var columns: [String]; public var rows: [[String]] }

    public enum Failure: Error, Equatable {
        case tooLarge, parse, tooManyTables, tableUnavailable
        public var message: String {
            switch self {
            case .tooLarge: "This file is too large to preview."
            case .parse: "Could not parse this file."
            case .tooManyTables: "Database previews are limited to 100 tables."
            case .tableUnavailable: "This table is unavailable."
            }
        }
    }

    /// `BINARY_PREVIEW_MAX_BYTES` and `SQLITE_PAGE_SIZE`.
    public static let maxBytes = 50 * 1024 * 1024
    public static let pageSize = 50

    public let tables: [Table]
    private let db: OpaquePointer
    private let lock = NSLock()

    public static func handles(_ path: String) -> Bool {
        let lower = path.lowercased()
        return [".sqlite", ".sqlite3", ".db"].contains { lower.hasSuffix($0) }
    }

    public init(_ data: Data, allowLarge: Bool = false) throws(Failure) {
        guard allowLarge || data.count <= Self.maxBytes else { throw .tooLarge }
        guard !data.isEmpty else { throw .parse }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_MEMORY, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            throw .parse
        }
        // SQLite frees the buffer with sqlite3_free, so it must come from sqlite3_malloc64.
        guard let buffer = sqlite3_malloc64(sqlite3_uint64(max(1, data.count))) else { sqlite3_close(db); throw .parse }
        data.withUnsafeBytes { _ = memcpy(buffer, $0.baseAddress!, data.count) }
        let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY)
        guard sqlite3_deserialize(db, "main", buffer.assumingMemoryBound(to: UInt8.self), sqlite3_int64(data.count), sqlite3_int64(data.count), flags) == SQLITE_OK else {
            sqlite3_close(db)
            throw .parse
        }
        self.db = db
        guard Self.exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;") else { sqlite3_close(db); throw .parse }
        guard let names = Self.query(db, "SELECT name FROM sqlite_schema WHERE type='table' AND substr(name, 1, 7) != 'sqlite_' AND sql NOT LIKE 'CREATE VIRTUAL TABLE%' ORDER BY name LIMIT 101")
        else { sqlite3_close(db); throw .parse }
        guard names.count <= 100 else { sqlite3_close(db); throw .tooManyTables }
        tables = names.map { row in
            let name = row[0] ?? ""
            let cell = Self.query(db, "SELECT count(*) FROM \(Self.quote(name))")?.first?.first ?? nil
            let count = cell.flatMap { Int($0) } ?? 0
            return Table(name: name, count: count)
        }
    }

    deinit { sqlite3_close(db) }

    /// Rows `page * 50 ..< page * 50 + 50` of `table`: at most 50 columns, cells cut at 1,024 characters, blobs as
    /// their length.
    public func page(_ table: String, _ page: Int) throws(Failure) -> Page {
        guard tables.contains(where: { $0.name == table }), page >= 0 else { throw .tableUnavailable }
        lock.lock()
        defer { lock.unlock() }
        do {
            guard let info = Self.query(db, "PRAGMA table_xinfo(\(Self.quote(table)))") else { throw .tableUnavailable }
            // Hidden columns (virtual-table internals) are skipped, as `row[6] !== 1` does.
            let columns = Array(info.filter { $0.count > 6 && $0[6] != "1" }.compactMap { $0[1] ?? nil }.prefix(50))
            guard !columns.isEmpty else { return Page(columns: [], rows: []) }
            let fields = columns.map { name in
                let field = Self.quote(name)
                return "CASE WHEN typeof(\(field)) = 'blob' THEN '[blob: ' || length(\(field)) || CASE length(\(field)) WHEN 1 THEN ' byte]' ELSE ' bytes]' END ELSE substr(CAST(\(field) AS TEXT), 1, 1024) END"
            }
            let sql = "SELECT \(fields.joined(separator: ",")) FROM \(Self.quote(table)) LIMIT \(Self.pageSize) OFFSET \(page * Self.pageSize)"
            guard let rows = Self.query(db, sql) else { throw .tableUnavailable }
            return Page(columns: columns, rows: rows.map { $0.map { $0 ?? "NULL" } })
        }
    }

    static func quote(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    private static func exec(_ db: OpaquePointer, _ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    private static func query(_ db: OpaquePointer, _ sql: String) -> [[String?]]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return rows }
            guard step == SQLITE_ROW else { return nil }
            rows.append((0..<sqlite3_column_count(statement)).map { i in
                sqlite3_column_text(statement, i).map { String(cString: $0) }
            })
        }
    }
}
