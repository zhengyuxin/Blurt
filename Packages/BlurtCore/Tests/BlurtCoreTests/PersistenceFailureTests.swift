import Foundation
import Testing
import BlurtCore

@Suite("Filesystem permission failures")
struct PersistenceFailureTests {
    @Test func unreadableFilesPropagateTheirErrors() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        try Data("{\"version\":1,\"entries\":[]}".utf8).write(to: files.file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files.file.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.file.path)
        }
        await #expect(throws: CocoaError.self) { try await HistoryStore(fileURL: files.file).load() }
        await #expect(throws: CocoaError.self) { try await VocabularyStore(fileURL: files.file).load() }
    }

    @Test func failedAtomicWritesPreserveTheExistingDocument() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let history = HistoryStore(fileURL: files.file)
        let keep = TranscriptRecord(text: "keep", createdAt: now)
        _ = try await history.append(keep, now: now)
        let bytes = try Data(contentsOf: files.file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: files.directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.directory.path)
        }
        await #expect(throws: CocoaError.self) {
            try await history.append(TranscriptRecord(text: "cannot persist", createdAt: now), now: now)
        }
        await #expect(throws: CocoaError.self) { try await history.clear() }
        await #expect(throws: CocoaError.self) {
            try await history.load(now: now.addingTimeInterval(7 * 24 * 60 * 60))
        }
        await #expect(throws: CocoaError.self) {
            try await history.purge(now: now.addingTimeInterval(7 * 24 * 60 * 60))
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await history.load(now: now) == [keep])
    }

    @Test func failedVocabularyWritesPreserveEditsAndDeletions() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let keep = VocabularyEntry(term: "Keep")
        var cachedEntries = try await store.upsert(keep)
        let bytes = try Data(contentsOf: files.file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: files.directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.directory.path)
        }
        await #expect(throws: CocoaError.self) { try await store.upsert(VocabularyEntry(term: "Cannot save")) }
        await #expect(throws: CocoaError.self) { try await store.delete(id: keep.id) }
        let preview = try await store.previewImport(terms: ["New term", "Another term"], enabled: true)
        #expect(preview.additions.count == 2)
        await #expect(throws: CocoaError.self) {
            cachedEntries = try await store.importTerms(
                ["New term", "Another term"], enabled: true, maximumEnabledCount: 100
            ).entries
        }
        #expect(cachedEntries == [keep])
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == [keep])
    }
}
