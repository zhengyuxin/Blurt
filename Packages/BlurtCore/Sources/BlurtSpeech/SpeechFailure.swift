import Foundation
import BlurtCore

public nonisolated enum SpeechFailure: Error, LocalizedError, Sendable, Equatable {
    case microphonePermission
    case unsupportedLanguage
    case assetsNotInstalled
    case vocabularyLimit
    case vocabularyUnsupported
    case qwenAssetsManagedByApplication
    case qwen(QwenRecognitionError)
    case noAudioInput
    case microphoneNotReady
    case unsupportedAudioFormat
    case invalidAudio
    case audioAllocation
    case audioBackpressure
    case audioConversion
    case inputEnded
    case captureInterrupted
    case inconsistentResults
    case noTranscript
    case alreadyRecording
    case cancelled
    case system(domain: String, code: Int)

    public var errorDescription: String? {
        switch self {
        case .microphonePermission:
            "Microphone access is required. Grant it explicitly before recording."
        case .unsupportedLanguage:
            "On-device dictation is unavailable for the selected language."
        case .assetsNotInstalled:
            "Prepare the on-device model before recording. No remote fallback will be used."
        case .vocabularyLimit:
            "The recognition request exceeds this interface's context budget. Saved vocabulary entries do not need to be disabled."
        case .vocabularyUnsupported:
            "The selected recognition engine does not support vocabulary context. It will not silently ignore supplied terms."
        case .qwenAssetsManagedByApplication:
            "Prepare Qwen's verified model files in Blurt's Models page, not Apple's asset manager."
        case .qwen(let reason):
            reason.errorDescription
        case .noAudioInput:
            "No usable microphone input is available."
        case .microphoneNotReady:
            "The microphone could not finish starting. Recording did not begin. Keep the input device connected, then try again."
        case .unsupportedAudioFormat:
            "The microphone format cannot be converted to the local recognizer's format."
        case .invalidAudio:
            "The microphone supplied an invalid audio buffer. Recording was stopped."
        case .audioAllocation:
            "An audio buffer could not be allocated. Recording was stopped."
        case .audioBackpressure:
            "The local recognizer could not keep up. Recording was stopped instead of silently losing audio."
        case .audioConversion:
            "Local audio conversion failed. No incomplete result will be treated as finalized."
        case .inputEnded:
            "The recognizer stopped accepting audio before recording finished."
        case .captureInterrupted:
            "Microphone input changed or stopped. Any captured prefix is an unfinished draft, not a complete dictation."
        case .inconsistentResults:
            "The recognizer returned inconsistent text ranges. The result was not treated as finalized."
        case .noTranscript:
            "No transcript was produced. No empty result was saved as a success."
        case .alreadyRecording:
            "A dictation is already active. Finish or cancel it before starting another."
        case .cancelled:
            "Dictation was cancelled."
        case let .system(domain, code):
            "Local speech processing failed (\(domain), \(code)). No remote fallback was used."
        }
    }

    static func wrapping(_ error: Error) -> SpeechFailure {
        if let failure = error as? SpeechFailure { return failure }
        if let failure = error as? QwenRecognitionError { return .qwen(failure) }
        if error is QwenModelStoreError { return .assetsNotInstalled }
        if error is CancellationError { return .cancelled }
        let error = error as NSError
        return .system(domain: error.domain, code: error.code)
    }
}
