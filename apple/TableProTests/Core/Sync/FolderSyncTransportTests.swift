import CloudKit
import Foundation
@testable import TablePro
import TableProSyncTransport
import Testing

struct FolderSyncTransportTests {
    @Test("Two Macs exchange records, detect stale edits, and propagate deletions through a folder")
    func twoWriters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try FolderSyncTransport.prepare(root)
        #expect(try FolderSyncTransport.prepare(root) == folder)
        #expect(try FolderSyncTransport.prepare(folder) == folder)
        let first = FolderSyncTransport(directory: folder, writer: UUID())
        let second = FolderSyncTransport(directory: folder, writer: UUID())
        let zone = await first.currentZoneID
        let id = SyncRecordMapper.recordID(type: .favorite, id: "A", in: zone)
        let record = CKRecord(recordType: "Favorite", recordID: id)
        record["query"] = "SELECT 1"
        let initial = try await first.push(records: [record], deletions: [])
        #expect(initial.didSave(id))
        let fromFirst = try await second.pull(since: nil)
        let remote = try #require(fromFirst.changedRecords.first)
        #expect(remote["query"] as? String == "SELECT 1")

        remote["query"] = "SELECT 2"
        let updated = try await second.push(records: [remote], deletions: [])
        #expect(updated.didSave(id))
        let old = try #require(initial.savedRecords[id])
        old["query"] = "SELECT 3"
        let rejected = try await first.push(records: [old], deletions: [])
        #expect(rejected.conflicts[id]?.serverRecord?["query"] as? String == "SELECT 2")

        let removed = try await second.push(records: [], deletions: [id])
        #expect(removed.didDelete(id))
        let afterDelete = try await first.pull(since: nil)
        #expect(afterDelete.changedRecords.isEmpty)
        #expect(afterDelete.deletedRecordIDs == [id])
        let fetched = try await first.fetch(recordIDs: [id])
        #expect(fetched.isEmpty)
    }

    @Test("Removing the chosen folder fails a sync without recreating an empty remote store")
    func missingFolder() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FolderSyncTransport(directory: missing, writer: UUID())
        await #expect(throws: (any Error).self) { try await store.pull(since: nil) }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }
}
