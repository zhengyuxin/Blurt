import Foundation
import Testing
@testable import BlurtCore

@Suite("Explicit transcript review")
@MainActor
struct TranscriptReviewTests {
    @Test func recognitionAndEditingDoNotTouchTheClipboard() {
        var exports: [String] = []
        let review = TranscriptReview(requestID: UUID(), originalText: "Recognized text") {
            exports.append($0)
        }
        review.text = "Reviewed text"
        #expect(exports.isEmpty)
        #expect(review.originalText == "Recognized text")
        #expect(review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)
    }

    @Test func explicitCopyExportsExactlyTheReviewedText() throws {
        var exports: [String] = []
        let review = TranscriptReview(requestID: UUID(), originalText: "original") {
            exports.append($0)
        }
        review.text = "  第一行\nsecond line  "
        try review.copy()
        #expect(exports == ["  第一行\nsecond line  "])
        #expect(review.isCurrentTextCopied)
        #expect(!review.hasUncopiedEdits)
        #expect(review.originalText == "original")
    }

    @Test func explicitCopyCanReturnAnOwnershipReceiptWithoutChangingItsContract() throws {
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in
            Issue.record("The default writer should not run for an explicit alternate export.")
        }
        review.text = "  reviewed\ntext  "
        let receipt = try review.copy { text in
            #expect(text == "  reviewed\ntext  ")
            return 42
        }
        #expect(receipt == 42)
        #expect(review.isCurrentTextCopied)
        #expect(review.originalText == "original")
    }

    @Test func failedCopyKeepsEditsAndDoesNotClaimSuccess() {
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in
            throw FixtureError.unavailable
        }
        review.text = "edited"
        #expect(throws: FixtureError.unavailable) { try review.copy() }
        #expect(review.text == "edited")
        #expect(review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)
    }

    @Test func failedRepeatCopyRevokesTheEarlierCopyMarker() throws {
        var clipboard = ""
        var fails = false
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { text in
            clipboard = ""
            if fails { throw FixtureError.unavailable }
            clipboard = text
        }
        review.text = "edited"
        try review.copy()
        #expect(review.isCurrentTextCopied)
        fails = true
        #expect(throws: FixtureError.unavailable) { try review.copy() }
        #expect(clipboard.isEmpty)
        #expect(!review.isCurrentTextCopied)
        #expect(review.hasUncopiedEdits)
    }

    @Test func historyRemovalCannotReleaseUncopiedEditsOrAnUnsavedOriginal() throws {
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in }
        #expect(review.canReleaseAfterHistoryRemoval(originalIsUnsaved: false))
        #expect(!review.canReleaseAfterHistoryRemoval(originalIsUnsaved: true))
        review.text = "manual correction"
        #expect(!review.canReleaseAfterHistoryRemoval(originalIsUnsaved: false))
        try review.copy()
        #expect(review.canReleaseAfterHistoryRemoval(originalIsUnsaved: false))
        review.text = "newer correction"
        #expect(!review.canReleaseAfterHistoryRemoval(originalIsUnsaved: false))
    }

    @Test func blankCopyIsRejectedBeforeCallingTheClipboard() {
        var calls = 0
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in calls += 1 }
        review.text = " \n\t"
        #expect(!review.canCopy)
        #expect(throws: TranscriptReviewError.emptyText) { try review.copy() }
        #expect(calls == 0)
    }

    @Test(arguments: ["", " \n\t"])
    func clearingTheReviewDoesNotBlockTheNextRecording(text: String) {
        var exports: [String] = []
        let review = TranscriptReview(requestID: UUID(), originalText: "saved recognition") {
            exports.append($0)
        }
        review.text = "manual correction"
        #expect(review.hasUncopiedEdits)
        review.text = text
        #expect(!review.canCopy)
        #expect(!review.hasUncopiedEdits)
        #expect(review.canReleaseAfterHistoryRemoval(originalIsUnsaved: false))
        #expect(!review.canReleaseAfterHistoryRemoval(originalIsUnsaved: true))
        #expect(review.originalText == "saved recognition")
        #expect(exports.isEmpty)
        review.restoreOriginal()
        #expect(review.text == "saved recognition")
    }

    @Test func furtherEditsNeedAnotherExplicitCopy() throws {
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in }
        review.text = "first edit"
        try review.copy()
        review.text = "second edit"
        #expect(review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)
        review.restoreOriginal()
        #expect(review.text == "original")
        #expect(!review.hasUncopiedEdits)
    }

    @Test func reentrantEditDuringCopyIsNotMarkedCopied() throws {
        let holder = ReviewHolder()
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in
            holder.review?.text = "newer edit"
        }
        holder.review = review
        review.text = "sent edit"
        try review.copy()
        #expect(review.text == "newer edit")
        #expect(!review.isCurrentTextCopied)
        #expect(review.hasUncopiedEdits)
    }

    @MainActor
    private final class ReviewHolder {
        weak var review: TranscriptReview?
    }

    @Test func originalHistoryTextDoesNotNeedToBeCopiedBeforeAnotherRequest() {
        let review = TranscriptReview(requestID: UUID(), originalText: "saved original") { _ in }
        #expect(!review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)
    }

    @Test func acknowledgingSiblingExportUnblocksUncopiedScratchEditsUntilEditedAgain() {
        let review = TranscriptReview(requestID: UUID(), originalText: "original") { _ in }
        review.text = "scratch edit"
        #expect(review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)

        review.acknowledgeSiblingExport()
        #expect(!review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)

        review.text = "another edit"
        #expect(review.hasUncopiedEdits)
        #expect(!review.isCurrentTextCopied)
    }

    @Test func manualResultsRemainAvailableBeyondTheFormerDeliveryWindow() throws {
        let requestID = UUID()
        var session = DictationSession(automaticDelivery: .disabled)
        session.handle(.begin(requestID: requestID, target: nil, at: 0))
        session.handle(.prepared(requestID: requestID, at: 0.1))
        session.handle(.release(requestID: requestID, at: 1))
        session.handle(.finish(
            requestID: requestID, outcome: .finalized(text: "Complete local result"), at: 20
        ))
        let result = try #require(session.result)
        #expect(result.text == "Complete local result")
        #expect(result.kind == .finalized)
        #expect(result.deliveryStatus == .held)
        #expect(!session.hasAttemptedDelivery)
        #expect(!session.isBusy)
    }

    private enum FixtureError: Error, Equatable { case unavailable }
}
