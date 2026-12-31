import AVFoundation
import BlurtCore
import BlurtQwen
import CoreMedia
import Foundation
import Observation
import OSLog
import Speech

public nonisolated enum LocalSpeechEngine: String, CaseIterable, Identifiable, Sendable {
    case standard
    case vocabulary
    case qwen06B
    case qwen17B

    public var id: String { rawValue }
    public var supportsVocabulary: Bool { self != .standard }
    public var vocabularyContextBudget: VocabularyContextBudget {
        qwenModel == nil ? .apple : .qwen
    }

    public var qwenModel: QwenModelID? {
        switch self {
        case .standard, .vocabulary: nil
        case .qwen06B: .qwen06B
        case .qwen17B: .qwen17B
        }
    }

    public var providerName: String {
        qwenModel == nil ? "Apple / macOS" : "Qwen / MLX community conversion"
    }

    public var modelIdentifier: String {
        switch self {
        case .standard: "apple.speechtranscriber.system"
        case .vocabulary: "apple.dictationtranscriber.system"
        case .qwen06B: QwenModelID.qwen06B.definition.modelIdentifier
        case .qwen17B: QwenModelID.qwen17B.definition.modelIdentifier
        }
    }

    public var modelName: String {
        switch self {
        case .standard: "Apple SpeechTranscriber"
        case .vocabulary: "Apple DictationTranscriber"
        case .qwen06B: QwenModelID.qwen06B.definition.name
        case .qwen17B: QwenModelID.qwen17B.definition.name
        }
    }

    public var modelRevisionDescription: String {
        if let qwenModel {
            return "MLX 4-bit community conversion; pinned revision \(qwenModel.definition.revision)."
        }
        return "Managed by macOS; the exact weight version is not exposed by this interface."
    }

    public static func modelName(for identifier: String?) -> String {
        guard let identifier else { return "Not recorded (older transcript)" }
        return allCases.first { $0.modelIdentifier == identifier }?.modelName ?? identifier
    }

    public var title: String {
        switch self {
        case .standard: "On-device transcription"
        case .vocabulary: "System dictation (experimental hints)"
        case .qwen06B, .qwen17B: modelName
        }
    }

    public var detail: String {
        switch self {
        case .standard:
            "SpeechTranscriber is a local recognition candidate. Saved vocabulary is not supplied to this engine."
        case .vocabulary:
            "This mode uses up to 100 canonical hints per recording and reports partial vocabulary coverage. It may interpret spoken punctuation and is not qualified for the literal-control-word contract."
        case .qwen06B, .qwen17B:
            "Native on-device MLX recognition with an 8 KiB vocabulary context budget, not a 100-word limit. Coverage is reported if all enabled terms do not fit. Recordings are limited to 180 seconds. Accuracy, latency and memory have not passed M0."
        }
    }
}

public nonisolated struct SpeechAvailability: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case unsupported
        case missing
        case downloading
        case installed
    }

    public let localeIdentifier: String?
    public let state: State
    public let modelDirectory: URL?
    private let detail: String?
    public var isReady: Bool { state == .installed && localeIdentifier != nil }

    public init(
        localeIdentifier: String?, state: State, modelDirectory: URL? = nil, detail: String? = nil
    ) {
        self.localeIdentifier = localeIdentifier
        self.state = state
        self.modelDirectory = modelDirectory
        self.detail = detail
    }

    public var description: String {
        if let detail { return detail }
        return switch state {
        case .unsupported: "Unavailable for this language or device"
        case .missing: "Public model assets need preparation"
        case .downloading: "Preparing model assets"
        case .installed: "Assets installed"
        }
    }
}

public nonisolated enum SpeechCaptureEvent: Sendable {
    case vocabularyContext(UUID, VocabularyContextSelection)
    case started(UUID, captureStartedAt: TimeInterval)
    case level(UUID, Double?)
    case draft(UUID, text: String?)
    case previewUnavailable(UUID, SpeechFailure)
    case completed(UUID, text: String, localeIdentifier: String)
    case noSpeech(UUID)
    case failed(UUID, SpeechFailure, draft: String?)
}

@MainActor
@Observable
public final class OnDeviceSpeechService {
    private var currentRun: RecordingRun?
    private var prewarm: PrewarmedCapture?
    private var cleanupCount = 0
    private let qwen = QwenSpeechRecognizer()
    private let captureLogger = Logger(subsystem: "sea5star.Blurt", category: "AudioCapture")
    private let deviceFactory: AudioDeviceSession.Factory
    private let qwenDeviceFactory: AudioDeviceSession.Factory
    private let deviceQueue: DispatchQueue
    private let hasMicrophonePermission: @Sendable () -> Bool

    public var isBusy: Bool { currentRun != nil || cleanupCount > 0 }

    public init() {
        deviceFactory = AudioDeviceSession.liveFactory
        qwenDeviceFactory = AudioDeviceSession.lowLatencyFactory
        deviceQueue = DispatchQueue(label: "sea5star.Blurt.audio-device", qos: .userInitiated)
        hasMicrophonePermission = {
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    init(
        deviceFactory: @escaping AudioDeviceSession.Factory,
        deviceQueue: DispatchQueue,
        microphoneAuthorized: @escaping @Sendable () -> Bool
    ) {
        self.deviceFactory = deviceFactory
        qwenDeviceFactory = deviceFactory
        self.deviceQueue = deviceQueue
        hasMicrophonePermission = microphoneAuthorized
    }

    public static var microphoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func prepareInputMetadata() async throws {
        guard hasMicrophonePermission() else { throw SpeechFailure.microphonePermission }
        try Task.checkCancellation()
        let began = ProcessInfo.processInfo.systemUptime
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            deviceQueue.async {
                do {
                    try AudioQueueCaptureDevice.prepareMetadata()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        DictationPerformance.record(.audioMetadataPrepared, seconds: ProcessInfo.processInfo.systemUptime - began)
    }

    public nonisolated static func inspect(
        engine: LocalSpeechEngine, localeIdentifier: String
    ) async -> SpeechAvailability {
        guard let locale = await resolvedLocale(engine: engine, identifier: localeIdentifier) else {
            return SpeechAvailability(localeIdentifier: nil, state: .unsupported)
        }
        let modules = modules(engine: engine, locale: locale)
        let state = await assetState(for: modules)
        return SpeechAvailability(localeIdentifier: locale.identifier, state: state)
    }

    public nonisolated static func prepareAssets(
        engine: LocalSpeechEngine,
        localeIdentifier: String,
        onProgress: @escaping @MainActor @Sendable (Double?) -> Void
    ) async throws -> SpeechAvailability {
        guard engine.qwenModel == nil else { throw SpeechFailure.qwenAssetsManagedByApplication }
        return try await SpeechAssetPreparation.prepare(
            using: ModelAssets(engine: engine, localeIdentifier: localeIdentifier),
            onProgress: onProgress
        )
    }

    public func prepareQwenModel(
        directory: URL,
        verify: @escaping @Sendable () async throws -> URL,
        verifyLoaded: (@Sendable () async throws -> URL)? = nil
    ) async throws {
        guard !isBusy else { throw SpeechFailure.alreadyRecording }
        cleanupCount += 1
        defer { cleanupCount -= 1 }
        try await qwen.prepare(modelDirectory: directory, verify: verify, verifyLoaded: verifyLoaded)
        try await qwen.prepareSpeechDetection()
    }

    public func prepareSpeechDetection() async throws {
        guard !isBusy else { throw SpeechFailure.alreadyRecording }
        cleanupCount += 1
        defer { cleanupCount -= 1 }
        try await qwen.prepareSpeechDetection()
    }

    public func transcribeMeetingChunk(
        _ chunk: MeetingAudioChunk, directory: URL, language: String?, context: String = ""
    ) async throws -> String? {
        guard !isBusy else { throw SpeechFailure.alreadyRecording }
        return try await qwen.transcribeContinuous(
            samples: chunk.samples, modelDirectory: directory, language: language, context: context
        ).map(SpacedUppercaseCleanup.clean)
    }

    public func releaseQwenModel() async throws {
        guard !isBusy else { throw SpeechFailure.alreadyRecording }
        cleanupCount += 1
        defer { cleanupCount -= 1 }
        await qwen.unload()
    }

    public func start(
        requestID: UUID,
        engine: LocalSpeechEngine,
        localeIdentifier: String,
        canonicalTerms: [String],
        vocabularyEntries: [VocabularyContextEntry]? = nil,
        modelDirectory: URL? = nil,
        modelValidator: (@Sendable () async throws -> URL)? = nil,
        loadedModelValidator: (@Sendable () async throws -> URL)? = nil,
        retainsWarmupAudio: Bool = false,
        onEvent: @escaping @MainActor (SpeechCaptureEvent) -> Void
    ) throws {
        let prewarmed = takePrewarm(usesQwen: engine.qwenModel != nil)
        var adoptedPrewarm = false
        defer { if !adoptedPrewarm { prewarmed?.discard() } }
        guard !isBusy else { throw SpeechFailure.alreadyRecording }
        guard hasMicrophonePermission() else { throw SpeechFailure.microphonePermission }
        guard engine.supportsVocabulary || (canonicalTerms.isEmpty && (vocabularyEntries?.isEmpty ?? true)) else {
            throw SpeechFailure.vocabularyUnsupported
        }
        guard engine.qwenModel == nil || (modelDirectory?.isFileURL == true && modelValidator != nil) else {
            throw SpeechFailure.assetsNotInstalled
        }
        let vocabulary = try vocabularyEntries.map {
            try engine.vocabularyContextBudget.select($0)
        } ?? engine.vocabularyContextBudget.select(canonicalTerms)

        let handlers = inputHandlers(requestID: requestID, onEvent: onEvent)
        let preparationBeganAt: TimeInterval
        let pipe: AudioInputPipe
        let device: AudioDeviceSession
        let needsDeviceStart: Bool
        if let prewarmed, prewarmed.relay.bind(onLevel: handlers.level, onFailure: handlers.failure) {
            // The microphone was started on key-down; this request takes it over.
            preparationBeganAt = prewarmed.beganAt
            pipe = prewarmed.pipe
            device = prewarmed.device
            needsDeviceStart = false
            adoptedPrewarm = true
        } else {
            preparationBeganAt = ProcessInfo.processInfo.systemUptime
            pipe = AudioInputPipe(
                waitsForCaptureStart: true, retainsWarmupAudio: retainsWarmupAudio,
                onLevel: handlers.level, onFailure: handlers.failure
            )
            device = AudioDeviceSession(
                requestID: requestID, input: pipe, queue: deviceQueue,
                factory: engine.qwenModel == nil ? deviceFactory : qwenDeviceFactory,
                onFailure: handlers.failure
            )
            needsDeviceStart = true
        }
        let run = RecordingRun(
            id: requestID, device: device, input: pipe, preparationBeganAt: preparationBeganAt,
            usesQwen: engine.qwenModel != nil, onEvent: onEvent
        )
        currentRun = run
        if vocabulary.isPartial { onEvent(.vocabularyContext(requestID, vocabulary)) }
        try ensureCurrent(run)
        if needsDeviceStart { device.start() }
        run.work = Task { @MainActor [weak self] in
            guard let self else {
                run.stopInput()
                return
            }
            do {
                if engine.qwenModel == nil {
                    _ = try await self.beginCapture(run)
                }
                // Recording retains every frame even while model preparation is pending.
                try await self.transcribe(
                    run: run, engine: engine,
                    localeIdentifier: localeIdentifier, canonicalTerms: vocabulary.terms,
                    qwenContext: vocabulary.context,
                    modelDirectory: modelDirectory, modelValidator: modelValidator,
                    loadedModelValidator: loadedModelValidator
                )
            } catch {
                self.fail(requestID: requestID, failure: .wrapping(error))
            }
        }
    }

    private func prepareCapture(_ run: RecordingRun) async throws -> TimeInterval {
        while true {
            try ensureCurrent(run)
            if let ready = try run.device.readiness() {
                run.naturalFormat = ready.format
                captureLogger.info("Microphone ready: \(ready.format.sampleRate, privacy: .public) Hz, \(ready.format.channelCount, privacy: .public) channel(s).")
                DictationPerformance.record(
                    .microphoneReady, requestID: run.id,
                    seconds: ProcessInfo.processInfo.systemUptime - run.preparationBeganAt
                )
                return ready.captureStartedAt
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func beginCapture(_ run: RecordingRun) async throws -> AVAudioFormat {
        let captureStartedAt = try await prepareCapture(run)
        try ensureCurrent(run)
        guard let format = run.naturalFormat else { throw SpeechFailure.microphoneNotReady }
        run.onEvent(.started(run.id, captureStartedAt: captureStartedAt))
        try ensureCurrent(run)
        return format
    }

    public func finish(requestID: UUID) {
        guard let run = currentRun, run.id == requestID else { return }
        guard run.inputStop == nil else { return }
        guard run.naturalFormat != nil, run.continuity.isCapturing else {
            fail(requestID: requestID, failure: .captureInterrupted)
            return
        }
        run.stopInput(finishing: true)
    }

    // AVAudioEngine invokes this block off-main; its creation must not inherit MainActor.
    nonisolated static func microphoneTap(input: AudioInputPipe) -> AVAudioNodeTapBlock {
        { @Sendable buffer, _ in input.append(buffer) }
    }

    func makeAudioInput(
        requestID: UUID, waitsForCaptureStart: Bool = false,
        onEvent: @escaping @MainActor (SpeechCaptureEvent) -> Void
    ) -> AudioInputPipe {
        let handlers = inputHandlers(requestID: requestID, onEvent: onEvent)
        return AudioInputPipe(
            waitsForCaptureStart: waitsForCaptureStart,
            onLevel: handlers.level, onFailure: handlers.failure
        )
    }

    private func inputHandlers(
        requestID: UUID, onEvent: @escaping @MainActor (SpeechCaptureEvent) -> Void
    ) -> (level: @Sendable (Double?) -> Void, failure: @Sendable (SpeechFailure) -> Void) {
        (
            level: { [weak self] level in
                Task { @MainActor in
                    guard self?.currentRun?.id == requestID else { return }
                    onEvent(.level(requestID, level))
                }
            },
            failure: { [weak self] failure in
                Task { @MainActor in
                    self?.fail(requestID: requestID, failure: failure)
                }
            }
        )
    }

    /// Starts the microphone on shortcut key-down, before hold detection has decided whether
    /// this is a recording. The next `start` adopts it; otherwise it is stopped by
    /// `cancelPrewarm()` or automatically after `prewarmLifetime`. No audio is delivered
    /// anywhere until a request adopts it.
    public func prewarmMicrophone(engine: LocalSpeechEngine) {
        guard currentRun == nil, prewarm == nil, hasMicrophonePermission() else { return }
        let id = UUID()
        let relay = CaptureEventRelay()
        let pipe = AudioInputPipe(
            waitsForCaptureStart: true, retainsWarmupAudio: true,
            onLevel: { relay.level($0) }, onFailure: { relay.fail($0) }
        )
        let device = AudioDeviceSession(
            requestID: id, input: pipe, queue: deviceQueue,
            factory: engine.qwenModel == nil ? deviceFactory : qwenDeviceFactory,
            onFailure: { relay.fail($0) }
        )
        let capture = PrewarmedCapture(
            id: id, usesQwen: engine.qwenModel != nil, device: device, pipe: pipe, relay: relay,
            beganAt: ProcessInfo.processInfo.systemUptime
        )
        prewarm = capture
        device.start()
        capture.expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.prewarmLifetime))
            guard !Task.isCancelled, let self, self.prewarm?.id == id else { return }
            self.cancelPrewarm()
        }
    }

    public func cancelPrewarm() {
        guard let capture = prewarm else { return }
        prewarm = nil
        capture.discard()
    }

    nonisolated static let prewarmLifetime: TimeInterval = 1

    private func takePrewarm(usesQwen: Bool) -> PrewarmedCapture? {
        guard let capture = prewarm else { return nil }
        prewarm = nil
        capture.expiry?.cancel()
        guard capture.usesQwen == usesQwen, !capture.relay.hasFailed else {
            capture.discard()
            return nil
        }
        return capture
    }

    public func cancel(requestID: UUID) {
        guard let run = currentRun, run.id == requestID else { return }
        currentRun = nil
        run.stopInput()
        run.work?.cancel()
        run.collector?.cancel()
        cleanUp(for: run)
    }

    public func cancelCurrent() {
        if let id = currentRun?.id { cancel(requestID: id) }
    }

    private func transcribe(
        run: RecordingRun,
        engine: LocalSpeechEngine,
        localeIdentifier: String,
        canonicalTerms: [String],
        qwenContext: String,
        modelDirectory: URL?,
        modelValidator: (@Sendable () async throws -> URL)?,
        loadedModelValidator: (@Sendable () async throws -> URL)?
    ) async throws {
        if engine.qwenModel != nil {
            guard let modelDirectory, let modelValidator else { throw SpeechFailure.assetsNotInstalled }
            try await transcribeQwen(
                run: run, modelDirectory: modelDirectory,
                localeIdentifier: localeIdentifier, qwenContext: qwenContext,
                modelValidator: modelValidator,
                loadedModelValidator: loadedModelValidator
            )
            return
        }
        guard let locale = await Self.resolvedLocale(engine: engine, identifier: localeIdentifier) else {
            throw SpeechFailure.unsupportedLanguage
        }
        try ensureCurrent(run)
        guard let naturalFormat = run.naturalFormat else { throw SpeechFailure.microphoneNotReady }

        let modules: [any SpeechModule]
        switch engine {
        case .standard:
            let transcriber = Self.standardModule(locale: locale)
            modules = [transcriber]
            run.collector = Task { @MainActor [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self else { throw CancellationError() }
                        try self.collectAppleResult(
                            run: run, text: String(result.text.characters),
                            range: result.range, isFinal: result.isFinal
                        )
                    }
                } catch {
                    self?.fail(requestID: run.id, failure: .wrapping(error))
                    throw error
                }
            }
        case .vocabulary:
            let transcriber = Self.vocabularyModule(locale: locale)
            modules = [transcriber]
            run.collector = Task { @MainActor [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self else { throw CancellationError() }
                        try self.collectAppleResult(
                            run: run, text: String(result.text.characters),
                            range: result.range, isFinal: result.isFinal
                        )
                    }
                } catch {
                    self?.fail(requestID: run.id, failure: .wrapping(error))
                    throw error
                }
            }
        case .qwen06B, .qwen17B:
            throw SpeechFailure.qwenAssetsManagedByApplication
        }

        guard await Self.assetState(for: modules) == .installed else {
            throw SpeechFailure.assetsNotInstalled
        }
        try ensureCurrent(run)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: modules, considering: naturalFormat
        ) else { throw SpeechFailure.unsupportedAudioFormat }
        try ensureCurrent(run)

        let analyzer = SpeechAnalyzer(modules: modules)
        run.analyzer = analyzer
        if engine.supportsVocabulary {
            let context = AnalysisContext()
            context.contextualStrings[.general] = canonicalTerms
            try await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: format)
        try ensureCurrent(run)

        let converter = try AudioInputConverter(from: naturalFormat, to: format)
        let channel = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(64))
        async let analysis = analyzer.analyzeSequence(channel.stream)

        do {
            for try await frame in run.input.stream {
                try ensureCurrent(run)
                for converted in try await converter.convert(frame) {
                    try Self.yieldAnalyzerInput(converted, to: channel.continuation)
                }
            }
            try ensureCurrent(run)
            let recognitionBeganAt = ProcessInfo.processInfo.systemUptime
            for converted in try await converter.finish() {
                try Self.yieldAnalyzerInput(converted, to: channel.continuation)
            }
            channel.continuation.finish()

            guard let lastTime = try await analysis else { throw SpeechFailure.noTranscript }
            try ensureCurrent(run)
            try await analyzer.finalizeAndFinish(through: lastTime)
            if let collector = run.collector { try await collector.value }
            try ensureCurrent(run)

            guard !run.hasVolatileSegments else { throw SpeechFailure.inconsistentResults }
            let text = TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean(run.text))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SpeechFailure.noTranscript
            }
            currentRun = nil
            run.stopInput()
            cleanUp(for: run, cancelAnalyzer: false)
            DictationPerformance.record(
                .recognitionFinished, requestID: run.id,
                seconds: ProcessInfo.processInfo.systemUptime - recognitionBeganAt
            )
            run.onEvent(.completed(run.id, text: text, localeIdentifier: locale.identifier))
        } catch {
            channel.continuation.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private func ensureCurrent(_ run: RecordingRun) throws {
        try Task.checkCancellation()
        guard currentRun === run else { throw CancellationError() }
    }

    private func collectAppleResult(
        run: RecordingRun, text: String, range: CMTimeRange, isFinal: Bool
    ) throws {
        try ensureCurrent(run)
        guard try run.collect(text: text, range: range, isFinal: isFinal) == .accepted else { return }
        let draft = TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean(run.draftText))
        run.onEvent(.draft(
            run.id, text: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        ))
    }

    private func transcribeQwen(
        run: RecordingRun, modelDirectory: URL, localeIdentifier: String, qwenContext: String,
        modelValidator: @escaping @Sendable () async throws -> URL,
        loadedModelValidator: (@Sendable () async throws -> URL)?
    ) async throws {
        try ensureCurrent(run)
        let language: String?
        switch localeIdentifier {
        case "auto": language = nil
        case "zh-CN", "zh_CN": language = "Chinese"
        case "en-US", "en_US": language = "English"
        default: throw SpeechFailure.unsupportedLanguage
        }
        let stream = run.input.stream
        let requestID = run.id
        let preview = RollingTranscriptionPreview(
            transcribe: { [qwen] samples in
                try await qwen.transcribePreview(
                    samples: samples, modelDirectory: modelDirectory, language: language, context: qwenContext
                )
            },
            onDraft: { [weak self] text in
                await self?.receiveQwenDraft(requestID: requestID, text: text)
            },
            onFailure: { [weak self] error in
                await self?.previewFailed(requestID: requestID, failure: .wrapping(error))
            }
        )
        run.preview = preview
        let samples = try await QwenCapturePreparation.collect(
            prepare: { [qwen] in
                let preparationStarted = ProcessInfo.processInfo.systemUptime
                try await qwen.prepare(
                    modelDirectory: modelDirectory,
                    verify: modelValidator,
                    verifyLoaded: loadedModelValidator
                )
                try Task.checkCancellation()
                DictationPerformance.record(
                    .modelReady, requestID: requestID,
                    seconds: ProcessInfo.processInfo.systemUptime - preparationStarted
                )
                await preview.enable()
            },
            capture: { [weak self] in
                do {
                    guard let self else { throw CancellationError() }
                    let inputFormat = try await self.beginCapture(run)
                    if !(await run.continuity.isCapturing) { await run.finishPreview() }
                    let samples = try await QwenAudioCapture.collect(
                        from: stream, inputFormat: inputFormat,
                        onPreview: { await preview.offer($0) }
                    )
                    await run.finishPreview()
                    return samples
                } catch {
                    await run.finishPreview()
                    throw error
                }
            },
            onFailure: { [weak self] error in
                self?.fail(requestID: requestID, failure: .wrapping(error))
            }
        )
        try ensureCurrent(run)
        let recognitionBeganAt = ProcessInfo.processInfo.systemUptime
        defer {
            DictationPerformance.record(
                .recognitionFinished, requestID: requestID,
                seconds: ProcessInfo.processInfo.systemUptime - recognitionBeganAt
            )
        }
        do {
            let recognized = try await qwen.transcribeWithLocale(
                samples: samples, modelDirectory: modelDirectory,
                language: language, context: qwenContext
            )
            try ensureCurrent(run)
            currentRun = nil
            run.stopInput()
            cleanUp(for: run, cancelAnalyzer: false)
            run.onEvent(.completed(
                run.id,
                text: TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean(recognized.text)),
                localeIdentifier: recognized.detectedLocale ?? localeIdentifier
            ))
        } catch let failure as QwenTranscriptionFailure {
            if failure.reason == .noSpeech {
                try ensureCurrent(run)
                currentRun = nil
                run.qwenDraft = nil
                run.stopInput()
                cleanUp(for: run, cancelAnalyzer: false)
                DictationPerformance.record(.noSpeechDetected, requestID: run.id)
                run.onEvent(.noSpeech(run.id))
                return
            }
            if let draft = failure.draft { run.qwenDraft = draft }
            throw failure.reason
        }
    }

    private func receiveQwenDraft(requestID: UUID, text: String?) {
        guard let run = currentRun, run.id == requestID, run.continuity.isCapturing else { return }
        let cleaned = text.map { TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean($0)) }
        run.qwenDraft = cleaned
        run.onEvent(.draft(requestID, text: cleaned))
    }

    private func previewFailed(requestID: UUID, failure: SpeechFailure) {
        guard let run = currentRun, run.id == requestID, run.continuity.isCapturing else { return }
        run.onEvent(.previewUnavailable(requestID, failure))
    }

    private func fail(requestID: UUID, failure: SpeechFailure) {
        guard let run = currentRun, run.id == requestID else { return }
        currentRun = nil
        let draft = TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean(run.draftText))
        run.stopInput()
        run.work?.cancel()
        run.collector?.cancel()
        cleanUp(for: run)
        run.onEvent(.failed(
            requestID, failure,
            draft: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        ))
    }

    private func cleanUp(for run: RecordingRun, cancelAnalyzer: Bool = true) {
        guard !run.cleanupScheduled else { return }
        run.cleanupScheduled = true
        cleanupCount += 1
        Task { @MainActor in
            if cancelAnalyzer, let analyzer = run.analyzer { await analyzer.cancelAndFinishNow() }
            await run.work?.value
            if let collector = run.collector { _ = await collector.result }
            await run.inputStop?.value
            await run.finishPreview()
            cleanupCount -= 1
        }
    }

    nonisolated static func yieldAnalyzerInput(
        _ frame: OwnedAudioFrame, to continuation: AsyncStream<AnalyzerInput>.Continuation
    ) throws {
        try Task.checkCancellation()
        // AnalyzerInput traps instead of throwing for non-Int16 PCM.
        guard frame.buffer.format.commonFormat == .pcmFormatInt16 else {
            throw SpeechFailure.unsupportedAudioFormat
        }
        switch continuation.yield(AnalyzerInput(buffer: frame.buffer)) {
        case .enqueued: break
        case .dropped: throw SpeechFailure.audioBackpressure
        case .terminated: throw SpeechFailure.inputEnded
        @unknown default: throw SpeechFailure.invalidAudio
        }
    }

    private nonisolated static func resolvedLocale(
        engine: LocalSpeechEngine, identifier: String
    ) async -> Locale? {
        guard identifier != "auto" else { return nil }
        switch engine {
        case .standard:
            guard SpeechTranscriber.isAvailable else { return nil }
            return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
        case .vocabulary:
            return await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))
        case .qwen06B, .qwen17B:
            return nil
        }
    }

    private nonisolated static func standardModule(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale, transcriptionOptions: [],
            reportingOptions: [.volatileResults], attributeOptions: []
        )
    }

    private nonisolated static func vocabularyModule(locale: Locale) -> DictationTranscriber {
        DictationTranscriber(
            locale: locale, contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults], attributeOptions: []
        )
    }

    private nonisolated static func modules(engine: LocalSpeechEngine, locale: Locale) -> [any SpeechModule] {
        switch engine {
        case .standard: [standardModule(locale: locale)]
        case .vocabulary: [vocabularyModule(locale: locale)]
        case .qwen06B, .qwen17B: []
        }
    }

    private nonisolated static func assetState(for modules: [any SpeechModule]) async -> SpeechAvailability.State {
        switch await AssetInventory.status(forModules: modules) {
        case .unsupported: .unsupported
        case .supported: .missing
        case .downloading: .downloading
        case .installed: .installed
        @unknown default: .unsupported
        }
    }

    private nonisolated struct ModelAssets: SpeechAssetProvider {
        let engine: LocalSpeechEngine
        let localeIdentifier: String

        func resolvedLocale() async -> Locale? {
            await OnDeviceSpeechService.resolvedLocale(engine: engine, identifier: localeIdentifier)
        }

        func state(for locale: Locale) async -> SpeechAvailability.State {
            await OnDeviceSpeechService.assetState(for: modules(engine: engine, locale: locale))
        }

        func installationRequest(for locale: Locale) async throws -> (any SpeechAssetInstallation)? {
            try await AssetInventory.assetInstallationRequest(supporting: modules(engine: engine, locale: locale))
        }
    }
}

extension AssetInstallationRequest: SpeechAssetInstallation {}

@MainActor
private final class PrewarmedCapture {
    let id: UUID
    let usesQwen: Bool
    let device: AudioDeviceSession
    let pipe: AudioInputPipe
    let relay: CaptureEventRelay
    let beganAt: TimeInterval
    var expiry: Task<Void, Never>?

    init(
        id: UUID, usesQwen: Bool, device: AudioDeviceSession, pipe: AudioInputPipe,
        relay: CaptureEventRelay, beganAt: TimeInterval
    ) {
        self.id = id
        self.usesQwen = usesQwen
        self.device = device
        self.pipe = pipe
        self.relay = relay
        self.beganAt = beganAt
    }

    func discard() {
        expiry?.cancel()
        let device = device
        device.requestStop(finishing: false)
        Task { await device.stop() }
    }
}

@MainActor
private final class RecordingRun {
    let id: UUID
    let device: AudioDeviceSession
    let input: AudioInputPipe
    let preparationBeganAt: TimeInterval
    var naturalFormat: AVAudioFormat?
    let usesQwen: Bool
    let onEvent: @MainActor (SpeechCaptureEvent) -> Void
    var continuity: CaptureContinuity { device.continuity }
    var inputStop: Task<Void, Never>?
    var cleanupScheduled = false
    var analyzer: SpeechAnalyzer?
    var work: Task<Void, Never>?
    var collector: Task<Void, Error>?
    var qwenDraft: String?
    var preview: RollingTranscriptionPreview?
    private var previewFinish: Task<Void, Never>?
    private var transcript = SpeechTranscriptAccumulator()

    init(
        id: UUID, device: AudioDeviceSession, input: AudioInputPipe,
        preparationBeganAt: TimeInterval,
        usesQwen: Bool,
        onEvent: @escaping @MainActor (SpeechCaptureEvent) -> Void
    ) {
        self.id = id
        self.device = device
        self.input = input
        self.preparationBeganAt = preparationBeganAt
        self.usesQwen = usesQwen
        self.onEvent = onEvent
    }

    deinit {
        let device = device
        device.requestStop(finishing: false)
        Task { await device.stop() }
    }

    var text: String {
        usesQwen ? (qwenDraft ?? "") : transcript.finalText
    }

    var draftText: String { usesQwen ? (qwenDraft ?? "") : transcript.previewText }
    var hasVolatileSegments: Bool { transcript.hasVolatileSegments }

    func collect(text: String, range: CMTimeRange, isFinal: Bool) throws -> SpeechTranscriptAccumulator.Update {
        try transcript.collect(text: text, range: range, isFinal: isFinal)
    }

    func finishPreview() async {
        schedulePreviewFinish()
        await previewFinish?.value
    }

    private func schedulePreviewFinish() {
        if let preview, previewFinish == nil {
            let requestID = id
            previewFinish = Task {
                let beganAt = ProcessInfo.processInfo.systemUptime
                await preview.finish()
                DictationPerformance.record(
                    .previewFinished, requestID: requestID,
                    seconds: ProcessInfo.processInfo.systemUptime - beganAt
                )
            }
        }
    }

    func stopInput(finishing: Bool = false) {
        device.requestStop(finishing: finishing)
        schedulePreviewFinish()
        if inputStop == nil { inputStop = Task { await device.stop() } }
    }
}
