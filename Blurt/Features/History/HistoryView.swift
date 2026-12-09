import SwiftUI
import Foundation
import BlurtCore
import BlurtSpeech

struct HistoryView: View {
    @Bindable var model: BlurtModel
    @State private var selection: UUID?
    @State private var searchText = ""
    @State private var confirmsClear = false

    private var records: [TranscriptRecord] {
        guard !searchText.isEmpty else { return model.history }
        return model.history.filter { record in
            DictationResultVariant.allCases.contains {
                record.text(for: $0)?.localizedCaseInsensitiveContains(searchText) == true
            }
        }
    }

    private var selectedRecord: TranscriptRecord? {
        model.history.first { $0.id == selection }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    TextField("Search local history", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("historySearch")
                    Button(role: .destructive) {
                        confirmsClear = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete all local history")
                    .disabled(model.history.isEmpty || model.isSavingHistory || model.isBusy)
                }
                .padding()

                if model.isInitializing {
                    ProgressView("Loading local history")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !model.isHistoryAvailable {
                    ContentUnavailableView(
                        "History unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(model.historyLoadError ?? "Local history could not be opened.")
                    )
                } else if records.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No local history" : "No matching transcripts",
                        systemImage: "clock",
                        description: Text("Transcripts are kept locally for seven days. Recordings are not archived.")
                    )
                } else {
                    List(records, selection: $selection) { record in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: record.text)
                                .lineLimit(2)
                            HStack {
                                Text(record.createdAt, style: .relative)
                                Spacer()
                                if record.kind == .unfinished {
                                    Label("Unfinished", systemImage: "exclamationmark.triangle")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                        .tag(record.id)
                        .contextMenu {
                            Button("Copy") { model.copyTranscript(record) }
                            Button("Delete", role: .destructive) {
                                Task { await model.deleteTranscript(record) }
                            }
                            .disabled(model.isSavingHistory || model.isBusy)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 250, idealWidth: 330)

            if let record = selectedRecord {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.kind == .finalized ? "Transcript" : "Unfinished draft")
                                    .font(.title2.bold())
                                Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await model.deleteTranscript(record) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(model.isSavingHistory || model.isBusy)
                        }

                        HistoryTranscriptVersions(record: record) { model.copyTranscript(record, variant: $0) }
                            .disabled(model.isBusy)

                        Divider()
                        LabeledContent("Language", value: record.localeIdentifier)
                        LabeledContent("Model", value: LocalSpeechEngine.modelName(for: record.recognitionModelIdentifier))
                        LabeledContent("Delivery status", value: record.deliveryStatus.rawValue.capitalized)
                        if let milliseconds = record.processingMilliseconds {
                            LabeledContent("Processing time", value: String(format: "%.0f ms", milliseconds))
                        }
                        Text("Processing time is not automatic-delivery latency. Deleting this record does not remove text from other apps or the clipboard.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                }
                .frame(minWidth: 350)
            } else {
                ContentUnavailableView("Select a transcript", systemImage: "text.alignleft")
                    .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("History")
        .confirmationDialog("Delete all local history?", isPresented: $confirmsClear) {
            Button("Delete all history", role: .destructive) {
                Task {
                    await model.clearHistory()
                    if model.history.isEmpty { selection = nil }
                }
            }
        } message: {
            Text("This removes Blurt's local records. It does not recall text already copied or sent elsewhere.")
        }
    }
}
