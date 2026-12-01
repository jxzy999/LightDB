import Foundation
@testable import TablePro
import Testing

@MainActor
struct SharedLinkOpenerTests {
    @Test("A shared file previews SQL before offering a new editor and never executes it", arguments: [true, false])
    func previewBeforeOpening(accepted: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lightdbshare")
        defer { try? FileManager.default.removeItem(at: file) }
        let sql = "DELETE FROM users"
        try await SharedSnapshotFile.write(SharedSnapshotFileTests.query(sql: sql), to: file)
        var previews: [String?] = []
        var opened: [SharedQueryOpen] = []
        var errors: [String] = []
        let opener = SharedLinkOpener(presentation: .init(
            askPassword: { _ in nil },
            preview: { previews.append($0.sql); return accepted },
            openQuery: { opened.append($0) },
            tell: { errors.append($0) }
        ))
        await opener.open(file: file)
        #expect(previews == [sql])
        #expect(opened == (accepted ? [SharedQueryOpen(sql: sql, title: "Report")] : []))
        #expect(errors.isEmpty)
    }
}
