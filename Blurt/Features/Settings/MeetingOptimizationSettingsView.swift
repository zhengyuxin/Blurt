import BlurtCore
import SwiftUI

struct MeetingOptimizationSettingsView: View {
    @Bindable var settings: MeetingOptimizationSettings

    var body: some View {
        SettingsGroup(
            "Transcription optimization",
            footer: "Off by default. Local, conservative rules apply only to new Record + Transcribe sessions. Original segments and recordings stay unchanged; Show original segments bypasses cleanup. This does not change shortcut dictation or enable cloud processing."
        ) {
            SettingsRow(
                "Remove repeated fillers",
                detail: "For example: 额，额，我们开始 → 我们开始. Single fillers, standalone replies, clear acknowledgments, quoted text and ambiguous expressions are kept."
            ) {
                Toggle("Remove repeated fillers", isOn: Binding(
                    get: { settings.preferences.removesRepeatedFillers },
                    set: { settings.save(removesRepeatedFillers: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityIdentifier("settingsRemoveRepeatedFillers")
            }
            if let error = settings.error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .textSelection(.enabled).padding(14)
            }
        }
    }
}
