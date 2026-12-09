import Foundation
import Testing
@testable import BlurtCore

@Suite("Waveform time axis")
struct WaveformTimelineTests {
    private func columns(_ presentation: WaveformPresentation, at time: Double) -> [WaveformColumn] {
        presentation.frame(at: time).columns
    }

    @Test func silenceDoesNotEraseEarlierSpeech() {
        var presentation = WaveformPresentation()
        presentation.append(0.75, at: 1)
        presentation.append(0, at: 1.1)
        #expect(columns(presentation, at: 1.5).contains { abs($0.amplitude - 0.75) < 0.00001 })
    }

    @Test func capturedPeakMovesLeftByElapsedTimeWithoutChangingHeight() throws {
        var presentation = WaveformPresentation()
        presentation.append(0.75, at: 1)
        let first = try #require(columns(presentation, at: 1.5).max { $0.amplitude < $1.amplitude })
        let later = try #require(columns(presentation, at: 2.5).max { $0.amplitude < $1.amplitude })
        #expect(abs(first.amplitude - later.amplitude) < 0.00001)
        #expect(abs(first.x - later.x - 1.0 / 6) < 0.00001)
    }

    @Test func irregularReadingsUseElapsedTimeRatherThanArrayIndices() {
        var presentation = WaveformPresentation()
        presentation.append(0.4, at: 1)
        presentation.append(0.8, at: 1.2)
        presentation.append(0.6, at: 2.3)
        let frame = columns(presentation, at: 3)
        for (time, level) in [(1.0, 0.4), (1.2, 0.8), (2.3, 0.6)] {
            #expect(frame.contains { abs($0.x - (1 - (3 - time) / 6)) < 0.00001 && $0.amplitude == level })
        }
        #expect(frame.contains { $0.amplitude == 0 && $0.x > 0.75 && $0.x < 0.88 })
    }

    @Test func firstSoundAppearsOnlyAtTheRightAndHasNoCenterTaper() {
        var presentation = WaveformPresentation()
        presentation.append(0.7, at: 1)
        let active = columns(presentation, at: 1).filter { $0.amplitude > 0 }
        #expect(!active.isEmpty)
        #expect(active.allSatisfy { $0.x == 1 && $0.amplitude == 0.7 })
        presentation.append(0, at: 1.1)
        #expect(columns(presentation, at: 4).contains { $0.amplitude == 0.7 && $0.x == 0.5 })
    }

    @Test func staleUpdatesCannotRewriteCapturedValuesAndHistoryExpires() {
        var presentation = WaveformPresentation()
        presentation.append(0.8, at: 1)
        let captured = presentation.frame(at: 1)
        presentation.append(0.2, at: 0.9)
        presentation.append(0.4, at: 1)
        #expect(presentation.frame(at: 1) == captured)
        presentation.append(0, at: 1.1)
        #expect(!presentation.frame(at: 7.2).hasSignal)
        presentation.reset()
        #expect(presentation.frame(at: 8) == .silence)
    }

    @Test func nearGapThresholdNeverReversesTheTimeAxis() {
        var presentation = WaveformPresentation()
        presentation.append(0.5, at: 1)
        presentation.append(0.8, at: 1.26)
        let frame = columns(presentation, at: 1.3)
        #expect(zip(frame, frame.dropFirst()).allSatisfy { $0.x <= $1.x })
    }
}
