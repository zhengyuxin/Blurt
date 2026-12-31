import BlurtCore
import BlurtSpeech
import SwiftUI

struct SettingsPane: View {
    @Bindable var model: BlurtModel
    let page: SettingsPage

    var body: some View {
        switch page {
        case .shortcuts: ShortcutSettingsPane(model: model)
        case .speech: RecognitionSettingsPane(model: model)
        case .translation: CloudTextSettingsView(cloud: model.cloudText)
        case .output: OutputSettingsPane(model: model)
        case .appearance: AppearanceSettingsPane(model: model)
        case .permissions:
            VStack(alignment: .leading, spacing: 22) {
                PermissionSettingsPane(model: model)
                PrivacySettingsPane(model: model)
            }
        }
    }
}

private struct ShortcutSettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        SettingsGroup("Dictation", footer: "\(model.shortcutInstruction) Hold + double tap waits 200 ms. Fast mode (bolt) starts recording on key-down; while a result is held in the panel it keeps the 200 ms gesture window so double-tap insertion remains available. Toggle starts on one press and finishes on the next. Other shortcuts do not take over an active recording.\n\nFn and standalone modifier keys use a listen-only monitor and keep their system action. Ordinary keys and combinations are reserved with macOS while enabled; they may no longer type into other apps. System-reserved keys can be rejected. Caps Lock uses Toggle because it reports state changes rather than release.\n\nWait for Recording before speaking. Review results before explicitly choosing Copy or Insert. Insertion never sends Enter; keep the original editor's caret and selection unchanged.") {
            SettingsRow("Global shortcut", detail: model.shortcutInstruction) {
                Toggle("Enable dictation shortcut", isOn: Binding(
                    get: { model.globalShortcutEnabled },
                    set: { model.setGlobalShortcutEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(model.isBusy)
                .accessibilityIdentifier("settingsHeldFn")
            }
            SettingsSeparator()
            DictationShortcutSettings(model: model)
        }
    }
}

private struct OutputSettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Output preferences") {
                DefaultInsertionSettings(model: model)
                SettingsSeparator()
                ApplicationOutputSettings(model: model)
            }
            if model.supportsReviewInsertion {
                ApplicationInsertionSettings(model: model)
            }
        }
    }
}

private struct AppearanceSettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Dictation window") {
                SettingsRow("Window placement", detail: placementDetail) {
                    Picker("Dictation window placement", selection: Binding(
                        get: { model.dictationPlacement },
                        set: { model.setDictationPlacement($0) }
                    )) {
                        ForEach(DictationPlacementPreference.allCases, id: \.self) { placement in
                            Text(placement.title).tag(placement)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200, alignment: .trailing)
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("settingsWindowPlacement")
                }
                SettingsSeparator()
                SettingsRow(
                    "Keep open when switching apps",
                    detail: "Off by default. Switching to another ordinary application closes the dictation window using its normal close behavior: active dictation is cancelled, while completed results and review edits stay available. Interacting with Blurt does not close it. Keeping it open does not preserve an invalid insertion target or retarget another app."
                ) {
                    Toggle("Keep dictation window open when switching apps", isOn: Binding(
                        get: { model.keepsDictationWindowOpenOnAppSwitch },
                        set: { model.setKeepsDictationWindowOpenOnAppSwitch($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("keepDictationWindowOpenOnAppSwitch")
                }
            }

            WaveformSettings(model: model)
        }
    }

    private var placementDetail: String {
        switch model.dictationPlacement {
        case .pointerWindow:
            "Opens centered on the window under the mouse. If unavailable, uses the mouse's display. It does not keep moving while you speak."
        case .lastPosition:
            "Keeps the window where you last placed it until Blurt quits, and brings it back on screen if a display is disconnected."
        }
    }
}

private struct PermissionSettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        SettingsGroup("macOS permissions", footer: "Double-tap insertion and modifier keys need Input Monitoring. Other shortcuts are registered with macOS. Dragging Blurt into a permission list does not grant access until you enable its switch. If macOS requests a restart, reopen this installed application.") {
            SettingsRow("Microphone", detail: "Allows Blurt to record audio for local speech recognition.") {
                HStack(spacing: 12) {
                    SettingsAccessStatus(allowed: model.microphoneAuthorized)
                    if !model.microphoneAuthorized {
                        Button("Allow access") {
                            Task { await model.requestMicrophoneAccess() }
                        }
                        .disabled(model.isBusy || model.isPreparingModels)
                        .accessibilityIdentifier("settingsAllowMicrophone")
                    }
                }
            }
            SettingsSeparator()
            SettingsRow("Input Monitoring", detail: "A listen-only monitor handles Fn, modifier keys and double-tap insertion. Typed characters are not recorded or stored.") {
                HStack(spacing: 12) {
                    SettingsAccessStatus(allowed: model.inputMonitoringAuthorized)
                    if !model.inputMonitoringAuthorized {
                        Button("Allow access") { model.requestFnMonitoringAccess() }
                            .disabled(model.isBusy || model.isPreparingModels)
                            .accessibilityIdentifier("settingsAllowInputMonitoring")
                    }
                }
            }
            SettingsSeparator()
            if model.supportsReviewInsertion {
                SettingsRow("Reviewed insertion", detail: "Allows one explicit paste into the original editor. Blurt checks actual macOS event-posting access, not whether the app was dragged into Settings. Insertion never presses Enter.") {
                    HStack(spacing: 12) {
                        SettingsAccessStatus(allowed: model.insertionAccessAuthorized)
                        if !model.insertionAccessAuthorized {
                            Button("Allow access") { model.requestInsertionAccess() }
                                .disabled(model.isBusy)
                                .accessibilityIdentifier("settingsAllowInsertion")
                        }
                    }
                }
                SettingsSeparator()
            }
            HStack {
                Spacer(minLength: 12)
                Button("Refresh access") { model.refreshPermissionStatus() }
                    .controlSize(.small)
            }
            .padding(14)
        }
    }
}

private struct RecognitionSettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Recognition", footer: model.backendDescription) {
                SettingsRow("Model") {
                    Picker("Recognition model", selection: Binding(
                        get: { model.engine }, set: { model.setEngine($0) }
                    )) {
                        ForEach(LocalSpeechEngine.allCases) { engine in
                            Text(engine.modelName).tag(engine)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 270, alignment: .trailing)
                    .disabled(model.isBusy || model.isPreparingModels)
                    .accessibilityIdentifier("settingsRecognitionModel")
                }
                SettingsSeparator()
                SettingsRow("Language") {
                    Picker("Recognition language", selection: Binding(
                        get: { model.localeIdentifier }, set: { model.setLocale($0) }
                    )) {
                        if model.engine.qwenModel != nil || model.localeIdentifier == "auto" {
                            Text("Auto (Chinese / English)").tag("auto")
                        }
                        Text("Chinese (Simplified)").tag("zh-CN")
                        Text("English (United States)").tag("en-US")
                    }
                    .labelsHidden()
                    .frame(width: 270, alignment: .trailing)
                    .disabled(model.isBusy || model.isPreparingModels)
                    .accessibilityIdentifier("settingsRecognitionLanguage")
                }
            }

            SettingsGroup("Model assets", footer: assetsDetail) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        if model.isRefreshingAvailability {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: model.modelsReady ? "checkmark.circle.fill" : "arrow.down.circle")
                                .foregroundStyle(model.modelsReady ? Color.green : Color.secondary)
                        }
                        Text(model.modelsReady ? "Ready on this Mac" : model.modelStatus)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("settingsModelStatus")
                    }
                    if model.isPreparingModels {
                        if let progress = model.modelProgress {
                            ProgressView(value: progress)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Button("Cancel preparation request") { model.cancelModelPreparation() }
                            .accessibilityIdentifier("settingsCancelPreparation")
                    } else {
                        HStack(spacing: 10) {
                            Button(prepareTitle) {
                                Task { await model.prepareModels() }
                            }
                            Button("Refresh status") {
                                Task { await model.refreshAvailability() }
                            }
                        }
                        .disabled(model.isBusy || model.isRefreshingAvailability)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }

            SpeechModelsView(model: model)
        }
    }

    private var prepareTitle: String {
        model.modelsReady && model.engine.qwenModel != nil ? "Verify / prepare" : "Download / prepare"
    }

    private var assetsDetail: String {
        model.engine.qwenModel == nil
            ? "macOS manages these assets. Preparation may download public files; recordings are not uploaded."
            : "Public Qwen files download from Hugging Face only on request and are verified before use. Audio and vocabulary stay on this Mac."
    }
}

private struct PrivacySettingsPane: View {
    @Bindable var model: BlurtModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup("Data on this Mac", footer: "No cloud speech fallback, window-content enrichment or background file scanning. Optional Azure text translation and polish is explicitly enabled in Translation & Polish; when enabled, final text leaves this Mac. The local Insert build has App Sandbox off and Hardened Runtime on.") {
                SettingsRow("Speech processing") { Text("On this Mac").foregroundStyle(.secondary) }
                SettingsSeparator()
                SettingsRow("Dictation / text-only history") { Text("7 days").foregroundStyle(.secondary) }
                SettingsSeparator()
                SettingsRow("Automatic learning") { Text("Off").foregroundStyle(.secondary) }
                SettingsSeparator()
                SettingsRow("Clipboard") {
                    Text(BlurtRuntimeProfile.supportsInsertion ? "Explicit Insert or Copy" : "Explicit Copy only")
                        .foregroundStyle(.secondary)
                }
                SettingsSeparator()
                SettingsRow("Window placement") { Text("Geometry only").foregroundStyle(.secondary) }
            }

            if BlurtRuntimeProfile.supportsMeetingTranscription {
                MeetingRecordingSettingsView(settings: model.meeting.recordingSettings)
                MeetingOptimizationSettingsView(settings: model.meeting.optimizationSettings)
            }

            SettingsGroup("Your text, your choice") {
                SettingsRow("Review, copy and paste", detail: BlurtRuntimeProfile.supportsInsertion
                         ? "Live drafts stay read-only. Release Fn, review the result, then explicitly choose Insert or Copy. Insert replaces the clipboard and requests one paste in the original supported editor; it never presses Enter or confirms delivery.\n\nHistory keeps the recognition original. Nonblank, uncopied edits stay protected. Review edits are not automatically added to Vocabulary."
                         : "Live drafts are read-only and may change. Release Fn to finish, then review and edit the result. Copy exports exactly your reviewed text; paste it in your application yourself. Blurt never pastes or sends automatically.\n\nHistory keeps the recognition original. Nonblank, uncopied edits remain protected until you copy, restore or dismiss them. Review edits are not automatically added to Vocabulary.") {}
                SettingsSeparator()
                SettingsRow("Window placement and privacy", detail: "Placement uses window rectangles, not titles, selected text or document content. It does not change other windows or keyboard focus, and requests no additional privacy permissions.") {}
            }
            .font(.callout)

            Text("Recognition accuracy and resource budgets still need qualification. Check important negations, numbers and identifiers before copying.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
