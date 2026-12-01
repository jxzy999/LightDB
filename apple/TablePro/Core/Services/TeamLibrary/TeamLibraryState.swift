//
//  TeamLibraryState.swift
//  TablePro
//

import Foundation
import TableProCloudAPI

// The shared item changed after this Mac last read it.
internal struct TeamLibraryConflict: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let teamID: String
    let edit: TeamLibraryEdit
    // The item as the team holds it; nil when the team has no such item any more.
    let current: TeamLibraryChange?
    // The edit only moved someone else's item out of a folder this Mac deleted.
    let isMove: Bool

    init(id: UUID = UUID(), teamID: String, edit: TeamLibraryEdit, current: TeamLibraryChange?, isMove: Bool = false) {
        self.id = id
        self.teamID = teamID
        self.edit = edit
        self.current = current
        self.isMove = isMove
    }

    enum CodingKeys: String, CodingKey {
        case id, teamID, edit, current, isMove
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        teamID = try container.decode(String.self, forKey: .teamID)
        edit = try container.decode(TeamLibraryEdit.self, forKey: .edit)
        current = try container.decodeIfPresent(TeamLibraryChange.self, forKey: .current)
        isMove = try container.decodeIfPresent(Bool.self, forKey: .isMove) ?? false
    }

    var key: TeamLibraryKey {
        TeamLibraryKey(edit)
    }
}

// One team's library as this Mac last pulled it, with the edits still to push.
internal struct TeamLibraryTeamState: Codable, Equatable, Sendable {
    var teamID: String
    var teamName: String
    var canWrite: Bool
    // Only a pull moves it: a push's cursor covers other writers' commits the next pull still has to fetch.
    var cursor: String?
    var items: [TeamLibraryKey: TeamLibraryChange]
    var pending: [TeamLibraryEdit]
    var conflicts: [TeamLibraryConflict]
    // What this Mac published, so publishing saved queries again removes only the ones it put there.
    var published: Set<TeamLibraryKey>
    // Pending edits that only move someone else's item out of a folder this Mac deleted: pushing one leaves it theirs.
    var moves: Set<TeamLibraryKey>
    // This Mac's copy Keep Theirs turned down: publishing leaves the team's version alone until the copy here changes.
    var declined: [TeamLibraryKey: TeamLibraryData]
    var syncedAt: Date?

    init(teamID: String, teamName: String, canWrite: Bool) {
        self.teamID = teamID
        self.teamName = teamName
        self.canWrite = canWrite
        self.cursor = nil
        self.items = [:]
        self.pending = []
        self.conflicts = []
        self.published = []
        self.moves = []
        self.declined = [:]
        self.syncedAt = nil
    }

    enum CodingKeys: String, CodingKey {
        case teamID, teamName, canWrite, cursor, items, pending, conflicts, published, moves, declined, syncedAt
    }

    private struct Declined: Codable {
        let key: TeamLibraryKey
        let data: TeamLibraryData
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        teamID = try container.decode(String.self, forKey: .teamID)
        teamName = try container.decode(String.self, forKey: .teamName)
        canWrite = try container.decode(Bool.self, forKey: .canWrite)
        cursor = try container.decodeIfPresent(String.self, forKey: .cursor)
        let list = try container.decode([TeamLibraryChange].self, forKey: .items)
        items = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { $0.version >= $1.version ? $0 : $1 })
        pending = try container.decode([TeamLibraryEdit].self, forKey: .pending)
        conflicts = try container.decode([TeamLibraryConflict].self, forKey: .conflicts)
        published = try container.decode(Set<TeamLibraryKey>.self, forKey: .published)
        moves = try container.decodeIfPresent(Set<TeamLibraryKey>.self, forKey: .moves) ?? []
        let declinedList = (try? container.decodeIfPresent([Declined].self, forKey: .declined)) ?? []
        declined = Dictionary(declinedList.map { ($0.key, $0.data) }, uniquingKeysWith: { _, last in last })
        syncedAt = try container.decodeIfPresent(Date.self, forKey: .syncedAt)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(teamID, forKey: .teamID)
        try container.encode(teamName, forKey: .teamName)
        try container.encode(canWrite, forKey: .canWrite)
        try container.encodeIfPresent(cursor, forKey: .cursor)
        try container.encode(Array(items.values), forKey: .items)
        try container.encode(pending, forKey: .pending)
        try container.encode(conflicts, forKey: .conflicts)
        try container.encode(published, forKey: .published)
        try container.encode(moves, forKey: .moves)
        try container.encode(declined.map { Declined(key: $0.key, data: $0.value) }, forKey: .declined)
        try container.encodeIfPresent(syncedAt, forKey: .syncedAt)
    }

    var liveItems: [TeamLibraryChange] {
        items.values.filter { !$0.deleted }
    }

    func declines(_ key: TeamLibraryKey, sending data: TeamLibraryData) -> Bool {
        declined[key] == data
    }

    // The exact client ID the team stores, since /v2 compares them as sent; a new item gets the lowercase one.
    func clientID(kind: String, for id: String) -> String {
        items[TeamLibraryKey(kind: kind, clientID: id)]?.clientId ?? id.lowercased()
    }
}

// Changes not yet published stay in this Mac's Application Support directory.
internal struct TeamLibraryStateStore {
    let directory: URL
    let defaults: UserDefaults

    static func live() -> TeamLibraryStateStore {
        let environment = AppStorageEnvironment.shared
        return TeamLibraryStateStore(
            directory: environment.supportDirectory.appendingPathComponent("TeamLibrary", isDirectory: true),
            defaults: environment.defaults
        )
    }

    func loadAll() -> [TeamLibraryTeamState] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            let store = JSONFileStore<TeamLibraryTeamState>(url: file)
            switch store.read() {
            case .value(let state):
                return state
            case .unreadable(let error) where error is DecodingError:
                try? store.remove()
                return nil
            // A file that could not be read at all is kept for the next launch.
            case .missing, .unreadable:
                return nil
            }
        }
    }

    func save(_ state: TeamLibraryTeamState) {
        try? teamFile(state.teamID).write(state)
    }

    private func teamFile(_ teamID: String) -> JSONFileStore<TeamLibraryTeamState> {
        let name = String(teamID.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" })
        return JSONFileStore(url: directory.appendingPathComponent("\(name).json"))
    }
}
