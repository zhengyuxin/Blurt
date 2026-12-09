import Foundation
import Testing
@testable import BlurtCore

@Suite("Live draft ownership")
struct LiveDraftStateTests {
    @Test func hypothesesReplaceEachOtherWithoutCreatingFinalResults() {
        let id = UUID()
        var session = recording(id)
        session.handle(.draft(requestID: id, text: "deploy pod", at: 2))
        session.handle(.draft(requestID: id, text: "deploy the Pod", at: 4))
        #expect(session.draft == "deploy the Pod")
        #expect(session.result == nil)
        #expect(session.phase == .recording)
    }

    @Test func aWithdrawnHypothesisCannotBecomeAnUnfinishedResultLater() {
        let id = UUID()
        var session = recording(id)
        session.handle(.draft(requestID: id, text: "withdrawn candidate", at: 2))
        #expect(session.handle(.draft(requestID: id, text: nil, at: 3)) == .accepted)
        #expect(session.draft == nil)
        session.handle(.finish(requestID: id, outcome: .failed(draft: nil), at: 4))
        #expect(session.result == nil)
    }

    @Test func aLateDraftCannotOverwriteFinalReviewOrAnotherRequest() {
        let id = UUID()
        var session = recording(id)
        session.handle(.draft(requestID: id, text: "draft", at: 2))
        session.handle(.release(requestID: id, at: 3))
        session.handle(.finish(requestID: id, outcome: .finalized(text: "final"), at: 4))
        #expect(session.draft == nil)
        #expect(session.handle(.draft(requestID: id, text: "late", at: 5)) == .ignored(.requestEnded))
        #expect(session.result?.text == "final")
        let next = UUID()
        session.handle(.begin(requestID: next, target: nil, at: 6))
        session.handle(.prepared(requestID: next, at: 6.1))
        #expect(session.handle(.draft(requestID: id, text: "old request", at: 7)) == .ignored(.staleRequest))
        #expect(session.draft == nil)
    }

    @Test func invalidFinalTextRetainsOnlyTheRealPreviewAsAnUnfinishedReview() {
        let id = UUID()
        var session = recording(id)
        session.handle(.draft(requestID: id, text: "recoverable preview", at: 2))
        session.handle(.release(requestID: id, at: 3))
        let transition = session.handle(.finish(
            requestID: id, outcome: .finalized(text: "\u{0}"), at: 4
        ))
        #expect(transition == .rejected(.invalidText))
        #expect(session.result?.text == "recoverable preview")
        #expect(session.result?.kind == .unfinished)
        #expect(session.result?.deliveryStatus == .held)
        #expect(session.draft == nil)
        #expect(!session.isBusy)
    }

    private func recording(_ id: UUID) -> DictationSession {
        var session = DictationSession(automaticDelivery: .disabled)
        session.handle(.begin(requestID: id, target: nil, at: 0))
        session.handle(.prepared(requestID: id, at: 0.1))
        return session
    }
}
