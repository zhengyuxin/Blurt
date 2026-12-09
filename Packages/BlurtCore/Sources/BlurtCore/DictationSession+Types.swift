import Foundation

extension DictationSession {
    public enum AutomaticDelivery: Equatable, Sendable {
        case disabled
        /// Exercises policy in a synthetic harness only, never a native adapter.
        case syntheticOnly
    }

    public enum Phase: String, Sendable {
        case idle, preparing, recording, processing, readyForDelivery, writing, ended
    }

    /// Opaque safety tokens, not application content or recognition context.
    /// Revision tokens must change on every selection/content change, including
    /// a change that subsequently returns to the earlier visible state.
    public struct TargetSnapshot: Equatable, Sendable {
        public let identity: String
        public let selectionRevision: String
        public let contentRevision: String
        public let isQualified: Bool

        public init(
            identity: String, selectionRevision: String, contentRevision: String,
            isQualified: Bool = false
        ) {
            self.identity = identity
            self.selectionRevision = selectionRevision
            self.contentRevision = contentRevision
            self.isQualified = isQualified
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.identity.utf8.elementsEqual(rhs.identity.utf8)
                && lhs.selectionRevision.utf8.elementsEqual(rhs.selectionRevision.utf8)
                && lhs.contentRevision.utf8.elementsEqual(rhs.contentRevision.utf8)
                && lhs.isQualified == rhs.isQualified
        }
    }

    public enum ProcessingOutcome: Equatable, Sendable {
        case noSpeech
        /// All processing required by the selected pipeline has completed.
        /// This says nothing about recognition accuracy or native qualification.
        case finalized(text: String)
        case unfinished(text: String)
        case normalizationFailed(draft: String?)
        case failed(draft: String?)
    }

    public enum WriteAcknowledgement: Equatable, Sendable {
        case confirmed
        case notInserted
        case unknown
    }

    public enum Event: Equatable, Sendable {
        case begin(requestID: UUID, target: TargetSnapshot?, at: TimeInterval)
        case prepared(requestID: UUID, at: TimeInterval)
        case preparationFailed(requestID: UUID, at: TimeInterval)
        case release(requestID: UUID, at: TimeInterval)
        case draft(requestID: UUID, text: String?, at: TimeInterval)
        case finish(requestID: UUID, outcome: ProcessingOutcome, at: TimeInterval)
        case observeTarget(requestID: UUID, snapshot: TargetSnapshot?, at: TimeInterval)
        case authorizeDelivery(requestID: UUID, snapshot: TargetSnapshot?, at: TimeInterval)
        case writeAcknowledged(requestID: UUID, outcome: WriteAcknowledgement, at: TimeInterval)
        case cancel(requestID: UUID, at: TimeInterval)
        case advance(requestID: UUID, at: TimeInterval)
    }

    public enum Rejection: Equatable, Sendable {
        case busy, reusedRequestID, invalidTiming, invalidConfiguration, invalidText
    }

    public enum Ignored: Equatable, Sendable {
        case staleRequest, requestEnded, unexpectedPhase
    }

    public enum RevocationReason: String, Sendable {
        case missingTarget, unqualifiedTarget, targetChanged, targetUnobservable, deadlineExpired
        case invalidTiming
    }

    public enum Reason: Equatable, Sendable {
        case automaticDeliveryDisabled
        case authorityRevoked(RevocationReason)
        case releasedBeforePreparation
        case preparationFailed
        case unfinishedResult
        case normalizationFailed
        case processingFailed
        case noSpeech
        case invalidResult
        case cancelled
        case cancelledAfterWriteStarted
        case delivered
        case writeNotInserted
        case writeUncertain
    }

    public struct Result: Equatable, Sendable {
        public let requestID: UUID
        public let text: String
        public let kind: TranscriptKind
        public let deliveryStatus: DeliveryStatus
    }

    /// An immediate, one-use harness instruction, not a queued retry token.
    /// It is not permission to perform an OS/native write.
    public struct SyntheticWrite: Equatable, Sendable {
        public let requestID: UUID
        public let target: TargetSnapshot
        public let text: String
    }

    public enum Transition: Equatable, Sendable {
        /// The event was handled; inspect phase/result/reason for its outcome.
        case accepted
        case rejected(Rejection)
        case ignored(Ignored)
        case syntheticWriteAuthorized(SyntheticWrite)
    }
}
