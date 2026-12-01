//
//  StructureChangeManagerPKTests.swift
//  TableProTests
//
//  Tests for S-03: Primary key detection should work across all database types.
//  The loadSchema method receives primary key info and must correctly track it.
//

import Foundation
import TableProPluginKit
import Testing
@testable import TablePro

struct StructureChangeManagerPKTests {

    // MARK: - Helpers

    @MainActor private func makeManager() -> StructureChangeManager {
        StructureChangeManager()
    }

    private func sampleColumns() -> [ColumnInfo] {
        [
            ColumnInfo(name: "id", dataType: "INT", isNullable: false, isPrimaryKey: true,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil),
            ColumnInfo(name: "name", dataType: "VARCHAR(255)", isNullable: true, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil)
        ]
    }

    private func sampleColumnsNoPK() -> [ColumnInfo] {
        [
            ColumnInfo(name: "id", dataType: "INTEGER", isNullable: false, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil),
            ColumnInfo(name: "name", dataType: "VARCHAR(255)", isNullable: true, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil)
        ]
    }

    private func sampleIndexes(withPrimary: Bool = true) -> [IndexInfo] {
        var indexes: [IndexInfo] = []
        if withPrimary {
            indexes.append(IndexInfo(name: "PRIMARY", columns: ["id"], isUnique: true,
                                     isPrimary: true, type: "BTREE"))
        }
        return indexes
    }

    // MARK: - MySQL PK Detection (via ColumnInfo.isPrimaryKey)

    @Test("MySQL columns carry isPrimaryKey correctly")
    @MainActor func mysqlPKFromColumns() {
        let manager = makeManager()
        manager.loadSchema(
            tableName: "users",
            columns: sampleColumns(),
            indexes: sampleIndexes(),
            foreignKeys: [],
            primaryKey: ["id"]
        )

        let idCol = manager.workingColumns.first { $0.name == "id" }
        #expect(idCol?.isPrimaryKey == true)

        let nameCol = manager.workingColumns.first { $0.name == "name" }
        #expect(nameCol?.isPrimaryKey == false)

        #expect(manager.workingPrimaryKey == ["id"])
    }

    // MARK: - PostgreSQL PK Detection

    @Test("PostgreSQL PK detected from primaryKey parameter even when isPrimaryKey is false")
    @MainActor func postgresqlPKFromParameter() {
        let manager = makeManager()

        // PostgreSQL columns come with isPrimaryKey: false (the bug in S-03)
        // But we pass primaryKey: ["id"] explicitly
        manager.loadSchema(
            tableName: "users",
            columns: sampleColumnsNoPK(),
            indexes: sampleIndexes(),
            foreignKeys: [],
            primaryKey: ["id"]
        )

        // The working columns should have isPrimaryKey set based on the primaryKey parameter
        let idCol = manager.workingColumns.first { $0.name == "id" }
        #expect(idCol?.isPrimaryKey == true)

        let nameCol = manager.workingColumns.first { $0.name == "name" }
        #expect(nameCol?.isPrimaryKey == false)

        #expect(manager.workingPrimaryKey == ["id"])
    }

    @Test("PostgreSQL composite PK detected from primaryKey parameter")
    @MainActor func postgresqlCompositePK() {
        let manager = makeManager()

        let columns: [ColumnInfo] = [
            ColumnInfo(name: "tenant_id", dataType: "INTEGER", isNullable: false, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil),
            ColumnInfo(name: "user_id", dataType: "INTEGER", isNullable: false, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil),
            ColumnInfo(name: "role", dataType: "VARCHAR(50)", isNullable: true, isPrimaryKey: false,
                       defaultValue: nil, extra: nil, charset: nil, collation: nil, comment: nil)
        ]

        manager.loadSchema(
            tableName: "user_roles",
            columns: columns,
            indexes: [],
            foreignKeys: [],
            primaryKey: ["tenant_id", "user_id"]
        )

        let tenantCol = manager.workingColumns.first { $0.name == "tenant_id" }
        #expect(tenantCol?.isPrimaryKey == true)

        let userCol = manager.workingColumns.first { $0.name == "user_id" }
        #expect(userCol?.isPrimaryKey == true)

        let roleCol = manager.workingColumns.first { $0.name == "role" }
        #expect(roleCol?.isPrimaryKey == false)

        #expect(manager.workingPrimaryKey == ["tenant_id", "user_id"])
    }

    @Test("Empty primaryKey parameter means no PK columns")
    @MainActor func emptyPrimaryKey() {
        let manager = makeManager()

        manager.loadSchema(
            tableName: "logs",
            columns: sampleColumnsNoPK(),
            indexes: [],
            foreignKeys: [],
            primaryKey: []
        )

        for col in manager.workingColumns {
            #expect(col.isPrimaryKey == false)
        }
        #expect(manager.workingPrimaryKey.isEmpty)
    }

    @MainActor @Test("An ordered key edit is one undo step and leaves the table's columns in place")
    func orderAndMembershipUndoTogether() {
        let manager = makeManager()
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: [], foreignKeys: [], primaryKey: ["id"])
        let before = manager.workingColumns
        let ids = before.map(\.id)
        manager.setPrimaryKeyColumns([ids[1], ids[0]])
        #expect(manager.workingPrimaryKey == ["name", "id"])
        #expect(manager.pendingChanges[.primaryKey] == .modifyPrimaryKey(old: ["id"], new: ["name", "id"]))
        #expect(manager.workingColumns[1].isNullable == false)
        #expect(manager.workingColumns.map(\.id) == ids)
        manager.undo()
        #expect(manager.workingColumns == before)
        #expect(manager.workingPrimaryKey == ["id"])
        #expect(!manager.hasChanges)
        manager.redo()
        #expect(manager.workingPrimaryKey == ["name", "id"])
        #expect(manager.workingColumns[1].isNullable == false)
        manager.setPrimaryKeyColumns([])
        #expect(manager.pendingChanges[.primaryKey] == .modifyPrimaryKey(old: ["id"], new: []))
        manager.undo()
        #expect(manager.workingPrimaryKey == ["name", "id"])
    }

    @MainActor @Test("A pure reorder survives a renamed member and a partially written save")
    func reorderAcrossRenameAndRebase() {
        let manager = makeManager()
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: [], foreignKeys: [], primaryKey: ["name", "id"])
        let ids = manager.workingColumns.map(\.id)
        manager.setPrimaryKeyColumns(ids)
        #expect(manager.getChangesArray() == [.modifyPrimaryKey(old: ["name", "id"], new: ["id", "name"])])
        var renamed = manager.workingColumns[1]
        renamed.name = "title"
        manager.updateColumn(id: renamed.id, with: renamed)
        #expect(manager.workingPrimaryKey == ["id", "title"])
        let columns = [sampleColumns()[0], ColumnInfo(name: "title", dataType: "VARCHAR(255)", isNullable: true, isPrimaryKey: true)]
        _ = manager.rebaseStagedChanges(onto: .init(columns: columns, indexes: [], foreignKeys: [], primaryKey: ["title", "id"]))
        #expect(manager.getChangesArray() == [.modifyPrimaryKey(old: ["title", "id"], new: ["id", "title"])])
        _ = manager.rebaseStagedChanges(onto: .init(columns: columns, indexes: [], foreignKeys: [], primaryKey: ["id", "title"]))
        #expect(!manager.hasChanges)
        #expect(manager.workingPrimaryKey == ["id", "title"])
    }

    @MainActor @Test("Invalid or disappearing key members leave the draft untouched")
    func invalidKeyDoesNotReplaceTheLoadedKey() {
        let manager = makeManager()
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: [], foreignKeys: [], primaryKey: ["id"])
        let id = manager.workingColumns[0].id
        manager.setPrimaryKeyColumns([id, id])
        manager.setPrimaryKeyColumns([UUID()])
        #expect(!manager.hasChanges)
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: [], foreignKeys: [], primaryKey: ["unknown"])
        manager.setPrimaryKeyColumns([])
        #expect(manager.workingPrimaryKey == ["unknown"])
        #expect(!manager.hasChanges)
    }

    @MainActor @Test("A newly added column reusing a deleted key member's name does not inherit its index attributes")
    func retainedKeyColumnIdentities() {
        let manager = makeManager()
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: sampleIndexes(), foreignKeys: [], primaryKey: ["id"])
        let oldID = manager.workingColumns[0].id
        var replacement = EditableColumnDefinition.placeholder()
        replacement.name = "id"
        replacement.dataType = "INT"
        manager.deleteColumn(id: oldID)
        manager.addColumn(replacement)
        manager.setPrimaryKeyColumns([replacement.id])
        #expect(manager.primaryKeySource?.index.columns == ["id"])
        #expect(manager.primaryKeySource?.sourceNames.isEmpty == true)
    }

    @MainActor @Test("Dropping a key member on a rebuild engine stages the surviving ordered key")
    func droppingMemberOnRebuildEngine() {
        let manager = StructureChangeManager(rebuildsDroppedKeyMembers: true)
        manager.loadSchema(tableName: "users", columns: sampleColumns(), indexes: [], foreignKeys: [], primaryKey: ["name", "id"])
        manager.deleteColumn(id: manager.workingColumns[0].id)
        #expect(manager.pendingChanges[.primaryKey] == .modifyPrimaryKey(old: ["name", "id"], new: ["name"]))
        manager.deleteColumn(id: manager.workingColumns[1].id)
        #expect(manager.pendingChanges[.primaryKey] == .modifyPrimaryKey(old: ["name", "id"], new: []))
        manager.undo()
        manager.undo()
        #expect(!manager.hasChanges)
    }
}
