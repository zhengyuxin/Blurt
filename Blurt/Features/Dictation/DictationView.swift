import SwiftUI
import Foundation
import BlurtCore
import BlurtSpeech

struct DictationView: View {
    @Bindable var model: BlurtModel
    @State private var isPressing = false
    @State private var pressedRequest: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SelectedSpeechModel(model: model)

                HStack(spacing: 6) {
                    if model.cloudText.settings.enabled {
                        Label("Text sent to Azure · charges may apply", systemImage: "cloud")
                        SettingsInfoButton(title: "Cloud text processing", message: "Speech recognition runs on this Mac. Completed text is sent to your configured Azure services for translation and polish. Audio stays local. Results are never copied, pasted or sent automatically.")
                    } else {
                        Label("On-device speech · cloud text off", systemImage: "desktopcomputer")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        recordingStatus
                            .frame(maxWidth: .infinity, alignment: .leading)
                        recordingButton
                    }
                    shortcutHint
                    RecordingStartupLatencyView(
                        timing: model.startupTiming, isStarting: model.isStartingRecording,
                        unavailable: model.startupTimingUnavailable
                    )
                    if let notice = model.vocabularyContextNotice {
                        Text(notice).font(.caption).foregroundStyle(.orange)
                    }
                    if !model.canStart {
                        Text(model.statusDetail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if model.review != nil,
                           model.hasUncopiedReviewEdits || model.hasUnsavedTranscript || model.hasUnsavedPolishedHistory {
                            Button("Discard previous result", role: .destructive) {
                                model.discardReview()
                            }
                            .disabled(model.isBusy || model.isSavingHistory)
                            .accessibilityIdentifier("discardPreviousResultMain")
                        }
                    }
                    if model.isRecording {
                        RecordingWaveformSection(model: model, showsTimeAxis: true)
                            .frame(maxWidth: 560).frame(height: 96)
                    } else if model.isBusy || model.isSavingHistory {
                        ProgressView().controlSize(.small)
                    }
                    if model.canCancelDictation {
                        Button("Cancel dictation", role: .cancel) {
                            isPressing = false
                            pressedRequest = nil
                            model.cancelDictation()
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .blurtCard()

                if !model.microphoneAuthorized || !model.modelsReady {
                    SetupControls(model: model)
                }

                LiveTranscriptPreview(model: model)
                TranscriptReviewCard(model: model)
            }
            .padding(24)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
        .onDisappear {
            if isPressing {
                isPressing = false
                if let pressedRequest {
                    model.stopDictation(pressedRequest)
                }
                pressedRequest = nil
            }
        }
        .navigationTitle("Dictate")
    }

    private var shortcutHint: some View {
        HStack(alignment: .top, spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: "keyboard").font(.caption).padding(.top, 4).accessibilityHidden(true)
            if model.dictationShortcuts.isEmpty {
                Text("No shortcut").font(.caption).foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { shortcutKeys }.fixedSize()
                    VStack(alignment: .trailing, spacing: 4) { shortcutKeys }
                }
                .accessibilityElement(children: .combine)
            }
            if !model.globalShortcutEnabled, !model.dictationShortcuts.isEmpty {
                Text("Off").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            SettingsInfoButton(title: "Dictation shortcuts", message: "Result stays in Blurt.\n\n\(model.shortcutInstruction)\n\n\(model.supportsReviewInsertion ? "A global shortcut remembers the original app for reviewed Insert. The on-screen hold control keeps the result here for Copy." : "Review the result, then copy and paste it manually.") Nothing is copied, pasted or sent automatically.")
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var shortcutKeys: some View {
        ForEach(model.dictationShortcuts) { binding in
            Text(binding.shortcut.displayName)
                .font(.system(.caption, design: .monospaced))
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(BlurtStyle.sidebar, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private var recordingStatus: some View {
        HStack(spacing: 12) {
            Image(systemName: model.isRecording ? "mic.fill" : "waveform")
                .font(.system(size: 26))
                .foregroundStyle(model.isRecording ? Color.red : Color.accentColor)
                .accessibilityHidden(true)
            Text(model.statusTitle)
                .font(.headline)
                .accessibilityIdentifier("dictationStatus")
        }
    }

    private var recordingButton: some View {
        Text(model.isRecording
             ? (model.recordingUsesToggle ? "Press \(model.recordingShortcutName) to finish" : "Release to finish")
             : (model.isStartingRecording ? "Starting microphone..." : "Hold to dictate here"))
            .font(.headline)
            .frame(width: 190, height: 44)
            .background(model.canStart || model.isStartingRecording || model.isRecording
                        ? Color.accentColor : Color.secondary)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressing else { return }
                        isPressing = true
                        pressedRequest = model.startDictation()
                    }
                    .onEnded { _ in
                        isPressing = false
                        if let pressedRequest { model.stopDictation(pressedRequest) }
                        pressedRequest = nil
                    }
            )
            .accessibilityLabel("Hold to dictate here; the result stays in Blurt")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: Text("Start dictation")) {
                guard !isPressing else { return }
                pressedRequest = model.startDictation()
                isPressing = pressedRequest != nil
            }
            .accessibilityAction(named: Text("Finish dictation")) {
                isPressing = false
                if let pressedRequest { model.stopDictation(pressedRequest) }
                pressedRequest = nil
            }
            .accessibilityIdentifier("holdToDictate")
    }
}

struct SetupControls: View {
    @Bindable var model: BlurtModel

    var body: some View {
        GroupBox("Local speech setup") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Microphone", value: model.microphoneAuthorized ? "Allowed" : "Access required")
                if !model.microphoneAuthorized {
                    Button("Allow microphone access") {
                        Task { await model.requestMicrophoneAccess() }
                    }
                    .disabled(model.isBusy || model.isPreparingModels)
                }

                LabeledContent("On-device model", value: model.modelsReady ? "Ready" : model.modelStatus)
                Text(model.engine.qwenModel == nil
                     ? "Model assets are managed by macOS. Preparing them may download public assets; it does not upload recordings."
                     : "Qwen model files are explicitly downloaded from Hugging Face and verified. Recognition uses local files, not a cloud API. Audio and vocabulary are not uploaded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if model.isPreparingModels {
                    if let progress = model.modelProgress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button("Cancel preparation request") {
                        model.cancelModelPreparation()
                    }
                }

                HStack {
                    Button("Download / prepare selected model") {
                        Task { await model.prepareModels() }
                    }
                    .disabled(model.isBusy || model.isPreparingModels)
                    Button("Refresh status") {
                        Task { await model.refreshAvailability() }
                    }
                    .disabled(model.isBusy || model.isPreparingModels)
                }
            }
            .padding(8)
        }
    }
}
