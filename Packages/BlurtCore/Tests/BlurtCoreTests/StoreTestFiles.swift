import Foundation
import Testing

struct StoreTestFiles: Sendable {
    let directory: URL

    init() throws {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        directory = package
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("test-files", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var file: URL { directory.appendingPathComponent("store.json") }

    func remove() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            Issue.record("Could not remove this test's scratch directory: \(error)")
        }
    }
}

struct TestEnvelope<Entry: Codable>: Codable {
    var version = 1
    var entries: [Entry]
}
