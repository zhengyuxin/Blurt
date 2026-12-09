import Foundation
import Testing
import BlurtCore

@Suite("Public records")
struct RecordsTests {
    @Test func transcriptDefaultsDoNotImplyDelivery() {
        let record = TranscriptRecord(text: "um, no, keep that")
        #expect(record.kind == .finalized)
        #expect(record.deliveryStatus == .held)
        #expect(record.localeIdentifier == "zh-CN")
        #expect(record.processingMilliseconds == nil)
        #expect(record.recognitionModelIdentifier == nil)
        #expect(TranscriptKind.allCases == [.finalized, .unfinished])
        #expect(DeliveryStatus.allCases == [.held, .delivered, .uncertain, .cancelled])
    }

    @Test func recordRoundTripPreservesEveryUTF8Byte() throws {
        let text = "  \u{55EF}\u{FF0C}\u{4E0D}\u{5BF9}\u{FF0C}keep e\u{301} \u{1F469}\u{200D}\u{1F4BB}\n\n\tnext  \n"
        let id = UUID()
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000.125)
        let record = TranscriptRecord(
            text: text, kind: .unfinished, deliveryStatus: .uncertain,
            localeIdentifier: "zh-CN", processingMilliseconds: 42.25,
            id: id, createdAt: date
        )
        let encoded = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(TranscriptRecord.self, from: encoded)
        #expect(decoded == record)
        #expect(Array(decoded.text.utf8) == Array(text.utf8))
        #expect(decoded.id == id)
        #expect(decoded.createdAt == date)
    }

    @Test func recordRoundTripPreservesRecognitionModelIdentifier() throws {
        let record = TranscriptRecord(
            text: "hello",
            localeIdentifier: "en-US",
            recognitionModelIdentifier: "engine-42"
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(TranscriptRecord.self, from: data)
        #expect(decoded == record)
        #expect(decoded.recognitionModelIdentifier == "engine-42")
    }

    @Test func olderRecordsDecodeWithoutRecognitionModelIdentifier() throws {
        let legacy = Data(#"{"id":"00000000-0000-0000-0000-000000000123","createdAt":0,"text":"legacy","kind":"finalized","deliveryStatus":"held","localeIdentifier":"zh-CN","processingMilliseconds":null}"#.utf8)
        let decoded = try JSONDecoder().decode(TranscriptRecord.self, from: legacy)
        #expect(decoded.recognitionModelIdentifier == nil)
        #expect(decoded.text == "legacy")
        #expect(decoded.id == UUID(uuidString: "00000000-0000-0000-0000-000000000123"))
    }

    @Test func vocabularyAliasesAreSeparateEvidence() throws {
        let entry = VocabularyEntry(
            term: "CrashLoopBackOff",
            recognitionAliases: ["crash loop back off", "\u{5D29}\u{6E83}\u{5FAA}\u{73AF}"]
        )
        #expect(entry.isEnabled)
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(VocabularyEntry.self, from: data)
        #expect(decoded == entry)
        #expect(decoded.term == "CrashLoopBackOff")
        #expect(decoded.recognitionAliases.count == 2)
    }
}
