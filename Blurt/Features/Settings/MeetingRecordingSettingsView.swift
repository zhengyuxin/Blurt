import BlurtCore
import SwiftUI

struct MeetingRecordingSettingsView: View {
    @Bindable var settings: MeetingRecordingSettings
    @State private var days = ""

    var body: some View {
        SettingsGroup(
            "Record + Transcribe",
            footer: "Off by default. When enabled, system audio and microphone are saved as separate local M4A tracks with the transcript. Changes apply only to new sessions; each session keeps its original retention period. Audio never goes to the cloud. Shortcut dictation never saves recordings."
        ) {
            SettingsRow("Save audio during transcription", detail: "Keep a local recording as well as the meeting transcript.") {
                Toggle("Save audio during transcription", isOn: Binding(
                    get: { settings.preferences.savesAudio },
                    set: { settings.save(savesAudio: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier("settingsSaveMeetingAudio")
            }
            SettingsSeparator()
            SettingsRow("Keep recording and transcript", detail: "Days before automatic deletion. Default: 30. Text-only sessions still keep 7 days.") {
                HStack(spacing: 8) {
                    TextField("Days", text: $days)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .onSubmit(saveDays)
                        .accessibilityIdentifier("settingsMeetingRetentionDays")
                    Text("days").foregroundStyle(.secondary)
                    Button("Save", action: saveDays)
                        .disabled(days == String(settings.preferences.retentionDays) && settings.isAvailable)
                }
            }
            if let error = settings.error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .textSelection(.enabled).padding(14)
            }
        }
        .onAppear { days = String(settings.preferences.retentionDays) }
    }

    private func saveDays() {
        if settings.save(days: days) { days = String(settings.preferences.retentionDays) }
    }
}
