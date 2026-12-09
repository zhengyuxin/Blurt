import BlurtCore
import BlurtSpeech
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum VocabularyCollection: Hashable {
    case personal, effective, pack(UUID)
}

private enum VocabularyDeletion {
    case personal(VocabularyEntry), pack(InstalledVocabularyPack)
}

private struct VocabularyDisplayRow: Identifiable {
    let entry: ResolvedVocabularyTerm
    let source: String
    let status: String
    /// The editable personal entry backing this row, when the row is shown in the Personal collection.
    var personal: VocabularyEntry? = nil
    var id: VocabularyTermSource { entry.id }
}

struct VocabularyView: View {
    @Bindable var model: BlurtModel
    @State private var selection: VocabularyCollection? = .personal
    @State private var selectedTerms = Set<VocabularyTermSource>()
    @State private var filter = ""
    @State private var editingEntry: VocabularyEntry?
    @State private var isAdding = false
    @State private var isPasting = false
    @State private var isChoosingFile = false
    @State private var isReadingFile = false
    @State private var updateTarget: UUID?
    @State private var importRequest: VocabularyPackImportRequest?
    @State private var exportRequest: VocabularyPackExportRequest?
    @State private var infoPack: InstalledVocabularyPack?
    @State private var deletion: VocabularyDeletion?
    @State private var fileError: String?

    init(model: BlurtModel, initialCollection: VocabularyCollection = .personal) {
        self.model = model
        _selection = State(initialValue: initialCollection)
    }

    private var cannotMutate: Bool {
        model.isBusy || model.isSavingVocabulary || isReadingFile || !model.isVocabularyAvailable
    }

    private var activeCollection: VocabularyCollection { selection ?? .personal }

    private var selectedPack: InstalledVocabularyPack? {
        guard case .pack(let id) = activeCollection else { return nil }
        return model.vocabularyPacks.first { $0.id == id }
    }

    var body: some View {
        // `rows` resolves and filters up to tens of thousands of terms; evaluate it once per render.
        let rows = self.rows
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Vocabulary").font(.largeTitle.bold())
                    Text("\(model.enabledTermCount) enabled canonical terms · Personal words take priority")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                SettingsInfoButton(
                    title: "Vocabulary context",
                    message: "Packs are read-only. Copy a term to Personal to edit it. A disabled personal term blocks the same word from every pack. Enabled packs contribute whole terms within the selected model's context budget; observations are not automatic replacement rules."
                )
            }
            HStack {
                Menu {
                    Button("From file…") { updateTarget = nil; isChoosingFile = true }
                    Menu("Starter packs") {
                        ForEach(VocabularyPack.builtIn) { pack in
                            Button(pack.title) {
                                do { importRequest = .init(input: .init(document: try pack.portableFile())) }
                                catch { fileError = error.localizedDescription }
                            }
                        }
                    }
                    Button("Paste personal terms…") { isPasting = true }
                } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                    .disabled(cannotMutate).accessibilityIdentifier("importVocabulary")
                Button("Export…", action: beginExport)
                    .disabled(!model.isVocabularyAvailable || (rows.isEmpty && selectedPack == nil))
                    .accessibilityIdentifier("exportVocabulary")
                Button("Add personal term") { isAdding = true }.disabled(cannotMutate)
                Spacer()
                TextField("Filter terms or observations", text: $filter)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            }
            if let fileError { Text(fileError).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            if let error = model.errorMessage { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if isReadingFile { ProgressView("Reading vocabulary file").controlSize(.small) }
            if model.isInitializing {
                ProgressView("Loading vocabulary").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.isVocabularyAvailable {
                ContentUnavailableView(
                    "Vocabulary unavailable", systemImage: "exclamationmark.triangle",
                    description: Text(model.vocabularyLoadError ?? "Vocabulary storage could not be opened.")
                )
            } else {
                HSplitView {
                    collections.frame(minWidth: 175, idealWidth: 215, maxWidth: 280)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(selectedPack?.document.pack.name ?? (activeCollection == .effective ? "All enabled terms" : "Personal vocabulary"))
                            .font(.headline).padding(.horizontal, 8)
                        if let pack = selectedPack {
                            Text("Revision \(pack.document.pack.revision) · \(pack.document.entries.count) terms · \(pack.isEnabled ? "Enabled" : "Disabled") · Read-only")
                                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                        }
                        if rows.isEmpty {
                            ContentUnavailableView("No terms", systemImage: "text.book.closed",
                                                   description: Text("Import a pack, add a personal term or change the filter."))
                        } else {
                            List(selection: $selectedTerms) {
                                ForEach(rows) { row in termRow(row).tag(row.id) }
                            }
                        }
                    }.frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Text(model.engine.supportsVocabulary
                 ? "Recognition uses enabled canonical terms within the model's budget. Files never grant permission to replace text or run actions."
                 : "The current model does not use vocabulary hints. Packs remain saved for compatible models.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .navigationTitle("Vocabulary")
        .onChange(of: activeCollection) { selectedTerms = [] }
        .onChange(of: filter) { selectedTerms = [] }
        .onChange(of: model.vocabularyPacks) {
            if case .pack(let id) = activeCollection, !model.vocabularyPacks.contains(where: { $0.id == id }) { selection = .personal }
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.json, .plainText]) { result in
            let target = updateTarget
            updateTarget = nil
            switch result {
            case .success(let url): loadFile(url, target: target)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    fileError = "Open vocabulary file: \(error.localizedDescription)"
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !cannotMutate, urls.count == 1, let url = urls.first else {
                fileError = "Drop one vocabulary JSON or TXT file when no operation is active."
                return false
            }
            loadFile(url, target: nil)
            return true
        }
        .sheet(isPresented: $isAdding) { VocabularyEditor(model: model, entry: nil) }
        .sheet(isPresented: $isPasting) { VocabularyImportView(model: model) }
        .sheet(item: $editingEntry) { VocabularyEditor(model: model, entry: $0) }
        .sheet(item: $importRequest) { VocabularyPackImportView(model: model, request: $0) }
        .sheet(item: $exportRequest) { VocabularyPackExportView(request: $0) }
        .sheet(item: $infoPack) { VocabularyPackInfoView(pack: $0) }
        .alert("Delete vocabulary?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), presenting: deletion) { request in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task {
                    switch request {
                    case .personal(let entry): await model.deleteVocabulary(entry)
                    case .pack(let pack): _ = await model.deleteVocabularyPack(id: pack.id)
                    }
                }
            }
        } message: { request in
            switch request {
            case .personal(let entry):
                Text(model.packWillProvideDeletedTerm(entry)
                     ? "An enabled pack also provides this word. Deleting your personal override will make that pack's word active."
                     : "Delete this personal term? Pack contents are not changed.")
            case .pack(let pack):
                Text("Remove \(pack.document.pack.name) and its \(pack.document.entries.count) pack terms? Personal words and other packs are kept.")
            }
        }
    }

    private var collections: some View {
        List(selection: $selection) {
            Label("Personal", systemImage: "person").tag(VocabularyCollection.personal)
            Label("All enabled", systemImage: "checkmark.circle").tag(VocabularyCollection.effective)
            Section("Installed packs") {
                ForEach(model.vocabularyPacks) { pack in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(pack.document.pack.name, systemImage: "shippingbox")
                        Text("\(pack.document.entries.count) terms · v\(pack.document.pack.revision)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(pack.isEnabled ? Color.primary : .secondary)
                    .tag(VocabularyCollection.pack(pack.id))
                    .contextMenu {
                        Toggle("Enabled", isOn: Binding(
                            get: { pack.isEnabled },
                            set: { value in Task { _ = await model.setVocabularyPackEnabled(id: pack.id, enabled: value) } }
                        )).disabled(cannotMutate)
                        Button("View info…") { infoPack = pack }
                        Button("Export…") { exportRequest = .init(pack: pack.document) }
                        Button("Update from file…") { updateTarget = pack.id; isChoosingFile = true }.disabled(cannotMutate)
                        Divider()
                        Button("Delete…", role: .destructive) { deletion = .pack(pack) }.disabled(cannotMutate)
                    }
                }
            }
        }
        .accessibilityIdentifier("vocabularyCollections")
    }

    private var rows: [VocabularyDisplayRow] {
        let providers = model.resolvedVocabularyByKey
        let values: [VocabularyDisplayRow]
        switch activeCollection {
        case .personal:
            values = model.vocabulary.map {
                .init(entry: .init(source: .personal($0.id), term: $0.term, recognitionAliases: $0.recognitionAliases, isEnabled: $0.isEnabled),
                      source: "Personal", status: $0.isEnabled ? "Enabled" : "Disabled; overrides packs", personal: $0)
            }
        case .effective:
            let packNames = Dictionary(model.vocabularyPacks.map { ($0.id, $0.document.pack.name) }, uniquingKeysWith: { first, _ in first })
            values = model.resolvedVocabulary.filter(\.isEnabled).map { entry in
                let name: String
                if case .pack(let id, _) = entry.source {
                    name = packNames[id] ?? "Unknown pack"
                } else { name = "Personal" }
                return .init(entry: entry, source: name, status: "Enabled")
            }
        case .pack:
            guard let pack = selectedPack else { return [] }
            values = pack.document.entries.map { entry in
                let source = VocabularyTermSource.pack(pack.id, entry.id)
                let provider = providers[VocabularyStore.canonicalKey(entry.term)]
                let status: String
                if !pack.isEnabled { status = "Pack disabled" }
                else if provider?.source == source { status = "Enabled" }
                else if case .personal = provider?.source { status = provider?.isEnabled == true ? "Personal override" : "Disabled by personal word" }
                else { status = "Earlier pack takes priority" }
                return .init(
                    entry: .init(source: source, term: entry.term, recognitionAliases: entry.recognitionAliases,
                                 isEnabled: provider?.source == source && pack.isEnabled),
                    source: pack.document.pack.name, status: status
                )
            }
        }
        return values.filter {
            filter.isEmpty || $0.entry.term.localizedCaseInsensitiveContains(filter)
                || $0.entry.recognitionAliases.contains { $0.localizedCaseInsensitiveContains(filter) }
        }
    }

    private func termRow(_ row: VocabularyDisplayRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if activeCollection == .personal, let entry = row.personal {
                Toggle("Enable \(entry.term)", isOn: Binding(
                    get: { entry.isEnabled }, set: { value in Task { await model.setVocabularyEnabled(entry, enabled: value) } }
                )).labelsHidden().toggleStyle(.switch).disabled(cannotMutate)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.entry.term).font(.headline)
                if !row.entry.recognitionAliases.isEmpty {
                    Text(verbatim: row.entry.recognitionAliases.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text("\(row.source) · \(row.status)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(activeCollection == .personal ? "Edit" : "Copy to personal") {
                editingEntry = model.personalVocabularyDraft(term: row.entry.term, aliases: row.entry.recognitionAliases)
            }.disabled(cannotMutate)
            if activeCollection == .personal, let entry = row.personal {
                Button(role: .destructive) { deletion = .personal(entry) } label: { Image(systemName: "trash") }
                    .disabled(cannotMutate)
            }
        }.padding(.vertical, 5)
    }

    private func loadFile(_ url: URL, target: UUID?) {
        guard !cannotMutate else { fileError = VocabularyPackError.unavailable.localizedDescription; return }
        isReadingFile = true
        fileError = nil
        Task {
            defer { isReadingFile = false }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let input = try await Task.detached(priority: .userInitiated) { try VocabularyPackCodec.read(url) }.value
                importRequest = .init(input: input, targetID: target)
            } catch { fileError = "Read vocabulary file: \(error.localizedDescription)" }
        }
    }

    private func beginExport() {
        if let pack = selectedPack, selectedTerms.isEmpty { exportRequest = .init(pack: pack.document) }
        else { exportRequest = .init(entries: rows.filter { selectedTerms.isEmpty || selectedTerms.contains($0.id) }.map(\.entry)) }
    }
}

private struct VocabularyPackInfoView: View {
    let pack: InstalledVocabularyPack
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pack.document.pack.name).font(.title2.bold())
            Text("Revision \(pack.document.pack.revision) · \(pack.document.entries.count) terms")
            Text(pack.id.uuidString.lowercased()).font(.caption.monospaced())
            Text(verbatim: pack.document.pack.description)
            ForEach(Array(pack.document.pack.sourceURLs.enumerated()), id: \.offset) {
                Text(verbatim: $0.element).font(.caption)
            }
            Text("Read-only pack. Copy words to Personal to edit them. Source addresses and pack IDs do not verify the publisher.")
                .font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("Done") { dismiss() } }
        }.textSelection(.enabled).padding(24).frame(width: 520)
    }
}
