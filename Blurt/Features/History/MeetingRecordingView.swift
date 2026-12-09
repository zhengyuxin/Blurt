import BlurtCore
import SwiftUI

struct MeetingRecordingView: View {
    @Bindable var model: MeetingModel
    let record: MeetingTranscript

    var body: some View {
        if let recording = record.recording {
            VStack(alignment: .leading, spacing: 8) {
                Text(record.state == .recording
                     ? "Audio saving is enabled for this session."
                     : "Local recording and transcript · \(recording.retentionDays) days")
                    .font(.caption.weight(.medium))
                Text("Expires \(record.expiresAt.formatted(date: .abbreviated, time: .shortened)). Exports are kept separately.")
                    .font(.caption).foregroundStyle(.secondary)
                if record.state != .recording {
                    ForEach(recording.tracks, id: \.source) { track in
                        HStack(spacing: 12) {
                            Text("\(track.source.title) · starts at \(track.startSeconds, specifier: "%.1f") s · \(track.duration, specifier: "%.1f") s")
                                .font(.caption)
                            Spacer(minLength: 0)
                            Button("Export audio…") { model.exportRecording(track.source) }
                                .disabled(model.isActive || model.isSaving)
                                .accessibilityIdentifier("exportMeetingAudio-\(track.source.rawValue)")
                        }
                    }
                    if !recording.isFinalized {
                        Text("Recording finalization is incomplete. Recoverable audio is kept on this Mac.")
                            .font(.caption).foregroundStyle(.orange)
                        if !model.hasUnsavedText {
                            Button("Retry recording recovery") {
                                Task { await model.retryRecordingRecovery() }
                            }
                            .disabled(model.isActive || model.isSaving)
                        }
                    } else if recording.tracks.isEmpty {
                        Text("No audio was captured before this session stopped.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .blurtCard()
        } else {
            Text("Audio is not saved for this session. Text expires \(record.expiresAt.formatted(date: .abbreviated, time: .shortened)).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
