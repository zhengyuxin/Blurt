import Darwin
import Foundation

public final class ApplicationDataLease: Sendable {
    private let descriptor: Int32

    public init(directory: URL) throws {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ApplicationDataLeaseError.unavailable }
        defer { _ = close(parent) }
        let name = ".blurt-data.lock"
        let file = openat(parent, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard file >= 0 else { throw ApplicationDataLeaseError.unavailable }
        var metadata = stat()
        var visible = stat()
        guard fstat(file, &metadata) == 0,
              fstatat(parent, name, &visible, AT_SYMLINK_NOFOLLOW) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              metadata.st_uid == getuid(), metadata.st_nlink == 1,
              metadata.st_mode & mode_t(0o022) == 0,
              metadata.st_dev == visible.st_dev, metadata.st_ino == visible.st_ino else {
            _ = close(file)
            throw ApplicationDataLeaseError.unavailable
        }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            _ = close(file)
            throw busy ? ApplicationDataLeaseError.busy : .unavailable
        }
        descriptor = file
    }

    deinit { _ = close(descriptor) }
}

public enum LocalDataLocation {
    public static func resolve(
        container: URL, local: URL,
        exists: (URL) -> Bool, hasData: (URL) -> Bool
    ) throws -> URL {
        if container.standardizedFileURL != local.standardizedFileURL,
           hasData(container), hasData(local) {
            throw ApplicationDataLeaseError.conflictingLocations
        }
        if hasData(local), !hasData(container) { return local }
        return exists(container) ? container : local
    }
}

public enum ApplicationDataLeaseError: Error, LocalizedError, Equatable {
    case busy, unavailable, conflictingLocations

    public var errorDescription: String? {
        switch self {
        case .busy:
            "Another Blurt instance is using this data. Quit it before opening this build."
        case .unavailable:
            "Blurt could not safely acquire its local data lock. Existing data was not replaced."
        case .conflictingLocations:
            "Both the sandbox and local locations contain Blurt data. Choose an explicit migration before continuing; neither store was changed."
        }
    }
}
