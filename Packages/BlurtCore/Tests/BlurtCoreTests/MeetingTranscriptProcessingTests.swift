import Foundation
import Testing
@testable import BlurtCore

@Suite("Meeting transcript presentation")
struct MeetingTranscriptProcessingTests {
    @Test func decisionsAreAdditiveValidatedAndLegacyRecordsStayUnchanged() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.processing = MeetingTranscriptProcessing()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "OK")
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 1.1, text: "O.K.")
        record.segments = [mic, system]
        _ = try await store.save(record)
        record.processing?.duplicates = [.init(microphoneID: mic.id, systemIDs: [system.id])]
        _ = try await store.save(record)
        let loaded = try await store.load()
        #expect(loaded.first?.processing == record.processing)
        #expect(loaded.first?.segments == [mic, system])
        var removal = record
        removal.processing?.duplicates = []
        await #expect(throws: MeetingTranscriptStore.Failure.conflict) { try await store.save(removal) }
        var invalid = record
        invalid.processing?.duplicates = [.init(microphoneID: system.id, systemIDs: [mic.id])]
        await #expect(throws: MeetingTranscriptStore.Failure.invalid) { try await store.save(invalid) }
        invalid.processing?.duplicates = [.init(microphoneID: mic.id, systemIDs: [UUID()])]
        await #expect(throws: MeetingTranscriptStore.Failure.invalid) { try await store.save(invalid) }

        let legacy = MeetingTranscript(modelIdentifier: "old", localeIdentifier: "en-US")
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("processing"))
        let decoded = try JSONDecoder().decode(MeetingTranscript.self, from: encoded)
        #expect(decoded.processing == nil)
        #expect(decoded.presentationSegments() == decoded.orderedSegments)
    }

    @Test func pausesAndSourcesKeepSeparateCards() throws {
        let utterance = UUID()
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.processing = MeetingTranscriptProcessing()
        record.segments = [
            .init(source: .system, startSeconds: 0, endSeconds: 1, text: "First.",
                  utteranceID: utterance, boundary: .pause),
            .init(source: .microphone, startSeconds: 0.1, endSeconds: 1.1, text: "Response.",
                  utteranceID: utterance, boundary: .pause),
            .init(source: .system, startSeconds: 2, endSeconds: 3, text: "Next.",
                  utteranceID: utterance, boundary: .pause)
        ]
        #expect(record.presentationSegments().count == 3)
    }

    @Test func processedParagraphsKeepOriginalsAndSRTBatchTiming() throws {
        let utterance = UUID()
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.processing = MeetingTranscriptProcessing()
        let first = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 8, text: "The first part",
            utteranceID: utterance, boundary: .capacity
        )
        let last = MeetingTranscriptSegment(
            source: .system, startSeconds: 8, endSeconds: 10, text: "and the rest.",
            utteranceID: utterance, boundary: .pause
        )
        let echo = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 0.1, endSeconds: 10.1, text: "The first part and the rest."
        )
        record.segments = [first, echo, last]
        record.processing?.duplicates = [.init(microphoneID: echo.id, systemIDs: [first.id, last.id])]
        let paragraphs = record.presentationSegments()
        #expect(paragraphs.count == 1)
        #expect(paragraphs.first?.id == first.id)
        #expect(paragraphs.first?.text == "The first part and the rest.")
        #expect(paragraphs.first?.endSeconds == 10)
        #expect(record.presentationSegments(includeOriginals: true) == record.orderedSegments)
        #expect(record.segments.count == 3)
        let srt = try MeetingTranscriptExporter.render(record, options: .init(format: .srt))
        #expect(srt.contains("00:00:00,000 --> 00:00:08,000"))
        #expect(srt.contains("00:00:08,000 --> 00:00:10,000"))
        #expect(!srt.contains("Microphone"))
        let original = try MeetingTranscriptExporter.render(
            record, options: .init(includeOriginalSegments: true)
        )
        #expect(original.contains("Microphone"))
        #expect(record.plainText.contains("The first part and the rest."))
        #expect(!record.plainText.contains("Microphone"))
    }
}
