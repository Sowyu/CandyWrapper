import AppKit
import SQLite3
import Testing
@testable import Features

struct SQLitePreviewTests {
    /// A database file built with `statements`, read back as the bytes the viewer gets.
    private func database(_ statements: String) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sqlite-preview-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, statements, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        return try Data(contentsOf: url)
    }

    @Test func listsTablesAndPagesRows() throws {
        let data = try database(#"""
            CREATE TABLE people (id INTEGER, name TEXT, photo BLOB, note TEXT);
            INSERT INTO people VALUES (1, 'Ada', x'0102', NULL), (2, 'Grace', x'01', '\#(String(repeating: "x", count: 1100))');
            CREATE TABLE "odd ""name""" (v);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 120) INSERT INTO "odd ""name""" SELECT i FROM n;
            CREATE INDEX people_name ON people(name);
            """#)
        let preview = try SQLitePreview(data)
        #expect(preview.tables == [.init(name: "odd \"name\"", count: 120), .init(name: "people", count: 2)])
        let people = try preview.page("people", 0)
        #expect(people.columns == ["id", "name", "photo", "note"])
        #expect(people.rows[0] == ["1", "Ada", "[blob: 2 bytes]", "NULL"])
        #expect(people.rows[1][2] == "[blob: 1 byte]")
        #expect(people.rows[1][3].count == 1024)
        #expect(try preview.page("odd \"name\"", 2).rows.map { $0[0] } == (101...120).map(String.init))
        #expect(throws: SQLitePreview.Failure.tableUnavailable) { try preview.page("missing", 0) }
    }

    @Test func refusesWritesAndBadFiles() throws {
        let preview = try SQLitePreview(try database("CREATE TABLE t (v); INSERT INTO t VALUES (1);"))
        // A table name can't smuggle a statement in: it must be one the database listed.
        #expect(throws: SQLitePreview.Failure.tableUnavailable) { try preview.page("t; DROP TABLE t", 0) }
        #expect(try preview.page("t", 0).rows == [["1"]])
        #expect(throws: SQLitePreview.Failure.parse) { try SQLitePreview(Data("not a database".utf8)) }
        #expect(throws: SQLitePreview.Failure.parse) { try SQLitePreview(Data()) }
        let many = (0...100).map { "CREATE TABLE t\($0) (v);" }.joined()
        #expect(throws: SQLitePreview.Failure.tooManyTables) { try SQLitePreview(try database(many)) }
        #expect(SQLitePreview.handles("a/b.sqlite3") && SQLitePreview.handles("x.DB".lowercased()) && !SQLitePreview.handles("x.dbx"))
    }
}
