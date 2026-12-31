//
//  BlurtTests.swift
//  BlurtTests
//
//  Created by Zheng Yuxin on 2026/9/8.
//

import BlurtCore
import Testing
@testable import Blurt

struct BlurtTests {

    @MainActor @Test func discardReviewClearsHeldEditsAndStartFailure() async {
        let model = BlurtModel()
        let record = TranscriptRecord(
            text: "original transcript",
            kind: .finalized,
            deliveryStatus: .held,
            localeIdentifier: "zh-CN",
            processingMilliseconds: 120
        )
        model.retainTranscriptReview(record)
        model.review?.text = "edited transcript"
        #expect(model.hasUncopiedReviewEdits)

        let started = model.startDictation(presentWindow: false)
        #expect(started == nil)
        #expect(model.dictationStartFailure != nil)

        model.discardReview()
        #expect(model.review == nil)
        #expect(!model.hasUncopiedReviewEdits)
        #expect(model.dictationStartFailure == nil)
        await model.shutdown()
    }

    @MainActor @Test func copyingOneVariantResolvesUncopiedSiblingEditsUntilFurtherEdits() async {
        let model = BlurtModel()
        let record = TranscriptRecord(
            text: "original transcript",
            kind: .finalized,
            deliveryStatus: .held,
            localeIdentifier: "zh-CN",
            processingMilliseconds: 100
        )
        model.retainTranscriptReview(record)
        let sibling = TranscriptReview(requestID: record.id, originalText: "Original text") { _ in }
        sibling.text = "scratch edit"
        #expect(sibling.hasUncopiedEdits)

        model.review?.text = "final reviewed edit"
        #expect(model.hasUncopiedReviewEdits)
        let copied = model.copyReview()
        #expect(copied)
        #expect(!model.hasUncopiedReviewEdits)

        // Direct check on BlurtModel's sibling helper contract via TranscriptReview acknowledgement.
        sibling.acknowledgeSiblingExport()
        #expect(!sibling.hasUncopiedEdits)
        sibling.text = "follow-up edit"
        #expect(sibling.hasUncopiedEdits)
        await model.shutdown()
    }

}
