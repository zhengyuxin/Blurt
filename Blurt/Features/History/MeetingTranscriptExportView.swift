import BlurtCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct MeetingExportDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        MeetingExportFormat.allCases.compactMap { UTType(filenameExtension: $0.fileExtension, conformingTo: .text) }
    }

    let data: Data

    init(record: MeetingTranscript, options: MeetingExportOptions) throws {
        data = Data(try MeetingTranscriptExporter.render(record, options: options).utf8)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct MeetingTranscriptExportView: View {
    let record: MeetingTranscript
    @Environment(\.dismiss) private var dismiss
    @State private var options = MeetingExportOptions()
    @State private var document: MeetingExportDocument?
    @State private var contentType: UTType = .plainText
    @State private var isExporting = false
    @State private var error: String?

    init(record: MeetingTranscript, options: MeetingExportOptions = .init()) {
        self.record = record
        _options = State(initialValue: options)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export transcript").font(.title2.bold())
            Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(.secondary)
            if record.processing != nil {
                Text(options.includeOriginalSegments
                     ? "Original recognition segments, including possible echo."
                     : "Processed transcript with confirmed echo duplicates hidden.")
                    .font(.caption).foregroundStyle(.secondary)
                if record.processing?.cleansRepeatedFillers == true && !options.includeOriginalSegments {
                    Text("This export includes the session's conservative repeated filler cleanup.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Format", selection: $options.format) {
                ForEach(MeetingExportFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.radioGroup)
            Toggle("Show timestamps", isOn: Binding(
                get: { options.format == .srt || options.includeTimestamps },
                set: { options.includeTimestamps = $0 }
            ))
            .disabled(options.format == .srt)
            Toggle("Show audio sources", isOn: $options.includeAudioSources)
            Toggle("Show speakers", isOn: .constant(false)).disabled(true)
            Text("Speaker identification is not available. System audio and Microphone identify audio sources, not people.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if options.format == .srt {
                Text("SRT always includes timestamps. Timing describes audio segments, not word-aligned subtitles. The two sources may overlap.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if record.state != .completed {
                Text(record.state == .recording
                     ? "This exports a snapshot of finalized text so far. Recording continues; later text is not included."
                     : "This session was interrupted. Only the available text will be exported.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("The file is saved where you choose and is not subject to this session's retention policy. The original session is unchanged.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…", action: prepareExport).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
        .disabled(isExporting)
        .interactiveDismissDisabled(isExporting)
        .fileExporter(
            isPresented: $isExporting, document: document, contentTypes: [contentType],
            defaultFilename: filename,
            onCompletion: { result in
                switch result {
                case .success: dismiss()
                case .failure(let failure): error = "Export transcript: \(failure.localizedDescription)"
                }
            },
            onCancellation: { document = nil }
        )
    }

    private var filename: String {
        let date = record.createdAt.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        return "Blurt-\(date)\(record.state == .completed ? "" : "-partial").\(options.format.fileExtension)"
    }

    private func prepareExport() {
        error = nil
        do {
            guard let type = UTType(filenameExtension: options.format.fileExtension, conformingTo: .text) else {
                throw CocoaError(.fileWriteUnknown)
            }
            document = try MeetingExportDocument(record: record, options: options)
            contentType = type
            isExporting = true
        } catch { self.error = "Export transcript: \(error.localizedDescription)" }
    }
}
