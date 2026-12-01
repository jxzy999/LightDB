import Foundation
@testable import TablePro

@MainActor
final class TeamLibraryFixture {
    let defaults: EphemeralDefaults
    let cache: URL
    let directory: URL
    let team: String
    let store: TeamLibraryStateStore
    var sync: TeamLibrarySync

    init(shared: URL? = nil) async throws {
        defaults = try EphemeralDefaults()
        cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        directory = shared ?? cache.appendingPathComponent("Shared", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = TeamLibraryStateStore(directory: cache.appendingPathComponent("State"), defaults: defaults.defaults)
        let engine = TeamLibrarySync(store: store)
        sync = engine
        team = try await engine.addFolder(directory)
    }

    deinit {
        try? FileManager.default.removeItem(at: cache)
    }

    func relaunch() {
        sync.stop()
        sync = TeamLibrarySync(store: store)
        sync.loadIfNeeded()
    }

    func publish(_ favorites: [SQLFavorite], folders: [SQLFavoriteFolder] = []) async throws -> TeamLibraryPublishResult {
        try await sync.publishSavedQueries(favorites: favorites, folders: folders, to: team)
    }

    func document() throws -> [String: Any] {
        let file = directory.appendingPathComponent(TeamLibraryClient.fileName)
        let data = try Data(contentsOf: file)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
