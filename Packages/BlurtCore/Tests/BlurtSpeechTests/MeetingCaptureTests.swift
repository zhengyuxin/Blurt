import AVFoundation
import BlurtCore
import Foundation
import Testing
@testable import BlurtSpeech

private nonisolated final class MeetingInputFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var context: AudioDeviceContext?
    private var stops = 0
    func attach(_ context: AudioDeviceContext) { lock.withLock { self.context = context } }
    func stopped() { lock.withLock { stops += 1 } }
    var stopCount: Int { lock.withLock { stops } }
    func emit(seconds: Int = 1) throws {
        for _ in 0..<seconds { try emit(samples: [Float](repeating: 0.25, count: 16_000)) }
    }
    func emit(samples: [Float]) throws {
        guard let input = lock.withLock({ context?.input }),
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let target = buffer.floatChannelData?[0] else {
            throw SpeechFailure.invalidAudio
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        target.update(from: samples, count: samples.count)
        input.append(buffer)
    }
}

private nonisolated final class MeetingDeviceFixture: AudioCaptureDevice {
    let fixture: MeetingInputFixture
    private(set) var isRunning = false
    init(context: AudioDeviceContext, fixture: MeetingInputFixture) {
        self.fixture = fixture
        fixture.attach(context)
    }
    func start(isCancelled: @Sendable () -> Bool) throws {
        guard !isCancelled() else { throw CancellationError() }
        isRunning = true
        try fixture.emit()
    }
    func stop() { isRunning = false; fixture.stopped() }
}

@MainActor
private final class MeetingRecognitionGate {
    private(set) var started = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func transcribe(_ chunk: MeetingAudioChunk) async -> String {
        if !started {
            started = true
            if !released { await withCheckedContinuation { continuation = $0 } }
        }
        return "\(chunk.samples.count)"
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite("Continuous dual source capture")
@MainActor
struct MeetingCaptureTests {
    /// Shared CI runners can stall the process for seconds; real-time deadlines in these
    /// tests only bound a failure, so they are generous.
    static let slowRunnerTimeout: TimeInterval = 30

    @Test(arguments: [false, true])
    func echoDecisionsFollowSavedOriginalsAndPersistenceFailureStopsCapture(failDecisionSave: Bool) async throws {
        let system = MeetingInputFixture()
        let microphone = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: microphone) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var originals: [MeetingTranscriptSegment] = []
        var decisions: [MeetingEchoDuplicate] = []
        var finished = false
        var issue: String?
        try service.start(
            processTranscript: true, transcribe: { _ in "Confirm this result." },
            onEvent: {
                if case .sourceReady(let source) = $0 { ready.insert(source) }
                if case .finished(let value) = $0 { finished = true; issue = value }
            },
            onSegment: { originals.append($0) },
            onDuplicates: { duplicates in
                for duplicate in duplicates {
                    #expect(originals.contains { $0.id == duplicate.microphoneID })
                    #expect(duplicate.systemIDs.allSatisfy { id in originals.contains { $0.id == id } })
                }
                decisions += duplicates
                if failDecisionSave { throw CocoaError(.fileWriteOutOfSpace) }
            }
        )
        do {
            try await wait { ready.count == 2 }
            var seed: UInt64 = 7
            var sample: Float = 0
            let speech: [Float] = (0..<16_000).map { index in
                if index.isMultiple(of: 16) {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1
                    sample = Float(Double(seed >> 48) / 32_768 - 1) * 0.3
                }
                return sample
            }
            let audio = speech + [Float](repeating: 0, count: 6_400)
            try system.emit(samples: audio)
            try microphone.emit(samples: audio.map { $0 * 0.4 })
            try await wait { !decisions.isEmpty || finished }
            #expect(decisions.count == 1)
            #expect(originals.count == 2)
            #expect(originals.allSatisfy { $0.utteranceID != nil && $0.boundary == .pause })
            if !failDecisionSave { service.stop() }
            try await wait { finished }
            #expect((issue != nil) == failDecisionSave)
            #expect(system.stopCount == 1 && microphone.stopCount == 1)
        } catch {
            service.stop()
            throw error
        }
    }

    @Test(arguments: [false, true])
    func optionalArchiveWritesBothSourcesAndWriteFailureStopsCapture(failsWriting: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtCaptureArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        let archive = MeetingAudioArchive(files: files, sessionID: id)
        try await archive.prepare()
        if failsWriting {
            try FileManager.default.createDirectory(
                at: files.url(sessionID: id, filename: "microphone.caf"), withIntermediateDirectories: false
            )
        }
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var finished = false
        var issue: String?
        try service.start(
            archive: archive, transcribe: { _ in "Saved text." },
            onEvent: {
                if case .sourceReady(let source) = $0 { ready.insert(source) }
                if case .finished(let value) = $0 { issue = value; finished = true }
            },
            onSegment: { _ in }
        )
        do {
            try await wait { ready.count == 2 }
            try system.emit(seconds: 2)
            try mic.emit(seconds: 2)
            if !failsWriting { service.stop() }
            try await wait { finished }
            #expect((issue != nil) == failsWriting)
            #expect(system.stopCount == 1 && mic.stopCount == 1)
            if !failsWriting {
                let tracks = try await archive.finish()
                #expect(tracks.count == 2)
                #expect(tracks.allSatisfy { abs($0.duration - 2) < 0.1 })
            }
        } catch {
            service.stop()
            throw error
        }
    }

    @Test func sentenceReachesTranscriptDuringCaptureAfterQuietPause() async throws {
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var segments: [MeetingTranscriptSegment] = []
        var finished = false
        try service.start(
            transcribe: { chunk in
                #expect(chunk.source == .microphone)
                return "Finished short sentence."
            },
            onEvent: {
                if case .sourceReady(let source) = $0 { ready.insert(source) }
                if case .finished(let issue) = $0 { #expect(issue == nil); finished = true }
            },
            onSegment: { segments.append($0) }
        )
        do {
            try await wait { ready.count == 2 }
            try mic.emit(samples: [Float](repeating: 0.05, count: 9_600))
            var pause = [Float](repeating: 0.001, count: 6_400)
            for index in stride(from: 0, to: pause.count, by: 160) { pause[index] = 0.01 }
            try mic.emit(samples: pause)
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while segments.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(segments.map(\.text) == ["Finished short sentence."],
                    "Speech plus a 400ms quiet pause must reach the transcript without more audio or Stop.")
            #expect(service.isBusy && !finished)
            #expect(system.stopCount == 0 && mic.stopCount == 0)
            service.stop()
            try await wait { finished }
        } catch {
            service.stop()
            throw error
        }
    }

    @Test(arguments: [false, true])
    func emptyDecodedSegmentDoesNotStopEitherSourceOrPreventSpeechResuming(decodedEmpty: Bool) async throws {
        actor Recognition {
            var microphoneChunks = 0
            func transcribe(_ chunk: MeetingAudioChunk, decodedEmpty: Bool) throws -> String? {
                guard chunk.source == .microphone else { return "System speech." }
                microphoneChunks += 1
                if microphoneChunks == 1 { return "Speech before the pause." }
                if microphoneChunks <= 4 {
                    if decodedEmpty { throw QwenTranscriptionFailure(reason: .emptyTranscript) }
                    return nil
                }
                return "Speech after the pause."
            }
        }
        let recognition = Recognition()
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var segments: [MeetingTranscriptSegment] = []
        var finished = false
        var issue: String?
        try service.start(
            transcribe: { try await recognition.transcribe($0, decodedEmpty: decodedEmpty) },
            onEvent: { event in
                switch event {
                case .sourceReady(let source): ready.insert(source)
                case .finished(let value): issue = value; finished = true
                case .level, .stopping: break
                }
            },
            onSegment: { segments.append($0) }
        )
        do {
            try await wait { ready.count == 2 }
            try mic.emit(seconds: 40)
            try system.emit(seconds: 8)
            try await wait { finished || segments.contains { $0.text == "Speech after the pause." } }
            #expect(!finished, "A completed empty segment must not end the session.")
            #expect(service.isBusy)
            #expect(system.stopCount == 0 && mic.stopCount == 0)
            service.stop()
            try await wait { finished }
            #expect(issue == nil)
            #expect(segments.contains { $0.source == .microphone && $0.text == "Speech before the pause." })
            #expect(segments.contains { $0.source == .microphone && $0.text == "Speech after the pause." })
            #expect(segments.contains { $0.source == .system && $0.text == "System speech." })
            #expect(segments.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            #expect(system.stopCount == 1 && mic.stopCount == 1)
        } catch {
            service.stop()
            throw error
        }
    }

    @Test(arguments: [
        QwenTranscriptionFailure(reason: .incompleteGeneration),
        QwenTranscriptionFailure(reason: .generationLimit, draft: "Unfinished words."),
        QwenTranscriptionFailure(reason: .speechDetectionUnavailable),
        QwenTranscriptionFailure(reason: .invalidAudio),
        QwenTranscriptionFailure(reason: .emptyTranscript, draft: "Unexpected partial text.")
    ])
    func genuineRecognitionFailuresStillStopBothDevices(failure: QwenTranscriptionFailure) async throws {
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var finished = false
        var issue: String?
        try service.start(
            transcribe: { _ in throw failure },
            onEvent: { event in
                switch event {
                case .sourceReady(let source): ready.insert(source)
                case .finished(let value): issue = value; finished = true
                case .level, .stopping: break
                }
            },
            onSegment: { _ in Issue.record("A failed decode must never save an unfinished transcript.") }
        )
        do {
            try await wait { ready.count == 2 }
            try mic.emit(seconds: 8)
            try await wait { finished }
            #expect(issue == failure.localizedDescription)
            #expect(!service.isBusy)
            #expect(system.stopCount == 1 && mic.stopCount == 1)
        } catch {
            service.stop()
            throw error
        }
    }

    @Test func bothSourcesFlushTailsAndStopWithoutMixingOrLosingAudio() async throws {
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var segments: [MeetingTranscriptSegment] = []
        var finished = false
        var issue: String?
        try service.start(
            transcribe: { chunk in "\(chunk.samples.count)" },
            onEvent: { event in
                switch event {
                case .sourceReady(let source): ready.insert(source)
                case .finished(let value): issue = value; finished = true
                case .level, .stopping: break
                }
            },
            onSegment: { segments.append($0) }
        )
        do {
            try await wait { ready.count == 2 }
            try system.emit(seconds: 10)
            try mic.emit(seconds: 10)
            service.stop()
            try await wait { finished }
            #expect(issue == nil)
            #expect(!service.isBusy)
            for source in MeetingAudioSource.allCases {
                let frames = segments.filter { $0.source == source }.compactMap { Int($0.text) }.reduce(0, +)
                #expect(frames == 160_000)
            }
            #expect(system.stopCount == 1 && mic.stopCount == 1)
        } catch {
            service.stop()
            throw error
        }
    }

    @Test func rejectedMicrophonePermissionNeverCreatesEitherDevice() throws {
        let service = MeetingCaptureService(
            systemFactory: { _ in fatalError("Unauthorized system device creation.") },
            microphoneFactory: { _ in fatalError("Unauthorized microphone creation.") },
            microphoneAuthorized: { false }
        )
        #expect(throws: SpeechFailure.microphonePermission) {
            try service.start(transcribe: { _ in nil }, onEvent: { _ in }, onSegment: { _ in })
        }
        #expect(!service.isBusy)
    }

    @Test func recognitionBacklogStopsBothDevicesAndReportsIncompleteCapture() async throws {
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        // Recognition stays blocked until capture stops, so the bounded chunk queue overflows
        // however fast or slow conversion runs on this machine.
        let recognition = MeetingRecognitionGate()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var stopping = false
        var finished = false
        var issue: String?
        try service.start(
            transcribe: { await recognition.transcribe($0) },
            onEvent: { event in
                switch event {
                case .sourceReady(let source): ready.insert(source)
                case .stopping: stopping = true
                case .finished(let value): issue = value; finished = true
                case .level: break
                }
            },
            onSegment: { _ in }
        )
        defer { recognition.release() }
        do {
            try await wait { ready.count == 2 }
            try system.emit(seconds: 100)
            try await wait { stopping }
            recognition.release()
            try await wait { finished }
            #expect(issue?.contains("keep up") == true)
            #expect(system.stopCount == 1 && mic.stopCount == 1)
            #expect(!service.isBusy)
        } catch {
            service.stop()
            throw error
        }
    }

    @Test(arguments: [9, 20])
    func quietMicrophoneDoesNotInterruptAnInFlightSystemDecode(halfSeconds: Int) async throws {
        let system = MeetingInputFixture()
        let mic = MeetingInputFixture()
        let recognition = MeetingRecognitionGate()
        let service = MeetingCaptureService(
            systemFactory: { MeetingDeviceFixture(context: $0, fixture: system) },
            microphoneFactory: { MeetingDeviceFixture(context: $0, fixture: mic) },
            microphoneAuthorized: { true },
            microphonePreparationTimeout: Self.slowRunnerTimeout
        )
        var ready = Set<MeetingAudioSource>()
        var segments: [MeetingTranscriptSegment] = []
        var stopping = false
        var finished = false
        var issue: String?
        try service.start(
            transcribe: { await recognition.transcribe($0) },
            onEvent: {
                switch $0 {
                case .sourceReady(let source): ready.insert(source)
                case .stopping(let value): stopping = true; issue = value
                case .finished(let value): finished = true; issue = value
                case .level: break
                }
            },
            onSegment: { segments.append($0) }
        )
        defer { recognition.release(); service.stop() }
        try await wait { ready.count == 2 }
        try system.emit(seconds: 8)
        try await wait { recognition.started }
        var quiet = [Float](repeating: 0.001, count: 8_000)
        for index in stride(from: 0, to: quiet.count, by: 160) { quiet[index] = 0.01 }
        for _ in 0..<halfSeconds {
            try mic.emit(samples: quiet)
            // Let the real input/conversion pipeline drain between simulated half-second frames.
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!stopping, "Quiet input must not exhaust the meeting queue during one system decode.")
        #expect(issue == nil)
        #expect(system.stopCount == 0 && mic.stopCount == 0)
        recognition.release()
        service.stop()
        try await wait { finished }
        #expect(issue == nil)
        for source in MeetingAudioSource.allCases {
            let frames = segments.filter { $0.source == source }.compactMap { Int($0.text) }.reduce(0, +)
            #expect(frames == (source == .system ? 128_000 : halfSeconds * 8_000))
        }
        #expect(system.stopCount == 1 && mic.stopCount == 1)
    }

    private func wait(
        _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(Self.slowRunnerTimeout))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        guard condition() else {
            Issue.record("Condition not met within \(Int(Self.slowRunnerTimeout)) s", sourceLocation: sourceLocation)
            throw SpeechFailure.microphoneNotReady
        }
    }
}
