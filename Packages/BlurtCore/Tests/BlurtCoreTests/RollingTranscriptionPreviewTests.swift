import Foundation
import Testing
@testable import BlurtCore

@Suite("Bounded rolling transcript preview")
struct RollingTranscriptionPreviewTests {
    @Test func preparationGatesInferenceWithoutLosingTheLatestAudio() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        await preview.offer([1, 2])
        await preview.offer([1, 2, 3, 4])
        #expect(await engine.calls.isEmpty)
        await preview.enable()
        var starts = engine.starts.makeAsyncIterator()
        #expect(await starts.next() == 4)
        await engine.succeed(4, text: "complete prefix")
        var updates = events.stream.makeAsyncIterator()
        #expect(await updates.next() == .draft("complete prefix"))
        await preview.finish()
    }

    @Test func slowInferenceKeepsOneFlightAndOnlyTheNewestPendingSnapshot() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        var starts = engine.starts.makeAsyncIterator()
        var updates = events.stream.makeAsyncIterator()
        await preview.enable()
        await preview.offer([1, 2])
        #expect(await starts.next() == 2)
        await preview.offer([1, 2, 3])
        await preview.offer([1, 2, 3, 4])
        await preview.offer([1, 2, 3, 4, 5])
        #expect(await engine.calls == [2])
        await engine.succeed(2, text: "earlier")
        #expect(await updates.next() == .draft("earlier"))
        #expect(await starts.next() == 5)
        #expect(await engine.maximumConcurrent == 1)
        await engine.succeed(5, text: "revised full prefix")
        #expect(await updates.next() == .draft("revised full prefix"))
        await preview.finish()
        #expect(await engine.calls == [2, 5])
    }

    @Test func anEmptyHypothesisClearsRatherThanAppendsToTheDraft() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        var starts = engine.starts.makeAsyncIterator()
        var updates = events.stream.makeAsyncIterator()
        await preview.enable()
        await preview.offer([1])
        #expect(await starts.next() == 1)
        await engine.succeed(1, text: "candidate")
        #expect(await updates.next() == .draft("candidate"))
        await preview.offer([1, 2])
        #expect(await starts.next() == 2)
        await engine.succeed(2, text: nil)
        #expect(await updates.next() == .draft(nil))
        await preview.finish()
    }

    @Test func finishCancelsInferenceAndDiscardsItsLateResultAndQueuedAudio() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        var starts = engine.starts.makeAsyncIterator()
        var cancellations = engine.cancellations.makeAsyncIterator()
        await preview.enable()
        await preview.offer([1])
        #expect(await starts.next() == 1)
        await preview.offer([1, 2])
        let finished = Task { await preview.finish() }
        #expect(await cancellations.next() == 1)
        await engine.succeed(1, text: "must not arrive")
        await finished.value
        await preview.offer([1, 2, 3])
        await preview.enable()
        await preview.finish()
        #expect(await events.values.isEmpty)
        #expect(await engine.calls == [1])
    }

    @Test func aPreviewFailureIsReportedOnceWithoutAutomaticRetry() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        var starts = engine.starts.makeAsyncIterator()
        var updates = events.stream.makeAsyncIterator()
        await preview.enable()
        await preview.offer([1])
        #expect(await starts.next() == 1)
        await engine.fail(1)
        #expect(await updates.next() == .failure)
        await preview.offer([1, 2])
        await preview.enable()
        await preview.finish()
        #expect(await engine.calls == [1])
        #expect(await events.values == [.failure])
    }

    @Test func duplicateAndOlderSnapshotsCannotRegressThePreview() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let preview = makePreview(engine, events)
        var starts = engine.starts.makeAsyncIterator()
        var updates = events.stream.makeAsyncIterator()
        await preview.enable()
        await preview.offer([1, 2])
        #expect(await starts.next() == 2)
        await preview.offer([1])
        await preview.offer([1, 2])
        await engine.succeed(2, text: "current")
        #expect(await updates.next() == .draft("current"))
        await preview.finish()
        #expect(await engine.calls == [2])
    }

    @Test func longAudioFreezesTheOlderPartAndOnlyDecodesTheRecentTail() async {
        let engine = ControlledPreviewEngine()
        let events = PreviewEvents()
        let window = RollingPreviewWindow(
            maximumSamples: 10, minimumCommitSamples: 4, tailGuardSamples: 2, frameSamples: 2
        )
        let preview = makePreview(engine, events, window: window)
        var starts = engine.starts.makeAsyncIterator()
        var updates = events.stream.makeAsyncIterator()
        await preview.enable()
        // The quiet frame at indices 4..<6 is the cut; the older 5 samples are decoded once.
        var audio = [Float](repeating: 1, count: 14)
        audio[4] = 0
        audio[5] = 0
        await preview.offer(audio)
        #expect(await starts.next() == 5)
        await engine.succeed(5, text: "你好")
        #expect(await starts.next() == 9)
        await engine.succeed(9, text: "世界")
        #expect(await updates.next() == .draft("你好世界"))
        // Later previews decode only the samples after the frozen boundary.
        await preview.offer(audio + [1])
        #expect(await starts.next() == 10)
        await engine.succeed(10, text: nil)
        #expect(await updates.next() == .draft("你好"))
        await preview.finish()
        #expect(await engine.calls == [5, 9, 10])
    }

    @Test func shortAudioStillDecodesTheWholePrefix() {
        let window = RollingPreviewWindow.qwen
        let audio = [Float](repeating: 0.5, count: window.maximumSamples)
        #expect(window.boundary(in: audio, from: 0) == nil)
    }

    @Test func boundaryFallsInTheQuietestFrameOfTheAllowedRange() {
        let window = RollingPreviewWindow(
            maximumSamples: 20, minimumCommitSamples: 6, tailGuardSamples: 4, frameSamples: 2
        )
        var audio = [Float](repeating: 0.8, count: 30)
        audio[2] = 0; audio[3] = 0     // too early: before the minimum commit length
        audio[26] = 0; audio[27] = 0   // too late: inside the tail guard
        audio[12] = 0.1; audio[13] = -0.1
        #expect(window.boundary(in: audio, from: 0) == 13)
        #expect(window.boundary(in: audio, from: 11) == nil)
    }

    @Test func frozenAndTailTextJoinWithoutBreakingChineseOrEnglish() {
        #expect(RollingTranscriptionPreview.join("你好，", "世界") == "你好，世界")
        #expect(RollingTranscriptionPreview.join("Deploy the", "service now") == "Deploy the service now")
        #expect(RollingTranscriptionPreview.join("Done.", "Next") == "Done. Next")
        #expect(RollingTranscriptionPreview.join("使用", "Kubernetes") == "使用Kubernetes")
        #expect(RollingTranscriptionPreview.join("wait", ", then") == "wait, then")
        #expect(RollingTranscriptionPreview.join("  ", "tail ") == "tail")
        #expect(RollingTranscriptionPreview.join("", "") == "")
    }

    private func makePreview(
        _ engine: ControlledPreviewEngine, _ events: PreviewEvents, window: RollingPreviewWindow = .qwen
    ) -> RollingTranscriptionPreview {
        RollingTranscriptionPreview(
            window: window,
            transcribe: { try await engine.transcribe($0) },
            onDraft: { await events.add(.draft($0)) },
            onFailure: { _ in await events.add(.failure) }
        )
    }
}

private actor ControlledPreviewEngine {
    nonisolated let starts: AsyncStream<Int>
    nonisolated let cancellations: AsyncStream<Int>
    private let started: AsyncStream<Int>.Continuation
    private let cancelled: AsyncStream<Int>.Continuation
    private var pending: [Int: CheckedContinuation<String?, Error>] = [:]
    private(set) var calls: [Int] = []
    private var concurrent = 0
    private(set) var maximumConcurrent = 0

    init() {
        (starts, started) = AsyncStream.makeStream()
        (cancellations, cancelled) = AsyncStream.makeStream()
    }

    func transcribe(_ samples: [Float]) async throws -> String? {
        let count = samples.count
        calls.append(count)
        concurrent += 1
        maximumConcurrent = max(maximumConcurrent, concurrent)
        defer { concurrent -= 1 }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[count] = continuation
                started.yield(count)
            }
        } onCancel: {
            self.cancelled.yield(count)
        }
    }

    func succeed(_ count: Int, text: String?) {
        pending.removeValue(forKey: count)?.resume(returning: text)
    }

    func fail(_ count: Int) {
        pending.removeValue(forKey: count)?.resume(throwing: FixtureError.failed)
    }

    private enum FixtureError: Error { case failed }
}

private actor PreviewEvents {
    enum Event: Equatable, Sendable {
        case draft(String?)
        case failure
    }

    nonisolated let stream: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private(set) var values: [Event] = []

    init() { (stream, continuation) = AsyncStream.makeStream() }

    func add(_ event: Event) {
        values.append(event)
        continuation.yield(event)
    }
}
