import Foundation
import OSLog

public enum DictationPerformance {
    public enum Stage: String, Sendable {
        case shortcutActivated, requestStarted, requestStartBlocked
        case microphoneEngineStarted, microphoneReady, microphoneStopped, captureReady, keyToCaptureReady
        case released, previewFinished, recognitionFinished, originalReady, unfinishedReady
        case cloudStarted, credentialsRead, cloudFirstPreview, cloudFinished, cloudCancelled, cloudFailed
        case cloudTranslatorStarted, cloudTranslatorFinished, cloudTransportStarted
        case cloudResponseHeaders, cloudFirstStreamEvent, cloudFirstTextDelta
        case cloudVerificationStarted, cloudVerificationFinished, cloudVerificationFailed
        case cloudCatalogStarted, cloudCatalogFinished, cloudCatalogFailed
        case insertionRequested, inputTapTimeout, inputTapDisabled
        case cacheTrimmed, cachePressureTrimmed, modelPrepared
        case modelReady, noSpeechDetected
        case audioMetadataPrepared
    }

    private static let logger = Logger(subsystem: "sea5star.Blurt", category: "Performance")

    public static func record(_ stage: Stage, requestID: UUID? = nil, seconds: Double? = nil) {
        let milliseconds = seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 * 1000 : nil } ?? -1
        logger.notice("stage=\(stage.rawValue, privacy: .public) request=\(requestID?.uuidString ?? "-", privacy: .public) elapsed_ms=\(milliseconds, privacy: .public)")
    }

    public static func record(_ progress: CloudTextProgress, requestID: UUID, seconds: Double) {
        let stage: Stage
        switch progress {
        case .translatorStarted: stage = .cloudTranslatorStarted
        case .translatorFinished: stage = .cloudTranslatorFinished
        case .transportStarted: stage = .cloudTransportStarted
        case .responseHeadersReceived: stage = .cloudResponseHeaders
        case .firstStreamEvent: stage = .cloudFirstStreamEvent
        case .firstTextDelta: stage = .cloudFirstTextDelta
        case .modelIdentified(let model):
            logger.notice("stage=cloudModelIdentified request=\(requestID.uuidString, privacy: .public) model=\(model, privacy: .public)")
            return
        }
        record(stage, requestID: requestID, seconds: seconds)
    }

    public static func recordModelCatalog(_ models: [String], requestID: UUID) {
        logger.notice("stage=cloudCatalogCount request=\(requestID.uuidString, privacy: .public) count=\(models.count, privacy: .public)")
        let families = ["gpt-5.4-mini", "gpt-5.4-nano", "gpt-4.1-mini", "gpt-4.1-nano"]
        for model in models where families.contains(where: { model == $0 || model.hasPrefix($0 + "-") }) {
            logger.notice("stage=cloudCatalogCandidate request=\(requestID.uuidString, privacy: .public) model=\(model, privacy: .public)")
        }
    }
}
