import BlurtCore
import BlurtSpeech
import Foundation
import SwiftUI

struct TranscriptReviewCard: View {
    @Bindable var model: BlurtModel
    var copyTitle = "Copy"
    var showsInsertionStatus = true
    var onCopied: @MainActor @Sendable () -> Void = {}
    var onInserted: @MainActor @Sendable () -> Void = {}
    var onDismissed: @MainActor @Sendable () -> Void = {}

    var body: some View {
        if let review = model.review, let record = model.latestTranscript,
           review.requestID == record.id {
            VStack(alignment: .leading, spacing: 10) {
                TranscriptResultSwitcher(
                    showsPolished: Binding(get: { model.showsPolishedResult }, set: { model.setShowsPolishedResult($0) }),
                    onDismiss: {
                        model.discardReview()
                        if model.review == nil { onDismissed() }
                    },
                    canDismiss: !model.isBusy && !model.isSavingHistory,
                    insertionHint: model.quickInsertHint,
                    isBusy: model.isBusy
                ) {
                    original(review, record: record)
                } polished: {
                    if record.kind != .finalized {
                        Label("This draft is unfinished; polishing was not started.",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if model.cloudText.requestID == record.id {
                        BilingualReviewCards(model: model, onInserted: { onInserted() })
                    } else {
                        Text(model.cloudText.settings.enabled
                             ? "No polished result yet. The original remains available above."
                             : "Cloud processing is off. Enable it in Services to polish future dictations.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if showsInsertionStatus,
                   model.reviewedInsertion.phase == .blocked || model.reviewedInsertion.phase == .pasteRequested {
                    Text(model.reviewedInsertion.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("reviewedInsertionStatus")
                }
                if model.hasUnsavedTranscript {
                    HStack {
                        Label("Original not saved", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Retry saving") { Task { await model.retrySaveLatest() } }
                            .disabled(model.isBusy || model.isSavingHistory)
                    }.font(.caption)
                }
                if model.hasUnsavedPolishedHistory {
                    HStack {
                        Label(
                            model.isSavingHistory ? "Saving generated results..." : "Generated results not saved",
                            systemImage: model.isSavingHistory ? "clock" : "exclamationmark.triangle"
                        )
                        .foregroundStyle(model.isSavingHistory ? Color.secondary : Color.orange)
                        Spacer()
                        Button("Retry saving") { Task { await model.retrySavePolishedHistory() } }
                            .disabled(model.isSavingHistory || model.isBusy || model.hasUnsavedTranscript)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func original(_ review: TranscriptReview, record: TranscriptRecord) -> some View {
        ReviewResultCard(
            review: review,
            title: record.kind == .finalized ? "Original" : "Unfinished draft",
            symbol: record.kind == .finalized ? "text.alignleft" : "exclamationmark.triangle",
            isBusy: model.isBusy, canInsert: model.canInsertReview, copyTitle: copyTitle,
            editorIdentifier: "transcriptReviewEditor",
            copyIdentifier: "copyReviewedTranscript", insertIdentifier: "insertReviewedTranscript",
            onCopy: { if model.copyReview() { onCopied() } },
            onInsert: {
                Task { if await model.insertReview() { onInserted() } }
            },
            onDismiss: nil, canDismiss: !model.isSavingHistory,
            isSelected: model.selectedInsertionVariant == .original,
            onSelect: { model.selectResultForInsertion(.original) }
        ) {
            LabeledContent("Model", value: LocalSpeechEngine.modelName(for: record.recognitionModelIdentifier))
            if let milliseconds = record.processingMilliseconds {
                LabeledContent("Recognition time", value: String(format: "%.0f ms", milliseconds))
            }
            if model.supportsReviewInsertion {
                Text(model.reviewedInsertion.message)
                Text("Insert replaces the clipboard and requests one paste; it never sends Enter or confirms delivery. Window mode cannot check the field, caret or selection. Keep the editing position unchanged; a selection may be replaced. Do not use passwords or command consoles.")
            }
            Text("Copy exports only the chosen text. Edits do not change saved history. Closing keeps your edits; dismissing does not delete history.")
        }
    }
}

struct TranscriptResultSwitcher<Original: View, Polished: View>: View {
    @Binding var showsPolished: Bool
    var onDismiss: (@MainActor () -> Void)?
    var canDismiss = true
    var insertionHint: String?
    var isBusy = false
    @ViewBuilder var original: () -> Original
    @ViewBuilder var polished: () -> Polished

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Polish", isOn: $showsPolished)
                    .toggleStyle(.switch)
                    .fixedSize()
                    .disabled(isBusy)
                    .help("The original stays visible. Show or hide polished cards without a new cloud request. The selected output is remembered for this dictation's app.")
                    .accessibilityIdentifier("polishResultSwitch")
                Spacer()
                if let insertionHint {
                    Text(insertionHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let onDismiss {
                    Button("Dismiss result", role: .destructive, action: onDismiss)
                        .disabled(!canDismiss)
                        .fixedSize()
                        .help("Dismiss this result without deleting saved history")
                        .accessibilityIdentifier("dismissTranscriptResult")
                }
            }
            original()
            if showsPolished { polished() }
        }
    }
}
