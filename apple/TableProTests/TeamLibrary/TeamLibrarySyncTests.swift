import Foundation
@testable import TablePro
import TableProImport
import Testing

@MainActor
struct TeamLibrarySyncTests {
    @Test("Two clients use the folder, preserve folders and republish only changes")
    func folderRoundTrip() async throws {
        let first = try await TeamLibraryFixture()
        let second = try await TeamLibraryFixture(shared: first.directory)
        #expect(first.team == second.team)
        let folder = SQLFavoriteFolder(id: UUID(), name: "Reports")
        let query = SQLFavorite(name: "Orders", query: "SELECT * FROM orders", folderId: folder.id)
        #expect(try await first.publish([query], folders: [folder]) == .published(2))
        #expect(try await first.publish([query], folders: [folder]) == .unchanged)
        #expect(await second.sync.sync() == .synced)
        let copy = try #require(second.sync.content.queries.first)
        #expect(copy.folderName == "Reports")
        #expect(copy.query == query.query)
        second.relaunch()
        #expect(second.sync.content.queries == [copy])
        #expect(try await first.publish([]) == .published(2))
        #expect(await second.sync.sync() == .synced)
        #expect(second.sync.content.queries.isEmpty)
    }

    @Test("Different edits based on the same version preserve both copies until the user chooses", arguments: [true, false])
    func concurrentEdits(keepMine: Bool) async throws {
        let first = try await TeamLibraryFixture()
        let query = SQLFavorite(name: "Report", query: "SELECT 1")
        _ = try await first.publish([query])
        let second = try await TeamLibraryFixture(shared: first.directory)
        var local = query
        local.query = "SELECT 2"
        var incoming = query
        incoming.query = "SELECT 3"
        #expect(try await first.publish([local]) == .published(1))
        #expect(try await second.publish([incoming]) == .conflicts(1))
        second.relaunch()
        let conflict = try #require(second.sync.conflicts.first)
        #expect(second.sync.current(for: conflict)?.query?.query == "SELECT 2")
        await second.sync.resolve(conflict, keepingMine: keepMine)
        #expect(second.sync.conflicts.isEmpty)
        #expect(await first.sync.sync() == .synced)
        #expect(first.sync.content.queries.first?.query == (keepMine ? "SELECT 3" : "SELECT 2"))
        #expect(try await second.publish([incoming]) == .unchanged)
    }

    @Test("Losing the shared volume keeps cached rows and queues edits until it returns")
    func unavailableFolder() async throws {
        let fixture = try await TeamLibraryFixture()
        var query = SQLFavorite(name: "Cached", query: "SELECT 1")
        _ = try await fixture.publish([query])
        let file = fixture.directory.appendingPathComponent(TeamLibraryClient.fileName)
        let backup = fixture.directory.appendingPathComponent("temporarily unavailable")
        try FileManager.default.moveItem(at: file, to: backup)
        #expect(await fixture.sync.sync() == .failed(.offline))
        #expect(fixture.sync.content.queries.first?.query == "SELECT 1")
        query.query = "SELECT 4"
        #expect(try await fixture.publish([query]) == .queued(.offline))
        query.query = "SELECT 5"
        let dropped = SQLFavorite(name: "Temporary", query: "SELECT 99")
        #expect(try await fixture.publish([query, dropped]) == .queued(.offline))
        #expect(try await fixture.publish([query]) == .queued(.offline))
        fixture.relaunch()
        try FileManager.default.moveItem(at: backup, to: file)
        #expect(await fixture.sync.sync() == .synced)
        #expect(fixture.sync.content.queries.map(\.query) == ["SELECT 5"])
        #expect(fixture.sync.conflicts.isEmpty)
    }

    @Test("Disconnecting a folder stops sync and reconnecting keeps unpublished local work")
    func disconnectAndReconnect() async throws {
        let fixture = try await TeamLibraryFixture()
        let query = SQLFavorite(name: "Saved", query: "SELECT 1")
        _ = try await fixture.publish([query])
        await fixture.sync.disconnectFolder(fixture.team)
        #expect(fixture.sync.writableTeams.isEmpty)
        #expect(fixture.sync.content.queries.isEmpty)
        #expect(await fixture.sync.sync() == .skipped)
        let team = try await fixture.sync.addFolder(fixture.directory)
        #expect(team == fixture.team)
        #expect(fixture.sync.content.queries.first?.query == query.query)
        #expect(try await fixture.publish([]) == .published(1))
    }

    @Test("Invalid shared content is preserved on a failed publish")
    func corruptFileNotOverwritten() async throws {
        let fixture = try await TeamLibraryFixture()
        let file = fixture.directory.appendingPathComponent(TeamLibraryClient.fileName)
        let original = Data("invalid file".utf8)
        try original.write(to: file, options: .atomic)
        #expect(await fixture.sync.sync() == .failed(.unreadable))
        await #expect(throws: TeamLibraryPublishError.failed(.unreadable)) {
            try await fixture.publish([SQLFavorite(name: "Q", query: "SELECT 1")])
        }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test("Imported connections retain permitted options and exclude refused SSH destinations or host-only hooks")
    func untrustedConnectionSettings() async throws {
        let fixture = try await TeamLibraryFixture()
        var report = ExportableConnection(name: "Reports", host: "db.example", port: 1433,
                                          database: "app", username: "", type: "SQL Server")
        report.additionalFields = ["mssqlAuthMethod": "windows", "sqliteBackend": "agent",
                                   "preConnectScript": "external hook", "zzzFutureSelector": "1", "mssqlSchema": "sales"]
        let ssh = ExportableSSHConfig(
            enabled: true, host: "replica.example\n[prod.example", port: 22, username: "deploy", authMethod: "password",
            privateKeyPath: "", agentSocketPath: "", jumpHosts: nil, totpMode: nil, totpAlgorithm: nil, totpDigits: nil, totpPeriod: nil
        )
        let invalid = ExportableConnection(name: "Refused", host: "db", port: 5432, database: "app",
                                           username: "deploy", type: "PostgreSQL", sshConfig: ssh)
        _ = try await fixture.sync.publishConnections([.init(id: UUID(), settings: report), .init(id: UUID(), settings: invalid)],
                                                      to: fixture.team)
        #expect(fixture.sync.content.connections.count == 1)
        let pulled = try #require(fixture.sync.content.connections.first)
        #expect(pulled.settings.name == "Reports")
        #expect(pulled.settings.additionalFields == ["mssqlAuthMethod": "windows", "mssqlSchema": "sales"])
    }

    @Test("An external library containing nested credentials is rejected without replacing cached data")
    func secretFieldsInExternalFile() async throws {
        let fixture = try await TeamLibraryFixture()
        _ = try await fixture.publish([SQLFavorite(name: "Saved", query: "SELECT 1")])
        var file = try fixture.document()
        var items = try #require(file["items"] as? [[String: Any]])
        var data = try #require(items[0]["data"] as? [String: Any])
        data["external"] = [["ssh_password": "fixture"]]
        items[0]["data"] = data
        file["items"] = items
        let url = fixture.directory.appendingPathComponent(TeamLibraryClient.fileName)
        try JSONSerialization.data(withJSONObject: file).write(to: url, options: .atomic)
        #expect(await fixture.sync.sync() == .failed(.unreadable))
        #expect(fixture.sync.content.queries.map(\.name) == ["Saved"])
    }

    @Test("Choosing a replaced library again stops polling the old document ID")
    func replacedFolder() async throws {
        let fixture = try await TeamLibraryFixture()
        let other = try await TeamLibraryFixture()
        let file = fixture.directory.appendingPathComponent(TeamLibraryClient.fileName)
        let replacement = try Data(contentsOf: other.directory.appendingPathComponent(TeamLibraryClient.fileName))
        try replacement.write(to: file, options: .atomic)
        #expect(await fixture.sync.sync() == .failed(.folderChanged))
        let newID = try await fixture.sync.addFolder(fixture.directory)
        #expect(newID == other.team)
        #expect(fixture.sync.writableTeams.map(\.id) == [newID])
        #expect(await fixture.sync.sync() == .synced)
    }

    @Test("Choosing a folder preserves an unrelated existing file")
    func registerRefusesInvalid() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(TeamLibraryClient.fileName)
        let data = Data("unrelated".utf8)
        try data.write(to: file)
        await #expect(throws: (any Error).self) { try await TeamLibraryClient.register(directory) }
        #expect(try Data(contentsOf: file) == data)
    }
}
