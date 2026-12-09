import Foundation
import Testing
import BlurtCore

@Suite("One-attempt delivery policy")
struct DeliveryPolicyTests {
    @Test func targetMetadataDoesNotQualifyNativeDelivery() {
        let id = UUID()
        var session = SessionFixture.processing(id: id, target: SessionFixture.target)
        session.handle(.finish(requestID: id, outcome: .finalized(text: "held"), at: 3))
        #expect(session.phase == .ended)
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.reason == .automaticDeliveryDisabled)
        #expect(!session.hasAttemptedDelivery)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4))
            == .ignored(.requestEnded))
    }

    @Test func syntheticAuthorizationConsumesTheOnlyAttemptBeforeReturning() throws {
        let id = UUID()
        var session = SessionFixture.ready(id: id)
        #expect(session.phase == .readyForDelivery)
        let transition = session.handle(
            .authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4.999)
        )
        guard case .syntheticWriteAuthorized(let write) = transition else {
            Issue.record("Expected synthetic authorization")
            return
        }
        #expect(write.requestID == id)
        #expect(write.target == SessionFixture.target)
        #expect(write.text == "final")
        #expect(session.phase == .writing)
        #expect(session.hasAttemptedDelivery)
        #expect(session.result?.deliveryStatus == .uncertain)
        let writing = session
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4.999))
            == .ignored(.unexpectedPhase))
        #expect(session == writing)
    }

    @Test func exactDeadlineForbidsStartingAWrite() {
        let id = UUID()
        var session = SessionFixture.ready(id: id)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 5))
            == .accepted)
        #expect(session.phase == .ended)
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.automaticDeliveryRevocation == .deadlineExpired)
        #expect(session.reason == .authorityRevoked(.deadlineExpired))
        #expect(!session.hasAttemptedDelivery)
    }

    @Test func lateFinalizationCannotStartAWrite() {
        let id = UUID()
        var session = SessionFixture.processing(id: id, mode: .syntheticOnly)
        session.handle(.finish(requestID: id, outcome: .finalized(text: "late but local"), at: 5))
        #expect(session.phase == .ended)
        #expect(session.result?.text == "late but local")
        #expect(session.result?.kind == .finalized)
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.reason == .authorityRevoked(.deadlineExpired))
        #expect(!session.hasAttemptedDelivery)
    }

    @Test func clockAdvanceExpiresReadyResultsAndRetainsLateProcessingResults() {
        let readyID = UUID()
        var ready = SessionFixture.ready(id: readyID)
        ready.handle(.advance(requestID: readyID, at: 5))
        #expect(ready.phase == .ended)
        #expect(!ready.isBusy)
        #expect(ready.result?.deliveryStatus == .held)
        let processingID = UUID()
        var processing = SessionFixture.processing(id: processingID, mode: .syntheticOnly)
        processing.handle(.advance(requestID: processingID, at: 5))
        #expect(processing.phase == .processing)
        #expect(processing.automaticDeliveryRevocation == .deadlineExpired)
        processing.handle(.finish(requestID: processingID, outcome: .finalized(text: "still recoverable"), at: 6))
        #expect(processing.phase == .ended)
        #expect(processing.result?.text == "still recoverable")
        #expect(!processing.hasAttemptedDelivery)
    }

    @Test(arguments: [
        DictationSession.TargetSnapshot(
            identity: "another-editor", selectionRevision: "selection-1", contentRevision: "content-1", isQualified: true
        ),
        DictationSession.TargetSnapshot(
            identity: "synthetic-editor", selectionRevision: "selection-2", contentRevision: "content-1", isQualified: true
        ),
        DictationSession.TargetSnapshot(
            identity: "synthetic-editor", selectionRevision: "selection-1", contentRevision: "content-2", isQualified: true
        )
    ])
    func targetSelectionAndContentChangesPermanentlyRevokeAuthority(changed: DictationSession.TargetSnapshot) {
        let id = UUID()
        var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
        session.handle(.observeTarget(requestID: id, snapshot: changed, at: 1.25))
        #expect(session.automaticDeliveryRevocation == .targetChanged)
        session.handle(.observeTarget(requestID: id, snapshot: SessionFixture.target, at: 1.5))
        session.handle(.release(requestID: id, at: 2))
        session.handle(.finish(requestID: id, outcome: .finalized(text: "local only"), at: 3))
        #expect(session.phase == .ended)
        #expect(session.reason == .authorityRevoked(.targetChanged))
        #expect(session.result?.deliveryStatus == .held)
        #expect(!session.hasAttemptedDelivery)
        #expect(session.target == SessionFixture.target)
    }

    @Test func unobservableTargetDoesNotRegainAuthorityWhenItReturns() {
        let id = UUID()
        var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
        session.handle(.observeTarget(requestID: id, snapshot: nil, at: 1.25))
        session.handle(.observeTarget(requestID: id, snapshot: SessionFixture.target, at: 1.5))
        session.handle(.release(requestID: id, at: 2))
        session.handle(.finish(requestID: id, outcome: .finalized(text: "held"), at: 3))
        #expect(session.automaticDeliveryRevocation == .targetUnobservable)
        #expect(session.reason == .authorityRevoked(.targetUnobservable))
        #expect(session.phase == .ended)
    }

    @Test func missingOrUnqualifiedStartTargetStillAllowsLocalResultsButCannotAcquireAuthorityLater() {
        let unqualified = DictationSession.TargetSnapshot(
            identity: "synthetic-editor", selectionRevision: "selection-1", contentRevision: "content-1"
        )
        for (target, revocation) in [
            (nil as DictationSession.TargetSnapshot?, DictationSession.RevocationReason.missingTarget),
            (unqualified, .unqualifiedTarget)
        ] {
            let id = UUID()
            var session = SessionFixture.processing(id: id, mode: .syntheticOnly, target: target)
            session.handle(.observeTarget(requestID: id, snapshot: SessionFixture.target, at: 2.5))
            session.handle(.finish(requestID: id, outcome: .finalized(text: "local result"), at: 3))
            #expect(session.result?.text == "local result")
            #expect(session.result?.deliveryStatus == .held)
            #expect(session.automaticDeliveryRevocation == revocation)
            #expect(session.phase == .ended)
            #expect(!session.hasAttemptedDelivery)
        }
    }

    @Test func authorizationRechecksTheCurrentSnapshotInsteadOfTrustingAnEarlierMatch() {
        for snapshot in [
            nil as DictationSession.TargetSnapshot?,
            DictationSession.TargetSnapshot(
                identity: "other-editor", selectionRevision: "selection-1", contentRevision: "content-1",
                isQualified: true
            )
        ] {
            let id = UUID()
            var session = SessionFixture.ready(id: id)
            #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: snapshot, at: 4)) == .accepted)
            #expect(session.phase == .ended)
            #expect(session.result?.deliveryStatus == .held)
            #expect(!session.hasAttemptedDelivery)
        }
    }

    @Test func opaqueTokensAreComparedByExactBytes() {
        let first = DictationSession.TargetSnapshot(
            identity: "editor", selectionRevision: "e\u{301}", contentRevision: "1", isQualified: true
        )
        let changed = DictationSession.TargetSnapshot(
            identity: "editor", selectionRevision: "\u{E9}", contentRevision: "1", isQualified: true
        )
        #expect(first != changed)
        let id = UUID()
        var session = SessionFixture.processing(id: id, mode: .syntheticOnly, target: first)
        session.handle(.observeTarget(requestID: id, snapshot: changed, at: 2.5))
        #expect(session.automaticDeliveryRevocation == .targetChanged)
    }

    @Test func unknownWriteOutcomeIsUncertainAndNeverRetryable() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        #expect(session.handle(.writeAcknowledged(requestID: id, outcome: .unknown, at: 4.25)) == .accepted)
        #expect(session.result?.deliveryStatus == .uncertain)
        #expect(session.reason == .writeUncertain)
        #expect(session.phase == .ended)
        #expect(!session.isBusy)
        #expect(session.hasAttemptedDelivery)
        let ended = session
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4.5))
            == .ignored(.requestEnded))
        #expect(session.handle(.writeAcknowledged(requestID: id, outcome: .confirmed, at: 4.5))
            == .ignored(.requestEnded))
        #expect(session == ended)
    }

    @Test func acknowledgementCanConfirmDeliveryAfterTheInitiationDeadline() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        session.handle(.advance(requestID: id, at: 50))
        #expect(session.phase == .writing)
        session.handle(.writeAcknowledged(requestID: id, outcome: .confirmed, at: 100))
        #expect(session.result?.deliveryStatus == .delivered)
        #expect(session.reason == .delivered)
        #expect(session.phase == .ended)
        #expect(session.automaticDeliveryRevocation == nil)
    }

    @Test func confirmedNonInsertionStillDoesNotAuthorizeARetry() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        session.handle(.writeAcknowledged(requestID: id, outcome: .notInserted, at: 4.1))
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.reason == .writeNotInserted)
        #expect(session.hasAttemptedDelivery)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4.2))
            == .ignored(.requestEnded))
    }

    @Test func cancellationBeforeAttemptPreventsLaterWrites() {
        let id = UUID()
        var session = SessionFixture.ready(id: id)
        session.handle(.cancel(requestID: id, at: 3.5))
        #expect(session.result?.kind == .finalized)
        #expect(session.result?.deliveryStatus == .cancelled)
        #expect(session.reason == .cancelled)
        #expect(!session.hasAttemptedDelivery)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4))
            == .ignored(.requestEnded))
    }

    @Test func cancellationAfterAttemptCannotClaimRollbackOrDefiniteNonInsertion() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        session.handle(.cancel(requestID: id, at: 4.25))
        #expect(session.result?.deliveryStatus == .uncertain)
        #expect(session.reason == .cancelledAfterWriteStarted)
        #expect(session.phase == .ended)
        #expect(session.hasAttemptedDelivery)
        let nextID = UUID()
        #expect(session.handle(.begin(requestID: nextID, target: nil, at: 5)) == .accepted)
        let current = session
        #expect(session.handle(.writeAcknowledged(requestID: id, outcome: .confirmed, at: 6))
            == .ignored(.staleRequest))
        #expect(session == current)
    }

    @Test func aTargetChangeAfterWritingStartsDoesNotPretendToUndoTheWrite() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        session.handle(.observeTarget(requestID: id, snapshot: nil, at: 4.1))
        #expect(session.phase == .writing)
        #expect(session.automaticDeliveryRevocation == .targetUnobservable)
        session.handle(.writeAcknowledged(requestID: id, outcome: .confirmed, at: 4.2))
        #expect(session.result?.deliveryStatus == .delivered)
    }

    @Test func readyAndWritingRequestsRemainBusyUntilEnded() throws {
        let id = UUID()
        var session = SessionFixture.ready(id: id)
        let ready = session
        #expect(session.isBusy)
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 4)) == .rejected(.busy))
        #expect(session == ready)
        session = try SessionFixture.writing(id: id)
        let writing = session
        #expect(session.isBusy)
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 4.1)) == .rejected(.busy))
        #expect(session == writing)
    }

    @Test func invalidAuthorizationTimingCannotConsumeAnAttempt() {
        for time in [Double.nan, Double.infinity, -1, 2.5] {
            let id = UUID()
            var session = SessionFixture.ready(id: id)
            #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: time))
                == .rejected(.invalidTiming))
            #expect(session.phase == .ended)
            #expect(session.result?.deliveryStatus == .held)
            #expect(!session.hasAttemptedDelivery)
            #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4))
                == .ignored(.requestEnded))
        }
    }

    @Test func invalidAcknowledgementTimingCannotClaimDeliveryOrEnableRetry() throws {
        let id = UUID()
        var session = try SessionFixture.writing(id: id)
        #expect(session.handle(.writeAcknowledged(requestID: id, outcome: .confirmed, at: .nan))
            == .rejected(.invalidTiming))
        #expect(session.phase == .ended)
        #expect(session.result?.deliveryStatus == .uncertain)
        #expect(session.hasAttemptedDelivery)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4.5))
            == .ignored(.requestEnded))
    }

    @Test func zeroWindowExpiresAtReleaseWithoutBlockingLocalCompletion() {
        let id = UUID()
        var session = DictationSession(automaticDelivery: .syntheticOnly, initiationWindow: 0)
        session.handle(.begin(requestID: id, target: SessionFixture.target, at: 0))
        session.handle(.prepared(requestID: id, at: 1))
        session.handle(.release(requestID: id, at: 2))
        #expect(session.deliveryDeadline == 2)
        session.handle(.finish(requestID: id, outcome: .finalized(text: "local"), at: 2))
        #expect(session.phase == .ended)
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.reason == .authorityRevoked(.deadlineExpired))
    }

    @Test func preparationAndRecordingTimeDoNotConsumeTheInitiationWindow() {
        let id = UUID()
        var session = DictationSession(automaticDelivery: .syntheticOnly)
        session.handle(.begin(requestID: id, target: SessionFixture.target, at: 0))
        session.handle(.advance(requestID: id, at: 50))
        session.handle(.prepared(requestID: id, at: 51))
        session.handle(.advance(requestID: id, at: 100))
        #expect(session.phase == .recording)
        #expect(session.deliveryDeadline == nil)
        #expect(session.automaticDeliveryRevocation == nil)
        session.handle(.release(requestID: id, at: 101))
        #expect(session.deliveryDeadline == 104)
        session.handle(.finish(requestID: id, outcome: .finalized(text: "final"), at: 102))
        let transition = session.handle(
            .authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 103)
        )
        guard case .syntheticWriteAuthorized = transition else {
            Issue.record("The initiation window must begin at release, not at preparation or recording")
            return
        }
        #expect(session.phase == .writing)
    }
}
