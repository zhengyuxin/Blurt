import Foundation
import Testing
@testable import BlurtCore

@Suite("Explicit reviewed insertion")
@MainActor
struct ReviewedInsertionTests {
    private func target(_ id: UUID = UUID()) -> ReviewedInsertionTarget {
        .init(requestID: id, applicationName: "Sublime Text", bundleIdentifier: "com.sublimetext.4")
    }

    @Test func bindingAndReviewingDoNotCopyOrPaste() {
        let state = ReviewedInsertion()
        let target = target()
        state.bind(target)
        #expect(state.canRequest(requestID: target.requestID, text: "reviewed"))
        #expect(state.phase == .available)
        #expect(!state.isInProgress)
    }

    @Test func explicitActionCopiesExactTextAndRequestsOnlyOnePaste() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        var exports: [String] = []
        let text = "  第一行\nsecond line\t  "
        let issued = await state.request(
            requestID: target.requestID, text: text, using: transport,
            reviewIsCurrent: { true }, copy: { exports.append($0); return 7 }
        )
        #expect(issued)
        #expect(exports == [text])
        #expect(transport.events == ["prepare", "validate", "preparePaste:7", "post"])
        #expect(state.phase == .pasteRequested)
        let repeated = await state.request(
            requestID: target.requestID, text: text, using: transport,
            reviewIsCurrent: { true }, copy: { exports.append($0); return 8 }
        )
        #expect(!repeated)
        #expect(exports.count == 1)
        #expect(transport.posts == 1)
    }

    @Test func wrongRequestAndUnsafePayloadNeverReachTheTransport() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        for text in ["", " \n\t", "bad\u{1b}[0m", "bad\u{0}", String(repeating: "a", count: 65_537)] {
            let issued = await state.request(
                requestID: target.requestID, text: text, using: transport,
                reviewIsCurrent: { true }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
            )
            #expect(!issued)
        }
        let issued = await state.request(
            requestID: UUID(), text: "valid", using: transport,
            reviewIsCurrent: { true }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
        )
        #expect(!issued)
        #expect(transport.events.isEmpty)
    }

    @Test func cancellationDuringActivationCannotCopyOrPaste() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        transport.onPrepare = { state.cancel() }
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
        )
        #expect(!issued)
        #expect(transport.posts == 0)
        #expect(!state.isInProgress)
    }

    @Test func reviewChangedWhileActivatingDoesNotExportAnOldVersion() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        let version = Version()
        state.bind(target)
        transport.onPrepare = { version.current = false }
        let issued = await state.request(
            requestID: target.requestID, text: "old", using: transport,
            reviewIsCurrent: { version.current }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
        )
        #expect(!issued)
        #expect(transport.posts == 0)
    }

    @Test func cancellationDuringCopyLeavesTheExportButDoesNotPaste() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        var exports: [String] = []
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: {
                exports.append($0)
                state.cancel()
                return 1
            }
        )
        #expect(!issued)
        #expect(exports == ["reviewed"])
        #expect(transport.posts == 0)
    }

    @Test func transportFailureAndLateFailureCannotPoisonANewerTarget() async {
        let state = ReviewedInsertion()
        let old = target()
        let newer = target()
        let transport = Transport()
        state.bind(old)
        transport.onPrepare = {
            state.bind(newer)
            throw Failure.unavailable
        }
        let issued = await state.request(
            requestID: old.requestID, text: "old", using: transport,
            reviewIsCurrent: { true }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
        )
        #expect(!issued)
        #expect(state.target == newer)
        #expect(state.phase == .available)
    }

    @Test func finalNativeCheckCanRefuseWithoutClaimingAPaste() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        transport.mayPost = false
        state.bind(target)
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: { _ in 1 }
        )
        #expect(!issued)
        #expect(state.phase == .blocked)
        #expect(transport.posts == 0)
        #expect(!state.canRequest(requestID: target.requestID, text: "reviewed"))
    }

    @Test func reentrantReviewValidationCannotRestoreCancelledAuthority() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        let version = Version()
        state.bind(target)
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: {
                version.checks += 1
                if version.checks == 4 { state.cancel() }
                return true
            },
            copy: { _ in 1 }
        )
        #expect(!issued)
        #expect(transport.posts == 0)
    }

    @Test func permissionOrTargetFailureBeforeCopyKeepsTheClipboardUntouched() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        transport.onValidate = { throw Failure.unavailable }
        state.bind(target)
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: { _ in Issue.record("Unexpected copy"); return 1 }
        )
        #expect(!issued)
        #expect(state.phase == .blocked)
        #expect(transport.posts == 0)
    }

    @Test func failedClipboardExportCannotPrepareAPaste() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: { _ in throw Failure.unavailable }
        )
        #expect(!issued)
        #expect(transport.events == ["prepare", "validate"])
        #expect(state.phase == .blocked)
    }

    @Test func cancellationDuringFinalPastePreparationCannotPost() async {
        let state = ReviewedInsertion()
        let target = target()
        let transport = Transport()
        state.bind(target)
        transport.onMakePaste = { state.cancel() }
        let issued = await state.request(
            requestID: target.requestID, text: "reviewed", using: transport,
            reviewIsCurrent: { true }, copy: { _ in 1 }
        )
        #expect(!issued)
        #expect(transport.posts == 0)
    }

    private final class Version {
        var current = true
        var checks = 0
    }
    private enum Failure: Error { case unavailable }

    private final class Transport: ReviewedInsertionTransport {
        var events: [String] = []
        var posts = 0
        var mayPost = true
        var onPrepare: @MainActor () throws -> Void = {}
        var onValidate: @MainActor () throws -> Void = {}
        var onMakePaste: @MainActor () throws -> Void = {}

        func prepare(_ target: ReviewedInsertionTarget) async throws {
            events.append("prepare")
            try onPrepare()
        }

        func validate(_ target: ReviewedInsertionTarget) throws {
            events.append("validate")
            try onValidate()
        }

        func preparePaste(
            _ target: ReviewedInsertionTarget, text: String, clipboardChangeCount: Int
        ) throws -> PreparedReviewedPaste {
            events.append("preparePaste:\(clipboardChangeCount)")
            try onMakePaste()
            return PreparedReviewedPaste { [self] in
                guard mayPost else { return false }
                events.append("post")
                posts += 1
                return true
            }
        }
    }
}
