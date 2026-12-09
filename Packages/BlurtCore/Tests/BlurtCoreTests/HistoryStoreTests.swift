import Foundation
import Testing
import BlurtCore

@Suite("History persistence")
struct HistoryStoreTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func missingHistoryIsEmptyWithoutCreatingAFile() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file)
        let entries = try await store.load(now: now)
        #expect(entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
    }

    @Test func appendSurvivesReopeningWithExactMultilineUnicodeText() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let text = "  \u{55EF}\u{FF0C}\u{4E0D}\u{5BF9}\u{FF0C}keep e\u{301} \u{1F469}\u{200D}\u{1F4BB}\n\n\tunchanged  \n"
        let record = TranscriptRecord(
            text: text, kind: .unfinished, deliveryStatus: .uncertain,
            processingMilliseconds: 2.5, createdAt: now
        )
        let appended = try await HistoryStore(fileURL: files.file).append(record, now: now)
        #expect(appended == [record])
        let reopened = try await HistoryStore(fileURL: files.file).load(now: now)
        let recovered = try #require(reopened.first)
        #expect(Array(recovered.text.utf8) == Array(text.utf8))
        #expect(recovered == record)
    }

    @Test func equalDatesUseDeterministicIdentifierOrder() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file)
        let first = TranscriptRecord(
            text: "first", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            createdAt: now
        )
        let second = TranscriptRecord(
            text: "second", id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            createdAt: now
        )
        let older = TranscriptRecord(text: "older", createdAt: now.addingTimeInterval(-1))
        _ = try await store.append(second, now: now)
        _ = try await store.append(older, now: now)
        let result = try await store.append(first, now: now)
        #expect(result == [first, second, older])
        #expect(try await store.load(now: now) == result)
    }

    @Test func nextExpirationIsTheExactPurgeBoundaryOfTheOldestRecord() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file, retention: 100)
        #expect(store.nextExpiration(in: []) == nil)
        let older = TranscriptRecord(text: "older", createdAt: now)
        let newer = TranscriptRecord(text: "newer", createdAt: now.addingTimeInterval(30))
        _ = try await store.append(older, now: now)
        let records = try await store.append(newer, now: now.addingTimeInterval(30))
        let due = try #require(store.nextExpiration(in: records))
        #expect(due == now.addingTimeInterval(100))
        #expect(try await store.load(now: due.addingTimeInterval(-0.001)).count == 2)
        #expect(try await store.load(now: due) == [newer])
        #expect(store.nextExpiration(in: [newer]) == now.addingTimeInterval(130))
    }

    @Test func sevenDayBoundaryExpiresAndLoadPersistsPurge() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let week: TimeInterval = 7 * 24 * 60 * 60
        let expired = TranscriptRecord(text: "expired", createdAt: now.addingTimeInterval(-week - 1))
        let boundary = TranscriptRecord(text: "boundary", createdAt: now.addingTimeInterval(-week))
        let inside = TranscriptRecord(text: "inside", createdAt: now.addingTimeInterval(-week + 0.001))
        let current = TranscriptRecord(text: "current", createdAt: now)
        try JSONEncoder().encode(TestEnvelope(entries: [expired, boundary, inside, current]))
            .write(to: files.file)
        let loaded = try await HistoryStore(fileURL: files.file).load(now: now)
        #expect(loaded == [current, inside])
        let persisted = try JSONDecoder().decode(
            TestEnvelope<TranscriptRecord>.self, from: Data(contentsOf: files.file)
        )
        #expect(persisted.version == 2)
        #expect(persisted.entries == loaded)
        let longRetention = HistoryStore(fileURL: files.file, retention: week * 10)
        #expect(try await longRetention.load(now: now) == loaded)
    }

    @Test func legacyOriginalGetsSeparateGeneratedVersionsWithoutBeingRewritten() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let original = TranscriptRecord(text: "Keep e\u{301} and 30 unchanged.", createdAt: now)
        try JSONEncoder().encode(TestEnvelope(entries: [original])).write(to: files.file)
        let store = HistoryStore(fileURL: files.file)
        #expect(try await store.load(now: now) == [original])
        let generated = BilingualText(chinese: "保持 30 不变。", english: "Keep 30 unchanged.")
        guard case .saved(let records) = try await store.attachPolished(generated, to: original.id, now: now) else {
            Issue.record("An existing original was not updated.")
            return
        }
        #expect(records[0].text.utf8.elementsEqual(original.text.utf8))
        #expect(records[0].createdAt == original.createdAt)
        #expect(records[0].polished == generated)
        #expect(try await HistoryStore(fileURL: files.file).load(now: now) == records)
        #expect(try await store.append(original, now: now) == records)
        let document = try JSONDecoder().decode(TestEnvelope<TranscriptRecord>.self, from: Data(contentsOf: files.file))
        #expect(document.version == 2)
    }

    @Test func lateGeneratedResultsCannotRestoreDeletedOrExpiredHistory() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file, retention: 10)
        let record = TranscriptRecord(text: "Original", createdAt: now)
        let generated = BilingualText(chinese: "原文", english: "Original")
        _ = try await store.append(record, now: now)
        _ = try await store.delete(id: record.id, now: now)
        guard case .missing(let deleted) = try await store.attachPolished(generated, to: record.id, now: now) else {
            Issue.record("A deleted record was recreated.")
            return
        }
        #expect(deleted.isEmpty)
        _ = try await store.append(record, now: now)
        guard case .missing(let expired) = try await store.attachPolished(
            generated, to: record.id, now: now.addingTimeInterval(10)
        ) else {
            Issue.record("An expired record was recreated.")
            return
        }
        #expect(expired.isEmpty)
    }

    @Test func invalidGeneratedResultsPreserveTheOriginalFile() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file)
        let record = TranscriptRecord(text: "Original", createdAt: now)
        _ = try await store.append(record, now: now)
        let bytes = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.invalidHistoryRecord(record.id)) {
            try await store.attachPolished(.init(chinese: "", english: "Partial"), to: record.id, now: now)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func appendDropsExpiredInputAndPurgesExistingRecords() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file, retention: 10)
        let old = TranscriptRecord(text: "old", createdAt: now)
        _ = try await store.append(old, now: now)
        #expect(try await store.append(old, now: now.addingTimeInterval(10)).isEmpty)
        let fresh = TranscriptRecord(text: "fresh", createdAt: now.addingTimeInterval(10))
        #expect(try await store.append(fresh, now: now.addingTimeInterval(10)) == [fresh])
        #expect(try await store.load(now: now.addingTimeInterval(10)) == [fresh])
    }

    @Test func explicitPurgeIsPersistent() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let record = TranscriptRecord(text: "expires", createdAt: now)
        let store = HistoryStore(fileURL: files.file, retention: 1)
        _ = try await store.append(record, now: now)
        #expect(try await store.purge(now: now.addingTimeInterval(1)).isEmpty)
        #expect(try await HistoryStore(fileURL: files.file).load(now: now).isEmpty)
    }

    @Test func deleteAndClearPersistWithoutDeletingOtherFiles() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let otherFile = files.directory.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: otherFile)
        let first = TranscriptRecord(text: "first", createdAt: now)
        let second = TranscriptRecord(text: "second", createdAt: now.addingTimeInterval(-1))
        let store = HistoryStore(fileURL: files.file)
        _ = try await store.append(first, now: now)
        _ = try await store.append(second, now: now)
        #expect(try await store.delete(id: first.id, now: now) == [second])
        #expect(try await store.delete(id: UUID(), now: now) == [second])
        #expect(try await HistoryStore(fileURL: files.file).load(now: now) == [second])
        try await store.clear()
        #expect(try await HistoryStore(fileURL: files.file).load(now: now).isEmpty)
        #expect(try Data(contentsOf: otherFile) == Data("keep".utf8))
    }

    @Test(arguments: [
        "{\"version\":1", "[]", "{\"version\":1,\"entries\":\"wrong\"}",
        "{\"version\":1,\"entries\":[{}]}"
    ])
    func corruptDocumentsAreNeverOverwritten(json: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data(json.utf8)
        try bytes.write(to: files.file)
        let store = HistoryStore(fileURL: files.file)
        let record = TranscriptRecord(text: "do not overwrite", createdAt: now)
        await #expect(throws: PersistenceError.corruptDocument) { try await store.load(now: now) }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.append(record, now: now) }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.delete(id: record.id, now: now) }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.purge(now: now) }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.clear() }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func unsupportedVersionIsDetectedBeforeItsPayload() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data("{\"version\":77,\"futurePayload\":true}".utf8)
        try bytes.write(to: files.file)
        let store = HistoryStore(fileURL: files.file)
        await #expect(throws: PersistenceError.unsupportedVersion(77)) { try await store.load(now: now) }
        await #expect(throws: PersistenceError.unsupportedVersion(77)) { try await store.clear() }
        await #expect(throws: PersistenceError.unsupportedVersion(77)) {
            try await store.append(TranscriptRecord(text: "new", createdAt: now), now: now)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func invalidTextAndTimingDoNotAlterHistory() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file)
        let valid = TranscriptRecord(text: "keep", createdAt: now)
        _ = try await store.append(valid, now: now)
        let bytes = try Data(contentsOf: files.file)
        var invalid: [TranscriptRecord] = ["", " \n\t\u{3000}", "\u{200D}", " \u{FEFF}\n"].map {
            TranscriptRecord(text: $0, createdAt: now)
        }
        invalid += [-1, Double.infinity, Double.nan].map {
            TranscriptRecord(text: "invalid duration", processingMilliseconds: $0, createdAt: now)
        }
        invalid.append(TranscriptRecord(text: "invalid date", createdAt: Date(timeIntervalSinceReferenceDate: .nan)))
        for record in invalid {
            await #expect(throws: PersistenceError.invalidHistoryRecord(record.id)) {
                try await store.append(record, now: now)
            }
            #expect(try Data(contentsOf: files.file) == bytes)
        }
        #expect(try await store.load(now: now) == [valid])
    }

    @Test func invalidRetentionAndNowAreRejected() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        for retention in [-1, Double.infinity, Double.nan] {
            let store = HistoryStore(fileURL: files.file, retention: retention)
            await #expect(throws: PersistenceError.invalidRetention) { try await store.load(now: now) }
        }
        let store = HistoryStore(fileURL: files.file)
        await #expect(throws: PersistenceError.invalidTimestamp) {
            try await store.load(now: Date(timeIntervalSinceReferenceDate: .infinity))
        }
        let zeroRetention = HistoryStore(fileURL: files.file, retention: 0)
        #expect(try await zeroRetention.append(TranscriptRecord(text: "gone", createdAt: now), now: now).isEmpty)
    }

    @Test func identicalAppendIsIdempotentButConflictsPreserveExistingData() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = HistoryStore(fileURL: files.file)
        let first = TranscriptRecord(text: "e\u{301}", createdAt: now)
        _ = try await store.append(first, now: now)
        #expect(try await store.append(first, now: now) == [first])
        let bytes = try Data(contentsOf: files.file)
        var conflict = first
        conflict.text = "\u{E9}"
        await #expect(throws: PersistenceError.conflictingHistoryRecord(first.id)) {
            try await store.append(conflict, now: now)
        }
        conflict = first
        conflict.deliveryStatus = .delivered
        await #expect(throws: PersistenceError.conflictingHistoryRecord(first.id)) {
            try await store.append(conflict, now: now)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func semanticallyInvalidDocumentsArePreservedEvenWhenExpired() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let invalid = TranscriptRecord(text: " ", createdAt: now.addingTimeInterval(-1_000_000))
        let bytes = try JSONEncoder().encode(TestEnvelope(entries: [invalid]))
        try bytes.write(to: files.file)
        let store = HistoryStore(fileURL: files.file)
        await #expect(throws: PersistenceError.invalidHistoryRecord(invalid.id)) {
            try await store.purge(now: now)
        }
        await #expect(throws: PersistenceError.invalidHistoryRecord(invalid.id)) { try await store.clear() }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func duplicateIdentifiersInDocumentsAreRejected() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let record = TranscriptRecord(text: "duplicate", createdAt: now)
        let bytes = try JSONEncoder().encode(TestEnvelope(entries: [record, record]))
        try bytes.write(to: files.file)
        await #expect(throws: PersistenceError.duplicateIdentifier(record.id)) {
            try await HistoryStore(fileURL: files.file).load(now: now)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func eachMutationReloadsIndependentChanges() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let firstStore = HistoryStore(fileURL: files.file)
        let secondStore = HistoryStore(fileURL: files.file)
        let first = TranscriptRecord(text: "first", createdAt: now.addingTimeInterval(-2))
        let second = TranscriptRecord(text: "second", createdAt: now.addingTimeInterval(-1))
        let third = TranscriptRecord(text: "third", createdAt: now)
        _ = try await firstStore.append(first, now: now)
        _ = try await firstStore.load(now: now)
        _ = try await secondStore.append(second, now: now)
        #expect(try await firstStore.append(third, now: now) == [third, second, first])
        try await secondStore.clear()
        #expect(try await firstStore.append(third, now: now) == [third])
    }

    @Test func independentActorsDoNotLoseConcurrentAppends() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let records = (0..<20).map { TranscriptRecord(text: "record \($0)", createdAt: now) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for record in records {
                group.addTask {
                    _ = try await HistoryStore(fileURL: files.file).append(record, now: now)
                }
            }
            try await group.waitForAll()
        }
        let loaded = try await HistoryStore(fileURL: files.file).load(now: now)
        #expect(Set(loaded.map(\.id)) == Set(records.map(\.id)))
    }

    @Test func filesystemFailuresAreNotMissingFileSuccess() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        await #expect(throws: (any Error).self) {
            try await HistoryStore(fileURL: files.directory).load(now: now)
        }
        try Data("regular file".utf8).write(to: files.file)
        let impossible = HistoryStore(fileURL: files.file.appendingPathComponent("child.json"))
        await #expect(throws: (any Error).self) { try await impossible.load(now: now) }
        await #expect(throws: (any Error).self) {
            try await impossible.append(TranscriptRecord(text: "cannot write", createdAt: now), now: now)
        }
        #expect(try Data(contentsOf: files.file) == Data("regular file".utf8))
    }

    @Test func nonFileURLsCannotReadOrWriteNetworkLocations() async throws {
        let store = HistoryStore(fileURL: URL(string: "https://example.invalid/private-history.json")!)
        await #expect(throws: PersistenceError.notFileURL) { try await store.load(now: now) }
        await #expect(throws: PersistenceError.notFileURL) {
            try await store.append(TranscriptRecord(text: "local only", createdAt: now), now: now)
        }
    }

    @Test func unknownDeliveryValuesAreCorruptionNotDeliveredHistory() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let record = TranscriptRecord(text: "unchanged", createdAt: now)
        let encoded = try JSONEncoder().encode(TestEnvelope(entries: [record]))
        let json = try #require(String(data: encoded, encoding: .utf8))
        let bytes = Data(json.replacingOccurrences(of: "\"held\"", with: "\"copied\"").utf8)
        try bytes.write(to: files.file)
        let store = HistoryStore(fileURL: files.file)
        await #expect(throws: PersistenceError.corruptDocument) { try await store.load(now: now) }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.clear() }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func appendCreatesOnlyTheRequestedParentDirectories() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let file = files.directory.appendingPathComponent("created/parents/history.json")
        let record = TranscriptRecord(text: "new store", createdAt: now)
        #expect(try await HistoryStore(fileURL: file).load(now: now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        #expect(try await HistoryStore(fileURL: file).append(record, now: now) == [record])
        #expect(try await HistoryStore(fileURL: file).load(now: now) == [record])
    }
}
