import Foundation
import Testing
import BlurtCore

enum SessionFixture {
    static let target = DictationSession.TargetSnapshot(
        identity: "synthetic-editor", selectionRevision: "selection-1",
        contentRevision: "content-1", isQualified: true
    )

    static func recording(
        id: UUID, mode: DictationSession.AutomaticDelivery = .disabled,
        target: DictationSession.TargetSnapshot? = target
    ) -> DictationSession {
        var session = DictationSession(automaticDelivery: mode)
        #expect(session.handle(.begin(requestID: id, target: target, at: 0)) == .accepted)
        #expect(session.handle(.prepared(requestID: id, at: 1)) == .accepted)
        return session
    }

    static func processing(
        id: UUID, mode: DictationSession.AutomaticDelivery = .disabled,
        target: DictationSession.TargetSnapshot? = target
    ) -> DictationSession {
        var session = recording(id: id, mode: mode, target: target)
        #expect(session.handle(.release(requestID: id, at: 2)) == .accepted)
        return session
    }

    static func ready(id: UUID) -> DictationSession {
        var session = processing(id: id, mode: .syntheticOnly)
        #expect(session.handle(.finish(requestID: id, outcome: .finalized(text: "final"), at: 3)) == .accepted)
        return session
    }

    static func writing(id: UUID) throws -> DictationSession {
        var session = ready(id: id)
        let transition = session.handle(.authorizeDelivery(requestID: id, snapshot: target, at: 4))
        guard case .syntheticWriteAuthorized = transition else {
            Issue.record("Expected a synthetic write authorization, got \(transition)")
            throw FixtureError.noAuthorization
        }
        return session
    }

    enum FixtureError: Error {
        case noAuthorization
    }
}
