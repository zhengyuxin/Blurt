import CoreMedia
import Testing
@testable import BlurtSpeech

@Suite("Speech transcript ranges")
struct SpeechTranscriptAccumulatorTests {
    @Test func revisesVolatileDurationThenFinalizesWithoutDuplication() throws {
        var transcript = SpeechTranscriptAccumulator()
        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText.isEmpty)
        #expect(!transcript.hasVolatileSegments)

        #expect(try transcript.collect(text: "Hel", range: range(0, 1), isFinal: false) == .accepted)
        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText == "Hel")
        #expect(transcript.hasVolatileSegments)

        #expect(try transcript.collect(text: "Hello ", range: range(0, 2), isFinal: false) == .accepted)
        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText == "Hello ")

        #expect(try transcript.collect(text: "Hello, world!", range: range(0, 3), isFinal: true) == .accepted)
        #expect(transcript.finalText == "Hello, world!")
        #expect(transcript.previewText == transcript.finalText)
        #expect(!transcript.hasVolatileSegments)
    }

    @Test func exactFinalRangeUpdatePreservesAllText() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "old", range: range(0, 1), isFinal: true)
        try transcript.collect(text: "world!\t", range: range(1, 1), isFinal: true)

        #expect(try transcript.collect(text: "  Hello, \n", range: range(0, 1), isFinal: true) == .accepted)
        #expect(transcript.finalText == "  Hello, \nworld!\t")
        #expect(transcript.previewText == transcript.finalText)
        #expect(!transcript.hasVolatileSegments)
    }

    @Test func equivalentTimescalesIdentifyTheSameFinalRange() throws {
        var transcript = SpeechTranscriptAccumulator()
        let original = CMTimeRange(
            start: CMTime(value: 1, timescale: 3), duration: CMTime(value: 1, timescale: 3)
        )
        let equivalent = CMTimeRange(
            start: CMTime(value: 2, timescale: 6), duration: CMTime(value: 2, timescale: 6)
        )
        try transcript.collect(text: "old", range: original, isFinal: true)
        try transcript.collect(text: "replacement", range: equivalent, isFinal: true)

        #expect(transcript.finalText == "replacement")
        #expect(transcript.previewText == "replacement")
    }

    @Test func sortsDisjointFinalAndVolatilePiecesByStart() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: " world!", range: range(4, 1), isFinal: false)
        try transcript.collect(text: "llo,", range: range(2, 2), isFinal: true)
        try transcript.collect(text: "He", range: range(0, 1), isFinal: false)

        #expect(transcript.finalText == "llo,")
        #expect(transcript.previewText == "Hello, world!")
        try transcript.collect(text: " world!", range: range(4, 1), isFinal: true)
        #expect(transcript.finalText == "llo, world!")
        #expect(transcript.previewText == "Hello, world!")
        try transcript.collect(text: "He", range: range(0, 1), isFinal: true)
        #expect(transcript.finalText == "Hello, world!")
        #expect(transcript.previewText == transcript.finalText)
        #expect(!transcript.hasVolatileSegments)
    }

    @Test func volatileOnlyStreamNeverBecomesFinalText() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "only ", range: range(0, 1), isFinal: false)
        try transcript.collect(text: "a draft", range: range(1, 1), isFinal: false)

        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText == "only a draft")
        #expect(transcript.hasVolatileSegments)
    }

    @Test func lateVolatileCannotOverwriteFinalButDisjointDraftIsAllowed() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "Confirmed", range: range(0, 2), isFinal: true)

        #expect(try transcript.collect(text: "stale", range: range(0, 3), isFinal: false) == .ignoredStaleVolatile)
        #expect(transcript.finalText == "Confirmed")
        #expect(transcript.previewText == "Confirmed")
        #expect(!transcript.hasVolatileSegments)

        #expect(try transcript.collect(text: " next", range: range(2, 1), isFinal: false) == .accepted)
        #expect(transcript.finalText == "Confirmed")
        #expect(transcript.previewText == "Confirmed next")
        #expect(transcript.hasVolatileSegments)
    }

    @Test func partiallyOverlappingVolatileDoesNotClearAnExistingDraft() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "Final", range: range(0, 2), isFinal: true)
        try transcript.collect(text: " draft", range: range(2, 2), isFinal: false)

        for staleRange in [range(-1, 2), range(1, 2), range(-1, 5), range(1, 0)] {
            #expect(try transcript.collect(text: "stale", range: staleRange, isFinal: false) == .ignoredStaleVolatile)
            #expect(transcript.finalText == "Final")
            #expect(transcript.previewText == "Final draft")
            #expect(transcript.hasVolatileSegments)
        }
        #expect(try transcript.collect(text: "", range: range(1, 2), isFinal: false) == .ignoredStaleVolatile)
        #expect(transcript.previewText == "Final draft")
    }

    @Test func differentOverlappingFinalRangesFailWithoutMutatingEitherSet() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "Final", range: range(0, 2), isFinal: true)
        try transcript.collect(text: " draft", range: range(2, 2), isFinal: false)

        for conflictingRange in [
            range(-1, 2), range(1, 2), range(-1, 5), range(0, 1), range(0, 3),
            range(0, 0), range(1, 0)
        ] {
            #expect(throws: SpeechFailure.inconsistentResults) {
                try transcript.collect(text: "conflict", range: conflictingRange, isFinal: true)
            }
            #expect(transcript.finalText == "Final")
            #expect(transcript.previewText == "Final draft")
            #expect(transcript.hasVolatileSegments)
        }
    }

    @Test(arguments: [false, true])
    func aReplacementRetiresEveryOverlappingVolatileRange(isFinal: Bool) throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "old beginning", range: range(0, 2), isFinal: false)
        try transcript.collect(text: "old ending", range: range(2, 2), isFinal: false)
        try transcript.collect(text: " tail", range: range(5, 1), isFinal: false)

        #expect(try transcript.collect(text: "new", range: range(1, 3), isFinal: isFinal) == .accepted)
        #expect(transcript.finalText == (isFinal ? "new" : ""))
        #expect(transcript.previewText == "new tail")
        #expect(transcript.hasVolatileSegments)
    }

    @Test func emptyVolatileClearsOnlyItsOverlappingHypotheses() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "Saved", range: range(0, 1), isFinal: true)
        try transcript.collect(text: " draft", range: range(1, 2), isFinal: false)
        try transcript.collect(text: " tail", range: range(4, 1), isFinal: false)

        try transcript.collect(text: "", range: range(1, 3), isFinal: false)
        #expect(transcript.finalText == "Saved")
        #expect(transcript.previewText == "Saved tail")
        #expect(transcript.hasVolatileSegments)
        try transcript.collect(text: "", range: range(4, 0), isFinal: false)
        #expect(transcript.previewText == "Saved")
        #expect(!transcript.hasVolatileSegments)
        try transcript.collect(text: "", range: range(10, 1), isFinal: false)
        #expect(!transcript.hasVolatileSegments)
    }

    @Test func emptyFinalRetiresVolatileAndStillRejectsStaleHypotheses() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "pending", range: range(0, 3), isFinal: false)

        try transcript.collect(text: "", range: range(0, 2), isFinal: true)
        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText.isEmpty)
        #expect(!transcript.hasVolatileSegments)
        #expect(try transcript.collect(text: "stale", range: range(1, 1), isFinal: false) == .ignoredStaleVolatile)
        #expect(transcript.previewText.isEmpty)
        #expect(!transcript.hasVolatileSegments)
        try transcript.collect(text: "new draft", range: range(2, 1), isFinal: false)
        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText == "new draft")
        #expect(transcript.hasVolatileSegments)
    }

    @Test func whitespaceOnlyVolatileIsNotAnEmptyClear() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "word", range: range(0, 1), isFinal: false)
        try transcript.collect(text: " \n\t", range: range(0, 1), isFinal: false)

        #expect(transcript.finalText.isEmpty)
        #expect(transcript.previewText == " \n\t")
        #expect(transcript.hasVolatileSegments)
    }

    @Test func zeroDurationHypothesesReplaceAtTheSameStart() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "one", range: range(0, 0), isFinal: false)
        try transcript.collect(text: "two", range: range(0, 0), isFinal: false)
        #expect(transcript.previewText == "two")
        try transcript.collect(text: "three", range: range(0, 1), isFinal: false)
        #expect(transcript.previewText == "three")
        try transcript.collect(text: "four", range: range(0, 0), isFinal: false)
        #expect(transcript.previewText == "four")
        #expect(transcript.finalText.isEmpty)

        try transcript.collect(text: "final", range: range(0, 0), isFinal: true)
        #expect(transcript.finalText == "final")
        #expect(transcript.previewText == "final")
        #expect(!transcript.hasVolatileSegments)
        #expect(try transcript.collect(text: "stale", range: range(0, 1), isFinal: false) == .ignoredStaleVolatile)
        try transcript.collect(text: "corrected", range: range(0, 0), isFinal: true)
        #expect(transcript.finalText == "corrected")
        #expect(transcript.previewText == "corrected")
        #expect(!transcript.hasVolatileSegments)
    }

    @Test func aDifferentFinalRangeCannotReplaceAConfirmedZeroDurationRange() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "confirmed", range: range(0, 0), isFinal: true)

        #expect(throws: SpeechFailure.inconsistentResults) {
            try transcript.collect(text: "different", range: range(0, 1), isFinal: true)
        }
        #expect(transcript.finalText == "confirmed")
    }

    @Test func sortsLargeAdjacentTimestampsWithoutFloatingPointConversion() throws {
        var transcript = SpeechTranscriptAccumulator()
        let start = Int64.max - 8
        try transcript.collect(text: " second", range: range(start + 2, 2), isFinal: true)
        try transcript.collect(text: "first", range: range(start, 2), isFinal: true)

        #expect(transcript.finalText == "first second")
        #expect(transcript.previewText == "first second")
    }

    @Test func acceptsNegativeStartsAndZeroDurationAtAnAdjacentBoundary() throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "point", range: range(0, 0), isFinal: true)
        try transcript.collect(text: "before ", range: range(-2, 2), isFinal: true)
        try transcript.collect(text: " after", range: range(1, 1), isFinal: false)

        #expect(transcript.finalText == "before point")
        #expect(transcript.previewText == "before point after")
        #expect(transcript.hasVolatileSegments)
    }

    @Test(arguments: [false, true])
    func invalidRangesFailWithoutMutatingEitherSet(isFinal: Bool) throws {
        var transcript = SpeechTranscriptAccumulator()
        try transcript.collect(text: "Final", range: range(0, 1), isFinal: true)
        try transcript.collect(text: " draft", range: range(1, 1), isFinal: false)
        let nonnumericTimes: [CMTime] = [
            .invalid, .indefinite, .positiveInfinity, .negativeInfinity,
            CMTime(value: 1, timescale: 0)
        ]
        let invalidRanges: [CMTimeRange] = [
            .invalid, range(0, -1), range(Int64.max, 1), range(Int64.max, Int64.max)
        ] + nonnumericTimes.map {
            CMTimeRange(start: $0, duration: CMTime(value: 1, timescale: 1))
        } + nonnumericTimes.map {
            CMTimeRange(start: .zero, duration: $0)
        }

        for invalidRange in invalidRanges {
            #expect(throws: SpeechFailure.inconsistentResults) {
                try transcript.collect(text: "invalid", range: invalidRange, isFinal: isFinal)
            }
            #expect(transcript.finalText == "Final")
            #expect(transcript.previewText == "Final draft")
            #expect(transcript.hasVolatileSegments)
        }
    }

    private func range(_ start: Int64, _ duration: Int64) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(value: start, timescale: 1),
            duration: CMTime(value: duration, timescale: 1)
        )
    }
}
