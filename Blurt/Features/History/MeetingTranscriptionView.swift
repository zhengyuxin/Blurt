import BlurtCore
import SwiftUI

struct MeetingTranscriptionView: View {
    @Bindable var model: MeetingModel
    let start: () -> Void
    @State private var exportSnapshot: ExportSnapshot?
    @State private var showsOriginalSegments = false

    private struct ExportSnapshot: Identifiable {
        let record: MeetingTranscript
        let includeOriginalSegments: Bool
        var id: UUID { record.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Record + Transcribe").font(.title2.bold())
                    Text(model.status).foregroundStyle(model.isActive ? Color.orange : Color.secondary)
                }
                Spacer()
                if model.isActive {
                    if let createdAt = model.current?.createdAt {
                        Text(createdAt, style: .timer).monospacedDigit()
                    }
                    Button("Stop Transcription", action: model.stop).disabled(model.phase == .finishing)
                } else {
                    Button("Start new session", action: start).disabled(model.hasUnsavedText || model.isSaving)
                }
            }
            Text("System audio + microphone · Local Qwen · \(model.recordingSettings.preferences.savesAudio ? "New sessions save local audio" : "New sessions save text only")")
                .font(.caption).foregroundStyle(.secondary)
            if model.isActive {
                HStack(spacing: 20) {
                    ForEach(MeetingAudioSource.allCases, id: \.self) { source in
                        VStack(alignment: .leading) {
                            Text(source.title + (model.readySources.contains(source) ? " · Capturing" : " · Waiting"))
                                .font(.caption)
                            ProgressView(value: model.levels[source] ?? 0).frame(width: 180)
                        }
                    }
                }
                Text("Text updates in recognition batches, not word-by-word. Continuous speech extends the same paragraph; pauses start a new one without stopping recording. Switching apps keeps this session running; closing this window stops capture.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            if let notice = model.vocabularyNotice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }
            if model.hasUnsavedText {
                HStack {
                    Text("Session saving is incomplete. Keep this window until saving succeeds.").foregroundStyle(.orange)
                    Button("Retry save") { Task { await model.retrySave() } }
                        .disabled(model.isActive || model.isSaving)
                }.font(.caption)
            }
            HStack {
                Picker("Session", selection: $model.selectedID) {
                    Text("Select a session").tag(Optional<UUID>.none)
                    ForEach(model.records) { record in
                        Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .tag(Optional(record.id))
                    }
                }
                .disabled(model.isActive || model.isSaving || model.hasUnsavedText)
                Button("Copy transcript") { model.copySelected(includeOriginals: showsOriginalSegments) }
                    .disabled(model.selected?.segments.isEmpty != false)
                Button("Export…") {
                    if let selected = model.selected {
                        exportSnapshot = ExportSnapshot(record: selected, includeOriginalSegments: showsOriginalSegments)
                    }
                }
                    .disabled(model.selected?.segments.isEmpty != false)
            }
            if let selected = model.selected {
                MeetingRecordingView(model: model, record: selected)
                if let processing = selected.processing {
                    HStack {
                        Toggle("Show original segments", isOn: $showsOriginalSegments)
                            .accessibilityIdentifier("meetingOriginalSegments")
                        Spacer()
                        Text("\(processing.duplicates.count) confirmed echo duplicates")
                            .foregroundStyle(.secondary)
                    }.font(.caption)
                    if processing.cleansRepeatedFillers == true {
                        Text(showsOriginalSegments
                             ? "Showing originals; repeated filler cleanup is bypassed."
                             : "Conservative repeated filler cleanup is on for this session.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let issue = selected.issue {
                    Text("Incomplete session: \(issue)").font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
                MeetingTranscriptList(
                    record: selected, isActive: model.isActive && selected.id == model.current?.id,
                    includeOriginalSegments: showsOriginalSegments
                )
            } else {
                ContentUnavailableView("No saved sessions", systemImage: "waveform")
            }
            Text("Only acoustically corroborated echo is hidden; uncertain or overlapping speech is kept. Originals and recordings are unchanged. Source labels are not speakers. No automatic cloud processing, copying or insertion.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(minWidth: 650, minHeight: 450)
        .background(BlurtStyle.canvas)
        .buttonStyle(BlurtButtonStyle())
        .onChange(of: model.selectedID) { showsOriginalSegments = false }
        .sheet(item: $exportSnapshot) { snapshot in
            MeetingTranscriptExportView(
                record: snapshot.record,
                options: .init(includeOriginalSegments: snapshot.includeOriginalSegments)
            )
        }
    }
}
