//
//  SQLitePrimaryKeyRebuildTests.swift
//  SQLiteDriverTests
//

import Foundation
import TableProPluginKit
import Testing

struct SQLitePrimaryKeyRebuildTests {
    private enum TestError: Error {
        case verification(String)
    }

    private func withDriver(
        _ setup: [String], _ body: (SQLitePluginDriver) async throws -> Void
    ) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sqlite-pk-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let driver = SQLitePluginDriver(config: DriverConnectionConfig(
            host: "", port: 0, username: "", password: "", database: url.path
        ))
        try await driver.connect()
        defer { driver.disconnect() }
        for statement in ["PRAGMA foreign_keys = ON"] + setup { _ = try await driver.execute(query: statement) }
        try await body(driver)
    }

    private func run(_ plan: PluginColumnReorderPlan, on driver: SQLitePluginDriver) async throws {
        for sql in plan.prologue { _ = try await driver.execute(query: sql) }
        try await driver.beginTransaction()
        do {
            for sql in plan.statements { _ = try await driver.execute(query: sql) }
            for check in plan.verifications {
                let rows = try await driver.execute(query: check.sql).rows
                if !rows.isEmpty { throw TestError.verification(check.failureMessageFormat) }
            }
            try await driver.commitTransaction()
        } catch {
            try await driver.rollbackTransaction()
            for sql in plan.epilogue { _ = try await driver.execute(query: sql) }
            throw error
        }
        for sql in plan.epilogue { _ = try await driver.execute(query: sql) }
    }

    private func plan(_ change: PluginTableRespecification, on driver: SQLitePluginDriver) async throws -> PluginColumnReorderPlan {
        let candidate = try await driver.generateTableRebuildPlan(table: "t", schema: nil, respecification: change)
        return try #require(candidate)
    }

    private func changeKey(_ columns: [String], on driver: SQLitePluginDriver) async throws {
        let prepared = try await plan(.init(primaryKeyColumns: columns), on: driver)
        try await run(prepared, on: driver)
    }

    private func values(_ sql: String, on driver: SQLitePluginDriver) async throws -> [String] {
        try await driver.execute(query: sql).rows.compactMap { $0.first?.asText }
    }

    private func key(on driver: SQLitePluginDriver) async throws -> [String] {
        try await values("SELECT name FROM pragma_table_info('t') WHERE pk > 0 ORDER BY pk", on: driver)
    }

    @Test("Moving and removing an INTEGER rowid alias keeps real columns, indexes, generated values, triggers and views")
    func movesRowidAliasAndKeepsDependencies() async throws {
        try await withDriver([
            """
            CREATE TABLE t (id INTEGER PRIMARY KEY AUTOINCREMENT, code INTEGER,
                title TEXT CHECK (length(title) > 0), label TEXT AS (upper(title)))
            """,
            "INSERT INTO t (id, code, title) VALUES (4, 200, 'a'), (20, 100, 'b')",
            "CREATE INDEX by_title ON t(title)",
            "CREATE VIEW titles AS SELECT label FROM t",
            "CREATE TABLE audit (code INTEGER)",
            "CREATE TRIGGER log_edit AFTER UPDATE OF title ON t BEGIN INSERT INTO audit VALUES (NEW.code); END"
        ]) { driver in
            try await changeKey(["code"], on: driver)
            #expect(try await key(on: driver) == ["code"])
            #expect(try await values("SELECT printf('%d/%d/%s', rowid, id, label) FROM t ORDER BY id", on: driver) == ["200/4/A", "100/20/B"])
            #expect(try await values("SELECT name FROM pragma_index_list('t') WHERE name = 'by_title'", on: driver) == ["by_title"])
            #expect(try await values("SELECT name FROM sqlite_sequence WHERE name = 't'", on: driver).isEmpty)
            try await changeKey([], on: driver)
            #expect(try await key(on: driver).isEmpty)
            #expect(try await values("SELECT rowid FROM t ORDER BY id", on: driver) == ["200", "100"])
            _ = try await driver.execute(query: "UPDATE t SET title = 'changed' WHERE id = 20")
            #expect(try await values("SELECT code FROM audit", on: driver) == ["100"])
            #expect(try await values("SELECT label FROM titles ORDER BY label", on: driver) == ["A", "CHANGED"])
        }
    }

    @Test("A composite key retains indexed terms, its name, conflict action and WITHOUT ROWID options")
    func reordersWithoutRowidKey() async throws {
        try await withDriver([
            """
            CREATE TABLE t (word TEXT, num INTEGER, CONSTRAINT key_name PRIMARY KEY (
                word COLLATE NOCASE DESC, num) ON CONFLICT REPLACE) WITHOUT ROWID, STRICT
            """,
            "INSERT INTO t VALUES ('A', 1)"
        ]) { driver in
            try await changeKey(["num", "word"], on: driver)
            #expect(try await key(on: driver) == ["num", "word"])
            let terms = try await values("""
                SELECT name || '/' || coll || '/' || desc FROM pragma_index_xinfo(
                    (SELECT name FROM pragma_index_list('t') WHERE origin = 'pk')
                ) WHERE key = 1 ORDER BY seqno
                """, on: driver)
            #expect(terms == ["num/BINARY/0", "word/NOCASE/1"])
            let ddl = try #require(try await values("SELECT sql FROM sqlite_master WHERE name = 't'", on: driver).first)
            #expect(ddl.contains("CONSTRAINT key_name PRIMARY KEY"))
            #expect(ddl.contains("ON CONFLICT REPLACE"))
            #expect(ddl.contains("WITHOUT ROWID, STRICT"))
            await #expect(throws: SQLitePluginError.self) { try await changeKey([], on: driver) }
            #expect(try await values("SELECT word FROM t", on: driver) == ["A"])
        }
    }

    @Test("An invalid new INTEGER key rolls back without filling NULL, replacing a row or modifying the old schema", arguments: ["NULL", "7"])
    func refusesInvalidKey(badValue: String) async throws {
        try await withDriver([
            "CREATE TABLE t (id INTEGER PRIMARY KEY, code INTEGER DEFAULT NULL, note TEXT)",
            "INSERT INTO t VALUES (1, 7, 'first'), (9, \(badValue), 'second')",
            "CREATE INDEX saved_index ON t(note)"
        ]) { driver in
            let ddl = "SELECT sql FROM sqlite_master WHERE tbl_name = 't' ORDER BY name"
            let saved = try await values(ddl, on: driver)
            let prepared = try await plan(.init(
                alteredColumns: [.init(column: "code", isNullable: false, defaultValue: "")],
                primaryKeyColumns: ["code"]
            ), on: driver)
            await #expect(throws: (any Error).self) { try await run(prepared, on: driver) }
            #expect(try await values(ddl, on: driver) == saved)
            #expect(try await values("SELECT id FROM t ORDER BY id", on: driver) == ["1", "9"])
            #expect(try await values("PRAGMA foreign_keys", on: driver) == ["1"])
            #expect(try await values("SELECT name FROM temp.sqlite_master", on: driver).isEmpty)
        }
    }

    @Test("An implicit reference cannot silently switch to a different matching parent")
    func refusesImplicitRepoint() async throws {
        try await withDriver([
            "CREATE TABLE t (a INTEGER PRIMARY KEY, b INTEGER)",
            "INSERT INTO t VALUES (1, 2), (2, 1)",
            "CREATE TABLE child (pid REFERENCES t ON DELETE CASCADE)",
            "INSERT INTO child VALUES (1)"
        ]) { driver in
            let prepared = try await plan(.init(primaryKeyColumns: ["b"]), on: driver)
            await #expect(throws: TestError.self) { try await run(prepared, on: driver) }
            #expect(try await key(on: driver) == ["a"])
            #expect(try await values("SELECT b FROM t JOIN child ON a = pid", on: driver) == ["2"])
        }
    }

    @Test("An explicit reference needs a surviving unique key and keeps its child when the parent is rebuilt")
    func verifiesInboundKeys() async throws {
        try await withDriver([
            "CREATE TABLE t (a INTEGER PRIMARY KEY, b INTEGER)",
            "INSERT INTO t VALUES (8, 80)",
            "CREATE TABLE child (pid REFERENCES t(a) ON DELETE CASCADE)",
            "INSERT INTO child VALUES (8)"
        ]) { driver in
            await #expect(throws: (any Error).self) { try await changeKey(["b"], on: driver) }
            #expect(try await key(on: driver) == ["a"])
            _ = try await driver.execute(query: "CREATE UNIQUE INDEX old_key ON t(a)")
            _ = try await driver.execute(query: "CREATE TABLE unrelated (v REFERENCES t_absent(v))")
            try await changeKey(["b"], on: driver)
            #expect(try await values("SELECT b FROM child JOIN t ON a = pid", on: driver) == ["80"])
        }
    }

    @Test("A key can include a renamed column and an added column in one reviewed rebuild")
    func addsAndRenamesCompositeMembers() async throws {
        try await withDriver([
            "CREATE TABLE t (old_name TEXT, value INTEGER)",
            "INSERT INTO t (rowid, old_name, value) VALUES (45, 'a', 1), (67, 'b', 2)"
        ]) { driver in
            let prepared = try await plan(.init(
                addedColumns: [.init(name: "tenant", dataType: "INTEGER", defaultValue: "5")],
                renamedColumns: ["old_name": "code"],
                primaryKeyColumns: ["tenant", "code"]
            ), on: driver)
            try await run(prepared, on: driver)
            #expect(try await key(on: driver) == ["tenant", "code"])
            #expect(try await values("SELECT rowid || '/' || code || '/' || tenant FROM t ORDER BY rowid", on: driver) == ["45/a/5", "67/b/5"])
        }
    }
}
