import Foundation
import BlurtCore
import MLX
import MLXNN
import MLXAudioSTT
import OSLog

public actor QwenSpeechRecognizer {
    private var model: Qwen3ASRModel?
    private var speechDetector: SpeechPresenceDetector?
    private var loadedDirectory: URL?
    private var loading = false
    private var generation = UUID()
    private var memoryConfigured = false
    private var memoryPressure: (any DispatchSourceMemoryPressure)?
    private var idleTrim: Task<Void, Never>?
    private var idleGeneration = UUID()
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "Qwen")

    public init() {}

    deinit {
        idleTrim?.cancel()
        memoryPressure?.cancel()
    }

    public func prepare(
        modelDirectory: URL,
        verify: (@Sendable () async throws -> URL)? = nil
    ) async throws {
        try Task.checkCancellation()
        cancelIdleTrim()
        var prepared = false
        defer { if !prepared { scheduleIdleTrim() } }
        guard modelDirectory.isFileURL else { throw QwenRecognitionError.invalidConfiguration }
        if let verify {
            let verified = try await verify()
            try Task.checkCancellation()
            guard verified.isFileURL,
                  verified.standardizedFileURL == modelDirectory.standardizedFileURL else {
                throw QwenRecognitionError.invalidConfiguration
            }
        }
        if loadedDirectory == modelDirectory, model != nil {
            prepared = true
            return
        }
        guard !loading else { throw QwenRecognitionError.invalidConfiguration }
        guard FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("config.json").path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        loading = true
        defer { loading = false }
        let request = UUID()
        generation = request
        releaseLoadedModel()
        configureMemory()
        let preparationStarted = ContinuousClock.now
        let loaded = try await withError {
            try await Qwen3ASRModel.fromModelDirectory(modelDirectory)
        }
        try Task.checkCancellation()
        guard generation == request else { throw CancellationError() }
        loaded.train(false)
        model = loaded
        loadedDirectory = modelDirectory
        prepared = true
        DictationPerformance.record(.modelPrepared, seconds: elapsed(since: preparationStarted))
    }

    public func unload() {
        cancelIdleTrim()
        memoryPressure?.cancel()
        memoryPressure = nil
        generation = UUID()
        speechDetector = nil
        releaseLoadedModel()
        if memoryConfigured { Memory.clearCache() }
    }

    public func prepareSpeechDetection() throws {
        try Task.checkCancellation()
        guard speechDetector == nil else { return }
        cancelIdleTrim()
        configureMemory()
        defer { scheduleIdleTrim() }
        let loaded = try withError { try SpeechPresenceDetector() }
        // Compile the small detector's kernels before a user starts speaking.
        _ = try withError { try loaded.hasSpeech(inValidatedSamples: [Float](repeating: 0, count: 1024)) }
        try Task.checkCancellation()
        speechDetector = loaded
    }

    /// Recognizes one complete audio prefix for replaceable, read-only preview.
    /// Silence may have no hypothesis; all other final-path safeguards remain.
    public func transcribePreview(
        samples: [Float], modelDirectory: URL, language: String, context: String
    ) async throws -> String? {
        defer { scheduleIdleTrim() }
        do {
            return try await decode(
                samples: samples, modelDirectory: modelDirectory, language: language, context: context
            )
        } catch let failure as QwenTranscriptionFailure
            where failure.reason == .emptyTranscript || failure.reason == .noSpeech {
            return nil
        }
    }

    public func transcribe(
        samples: [Float], modelDirectory: URL, language: String, context: String
    ) async throws -> String {
        defer { scheduleIdleTrim() }
        return try await decode(samples: samples, modelDirectory: modelDirectory, language: language, context: context)
    }

    public func transcribeContinuous(
        samples: [Float], modelDirectory: URL, language: String
    ) async throws -> String? {
        defer { scheduleIdleTrim() }
        do {
            return try await decode(
                samples: samples, modelDirectory: modelDirectory, language: language,
                context: "", allowsQuietSpeechBoost: false
            )
        } catch let failure as QwenTranscriptionFailure where failure.reason == .noSpeech {
            return nil
        }
    }

    private func decode(
        samples: [Float], modelDirectory: URL, language: String, context: String,
        allowsQuietSpeechBoost: Bool = true
    ) async throws -> String {
        try Task.checkCancellation()
        cancelIdleTrim()
        var input = QwenAudioBuffer()
        try input.append(samples)
        _ = try input.finish()
        guard ["Chinese", "English"].contains(language) else {
            throw QwenRecognitionError.unsupportedLanguage
        }
        guard context.utf8.count <= VocabularyContextBudget.qwenMaximumBytes,
              !context.contains("<|"), !context.contains("|>") else {
            throw QwenRecognitionError.invalidConfiguration
        }
        try prepareSpeechDetection()
        guard let speechDetector else { throw QwenRecognitionError.speechDetectionUnavailable }
        let hasSpeech = try withError {
            try speechDetector.hasSpeech(inValidatedSamples: samples, allowsQuietSpeechBoost: allowsQuietSpeechBoost)
        }
        guard hasSpeech else { throw QwenTranscriptionFailure(reason: .noSpeech) }
        try await prepare(modelDirectory: modelDirectory)
        try Task.checkCancellation()
        guard let model, let tokenizer = model.tokenizer else {
            throw QwenRecognitionError.invalidConfiguration
        }

        var tokens = try QwenTokenBuffer()
        do {
            return try withError {
                let audio = MLXArray(samples)
                let (features, mask, audioTokenCount) = model.preprocessAudio(audio)
                try Task.checkCancellation()
                let prompt = model.buildPrompt(
                    numAudioTokens: audioTokenCount, context: context, language: language
                )
                let cache = model.makeCache()
                var logits = model(
                    inputIds: prompt, inputFeatures: features,
                    featureAttentionMask: mask, cache: cache
                )
                while true {
                    try Task.checkCancellation()
                    let next = logits[0..., -1, 0...].argMax(axis: -1).item(Int.self)
                    if try tokens.consume(next) { break }
                    let token = MLXArray([Int32(next)]).expandedDimensions(axis: 0)
                    logits = model(inputIds: token, cache: cache)
                }
                try Task.checkCancellation()
                let text = tokenizer.decode(tokens: try tokens.finish())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw QwenRecognitionError.emptyTranscript }
                return text
            }
        } catch let reason as QwenRecognitionError {
            let draft = tokenizer.decode(tokens: tokens.tokens)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw QwenTranscriptionFailure(reason: reason, draft: draft.isEmpty ? nil : draft)
        }
    }

    private func releaseLoadedModel() {
        let hadModel = model != nil
        model = nil
        loadedDirectory = nil
        if hadModel { Memory.clearCache() }
    }

    private func configureMemory() {
        if !memoryConfigured {
            Memory.cacheLimit = 512 * 1_048_576
            memoryConfigured = true
        }
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            Task { await self?.trimForMemoryPressure() }
        }
        memoryPressure = source
        source.resume()
    }

    private func cancelIdleTrim() {
        idleGeneration = UUID()
        idleTrim?.cancel()
        idleTrim = nil
    }

    private func scheduleIdleTrim() {
        guard memoryConfigured else { return }
        cancelIdleTrim()
        let token = idleGeneration
        idleTrim = Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                await self?.reportTrimTimerFailure()
                return
            }
            await self?.trimIfIdle(token: token)
        }
    }

    private func trimIfIdle(token: UUID) {
        guard token == idleGeneration else { return }
        guard !loading else { scheduleIdleTrim(); return }
        idleTrim = nil
        trimFreeCache()
    }

    private func trimForMemoryPressure() {
        cancelIdleTrim()
        if memoryConfigured { trimFreeCache(pressure: true) }
    }

    private func trimFreeCache(pressure: Bool = false) {
        let started = ContinuousClock.now
        Memory.clearCache()
        DictationPerformance.record(pressure ? .cachePressureTrimmed : .cacheTrimmed, seconds: elapsed(since: started))
    }

    private func reportTrimTimerFailure() {
        logger.error("Idle model-cache cleanup could not be scheduled.")
    }

    private func elapsed(since started: ContinuousClock.Instant) -> Double {
        let duration = started.duration(to: .now).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
    }
}
