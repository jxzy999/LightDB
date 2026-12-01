import Darwin
import Foundation
import TableProCloudAPI

internal enum TeamLibraryFailure: Error, Equatable, Sendable {
    case offline
    case unreadable
    case writeForbidden
    case fileConflict
    case folderChanged
    case refused(String?)

    var isRetryable: Bool { self == .offline }
}

internal struct TeamLibraryFolder: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let bookmark: Data

    func resolve() throws -> URL {
        var stale = false
        return try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                       relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

internal enum TeamLibraryPushAnswer: Sendable {
    case results([Components.Schemas.LibraryResult])
    case refusedChange(Int)
}

internal enum TeamLibraryClient {
    static let fileName = "LightDB Library.json"
    private static let maxFileBytes = 32 * 1_024 * 1_024

    private struct Document: Codable {
        let format: Int
        let id: UUID
        var revision: Int64
        var items: [TeamLibraryChange]
    }

    @concurrent
    static func register(_ directory: URL) async throws -> TeamLibraryFolder {
        let accessed = directory.startAccessingSecurityScopedResource()
        defer { if accessed { directory.stopAccessingSecurityScopedResource() } }
        let target = directory.appendingPathComponent(fileName)
        let document: Document
        if FileManager.default.fileExists(atPath: target.path) {
            document = try LightDBFileIO.coordinate(target, writing: false) { try read($0) }
        } else {
            document = try LightDBFileIO.coordinate(target, writing: true) { url in
                try locked(url) {
                    if FileManager.default.fileExists(atPath: url.path) { return try read(url) }
                    let created = Document(format: 1, id: UUID(), revision: 0, items: [])
                    // Another app may have placed a file here since the directory was chosen.
                    try JSONEncoder().encode(created).write(to: url, options: .withoutOverwriting)
                    return created
                }
            }
        }
        return TeamLibraryFolder(
            id: document.id.uuidString, name: directory.lastPathComponent,
            bookmark: try directory.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        )
    }

    struct Snapshot: Sendable {
        let items: [TeamLibraryChange]
        let revision: String
        let writable: Bool
    }

    @concurrent
    static func pull(_ folder: TeamLibraryFolder) async throws(TeamLibraryFailure) -> Snapshot {
        do {
            let directory = try folder.resolve()
            let url = directory.appendingPathComponent(fileName)
            return try LightDBFileIO.coordinate(url, writing: false) { file in
                let doc = try read(file)
                guard doc.id.uuidString == folder.id else { throw TeamLibraryFailure.folderChanged }
                return Snapshot(items: doc.items, revision: String(doc.revision),
                                writable: FileManager.default.isWritableFile(atPath: directory.path)
                                    && FileManager.default.isWritableFile(atPath: file.path))
            }
        } catch {
            throw mapped(error)
        }
    }

    @concurrent
    static func push(_ edits: [TeamLibraryEdit], to folder: TeamLibraryFolder) async throws(TeamLibraryFailure) -> TeamLibraryPushAnswer {
        do {
            let url = try folder.resolve().appendingPathComponent(fileName)
            return try LightDBFileIO.coordinate(url, writing: true) { file in
                try locked(file) {
                    var document = try read(file)
                    guard document.id.uuidString == folder.id else { throw TeamLibraryFailure.folderChanged }
                    var items = Dictionary(document.items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
                    var results: [Components.Schemas.LibraryResult] = []
                    let previous = document.revision
                    for (index, edit) in edits.enumerated() {
                        if let values = edit.data?.additionalProperties,
                           TeamLibraryPayload.byteCount(of: values) > TeamLibrarySync.maxItemBytes || TeamLibraryPayload.containsSecretFields(values) {
                            return .refusedChange(index)
                        }
                        let key = TeamLibraryKey(edit)
                        let existing = items[key]
                        guard existing?.version == edit.baseVersion else {
                            results.append(.init(clientId: edit.clientId, current: existing, kind: key.kind,
                                                 status: "conflict", version: existing?.version ?? 0))
                            continue
                        }
                        guard document.revision < Int64.max else { throw TeamLibraryFailure.unreadable }
                        document.revision += 1
                        let change = TeamLibraryChange(
                            clientId: edit.clientId, data: edit.data.map { .init(additionalProperties: $0.additionalProperties) },
                            deleted: edit.op == .delete, kind: key.kind, updatedAt: Date(), version: document.revision
                        )
                        items[key] = change
                        results.append(.init(clientId: edit.clientId, kind: key.kind, status: "applied", version: change.version))
                    }
                    if document.revision != previous {
                        document.items = items.values.sorted { ($0.kind, $0.clientId) < ($1.kind, $1.clientId) }
                        try save(document, to: file)
                    }
                    return .results(results)
                }
            }
        } catch {
            throw mapped(error)
        }
    }

    private static func read(_ url: URL) throws -> Document {
        if NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty == false {
            throw TeamLibraryFailure.fileConflict
        }
        let data = try LightDBFileIO.read(url, limit: maxFileBytes)
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.format == 1, document.revision >= 0,
              document.items.allSatisfy({ $0.version >= 0 && $0.version <= document.revision }),
              Set(document.items.map(\.key)).count == document.items.count else { throw TeamLibraryFailure.unreadable }
        for item in document.items {
            if let values = item.dataValues, TeamLibraryPayload.containsSecretFields(values) {
                throw TeamLibraryFailure.unreadable
            }
        }
        return document
    }

    private static func save(_ document: Document, to url: URL) throws {
        let data = try JSONEncoder().encode(document)
        guard data.count <= maxFileBytes else { throw TeamLibraryFailure.refused(nil) }
        try data.write(to: url, options: .atomic)
    }

    // Coordination serializes local file providers. A stable, separate lock also serializes
    // different Macs writing an SMB folder while the JSON inode is replaced atomically.
    private static func locked<T>(_ url: URL, _ operation: () throws -> T) throws -> T {
        let lockURL = url.deletingLastPathComponent().appendingPathComponent(".lightdb-library.lock")
        let flags = O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var fd = open(lockURL.path, O_RDWR | O_CREAT | flags, 0o666)
        if fd < 0, errno == EACCES {
            fd = open(lockURL.path, O_RDONLY | flags)
        }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw TeamLibraryFailure.unreadable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw TeamLibraryFailure.offline }
        return try operation()
    }

    private static func mapped(_ error: Error) -> TeamLibraryFailure {
        if let error = error as? TeamLibraryFailure { return error }
        if error is DecodingError { return .unreadable }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileWriteNoPermissionError { return .writeForbidden }
        if nsError.domain == NSPOSIXErrorDomain,
           [Int(EACCES), Int(EPERM), Int(EROFS)].contains(nsError.code) { return .writeForbidden }
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileReadTooLargeError { return .unreadable }
        return .offline
    }
}
