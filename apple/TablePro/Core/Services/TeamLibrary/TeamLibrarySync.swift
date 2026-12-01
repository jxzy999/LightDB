//
//  TeamLibrarySync.swift
//  TablePro
//

import AppKit
import Combine
import Foundation
import os
import TableProCloudAPI

internal enum TeamLibrarySyncOutcome: Equatable, Sendable {
    case skipped
    case synced
    case failed(TeamLibraryFailure)
}

internal enum TeamLibraryPublishResult: Equatable, Sendable {
    case unchanged
    case published(Int)
    case conflicts(Int)
    // Kept on this Mac and pushed once the team library answers again.
    case queued(TeamLibraryFailure)
}

internal enum TeamLibraryPublishError: Error, Equatable {
    case notWritable
    case failed(TeamLibraryFailure)
}

// Each selected folder carries one library. This Mac keeps its own cache, pending edits and conflict decisions.
@MainActor
internal final class TeamLibrarySync: ObservableObject {
    static let shared = TeamLibrarySync(store: .live())

    static let pullInterval: Duration = .seconds(15 * 60)
    static let firstRetryDelay: Duration = .seconds(30)
    static let maxBatchCount = 500
    // Under the 4 MiB request limit, with room for the envelope.
    static let maxBatchBytes = 3_800_000
    nonisolated static let maxItemBytes = 256 * 1_024

    private static let logger = Logger(subsystem: "com.TablePro", category: "TeamLibrarySync")

    @Published private(set) var content: TeamLibraryContent = .empty
    @Published private(set) var status: TeamLibrarySyncStatus = .idle
    @Published private(set) var conflicts: [TeamLibraryConflict] = []
    @Published private(set) var writableTeams: [TeamLibraryTeam] = []

    private static let foldersKey = "com.zw.lightDB.teamLibrary.folders"
    private var folders: [TeamLibraryFolder] = []
    private let store: TeamLibraryStateStore
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private var teams: [String: TeamLibraryTeamState] = [:]
    private var tail: Task<Void, Never>?
    private var queuedSync: Task<TeamLibrarySyncOutcome, Never>?
    private var scheduleTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    // A transient filesystem failure doubles the delay before another attempt.
    private var retries = 0
    private var hasLoaded = false
    // A failed publish shortened the wait the schedule is in.
    private var rescheduled = false
    init(
        store: TeamLibraryStateStore,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.clock = clock
        self.now = now
    }

    func start() {
        guard scheduleTask == nil else { return }
        loadIfNeeded()
        guard !folders.isEmpty else { return }
        scheduleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.record(await self.sync())
                await self.pause()
            }
        }
    }

    func stop() {
        scheduleTask?.cancel()
        scheduleTask = nil
        sleepTask?.cancel()
    }

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        if let data = store.defaults.data(forKey: Self.foldersKey) {
            folders = (try? JSONDecoder().decode([TeamLibraryFolder].self, from: data)) ?? []
        }
        guard !folders.isEmpty else { return }
        let ids = Set(folders.map(\.id))
        teams = Dictionary(store.loadAll().filter { ids.contains($0.teamID) }.map { ($0.teamID, $0) },
                           uniquingKeysWith: { first, _ in first })
        publishContent()
    }

    func manageFolders() {
        loadIfNeeded()
        guard !folders.isEmpty else { return chooseFolder() }
        let available = folders
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        for folder in available {
            let path = (try? folder.resolve().path) ?? folder.name
            picker.addItem(withTitle: path)
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Team Library Folders")
        alert.accessoryView = picker
        alert.addButton(withTitle: String(localized: "Add Folder…"))
        alert.addButton(withTitle: String(localized: "Refresh"))
        alert.addButton(withTitle: String(localized: "Disconnect Folder"))
        AlertHelper.addCancelButton(to: alert, title: String(localized: "Close"))
        Task {
            let response = await AlertHelper.response(to: alert, in: NSApp.keyWindow)
            switch response {
            case .alertFirstButtonReturn: chooseFolder()
            case .alertSecondButtonReturn:
                if case .failed(let failure) = await sync() {
                    TeamLibraryPublishing.present(TeamLibraryPublishing.message(for: .failed(failure)))
                }
            case .alertThirdButtonReturn:
                guard available.indices.contains(picker.indexOfSelectedItem) else { return }
                await disconnectFolder(available[picker.indexOfSelectedItem].id)
            default: break
            }
        }
    }

    func disconnectFolder(_ id: String) async {
        await serially {
            let saved = self.folders.filter { $0.id != id }
            guard let data = try? JSONEncoder().encode(saved) else { return }
            self.store.defaults.set(data, forKey: Self.foldersKey)
            self.folders = saved
            // The shared file and any unpublished edits stay in place for a later reconnect.
            self.teams[id] = nil
            self.publishContent()
            if saved.isEmpty {
                self.stop()
                self.status = .idle
            }
        }.value
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Team Library Folder")
        panel.message = String(localized: "Choose a local, network or iCloud Drive folder. People with access can share saved queries and connection settings here.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task {
                do {
                    try await self.addFolder(url)
                    self.start()
                } catch {
                    let text = (error as? TeamLibraryFailure).map(TeamLibraryPublishing.failureText) ?? error.localizedDescription
                    AlertHelper.showErrorSheet(title: String(localized: "Couldn't open the library folder"), message: text, window: NSApp.keyWindow)
                }
            }
        }
    }

    @discardableResult
    func addFolder(_ url: URL) async throws -> String {
        loadIfNeeded()
        let location = try await TeamLibraryClient.register(url)
        let path = url.standardizedFileURL
        let replaced = folders.filter { $0.id != location.id && (try? $0.resolve().standardizedFileURL) == path }
        let replacedIDs = Set(replaced.map(\.id))
        let saved = folders.filter { $0.id != location.id && !replacedIDs.contains($0.id) } + [location]
        store.defaults.set(try JSONEncoder().encode(saved), forKey: Self.foldersKey)
        folders = saved
        for id in replacedIDs { teams[id] = nil }
        if teams[location.id] == nil {
            let cached = store.loadAll().first { $0.teamID == location.id }
            commit(cached ?? TeamLibraryTeamState(teamID: location.id, teamName: location.name, canWrite: false))
        }
        let outcome = await sync()
        if case .failed(let failure) = outcome, teams[location.id]?.cursor == nil { throw failure }
        return location.id
    }

    @discardableResult
    func sync() async -> TeamLibrarySyncOutcome {
        if let queuedSync {
            return await queuedSync.value
        }
        let task = serially { [weak self] () -> TeamLibrarySyncOutcome in
            guard let self else { return .skipped }
            self.queuedSync = nil
            return await self.performSync()
        }
        queuedSync = task
        return await task.value
    }

    func publishConnections(
        _ connections: [TeamLibraryPublishPlan.Connection],
        to teamID: String
    ) async throws(TeamLibraryPublishError) -> TeamLibraryPublishResult {
        try await publish(to: teamID, owns: { _ in true }) { try TeamLibraryPublishPlan.connections(connections, in: $0) }
    }

    func publishSavedQueries(
        favorites: [SQLFavorite],
        folders: [SQLFavoriteFolder],
        to teamID: String
    ) async throws(TeamLibraryPublishError) -> TeamLibraryPublishResult {
        let local = TeamLibraryPublishPlan.keys(favorites: favorites, folders: folders)
        return try await publish(to: teamID, owns: { local.contains($0) }) {
            try TeamLibraryPublishPlan.savedQueries(favorites: favorites, folders: folders, in: $0)
        }
    }

    func resolve(_ conflict: TeamLibraryConflict, keepingMine: Bool) async {
        guard var state = teams[conflict.teamID] else { return }
        let key = conflict.key
        let stored = state.items[key]
        state.conflicts.removeAll { $0.id == conflict.id }
        var pushes = false
        if keepingMine {
            state.declined[key] = nil
            var edit = conflict.edit
            edit.baseVersion = stored.map(\.version)
            edit.clientId = stored?.clientId ?? edit.clientId
            if state.canWrite, edit.op == .upsert || stored?.deleted == false {
                state.pending.append(edit)
                if conflict.isMove {
                    state.moves.insert(key)
                }
                pushes = true
            }
        } else if conflict.edit.op == .delete {
            // The team keeps what this Mac removed, so it is no longer this Mac's to remove.
            state.published.remove(key)
        } else if let data = conflict.edit.data?.additionalProperties {
            state.declined[key] = data
        }
        commit(state)
        publishContent()
        if pushes {
            await sync()
        }
    }

    func current(for conflict: TeamLibraryConflict) -> TeamLibraryChange? {
        teams[conflict.teamID]?.items[conflict.key] ?? conflict.current
    }

    func teamName(of teamID: String) -> String? {
        teams[teamID]?.teamName
    }

    // MARK: - Sync

    private func performSync() async -> TeamLibrarySyncOutcome {
        loadIfNeeded()
        guard !folders.isEmpty else { return .skipped }
        status = .syncing
        var failure: TeamLibraryFailure?
        for folder in folders {
            if teams[folder.id] == nil {
                commit(TeamLibraryTeamState(teamID: folder.id, teamName: folder.name, canWrite: false))
            }
            do throws(TeamLibraryFailure) {
                try await syncTeam(folder.id)
            } catch {
                failure = failure ?? error
            }
        }
        publishContent()
        return finish(failure.map { .failed($0) } ?? .synced)
    }

    private func finish(_ outcome: TeamLibrarySyncOutcome) -> TeamLibrarySyncOutcome {
        switch outcome {
        case .skipped:
            break
        case .synced:
            status = .synced(now())
        case .failed(let failure):
            status = .failed(failure)
        }
        return outcome
    }

    private func syncTeam(_ teamID: String) async throws(TeamLibraryFailure) {
        var pulled = false
        if teams[teamID]?.cursor == nil {
            try await pull(teamID)
            pulled = true
        }
        if let state = teams[teamID], state.canWrite, !state.pending.isEmpty {
            try await push(teamID)
            try await pull(teamID)
        } else if !pulled {
            try await pull(teamID)
        }
    }

    private func pull(_ teamID: String) async throws(TeamLibraryFailure) {
        guard let folder = folders.first(where: { $0.id == teamID }) else { throw .folderChanged }
        let snapshot = try await TeamLibraryClient.pull(folder)
        guard var state = teams[teamID] else { return }
        state.items = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.key, $0) })
        state.cursor = snapshot.revision
        state.canWrite = snapshot.writable
        state.teamName = folder.name
        state.syncedAt = now()
        commit(state)
    }

    private func push(_ teamID: String) async throws(TeamLibraryFailure) {
        guard let folder = folders.first(where: { $0.id == teamID }) else { throw .folderChanged }
        var refusal: TeamLibraryFailure?
        while let state = teams[teamID], state.canWrite, !state.pending.isEmpty {
            let batch = Self.batch(state.pending)
            let answer: TeamLibraryPushAnswer
            do throws(TeamLibraryFailure) {
                answer = try await TeamLibraryClient.push(batch, to: folder)
            } catch .writeForbidden {
                if var current = teams[teamID] {
                    current.canWrite = false
                    commit(current)
                }
                throw .writeForbidden
            }
            guard var current = teams[teamID] else { return }
            switch answer {
            case .refusedChange(let index):
                // Nothing in the batch was applied: only the change the server named is dropped, the rest goes again.
                Self.logger.error("The team library refused change \(index) of a push of \(batch.count)")
                if batch.indices.contains(index), current.pending.indices.contains(index),
                   TeamLibraryKey(current.pending[index]) == TeamLibraryKey(batch[index]) {
                    let edit = current.pending.remove(at: index)
                    refusal = refusal ?? .refused(Self.name(of: edit, in: current))
                } else {
                    current.pending.removeFirst(min(batch.count, current.pending.count))
                    refusal = refusal ?? .refused(nil)
                }
                commit(current)
            case .results(let results):
                current.pending.removeFirst(min(batch.count, current.pending.count))
                for (edit, result) in zip(batch, results) {
                    apply(result, of: edit, to: &current)
                }
                commit(current)
            }
        }
        if let refusal {
            throw refusal
        }
    }

    private static func name(of edit: TeamLibraryEdit, in state: TeamLibraryTeamState) -> String {
        let kind = edit.kind.rawValue
        return TeamLibraryPayload.name(kind: kind, data: edit.data?.additionalProperties)
            ?? TeamLibraryPayload.name(kind: kind, data: state.items[TeamLibraryKey(edit)]?.dataValues)
            ?? edit.clientId
    }

    private func apply(_ result: Components.Schemas.LibraryResult, of edit: TeamLibraryEdit, to state: inout TeamLibraryTeamState) {
        let key = TeamLibraryKey(edit)
        // Moving someone else's item out of a deleted folder never makes it this Mac's to remove later.
        let isMove = state.moves.contains(key)
        switch result.status {
        case "applied":
            state.conflicts.removeAll { $0.key == key }
            state.items[key] = TeamLibraryChange(
                clientId: edit.clientId,
                data: edit.op == .delete ? nil : .init(additionalProperties: edit.data?.additionalProperties ?? [:]),
                deleted: edit.op == .delete,
                kind: edit.kind.rawValue,
                updatedAt: now(),
                version: result.version
            )
            state.declined[key] = nil
            if edit.op == .delete {
                state.published.remove(key)
            } else if !isMove {
                state.published.insert(key)
            }
        case "conflict":
            state.items[key] = result.current
            state.conflicts.removeAll { $0.key == key }
            if Self.holds(result.current, as: edit) {
                if edit.op == .upsert, !isMove {
                    state.published.insert(key)
                }
            } else {
                state.conflicts.append(TeamLibraryConflict(
                    teamID: state.teamID, edit: edit, current: result.current, isMove: isMove
                ))
            }
        default:
            Self.logger.warning("Unknown team library result status \(result.status, privacy: .public)")
        }
    }

    // A conflict over an item the team already holds as this Mac sent it is no conflict.
    static func holds(_ current: TeamLibraryChange?, as edit: TeamLibraryEdit) -> Bool {
        guard let current, !current.deleted else { return edit.op == .delete }
        guard edit.op == .upsert else { return false }
        let mine = edit.data?.additionalProperties
        switch edit.kind {
        case .folder:
            guard let theirs = current.folder,
                  let sent = TeamLibraryPayload.decode(TeamLibraryFolderData.self, from: mine) else { return false }
            return theirs.matches(sent)
        case .query:
            guard let theirs = current.query,
                  let sent = TeamLibraryPayload.decode(TeamLibraryQueryData.self, from: mine) else { return false }
            return theirs.matches(sent)
        case .connection:
            return current.dataValues == mine
        }
    }

    static func batch(_ edits: [TeamLibraryEdit]) -> [TeamLibraryEdit] {
        let encoder = JSONEncoder()
        var batch: [TeamLibraryEdit] = []
        var bytes = 0
        for edit in edits {
            let size = ((try? encoder.encode(edit))?.count ?? maxItemBytes) + 1
            guard batch.count < maxBatchCount, batch.isEmpty || bytes + size <= maxBatchBytes else { break }
            batch.append(edit)
            bytes += size
        }
        return batch
    }

    // MARK: - Publish

    // `owns` tells this Mac's own items from someone else's that a publish only moves.
    private func publish(
        to teamID: String,
        owns: @escaping (TeamLibraryKey) -> Bool,
        plan: @escaping (TeamLibraryTeamState) throws -> [TeamLibraryEdit]
    ) async throws(TeamLibraryPublishError) -> TeamLibraryPublishResult {
        let result = await serially { [weak self] () -> Result<TeamLibraryPublishResult, TeamLibraryPublishError> in
            guard let self else { return .failure(.failed(.folderChanged)) }
            return await self.performPublish(to: teamID, owns: owns, plan: plan)
        }.value
        return try result.get()
    }

    private func performPublish(
        to teamID: String,
        owns: (TeamLibraryKey) -> Bool,
        plan: (TeamLibraryTeamState) throws -> [TeamLibraryEdit]
    ) async -> Result<TeamLibraryPublishResult, TeamLibraryPublishError> {
        // Keep the last observed versions while drafting. A concurrent edit must reach the conflict sheet.
        let outcome: TeamLibrarySyncOutcome = teams[teamID]?.cursor == nil ? await performSync() : .skipped
        guard let state = teams[teamID], state.canWrite else {
            if case .failed(let failure) = outcome, teams[teamID] == nil {
                return .failure(.failed(failure))
            }
            return .failure(.notWritable)
        }
        // Base versions come from a pull: an edit sent without one would conflict with the item it updates.
        guard state.cursor != nil else {
            if case .failed(let failure) = outcome {
                return .failure(.failed(failure))
            }
            return .failure(.failed(.offline))
        }
        let edits: [TeamLibraryEdit]
        do {
            edits = try plan(projected(state))
        } catch {
            Self.logger.error("Could not encode the items to publish: \(error.publicLogShape, privacy: .public)")
            return .failure(.failed(.refused(nil)))
        }
        var queued = state
        for var edit in edits {
            let key = TeamLibraryKey(edit)
            if let index = queued.pending.firstIndex(where: { TeamLibraryKey($0) == key }) {
                // Re-editing or undoing an offline draft still compares with the version from its first edit.
                edit.baseVersion = queued.pending[index].baseVersion
                if Self.holds(state.items[key], as: edit) {
                    queued.pending.remove(at: index)
                    continue
                }
                queued.pending[index] = edit
            } else {
                queued.pending.append(edit)
            }
            if edit.op == .upsert, !owns(key) { queued.moves.insert(key) }
        }
        if !edits.isEmpty { commit(queued) }
        let keys = Set(queued.pending.map { TeamLibraryKey($0) })
        guard !keys.isEmpty else { return .success(.unchanged) }
        do throws(TeamLibraryFailure) {
            try await push(teamID)
            try await pull(teamID)
        } catch {
            publishContent()
            _ = finish(.failed(error))
            guard error.isRetryable else { return .failure(.failed(error)) }
            retryLater()
            return .success(.queued(error))
        }
        publishContent()
        _ = finish(.synced)
        let conflicted = teams[teamID]?.conflicts.filter { keys.contains($0.key) }.count ?? 0
        return .success(conflicted > 0 ? .conflicts(conflicted) : .published(keys.count))
    }

    // A second publish can revise a creation or cancel a deletion even while the folder stays offline.
    private func projected(_ state: TeamLibraryTeamState) -> TeamLibraryTeamState {
        var projected = state
        for edit in state.pending {
            let key = TeamLibraryKey(edit)
            let deleted = edit.op == .delete
            projected.items[key] = TeamLibraryChange(
                clientId: edit.clientId, data: edit.data.map { .init(additionalProperties: $0.additionalProperties) },
                deleted: deleted, kind: edit.kind.rawValue, updatedAt: state.syncedAt ?? now(),
                version: edit.baseVersion ?? 0
            )
            if deleted {
                projected.published.remove(key)
            } else if !state.moves.contains(key) {
                projected.published.insert(key)
            }
        }
        return projected
    }

    // MARK: - Helpers

    private func serially<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        tail = Task { _ = await task.value }
        return task
    }

    private func commit(_ state: TeamLibraryTeamState) {
        var state = state
        // A move stays marked only while its edit waits to be pushed.
        if !state.moves.isEmpty {
            state.moves.formIntersection(state.pending.map { TeamLibraryKey($0) })
        }
        teams[state.teamID] = state
        store.save(state)
    }

    private func publishContent() {
        var items: [TeamLibraryChange] = []
        for state in teams.values.sorted(by: { $0.teamName < $1.teamName }) {
            items += state.liveItems
        }
        let next = TeamLibraryContent(items: items)
        if next != content {
            content = next
            AppEvents.shared.teamLibraryDidUpdate.send()
        }
        let nextConflicts = teams.values.sorted(by: { $0.teamID < $1.teamID }).flatMap(\.conflicts)
        if nextConflicts != conflicts {
            conflicts = nextConflicts
        }
        let writable = teams.values.filter(\.canWrite)
            .map { TeamLibraryTeam(id: $0.teamID, name: $0.teamName) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        if writable != writableTeams {
            writableTeams = writable
        }
    }

    private func record(_ outcome: TeamLibrarySyncOutcome) {
        if case .failed(let failure) = outcome, failure.isRetryable {
            retries += 1
        } else {
            retries = 0
        }
    }

    // 30 seconds after the first failure, doubling up to the 15-minute schedule.
    private var nextDelay: Duration {
        guard retries > 0 else { return Self.pullInterval }
        return min(Self.firstRetryDelay * (1 << min(retries - 1, 5)), Self.pullInterval)
    }

    // Retry queued edits when the shared volume is available again.
    private func retryLater() {
        retries += 1
        rescheduled = true
        sleepTask?.cancel()
    }

    private func pause() async {
        repeat {
            rescheduled = false
            let delay = nextDelay
            let task = Task { [clock] in
                _ = try? await clock.sleep(for: delay)
            }
            sleepTask = task
            await task.value
            if sleepTask == task { sleepTask = nil }
        } while rescheduled && !Task.isCancelled
    }
}
