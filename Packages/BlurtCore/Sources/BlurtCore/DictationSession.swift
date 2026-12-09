import Foundation

/// Pure, request-bound policy. The caller supplies monotonic seconds and performs
/// preparation/recognition separately. Write authorization is synthetic-only.
public struct DictationSession: Equatable, Sendable {
    public let automaticDelivery: AutomaticDelivery
    public let initiationWindow: TimeInterval
    public private(set) var requestID: UUID?
    public private(set) var phase: Phase = .idle
    public private(set) var target: TargetSnapshot?
    public private(set) var releasedAt: TimeInterval?
    public private(set) var deliveryDeadline: TimeInterval?
    public private(set) var draft: String?
    public private(set) var result: Result?
    public private(set) var reason: Reason?
    public private(set) var automaticDeliveryRevocation: RevocationReason?
    public private(set) var hasAttemptedDelivery = false

    private var lastTime: TimeInterval?
    private var usedRequestIDs = Set<UUID>()

    public var isBusy: Bool {
        switch phase {
        case .idle, .ended: false
        case .preparing, .recording, .processing, .readyForDelivery, .writing: true
        }
    }

    public init(automaticDelivery: AutomaticDelivery = .disabled, initiationWindow: TimeInterval = 3) {
        self.automaticDelivery = automaticDelivery
        self.initiationWindow = initiationWindow
    }

    /// All times must be finite, nonnegative, and nondecreasing within this
    /// session. Invalid active-request timing ends the request fail-closed.
    /// Call `advance` to publish elapsed time without sleeping here.
    /// A rejected busy start and all ignored callbacks leave state untouched.
    /// Failure finishes may end recording without establishing release timing;
    /// finalized and unfinished finishes still require release first.
    @discardableResult
    public mutating func handle(_ event: Event) -> Transition {
        if case .begin(let id, let target, let time) = event {
            return begin(id: id, target: target, at: time)
        }
        guard event.requestID == requestID else { return .ignored(.staleRequest) }
        guard isBusy else { return .ignored(.requestEnded) }
        guard event.isAllowed(in: phase) else { return .ignored(.unexpectedPhase) }
        guard validTime(event.time) else { return rejectInvalidTiming() }

        if case .draft(_, .some(let text), _) = event, !Self.validText(text) {
            return .rejected(.invalidText)
        }
        if case .release = event {
            let deadline = event.time + initiationWindow
            guard deadline.isFinite, deadline >= event.time,
                  initiationWindow == 0 || deadline > event.time else {
                return rejectInvalidTiming()
            }
        }

        lastTime = event.time
        expireAuthority(at: event.time)
        switch event {
        case .begin:
            return .ignored(.unexpectedPhase)
        case .prepared:
            phase = .recording
        case .preparationFailed:
            end(.preparationFailed)
        case .release:
            releasedAt = event.time
            deliveryDeadline = event.time + initiationWindow
            expireAuthority(at: event.time)
            if phase == .preparing {
                end(.releasedBeforePreparation)
            } else {
                phase = .processing
            }
        case .draft(_, let text, _):
            draft = text
        case .finish(_, let outcome, _):
            return finish(outcome)
        case .observeTarget(_, let snapshot, _):
            observe(snapshot)
            holdIfIneligible()
        case .authorizeDelivery(_, let snapshot, _):
            observe(snapshot)
            holdIfIneligible()
            guard phase == .readyForDelivery, automaticDelivery != .disabled,
                  let target, let result, !hasAttemptedDelivery else { return .accepted }
            hasAttemptedDelivery = true
            phase = .writing
            setDeliveryStatus(.uncertain)
            return .syntheticWriteAuthorized(SyntheticWrite(
                requestID: result.requestID, target: target, text: result.text
            ))
        case .writeAcknowledged(_, let outcome, _):
            switch outcome {
            case .confirmed:
                setDeliveryStatus(.delivered)
                end(.delivered)
            case .notInserted:
                setDeliveryStatus(.held)
                end(.writeNotInserted)
            case .unknown:
                setDeliveryStatus(.uncertain)
                end(.writeUncertain)
            }
        case .cancel:
            if phase == .writing {
                setDeliveryStatus(.uncertain)
                end(.cancelledAfterWriteStarted)
            } else {
                if result == nil { preserveDraft(draft) }
                setDeliveryStatus(.cancelled)
                end(.cancelled)
            }
        case .advance:
            holdIfIneligible()
        }
        return .accepted
    }

    private mutating func begin(id: UUID, target: TargetSnapshot?, at time: TimeInterval) -> Transition {
        guard !isBusy else { return .rejected(.busy) }
        guard !usedRequestIDs.contains(id) else { return .rejected(.reusedRequestID) }
        guard initiationWindow.isFinite, initiationWindow >= 0 else {
            return .rejected(.invalidConfiguration)
        }
        guard validTime(time) else { return .rejected(.invalidTiming) }
        usedRequestIDs.insert(id)
        requestID = id
        phase = .preparing
        self.target = target
        releasedAt = nil
        deliveryDeadline = nil
        draft = nil
        result = nil
        reason = nil
        hasAttemptedDelivery = false
        lastTime = time
        if let target {
            automaticDeliveryRevocation = target.isQualified && hasNonblankText(target.identity)
                ? nil : .unqualifiedTarget
        } else {
            automaticDeliveryRevocation = .missingTarget
        }
        return .accepted
    }

    private mutating func finish(_ outcome: ProcessingOutcome) -> Transition {
        switch outcome {
        case .noSpeech:
            draft = nil
            result = nil
            end(.noSpeech)
        case .finalized(let text), .unfinished(let text):
            guard Self.validText(text), let requestID else {
                preserveDraft(draft)
                end(.invalidResult)
                return .rejected(.invalidText)
            }
            let kind: TranscriptKind
            if case .finalized = outcome { kind = .finalized } else { kind = .unfinished }
            result = Result(requestID: requestID, text: text, kind: kind, deliveryStatus: .held)
            draft = nil
            if kind == .unfinished {
                end(.unfinishedResult)
            } else {
                phase = .readyForDelivery
                holdIfIneligible()
            }
        case .normalizationFailed(let candidate):
            preserveDraft(candidate)
            end(.normalizationFailed)
        case .failed(let candidate):
            preserveDraft(candidate)
            end(.processingFailed)
        }
        return .accepted
    }

    private mutating func preserveDraft(_ candidate: String?) {
        let text = candidate.flatMap { Self.validText($0) ? $0 : nil } ?? draft
        if let text, let requestID {
            result = Result(requestID: requestID, text: text, kind: .unfinished, deliveryStatus: .held)
        }
        draft = nil
    }

    private mutating func setDeliveryStatus(_ status: DeliveryStatus) {
        guard let result else { return }
        self.result = Result(
            requestID: result.requestID, text: result.text, kind: result.kind, deliveryStatus: status
        )
    }

    private mutating func observe(_ snapshot: TargetSnapshot?) {
        guard let snapshot else {
            revoke(.targetUnobservable)
            return
        }
        if snapshot != target { revoke(.targetChanged) }
    }

    private mutating func expireAuthority(at time: TimeInterval) {
        if phase != .writing, let deliveryDeadline, time >= deliveryDeadline {
            revoke(.deadlineExpired)
        }
    }

    private mutating func revoke(_ reason: RevocationReason) {
        if automaticDeliveryRevocation == nil { automaticDeliveryRevocation = reason }
    }

    private mutating func holdIfIneligible() {
        guard phase == .readyForDelivery else { return }
        if automaticDelivery == .disabled {
            end(.automaticDeliveryDisabled)
        } else if let automaticDeliveryRevocation {
            end(.authorityRevoked(automaticDeliveryRevocation))
        }
    }

    private mutating func end(_ reason: Reason) {
        self.reason = reason
        phase = .ended
    }

    private mutating func rejectInvalidTiming() -> Transition {
        revoke(.invalidTiming)
        if hasAttemptedDelivery {
            setDeliveryStatus(.uncertain)
        } else if result == nil {
            preserveDraft(draft)
        }
        end(.authorityRevoked(.invalidTiming))
        return .rejected(.invalidTiming)
    }

    private func validTime(_ time: TimeInterval) -> Bool {
        time.isFinite && time >= 0 && (lastTime.map { time >= $0 } ?? true)
    }

    private static func validText(_ text: String) -> Bool {
        guard hasNonblankText(text) else { return false }
        return text.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0)
                || [0x09, 0x0A, 0x0D, 0x200C, 0x200D].contains($0.value)
        }
    }
}

private extension DictationSession.Event {
    var requestID: UUID {
        switch self {
        case .begin(let id, _, _), .prepared(let id, _), .preparationFailed(let id, _),
             .release(let id, _), .draft(let id, _, _), .finish(let id, _, _),
             .observeTarget(let id, _, _), .authorizeDelivery(let id, _, _),
             .writeAcknowledged(let id, _, _), .cancel(let id, _), .advance(let id, _):
            id
        }
    }

    var time: TimeInterval {
        switch self {
        case .begin(_, _, let time), .prepared(_, let time), .preparationFailed(_, let time),
             .release(_, let time), .draft(_, _, let time), .finish(_, _, let time),
             .observeTarget(_, _, let time), .authorizeDelivery(_, _, let time),
             .writeAcknowledged(_, _, let time), .cancel(_, let time), .advance(_, let time):
            time
        }
    }

    func isAllowed(in phase: DictationSession.Phase) -> Bool {
        switch self {
        case .begin: false
        case .prepared, .preparationFailed: phase == .preparing
        case .release: phase == .preparing || phase == .recording
        case .draft: phase == .recording || phase == .processing
        case .finish(_, let outcome, _):
            switch outcome {
            case .failed, .normalizationFailed: phase == .recording || phase == .processing
            case .finalized, .unfinished, .noSpeech: phase == .processing
            }
        case .authorizeDelivery: phase == .readyForDelivery
        case .writeAcknowledged: phase == .writing
        case .observeTarget, .cancel, .advance: true
        }
    }
}
