//
//  SQLitePrimaryKey.swift
//  TableProPluginKit
//

import Foundation

/// The stored key carries index collations, sort directions and conflict rules that table_info omits.
internal struct SQLitePrimaryKey {
    struct Part {
        let name: String
        let sql: String
    }

    let entryIndex: Int
    let inlineRange: Range<String.Index>?
    let parts: [Part]
    let prefix: String
    let suffix: String
    let autoIncrement: Bool
    let inlineDescending: Bool

    static func read(_ table: SQLiteTableDDL.Parsed) -> Self? {
        for (index, entry) in table.entries.enumerated() {
            let text = entry.text
            if let name = entry.columnName {
                guard let key = SQLiteColumnDeclaration.parse(text)?.first(.primaryKey) else { continue }
                let clause = String(text[key.clauseRange])
                let tokens = SQLiteTokenizer.tokenize(clause)
                let order = tokens.dropFirst(2).first?.keyword ?? ""
                let sort = order == "ASC" || order == "DESC" ? " " + order : ""
                let action = tokens.firstIndex { $0.keyword == "ON" }.map {
                    " " + String(clause[tokens[$0].range.lowerBound..<tokens[$0 + 2].range.upperBound])
                } ?? ""
                let namePrefix = String(text[key.range.lowerBound..<key.clauseRange.lowerBound])
                return Self(
                    entryIndex: index, inlineRange: key.range,
                    parts: [Part(name: name, sql: SQLiteTableDDL.quote(name) + sort)],
                    prefix: namePrefix + "PRIMARY KEY", suffix: action,
                    autoIncrement: tokens.last?.keyword == "AUTOINCREMENT", inlineDescending: order == "DESC"
                )
            }
            let tokens = SQLiteTokenizer.tokenize(text)
            let start = tokens.first?.keyword == "CONSTRAINT" ? 2 : 0
            guard tokens.count > start + 3,
                  tokens[start].keyword == "PRIMARY", tokens[start + 1].keyword == "KEY",
                  tokens[start + 2].keyword == "(",
                  let close = tokens[(start + 3)...].firstIndex(where: { $0.keyword == ")" }) else { continue }
            let parts = tokens[(start + 3)..<close].split { $0.keyword == "," }.compactMap { term -> Part? in
                guard let first = term.first, let last = term.last else { return nil }
                return Part(name: first.text, sql: String(text[first.range.lowerBound..<last.range.upperBound]))
            }
            return Self(
                entryIndex: index, inlineRange: nil, parts: parts,
                prefix: SQLiteTableDDL.trimmed(String(text[..<tokens[start + 2].range.lowerBound])),
                suffix: String(text[tokens[close].range.upperBound...]),
                autoIncrement: false, inlineDescending: false
            )
        }
        return nil
    }

    /// SQLite's identifier comparison folds only ASCII A through Z.
    static func identifier(_ name: String) -> String {
        String(bytes: name.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, encoding: .utf8) ?? name
    }

    static func replacing(
        in sql: String, with wanted: [String], addedColumns: [PluginColumnDefinition]
    ) -> String? {
        guard let parsed = SQLiteTableDDL.parse(createTableSQL: sql),
              !wanted.isEmpty || SQLiteTableDDL.isRowidTable(parsed) else { return nil }
        // A partial parse must never report a successful removal while leaving an inline key behind.
        guard parsed.entries.allSatisfy({ entry in
            entry.columnName == nil || SQLiteColumnDeclaration.parse(entry.text) != nil
                || !SQLiteTokenizer.tokenize(entry.text).contains { $0.keyword == "PRIMARY" }
        }) else { return nil }
        let names = wanted.map(identifier)
        let members = Set(names)
        guard members.count == names.count,
              members.isSubset(of: Set(parsed.columnNames.map(identifier))) else { return nil }
        let existing = read(parsed)
        let original = existing?.parts.map { identifier($0.name) } ?? []
        let autoColumns = addedColumns.filter(\.autoIncrement)
        guard autoColumns.isEmpty || (autoColumns.count == 1 && names == autoColumns.map { identifier($0.name) }
            && autoColumns[0].dataType.caseInsensitiveCompare("INTEGER") == .orderedSame
            && SQLiteTableDDL.isRowidTable(parsed)) else { return nil }
        if original == names { return sql }
        let newMembers = members.subtracting(original)
        var entries: [String] = []
        for (index, entry) in parsed.entries.enumerated() {
            var text = entry.text
            if let existing, index == existing.entryIndex {
                guard let range = existing.inlineRange else { continue }
                text = SQLiteTableDDL.cuttingSpan(range, from: text)
            }
            if let name = entry.columnName, members.contains(identifier(name)) {
                guard let declaration = SQLiteColumnDeclaration.parse(text), !declaration.isGenerated else { return nil }
                if newMembers.contains(identifier(name)) {
                    guard let required = SQLiteColumnDeclaration.rewritten(text, applying: .init(isNullable: false))
                    else { return nil }
                    text = required
                }
                if !autoColumns.isEmpty {
                    text = SQLiteTableDDL.trimmed(text) + " " + (existing?.prefix ?? "PRIMARY KEY")
                        + (existing?.suffix ?? "") + " AUTOINCREMENT"
                }
            }
            entries.append(SQLiteTableDDL.trimmed(text))
        }
        if !wanted.isEmpty, autoColumns.isEmpty {
            let terms = wanted.map { name in
                existing?.parts.first { identifier($0.name) == identifier(name) }?.sql ?? SQLiteTableDDL.quote(name)
            }
            entries.append((existing?.prefix ?? "PRIMARY KEY") + " (" + terms.joined(separator: ", ")
                + ")" + (existing?.suffix ?? ""))
        }
        return parsed.prefix + "\n  " + entries.joined(separator: ",\n  ") + "\n" + parsed.suffix
    }
}

internal extension SQLitePrimaryKey {
    /// SQLite assigns a fresh rowid when an INSERT supplies NULL to an INTEGER PRIMARY KEY, even
    /// when the column says NOT NULL. Check the source inside the transaction before copying it.
    static func preflight(table: String, copiedKeyColumns: [String]) -> [String] {
        let quote = SQLiteTableDDL.quote
        let literal = SQLiteTableRebuildPlanner.escapeLiteral
        let temporary = SQLiteTableRebuildPlanner.temporaryName(for: table)
        let guardTable = "temp." + quote(temporary + "_key_check")
        let nulls = copiedKeyColumns.map { "\(quote($0)) IS NULL" }.joined(separator: " OR ")
        let validValues = nulls.isEmpty ? "1" : "NOT EXISTS (SELECT 1 FROM main.\(quote(table)) WHERE \(nulls))"
        let enforcement = quote(String(localized: "Foreign key enforcement must be off before rebuilding the table"))
        let values = quote(String(localized: "The proposed primary key contains NULL values"))
        let shadow = quote(String(localized: "A temporary table shadows a table used by the rebuild"))
        return [
            """
            CREATE TABLE \(guardTable) (\(enforcement) INTEGER NOT NULL, \(values) INTEGER NOT NULL, \(shadow) INTEGER NOT NULL)
            """,
            """
            INSERT INTO \(guardTable) VALUES (
                (SELECT CASE WHEN foreign_keys = 0 THEN 1 END FROM pragma_foreign_keys),
                CASE WHEN \(validValues) THEN 1 END,
                CASE WHEN NOT EXISTS (SELECT 1 FROM temp.sqlite_master WHERE type IN ('table','view')
                    AND name COLLATE NOCASE IN ('\(literal(table))','\(literal(temporary))')) THEN 1 END
            )
            """,
            "DROP TABLE \(guardTable)"
        ]
    }

    static func verify(table: String, columns: [String]) -> PluginPlanVerification {
        let literal = SQLiteTableRebuildPlanner.escapeLiteral
        let expected = columns.enumerated().map { index, name in "(\(index + 1), '\(literal(name))')" }
        let rows = expected.isEmpty ? "SELECT 0, '' WHERE 0" : "VALUES " + expected.joined(separator: ", ")
        return PluginPlanVerification(
            sql: """
                WITH requested(pos, col) AS (\(rows)), actual AS (
                    SELECT pk, name FROM pragma_table_xinfo('\(literal(table))', 'main') WHERE pk > 0
                )
                SELECT 1 WHERE (SELECT count(*) FROM actual) <> \(columns.count)
                    OR EXISTS (SELECT 1 FROM requested LEFT JOIN actual
                        ON actual.pk = requested.pos AND actual.name = requested.col COLLATE NOCASE WHERE actual.pk IS NULL)
                """,
            failureMessageFormat: String(localized: "SQLite did not report the requested primary key in the requested order. The rebuild was rolled back.")
        )
    }

    static func inboundChecks(table: String, existingKeyChanges: Bool) -> [PluginPlanVerification] {
        let literal = SQLiteTableRebuildPlanner.escapeLiteral(table)
        let children = """
            SELECT DISTINCT m.name FROM main.sqlite_master AS m
            CROSS JOIN pragma_foreign_key_list(m.name, 'main') AS fk
            WHERE m.type = 'table' AND fk."table" = '\(literal)' COLLATE NOCASE
            """
        var checks: [PluginPlanVerification] = []
        if existingKeyChanges {
            // A shorthand reference can still pass foreign_key_check while pointing to a different row.
            checks.append(PluginPlanVerification(
                sql: children + " AND fk.\"to\" IS NULL LIMIT 1",
                failureMessageFormat: String(localized: "A foreign key references this table without naming its parent columns. Set those columns before changing the primary key.")
            ))
        }
        // DISTINCT keeps each child in its own check. An unrelated table can have a malformed foreign key.
        checks.append(PluginPlanVerification(
            sql: """
                SELECT child.name FROM (\(children)) AS child
                CROSS JOIN pragma_foreign_key_check(child.name, 'main') AS problem
                WHERE problem.parent = '\(literal)' COLLATE NOCASE LIMIT 1
                """,
            failureMessageFormat: String(localized: "A row in a referencing table would lose its parent. The primary key change was rolled back.")
        ))
        return checks
    }
}
