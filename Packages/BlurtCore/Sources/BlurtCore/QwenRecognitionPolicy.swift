import Foundation

public enum QwenRecognitionError: Error, LocalizedError, Sendable, Equatable {
    case invalidAudio
    case audioTooShort
    case audioTooLong
    case invalidConfiguration
    case invalidGeneration
    case incompleteGeneration
    case generationLimit
    case emptyTranscript
    case noSpeech
    case speechDetectionUnavailable
    case unsupportedLanguage

    public var errorDescription: String? {
        switch self {
        case .invalidAudio:
            "Qwen received invalid audio samples. No incomplete result was finalized."
        case .audioTooShort:
            "The recording is too short for Qwen's audio input window."
        case .audioTooLong:
            "Qwen recordings are limited to 180 seconds in this candidate. The request was stopped, not silently truncated."
        case .invalidConfiguration:
            "The Qwen generation configuration is invalid."
        case .invalidGeneration:
            "Qwen returned an invalid generation sequence."
        case .incompleteGeneration:
            "Qwen did not reach an end token. Any available text is an unfinished draft."
        case .generationLimit:
            "Qwen reached its generation limit. Any available text is an unfinished draft."
        case .emptyTranscript:
            "Qwen did not produce a transcript. No empty success was saved."
        case .noSpeech:
            "No speech was detected in the recording."
        case .speechDetectionUnavailable:
            "The bundled speech detector is missing, invalid or unavailable. Reinstall Blurt; unfiltered recognition was not attempted."
        case .unsupportedLanguage:
            "Choose Chinese or English for this Qwen candidate."
        }
    }
}

public struct QwenTranscriptionFailure: Error, LocalizedError, Sendable {
    public let reason: QwenRecognitionError
    public let draft: String?

    public init(reason: QwenRecognitionError, draft: String? = nil) {
        self.reason = reason
        self.draft = draft
    }

    public var errorDescription: String? { reason.errorDescription }
}

public struct QwenAudioBuffer: Sendable {
    public static let sampleRate = 16_000
    public static let maximumSampleCount = sampleRate * 180
    public static let firstPreviewSampleCount = sampleRate
    public static let previewIntervalSampleCount = sampleRate * 2
    private var samples: [Float] = []

    public init() {}
    public var sampleCount: Int { samples.count }
    public var nextPreviewSampleCount: Int {
        guard sampleCount >= Self.firstPreviewSampleCount else { return Self.firstPreviewSampleCount }
        let fastWindow = Self.sampleRate * 8
        let longWindow = Self.sampleRate * 32
        if sampleCount < fastWindow {
            return (sampleCount / Self.previewIntervalSampleCount + 1) * Self.previewIntervalSampleCount
        }
        if sampleCount < longWindow {
            let interval = Self.sampleRate * 4
            return (sampleCount / interval + 1) * interval
        }
        let interval = Self.sampleRate * 6
        return longWindow + ((sampleCount - longWindow) / interval + 1) * interval
    }

    public mutating func append(_ values: [Float]) throws {
        guard values.allSatisfy(\.isFinite) else { throw QwenRecognitionError.invalidAudio }
        guard values.count <= Self.maximumSampleCount - samples.count else {
            throw QwenRecognitionError.audioTooLong
        }
        samples.append(contentsOf: values)
    }

    public func finish() throws -> [Float] {
        guard samples.count >= 400 else { throw QwenRecognitionError.audioTooShort }
        return samples
    }
}

public struct QwenTokenBuffer: Sendable {
    public private(set) var tokens: [Int] = []
    private let maximumTokens: Int
    private var ended = false

    public init(maximumTokens: Int = 4096) throws {
        guard maximumTokens > 0 else { throw QwenRecognitionError.invalidConfiguration }
        self.maximumTokens = maximumTokens
    }

    public mutating func consume(_ token: Int) throws -> Bool {
        guard !ended, token >= 0 else { throw QwenRecognitionError.invalidGeneration }
        if token == 151645 || token == 151643 {
            ended = true
            return true
        }
        guard tokens.count < maximumTokens else { throw QwenRecognitionError.generationLimit }
        tokens.append(token)
        return false
    }

    public func finish() throws -> [Int] {
        guard ended else { throw QwenRecognitionError.incompleteGeneration }
        return tokens
    }
}
