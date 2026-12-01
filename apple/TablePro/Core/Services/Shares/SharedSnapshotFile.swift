import Foundation
import TableProImport
import TableProTabularIO
import UniformTypeIdentifiers

internal enum SharedSnapshotFile {
    static let fileExtension = "lightdbshare"
    static let contentType = UTType(exportedAs: "com.zw.lightDB.share", conformingTo: .data)
    static let maxRows = 10_000
    static let maxFileBytes = 5 * 1_024 * 1_024

    @concurrent
    static func write(_ draft: ShareDraft, to url: URL, now: Date = Date()) async throws {
        var data = ShareBodyWriter.body(draft, now: now)
        guard data.count <= maxFileBytes else { throw ShareFailure.snapshotTooLarge }
        if let password = draft.password {
            data = try await ConnectionExportCrypto.encrypt(data: data, passphrase: password)
        }
        guard data.count <= maxFileBytes else { throw ShareFailure.snapshotTooLarge }
        try Task.checkCancellation()
        try LightDBFileIO.coordinate(url, writing: true) { file in
            try data.write(to: file, options: .atomic)
        }
    }

    @concurrent
    static func open(_ url: URL, password: String?, now: Date = Date()) async throws -> SharedQuery {
        let data = try LightDBFileIO.coordinate(url, writing: false) { try LightDBFileIO.read($0, limit: maxFileBytes) }
        guard ConnectionExportCrypto.isEncrypted(data) else { return try decode(data, now: now) }
        guard let password else { throw ShareFailure.passwordRequired }
        let plaintext: Data
        do {
            plaintext = try await ConnectionExportCrypto.decrypt(data: data, passphrase: password)
        } catch ConnectionExportCryptoError.invalidPassphrase {
            throw ShareFailure.passwordWrong
        } catch {
            throw ShareFailure.invalid
        }
        return try decode(plaintext, now: now)
    }

    private struct Header: Decodable {
        struct Table: Decodable {
            let columns: [ShareSnapshot.Column]
            let rowCount: Int?
            let moreRows: Bool?

            enum CodingKeys: String, CodingKey {
                case columns, rowCount = "row_count", moreRows = "more_rows"
            }
        }

        let version: Int
        let kind: ShareKind
        let title: String?
        let note: String?
        let sql: String?
        let expires: Int64?
        let snapshot: Table?

        enum CodingKeys: String, CodingKey {
            case version = "format_version", expires = "expires_at", kind, title, note, sql, snapshot
        }
    }

    static func decode(_ data: Data, now: Date) throws -> SharedQuery {
        guard data.count <= maxFileBytes else { throw ShareFailure.snapshotTooLarge }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.version == 1,
              (header.sql?.utf8.count ?? 0) <= ShareDraft.sqlLimit,
              (header.title?.unicodeScalars.count ?? 0) <= ShareDraft.titleLimit,
              (header.note?.unicodeScalars.count ?? 0) <= ShareDraft.noteLimit else { throw ShareFailure.invalid }
        if let expires = header.expires, TimeInterval(expires) <= now.timeIntervalSince1970 { throw ShareFailure.expired }
        let snapshot: ShareSnapshot?
        switch header.kind {
        case .query:
            guard header.sql?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  header.snapshot == nil else { throw ShareFailure.invalid }
            snapshot = nil
        case .result:
            guard let table = header.snapshot, !table.columns.isEmpty, table.columns.count <= ShareSnapshotBuilder.maxColumns,
                  table.columns.allSatisfy({ $0.name.unicodeScalars.count <= ShareBodyWriter.columnTextLimit
                      && ($0.type?.unicodeScalars.count ?? 0) <= ShareBodyWriter.columnTextLimit }) else { throw ShareFailure.invalid }
            let rows = try data.withUnsafeBytes { raw in
                try readRows(raw.bindMemory(to: UInt8.self), columnCount: table.columns.count)
            }
            guard table.rowCount.map({ $0 >= rows.count }) ?? true else { throw ShareFailure.invalid }
            snapshot = ShareSnapshot(columns: table.columns, rows: rows, rowCount: table.moreRows == true ? nil : table.rowCount ?? rows.count)
        }
        return SharedQuery(kind: header.kind, title: header.title ?? "", note: header.note, sql: header.sql, snapshot: snapshot)
    }

    // The byte ranges preserve decimal tokens and nested JSON exactly, including numbers outside Decimal's range.
    private static func readRows(_ bytes: UnsafeBufferPointer<UInt8>, columnCount: Int) throws -> [[ShareCell]] {
        guard let start = bytes.firstIndex(of: 123),
              let root = try? JSONRowParser.parseObject(in: bytes, at: start),
              let table = uniqueMember("snapshot", in: root),
              let fields = try? JSONRowParser.parseObject(in: bytes, at: table.valueRange.lowerBound),
              let rows = uniqueMember("rows", in: fields), rows.kind == .array else { throw ShareFailure.invalid }
        return try elements(in: bytes, range: rows.valueRange, maxCount: maxRows).map { row in
            let cells = try elements(in: bytes, range: row, maxCount: columnCount)
            guard cells.count == columnCount else { throw ShareFailure.invalid }
            return try cells.map { cell in
                guard !cell.isEmpty else { throw ShareFailure.invalid }
                guard cell.count <= ShareSnapshotBuilder.maxCellBytes else { throw ShareFailure.snapshotTooLarge }
                let token = UnsafeBufferPointer(rebasing: bytes[cell])
                switch token[0] {
                case 34: return .string(JSONText.decodedString(UnsafeBufferPointer(rebasing: token.dropFirst().dropLast())))
                case 91, 123:
                    guard let text = String(bytes: token, encoding: .utf8) else { throw ShareFailure.invalid }
                    return .document(text)
                case 116: return .bool(true)
                case 102: return .bool(false)
                case 110: return .null
                default:
                    guard let text = String(bytes: token, encoding: .utf8) else { throw ShareFailure.invalid }
                    return .number(text)
                }
            }
        }
    }

    private static func uniqueMember(_ key: String, in object: JSONObjectLayout) -> JSONMember? {
        let matching = object.members.filter { $0.key == key }
        return matching.count == 1 ? matching.first : nil
    }

    // JSONRowParser already validated this container. Split only at its own commas.
    private static func elements(in bytes: UnsafeBufferPointer<UInt8>, range: Range<Int>, maxCount: Int) throws -> [Range<Int>] {
        guard range.count >= 2, bytes[range.lowerBound] == 91, bytes[range.upperBound - 1] == 93 else { throw ShareFailure.invalid }
        var elements: [Range<Int>] = []
        var start = range.lowerBound + 1
        var depth = 0
        var quoted = false
        var escaped = false
        for index in start..<(range.upperBound - 1) {
            let byte = bytes[index]
            if quoted {
                if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { quoted = false }
            } else {
                switch byte {
                case 34: quoted = true
                case 91, 123: depth += 1
                case 93, 125: depth -= 1
                case 44 where depth == 0:
                    elements.append(trim(start..<index, in: bytes))
                    guard elements.count < maxCount else { throw ShareFailure.snapshotTooLarge }
                    start = index + 1
                default: break
                }
            }
        }
        let last = trim(start..<(range.upperBound - 1), in: bytes)
        if !last.isEmpty { elements.append(last) }
        return elements
    }

    private static func trim(_ range: Range<Int>, in bytes: UnsafeBufferPointer<UInt8>) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, bytes[lower] <= 32 { lower += 1 }
        while upper > lower, bytes[upper - 1] <= 32 { upper -= 1 }
        return lower..<upper
    }
}
