import BlurtCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct VocabularyPackExportRequest: Identifiable, Sendable {
    let id = UUID()
    let document: VocabularyPackFile
    let preservesIdentity: Bool

    init(pack: VocabularyPackFile) {
        document = pack
        preservesIdentity = true
    }

    init(entries: [ResolvedVocabularyTerm]) {
        document = .init(
            pack: .init(name: "Shared vocabulary"),
            entries: entries.map { .init(term: $0.term, recognitionAliases: $0.recognitionAliases) }
        )
        preservesIdentity = false
    }

    func data(name: String, includesAliases: Bool, asText: Bool) throws -> Data {
        var pack = document
        if !preservesIdentity {
            pack.pack.name = name
            if !includesAliases { pack.entries = pack.entries.map { .init(id: $0.id, term: $0.term) } }
        }
        return try asText ? VocabularyPackCodec.encodeText(pack) : VocabularyPackCodec.encodeJSON(pack)
    }
}

nonisolated struct VocabularyExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct VocabularyPackExportView: View {
    let request: VocabularyPackExportRequest
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var includesAliases = false
    @State private var isText = false
    @State private var isExporting = false
    @State private var isPreparing = false
    @State private var document: VocabularyExportDocument?
    @State private var error: String?

    init(request: VocabularyPackExportRequest) {
        self.request = request
        _name = State(initialValue: request.document.pack.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.preservesIdentity ? "Export vocabulary pack" : "Create a shared vocabulary pack")
                .font(.title2.bold())
            if request.preservesIdentity {
                Text("\(request.document.pack.name) · Revision \(request.document.pack.revision)")
                Text("JSON preserves this original pack's identity and observations, without personal overrides or local switches.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                TextField("Pack name", text: $name).textFieldStyle(.roundedBorder)
                Text("Creates a new pack ID at revision 1. Only these selected terms are shared.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Include recognition observations", isOn: $includesAliases).disabled(isText)
                Text("Off by default: personal observations may contain private phrases. They are not automatic replacement rules.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Format", selection: $isText) {
                Text("Vocabulary pack (.blurt-vocab.json)").tag(false)
                Text("Terms only (.txt)").tag(true)
            }
            if isText {
                Text("TXT loses observations, pack identity and version. It cannot update an existing pack.")
                    .font(.caption).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(request.document.entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: entry.term)
                            if !isText && (request.preservesIdentity || includesAliases), !entry.recognitionAliases.isEmpty {
                                Text(verbatim: entry.recognitionAliases.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            Text("\(request.document.entries.count) terms · Plain text file; review before sharing.")
                .font(.caption).foregroundStyle(.secondary)
            if isPreparing { ProgressView("Preparing export").controlSize(.small) }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Export…", action: prepareExport).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("confirmVocabularyPackExport")
            }
        }
        .padding(24).frame(width: 550, height: 520)
        .disabled(isExporting || isPreparing).interactiveDismissDisabled(isExporting || isPreparing)
        .fileExporter(
            isPresented: $isExporting, document: document,
            contentTypes: [isText ? .plainText : .json],
            defaultFilename: filename,
            onCompletion: {
                switch $0 {
                case .success: dismiss()
                case .failure(let failure): error = "Export vocabulary: \(failure.localizedDescription)"
                }
            },
            onCancellation: { document = nil }
        )
    }

    private var filename: String {
        name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            + (isText ? ".txt" : ".blurt-vocab.json")
    }

    private func prepareExport() {
        error = nil
        isPreparing = true
        let request = request, title = name, aliases = includesAliases, text = isText
        Task {
            defer { isPreparing = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try request.data(name: title, includesAliases: aliases, asText: text)
                }.value
                document = VocabularyExportDocument(data: data)
                isExporting = true
            } catch { self.error = "Export vocabulary: \(error.localizedDescription)" }
        }
    }
}
