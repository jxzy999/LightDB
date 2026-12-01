import Foundation
@testable import TablePro
import Testing

struct SharedSnapshotFileTests {
    static func query(sql: String = "SELECT 1", password: String? = nil, expiry: ShareExpiry = .never) -> ShareDraft {
        ShareDraft(kind: .query, sql: sql, title: "Report", note: "Team note", dialect: "SQLite",
                   expiry: expiry, hidesSQL: nil, password: password, snapshot: nil)
    }

    @Test("Unencrypted files preserve the snapshot, masking, precision and nested JSON while excluding hidden SQL")
    func snapshotRoundTrip() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lightdbshare")
        defer { try? FileManager.default.removeItem(at: file) }
        let big = "123456789012345678901234567890123456789.000001"
        let json = #"{"order":2,"nested":["x,y",{"key":"value"}]}"#
        let snap = ShareSnapshot(columns: [.init(name: "amount", type: "decimal"), .init(name: "body", type: "json"),
                                           .init(name: "email", type: "text", masked: .full)],
                                 rows: [[.number(big), .document(json), .string("••••")]], rowCount: 200)
        let draft = ShareDraft(kind: .result, sql: "SELECT hidden_text", title: "Rows", note: nil, dialect: nil,
                               expiry: .never, hidesSQL: true, password: nil, snapshot: snap)
        try await SharedSnapshotFile.write(draft, to: file)
        let content = try String(contentsOf: file, encoding: .utf8)
        #expect(!content.contains("hidden_text"))
        let opened = try await SharedSnapshotFile.open(file, password: nil)
        #expect(opened.sql == nil)
        #expect(opened.snapshot == snap)
    }

    @Test("An encrypted file discloses neither SQL nor password and distinguishes a missing or incorrect password")
    func passwordRoundTrip() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lightdbshare")
        defer { try? FileManager.default.removeItem(at: file) }
        let password = "  long passphrase  "
        try await SharedSnapshotFile.write(Self.query(sql: "SELECT private_value", password: password), to: file)
        let data = try Data(contentsOf: file)
        #expect(data.range(of: Data("private_value".utf8)) == nil)
        #expect(data.range(of: Data(password.utf8)) == nil)
        await #expect(throws: ShareFailure.passwordRequired) { try await SharedSnapshotFile.open(file, password: nil) }
        await #expect(throws: ShareFailure.passwordWrong) { try await SharedSnapshotFile.open(file, password: "wrong") }
        #expect(try await SharedSnapshotFile.open(file, password: password).sql == "SELECT private_value")
    }

    @Test("A file expires at its saved deadline")
    func expiration() throws {
        let created = Date(timeIntervalSince1970: 500)
        let data = ShareBodyWriter.body(Self.query(expiry: .oneDay), now: created)
        #expect(try SharedSnapshotFile.decode(data, now: created).sql == "SELECT 1")
        #expect(throws: ShareFailure.expired) { try SharedSnapshotFile.decode(data, now: created.addingTimeInterval(86_400)) }
    }

    @Test("Large files and mismatched row widths are refused before display")
    func invalidInput() throws {
        #expect(throws: ShareFailure.snapshotTooLarge) {
            try SharedSnapshotFile.decode(Data(repeating: 0, count: SharedSnapshotFile.maxFileBytes + 1), now: Date())
        }
        let file = Data(#"{"format_version":1,"kind":"result","snapshot":{"columns":[{"name":"a"}],"rows":[[1,2]]}}"#.utf8)
        #expect(throws: (any Error).self) { try SharedSnapshotFile.decode(file, now: Date()) }
    }

    @Test("A snapshot that is not cut, or whose total nobody counted, sends no row_count", arguments: [1, nil] as [Int?])
    func noRowCountUnlessCounted(total: Int?) {
        let text = ShareBodyWriter.snapshot(ShareSnapshot(columns: [.init(name: "a", type: nil)], rows: [[.number("1")]], rowCount: total))
        #expect(!text.contains("row_count"))
    }

    @Test("A result with more rows and no count says so with more_rows, a counted one does not")
    func moreRowsWhenUncounted() {
        let columns = [ShareSnapshot.Column(name: "a", type: nil)]
        let uncounted = ShareBodyWriter.snapshot(ShareSnapshot(columns: columns, rows: [[.number("1")]], rowCount: nil))
        #expect(uncounted.contains("\"more_rows\":true"))
        let counted = ShareBodyWriter.snapshot(ShareSnapshot(columns: columns, rows: [[.number("1")]], rowCount: 40))
        #expect(!counted.contains("more_rows"))
        #expect(counted.contains("\"row_count\":40"))
        let whole = ShareBodyWriter.snapshot(ShareSnapshot(columns: columns, rows: [[.number("1")]], rowCount: 1))
        #expect(!whole.contains("more_rows"))
    }

    @Test("A column's name and type are cut to the contract's 256 characters")
    func columnTextIsCut() throws {
        let column = ShareSnapshot.Column(name: String(repeating: "é", count: 300), type: String(repeating: "t", count: 300))
        let text = ShareBodyWriter.snapshot(ShareSnapshot(columns: [column], rows: [], rowCount: 0))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let columns = try #require(object["columns"] as? [[String: String]])
        #expect(columns.first?["name"] == String(repeating: "é", count: 256))
        #expect(columns.first?["type"] == String(repeating: "t", count: 256))
    }

    @Test("A masked column names its style as the contract spells it, and an unmasked one sends no masked key")
    func maskedColumns() throws {
        // api/v2.json, ShareMaskStyle.
        #expect(MaskingStyle.allCases.map(\.rawValue) == ["full", "lastFour", "email", "hash", "null"])
        let columns = [
            ShareSnapshot.Column(name: "email", type: "text", masked: .email),
            ShareSnapshot.Column(name: "id", type: "int8")
        ]
        let text = ShareBodyWriter.snapshot(ShareSnapshot(columns: columns, rows: [], rowCount: 0))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let sent = try #require(object["columns"] as? [[String: String]])
        #expect(sent == [["name": "email", "type": "text", "masked": "email"], ["name": "id", "type": "int8"]])
    }

    @Test("Strings are escaped so the body stays valid JSON")
    func stringsAreEscaped() throws {
        let text = ShareBodyWriter.quoted("a\"b\\c\n\u{01}é")
        #expect(text == "\"a\\\"b\\\\c\\n\\u0001é\"")
        #expect(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) as? String == "a\"b\\c\n\u{01}é")
    }

}
