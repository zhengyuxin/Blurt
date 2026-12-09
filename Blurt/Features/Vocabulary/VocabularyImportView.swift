import BlurtCore
import BlurtSpeech
import Foundation
import SwiftUI

struct VocabularyImportView: View {
    @Bindable var model: BlurtModel
    @Environment(\.dismiss) private var dismiss
    @State private var pastedTerms = ""
    @State private var enableNewTerms = true
    @State private var preview: VocabularyImportPreview?
    @State private var previewError: String?
    @State private var isPreviewing = false
    @State private var isImporting = false
    @State private var previewGeneration = UUID()
    @State private var previewInputKey: String?

    private var terms: [String] {
        pastedTerms.split(whereSeparator: \.isNewline).map(String.init)
    }

    private var inputKey: String {
        "\(enableNewTerms)|\(pastedTerms)"
    }

    static func canImport(
        preview: VocabularyImportPreview?, previewMatchesInput: Bool,
        isPreviewing: Bool, isImporting: Bool, isBusy: Bool
    ) -> Bool {
        guard !isPreviewing, !isImporting, !isBusy, previewMatchesInput, let preview else { return false }
        return !preview.additions.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Paste personal terms")
                .font(.title2.bold())
            Text("Paste one term per line into your personal vocabulary. Existing terms, switches and recognition observations are preserved. File and starter-pack imports stay in separate managed collections.")
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Additional terms, one per line").font(.headline)
                        TextEditor(text: $pastedTerms)
                            .font(.body.monospaced())
                            .frame(height: 100)
                            .border(Color.secondary.opacity(0.3))
                            .accessibilityIdentifier("bulkVocabularyText")
                    }

                    Toggle("Enable newly added terms", isOn: $enableNewTerms)
                    Text("Existing personal entries are never re-enabled or overwritten by this import.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if isPreviewing {
                        ProgressView("Preparing import preview")
                            .controlSize(.small)
                    } else if let preview {
                        GroupBox("Import preview") {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent("New terms", value: "\(preview.additions.count)")
                                LabeledContent("Existing entries kept", value: "\(preview.existingCount)")
                                LabeledContent("Repeated input skipped", value: "\(preview.duplicateCount)")
                                LabeledContent("Enabled after import", value: "\(preview.enabledCountAfterImport)")
                                if !preview.additions.isEmpty {
                                    DisclosureGroup("Review new terms") {
                                        Text(verbatim: preview.additions.joined(separator: "\n"))
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .padding(5)
                        }
                        if model.engine.supportsVocabulary {
                            Text("All entries can stay enabled. Each recording selects whole terms within the model's context budget and reports partial coverage.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("The selected standard model does not consume vocabulary hints. These entries remain saved for a compatible model; enabling more terms does not block recording.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let previewError {
                        Text(previewError)
                            .foregroundStyle(.red)
                    }
                    Text("Canonical names are recognition hints, not guaranteed corrections or automatic replacement rules.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.trailing, 6)
                .disabled(isImporting)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(isImporting)
                Button("Import \(preview?.additions.count ?? 0) terms") {
                    isImporting = true
                    previewError = nil
                    let requestedTerms = terms
                    let enabled = enableNewTerms
                    Task {
                        if await model.importVocabulary(terms: requestedTerms, enabled: enabled) {
                            dismiss()
                        } else {
                            previewError = model.errorMessage ?? "Import failed; no partial batch was applied."
                        }
                        isImporting = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!Self.canImport(
                    preview: preview, previewMatchesInput: previewInputKey == inputKey,
                    isPreviewing: isPreviewing, isImporting: isImporting, isBusy: model.isBusy
                ))
                .accessibilityIdentifier("confirmVocabularyImport")
            }
        }
        .padding(24)
        .frame(width: 640, height: 750)
        .interactiveDismissDisabled(isImporting)
        .task(id: inputKey) { await refreshPreview() }
    }

    private func refreshPreview() async {
        let generation = UUID()
        previewGeneration = generation
        preview = nil
        previewInputKey = nil
        previewError = nil
        isPreviewing = true
        let requestedTerms = terms
        let enabled = enableNewTerms
        let key = inputKey
        defer {
            if previewGeneration == generation { isPreviewing = false }
        }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let value = try await model.previewVocabularyImport(terms: requestedTerms, enabled: enabled)
            guard !Task.isCancelled, previewGeneration == generation else { return }
            preview = value
            previewInputKey = key
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, previewGeneration == generation else { return }
            previewError = (error as? LocalizedError)?.errorDescription ?? "Unable to prepare the import preview."
        }
    }
}
