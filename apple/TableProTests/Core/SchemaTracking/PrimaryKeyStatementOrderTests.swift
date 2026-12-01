//
//  PrimaryKeyStatementOrderTests.swift
//  TableProTests
//

import Foundation
@testable import TablePro
import TableProPluginKit
import Testing

private class KeyDDLDriver: PluginDriverStub, @unchecked Sendable {
    var isConnected: Bool { true }
    var currentSchema: String? { "public" }

    func ping() async throws {}
    func execute(query: String) async throws -> PluginQueryResult {
        PluginQueryResult(columns: [], columnTypeNames: [], rows: [], rowsAffected: 0, executionTime: 0)
    }

    func generateDropColumnSQL(table: String, columnName: String) -> String? {
        "ALTER TABLE \(table) DROP COLUMN \(columnName)"
    }

    func generateAddColumnSQL(table: String, column: PluginColumnDefinition) -> String? {
        "ALTER TABLE \(table) ADD COLUMN \(column.name)"
    }

    func generateModifyColumnSQL(table: String, oldColumn: PluginColumnDefinition, newColumn: PluginColumnDefinition) -> String? {
        "ALTER TABLE \(table) MODIFY COLUMN \(newColumn.name)"
    }

    func generateModifyPrimaryKeySQL(table: String, oldColumns: [String], newColumns: [String], constraintName: String?) -> [String]? {
        var statements: [String] = []
        if !oldColumns.isEmpty { statements.append("ALTER TABLE \(table) DROP CONSTRAINT \(constraintName ?? "pk")") }
        if !newColumns.isEmpty { statements.append("ALTER TABLE \(table) ADD PRIMARY KEY (\(newColumns.joined(separator: ", ")))") }
        return statements
    }
}

private final class AtomicKeyDriver: KeyDDLDriver, PluginAtomicPrimaryKeyAlter, @unchecked Sendable {
    private(set) var statements: [String] = []
    private(set) var protectsNull = false
    var combined: String? = "combined alter"

    func replacePrimaryKey(table: String, schema: String?, columns: [String], source: PluginPrimaryKeySource) -> String? {
        "catalog key replacement"
    }

    func combinePrimaryKeyAlter(table: String, schema: String?, statements: [String], protectsNullableKeyColumns: Bool) -> String? {
        self.statements = statements
        protectsNull = protectsNullableKeyColumns
        return combined
    }
}

struct PrimaryKeyStatementOrderTests {
    private func column(_ name: String) -> EditableColumnDefinition {
        EditableColumnDefinition.from(ColumnInfo(name: name, dataType: "INT", isNullable: false, isPrimaryKey: false))
    }

    // The column's drop takes the key with it, and on MySQL an AUTO_INCREMENT key cannot be dropped ahead of its column.
    @Test("A key whose every column is dropped is left to the drop, and the new key is added after the columns")
    func fullyDroppedKeyIsNotDroppedAgain() throws {
        let statements = try SchemaStatementGenerator(tableName: "orders", pluginDriver: KeyDDLDriver())
            .generate(changes: [
                .deleteColumn(column("a")),
                .addColumn(column("c")),
                .modifyPrimaryKey(old: ["a"], new: ["b", "c"]),
            ])
            .map(\.sql)

        #expect(statements == [
            "ALTER TABLE orders DROP COLUMN a;",
            "ALTER TABLE orders ADD COLUMN c;",
            "ALTER TABLE orders ADD PRIMARY KEY (b, c);",
        ])
    }

    @Test("A key that keeps some columns is dropped before a dropped member goes")
    func partlyDroppedKeyIsDroppedFirst() throws {
        let statements = try SchemaStatementGenerator(tableName: "orders", pluginDriver: KeyDDLDriver())
            .generate(changes: [
                .deleteColumn(column("a")),
                .modifyPrimaryKey(old: ["a", "b"], new: ["b", "c"]),
            ])
            .map(\.sql)

        #expect(statements == [
            "ALTER TABLE orders DROP CONSTRAINT pk;",
            "ALTER TABLE orders DROP COLUMN a;",
            "ALTER TABLE orders ADD PRIMARY KEY (b, c);",
        ])
    }

    @Test("A key change that drops no key column stays one change after the columns")
    func keyChangeWithoutDroppedColumnStaysWhole() throws {
        let statements = try SchemaStatementGenerator(tableName: "orders", pluginDriver: KeyDDLDriver())
            .generate(changes: [.modifyPrimaryKey(old: ["a"], new: ["a", "b"])])
            .map(\.sql)

        #expect(statements == [
            "ALTER TABLE orders DROP CONSTRAINT pk;",
            "ALTER TABLE orders ADD PRIMARY KEY (a, b);",
        ])
    }

    @Test("An atomic driver receives all key and column clauses even when every former key member is dropped")
    func atomicKeyChangeCannotBeSplitByAColumnDrop() throws {
        let driver = AtomicKeyDriver()
        var nullable = column("b")
        nullable.isNullable = true
        let changes: [SchemaChange] = [
            .deleteColumn(column("a")), .modifyColumn(old: nullable, new: column("b")),
            .addColumn(column("c")), .modifyPrimaryKey(old: ["a"], new: ["c", "b"])
        ]
        let generator = SchemaStatementGenerator(tableName: "orders", pluginDriver: driver)
        let result = try generator.generate(changes: changes)
        #expect(result.map(\.sql) == ["combined alter;"])
        #expect(driver.protectsNull)
        #expect(driver.statements == [
            "ALTER TABLE orders DROP COLUMN a;", "ALTER TABLE orders MODIFY COLUMN b;",
            "ALTER TABLE orders ADD COLUMN c;", "ALTER TABLE orders DROP CONSTRAINT pk;",
            "ALTER TABLE orders ADD PRIMARY KEY (c, b);"
        ])
        driver.combined = nil
        #expect(throws: SchemaOperationRefusedError.self) { try generator.generate(changes: changes) }
    }
}
