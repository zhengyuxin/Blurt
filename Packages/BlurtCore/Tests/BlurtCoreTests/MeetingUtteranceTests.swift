import Foundation
import Testing
@testable import BlurtCore

@Suite("Pause-based meeting utterances")
struct MeetingUtteranceTests {
    @Test(arguments: [120_000, 126_400, 128_000])
    func pauseBeforeAcrossOrAfterCapacityStillClosesTheUtterance(speechCount: Int) throws {
        var chunker = MeetingAudioChunker(source: .system)
        var chunks = try chunker.append([Float](repeating: 0.1, count: speechCount), at: 0)
        chunks += try chunker.append([Float](repeating: 0, count: 6_400), at: Double(speechCount) / 16_000)
        let last = try #require(chunks.last)
        #expect(last.boundary == .pause)
        #expect(Set(chunks.map(\.utteranceID)).count == 1)
        let next = try chunker.append(
            [Float](repeating: 0.2, count: 9_600) + [Float](repeating: 0, count: 6_400),
            at: Double(speechCount + 6_400) / 16_000
        )
        #expect(next.first?.utteranceID != last.utteranceID)
        #expect(chunks.flatMap(\.samples).count == speechCount + 6_400)
    }

    @Test func pauseInsideOneCallbackIsNotHiddenByTheNextSentence() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let sentence = [Float](repeating: 0.1, count: 9_600) + [Float](repeating: 0, count: 6_400)
        let chunks = try chunker.append(sentence + sentence, at: 0)
        #expect(chunks.count == 2)
        #expect(chunks.allSatisfy { $0.boundary == .pause })
        #expect(Set(chunks.map(\.utteranceID)).count == 2)
        #expect(chunks.flatMap(\.samples) == sentence + sentence)
    }

    @Test func eightSecondBatchDoesNotEndAnUninterruptedUtterance() throws {
        var chunker = MeetingAudioChunker(source: .system)
        let speech = [Float](repeating: 0.1, count: 128_000)
        let first = try #require(chunker.append(speech, at: 0).first)
        let second = try #require(chunker.append(speech, at: 8).first)
        #expect(first.utteranceID == second.utteranceID)
        #expect(first.boundary == .capacity && second.boundary == .capacity)
        #expect(first.samples + second.samples == speech + speech)
    }
}
