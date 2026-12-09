import CryptoKit
import Darwin
import Foundation

// Descriptor-relative operations keep links out of both publication and removal.
final class QwenModelDirectory: Sendable {
    let url: URL
    private let descriptor: Int32

    private struct DirectoryIdentity {
        let url: URL
        let device: dev_t
        let inode: ino_t
    }

    private init(descriptor: Int32, url: URL) {
        self.descriptor = descriptor
        self.url = url
    }

    deinit { Darwin.close(descriptor) }

    static func root(at url: URL, create: Bool) throws -> QwenModelDirectory? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil else {
            throw QwenModelStoreError.invalidRoot
        }
        let components = url.pathComponents.filter { $0 != "/" }
        guard !components.isEmpty, url.path.hasPrefix("/"),
              components.allSatisfy(isComponent) else {
            throw QwenModelStoreError.invalidRoot
        }
        var path = URL(fileURLWithPath: "/", isDirectory: true)
        guard let initial = try directoryIdentity(at: path) else {
            throw QwenModelStoreError.storageFailure
        }
        var ancestry = [initial]
        var firstMissing = components.count
        for (index, component) in components.enumerated() {
            path.appendPathComponent(component, isDirectory: true)
            guard let identity = try directoryIdentity(at: path) else {
                firstMissing = index
                break
            }
            ancestry.append(identity)
        }
        if firstMissing < components.count, !create { return nil }
        guard let anchor = ancestry.last else { throw QwenModelStoreError.storageFailure }
        // Sandbox grants the application directory, not read access to every ancestor.
        var directory = try openAnchor(anchor, ancestry: ancestry)
        for component in components.dropFirst(firstMissing) {
            if let child = try directory.child(component) {
                directory = child
            } else {
                let result = mkdirat(directory.descriptor, component, S_IRWXU)
                guard result == 0 || errno == EEXIST else {
                    throw QwenModelStoreError.storageFailure
                }
                guard let child = try directory.child(component) else {
                    throw QwenModelStoreError.storageFailure
                }
                directory = child
            }
        }
        if firstMissing < components.count { try directory.confirmRootStillExists() }
        return directory
    }

    private static func directoryIdentity(at url: URL) throws -> DirectoryIdentity? {
        var attributes = stat()
        guard lstat(url.path, &attributes) == 0 else {
            if errno == ENOENT { return nil }
            throw pathError()
        }
        guard (attributes.st_mode & S_IFMT) == S_IFDIR else {
            throw QwenModelStoreError.unsafePath
        }
        return DirectoryIdentity(url: url, device: attributes.st_dev, inode: attributes.st_ino)
    }

    private static func openAnchor(
        _ anchor: DirectoryIdentity, ancestry: [DirectoryIdentity]
    ) throws -> QwenModelDirectory {
        let descriptor = Darwin.open(
            anchor.url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        )
        guard descriptor >= 0 else { throw pathError() }
        let directory = QwenModelDirectory(descriptor: descriptor, url: anchor.url)
        var opened = stat()
        guard fstat(descriptor, &opened) == 0 else { throw QwenModelStoreError.storageFailure }
        guard opened.st_dev == anchor.device, opened.st_ino == anchor.inode else {
            throw QwenModelStoreError.unsafePath
        }
        for expected in ancestry {
            guard let current = try directoryIdentity(at: expected.url),
                  current.device == expected.device, current.inode == expected.inode else {
                throw QwenModelStoreError.unsafePath
            }
        }
        return directory
    }

    func child(_ name: String) throws -> QwenModelDirectory? {
        try Self.requireComponent(name)
        guard let attributes = try status(name) else { return nil }
        guard (attributes.st_mode & S_IFMT) == S_IFDIR else {
            throw QwenModelStoreError.unsafePath
        }
        let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else { throw Self.pathError() }
        return QwenModelDirectory(
            descriptor: child, url: url.appendingPathComponent(name, isDirectory: true)
        )
    }

    func makeChild(_ name: String) throws -> QwenModelDirectory {
        try Self.requireComponent(name)
        guard mkdirat(descriptor, name, S_IRWXU) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        guard let child = try child(name) else { throw QwenModelStoreError.storageFailure }
        return child
    }

    func makeFile(_ name: String) throws -> QwenModelDownloadFile {
        try Self.requireComponent(name)
        let file = openat(
            descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            S_IRUSR | S_IWUSR
        )
        guard file >= 0 else { throw Self.pathError() }
        return QwenModelDownloadFile(descriptor: file)
    }

    func fingerprint(_ name: String) throws -> QwenModelFingerprint {
        let file = try openFile(name)
        defer { Darwin.close(file) }
        return try Self.fingerprint(file)
    }

    func verify(_ expected: QwenModelFile) throws -> QwenModelFingerprint {
        let file = try openFile(expected.name)
        defer { Darwin.close(file) }
        let before = try Self.fingerprint(file)
        guard before.byteCount == expected.byteCount else {
            throw QwenModelStoreError.sizeMismatch(expected.name)
        }
        var hasher = SHA256()
        var buffer = Data(count: 1_048_576)
        var count: Int64 = 0
        while true {
            try Task.checkCancellation()
            let size = buffer.withUnsafeMutableBytes {
                Darwin.read(file, $0.baseAddress, $0.count)
            }
            if size < 0 {
                if errno == EINTR { continue }
                throw QwenModelStoreError.storageFailure
            }
            if size == 0 { break }
            count += Int64(size)
            guard count <= expected.byteCount else {
                throw QwenModelStoreError.sizeMismatch(expected.name)
            }
            hasher.update(data: buffer.prefix(size))
        }
        guard count == expected.byteCount else {
            throw QwenModelStoreError.sizeMismatch(expected.name)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.sha256 else {
            throw QwenModelStoreError.checksumMismatch(expected.name)
        }
        guard before == (try Self.fingerprint(file)),
              before == (try fingerprint(expected.name)) else {
            throw QwenModelStoreError.invalidInstallation
        }
        return before
    }

    func readReceipt(_ name: String) throws -> Data {
        let file = try openFile(name)
        defer { Darwin.close(file) }
        let before = try Self.fingerprint(file)
        guard (1...65_536).contains(before.byteCount) else {
            throw QwenModelStoreError.invalidInstallation
        }
        var result = Data(count: Int(before.byteCount))
        var offset = 0
        while offset < result.count {
            let count = result.withUnsafeMutableBytes { bytes in
                Darwin.read(file, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw QwenModelStoreError.storageFailure
            }
            guard count > 0 else { throw QwenModelStoreError.invalidInstallation }
            offset += count
        }
        guard before == (try Self.fingerprint(file)) else {
            throw QwenModelStoreError.invalidInstallation
        }
        return result
    }

    func validateContents(allowed: Set<String>) throws -> [String] {
        let names = try entries()
        guard names.allSatisfy(allowed.contains) else { throw QwenModelStoreError.unsafePath }
        for name in names { _ = try fingerprint(name) }
        return names
    }

    func confirmRootStillExists() throws {
        guard let current = try Self.root(at: url, create: false),
              try sameDirectory(as: current) else {
            throw QwenModelStoreError.unsafePath
        }
    }

    func publish(
        staging: QwenModelDirectory, named stagingName: String,
        as destination: String, replacing previous: QwenModelDirectory?
    ) throws {
        try confirmRootStillExists()
        guard let currentStage = try child(stagingName),
              try currentStage.sameDirectory(as: staging) else {
            throw QwenModelStoreError.unsafePath
        }
        let flags: UInt32
        if let previous {
            guard let current = try child(destination), try current.sameDirectory(as: previous) else {
                throw QwenModelStoreError.unsafePath
            }
            flags = UInt32(RENAME_SWAP)
        } else {
            flags = UInt32(RENAME_EXCL)
        }
        try staging.synchronize()
        guard renameatx_np(descriptor, stagingName, descriptor, destination, flags) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        try synchronize()
    }

    func removeChild(_ name: String, allowedFiles: Set<String>) throws {
        guard let directory = try child(name) else { return }
        let names = try directory.validateContents(allowed: allowedFiles)
        for file in names {
            guard unlinkat(directory.descriptor, file, 0) == 0 else {
                throw QwenModelStoreError.storageFailure
            }
        }
        guard unlinkat(descriptor, name, AT_REMOVEDIR) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        try synchronize()
    }

    func discardGeneratedTokenizer() throws {
        let name = "tokenizer.json"
        guard try status(name) != nil else { return }
        _ = try fingerprint(name)
        guard unlinkat(descriptor, name, 0) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        try synchronize()
    }

    private func openFile(_ name: String) throws -> Int32 {
        try Self.requireComponent(name)
        let file = openat(descriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else {
            if errno == ENOENT { throw QwenModelStoreError.invalidInstallation }
            throw Self.pathError()
        }
        do {
            _ = try Self.fingerprint(file)
            return file
        } catch {
            Darwin.close(file)
            throw error
        }
    }

    private static func fingerprint(_ descriptor: Int32) throws -> QwenModelFingerprint {
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        guard (attributes.st_mode & S_IFMT) == S_IFREG, attributes.st_nlink == 1 else {
            throw QwenModelStoreError.unsafePath
        }
        return QwenModelFingerprint(
            byteCount: attributes.st_size,
            device: Int64(attributes.st_dev), inode: attributes.st_ino,
            modifiedSeconds: Int64(attributes.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int64(attributes.st_mtimespec.tv_nsec),
            changedSeconds: Int64(attributes.st_ctimespec.tv_sec),
            changedNanoseconds: Int64(attributes.st_ctimespec.tv_nsec)
        )
    }

    private func status(_ name: String) throws -> stat? {
        try Self.requireComponent(name)
        var attributes = stat()
        guard fstatat(descriptor, name, &attributes, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw Self.pathError()
        }
        return attributes
    }

    private func sameDirectory(as other: QwenModelDirectory) throws -> Bool {
        var lhs = stat()
        var rhs = stat()
        guard fstat(descriptor, &lhs) == 0, fstat(other.descriptor, &rhs) == 0 else {
            throw QwenModelStoreError.storageFailure
        }
        return lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private func entries() throws -> [String] {
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw QwenModelStoreError.storageFailure }
        guard let stream = fdopendir(copy) else {
            Darwin.close(copy)
            throw QwenModelStoreError.storageFailure
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw QwenModelStoreError.storageFailure }
                return result
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            result.append(name)
            guard result.count <= 32 else { throw QwenModelStoreError.unsafePath }
        }
    }

    private func synchronize() throws {
        guard fsync(descriptor) == 0 else { throw QwenModelStoreError.storageFailure }
    }

    private static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
            && !name.contains("\0")
    }

    private static func requireComponent(_ name: String) throws {
        guard isComponent(name) else { throw QwenModelStoreError.unsafePath }
    }

    private static func pathError() -> QwenModelStoreError {
        errno == ELOOP || errno == ENOTDIR ? .unsafePath : .storageFailure
    }
}

struct QwenModelFingerprint: Codable, Equatable, Sendable {
    let byteCount: Int64
    let device: Int64
    let inode: UInt64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64
}

// A transport receives an already-created, exclusive stage file, not an arbitrary path.
final class QwenModelDownloadFile: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    fileprivate init(descriptor: Int32) { self.descriptor = descriptor }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    func write(_ data: Data) throws {
        try lock.withLock {
            guard descriptor >= 0 else { throw QwenModelStoreError.storageFailure }
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(
                        descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset
                    )
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw QwenModelStoreError.storageFailure }
                    offset += count
                }
            }
        }
    }

    func finish() throws {
        try lock.withLock {
            guard descriptor >= 0 else { throw QwenModelStoreError.storageFailure }
            let file = descriptor
            descriptor = -1
            let synced = fsync(file)
            let closed = Darwin.close(file)
            guard synced == 0, closed == 0 else { throw QwenModelStoreError.storageFailure }
        }
    }
}
