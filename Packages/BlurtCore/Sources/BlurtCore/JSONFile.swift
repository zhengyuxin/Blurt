import Foundation

enum JSONFile {
    private struct Header: Decodable {
        let version: Int
    }

    private struct Envelope<Entry: Codable>: Codable {
        let version: Int
        let entries: [Entry]
    }

    // Serializes complete read-modify-write transactions across in-process stores.
    // Each transaction still reloads disk; this is not a cross-process file lock.
    private static let accessLock = NSLock()

    static func transaction<Value>(_ body: () throws -> Value) rethrows -> Value {
        try accessLock.withLock(body)
    }

    static func read<Entry: Codable>(
        _ type: Entry.Type, from fileURL: URL, supportedVersions: Set<Int> = [1]
    ) throws -> [Entry] {
        guard fileURL.isFileURL else { throw PersistenceError.notFileURL }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            let cocoa = error as NSError
            let underlying = cocoa.userInfo[NSUnderlyingErrorKey] as? NSError
            if cocoa.domain == NSCocoaErrorDomain,
               cocoa.code == CocoaError.fileReadNoSuchFile.rawValue,
               underlying == nil || (
                   underlying?.domain == NSPOSIXErrorDomain
                   && underlying?.code == Int(POSIXErrorCode.ENOENT.rawValue)
               ) {
                return []
            }
            throw error
        }

        let decoder = JSONDecoder()
        do {
            let header = try decoder.decode(Header.self, from: data)
            guard supportedVersions.contains(header.version) else {
                throw PersistenceError.unsupportedVersion(header.version)
            }
            return try decoder.decode(Envelope<Entry>.self, from: data).entries
        } catch is DecodingError {
            throw PersistenceError.corruptDocument
        }
    }

    static func write<Entry: Codable>(_ entries: [Entry], to fileURL: URL, version: Int = 1) throws {
        guard fileURL.isFileURL else { throw PersistenceError.notFileURL }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope(version: version, entries: entries))
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }
}
