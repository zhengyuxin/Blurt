import Foundation
import Testing
@testable import BlurtCore

@Suite("Audio-reactive waveform geometry")
struct WaveformGeometryTests {
    @Test func boundedHistoryRetainsOnlyNormalizedRecentLevels() {
        var history = WaveformHistory()
        for value in [Double.nan, .infinity, -.infinity, -1, 2] { history.append(value) }
        #expect(history.samples.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(history.samples.last == 1)
        for _ in 0..<1000 { history.append(0.25) }
        #expect(history.samples.count == WaveformHistory.capacity)
        #expect(history.samples.allSatisfy { $0 == 0.25 })
        history.reset()
        #expect(history.samples.allSatisfy { $0 == 0 })
    }

    @Test func geometryIsBoundedAndSilentInputDoesNotInventAudio() {
        let silence = WaveformPresentation()
        var speech = WaveformHistory()
        for _ in 0..<WaveformHistory.capacity { speech.append(1) }
        let presentation = WaveformPresentation(history: speech)
        for time in [0, 1.5, -400, Double.nan, .infinity] {
            let quiet = silence.frame(at: time).columns
            let loud = presentation.frame(at: time).columns
            #expect(quiet.allSatisfy { $0.amplitude == 0 })
            #expect(loud.contains { $0.amplitude == 1 })
            for column in loud {
                #expect(column.x.isFinite && (0...1).contains(column.x))
                #expect(column.amplitude.isFinite && (0...1).contains(column.amplitude))
            }
        }
    }

    @Test func scrollingOnlyRunsWhileVisibleRecordingAndMotionIsAllowed() {
        for style in WaveformStyle.allCases {
            #expect(!style.shouldAnimate(recording: false, visible: true, reduceMotion: false))
            #expect(!style.shouldAnimate(recording: true, visible: false, reduceMotion: false))
            #expect(!style.shouldAnimate(recording: true, visible: true, reduceMotion: true))
            #expect(style.shouldAnimate(recording: true, visible: true, reduceMotion: false))
        }
    }

    @Test func silentStartupAndLowNoiseStayFlatWithoutAClock() {
        var presentation = WaveformPresentation()
        for (index, value) in [0.0, 0.01, 0.04, 0.02, 0.08, Double.nan].enumerated() {
            presentation.append(value, at: Double(index) / 10)
            #expect(!presentation.frame(at: Double(index) / 10 + 0.03).hasSignal)
            #expect(!presentation.hasSignal)
        }
    }

    @Test func intermediateFramesScrollContinuouslyWithoutMorphingAmplitude() throws {
        var presentation = WaveformPresentation()
        presentation.append(0.8, at: 1)
        var previousX = 1.0
        for index in 1...5 {
            let time = 1 + Double(index) / 30
            let peak = try #require(presentation.frame(at: time).columns.first { $0.amplitude == 0.8 })
            #expect(peak.x < previousX)
            #expect(abs(previousX - peak.x - 1.0 / 180) < 0.00001)
            previousX = peak.x
        }
    }

    @Test func longRecordingsKeepABoundedRecentWindow() {
        var presentation = WaveformPresentation()
        for index in 0..<2000 { presentation.append(0.5, at: Double(index) / 10) }
        let frame = presentation.frame(at: 200)
        #expect(frame.columns.count < 80 && frame.hasSignal)
        #expect(frame.columns.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.amplitude) })
        presentation.reset()
        #expect(!presentation.hasSignal && presentation.frame(at: 201) == .silence)
    }
}
