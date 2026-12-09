import Foundation
import Testing
import BlurtCore

@Suite("Dictation lifecycle")
struct SessionLifecycleTests {
    @Test func noSpeechEndsWithoutRetainingAnyDraftOrDelivery() {
        let id = UUID()
        var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
        session.handle(.draft(requestID: id, text: "A false hypothesis must not become history.", at: 1.1))
        #expect(session.handle(.finish(requestID: id, outcome: .noSpeech, at: 1.2)) == .ignored(.unexpectedPhase))
        session.handle(.release(requestID: id, at: 2))
        #expect(session.handle(.finish(requestID: id, outcome: .noSpeech, at: 3)) == .accepted)
        #expect(session.reason == .noSpeech)
        #expect(session.phase == .ended)
        #expect(session.draft == nil && session.result == nil && !session.isBusy)
        #expect(!session.hasAttemptedDelivery)
        #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 4))
                == .ignored(.requestEnded))
        let next = UUID()
        session.handle(.begin(requestID: next, target: nil, at: 5))
        #expect(session.handle(.finish(requestID: id, outcome: .noSpeech, at: 6)) == .ignored(.staleRequest))
        #expect(session.requestID == next && session.phase == .preparing)
    }

    @Test func defaultSessionIsIdleAndNativeDeliveryIsDisabled() {
        let session = DictationSession()
        #expect(session.phase == .idle)
        #expect(session.automaticDelivery == .disabled)
        #expect(session.initiationWindow == 3)
        #expect(!session.isBusy)
        #expect(session.requestID == nil)
        #expect(session.result == nil)
    }

    @Test func preparationPrecedesRecording() {
        let id = UUID()
        var session = DictationSession()
        #expect(session.handle(.begin(requestID: id, target: nil, at: 10)) == .accepted)
        #expect(session.phase == .preparing)
        #expect(session.requestID == id)
        #expect(session.isBusy)
        #expect(session.handle(.prepared(requestID: id, at: 11)) == .accepted)
        #expect(session.phase == .recording)
    }

    @Test func busyRejectionPreservesTheOriginalRequest() {
        let id = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: id, target: SessionFixture.target, at: 0))
        for next in [
            DictationSession.Event.prepared(requestID: id, at: 1),
            .release(requestID: id, at: 2)
        ] {
            let before = session
            #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 50)) == .rejected(.busy))
            #expect(session == before)
            session.handle(next)
        }
        let before = session
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 50)) == .rejected(.busy))
        #expect(session == before)
        #expect(session.phase == .processing)
    }

    @Test func releaseBeforePreparationFinishesPreventsALateStart() {
        let id = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: id, target: nil, at: 0))
        #expect(session.handle(.release(requestID: id, at: 1)) == .accepted)
        #expect(session.phase == .ended)
        #expect(session.reason == .releasedBeforePreparation)
        #expect(session.releasedAt == 1)
        #expect(session.deliveryDeadline == 4)
        #expect(!session.isBusy)
        #expect(session.result == nil)
        let ended = session
        #expect(session.handle(.prepared(requestID: id, at: 2)) == .ignored(.requestEnded))
        #expect(session == ended)
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 3)) == .accepted)
    }

    @Test func cancellationBeforePreparationFinishesPreventsALateStart() {
        let id = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: id, target: nil, at: 0))
        session.handle(.cancel(requestID: id, at: 1))
        #expect(session.phase == .ended)
        #expect(session.reason == .cancelled)
        #expect(session.result == nil)
        #expect(session.handle(.prepared(requestID: id, at: 2)) == .ignored(.requestEnded))
        let next = UUID()
        #expect(session.handle(.begin(requestID: next, target: nil, at: 3)) == .accepted)
        let before = session
        #expect(session.handle(.prepared(requestID: id, at: 4)) == .ignored(.staleRequest))
        #expect(session == before)
    }

    @Test func preparationFailureDoesNotOccupyTheNextRequest() {
        let id = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: id, target: nil, at: 0))
        #expect(session.handle(.preparationFailed(requestID: id, at: 1)) == .accepted)
        #expect(session.reason == .preparationFailed)
        #expect(session.result == nil)
        #expect(!session.isBusy)
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 2)) == .accepted)
    }

    @Test(arguments: [
        DictationSession.ProcessingOutcome.finalized(text: "too early"),
        .unfinished(text: "still too early")
    ])
    func completedOrUnfinishedTextCannotFinishBeforeRelease(outcome: DictationSession.ProcessingOutcome) {
        let id = UUID()
        var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
        let before = session
        #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 2))
            == .ignored(.unexpectedPhase))
        #expect(session == before)
        #expect(session.result == nil)
        #expect(session.releasedAt == nil)
        #expect(session.deliveryDeadline == nil)
    }

    @Test func recordingFailuresEndWithoutReleaseOrResult() {
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .failed(draft: nil), .normalizationFailed(draft: nil)
        ]
        let reasons: [DictationSession.Reason] = [.processingFailed, .normalizationFailed]
        for (outcome, reason) in zip(outcomes, reasons) {
            let id = UUID()
            var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 1.5)) == .accepted)
            #expect(session.phase == .ended)
            #expect(session.reason == reason)
            #expect(!session.isBusy)
            #expect(session.result == nil)
            #expect(session.releasedAt == nil)
            #expect(session.deliveryDeadline == nil)
            #expect(!session.hasAttemptedDelivery)
            let ended = session
            #expect(session.handle(.release(requestID: id, at: 2)) == .ignored(.requestEnded))
            #expect(session == ended)
            #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 3)) == .accepted)
        }
    }

    @Test func recordingFailuresPreserveExplicitUnfinishedDrafts() throws {
        let text = "  um, \u{55EF}\u{FF0C}no, keep e\u{301}\n\u{1F469}\u{200D}\u{1F4BB}  "
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .failed(draft: text), .normalizationFailed(draft: text)
        ]
        let reasons: [DictationSession.Reason] = [.processingFailed, .normalizationFailed]
        for (outcome, reason) in zip(outcomes, reasons) {
            let id = UUID()
            var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
            session.handle(.draft(requestID: id, text: "older draft", at: 1.25))
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 1.5)) == .accepted)
            let result = try #require(session.result)
            #expect(result.requestID == id)
            #expect(Array(result.text.utf8) == Array(text.utf8))
            #expect(result.kind == .unfinished)
            #expect(result.deliveryStatus == .held)
            #expect(session.phase == .ended)
            #expect(session.reason == reason)
            #expect(session.draft == nil)
            #expect(session.releasedAt == nil)
            #expect(session.deliveryDeadline == nil)
            #expect(!session.hasAttemptedDelivery)
            #expect(session.handle(.authorizeDelivery(requestID: id, snapshot: SessionFixture.target, at: 2))
                == .ignored(.requestEnded))
            #expect(session.result == result)
            session.handle(.begin(requestID: UUID(), target: nil, at: 3))
            let next = session
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 4)) == .ignored(.staleRequest))
            #expect(session == next)
        }
    }

    @Test func recordingFailuresKeepExistingDraftWhenCandidateIsUnavailableOrInvalid() throws {
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .failed(draft: nil), .normalizationFailed(draft: nil),
            .failed(draft: " \n"), .normalizationFailed(draft: "\u{0}")
        ]
        for outcome in outcomes {
            let id = UUID()
            var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
            session.handle(.draft(requestID: id, text: "  actual draft\n", at: 1.25))
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 1.5)) == .accepted)
            let result = try #require(session.result)
            #expect(result.text == "  actual draft\n")
            #expect(result.kind == .unfinished)
            #expect(result.deliveryStatus == .held)
            #expect(session.phase == .ended)
            #expect(session.releasedAt == nil)
            #expect(session.deliveryDeadline == nil)
            #expect(!session.hasAttemptedDelivery)
        }
    }

    @Test func recordingFailuresWithInvalidDraftDoNotFabricateAResult() {
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .failed(draft: " \n"), .normalizationFailed(draft: "\u{0}")
        ]
        for outcome in outcomes {
            let id = UUID()
            var session = SessionFixture.recording(id: id)
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 1.5)) == .accepted)
            #expect(session.phase == .ended)
            #expect(session.result == nil)
            #expect(session.releasedAt == nil)
            #expect(session.deliveryDeadline == nil)
            #expect(!session.isBusy)
        }
    }

    @Test func finishFailuresRemainDisallowedDuringPreparation() {
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .failed(draft: "not recorded"), .normalizationFailed(draft: "not recorded")
        ]
        for outcome in outcomes {
            let id = UUID()
            var session = DictationSession()
            session.handle(.begin(requestID: id, target: nil, at: 0))
            let preparing = session
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 0.5))
                == .ignored(.unexpectedPhase))
            #expect(session == preparing)
            #expect(session.handle(.preparationFailed(requestID: id, at: 1)) == .accepted)
            #expect(session.phase == .ended)
            #expect(session.reason == .preparationFailed)
            #expect(session.result == nil)
            #expect(session.releasedAt == nil)
            #expect(session.deliveryDeadline == nil)
        }
    }

    @Test func releaseStartsDeadlineOnlyOnce() {
        let id = UUID()
        var session = SessionFixture.processing(id: id)
        #expect(session.releasedAt == 2)
        #expect(session.deliveryDeadline == 5)
        let before = session
        #expect(session.handle(.release(requestID: id, at: 4)) == .ignored(.unexpectedPhase))
        #expect(session == before)
    }

    @Test func completedTextIsHeldExactlyAndDoesNotBlockFreshRequests() throws {
        let id = UUID()
        let text = "  um, \u{55EF}\u{FF0C}three... no, don't change it.\n\te\u{301} \u{1F469}\u{200D}\u{1F4BB}  "
        var session = SessionFixture.processing(id: id)
        #expect(session.handle(.finish(requestID: id, outcome: .finalized(text: text), at: 3)) == .accepted)
        let result = try #require(session.result)
        #expect(result.requestID == id)
        #expect(Array(result.text.utf8) == Array(text.utf8))
        #expect(result.kind == .finalized)
        #expect(result.deliveryStatus == .held)
        #expect(session.phase == .ended)
        #expect(session.reason == .automaticDeliveryDisabled)
        #expect(!session.isBusy)
        let next = UUID()
        #expect(session.handle(.begin(requestID: next, target: nil, at: 4)) == .accepted)
        #expect(session.result == nil)
        #expect(result.text == text)
    }

    @Test func unfinishedAndFailedNormalizationNeverBecomeFinalizedDelivery() throws {
        let outcomes: [DictationSession.ProcessingOutcome] = [
            .unfinished(text: "draft"),
            .normalizationFailed(draft: "draft"),
            .failed(draft: "draft")
        ]
        let reasons: [DictationSession.Reason] = [.unfinishedResult, .normalizationFailed, .processingFailed]
        for (outcome, reason) in zip(outcomes, reasons) {
            let id = UUID()
            var session = SessionFixture.processing(id: id, mode: .syntheticOnly)
            #expect(session.handle(.finish(requestID: id, outcome: outcome, at: 3)) == .accepted)
            let result = try #require(session.result)
            #expect(result.text == "draft")
            #expect(result.kind == .unfinished)
            #expect(result.deliveryStatus == .held)
            #expect(session.phase == .ended)
            #expect(session.reason == reason)
            #expect(!session.hasAttemptedDelivery)
            #expect(session.releasedAt == 2)
            #expect(session.deliveryDeadline == 5)
        }
    }

    @Test func failedProcessingCanKeepOnlyAnActualExistingDraft() throws {
        let id = UUID()
        var session = SessionFixture.recording(id: id)
        session.handle(.draft(requestID: id, text: "  real draft\n", at: 1.5))
        session.handle(.release(requestID: id, at: 2))
        session.handle(.finish(requestID: id, outcome: .normalizationFailed(draft: nil), at: 3))
        let result = try #require(session.result)
        #expect(result.text == "  real draft\n")
        #expect(result.kind == .unfinished)
        let noDraftID = UUID()
        session.handle(.begin(requestID: noDraftID, target: nil, at: 4))
        session.handle(.prepared(requestID: noDraftID, at: 5))
        session.handle(.release(requestID: noDraftID, at: 6))
        session.handle(.finish(requestID: noDraftID, outcome: .failed(draft: nil), at: 7))
        #expect(session.result == nil)
        #expect(session.reason == .processingFailed)
    }

    @Test func cancellingADraftPreservesItsUnfinishedAndCancelledStatus() throws {
        let id = UUID()
        var session = SessionFixture.recording(id: id)
        session.handle(.draft(requestID: id, text: "do not rewrite this", at: 1.5))
        session.handle(.cancel(requestID: id, at: 2))
        let result = try #require(session.result)
        #expect(result.kind == .unfinished)
        #expect(result.deliveryStatus == .cancelled)
        #expect(session.phase == .ended)
        #expect(session.handle(.finish(requestID: id, outcome: .finalized(text: "late"), at: 3))
            == .ignored(.requestEnded))
        #expect(session.result == result)
    }

    @Test(arguments: ["", " \n\t\u{3000}", "\u{200D}", "\u{0}", "bad\u{1B}[31m"])
    func emptyOrInvalidResultsAreNotSuccess(text: String) {
        let id = UUID()
        var session = SessionFixture.processing(id: id, mode: .syntheticOnly)
        #expect(session.handle(.finish(requestID: id, outcome: .finalized(text: text), at: 3))
            == .rejected(.invalidText))
        #expect(session.phase == .ended)
        #expect(session.reason == .invalidResult)
        #expect(session.result == nil)
        #expect(!session.hasAttemptedDelivery)
    }

    @Test func invalidDraftDoesNotErasePreviousText() {
        let id = UUID()
        var session = SessionFixture.recording(id: id)
        session.handle(.draft(requestID: id, text: "keep", at: 1.25))
        let before = session
        #expect(session.handle(.draft(requestID: id, text: " ", at: 1.5)) == .rejected(.invalidText))
        #expect(session == before)
    }

    @Test func staleCallbacksCannotChangeAnyNewRequestState() {
        let oldID = UUID()
        var session = SessionFixture.processing(id: oldID)
        session.handle(.cancel(requestID: oldID, at: 3))
        let currentID = UUID()
        session.handle(.begin(requestID: currentID, target: SessionFixture.target, at: 4))
        let before = session
        let staleEvents: [DictationSession.Event] = [
            .prepared(requestID: oldID, at: 5),
            .preparationFailed(requestID: oldID, at: 5),
            .release(requestID: oldID, at: 5),
            .draft(requestID: oldID, text: "old draft", at: 5),
            .finish(requestID: oldID, outcome: .finalized(text: "old result"), at: .nan),
            .observeTarget(requestID: oldID, snapshot: nil, at: 5),
            .authorizeDelivery(requestID: oldID, snapshot: SessionFixture.target, at: 5),
            .writeAcknowledged(requestID: oldID, outcome: .confirmed, at: 5),
            .cancel(requestID: oldID, at: 5),
            .advance(requestID: oldID, at: 100)
        ]
        for event in staleEvents {
            #expect(session.handle(event) == .ignored(.staleRequest))
            #expect(session == before)
        }
    }

    @Test func requestIdentifiersCannotBeReusedAfterInterveningRequests() {
        let first = UUID()
        let second = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: first, target: nil, at: 0))
        session.handle(.cancel(requestID: first, at: 1))
        session.handle(.begin(requestID: second, target: nil, at: 2))
        session.handle(.cancel(requestID: second, at: 3))
        let before = session
        #expect(session.handle(.begin(requestID: first, target: nil, at: 4)) == .rejected(.reusedRequestID))
        #expect(session == before)
    }

    @Test(arguments: [Double.nan, Double.infinity, -1, 0.5])
    func invalidOrReversedMonotonicTimeEndsTheRequestSafely(time: Double) {
        let id = UUID()
        var session = SessionFixture.recording(id: id)
        #expect(session.handle(.release(requestID: id, at: time)) == .rejected(.invalidTiming))
        #expect(session.phase == .ended)
        #expect(session.result == nil)
        #expect(!session.hasAttemptedDelivery)
        #expect(session.handle(.finish(requestID: id, outcome: .finalized(text: "late"), at: 2))
            == .ignored(.requestEnded))
        #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 3)) == .accepted)
    }

    @Test func invalidConfigurationAndUnrepresentableDeadlinesAreRejected() {
        for window in [-1, Double.nan, Double.infinity] {
            var session = DictationSession(initiationWindow: window)
            #expect(session.handle(.begin(requestID: UUID(), target: nil, at: 0))
                == .rejected(.invalidConfiguration))
            #expect(session.phase == .idle)
        }
        let id = UUID()
        var session = SessionFixture.recording(id: id)
        #expect(session.handle(.release(requestID: id, at: Double.greatestFiniteMagnitude))
            == .rejected(.invalidTiming))
        #expect(session.phase == .ended)
        #expect(session.releasedAt == nil)
        #expect(!session.hasAttemptedDelivery)
    }

    @Test func invalidReleaseTimingCannotLetPreparationStartLate() {
        let id = UUID()
        var session = DictationSession()
        session.handle(.begin(requestID: id, target: SessionFixture.target, at: 0))
        #expect(session.handle(.release(requestID: id, at: .nan)) == .rejected(.invalidTiming))
        #expect(session.phase == .ended)
        #expect(session.handle(.prepared(requestID: id, at: 1)) == .ignored(.requestEnded))
    }

    @Test func invalidTimingPreservesActualDraftsWithoutAuthorizingDelivery() throws {
        let id = UUID()
        var session = SessionFixture.recording(id: id, mode: .syntheticOnly)
        session.handle(.draft(requestID: id, text: "recover this draft", at: 1.5))
        #expect(session.handle(.release(requestID: id, at: .infinity)) == .rejected(.invalidTiming))
        let result = try #require(session.result)
        #expect(result.kind == .unfinished)
        #expect(result.deliveryStatus == .held)
        #expect(result.text == "recover this draft")
        #expect(!session.hasAttemptedDelivery)
    }

    @Test func invalidStartTimesNeverCreateARequest() {
        for time in [Double.nan, Double.infinity, -1] {
            var session = DictationSession()
            #expect(session.handle(.begin(requestID: UUID(), target: nil, at: time))
                == .rejected(.invalidTiming))
            #expect(session.phase == .idle)
            #expect(session.requestID == nil)
        }
    }
}
