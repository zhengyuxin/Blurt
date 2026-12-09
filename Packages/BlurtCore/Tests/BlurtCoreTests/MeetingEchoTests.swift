import Foundation
import Testing
@testable import BlurtCore

@Suite("Conservative cross-source echo matching")
struct MeetingEchoTests {
    @Test(arguments: [false, true])
    func aBriefNearEndAdditionIsNotDilutedByALongerEchoSegment(duringPause: Bool) async throws {
        let processor = MeetingTranscriptProcessor()
        var audio = Self.speech(count: 128_000)
        if duringPause {
            for i in 40_000..<64_000 { audio[i] = 0 }
        }
        var microphone = Self.roomFiltered(audio)
        let local = Self.speech(seed: 77, count: audio.count)
        for i in 48_000..<52_800 { microphone[i] += local[i] * 3 }
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 0, endSeconds: 8, text: "Playback for eight seconds."),
            samples: audio
        )
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 0.1, endSeconds: 8.1, text: "Playback and a short local addition."),
            samples: microphone
        ).isEmpty)
    }

    @Test func unreferencedMicrophoneSpeechIsKeptEvenWhenTheRestIsEcho() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let microphone = Self.speech(seed: 99, count: 3_200) + audio
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 0.2, endSeconds: 2.2, text: "Known playback."),
            samples: audio
        )
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 0, endSeconds: 2.2, text: "Unreferenced speech and known playback."),
            samples: microphone
        ).isEmpty)
    }

    @Test func untranscribedSystemAudioClosesReferenceGapsWithoutInventingTextReferences() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let first = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 0.8, text: "First phrase.")
        let last = MeetingTranscriptSegment(source: .system, startSeconds: 1.2, endSeconds: 2, text: "Last phrase.")
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: "Same recorded speech.")
        _ = try await processor.ingest(first, samples: Array(audio[..<12_800]))
        _ = try await processor.ingest(last, samples: Array(audio[19_200...]))
        #expect(try await processor.ingest(mic, samples: audio.map { $0 * 0.4 }).isEmpty)
        let decisions = try await processor.observeSystemAudio(
            id: UUID(), startSeconds: 0.8, samples: Array(audio[12_800..<19_200])
        )
        #expect(decisions == [.init(microphoneID: mic.id, systemIDs: [first.id, last.id])])
    }

    @Test func observedAudioDoesNotAuthorizeReferencesToUnsavedTranscripts() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: "Saved system result.")
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: "Microphone result.")
        #expect(try await processor.observeSystemAudio(id: system.id, startSeconds: 0, samples: audio).isEmpty)
        #expect(try await processor.ingest(mic, samples: audio).isEmpty)
        #expect(try await processor.ingest(system, samples: audio) ==
                [.init(microphoneID: mic.id, systemIDs: [system.id])])
    }

    @Test func microphoneGainOnQuietPlaybackIsNotMistakenForIndependentSpeech() async throws {
        let processor = MeetingTranscriptProcessor()
        var audio = Self.speech(count: 64_000)
        for i in 48_000..<audio.count { audio[i] *= 0.02 }
        var microphoneAudio = Self.roomFiltered(audio)
        for i in 48_000..<audio.count { microphoneAudio[i] *= 10 }
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 4, text: "Recorded speech.")
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 4.1, text: "Recorded speech.")
        _ = try await processor.ingest(system, samples: audio)
        #expect(try await processor.ingest(mic, samples: microphoneAudio).count == 1)
    }

    @Test(arguments: [false, true])
    func roomColoredEchoIsRecognizedButAddedNearEndSpeechIsKept(hasNearEndSpeech: Bool) async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech(count: 64_000)
        var microphoneAudio = Self.roomFiltered(audio)
        if hasNearEndSpeech {
            let local = Self.speech(seed: 77, count: audio.count)
            for i in 24_000..<40_000 { microphoneAudio[i] += local[i] * 3 }
        }
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 4, text: "A recorded conversation.")
        let microphone = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 4.1, text: "A recorded composition.")
        _ = try await processor.ingest(system, samples: audio)
        let result = try await processor.ingest(microphone, samples: microphoneAudio)
        #expect(result.isEmpty == hasNearEndSpeech)
    }

    @Test(arguments: [
        ("He understands the question.", "He stands up the question."),
        ("Set value to 15.", "Set value to 16."),
        ("We discussed the conversation.", "We discussed the composition."),
        ("We can proceed.", "Um, we can proceed, um.")
    ])
    func differentRecognitionWordsDoNotBlockTheSameConfirmedAudio(systemText: String, microphoneText: String) async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: systemText)
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: microphoneText)
        _ = try await processor.ingest(system, samples: audio)
        #expect(try await processor.ingest(mic, samples: audio.map { $0 * 0.4 }) ==
                [.init(microphoneID: mic.id, systemIDs: [system.id])])
    }

    @Test func aRealShortReplyAndAmbiguousToneAreKept() async throws {
        let processor = MeetingTranscriptProcessor()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 0.4, text: "OK")
        _ = try await processor.ingest(system, samples: Self.speech(seed: 1, count: 6_400))
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 0.1, endSeconds: 0.5, text: "O.K."),
            samples: Self.speech(seed: 2, count: 6_400)
        ).isEmpty)
        let tone = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 100 / 16_000) * 0.2) }
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 5, endSeconds: 6, text: "嗯"), samples: tone
        )
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 5.1, endSeconds: 6.1, text: "嗯"), samples: tone
        ).isEmpty)
    }

    @Test func echoDelayInsideTheAudioBufferDoesNotRequireIdenticalSilenceBoundaries() async throws {
        let processor = MeetingTranscriptProcessor()
        let speech = Self.speech()
        let systemAudio = speech + [Float](repeating: 0, count: 6_400)
        let microphoneAudio = [Float](repeating: 0, count: 1_920) + speech.map { $0 * 0.4 }
            + [Float](repeating: 0, count: 6_400)
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2.4, text: "Same speech")
        let microphone = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 0, endSeconds: 2.52, text: "Same speech."
        )
        _ = try await processor.ingest(system, samples: systemAudio)
        #expect(try await processor.ingest(microphone, samples: microphoneAudio) ==
                [.init(microphoneID: microphone.id, systemIDs: [system.id])])
    }

    @Test(arguments: ["independent", "mixed", "numbers", "negation", "extra", "decimal", "same-source", "silence"])
    func uncertainOrDistinctSpeechIsNeverSuppressed(kind: String) async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = kind == "silence" ? [Float](repeating: 0, count: 32_000) : Self.speech()
        let another = Self.speech(seed: 77)
        var microphoneAudio = audio.map { $0 * 0.4 }
        if ["independent", "numbers", "negation", "decimal"].contains(kind) { microphoneAudio = another }
        if kind == "mixed" || kind == "extra" {
            for index in 8_000..<16_000 { microphoneAudio[index] += another[index] }
        }
        let originalText = kind == "decimal" ? "Value 1.5" : "Set value to 15."
        let microphoneText: String
        switch kind {
        case "numbers": microphoneText = "Set value to 16."
        case "negation": microphoneText = "Do not set value to 15."
        case "extra": microphoneText = "Set value to 15. I disagree."
        case "decimal": microphoneText = "Value 15"
        default: microphoneText = originalText
        }
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 0, endSeconds: 2, text: originalText), samples: audio
        )
        let duplicates = try await processor.ingest(
            .init(source: kind == "same-source" ? .system : .microphone,
                  startSeconds: 0.1, endSeconds: 2.1, text: microphoneText),
            samples: microphoneAudio
        )
        #expect(duplicates.isEmpty)
    }

    @Test func differentBatchBoundariesAndMildReverberationStillMatch() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech(count: 48_000)
        var microphoneAudio = audio.map { $0 * 0.4 }
        for index in 320..<audio.count { microphoneAudio[index] += audio[index - 320] * 0.04 }
        let microphone = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 0.12, endSeconds: 3.12, text: "First part, then the rest."
        )
        let first = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 1, text: "First part")
        let second = MeetingTranscriptSegment(source: .system, startSeconds: 1, endSeconds: 3, text: "then the rest.")
        #expect(try await processor.ingest(microphone, samples: microphoneAudio).isEmpty)
        #expect(try await processor.ingest(first, samples: Array(audio[..<16_000])).isEmpty)
        #expect(try await processor.ingest(second, samples: Array(audio[16_000...])) ==
                [.init(microphoneID: microphone.id, systemIDs: [first.id, second.id])])
    }

    @Test func evictedEvidenceDoesNotMatchAndDecisionsAreNotRepeated() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: "OK")
        let mic = MeetingTranscriptSegment(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: "OK")
        _ = try await processor.ingest(system, samples: audio)
        #expect(try await processor.ingest(mic, samples: audio).count == 1)
        #expect(try await processor.ingest(
            .init(source: .system, startSeconds: 2, endSeconds: 4, text: "Next."), samples: audio
        ).isEmpty)
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 100, endSeconds: 102, text: "Later."), samples: audio
        )
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: "OK"), samples: audio
        ).isEmpty)
        await #expect(throws: MeetingTranscriptProcessor.Failure.invalidInput) {
            try await processor.ingest(mic, samples: [.nan])
        }
    }

    @Test func denseEvidenceIsAlsoBoundedWhenTimestampsDoNotAdvance() async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        _ = try await processor.ingest(
            .init(source: .system, startSeconds: 0, endSeconds: 2, text: "Old reference"), samples: audio
        )
        let otherAudio = Self.speech(seed: 99)
        for index in 0..<100 {
            _ = try await processor.ingest(
                .init(source: .system, startSeconds: 0, endSeconds: 2, text: "Other result \(index)"), samples: otherAudio
            )
        }
        #expect(try await processor.ingest(
            .init(source: .microphone, startSeconds: 0.1, endSeconds: 2.1, text: "Old reference"), samples: audio
        ).isEmpty)
    }

    static func speech(seed: Int = 1, count: Int = 32_000) -> [Float] {
        var state = UInt64(seed)
        var filtered = 0.0
        return (0..<count).map { index in
            if index.isMultiple(of: 16) {
                state = state &* 6_364_136_223_846_793_005 &+ 1
                filtered = 0.45 * filtered + 0.55 * (Double(state >> 48) / 32_768 - 1)
            }
            let time = Double(index) / 16_000
            let envelope = 0.2 + 0.8 * pow(sin(time * 7.3), 2)
            return Float(filtered * envelope * 0.4)
        }
    }

    static func roomFiltered(_ audio: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: audio.count)
        for i in audio.indices {
            result[i] = 0.5 * audio[i]
            if i >= 18 { result[i] += 0.7 * audio[i - 18] }
            if i >= 51 { result[i] -= 0.4 * audio[i - 51] }
            if i >= 233 { result[i] += 0.3 * audio[i - 233] }
        }
        return result
    }

    @Test(arguments: [false, true])
    func scaledDelayedEchoIsSuppressedRegardlessOfArrivalOrder(microphoneFirst: Bool) async throws {
        let processor = MeetingTranscriptProcessor()
        let audio = Self.speech()
        let system = MeetingTranscriptSegment(source: .system, startSeconds: 0, endSeconds: 2, text: "O.K.")
        let microphone = MeetingTranscriptSegment(
            source: .microphone, startSeconds: 0.11, endSeconds: 2.11, text: "OK"
        )
        let microphoneAudio = audio.map { $0 * 0.35 }
        let first = microphoneFirst ? microphone : system
        let second = microphoneFirst ? system : microphone
        #expect(try await processor.ingest(first, samples: microphoneFirst ? microphoneAudio : audio).isEmpty)
        let duplicates = try await processor.ingest(second, samples: microphoneFirst ? audio : microphoneAudio)
        #expect(duplicates == [.init(microphoneID: microphone.id, systemIDs: [system.id])])
    }
}
