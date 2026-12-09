import BlurtCore
import Foundation
import SwiftUI

struct BilingualReviewCards: View {
    @Bindable var model: BlurtModel
    var onInserted: @MainActor @Sendable () -> Void = {}

    var body: some View {
        if model.cloudText.requestID == model.latestTranscript?.id,
           model.cloudText.requestID != nil {
            VStack(alignment: .leading, spacing: 10) {
                if model.cloudText.isProcessing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Translating and polishing...")
                        if let started = model.cloudText.processingStartedAt {
                            Text(started, style: .timer)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Cancel") { model.cloudText.cancel() }
                    }.font(.callout)
                }
                if let error = model.cloudText.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                    Button("Retry translation and polish") { model.retryCloudText() }
                        .disabled(model.isBusy || !model.cloudText.settings.enabled)
                }
                ForEach(languageOrder, id: \.self) { language in
                    let review = language == .chinese ? model.cloudText.chineseReview : model.cloudText.englishReview
                    let text = language == .chinese ? model.cloudText.preview.chinese : model.cloudText.preview.english
                    if let review {
                        variant(review, kind: language == .chinese ? .chinese : .english)
                    } else if model.cloudText.isProcessing || !text.isEmpty {
                        StreamingResultCard(
                            title: language == .chinese ? "Simplified Chinese" : "English",
                            text: text, isProcessing: model.cloudText.isProcessing
                        )
                    }
                }
            }
        }
    }

    private var languageOrder: [BilingualLanguage] {
        model.cloudText.preferredLanguage == .english ? [.english, .chinese] : [.chinese, .english]
    }

    private func variant(_ review: TranscriptReview, kind: DictationResultVariant) -> some View {
        BilingualVariantCard(
            review: review, title: kind.title, isBusy: model.isBusy,
            showsInsert: model.supportsReviewInsertion, canInsert: model.canInsertCloudReview(review),
            processingSeconds: model.cloudText.processingSeconds,
            firstPreviewSeconds: model.cloudText.firstPreviewSeconds,
            deployment: model.cloudText.resultDeployment,
            isSelected: model.selectedInsertionVariant == kind,
            onSelect: { model.selectResultForInsertion(kind) },
            onCopy: { _ = model.copyCloudReview(review) },
            onInsert: {
                Task {
                    if await model.insertCloudReview(review) { onInserted() }
                }
            }
        )
    }
}

struct BilingualVariantCard: View {
    @Bindable var review: TranscriptReview
    let title: String
    let isBusy: Bool
    let showsInsert: Bool
    let canInsert: Bool
    var processingSeconds: Double?
    var firstPreviewSeconds: Double?
    var deployment = ""
    var isSelected = false
    var onSelect: (@MainActor @Sendable () -> Void)?
    var onCopy: @MainActor () -> Void
    var onInsert: @MainActor () -> Void

    var body: some View {
        ReviewResultCard(
            review: review, title: title, symbol: "sparkles",
            isBusy: isBusy, canInsert: showsInsert && canInsert,
            onCopy: { onCopy() }, onInsert: { onInsert() },
            isSelected: isSelected,
            onSelect: onSelect.map { action in { @MainActor @Sendable in action() } }
        ) {
            Text("Translated and polished with Azure. Check facts, negations, quantities and identifiers before use.")
            if let processingSeconds {
                LabeledContent("Cloud processing", value: String(format: "%.2f s", processingSeconds))
            }
            if let firstPreviewSeconds {
                LabeledContent("First preview", value: String(format: "%.2f s", firstPreviewSeconds))
            }
            if !deployment.isEmpty { LabeledContent("Deployment", value: deployment) }
            Text("Copy and Insert use this version only. Insert requests one paste without sending. Edits do not change the saved recognition original.")
        }
    }

}

struct StreamingResultCard: View {
    let title: String
    let text: String
    let isProcessing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: "sparkles").font(.subheadline.weight(.semibold))
                Spacer()
                Text(isProcessing ? "Generating" : "Unfinished preview")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(text.isEmpty ? "Waiting for text..." : text)
                .font(.body)
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
        }
        .padding(12)
        .blurtCard()
        .accessibilityIdentifier("streaming-\(title)")
    }
}
