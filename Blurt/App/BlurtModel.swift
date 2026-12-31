import AppKit
import BlurtCore
import BlurtSpeech
import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class BlurtModel {
    private(set) var history: [TranscriptRecord] = []
    private(set) var vocabulary: [VocabularyEntry] = [] {
        didSet { if oldValue != vocabulary { refreshResolvedVocabulary() } }
    }
    private(set) var vocabularyPacks: [InstalledVocabularyPack] = [] {
        didSet { if oldValue != vocabularyPacks { refreshResolvedVocabulary() } }
    }
    /// Cached resolution of personal terms over enabled packs, sorted by canonical key.
    /// Recomputed only when `vocabulary` or `vocabularyPacks` change, not on every view render.
    private(set) var resolvedVocabulary: [ResolvedVocabularyTerm] = []
    private(set) var resolvedVocabularyByKey: [String: ResolvedVocabularyTerm] = [:]
    private(set) var vocabularyContextTerms: [String] = []
    private(set) var vocabularyContextEntries: [VocabularyContextEntry] = []
    private(set) var latestTranscript: TranscriptRecord?
    private(set) var review: TranscriptReview?
    var showsPolishedResult = true {
        didSet {
            if oldValue != showsPolishedResult { invalidateQuickInsertGesture() }
        }
    }
    private(set) var defaultInsertionVariant = DictationResultVariant.english
    private(set) var selectedResultVariant = DictationResultVariant.english
    private(set) var dictationApplication: DictationApplication?
    private(set) var applicationOutputPreferences: [ApplicationOutputPreference] = []
    private(set) var applicationOutputPreferencesError: String?
    @ObservationIgnored private var quickInsertEpoch = UUID()
    private(set) var hasUnsavedTranscript = false
    private var pendingPolishedHistory: (id: UUID, text: BilingualText)?
    private(set) var polishedHistoryError: String?
    var hasUnsavedPolishedHistory: Bool { pendingPolishedHistory != nil }
    private(set) var errorMessage: String?
    private(set) var notice: String?
    private(set) var dictationStartFailure: String?
    private(set) var historyLoadError: String?
    private(set) var vocabularyLoadError: String?
    private(set) var isHistoryAvailable = false
    private(set) var isVocabularyAvailable = false
    private(set) var isInitializing = false
    private(set) var isSavingHistory = false
    private(set) var isSavingVocabulary = false
    private(set) var microphoneAuthorized = false
    private(set) var inputMonitoringAuthorized = false
    private(set) var insertionAccessAuthorized = false
    private(set) var insertionApplicationRules: [InsertionApplicationRule] = []
    private(set) var defaultInsertionRule = InsertionApplicationDefault.insert
    private(set) var insertionApplications: [InsertionApplicationRule] = []
    private(set) var insertionApplicationRulesError: String?
    private(set) var insertionCandidateName: String?
    private(set) var isPreparingModels = false
    private(set) var modelProgress: Double?
    private(set) var isRefreshingAvailability = false
    private var speechSelection: SpeechModelSelection
    private(set) var globalShortcutEnabled = false
    private(set) var dictationShortcuts = [DictationShortcutBinding(shortcut: .fn)]
    private(set) var recordingShortcutName = "Fn"
    private(set) var recordingUsesToggle = false
    private(set) var dictationPlacement: DictationPlacementPreference
    private(set) var keepsDictationWindowOpenOnAppSwitch = false
    private(set) var audioLevel = 0.0
    private(set) var hasAudioLevel = false
    private(set) var waveformPresentation = WaveformPresentation()
    private(set) var waveformStyle = WaveformStyle.particles
    private(set) var livePreviewNotice: String?
    private(set) var vocabularyContextNotice: String?
    private(set) var startupTiming: RecordingStartupTiming?
    private(set) var startupTimingUnavailable = false

    let isTesting: Bool
    let showsInitialWindow: Bool
    let reviewedInsertion = ReviewedInsertion()
    let cloudText: CloudTextModel
    let meeting: MeetingModel
    @ObservationIgnored private let meetingWindow: MeetingWindowController

    private var session: DictationSession
    private let speech = OnDeviceSpeechService()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private let clockOrigin = ContinuousClock.now
    @ObservationIgnored private let logger = Logger(subsystem: "sea5star.Blurt", category: "Application")
    @ObservationIgnored private let dictationWindow = DictationWindowController()
    @ObservationIgnored private let permissionGuide = PermissionGuideController()
    @ObservationIgnored private var hotkeys: [UUID: GlobalPushToTalk] = [:]
    @ObservationIgnored private var shortcutActivity: ShortcutActivityMonitor?
    @ObservationIgnored private var historyStore: HistoryStore?
    @ObservationIgnored private var vocabularyStore: VocabularyStore?
    @ObservationIgnored private var qwenModelStore: QwenModelStore?
    @ObservationIgnored private(set) var dataDirectory: URL?
    @ObservationIgnored private var dataLease: ApplicationDataLease?
    @ObservationIgnored private lazy var editorInsertion = NativeEditorInsertion(
        onInvalidated: { [weak self] token, reason in
            guard self?.reviewedInsertion.target?.token == token else { return }
            self?.reviewedInsertion.invalidate(reason)
        },
        relinquishReviewFocus: { [weak self] in self?.dictationWindow.hideForInsertion() },
        applicationAccess: { [weak self] bundle in self?.insertionAccess(for: bundle) ?? .copyOnly },
        onApplicationCandidate: { [weak self] bundle, name in
            self?.insertionCandidateName = name
            self?.dictationApplication = DictationApplication(bundleIdentifier: bundle, applicationName: name)
        }
    )
    @ObservationIgnored private var historySaveTask: Task<Void, Never>?
    @ObservationIgnored private var historyWriteGeneration = UUID()
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var preparationGeneration = UUID()
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private var currentStartedAt: Date?
    @ObservationIgnored private var currentLocale: String?
    @ObservationIgnored private var currentRecognitionModelIdentifier: String?
    @ObservationIgnored private var retainedRequestID: UUID?
    @ObservationIgnored private var currentProcessingMilliseconds: Double?

    init(
        cloudText: CloudTextModel? = nil,
        session: DictationSession = DictationSession(automaticDelivery: .disabled),
        meetingWindow: MeetingWindowController? = nil
    ) {
        self.session = session
        self.meetingWindow = meetingWindow ?? MeetingWindowController()
        let process = ProcessInfo.processInfo
        isTesting = process.arguments.contains("--ui-testing")
            || process.environment["BLURT_TESTING"] == "1"
            || process.environment["XCTestConfigurationFilePath"] != nil
        meeting = MeetingModel(defaults: isTesting ? nil : .standard)
        showsInitialWindow = process.arguments.contains("--ui-testing")
        let localeIdentifier = isTesting ? "zh-CN" : (UserDefaults.standard.string(forKey: "speechLocale") ?? "zh-CN")
        let engine: LocalSpeechEngine = isTesting ? .standard : (
            UserDefaults.standard.string(forKey: "speechEngine")
                .flatMap(LocalSpeechEngine.init(rawValue:)) ?? .standard
        )
        speechSelection = SpeechModelSelection(engine: engine, localeIdentifier: localeIdentifier)
        dictationPlacement = isTesting ? .pointerWindow : (
            UserDefaults.standard.string(forKey: "dictationWindowPlacement")
                .flatMap(DictationPlacementPreference.init(rawValue:)) ?? .pointerWindow
        )
        self.cloudText = cloudText ?? CloudTextModel(isTesting: isTesting)
        if !isTesting { loadShortcutPreferences() }
        if !isTesting { loadDefaultInsertionVariant() }
        if !isTesting {
            loadApplicationOutputPreferences()
            if let stored = defaults.object(forKey: "keepDictationWindowOpenOnAppSwitch") {
                if let value = stored as? Bool { keepsDictationWindowOpenOnAppSwitch = value }
                else { errorMessage = "The app-switch window preference was invalid. Auto-close is enabled; choose it again in Appearance." }
            }
            if let raw = defaults.string(forKey: "waveformStyle") {
                if let style = WaveformStyle(rawValue: raw) { waveformStyle = style }
                else { errorMessage = "The saved waveform style is invalid. Particle ribbon is selected; choose a style in Appearance." }
            }
        }
        if supportsReviewInsertion, !isTesting { loadInsertionApplicationRules() }
    }

    var engine: LocalSpeechEngine { speechSelection.engine }
    var selectedInsertionVariant: DictationResultVariant {
        showsPolishedResult ? selectedResultVariant : .original
    }
    private var selectedInsertionReview: TranscriptReview? {
        switch selectedInsertionVariant {
        case .original: review
        case .chinese: cloudText.chineseReview
        case .english: cloudText.englishReview
        }
    }
    private var quickInsertContext: UUID? {
        guard dictationStartFailure == nil, globalShortcutEnabled, dictationWindow.isVisible,
              dictationShortcuts.contains(where: { $0.mode != .toggle && $0.shortcut.supportsHold }),
              let review = selectedInsertionReview, canInsertCloudReview(review) else { return nil }
        return quickInsertEpoch
    }
    var quickInsertHint: String? {
        guard quickInsertContext != nil else { return nil }
        let keys = dictationShortcuts.filter { $0.mode != .toggle && $0.shortcut.supportsHold }
            .map(\.shortcut.displayName).joined(separator: " / ")
        return "Double-tap \(keys): \(selectedInsertionVariant.title)"
    }
    var dictationShortcut: DictationShortcut { dictationShortcuts.first?.shortcut ?? .fn }
    var dictationShortcutMode: DictationShortcutMode { dictationShortcuts.first?.mode ?? .hold }
    var shortcutName: String { dictationShortcuts.map(\.shortcut.displayName).joined(separator: " / ") }
    var shortcutInstruction: String {
        guard !dictationShortcuts.isEmpty else { return "Add a shortcut in Settings to activate dictation." }
        guard dictationShortcuts.count == 1 else {
            return "\(shortcutName) can activate dictation. Each shortcut uses its mode in Settings."
        }
        if dictationShortcutMode == .fastHold {
            return "Fast mode: dictation starts as soon as you press \(shortcutName). While a result is held in the panel, double-tap \(shortcutName) to insert, or hold for 200 ms to start again. Release to finish; wait for Recording before speaking."
        }
        return dictationShortcutMode != .toggle
            ? "Hold \(shortcutName) to record, release to finish."
            : "Press \(shortcutName) to record, press again to finish."
    }
    var localeIdentifier: String { speechSelection.localeIdentifier }
    var modelsReady: Bool { speechSelection.isReady }
    var modelStatus: String { speechSelection.status }
    var resolvedModelLocale: String? { speechSelection.resolvedLocaleIdentifier }
    var isBusy: Bool { session.isBusy || speech.isBusy || reviewedInsertion.isInProgress || meeting.isActive }
    var canCancelDictation: Bool { session.isBusy || reviewedInsertion.isInProgress }
    var supportsReviewInsertion: Bool { BlurtRuntimeProfile.supportsInsertion }
    var isInserting: Bool { reviewedInsertion.isInProgress }
    var insertionTargetName: String? {
        reviewedInsertion.target?.applicationName ?? insertionCandidateName
    }
    var canInsertReview: Bool {
        guard supportsReviewInsertion, !isTesting, !isBusy, let review else { return false }
        return reviewedInsertion.canRequest(requestID: review.requestID, text: review.text)
    }
    var isStartingRecording: Bool { session.phase == .preparing }
    var isRecording: Bool { session.phase == .recording }
    var isShowingLiveDraft: Bool { session.phase == .recording || session.phase == .processing }
    var liveDraft: String? { isShowingLiveDraft ? session.draft : nil }
    var vocabularyLibrary: VocabularyLibrarySnapshot {
        .init(personalEntries: vocabulary, packs: vocabularyPacks)
    }
    var enabledTermCount: Int { vocabularyContextTerms.count }
    var backendDescription: String { engine.detail }
    var selectedModelName: String { engine.modelName }
    var hasUncopiedReviewEdits: Bool {
        review?.hasUncopiedEdits == true || cloudText.chineseReview?.hasUncopiedEdits == true
            || cloudText.englishReview?.hasUncopiedEdits == true
    }
    var canCopyReview: Bool { !isBusy && review?.canCopy == true }
    private var canReleaseReviewAfterHistoryRemoval: Bool {
        guard !hasUnsavedPolishedHistory else { return false }
        guard cloudText.chineseReview?.hasUncopiedEdits != true,
              cloudText.englishReview?.hasUncopiedEdits != true else { return false }
        return review?.canReleaseAfterHistoryRemoval(originalIsUnsaved: hasUnsavedTranscript)
            ?? !hasUnsavedTranscript
    }

    var canStart: Bool { dictationStartBlockReason == nil }

    private var dictationStartBlockReason: String? {
        if shuttingDown { return "Blurt is shutting down." }
        if meeting.isActive { return "Record + Transcribe is active. Stop that session before microphone dictation." }
        if isBusy { return "Another operation is still active. A new recording has not started." }
        if hasUncopiedReviewEdits { return "Copy your edits or explicitly discard them before starting another recording." }
        if isSavingHistory { return "Local history is still being saved. Wait for it to finish." }
        if hasUnsavedTranscript { return "The previous original is not saved. Copy it or retry saving before recording again." }
        if hasUnsavedPolishedHistory { return "Polished results are not saved. Retry saving, or copy and explicitly dismiss this result." }
        if isInitializing || !initialized { return "Local data is still loading. Wait for it to finish." }
        if isSavingVocabulary { return "Vocabulary is still being saved. Wait for it to finish." }
        if !isHistoryAvailable || !isVocabularyAvailable { return "Local data is unavailable. Resolve the storage error before recording." }
        if isPreparingModels || isRefreshingAvailability { return "Speech resources are being prepared. Wait for them to finish." }
        if !microphoneAuthorized { return "Allow microphone access in Permissions & Privacy before recording." }
        if !modelsReady { return "Prepare a speech model in Speech & Models before recording." }
        if isTesting { return "Microphone capture is disabled in this test profile." }
        return nil
    }

    var statusTitle: String {
        if isInserting { return "Preparing reviewed insertion" }
        switch session.phase {
        case .preparing: return "Starting microphone"
        case .recording: return "Recording"
        case .processing: return "Transcribing on this Mac"
        case .readyForDelivery, .writing: return "Preparing transcript review"
        case .idle, .ended: break
        }
        if isPreparingModels { return "Preparing local model" }
        if isInitializing { return "Loading local data" }
        if isRefreshingAvailability { return "Checking local model" }
        if speech.isBusy { return "Releasing recognizer" }
        if isSavingHistory { return "Saving locally" }
        if hasUnsavedTranscript { return "Transcript is not saved" }
        if !isHistoryAvailable || !isVocabularyAvailable { return "Local storage needs attention" }
        if !microphoneAuthorized { return "Microphone access required" }
        if !modelsReady { return "Prepare local speech" }
        return readyStatusTitle
    }

    var readyStatusTitle: String {
        if session.reason == .cancelled { return "Dictation cancelled" }
        if session.reason == .releasedBeforePreparation { return "Recording did not start" }
        if session.reason == .noSpeech { return "No speech detected" }
        if let review { return review.canCopy ? "Review transcript" : "Ready for next dictation" }
        return "Ready to dictate"
    }

    var statusDetail: String {
        if isInserting { return reviewedInsertion.message }
        if isStartingRecording {
            return recordingUsesToggle
                ? "The microphone is getting ready. Start speaking when the status changes to Recording."
                : "Keep holding while the microphone gets ready. Start speaking when the status changes to Recording."
        }
        if isRecording {
            return recordingUsesToggle
                ? "Press \(recordingShortcutName) again to finish. Live text is a draft; nothing is copied automatically."
                : "Keep holding. Live text is a draft and may change. Release to finish; nothing is copied automatically."
        }
        if session.phase == .processing {
            return "Finishing the complete transcript. The draft stays read-only until final review is ready."
        }
        if isPreparingModels { return modelStatus }
        if isInitializing || isRefreshingAvailability {
            return "Preparing local speech resources. The microphone is off."
        }
        if speech.isBusy { return "The previous speech operation is finishing. A new recording has not started." }
        if hasUnsavedTranscript { return "Copy the result or retry saving it before starting another dictation." }
        if session.reason == .noSpeech { return "No result was saved or sent for cloud processing." }
        if !isHistoryAvailable || !isVocabularyAvailable { return "Existing unreadable data is not replaced with an empty store." }
        if !microphoneAuthorized { return "Allow microphone access explicitly in local speech setup." }
        if !modelsReady { return modelStatus }
        if isTesting { return "UI test profile: microphone and global shortcut remain inactive." }
        if hasUncopiedReviewEdits {
            return "Copy your edited text or discard the edits before starting another dictation."
        }
        if review?.isCurrentTextCopied == true {
            if reviewedInsertion.phase == .pasteRequested { return reviewedInsertion.message }
            return "This version was copied explicitly. Switch to the target application and paste it yourself."
        }
        if review?.canCopy == false {
            return "The review text was cleared. \(shortcutInstruction)"
        }
        if review != nil {
            return supportsReviewInsertion
                ? "Check or edit the text, then click Insert or Copy. Insert requests one paste in the original editor; it never sends Enter."
                : "Check or edit the text, then click Copy. Blurt never pastes or sends it for you."
        }
        if session.reason == .releasedBeforePreparation {
            return "Recording was stopped before the microphone was ready. Wait for the recording indicator."
        }
        if engine.qwenModel != nil {
            return "Native Qwen / MLX candidate. \(shortcutInstruction)"
        }
        return engine.supportsVocabulary
            ? "Experimental vocabulary candidate. Review its spoken-punctuation behavior before copying."
            : "Standard transcription does not consume vocabulary hints. Results are held for explicit Copy."
    }

    private var timestamp: TimeInterval {
        let duration = clockOrigin.duration(to: clock.now).components
        return Double(duration.seconds) + Double(duration.attoseconds) / 1_000_000_000_000_000_000
    }

    func initialize() async {
        guard !initialized, !isInitializing, !shuttingDown, !Task.isCancelled else { return }
        isInitializing = true
        defer { isInitializing = false }
        await loadStorage()
        guard !shuttingDown, !Task.isCancelled else { return }
        if !isTesting {
            microphoneAuthorized = OnDeviceSpeechService.microphoneAuthorized
            inputMonitoringAuthorized = GlobalPushToTalk.hasListeningAccess
            insertionAccessAuthorized = NativeEditorInsertion.accessAvailable
            if supportsReviewInsertion {
                loadInsertionApplicationRules()
                refreshInsertionApplications()
            }
            await refreshAvailability()
            await prepareInputMetadata()
        }
        guard !shuttingDown, !Task.isCancelled else { return }
        initialized = true
        if !isTesting && defaults.bool(forKey: "globalShortcutEnabled") {
            setGlobalShortcutEnabled(true)
        }
        startExpiryTask()
    }

    func showDictationWindow(focus: Bool = true) {
        dictationStartFailure = nil
        presentDictationWindow(focus: focus)
    }

    func showMeetingWindow() {
        guard BlurtRuntimeProfile.supportsMeetingTranscription, !isTesting, !shuttingDown else { return }
        meetingWindow.show(model: meeting) { [weak self] in self?.startMeeting() }
    }

    func reopenMeetingWindow() -> Bool {
        guard BlurtRuntimeProfile.supportsMeetingTranscription, !shuttingDown else { return false }
        return meetingWindow.reopen()
    }

    func startMeeting() {
        guard BlurtRuntimeProfile.supportsMeetingTranscription else { return }
        showMeetingWindow()
        guard !isBusy, !isSavingVocabulary, !isPreparingModels, !isRefreshingAvailability, !shuttingDown else {
            meeting.rejectStart("Finish the current operation before Record + Transcribe.")
            return
        }
        guard initialized, isHistoryAvailable, let qwenModel = engine.qwenModel,
              modelsReady, let directory = speechSelection.modelDirectory, let qwenModelStore else {
            meeting.rejectStart("Choose and prepare a local Qwen model in Speech & Models before starting.")
            return
        }
        let language: String? = localeIdentifier == "auto"
            ? nil : (localeIdentifier.hasPrefix("zh") ? "Chinese" : "English")
        let selection = try? engine.vocabularyContextBudget.select(vocabularyContextEntries)
        let context = selection?.context ?? ""
        let notice = selection?.isPartial == true
            ? "Continuous transcription uses conservative speech detection and \(selection!.terms.count) of \(selection!.totalCount) enabled vocabulary terms."
            : "Continuous transcription uses conservative speech detection with your enabled vocabulary. Speak near the microphone."
        let speech = speech
        meeting.start(
            modelIdentifier: engine.modelIdentifier, locale: localeIdentifier,
            vocabularyNotice: notice,
            prepare: { [weak self] in
                guard let self, !self.isTesting else { throw CancellationError() }
                if !OnDeviceSpeechService.microphoneAuthorized {
                    self.microphoneAuthorized = await OnDeviceSpeechService.requestMicrophoneAccess()
                }
                guard OnDeviceSpeechService.microphoneAuthorized else { throw SpeechFailure.microphonePermission }
                try await speech.prepareQwenModel(directory: directory) {
                    try await qwenModelStore.prepareForLoading(qwenModel)
                } verifyLoaded: {
                    try await qwenModelStore.verifyLoadedDirectory(qwenModel)
                }
            },
            transcribe: { chunk in
                try await speech.transcribeMeetingChunk(
                    chunk, directory: directory, language: language, context: context
                )
            }
        )
    }

    private func presentDictationWindow(focus: Bool) {
        guard !isTesting, !shuttingDown else { return }
        dictationWindow.show(model: self, focus: focus) { [weak self] message in
            self?.postNotice(message)
        }
    }

    func setDictationPlacement(_ placement: DictationPlacementPreference) {
        guard !isBusy else {
            postNotice("Finish the current dictation before changing window placement.")
            return
        }
        dictationPlacement = placement
        if !isTesting { defaults.set(placement.rawValue, forKey: "dictationWindowPlacement") }
    }

    func setKeepsDictationWindowOpenOnAppSwitch(_ value: Bool) {
        guard !isBusy else {
            postNotice("Finish the current dictation before changing window behavior.")
            return
        }
        keepsDictationWindowOpenOnAppSwitch = value
        if !isTesting { defaults.set(value, forKey: "keepDictationWindowOpenOnAppSwitch") }
    }

    func refreshPermissionStatus() {
        guard !isTesting else { return }
        microphoneAuthorized = OnDeviceSpeechService.microphoneAuthorized
        inputMonitoringAuthorized = GlobalPushToTalk.hasListeningAccess
        insertionAccessAuthorized = NativeEditorInsertion.accessAvailable
    }

    func requestInsertionAccess() {
        guard supportsReviewInsertion, !isTesting, !isBusy, !shuttingDown else { return }
        permissionGuide.show(.insertion, refresh: { [weak self] in
            self?.refreshPermissionStatus()
            return self?.insertionAccessAuthorized == true
        }, onError: { [weak self] in self?.errorMessage = $0 })
    }

    func insertionMode(for bundle: String) -> InsertionApplicationMode {
        insertionApplicationRules.first { $0.bundleIdentifier == bundle }?.mode ?? .defaultRule
    }

    func insertionAccess(for bundle: String) -> InsertionApplicationAccess {
        let access = InsertionApplicationPolicy.access(
            bundleIdentifier: bundle, mode: insertionMode(for: bundle), defaultRule: defaultInsertionRule
        )
        if access == .prohibited { return access }
        return insertionApplicationRulesError == nil ? access : .copyOnly
    }

    func refreshInsertionApplications() {
        guard supportsReviewInsertion else { return }
        var names = Dictionary(uniqueKeysWithValues: insertionApplicationRules.map {
            ($0.bundleIdentifier, $0.applicationName)
        })
        names["com.sublimetext.4"] = "Sublime Text"
        if !isTesting {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                guard let bundle = app.bundleIdentifier,
                      InsertionApplicationPolicy.access(bundleIdentifier: bundle, mode: .allow) != .prohibited else { continue }
                names[bundle] = InsertionApplicationPolicy.applicationName(app.localizedName, bundleIdentifier: bundle)
            }
        }
        insertionApplications = names.map {
            InsertionApplicationRule(
                bundleIdentifier: $0.key, applicationName: $0.value, mode: insertionMode(for: $0.key)
            )
        }.sorted {
            $0.applicationName.localizedCaseInsensitiveCompare($1.applicationName) == .orderedAscending
        }
    }

    func setInsertionApplicationRule(_ rule: InsertionApplicationRule, confirmed: Bool) {
        guard supportsReviewInsertion, !isBusy, insertionApplicationRulesError == nil else {
            postNotice("Finish the current operation or reset invalid application rules before changing them.")
            return
        }
        do {
            let rules = try InsertionApplicationRules.applying(
                rule, to: insertionApplicationRules, confirmed: confirmed, defaultRule: defaultInsertionRule
            )
            let data = try InsertionApplicationRules.encode(rules)
            if !isTesting { defaults.set(data, forKey: "insertionApplicationRules") }
            insertionApplicationRules = rules
            if reviewedInsertion.target?.bundleIdentifier == rule.bundleIdentifier {
                clearInsertionTarget("Application rules changed. Start dictation again in the intended application.")
            }
            refreshInsertionApplications()
        } catch {
            errorMessage = message(for: error, operation: "Change insertion rule")
        }
    }

    func setDefaultInsertionRule(_ rule: InsertionApplicationDefault) {
        guard supportsReviewInsertion, !isBusy, insertionApplicationRulesError == nil else {
            postNotice("Finish the current operation or reset invalid application rules before changing the default.")
            return
        }
        guard rule != defaultInsertionRule else { return }
        if !isTesting { defaults.set(rule.rawValue, forKey: "defaultInsertionRule") }
        defaultInsertionRule = rule
        clearInsertionTarget("Default application rule changed. Start dictation again in the intended application.")
    }

    func resetInsertionApplicationRules(confirmed: Bool) {
        guard confirmed, supportsReviewInsertion, !isBusy else { return }
        if !isTesting {
            defaults.removeObject(forKey: "insertionApplicationRules")
            defaults.removeObject(forKey: "defaultInsertionRule")
        }
        insertionApplicationRules = []
        defaultInsertionRule = .insert
        insertionApplicationRulesError = nil
        clearInsertionTarget("Rules reset. Ordinary applications allow Insert by default; terminal applications and Teams remain Copy-only unless enabled separately.")
        refreshInsertionApplications()
    }

    private func loadInsertionApplicationRules() {
        do {
            let raw = defaults.object(forKey: "insertionApplicationRules")
            guard raw == nil || raw is Data else { throw InsertionApplicationRuleError.invalidStorage }
            let rules = try InsertionApplicationRules.decode(raw as? Data)
            let rawDefault = defaults.object(forKey: "defaultInsertionRule")
            let defaultRule: InsertionApplicationDefault
            if let rawDefault {
                guard let value = rawDefault as? String,
                      let decoded = InsertionApplicationDefault(rawValue: value) else {
                    throw InsertionApplicationRuleError.invalidStorage
                }
                defaultRule = decoded
            } else {
                defaultRule = .insert
            }
            let changed = rules != insertionApplicationRules || defaultRule != defaultInsertionRule
                || insertionApplicationRulesError != nil
            insertionApplicationRules = rules
            defaultInsertionRule = defaultRule
            insertionApplicationRulesError = nil
            if changed, reviewedInsertion.target != nil {
                clearInsertionTarget("Application rules changed. Start dictation again to bind a new target.")
            }
        } catch {
            defaultInsertionRule = .copyOnly
            insertionApplicationRulesError = "Saved application rules could not be read. All targets stay Copy-only until you reset the rules."
            if reviewedInsertion.target != nil {
                clearInsertionTarget("Application rules could not be read. All applications stay Copy-only until reset.")
            }
        }
    }

    private func loadStorage() async {
        do {
            if dataDirectory == nil {
                if isTesting {
                    dataDirectory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("Blurt-UI-\(UUID().uuidString)", isDirectory: true)
                } else {
                    guard !BlurtRuntimeProfile.anotherInstanceIsRunning() else {
                        throw ApplicationDataLeaseError.busy
                    }
                    dataDirectory = try BlurtRuntimeProfile.dataDirectory()
                }
            }
            guard let dataDirectory else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(
                at: dataDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if dataLease == nil { dataLease = try ApplicationDataLease(directory: dataDirectory) }
            if historyStore == nil {
                historyStore = HistoryStore(fileURL: dataDirectory.appendingPathComponent("history.json"))
            }
            if vocabularyStore == nil {
                vocabularyStore = VocabularyStore(fileURL: dataDirectory.appendingPathComponent("vocabulary.json"))
            }
            if qwenModelStore == nil {
                qwenModelStore = QwenModelStore(
                    rootDirectory: dataDirectory.appendingPathComponent("Models", isDirectory: true)
                )
            }
            await meeting.configure(directory: dataDirectory)
        } catch {
            isHistoryAvailable = false
            isVocabularyAvailable = false
            historyLoadError = message(for: error, operation: "Open local storage")
            vocabularyLoadError = historyLoadError
            errorMessage = historyLoadError
            return
        }

        if let historyStore {
            do {
                history = try await historyStore.load()
                isHistoryAvailable = true
                historyLoadError = nil
                if session.requestID == nil { latestTranscript = history.first }
            } catch {
                isHistoryAvailable = false
                historyLoadError = message(for: error, operation: "Read local history")
                errorMessage = historyLoadError
            }
        }
        if let vocabularyStore {
            do {
                applyVocabularyLibrary(try await vocabularyStore.loadLibrary())
                isVocabularyAvailable = true
                vocabularyLoadError = nil
            } catch {
                isVocabularyAvailable = false
                vocabularyLoadError = message(for: error, operation: "Read vocabulary")
                errorMessage = vocabularyLoadError
            }
        }
    }

    func refreshAvailability() async {
        guard !shuttingDown, !isBusy, !isPreparingModels else { return }
        if !isHistoryAvailable || !isVocabularyAvailable { await loadStorage() }
        guard !isTesting else { return }
        microphoneAuthorized = OnDeviceSpeechService.microphoneAuthorized
        inputMonitoringAuthorized = GlobalPushToTalk.hasListeningAccess
        let generation = speechSelection.resetAvailability(status: "Checking local model")
        isRefreshingAvailability = true
        let selectedEngine = engine
        var availability = await modelAvailability(for: selectedEngine, localeIdentifier: localeIdentifier)
        if selectedEngine.qwenModel != nil, availability.isReady {
            do {
                try await speech.prepareSpeechDetection()
            } catch {
                availability = SpeechAvailability(
                    localeIdentifier: availability.localeIdentifier, state: .missing,
                    detail: message(for: error, operation: "Prepare speech detection")
                )
            }
        }
        guard !shuttingDown, speechSelection.receive(availability, for: generation) else { return }
        isRefreshingAvailability = false
    }

    func modelAvailability(
        for engine: LocalSpeechEngine, localeIdentifier: String
    ) async -> SpeechAvailability {
        guard let qwenModel = engine.qwenModel else {
            if localeIdentifier == "auto" {
                return SpeechAvailability(
                    localeIdentifier: nil, state: .unsupported,
                    detail: "Automatic language detection is supported by local Qwen models. Choose Chinese or English for Apple models."
                )
            }
            return await OnDeviceSpeechService.inspect(engine: engine, localeIdentifier: localeIdentifier)
        }
        guard ["auto", "zh-CN", "en-US"].contains(localeIdentifier) else {
            return SpeechAvailability(localeIdentifier: nil, state: .unsupported)
        }
        guard let qwenModelStore else {
            return SpeechAvailability(
                localeIdentifier: nil, state: .missing, detail: "Local model storage is unavailable. Refresh setup."
            )
        }
        let availability = await qwenModelStore.inspect(qwenModel)
        let state: SpeechAvailability.State
        switch availability.state {
        case .installed: state = .installed
        case .preparing: state = .downloading
        case .missing, .invalid: state = .missing
        }
        return SpeechAvailability(
            localeIdentifier: localeIdentifier, state: state,
            modelDirectory: availability.directory, detail: availability.detail
        )
    }

    private func prepareSelectedAssets(
        engine: LocalSpeechEngine, localeIdentifier: String,
        onProgress: @escaping @MainActor @Sendable (Double?) -> Void
    ) async throws -> SpeechAvailability {
        try await ModelPreparation.run(release: {
            try await self.speech.releaseQwenModel()
        }, prepare: {
            guard let qwenModel = engine.qwenModel else {
                return try await OnDeviceSpeechService.prepareAssets(
                    engine: engine, localeIdentifier: localeIdentifier, onProgress: onProgress
                )
            }
            guard let qwenModelStore = self.qwenModelStore else { throw CocoaError(.fileNoSuchFile) }
            let directory = try await qwenModelStore.prepare(qwenModel, onProgress: onProgress)
            try Task.checkCancellation()
            try await self.speech.prepareQwenModel(directory: directory) {
                try await qwenModelStore.prepareForLoading(qwenModel)
            } verifyLoaded: {
                try await qwenModelStore.verifyLoadedDirectory(qwenModel)
            }
            try Task.checkCancellation()
            return SpeechAvailability(
                localeIdentifier: localeIdentifier, state: .installed, modelDirectory: directory
            )
        })
    }

    func requestMicrophoneAccess() async {
        guard !isTesting, !isBusy, !isPreparingModels, !shuttingDown else { return }
        microphoneAuthorized = await OnDeviceSpeechService.requestMicrophoneAccess()
        if !microphoneAuthorized {
            errorMessage = "Microphone access was not granted. Open System Settings > Privacy & Security > Microphone, then refresh Blurt's status."
        } else {
            await prepareInputMetadata()
        }
    }

    private func prepareInputMetadata() async {
        guard microphoneAuthorized, !shuttingDown else { return }
        do {
            try await speech.prepareInputMetadata()
        } catch is CancellationError {
            return
        } catch {
            let detail = message(for: error, operation: "Prepare audio metadata")
            logger.error("\(detail, privacy: .public); capture will recheck.")
        }
    }

    func prepareModels() async {
        guard !isTesting, !isBusy, !isPreparingModels, !shuttingDown else { return }
        errorMessage = nil
        let availabilityRequest = speechSelection.resetAvailability(
            status: "Preparing explicitly requested public assets"
        )
        isRefreshingAvailability = false
        let generation = UUID()
        preparationGeneration = generation
        isPreparingModels = true
        modelProgress = nil
        let selectedEngine = engine
        let selectedLocale = localeIdentifier
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let availability = try await self.prepareSelectedAssets(
                    engine: selectedEngine, localeIdentifier: selectedLocale
                ) { [weak self] progress in
                    guard let self, self.preparationGeneration == generation,
                          self.isPreparingModels, !self.shuttingDown else { return }
                    self.modelProgress = progress
                }
                guard !Task.isCancelled, !self.shuttingDown,
                      self.preparationGeneration == generation else { return }
                self.speechSelection.receive(availability, for: availabilityRequest)
            } catch is CancellationError {
                if self.preparationGeneration == generation {
                    self.speechSelection.resetAvailability(status: "Preparation cancelled")
                }
            } catch {
                if self.preparationGeneration == generation {
                    let reason = self.message(for: error, operation: "Prepare local speech")
                    self.speechSelection.preparationFailed(reason: reason)
                    self.errorMessage = reason
                }
            }
            if self.preparationGeneration == generation { self.isPreparingModels = false }
        }
        preparationTask = task
        await task.value
    }

    func cancelModelPreparation() {
        guard isPreparingModels else { return }
        preparationGeneration = UUID()
        preparationTask?.cancel()
        isPreparingModels = false
        modelProgress = nil
        speechSelection.resetAvailability(
            status: "Preparation request cancelled; refresh to check model files."
        )
    }

    func setLocale(_ identifier: String) {
        guard !isBusy, !isPreparingModels else {
            postNotice("Finish the current operation before changing language.")
            return
        }
        guard ["auto", "zh-CN", "en-US"].contains(identifier) else {
            errorMessage = "Choose a supported language from the list."
            return
        }
        speechSelection.select(localeIdentifier: identifier)
        isRefreshingAvailability = false
        if !isTesting { defaults.set(identifier, forKey: "speechLocale") }
        Task { await refreshAvailability() }
    }

    func setEngine(_ value: LocalSpeechEngine) {
        guard !isBusy, !isPreparingModels else {
            postNotice("Finish the current operation before changing the recognition engine.")
            return
        }
        speechSelection.select(engine: value)
        isRefreshingAvailability = false
        if !isTesting { defaults.set(value.rawValue, forKey: "speechEngine") }
        Task {
            guard engine == value, !isBusy, !isPreparingModels, !shuttingDown else { return }
            do {
                try await speech.releaseQwenModel()
                await refreshAvailability()
            } catch {
                errorMessage = message(for: error, operation: "Release the previous model")
            }
        }
    }

    func setGlobalShortcutEnabled(_ enabled: Bool) {
        guard !isTesting, !isBusy else {
            postNotice("The shortcut cannot be changed during an active operation.")
            return
        }
        if hotkeys.isEmpty { hotkeys = makeHotkeys(dictationShortcuts) }
        if shortcutActivity == nil { shortcutActivity = makeShortcutActivity(dictationShortcuts) }
        do {
            if enabled {
                guard !dictationShortcuts.isEmpty else {
                    errorMessage = "Add at least one shortcut before enabling dictation shortcuts."
                    return
                }
                for binding in dictationShortcuts { try hotkeys[binding.id]?.enable() }
                try shortcutActivity?.enable()
            } else {
                shortcutActivity?.disable()
                hotkeys.values.forEach { $0.disable() }
            }
            globalShortcutEnabled = enabled && hotkeys.values.allSatisfy(\.isEnabled)
            defaults.set(globalShortcutEnabled, forKey: "globalShortcutEnabled")
        } catch {
            shortcutActivity?.disable()
            hotkeys.values.forEach { $0.disable() }
            globalShortcutEnabled = false
            errorMessage = message(for: error, operation: "Change global shortcut")
        }
    }

    private func makeHotkeys(_ bindings: [DictationShortcutBinding]) -> [UUID: GlobalPushToTalk] {
        Dictionary(uniqueKeysWithValues: bindings.map { binding in
            (binding.id, GlobalPushToTalk(
                // Fast mode always starts immediately; saved 50/100 ms delays are legacy.
                shortcut: binding.shortcut, mode: binding.mode, fastHoldDelay: .immediate,
                interceptPress: { [weak self] in
                    guard binding.shortcut.keyCode == 53, binding.shortcut.modifiers.isEmpty else { return false }
                    return self?.dictationWindow.closeIfVisible() ?? false
                },
                recognizesDoubleTap: binding.mode != .toggle && binding.shortcut.supportsHold,
                doubleTapContext: { [weak self] in self?.quickInsertContext },
                hasHeldReview: { [weak self] in
                    self?.dictationWindow.isVisible == true && self?.review != nil
                },
                onDoubleTap: { [weak self] context in self?.insertFromDoubleTap(context: context) },
                onPrewarm: { [weak self] in
                    guard let self, self.dictationStartBlockReason == nil else { return }
                    self.speech.prewarmMicrophone(engine: self.engine)
                },
                onPrewarmCancel: { [weak self] in self?.speech.cancelPrewarm() },
                onPress: { [weak self] pressedAt in
                    guard let self, !self.isBusy else { return nil }
                    return self.startDictation(presentWindow: true, shortcut: binding, pressedAt: pressedAt)
                },
                onRelease: { [weak self] id in self?.stopDictation(id) },
                onCancel: { [weak self] id in
                    guard let self, self.session.requestID == id, self.session.isBusy else { return }
                    self.cancelDictation()
                },
                onMonitoringStopped: { [weak self] explanation in
                    guard let self else { return }
                    if self.globalShortcutEnabled {
                        self.globalShortcutEnabled = false
                        self.shortcutActivity?.disable()
                        self.hotkeys.values.forEach { $0.disable() }
                    }
                    self.inputMonitoringAuthorized = GlobalPushToTalk.hasListeningAccess
                    self.errorMessage = explanation
                },
                inputMonitoringAvailable: { [weak self] in self?.shortcutActivity?.isEnabled ?? true }
            ))
        })
    }

    private func makeShortcutActivity(_ bindings: [DictationShortcutBinding]) -> ShortcutActivityMonitor? {
        guard bindings.contains(where: { $0.mode != .toggle }) else { return nil }
        return ShortcutActivityMonitor(onActivity: { [weak self] code, flags, modifier in
            guard let self else { return }
            for binding in self.dictationShortcuts where binding.shortcut.isInterveningActivity(
                keyCode: code, flags: flags, modifierChange: modifier
            ) {
                self.hotkeys[binding.id]?.noteInterveningKey()
            }
        }, onFailure: { [weak self] error in
            guard let self else { return }
            self.globalShortcutEnabled = false
            self.hotkeys.values.forEach { $0.disable() }
            self.errorMessage = error
        })
    }

    private func loadShortcutPreferences() {
        do {
            if let data = defaults.data(forKey: "dictationShortcutBindings") {
                let bindings = try JSONDecoder().decode([DictationShortcutBinding].self, from: data)
                try DictationShortcutBinding.validate(bindings)
                dictationShortcuts = bindings
                return
            }

            var shortcut = DictationShortcut.fn
            var mode = DictationShortcutMode.hold
            if let data = defaults.data(forKey: "dictationShortcut") {
                shortcut = try JSONDecoder().decode(DictationShortcut.self, from: data)
                guard shortcut.isValid else {
                    errorMessage = "The saved shortcut is invalid. Fn is selected; choose a valid shortcut in Settings."
                    return
                }
            }
            if let raw = defaults.string(forKey: "dictationShortcutMode") {
                guard let storedMode = DictationShortcutMode(rawValue: raw) else {
                    errorMessage = "The saved shortcut mode is invalid. Hold to record is selected."
                    return
                }
                mode = storedMode
            }
            var migrated = [DictationShortcutBinding(shortcut: shortcut, mode: mode)]
            if !shortcut.isFunctionKey { migrated.append(DictationShortcutBinding(shortcut: .fn)) }
            try DictationShortcutBinding.validate(migrated)
            dictationShortcuts = migrated
        } catch {
            errorMessage = "The saved shortcut could not be read. Fn is selected; save a new shortcut in Settings."
        }
    }

    private func loadDefaultInsertionVariant() {
        guard let raw = defaults.string(forKey: "defaultPolishedInsertionVariant") else { return }
        guard let variant = DictationResultVariant(rawValue: raw) else {
            errorMessage = "The default output choice is invalid. English is selected; choose an output in Settings."
            return
        }
        defaultInsertionVariant = variant
        selectedResultVariant = variant
        showsPolishedResult = variant != .original
    }

    func setDefaultInsertionVariant(_ variant: DictationResultVariant) {
        guard !isBusy else {
            errorMessage = "Finish the current operation before changing the default output."
            return
        }
        defaultInsertionVariant = variant
        if !isTesting { defaults.set(variant.rawValue, forKey: "defaultPolishedInsertionVariant") }
    }

    func selectResultForInsertion(_ variant: DictationResultVariant) {
        guard !isBusy else { return }
        selectedResultVariant = variant
        invalidateQuickInsertGesture()
        rememberApplicationOutputSelection()
    }

    func setShowsPolishedResult(_ showsPolished: Bool) {
        guard !isBusy else { return }
        showsPolishedResult = showsPolished
        rememberApplicationOutputSelection()
    }

    func prepareResultSelection(for application: DictationApplication?) {
        dictationApplication = application
        selectedResultVariant = ApplicationOutputPreferences.selection(
            for: application, in: applicationOutputPreferences, fallback: defaultInsertionVariant
        )
        showsPolishedResult = selectedResultVariant != .original
        invalidateQuickInsertGesture()
    }

    private var preferredCloudLanguage: BilingualLanguage {
        let variant = selectedResultVariant == .original ? defaultInsertionVariant : selectedResultVariant
        return variant == .chinese ? .chinese : .english
    }

    private func rememberApplicationOutputSelection() {
        guard let dictationApplication else { return }
        setApplicationOutputPreference(.init(application: dictationApplication, variant: selectedInsertionVariant))
    }

    func setApplicationOutputPreference(_ preference: ApplicationOutputPreference) {
        guard !isBusy, applicationOutputPreferencesError == nil else {
            errorMessage = applicationOutputPreferencesError
                ?? "Finish dictation before changing per-app defaults."
            return
        }
        do {
            let updated = try ApplicationOutputPreferences.applying(preference, to: applicationOutputPreferences)
            let data = try ApplicationOutputPreferences.encode(updated)
            if !isTesting { defaults.set(data, forKey: "applicationOutputPreferences") }
            applicationOutputPreferences = updated
        } catch {
            errorMessage = message(for: error, operation: "Remember application output")
        }
    }

    func resetApplicationOutputPreferences(bundleIdentifier: String? = nil) {
        guard !isBusy else {
            postNotice("Finish dictation before resetting per-app defaults.")
            return
        }
        if let bundleIdentifier {
            guard applicationOutputPreferencesError == nil else {
                postNotice("Reset all unreadable per-app defaults before changing individual entries.")
                return
            }
            do {
                let updated = applicationOutputPreferences.filter { $0.id != bundleIdentifier }
                let data = try ApplicationOutputPreferences.encode(updated)
                if !isTesting { defaults.set(data, forKey: "applicationOutputPreferences") }
                applicationOutputPreferences = updated
            } catch {
                errorMessage = message(for: error, operation: "Reset application output")
            }
        } else {
            if !isTesting { defaults.removeObject(forKey: "applicationOutputPreferences") }
            applicationOutputPreferences = []
            applicationOutputPreferencesError = nil
        }
    }

    private func loadApplicationOutputPreferences() {
        do {
            let raw = defaults.object(forKey: "applicationOutputPreferences")
            guard raw == nil || raw is Data else { throw ApplicationOutputPreferenceError.invalidStorage }
            applicationOutputPreferences = try ApplicationOutputPreferences.decode(raw as? Data)
        } catch {
            applicationOutputPreferencesError = "Saved per-app defaults could not be read. The global default is used; reset per-app defaults in Output & Apps to remember new choices."
        }
    }

    func setWaveformStyle(_ style: WaveformStyle) {
        waveformStyle = style
        if !isTesting { defaults.set(style.rawValue, forKey: "waveformStyle") }
    }

    func invalidateQuickInsertGesture() { quickInsertEpoch = UUID() }

    private func insertFromDoubleTap(context: UUID) {
        guard quickInsertContext == context, let review = selectedInsertionReview else { return }
        let operation = UUID()
        quickInsertEpoch = operation
        Task { @MainActor [weak self, weak review] in
            guard let self, let review, self.quickInsertContext == operation,
                  self.selectedInsertionReview === review, self.canInsertCloudReview(review) else { return }
            if await self.insertReviewedText(review) {
                self.dictationWindow.closeIfVisible()
            }
        }
    }

    @discardableResult
    func setDictationShortcut(_ shortcut: DictationShortcut, mode: DictationShortcutMode) -> Bool {
        var bindings = dictationShortcuts
        if bindings.isEmpty {
            bindings.append(DictationShortcutBinding(shortcut: shortcut, mode: mode))
        } else {
            bindings[0].shortcut = shortcut
            bindings[0].mode = mode
        }
        return setDictationShortcuts(bindings)
    }

    @discardableResult
    func setDictationShortcuts(_ bindings: [DictationShortcutBinding]) -> Bool {
        guard !isBusy else {
            postNotice("Finish dictation before changing its shortcut.")
            return false
        }
        guard bindings != dictationShortcuts else { return true }
        let previous = hotkeys
        let previousActivity = shortcutActivity
        let wasEnabled = globalShortcutEnabled
        do {
            try DictationShortcutBinding.validate(bindings)
            let data = try JSONEncoder().encode(bindings)
            let next = makeHotkeys(bindings)
            let nextActivity = makeShortcutActivity(bindings)
            previousActivity?.disable()
            previous.values.forEach { $0.disable() }
            do {
                if !isTesting {
                    for binding in bindings where wasEnabled || !binding.shortcut.isModifierKey {
                        try next[binding.id]?.enable()
                    }
                    if wasEnabled { try nextActivity?.enable() }
                    if !wasEnabled { next.values.forEach { $0.disable() } }
                }
            } catch {
                nextActivity?.disable()
                next.values.forEach { $0.disable() }
                do {
                    if wasEnabled {
                        for hotkey in previous.values { try hotkey.enable() }
                        try previousActivity?.enable()
                    }
                } catch {
                    previousActivity?.disable()
                    previous.values.forEach { $0.disable() }
                    globalShortcutEnabled = false
                    errorMessage = message(for: error, operation: "Restore previous shortcut")
                    return false
                }
                throw error
            }
            hotkeys = next
            shortcutActivity = nextActivity
            dictationShortcuts = bindings
            globalShortcutEnabled = wasEnabled && !next.isEmpty && next.values.allSatisfy(\.isEnabled)
            if !isTesting {
                defaults.set(data, forKey: "dictationShortcutBindings")
                defaults.set(globalShortcutEnabled, forKey: "globalShortcutEnabled")
            }
            errorMessage = nil
            return true
        } catch {
            globalShortcutEnabled = wasEnabled && !previous.isEmpty && previous.values.allSatisfy(\.isEnabled)
            errorMessage = message(for: error, operation: "Change global shortcut")
            return false
        }
    }

    func requestFnMonitoringAccess() {
        guard !isTesting, !isBusy, !isPreparingModels, !shuttingDown else { return }
        permissionGuide.show(.inputMonitoring, refresh: { [weak self] in
            self?.refreshPermissionStatus()
            return self?.inputMonitoringAuthorized == true
        }, onError: { [weak self] in self?.errorMessage = $0 })
    }

    @discardableResult
    func startDictation(
        presentWindow: Bool = false, shortcut: DictationShortcutBinding? = nil, pressedAt: TimeInterval? = nil
    ) -> UUID? {
        // Key events and audio use system uptime, not the session's relative clock.
        let requestedAt = ProcessInfo.processInfo.systemUptime
        startupTiming = nil
        startupTimingUnavailable = false
        if let reason = dictationStartBlockReason {
            rejectDictationStart(reason, presentWindow: presentWindow)
            return nil
        }
        dictationStartFailure = nil
        let id = UUID()
        guard session.handle(.begin(requestID: id, target: nil, at: timestamp)) == .accepted else {
            rejectDictationStart("A new recording could not be started.", presentWindow: presentWindow)
            return nil
        }
        DictationPerformance.record(.requestStarted, requestID: id)
        beginStartupTiming(requestID: id, pressedAt: pressedAt, requestedAt: requestedAt)
        clearInsertionTarget()
        dictationApplication = nil
        if presentWindow, NSApp.keyWindow?.isKeyWindow != true,
           let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
           let bundle = app.bundleIdentifier {
            dictationApplication = DictationApplication(bundleIdentifier: bundle, applicationName: app.localizedName)
        }
        if supportsReviewInsertion, presentWindow {
            do {
                reviewedInsertion.bind(try editorInsertion.capture(requestID: id))
            } catch {
                reviewedInsertion.reset(message(for: error, operation: "Insert target"))
            }
        }
        guard !shuttingDown, session.requestID == id, session.phase == .preparing else {
            clearInsertionTarget("The new dictation was cancelled before recording started.")
            return nil
        }
        currentStartedAt = Date()
        recordingUsesToggle = presentWindow && (shortcut?.mode ?? dictationShortcutMode) == .toggle
        recordingShortcutName = shortcut?.shortcut.displayName ?? dictationShortcut.displayName
        currentLocale = localeIdentifier
        currentRecognitionModelIdentifier = engine.modelIdentifier
        retainedRequestID = nil
        currentProcessingMilliseconds = nil
        latestTranscript = nil
        review = nil
        cloudText.reset()
        livePreviewNotice = nil
        vocabularyContextNotice = nil
        errorMessage = nil
        audioLevel = 0
        hasAudioLevel = false
        waveformPresentation.reset()
        let context = engine.supportsVocabulary
            ? vocabularyContextTerms : []
        let entries = engine.supportsVocabulary ? vocabularyContextEntries : nil
        var modelValidator: (@Sendable () async throws -> URL)?
        var loadedModelValidator: (@Sendable () async throws -> URL)?
        if let qwenModel = engine.qwenModel, let qwenModelStore {
            modelValidator = { try await qwenModelStore.prepareForLoading(qwenModel) }
            loadedModelValidator = { try await qwenModelStore.verifyLoadedDirectory(qwenModel) }
        }
        do {
            try speech.start(
                requestID: id, engine: engine, localeIdentifier: localeIdentifier,
                canonicalTerms: context, vocabularyEntries: entries,
                modelDirectory: speechSelection.modelDirectory,
                modelValidator: modelValidator,
                loadedModelValidator: loadedModelValidator,
                // Keep the stability-gate audio instead of discarding it.
                retainsWarmupAudio: true
            ) { [weak self] event in
                self?.handleSpeechEvent(event)
            }
            if presentWindow { showDictationWindow(focus: false) }
            return id
        } catch {
            clearInsertionTarget("Recording did not start. Use your dictation shortcut in the intended editor to begin again.")
            _ = session.handle(.preparationFailed(requestID: id, at: timestamp))
            errorMessage = message(for: error, operation: "Start local dictation")
            rejectDictationStart(errorMessage ?? "Recording did not start.", presentWindow: presentWindow)
            return nil
        }
    }

    private func rejectDictationStart(_ reason: String, presentWindow: Bool) {
        dictationStartFailure = reason
        DictationPerformance.record(.requestStartBlocked)
        postNotice(reason)
        if presentWindow { presentDictationWindow(focus: false) }
    }

    func stopDictation(_ requestID: UUID) {
        guard session.requestID == requestID,
              session.phase == .preparing || session.phase == .recording else { return }
        let wasPreparing = session.phase == .preparing
        guard session.handle(.release(requestID: requestID, at: timestamp)) == .accepted else { return }
        DictationPerformance.record(.released, requestID: requestID)
        hotkeys.values.forEach { $0.recordingEnded(requestID) }
        if wasPreparing {
            clearInsertionTarget("Recording was stopped before the microphone was ready. No insertion target is retained.")
            speech.cancel(requestID: requestID)
            postNotice("Released before the microphone was ready. No recording was started.")
        } else {
            speech.finish(requestID: requestID)
        }
        audioLevel = 0
        hasAudioLevel = false
    }

    func cancelDictation() {
        if isInserting {
            reviewedInsertion.cancel()
            editorInsertion.clear()
            postNotice(reviewedInsertion.message)
            return
        }
        guard let id = session.requestID, session.isBusy else {
            postNotice(speech.isBusy ? "The recognizer is already stopping." : "No dictation is active.")
            return
        }
        _ = session.handle(.cancel(requestID: id, at: timestamp))
        hotkeys.values.forEach { $0.recordingEnded(id) }
        clearInsertionTarget("Dictation was cancelled. No insertion target is retained.")
        livePreviewNotice = nil
        speech.cancel(requestID: id)
        audioLevel = 0
        hasAudioLevel = false
        postNotice("Dictation cancelled. Nothing was automatically copied, pasted or sent.")
    }

    func handleSpeechEvent(_ event: SpeechCaptureEvent) {
        switch event {
        case .vocabularyContext(let id, let selection):
            guard session.requestID == id, session.isBusy else { return }
            vocabularyContextNotice = "Vocabulary context: \(selection.terms.count) of \(selection.totalCount) enabled terms used for this recording. All terms remain saved."
                + (selection.excludedControlTerms > 0 ? " Recognizer control-token spellings were excluded." : "")
        case .started(let id, let captureStartedAt):
            guard session.handle(.prepared(requestID: id, at: timestamp)) == .accepted else {
                speech.cancel(requestID: id)
                return
            }
            do {
                guard captureStartedAt <= ProcessInfo.processInfo.systemUptime else {
                    throw RecordingStartupTiming.TimingError.invalidTimestamp
                }
                guard var timing = startupTiming,
                      try timing.complete(requestID: id, at: captureStartedAt) else {
                    startupTiming = nil
                    startupTimingUnavailable = true
                    logger.error("Recording startup timing is missing or belongs to a different request.")
                    return
                }
                startupTiming = timing
                if timing.pressedAt != nil, let milliseconds = timing.totalMilliseconds {
                    DictationPerformance.record(.keyToCaptureReady, requestID: id, seconds: milliseconds / 1000)
                }
            } catch {
                startupTiming = nil
                startupTimingUnavailable = true
                logger.error("Recording startup timestamps are invalid.")
            }
        case let .level(id, level):
            guard session.requestID == id, session.phase == .recording else { return }
            hasAudioLevel = level?.isFinite == true
            audioLevel = WaveformHistory.normalized(level)
            waveformPresentation.append(level, at: ProcessInfo.processInfo.systemUptime)
        case let .draft(id, text):
            let transition = session.handle(.draft(requestID: id, text: text, at: timestamp))
            if transition == .rejected(.invalidText) {
                livePreviewNotice = "A preview result could not be displayed. The complete result will be checked when recording finishes."
            }
        case let .previewUnavailable(id, failure):
            guard session.requestID == id, isShowingLiveDraft else { return }
            livePreviewNotice = "Live preview paused: \(failure.localizedDescription) Recording continues; stop it for final recognition."
        case let .completed(id, text, resolvedLocale):
            guard session.requestID == id, session.isBusy else { return }
            guard session.phase == .processing else {
                handleSpeechFailure(id, failure: .inputEnded, draft: text)
                return
            }
            currentProcessingMilliseconds = session.releasedAt.map { max(0, timestamp - $0) * 1000 }
            livePreviewNotice = nil
            let transition = session.handle(.finish(
                requestID: id, outcome: .finalized(text: text), at: timestamp
            ))
            guard transition == .accepted, let result = session.result else {
                errorMessage = "The local recognizer returned an invalid result. It was not treated as a completed transcript."
                if let recovered = session.result { retain(recovered, locale: resolvedLocale) }
                return
            }
            retain(result, locale: resolvedLocale)
        case .noSpeech(let id):
            guard session.handle(.finish(requestID: id, outcome: .noSpeech, at: timestamp)) == .accepted else { return }
            hotkeys.values.forEach { $0.recordingEnded(id) }
            clearInsertionTarget()
            dictationApplication = nil
            livePreviewNotice = nil
            audioLevel = 0
            hasAudioLevel = false
        case let .failed(id, failure, draft):
            handleSpeechFailure(id, failure: failure, draft: draft)
        }
    }

    private func handleSpeechFailure(_ id: UUID, failure: SpeechFailure, draft: String?) {
        guard session.requestID == id, session.isBusy else { return }
        hotkeys.values.forEach { $0.recordingEnded(id) }
        currentProcessingMilliseconds = session.releasedAt.map { max(0, timestamp - $0) * 1000 }
        livePreviewNotice = nil
        if session.phase == .preparing {
            _ = session.handle(.preparationFailed(requestID: id, at: timestamp))
        } else {
            _ = session.handle(.finish(requestID: id, outcome: .failed(draft: draft), at: timestamp))
        }
        audioLevel = 0
        hasAudioLevel = false
        if failure == .assetsNotInstalled {
            speechSelection.resetAvailability(status: failure.localizedDescription)
        }
        errorMessage = message(for: failure, operation: "Local dictation")
        if let result = session.result { retain(result, locale: currentLocale ?? localeIdentifier) }
    }

    func beginStartupTiming(requestID: UUID, pressedAt: TimeInterval?, requestedAt: TimeInterval) {
        guard session.requestID == requestID, session.phase == .preparing else { return }
        startupTiming = nil
        startupTimingUnavailable = false
        do {
            startupTiming = try RecordingStartupTiming(
                requestID: requestID, pressedAt: pressedAt, requestedAt: requestedAt
            )
        } catch {
            startupTimingUnavailable = true
            logger.error("The recording startup trigger timestamp is invalid.")
        }
    }

    private func retain(_ result: DictationSession.Result, locale: String) {
        guard retainedRequestID != result.requestID else { return }
        retainedRequestID = result.requestID
        hotkeys.values.forEach { $0.recordingEnded(result.requestID) }
        let record = TranscriptRecord(
            text: result.text, kind: result.kind, deliveryStatus: result.deliveryStatus,
            localeIdentifier: locale, processingMilliseconds: currentProcessingMilliseconds,
            id: result.requestID, createdAt: currentStartedAt ?? Date(),
            recognitionModelIdentifier: currentRecognitionModelIdentifier
        )
        retainTranscriptReview(record)
    }

    func retainTranscriptReview(_ record: TranscriptRecord) {
        latestTranscript = record
        prepareResultSelection(for: dictationApplication)
        review = TranscriptReview(requestID: record.id, originalText: record.text) {
            try Self.writeClipboard($0)
        }
        DictationPerformance.record(record.kind == .finalized ? .originalReady : .unfinishedReady, requestID: record.id,
                                    seconds: record.processingMilliseconds.map { $0 / 1000 })
        hasUnsavedTranscript = true
        saveLatest(record)
        if record.kind == .finalized {
            cloudText.process(
                id: record.id, text: record.text,
                preferredLanguage: preferredCloudLanguage,
                vocabularyHints: cloudVocabularyHints(for: record.text),
                onCompleted: { [weak self] result in self?.savePolishedHistory(result, requestID: record.id) }
            )
        }
    }

    private func saveLatest(_ record: TranscriptRecord) {
        guard !isSavingHistory, let historyStore else {
            errorMessage = "The transcript is held in this window but could not be saved. Use Copy explicitly or retry saving."
            return
        }
        isSavingHistory = true
        let generation = UUID()
        historyWriteGeneration = generation
        historySaveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.historyWriteGeneration == generation { self.isSavingHistory = false } }
            do {
                self.history = try await historyStore.append(record)
                self.isHistoryAvailable = true
                self.historyLoadError = nil
                if self.latestTranscript?.id == record.id { self.hasUnsavedTranscript = false }
            } catch {
                self.errorMessage = self.message(for: error, operation: "Save transcript")
                self.hasUnsavedTranscript = true
            }
        }
    }

    func retrySaveLatest() async {
        guard !isBusy, !isSavingHistory, hasUnsavedTranscript, let latestTranscript else { return }
        saveLatest(latestTranscript)
        await historySaveTask?.value
        if !hasUnsavedTranscript { await retrySavePolishedHistory() }
    }

    private func savePolishedHistory(_ text: BilingualText, requestID: UUID) {
        guard latestTranscript?.id == requestID else { return }
        pendingPolishedHistory = (requestID, text)
        if errorMessage == polishedHistoryError { errorMessage = nil }
        polishedHistoryError = nil
        guard let historyStore else {
            polishedHistoryError = "Polished results are held in this window; local history is unavailable."
            errorMessage = polishedHistoryError
            return
        }
        let previous = historySaveTask
        let generation = UUID()
        historyWriteGeneration = generation
        isSavingHistory = true
        historySaveTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer { if historyWriteGeneration == generation { isSavingHistory = false } }
            guard !hasUnsavedTranscript else {
                polishedHistoryError = "Save the original first; its generated results remain held for retry."
                errorMessage = polishedHistoryError
                return
            }
            do {
                switch try await historyStore.attachPolished(text, to: requestID) {
                case .saved(let records):
                    history = records
                    if latestTranscript?.id == requestID {
                        latestTranscript = records.first { $0.id == requestID }
                    }
                case .missing(let records):
                    history = records
                    postNotice("This history entry was removed or expired. It was not recreated.")
                }
                if historyWriteGeneration == generation {
                    if errorMessage == polishedHistoryError { errorMessage = nil }
                    polishedHistoryError = nil
                    pendingPolishedHistory = nil
                }
            } catch {
                polishedHistoryError = message(for: error, operation: "Save polished history")
                errorMessage = polishedHistoryError
            }
        }
    }

    func retrySavePolishedHistory() async {
        guard !isBusy, !isSavingHistory, !hasUnsavedTranscript, let pendingPolishedHistory else { return }
        savePolishedHistory(pendingPolishedHistory.text, requestID: pendingPolishedHistory.id)
        await historySaveTask?.value
    }

    func copyTranscript(_ record: TranscriptRecord, variant: DictationResultVariant = .original) {
        guard !isBusy else {
            postNotice("Wait for the current operation before copying history.")
            return
        }
        guard let text = record.text(for: variant) else {
            postNotice("That version was not saved for this transcript.")
            return
        }
        do {
            try Self.writeClipboard(text)
            postNotice("Copied explicitly. Paste in the target application yourself.")
        } catch {
            errorMessage = message(for: error, operation: "Copy transcript")
        }
    }

    @discardableResult
    func copyReview() -> Bool {
        guard !isBusy, let review else {
            postNotice(isBusy ? "Wait for the complete transcript before copying." : "There is no transcript to copy.")
            return false
        }
        do {
            try review.copy()
            acknowledgeSiblingReviews(afterExporting: review)
            postNotice("Copied explicitly. Switch to your application and paste with Command + V.")
            return self.review === review && !isBusy && review.isCurrentTextCopied
        } catch {
            errorMessage = message(for: error, operation: "Copy reviewed transcript")
            return false
        }
    }

    func discardReview() {
        guard !isBusy, !isSavingHistory else {
            postNotice("Wait for the current operation before dismissing this result.")
            return
        }
        review = nil
        dictationStartFailure = nil
        cloudText.reset()
        clearInsertionTarget()
        latestTranscript = nil
        hasUnsavedTranscript = false
        pendingPolishedHistory = nil
        polishedHistoryError = nil
        dictationApplication = nil
        postNotice("Current review dismissed. Saved history was not deleted.")
    }

    func prepareToQuit() -> Bool {
        if meeting.isActive || meeting.hasUnsavedText || meeting.isSaving {
            meeting.stop()
            showMeetingWindow()
            postNotice("Wait for Record + Transcribe to finish saving, then quit again.")
            return false
        }
        if hasUnsavedPolishedHistory {
            postNotice("Polished results are not saved. Retry saving, or copy and dismiss them before quitting.")
            showDictationWindow()
            return false
        }
        guard !hasUncopiedReviewEdits else {
            postNotice("Copy your edits or discard them before quitting. History keeps the recognition original.")
            showDictationWindow()
            return false
        }
        return true
    }

    private static func writeClipboard(_ text: String) throws {
        _ = try SystemClipboard.export(text)
    }

    @discardableResult
    func insertReview() async -> Bool {
        guard canInsertReview, let review else {
            postNotice("A supported original editing target and a finished review are required. Copy remains available.")
            return false
        }
        return await insertReviewedText(review)
    }

    func retryCloudText() {
        guard !isBusy, !cloudText.isProcessing, let record = latestTranscript,
              record.kind == .finalized, !hasUncopiedReviewEdits else {
            postNotice("Copy or restore your edits before regenerating the bilingual result.")
            return
        }
        cloudText.process(
            id: record.id, text: record.text,
            preferredLanguage: preferredCloudLanguage,
            vocabularyHints: cloudVocabularyHints(for: record.text),
            onCompleted: { [weak self] result in self?.savePolishedHistory(result, requestID: record.id) }
        )
    }

    private func cloudVocabularyHints(for text: String) -> String {
        cloudText.settings.includesVocabulary
            ? VocabularyContextBudget.cloudHints(from: vocabularyContextEntries, matching: text) : ""
    }

    private func acknowledgeSiblingReviews(afterExporting exported: TranscriptReview) {
        for candidate in [review, cloudText.chineseReview, cloudText.englishReview] {
            guard let candidate, candidate.requestID == exported.requestID, candidate !== exported else { continue }
            candidate.acknowledgeSiblingExport()
        }
    }

    func copyCloudReview(_ review: TranscriptReview) -> Bool {
        guard !isBusy, isCurrentReview(review) else { return false }
        do {
            try review.copy()
            acknowledgeSiblingReviews(afterExporting: review)
            postNotice("Copied explicitly. Paste in your application yourself.")
            return review.isCurrentTextCopied
        } catch {
            errorMessage = message(for: error, operation: "Copy bilingual result")
            return false
        }
    }

    func canInsertCloudReview(_ review: TranscriptReview) -> Bool {
        supportsReviewInsertion && !isTesting && !isBusy && isCurrentReview(review)
            && reviewedInsertion.canRequest(requestID: review.requestID, text: review.text)
    }

    func insertCloudReview(_ review: TranscriptReview) async -> Bool {
        guard canInsertCloudReview(review) else { return false }
        return await insertReviewedText(review)
    }

    private func isCurrentReview(_ review: TranscriptReview) -> Bool {
        guard latestTranscript?.id == review.requestID else { return false }
        return self.review === review || (
            cloudText.requestID == review.requestID
                && (cloudText.chineseReview === review || cloudText.englishReview === review)
        )
    }

    private func insertReviewedText(_ review: TranscriptReview) async -> Bool {
        let text = review.text
        let insertionStarted = ContinuousClock.now
        let issued = await reviewedInsertion.request(
            requestID: review.requestID, text: text, using: editorInsertion,
            reviewIsCurrent: { [weak self, weak review] in
                guard let self, let review else { return false }
                return self.isCurrentReview(review) && review.text.utf8.elementsEqual(text.utf8)
            },
            copy: { [weak review] expected in
                guard let review, review.text.utf8.elementsEqual(expected.utf8) else {
                    throw ReviewedInsertionError.changed
                }
                return try review.copy(using: SystemClipboard.export)
            }
        )
        guard isCurrentReview(review) else { return false }
        if issued {
            let elapsed = insertionStarted.duration(to: .now).components
            DictationPerformance.record(.insertionRequested, requestID: review.requestID,
                                        seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        }
        postNotice(reviewedInsertion.message)
        if !issued {
            editorInsertion.clear()
            showDictationWindow(focus: true)
        }
        if issued && reviewedInsertion.phase == .pasteRequested && review.isCurrentTextCopied {
            acknowledgeSiblingReviews(afterExporting: review)
            return true
        }
        return false
    }

    private func clearInsertionTarget(
        _ message: String = "Start dictation in an enabled application's intended window. Window mode remembers the window, not the caret; keep the document, caret and selection unchanged."
    ) {
        if supportsReviewInsertion { editorInsertion.clear() }
        insertionCandidateName = nil
        reviewedInsertion.reset(message)
    }

    func deleteTranscript(_ record: TranscriptRecord) async {
        guard !isBusy, !isSavingHistory, let historyStore else {
            postNotice("Wait for the current operation before deleting history.")
            return
        }
        isSavingHistory = true
        defer { isSavingHistory = false }
        do {
            history = try await historyStore.delete(id: record.id)
            if latestTranscript?.id == record.id && canReleaseReviewAfterHistoryRemoval {
                latestTranscript = nil
                review = nil
                cloudText.reset()
                clearInsertionTarget()
            }
        } catch {
            errorMessage = message(for: error, operation: "Delete transcript")
        }
    }

    func clearHistory() async {
        guard !isBusy, !isSavingHistory, let historyStore else {
            postNotice("Wait for the current operation before clearing history.")
            return
        }
        isSavingHistory = true
        defer { isSavingHistory = false }
        do {
            try await historyStore.clear()
            history = []
            if canReleaseReviewAfterHistoryRemoval {
                latestTranscript = nil
                review = nil
                cloudText.reset()
                clearInsertionTarget()
            }
        } catch {
            errorMessage = message(for: error, operation: "Clear local history")
        }
    }

    func saveVocabulary(_ entry: VocabularyEntry) async -> Bool {
        guard !isBusy, !isSavingVocabulary, isVocabularyAvailable, let vocabularyStore else {
            errorMessage = "Vocabulary is unavailable or an operation is active. The entry was not saved."
            return false
        }
        isSavingVocabulary = true
        defer { isSavingVocabulary = false }
        do {
            vocabulary = try await vocabularyStore.upsert(entry)
            errorMessage = nil
            return true
        } catch {
            errorMessage = message(for: error, operation: "Save vocabulary")
            return false
        }
    }

    private func refreshResolvedVocabulary() {
        let resolved = vocabularyLibrary.resolvedEntries
        resolvedVocabulary = resolved
        resolvedVocabularyByKey = Dictionary(uniqueKeysWithValues: resolved.map { ($0.canonicalKey, $0) })
        vocabularyContextEntries = VocabularyLibrarySnapshot.prioritizedContextEntries(from: resolved)
        vocabularyContextTerms = vocabularyContextEntries.map(\.term)
    }

    private func applyVocabularyLibrary(_ snapshot: VocabularyLibrarySnapshot) {
        vocabulary = snapshot.personalEntries
        vocabularyPacks = snapshot.packs
    }

    func previewVocabularyPack(_ document: VocabularyPackFile) async throws -> VocabularyPackPreview {
        guard isVocabularyAvailable, let vocabularyStore else { throw VocabularyPackError.unavailable }
        return try await vocabularyStore.previewPack(document)
    }

    func importVocabularyPack(_ preview: VocabularyPackPreview, enabled: Bool) async -> Bool {
        await mutateVocabularyPacks { try await $0.importPack(preview, enabled: enabled) }
    }

    func setVocabularyPackEnabled(id: UUID, enabled: Bool) async -> Bool {
        await mutateVocabularyPacks { try await $0.setPackEnabled(id: id, enabled: enabled) }
    }

    func deleteVocabularyPack(id: UUID) async -> Bool {
        await mutateVocabularyPacks { try await $0.deletePack(id: id) }
    }

    private func mutateVocabularyPacks(
        _ operation: (VocabularyStore) async throws -> VocabularyLibrarySnapshot
    ) async -> Bool {
        guard !isBusy, !isSavingVocabulary, isVocabularyAvailable, let vocabularyStore else {
            errorMessage = VocabularyPackError.unavailable.localizedDescription
            return false
        }
        isSavingVocabulary = true
        defer { isSavingVocabulary = false }
        do {
            applyVocabularyLibrary(try await operation(vocabularyStore))
            errorMessage = nil
            return true
        } catch {
            errorMessage = message(for: error, operation: "Update vocabulary packs")
            return false
        }
    }

    func personalVocabularyDraft(term: String, aliases: [String]) -> VocabularyEntry {
        let key = VocabularyStore.canonicalKey(term)
        if let existing = vocabulary.first(where: { VocabularyStore.canonicalKey($0.term) == key }) {
            return existing
        }
        let enabled = resolvedVocabularyByKey[key]?.isEnabled == true
        return VocabularyEntry(term: term, recognitionAliases: aliases, isEnabled: enabled)
    }

    func packWillProvideDeletedTerm(_ entry: VocabularyEntry) -> Bool {
        let key = VocabularyStore.canonicalKey(entry.term)
        return vocabularyPacks.contains { pack in
            pack.isEnabled && pack.document.entries.contains { VocabularyStore.canonicalKey($0.term) == key }
        }
    }

    func setVocabularyEnabled(_ entry: VocabularyEntry, enabled: Bool) async {
        var updated = entry
        updated.isEnabled = enabled
        _ = await saveVocabulary(updated)
    }

    func deleteVocabulary(_ entry: VocabularyEntry) async {
        guard !isBusy, !isSavingVocabulary, isVocabularyAvailable, let vocabularyStore else {
            postNotice("Vocabulary cannot be changed during the current operation.")
            return
        }
        isSavingVocabulary = true
        defer { isSavingVocabulary = false }
        do {
            vocabulary = try await vocabularyStore.delete(id: entry.id)
        } catch {
            errorMessage = message(for: error, operation: "Delete vocabulary")
        }
    }

    func previewVocabularyImport(terms: [String], enabled: Bool) async throws -> VocabularyImportPreview {
        guard isVocabularyAvailable, let vocabularyStore else {
            throw VocabularyImportUnavailable()
        }
        return try await vocabularyStore.previewImport(terms: terms, enabled: enabled)
    }

    private struct VocabularyImportUnavailable: LocalizedError {
        var errorDescription: String? {
            "Vocabulary storage is unavailable. No import was performed."
        }
    }

    func importVocabulary(terms: [String], enabled: Bool) async -> Bool {
        guard !isBusy, !isSavingVocabulary, isVocabularyAvailable, let vocabularyStore else {
            errorMessage = "Vocabulary is unavailable or an operation is active. Nothing was imported."
            return false
        }
        isSavingVocabulary = true
        defer { isSavingVocabulary = false }
        do {
            let result = try await vocabularyStore.importTerms(terms, enabled: enabled)
            vocabulary = result.entries
            errorMessage = nil
            postNotice("Imported \(result.addedCount) new terms; preserved \(result.existingCount) existing terms.")
            return true
        } catch {
            errorMessage = message(for: error, operation: "Import vocabulary")
            return false
        }
    }

    private func startExpiryTask() {
        guard expiryTask == nil else { return }
        expiryTask = Task { @MainActor [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(60))
                    await self?.expireHistory()
                    await self?.meeting.expireSavedSessions()
                }
            } catch is CancellationError {
                return
            } catch {
                self?.logger.error("History expiration scheduling failed.")
            }
        }
    }

    private func expireHistory() async {
        guard !isBusy, !isSavingHistory, !shuttingDown, let historyStore else { return }
        // Records expire at fixed times and only this instance writes the file, so the
        // loaded list says when a purge can change anything. Skip the disk read until then.
        if isHistoryAvailable {
            guard let due = historyStore.nextExpiration(in: history), due <= Date() else { return }
        }
        isSavingHistory = true
        defer { isSavingHistory = false }
        do {
            let purged = try await historyStore.purge()
            if purged != history { history = purged }
            if let latestTranscript, canReleaseReviewAfterHistoryRemoval,
               !history.contains(where: { $0.id == latestTranscript.id }) {
                self.latestTranscript = nil
                review = nil
                cloudText.reset()
                clearInsertionTarget()
            }
        } catch {
            errorMessage = message(for: error, operation: "Expire local history")
        }
    }

    func dismissError() { errorMessage = nil }

    private func postNotice(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
                self?.notice = nil
            } catch is CancellationError {
                return
            } catch {
                self?.logger.error("Status-message scheduling failed.")
            }
        }
    }

    private func message(for error: Error, operation: String) -> String {
        let reason = (error as? LocalizedError)?.errorDescription
            ?? "\((error as NSError).domain) (\((error as NSError).code))"
        return "\(operation): \(reason)"
    }

    func shutdown() async {
        guard !shuttingDown else { return }
        shuttingDown = true
        cloudText.reset()
        clearInsertionTarget("Blurt is shutting down. No insertion is pending.")
        if let id = session.requestID, session.isBusy {
            _ = session.handle(.cancel(requestID: id, at: timestamp))
        }
        speech.cancelCurrent()
        preparationGeneration = UUID()
        speechSelection.resetAvailability()
        isRefreshingAvailability = false
        preparationTask?.cancel()
        expiryTask?.cancel()
        noticeTask?.cancel()
        dictationWindow.dispose()
        permissionGuide.close()
        hotkeys.values.forEach { $0.disable() }
        shortcutActivity?.disable()
        await historySaveTask?.value
        if isTesting, let dataDirectory {
            do {
                try FileManager.default.removeItem(at: dataDirectory)
            } catch {
                logger.error("Temporary UI-profile cleanup failed.")
            }
        }
    }
}
