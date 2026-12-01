import Darwin
import Foundation

// A coordinated read also materializes an iCloud Drive placeholder. The descriptor bound covers
// files growing during a read, and opening only regular files avoids blocking on a special file.
internal enum LightDBFileIO {
    static func read(_ url: URL, limit: Int) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        var data = Data()
        while let part = try handle.read(upToCount: min(256 * 1_024, limit + 1 - data.count)), !part.isEmpty {
            data.append(part)
            guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        }
        return data
    }

    static func coordinate<T>(
        _ url: URL, writing: Bool, options: NSFileCoordinator.WritingOptions = [], _ body: (URL) throws -> T
    ) throws -> T {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let access: (URL) -> Void = { item in
            result = Result { try body(item) }
        }
        if writing {
            coordinator.coordinate(writingItemAt: url, options: options, error: &coordinationError, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError, byAccessor: access)
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
