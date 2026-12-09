import BlurtCore
import SwiftUI

struct VocabularyPackImportRequest: Identifiable {
    let id = UUID()
    let input: VocabularyPackLoadedFile
    var targetID: UUID?
}

struct VocabularyPackImportView: View {
    @Bindable var model: BlurtModel
    let request: VocabularyPackImportRequest
    @Environment(\.dismiss) private var dismiss
    @State private var document: VocabularyPackFile
    @State private var enabled = false
    @State private var preview: VocabularyPackPreview?
    @State private var error: String?
    @State private var isPreviewing = false
    @State private var isImporting = false
    @State private var refreshID = UUID()

    init(model: BlurtModel, request: VocabularyPackImportRequest) {
        self.model = model
        self.request = request
        _document = State(initialValue: request.input.document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import vocabulary pack").font(.title2.bold())
            Text("Review this loaded snapshot before applying it. Personal words and switches are never overwritten.")
                .font(.callout).foregroundStyle(.secondary)
            if request.input.isTextList {
                TextField("New pack name", text: $document.pack.name)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isImporting)
                Text("A TXT list creates a new pack, not an update. \(request.input.duplicateCount) repeated lines were skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(document.pack.name).font(.headline)
                    Text("Revision \(document.pack.revision) · \(document.entries.count) terms")
                    Text(document.pack.id.uuidString.lowercased()).font(.caption.monospaced()).textSelection(.enabled)
                    if !document.pack.description.isEmpty { Text(verbatim: document.pack.description).textSelection(.enabled) }
                    ForEach(Array(document.pack.sourceURLs.enumerated()), id: \.offset) {
                        Text(verbatim: $0.element).font(.caption).textSelection(.enabled)
                    }
                    Text("Pack IDs and source addresses do not verify the publisher's identity. Nothing in this file is executed.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let preview {
                        if preview.action == .unchanged {
                            Text("This exact revision is already installed. No changes are needed.").foregroundStyle(.secondary)
                        } else {
                            LabeledContent("New terms", value: "\(preview.added.count)")
                            LabeledContent("Removed terms", value: "\(preview.removed.count)")
                            LabeledContent("Changed terms", value: "\(preview.changed.count)")
                            LabeledContent("Personal overrides kept", value: "\(preview.personalOverlapCount)")
                            LabeledContent("Also in other packs", value: "\(preview.otherPackOverlapCount)")
                            if preview.repeatedAliasCount > 0 {
                                Text("\(preview.repeatedAliasCount) repeated observations are retained unchanged.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if preview.sameNameCount > 0 {
                                Text("Another pack has this name but a different ID. It will not be replaced.")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            if let revision = preview.existingRevision {
                                Text("Update revision \(revision) → \(document.pack.revision). The pack remains \(preview.existingEnabled ? "enabled" : "disabled").")
                                    .font(.callout)
                            } else {
                                Toggle("Enable this new pack after import", isOn: $enabled)
                            }
                            if preview.metadataChanged, let previous = preview.previousMetadata {
                                DisclosureGroup("Changed pack information") {
                                    Text("Previous name: \(previous.name)")
                                    Text("Previous description: \(previous.description)")
                                    ForEach(Array(previous.sourceURLs.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                                }.font(.caption)
                            }
                            termGroup("New terms", entries: preview.added)
                            termGroup("Removed terms", entries: preview.removed)
                            if !preview.changed.isEmpty {
                                DisclosureGroup("Review changed entries") {
                                    LazyVStack(alignment: .leading, spacing: 10) {
                                        ForEach(preview.changed) { change in
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("\(change.previous.term) → \(change.next.term)")
                                                Text("Previous observations: \(change.previous.recognitionAliases.joined(separator: ", "))")
                                                Text("New observations: \(change.next.recognitionAliases.joined(separator: ", "))")
                                            }.font(.caption).textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    termGroup("Review complete pack", entries: document.entries)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(isImporting)
            if isPreviewing { ProgressView("Checking vocabulary").controlSize(.small) }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                Button("Refresh preview") { refreshID = UUID() }.disabled(isImporting)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.disabled(isImporting)
                Button(preview?.action == .unchanged ? "Close" : (preview?.action == .update ? "Update pack" : "Import pack")) {
                    guard let preview else { return }
                    if preview.action == .unchanged { dismiss(); return }
                    isImporting = true
                    let requestedEnabled = enabled
                    Task {
                        if await model.importVocabularyPack(preview, enabled: requestedEnabled) { dismiss() }
                        else {
                            error = model.errorMessage ?? "The pack was not imported."
                            self.preview = nil
                        }
                        isImporting = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isImporting || isPreviewing || model.isBusy || model.isSavingVocabulary
                          || preview?.document != document)
                .accessibilityIdentifier("confirmVocabularyPackImport")
            }
        }
        .padding(24).frame(width: 620, height: 650)
        .interactiveDismissDisabled(isImporting)
        .onChange(of: document) { refreshID = UUID() }
        .task(id: refreshID) { await refreshPreview() }
    }

    private func termGroup(_ title: String, entries: [VocabularyPackEntry]) -> some View {
        DisclosureGroup("\(title) (\(entries.count))") {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: entry.term).fontWeight(.medium)
                        if !entry.recognitionAliases.isEmpty {
                            Text(verbatim: entry.recognitionAliases.joined(separator: ", ")).foregroundStyle(.secondary)
                        }
                    }.font(.caption).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func refreshPreview() async {
        preview = nil
        error = nil
        isPreviewing = true
        defer { if !Task.isCancelled { isPreviewing = false } }
        do {
            if let target = request.targetID,
               request.input.isTextList || target != document.pack.id { throw VocabularyPackError.incorrectTarget }
            let result = try await model.previewVocabularyPack(document)
            guard !Task.isCancelled else { return }
            preview = result
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
