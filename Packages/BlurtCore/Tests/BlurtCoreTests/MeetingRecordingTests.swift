import Foundation
import Testing
@testable import BlurtCore

@Suite("Optional meeting recording")
struct MeetingRecordingTests {
    @Test func exportReplacesOnlyTheChosenFileAndPreservesOriginal() throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let destination = files.file.deletingLastPathComponent().appendingPathComponent("export.m4a")
        let original = Data(repeating: 42, count: 100_000)
        try original.write(to: files.file)
        try Data([0]).write(to: destination)
        try MeetingRecordingExporter.copy(from: files.file, to: destination)
        #expect(try Data(contentsOf: destination) == original)
        #expect(try Data(contentsOf: files.file) == original)
        #expect(throws: (any Error).self) {
            try MeetingRecordingExporter.copy(from: files.file, to: files.file)
        }
    }

    @Test func preferencesDefaultOffAndRoundTripWithoutChangingOtherSettings() throws {
        let suite = "BlurtRecordingTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("untouched", forKey: "speechLocale")
        let initial = try MeetingRecordingPreferences.load(from: defaults)
        #expect(!initial.savesAudio && initial.retentionDays == 30)
        let changed = try MeetingRecordingPreferences(savesAudio: true, retentionDays: 45)
        try changed.save(to: defaults)
        #expect(try MeetingRecordingPreferences.load(from: defaults) == changed)
        #expect(defaults.string(forKey: "speechLocale") == "untouched")
        #expect(throws: MeetingRecordingPreferences.Failure.self) {
            try MeetingRecordingPreferences.parseDays("0")
        }
        #expect(throws: MeetingRecordingPreferences.Failure.self) {
            try MeetingRecordingPreferences.parseDays("-2")
        }
        #expect(throws: MeetingRecordingPreferences.Failure.self) {
            try MeetingRecordingPreferences.parseDays("1.5")
        }
        defaults.set(Data("invalid".utf8), forKey: MeetingRecordingPreferences.storageKey)
        #expect(throws: (any Error).self) { try MeetingRecordingPreferences.load(from: defaults) }
    }

    @Test func legacyRecordsDecodeWithoutCreatingRecordingStorage() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        _ = try await MeetingTranscriptStore(fileURL: files.file).save(record)
        let loaded = try await MeetingTranscriptStore(fileURL: files.file).load()
        #expect(loaded.first?.recording == nil)
        #expect(!FileManager.default.fileExists(
            atPath: files.file.deletingLastPathComponent().appendingPathComponent("MeetingRecordings").path
        ))
        #expect(record.expiresAt.timeIntervalSince(record.createdAt) == 7 * 86_400)
    }

    @Test func recordedSessionKeepsItsSnapshotAndExpiresAudioWithText() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let now = Date()
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(createdAt: now, modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.recording = MeetingRecording(retentionDays: 30)
        let storage = MeetingRecordingFiles(dataDirectory: files.file.deletingLastPathComponent())
        try storage.prepare(sessionID: record.id)
        let audio = try storage.url(sessionID: record.id, filename: "microphone.caf")
        try Data([1, 2, 3]).write(to: audio)
        _ = try await store.save(record, now: now)
        #expect(try await store.load(now: now.addingTimeInterval(8 * 86_400)).count == 1)
        var changed = record
        changed.recording = MeetingRecording(retentionDays: 1)
        await #expect(throws: MeetingTranscriptStore.Failure.conflict) {
            try await store.save(changed, now: now)
        }
        #expect(try await store.load(now: now.addingTimeInterval(30 * 86_400)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func cleanupRefusesUnrelatedFilesAndSymlinkTraversal() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let now = Date()
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(createdAt: now, modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.recording = MeetingRecording(retentionDays: 1)
        let storage = MeetingRecordingFiles(dataDirectory: files.file.deletingLastPathComponent())
        try storage.prepare(sessionID: record.id)
        let directory = try storage.directory(sessionID: record.id)
        let unrelated = directory.appendingPathComponent("unrelated.txt")
        try Data([1]).write(to: unrelated)
        _ = try await store.save(record, now: now)
        await #expect(throws: (any Error).self) {
            try await store.load(now: now.addingTimeInterval(86_400))
        }
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(try await store.load(now: now).count == 1)
        try FileManager.default.removeItem(at: unrelated)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("system.caf"),
            withDestinationURL: files.file
        )
        #expect(throws: (any Error).self) {
            try storage.url(sessionID: record.id, filename: "system.caf")
        }
        #expect(throws: (any Error).self) { try storage.remove(sessionID: record.id) }
        #expect(FileManager.default.fileExists(atPath: files.file.path))
    }
}
