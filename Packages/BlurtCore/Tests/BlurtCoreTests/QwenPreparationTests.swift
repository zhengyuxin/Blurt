import Foundation
import Testing
@testable import BlurtCore

@Suite("Qwen preparation ordering")
@MainActor
struct QwenPreparationTests {
    @Test func preparationAlwaysReleasesThePreviousModelFirst() async throws {
        var events: [String] = []
        let result = try await ModelPreparation.run(
            release: { events.append("release") },
            prepare: { events.append("prepare"); return "installed" }
        )
        #expect(result == "installed")
        #expect(events == ["release", "prepare"])
    }

    @Test func releaseFailureDoesNotBeginPreparingAnotherModel() async {
        var prepared = false
        await #expect(throws: QwenRecognitionError.invalidConfiguration) {
            try await ModelPreparation.run(
                release: { throw QwenRecognitionError.invalidConfiguration },
                prepare: { prepared = true; return "installed" }
            )
        }
        #expect(!prepared)
    }

    @Test func captureFailureWinsOverSecondaryPreloadCancellation() async {
        let started = AsyncStream<Void>.makeStream()
        let failures = FailureLog()
        do {
            _ = try await QwenCapturePreparation.collect(
                prepare: {
                    started.continuation.yield()
                    try await Task.sleep(for: .seconds(30))
                },
                capture: {
                    var iterator = started.stream.makeAsyncIterator()
                    _ = await iterator.next()
                    throw QwenRecognitionError.audioTooShort
                },
                onFailure: { failures.record($0) }
            )
            Issue.record("Capture failure must be propagated.")
        } catch {
            failures.record(error)
        }
        started.continuation.finish()
        #expect(failures.values.first == "capture")
    }
}

@MainActor
private final class FailureLog {
    var values: [String] = []
    func record(_ error: any Error) {
        if error is CancellationError {
            values.append("cancelled")
        } else if error as? QwenRecognitionError == .audioTooShort {
            values.append("capture")
        } else {
            values.append("other")
        }
    }
}
