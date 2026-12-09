import AVFoundation
import BlurtCore
import Foundation
import OSLog

public enum MeetingCaptureEvent: Sendable {
    case sourceReady(MeetingAudioSource)
    case level(MeetingAudioSource, Double?)
    case stopping(issue: String?)
    case finished(issue: String?)
}

@MainActor
public final class MeetingCaptureService {
    public typealias Transcribe = @Sendable (MeetingAudioChunk) async throws -> String?
    private var current: Run?
    private let systemFactory: AudioDeviceSession.Factory
    private let microphoneFactory: AudioDeviceSession.Factory
    private let microphoneAuthorized: @Sendable () -> Bool
    private let microphonePreparationTimeout: TimeInterval
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "Meeting")

    public init() {
        systemFactory = { SystemAudioCaptureDevice(context: $0) }
        microphoneFactory = AudioDeviceSession.lowLatencyFactory
        microphoneAuthorized = { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
        microphonePreparationTimeout = 3
    }

    init(
        systemFactory: @escaping AudioDeviceSession.Factory,
        microphoneFactory: @escaping AudioDeviceSession.Factory,
        microphoneAuthorized: @escaping @Sendable () -> Bool,
        microphonePreparationTimeout: TimeInterval = 3
    ) {
        self.systemFactory = systemFactory
        self.microphoneFactory = microphoneFactory
        self.microphoneAuthorized = microphoneAuthorized
        self.microphonePreparationTimeout = microphonePreparationTimeout
    }
    public var isBusy: Bool { current != nil }

    public func start(
        archive: MeetingAudioArchive? = nil,
        processTranscript: Bool = false,
        transcribe: @escaping Transcribe,
        onEvent: @escaping @MainActor (MeetingCaptureEvent) -> Void,
        onSegment: @escaping @MainActor (MeetingTranscriptSegment) async throws -> Void,
        onDuplicates: @escaping @MainActor ([MeetingEchoDuplicate]) async throws -> Void = { _ in }
    ) throws {
        guard current == nil else { throw SpeechFailure.alreadyRecording }
        guard microphoneAuthorized() else { throw SpeechFailure.microphonePermission }
        let run = Run(archive: archive, onEvent: onEvent)
        let processor = processTranscript ? MeetingTranscriptProcessor() : nil
        current = run
        let channel = AsyncThrowingStream<MeetingAudioChunk, Error>.makeStream(bufferingPolicy: .bufferingOldest(8))
        run.chunks = channel.continuation
        for source in MeetingAudioSource.allCases {
            let input = AudioInputPipe(
                waitsForCaptureStart: true,
                onLevel: { [weak self, weak run] level in
                    Task { @MainActor in
                        guard let self, let run, self.current === run, !run.stopping else { return }
                        onEvent(.level(source, level))
                    }
                },
                onFailure: { [weak self, weak run] error in
                    Task { @MainActor in
                        guard let run else { return }
                        self?.fail(run, source: source, error: error)
                    }
                }
            )
            let device = AudioDeviceSession(
                requestID: UUID(), input: input,
                queue: DispatchQueue(label: "sea5star.Blurt.meeting.\(source.rawValue)", qos: .userInitiated),
                factory: source == .system ? systemFactory : microphoneFactory,
                preparationTimeout: source == .system ? 30 : microphonePreparationTimeout,
                onFailure: { [weak self, weak run] error in
                    Task { @MainActor in
                        guard let run else { return }
                        self?.fail(run, source: source, error: error)
                    }
                }
            )
            run.devices[source] = device
            device.start()
            run.readers.append(Task { @MainActor [weak self, weak run] in
                guard let self, let run else { return }
                do {
                    try await consume(input, device: device, source: source, run: run)
                } catch is CancellationError {
                    if !run.stopping { fail(run, source: source, error: SpeechFailure.cancelled) }
                } catch {
                    fail(run, source: source, error: error)
                }
                run.finishedSources += 1
                if run.finishedSources == MeetingAudioSource.allCases.count { run.chunks?.finish() }
            })
        }
        run.recognition = Task { @MainActor [weak self, weak run] in
            guard let self, let run else { return }
            do {
                for try await chunk in channel.stream {
                    try Task.checkCancellation()
                    if chunk.source == .system, let processor {
                        let duplicates = try await processor.observeSystemAudio(
                            id: chunk.id, startSeconds: chunk.startSeconds, samples: chunk.samples
                        )
                        if !duplicates.isEmpty { try await onDuplicates(duplicates) }
                    }
                    let text: String?
                    do {
                        text = try await transcribe(chunk)
                    } catch let failure as QwenTranscriptionFailure
                        where failure.reason == .emptyTranscript && failure.draft == nil {
                        logger.info("Completed \(chunk.source.rawValue, privacy: .public) segment at \(chunk.startSeconds, privacy: .public) returned no text; skipping the empty result without saving a blank transcript.")
                        continue
                    }
                    if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let segment = MeetingTranscriptSegment(
                            id: chunk.id, source: chunk.source, startSeconds: chunk.startSeconds, endSeconds: chunk.endSeconds,
                            text: text, utteranceID: chunk.utteranceID, boundary: chunk.boundary
                        )
                        try await onSegment(segment)
                        if let processor {
                            let duplicates = try await processor.ingest(segment, samples: chunk.samples)
                            if !duplicates.isEmpty { try await onDuplicates(duplicates) }
                        }
                    }
                }
            } catch {
                fail(run, source: nil, error: error)
            }
            stop(run)
            await run.cleanup?.value
            for reader in run.readers { await reader.value }
            guard current === run else { return }
            current = nil
            onEvent(.finished(issue: run.issue))
        }
    }

    public func stop() { if let current { stop(current) } }

    private func stop(_ run: Run) {
        guard current === run, !run.stopping else { return }
        run.stopping = true
        run.onEvent(.stopping(issue: run.issue))
        for device in run.devices.values { device.requestStop(finishing: device.continuity.isCapturing) }
        run.cleanup = Task {
            for device in run.devices.values { await device.stop() }
        }
    }

    private func fail(_ run: Run, source: MeetingAudioSource?, error: Error) {
        guard current === run else { return }
        if run.issue == nil {
            let detail = error.localizedDescription
            run.issue = (source.map { "\($0.title): " } ?? "") + detail
                + (source == .system ? " Check System Audio Recording permission and the current output device." : "")
        }
        stop(run)
    }

    private func consume(
        _ input: AudioInputPipe, device: AudioDeviceSession, source: MeetingAudioSource, run: Run
    ) async throws {
        var ready: AudioDeviceSession.Readiness?
        while ready == nil {
            guard !run.stopping else { return }
            ready = try device.readiness()
            if ready == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        guard let ready, let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ) else { throw SpeechFailure.unsupportedAudioFormat }
        run.onEvent(.sourceReady(source))
        let converter = try AudioInputConverter(from: ready.format, to: target)
        var chunker = MeetingAudioChunker(source: source)
        var position = max(0, ready.captureStartedAt - run.beganAt)
        for try await frame in input.stream {
            let observed = max(0, frame.capturedAt - run.beganAt
                - Double(frame.buffer.frameLength) / frame.buffer.format.sampleRate)
            if observed - position > 0.5 { position = observed }
            for converted in try await converter.convert(frame) {
                guard let samples = converted.buffer.floatChannelData?[0] else { throw SpeechFailure.invalidAudio }
                let values = Array(UnsafeBufferPointer(start: samples, count: Int(converted.buffer.frameLength)))
                try await run.archive?.append(values, source: source, at: position)
                for chunk in try chunker.append(values, at: position) { try enqueue(chunk, run: run) }
                position += Double(values.count) / 16_000
            }
        }
        for converted in try await converter.finish() {
            guard let samples = converted.buffer.floatChannelData?[0] else { throw SpeechFailure.invalidAudio }
            let values = Array(UnsafeBufferPointer(start: samples, count: Int(converted.buffer.frameLength)))
            try await run.archive?.append(values, source: source, at: position)
            for chunk in try chunker.append(values, at: position) { try enqueue(chunk, run: run) }
            position += Double(values.count) / 16_000
        }
        if let tail = chunker.finish() { try enqueue(tail, run: run) }
    }

    private func enqueue(_ chunk: MeetingAudioChunk, run: Run) throws {
        guard let chunks = run.chunks else { throw SpeechFailure.inputEnded }
        switch chunks.yield(chunk) {
        case .enqueued: break
        case .dropped: throw SpeechFailure.audioBackpressure
        case .terminated: throw SpeechFailure.inputEnded
        @unknown default: throw SpeechFailure.invalidAudio
        }
    }

    @MainActor private final class Run {
        let beganAt = ProcessInfo.processInfo.systemUptime
        let archive: MeetingAudioArchive?
        let onEvent: @MainActor (MeetingCaptureEvent) -> Void
        var stopping = false
        var issue: String?
        var finishedSources = 0
        var devices: [MeetingAudioSource: AudioDeviceSession] = [:]
        var readers: [Task<Void, Never>] = []
        var recognition: Task<Void, Never>?
        var cleanup: Task<Void, Never>?
        var chunks: AsyncThrowingStream<MeetingAudioChunk, Error>.Continuation?
        init(archive: MeetingAudioArchive?, onEvent: @escaping @MainActor (MeetingCaptureEvent) -> Void) {
            self.archive = archive
            self.onEvent = onEvent
        }
    }
}
