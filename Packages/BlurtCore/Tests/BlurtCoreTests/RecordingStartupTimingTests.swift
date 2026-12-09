import Foundation
import Testing
@testable import BlurtCore

@Suite("Actual recording startup timing")
struct RecordingStartupTimingTests {
    @Test func includesOriginalKeyEventAndDoesNotAdvanceAfterCapture() throws {
        let id = UUID()
        var timing = try RecordingStartupTiming(requestID: id, pressedAt: 10, requestedAt: 10.05)
        #expect(timing.totalMilliseconds == nil)
        #expect(try timing.complete(requestID: id, at: 10.682) == true)
        #expect(abs(try #require(timing.totalMilliseconds) - 682) < 0.001)
        #expect(abs(try #require(timing.activationMilliseconds) - 50) < 0.001)
        #expect(abs(try #require(timing.captureSetupMilliseconds) - 632) < 0.001)
        let complete = timing
        #expect(try timing.complete(requestID: id, at: 12) == false)
        #expect(timing == complete)
    }

    @Test func buttonStartDoesNotPretendToHaveAKeyboardDelayAndStaleResultsAreIgnored() throws {
        let id = UUID()
        var timing = try RecordingStartupTiming(requestID: id, pressedAt: nil, requestedAt: 20)
        #expect(try timing.complete(requestID: UUID(), at: 20.6) == false)
        #expect(timing.totalMilliseconds == nil)
        #expect(timing.activationMilliseconds == nil)
        #expect(try timing.complete(requestID: id, at: 20.6) == true)
        #expect(abs(try #require(timing.totalMilliseconds) - 600) < 0.001)
    }

    @Test func invalidClocksCannotProduceMisleadingNumbers() throws {
        for pressed in [Double.nan, .infinity, -1, 21] {
            #expect(throws: RecordingStartupTiming.TimingError.self) {
                try RecordingStartupTiming(requestID: UUID(), pressedAt: pressed, requestedAt: 20)
            }
        }
        for ready in [Double.nan, .infinity, 18.9, .greatestFiniteMagnitude] {
            let id = UUID()
            var timing = try RecordingStartupTiming(requestID: id, pressedAt: 19, requestedAt: 20)
            #expect(throws: RecordingStartupTiming.TimingError.self) {
                try timing.complete(requestID: id, at: ready)
            }
            #expect(timing.totalMilliseconds == nil)
        }
    }

    @Test func prewarmedMicrophoneMayBeReadyBeforeTheRequestButNotBeforeTheKey() throws {
        let id = UUID()
        var timing = try RecordingStartupTiming(requestID: id, pressedAt: 30, requestedAt: 30.1)
        #expect(try timing.complete(requestID: id, at: 30.08) == true)
        #expect(abs(try #require(timing.totalMilliseconds) - 80) < 0.001)
        #expect(timing.captureSetupMilliseconds == 0)
    }
}
