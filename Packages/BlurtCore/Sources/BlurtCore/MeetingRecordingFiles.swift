import Foundation

public struct MeetingRecordingFiles: Sendable {
    private let root: URL
    private static let filenames: Set<String> = Set(
        MeetingAudioSource.allCases.flatMap { source in
            ["\(source.rawValue).caf", "\(source.rawValue).m4a", "\(source.rawValue)-encoding.m4a"]
        } + ["offsets.json"]
    )

    public init(dataDirectory: URL) {
        root = dataDirectory.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("MeetingRecordings", isDirectory: true)
    }

    public func directory(sessionID: UUID) throws -> URL {
        guard root.isFileURL else { throw Failure.unsafePath }
        let directory = root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        for path in [root, directory] {
            guard path.standardizedFileURL.path == path.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw Failure.unsafePath
            }
        }
        return directory
    }

    public func url(sessionID: UUID, filename: String) throws -> URL {
        guard Self.filenames.contains(filename) else { throw Failure.unsafePath }
        let url = try directory(sessionID: sessionID).appendingPathComponent(filename)
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw Failure.unsafePath
        }
        return url
    }

    public func prepare(sessionID: UUID) throws {
        let directory = try directory(sessionID: sessionID)
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw Failure.alreadyExists }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    public func remove(sessionID: UUID) throws {
        let directory = try directory(sessionID: sessionID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        for file in contents {
            guard Self.filenames.contains(file.lastPathComponent) else { throw Failure.unexpectedFile }
            _ = try url(sessionID: sessionID, filename: file.lastPathComponent)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unsafePath }
        }
        try FileManager.default.removeItem(at: directory)
    }

    public enum Failure: Error, LocalizedError {
        case unsafePath, alreadyExists, unexpectedFile
        public var errorDescription: String? {
            switch self {
            case .unsafePath: "The meeting recording path is unsafe or contains a symbolic link. No recording files were changed."
            case .alreadyExists: "Recording storage already exists for this session. Start a new session."
            case .unexpectedFile: "Recording cleanup found an unrelated file. Resolve the storage error before retrying cleanup."
            }
        }
    }
}
