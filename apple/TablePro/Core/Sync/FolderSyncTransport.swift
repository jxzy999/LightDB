import CloudKit
import Foundation
import TableProSyncTransport

/// Each installation owns one snapshot file. Other Macs never replace it, even when a
/// file provider delivers independent, offline writes in a different order.
actor FolderSyncTransport: SyncTransport {
    static let directoryKey = "LightDB.sync.folder"
    private static let writerKey = "LightDB.sync.writer"
    private static let versionField = "lightDBFolderVersion"
    private static let fileLimit = 128 * 1_024 * 1_024
    private let directory: URL?
    private let writer: UUID
    let currentZoneID = CKRecordZone.ID(zoneName: "LightDBSync", ownerName: CKCurrentUserDefaultName)

    private struct Entry: Codable {
        let revision: UInt64
        let writer: UUID
        let data: Data?

        var version: String { "\(revision)-\(writer.uuidString)" }

        func precedes(_ other: Entry) -> Bool {
            (revision, writer.uuidString) < (other.revision, other.writer.uuidString)
        }

        func record(named name: String, in zone: CKRecordZone.ID) throws -> CKRecord? {
            guard let data else { return nil }
            guard let record = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKRecord.self, from: data),
                  record.recordID.recordName == name, record.recordID.zoneID == zone else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return record
        }
    }

    private typealias Entries = [String: Entry]

    init(directory: URL?, writer: UUID) {
        self.directory = directory
        self.writer = writer
    }

    @MainActor static func live() -> FolderSyncTransport {
        let defaults = AppStorageEnvironment.shared.defaults
        let writer = defaults.string(forKey: writerKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(writer.uuidString, forKey: writerKey)
        let directory = defaults.string(forKey: directoryKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
        return FolderSyncTransport(directory: directory, writer: writer)
    }

    static func prepare(_ folder: URL) throws -> URL {
        let directory = folder.lastPathComponent == "LightDB Sync" ? folder : folder.appendingPathComponent("LightDB Sync", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            let attributes = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw error }
        }
        return directory
    }

    func accountStatus() throws -> CKAccountStatus {
        _ = try availableDirectory()
        return .available
    }

    func currentAccountId() throws -> String {
        try availableDirectory().standardizedFileURL.path
    }

    func ensureZoneExists() throws {
        _ = try availableDirectory()
    }

    // File providers deliver the snapshots directly.
    func saveSubscription() {}

    func push(records: [CKRecord], deletions: [CKRecord.ID]) throws -> PushOutcome {
        let directory = try availableDirectory()
        return try LightDBFileIO.coordinate(directory, writing: true, options: .forMerging) { folder in
            let files = try readFiles(in: folder)
            let latest = merged(files)
            var mine = files[writer, default: [:]]
            var outcome = PushOutcome()
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary

            for record in records {
                let name = record.recordID.recordName
                let old = latest[name]
                let version = record[Self.versionField] as? String
                if let old, old.data != nil, version != old.version {
                    let remote = try old.record(named: name, in: currentZoneID)
                    let failure = SyncItemFailure(
                        code: .serverRecordChanged, serverRecord: remote, clientRecord: record,
                        message: "A newer copy arrived in the sync folder."
                    )
                    outcome.recordFailure(failure, for: record.recordID)
                    continue
                }
                guard record.recordID.zoneID == currentZoneID, let saved = record.copy() as? CKRecord else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                let revision = try nextRevision(after: old)
                saved[Self.versionField] = "\(revision)-\(writer.uuidString)"
                let data = try NSKeyedArchiver.archivedData(withRootObject: saved, requiringSecureCoding: true)
                mine[name] = Entry(revision: revision, writer: writer, data: data)
                outcome.recordSave(saved)
            }
            for id in deletions {
                guard id.zoneID == currentZoneID else { throw CocoaError(.fileWriteInvalidFileName) }
                mine[id.recordName] = Entry(revision: try nextRevision(after: latest[id.recordName]), writer: writer, data: nil)
                outcome.recordDeletion(id)
            }
            if !outcome.savedRecords.isEmpty || !outcome.deletedRecordIDs.isEmpty {
                let url = folder.appendingPathComponent(writer.uuidString).appendingPathExtension("lightdbsync")
                let data = try encoder.encode(mine)
                guard data.count <= Self.fileLimit else { throw CocoaError(.fileWriteOutOfSpace) }
                try data.write(to: url, options: .atomic)
            }
            return outcome
        }
    }

    func pull(since token: CKServerChangeToken?) throws -> PullResult {
        let directory = try availableDirectory()
        return try LightDBFileIO.coordinate(directory, writing: false) { folder in
            let latest = merged(try readFiles(in: folder))
            var records: [CKRecord] = []
            var deleted: [CKRecord.ID] = []
            for (name, entry) in latest.sorted(by: { $0.key < $1.key }) {
                if let record = try entry.record(named: name, in: currentZoneID) {
                    records.append(record)
                } else {
                    guard let identity = SyncRecordMapper.parse(recordName: name),
                          name.utf16.count <= SyncRecordName.maximumLength else { throw CocoaError(.fileReadCorruptFile) }
                    deleted.append(SyncRecordMapper.recordID(type: identity.type, id: identity.id, in: currentZoneID))
                }
            }
            return PullResult(changedRecords: records, deletedRecordIDs: deleted, newToken: nil)
        }
    }

    func fetch(recordIDs: [CKRecord.ID]) throws -> [CKRecord.ID: CKRecord] {
        let directory = try availableDirectory()
        return try LightDBFileIO.coordinate(directory, writing: false) { folder in
            let latest = merged(try readFiles(in: folder))
            var found: [CKRecord.ID: CKRecord] = [:]
            for id in recordIDs where id.zoneID == currentZoneID {
                found[id] = try latest[id.recordName]?.record(named: id.recordName, in: currentZoneID)
            }
            return found
        }
    }

    private func availableDirectory() throws -> URL {
        guard let directory, try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileNoSuchFile)
        }
        return directory
    }

    private func nextRevision(after old: Entry?) throws -> UInt64 {
        let previous = old?.revision ?? 0
        guard previous < UInt64.max else { throw CocoaError(.fileReadCorruptFile) }
        return previous + 1
    }

    private func readFiles(in folder: URL) throws -> [UUID: Entries] {
        let manager = FileManager.default
        let urls = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.ubiquitousItemDownloadingStatusKey])
        var files: [UUID: Entries] = [:]
        for url in urls {
            // Some iCloud Drive versions list evicted files as .<filename>.icloud.
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".lightdbsync.icloud") {
                let materialized = String(name.dropFirst().dropLast(".icloud".count))
                try manager.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(materialized))
                throw CocoaError(.fileReadUnknown)
            }
            guard url.pathExtension == "lightdbsync" else { continue }
            if let status = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
               status == .notDownloaded {
                try manager.startDownloadingUbiquitousItem(at: url)
                throw CocoaError(.fileReadUnknown)
            }
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            let data = try LightDBFileIO.read(url, limit: Self.fileLimit)
            let entries = try PropertyListDecoder().decode(Entries.self, from: data)
            guard entries.values.allSatisfy({ $0.writer == id }) else { throw CocoaError(.fileReadCorruptFile) }
            files[id] = entries
        }
        return files
    }

    private func merged(_ files: [UUID: Entries]) -> Entries {
        files.values.reduce(into: [:]) { result, entries in
            result.merge(entries) { old, new in old.precedes(new) ? new : old }
        }
    }
}

/// Register only while syncing; a provider or a second local process can deliver new snapshots.
final class FolderSyncObserver: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let changed: @Sendable () -> Void

    init(directory: URL, changed: @escaping @Sendable () -> Void) {
        presentedItemURL = directory
        self.changed = changed
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedSubitemDidAppear(at url: URL) {
        presentedSubitemDidChange(at: url)
    }

    func presentedSubitemDidChange(at url: URL) {
        if url.pathExtension == "lightdbsync" { changed() }
    }
}
