import Foundation
import Testing
@testable import BlurtCore

@Suite("Optional meeting text optimization")
struct MeetingOptimizationTests {
    @Test func preferencesDefaultOffAndPersistSeparatelyFromRecording() throws {
        let suite = "MeetingOptimizationTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(try !MeetingOptimizationPreferences.load(from: defaults).removesRepeatedFillers)
        let recording = try MeetingRecordingPreferences(savesAudio: true, retentionDays: 45)
        try recording.save(to: defaults)
        try MeetingOptimizationPreferences(removesRepeatedFillers: true).save(to: defaults)
        #expect(try MeetingOptimizationPreferences.load(from: defaults).removesRepeatedFillers)
        #expect(try MeetingRecordingPreferences.load(from: defaults) == recording)
        defaults.set(Data("broken".utf8), forKey: MeetingOptimizationPreferences.storageKey)
        #expect(throws: (any Error).self) { try MeetingOptimizationPreferences.load(from: defaults) }
    }

    @Test func cleanupIsOptInAndOriginalsAndExportTimingArePreserved() throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        let original = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 1, endSeconds: 3, text: "额，额，我们开始。"
        )
        record.segments = [original]
        record.processing = MeetingTranscriptProcessing()
        #expect(record.presentationSegments().first?.text == original.text)
        record.processing = MeetingTranscriptProcessing(cleansRepeatedFillers: true)
        #expect(record.presentationSegments().first?.text == "我们开始。")
        #expect(record.presentationSegments(includeOriginals: true) == [original])
        #expect(record.segments == [original])
        #expect(record.plainText.contains("我们开始。") && !record.plainText.contains("额"))
        for format in MeetingExportFormat.allCases {
            let cleaned = try MeetingTranscriptExporter.render(record, options: .init(format: format))
            let raw = try MeetingTranscriptExporter.render(
                record, options: .init(format: format, includeOriginalSegments: true)
            )
            #expect(cleaned.contains("我们开始。") && !cleaned.contains("额"))
            #expect(raw.contains(original.text))
            if format == .srt { #expect(cleaned.contains("00:00:01,000 --> 00:00:03,000")) }
        }
    }

    @Test func policyIsImmutableAndOldProcessingJSONDefaultsOff() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        record.processing = MeetingTranscriptProcessing(cleansRepeatedFillers: true)
        _ = try await store.save(record)
        record.processing = MeetingTranscriptProcessing(cleansRepeatedFillers: false)
        await #expect(throws: MeetingTranscriptStore.Failure.conflict) { try await store.save(record) }
        let old = try JSONDecoder().decode(
            MeetingTranscriptProcessing.self, from: Data(#"{"version":1,"duplicates":[]}"#.utf8)
        )
        #expect(old.cleansRepeatedFillers != true)
    }
}
