import AppKit
import BlurtCore
import BlurtSpeech
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class MeetingModel {
    enum Phase { case idle, preparing, recording, finishing }
    private(set) var phase: Phase = .idle
    private(set) var current: MeetingTranscript?
    private(set) var records: [MeetingTranscript] = []
    private(set) var readySources: Set<MeetingAudioSource> = []
    private(set) var levels: [MeetingAudioSource: Double] = [:]
    private(set) var error: String?
    private(set) var hasUnsavedText = false
    private(set) var vocabularyNotice: String?
    private(set) var isSaving = false
    var selectedID: UUID?
    let recordingSettings: MeetingRecordingSettings
    let optimizationSettings: MeetingOptimizationSettings
    @ObservationIgnored private var store: MeetingTranscriptStore?
    @ObservationIgnored private var recordingFiles: MeetingRecordingFiles?
    @ObservationIgnored private var archive: MeetingAudioArchive?
    private var recordingNeedsRetry = false
    @ObservationIgnored private let capture = MeetingCaptureService()
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var finalization: Task<Void, Never>?
    @ObservationIgnored private var checkpointTask: Task<Void, Never>?
    @ObservationIgnored private var lastSavedAt: ContinuousClock.Instant?
    @ObservationIgnored private var pendingSaveError: (any Error)?
    @ObservationIgnored private var stopRequested = false

    init(defaults: UserDefaults? = nil) {
        recordingSettings = MeetingRecordingSettings(defaults: defaults)
        optimizationSettings = MeetingOptimizationSettings(defaults: defaults)
    }

    var isActive: Bool { phase != .idle }
    var selected: MeetingTranscript? {
        if current?.id == selectedID { return current }
        return records.first { $0.id == selectedID }
    }
    var status: String {
        switch phase {
        case .idle: current?.state == .interrupted ? "Transcription interrupted" : "Ready"
        case .preparing: readySources.isEmpty ? "Preparing local transcription" : "Waiting for both audio sources"
        case .recording: "Recording system audio + microphone"
        case .finishing: current?.recording == nil ? "Finishing captured text" : "Saving text and recording"
        }
    }

    func rejectStart(_ reason: String) { error = reason }

    func expireSavedSessions() async {
        guard !isActive, !isSaving, !hasUnsavedText, let store else { return }
        // Each session's expiry is fixed when it is created; read the file only once one is due.
        guard let due = MeetingTranscript.nextExpiration(in: records), due <= Date() else { return }
        do {
            let retained = try await store.load()
            guard !isActive, !isSaving, !hasUnsavedText else { return }
            if retained != records { records = retained }
            if let current, !records.contains(where: { $0.id == current.id }) { self.current = nil }
            if let selectedID, !records.contains(where: { $0.id == selectedID }) { self.selectedID = records.first?.id }
        } catch { self.error = "Expire meeting transcripts: \(error.localizedDescription)" }
    }

    func configure(directory: URL) async {
        guard store == nil, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let candidate = MeetingTranscriptStore(fileURL: directory.appendingPathComponent("meetings.json"))
        do {
            records = try await candidate.load(recoverInterrupted: true)
            store = candidate
            recordingFiles = MeetingRecordingFiles(dataDirectory: directory)
            for record in records where record.recording?.isFinalized == false {
                do {
                    let (recovered, issue) = try await recoverRecording(record)
                    records = try await candidate.save(recovered)
                    if let issue { self.error = issue }
                } catch {
                    self.error = "Recover meeting recording: \(error.localizedDescription). Select the session to retry."
                }
            }
            selectedID = records.first?.id
        } catch { self.error = "Open meeting transcripts: \(error.localizedDescription)" }
    }

    func start(
        modelIdentifier: String, locale: String, vocabularyNotice: String? = nil,
        prepare: @escaping @MainActor () async throws -> Void,
        transcribe: @escaping MeetingCaptureService.Transcribe
    ) {
        guard !isActive, !hasUnsavedText, !isSaving else {
            error = "Finish the current session and save its text before starting another."
            return
        }
        guard store != nil else {
            error = "Local transcript storage is unavailable. Restart Blurt after resolving the storage error."
            return
        }
        guard recordingSettings.isAvailable else {
            error = "Resolve the recording settings error in Privacy before starting."
            return
        }
        guard optimizationSettings.isAvailable else {
            error = "Resolve the transcription optimization settings error in Privacy before starting."
            return
        }
        current = MeetingTranscript(modelIdentifier: modelIdentifier, localeIdentifier: locale)
        current?.processing = MeetingTranscriptProcessing(
            cleansRepeatedFillers: optimizationSettings.preferences.removesRepeatedFillers
        )
        if recordingSettings.preferences.savesAudio {
            current?.recording = MeetingRecording(retentionDays: recordingSettings.preferences.retentionDays)
        }
        selectedID = current?.id
        error = nil
        self.vocabularyNotice = vocabularyNotice
        readySources = []
        levels = [:]
        stopRequested = false
        recordingNeedsRetry = false
        checkpointTask?.cancel()
        checkpointTask = nil
        lastSavedAt = nil
        pendingSaveError = nil
        phase = .preparing
        preparation = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await saveCurrent()
                try await prepare()
                try Task.checkCancellation()
                guard !stopRequested else { throw CancellationError() }
                if let current, current.recording != nil {
                    guard let recordingFiles else { throw CocoaError(.fileNoSuchFile) }
                    let candidate = MeetingAudioArchive(files: recordingFiles, sessionID: current.id)
                    try await candidate.prepare()
                    archive = candidate
                    try Task.checkCancellation()
                    guard !stopRequested else { throw CancellationError() }
                }
                try capture.start(
                    archive: archive,
                    processTranscript: current?.processing != nil,
                    transcribe: transcribe,
                    onEvent: { [weak self] in self?.receive($0) },
                    onSegment: { [weak self] segment in
                        guard let self, self.current != nil else { throw CancellationError() }
                        self.current?.segments.append(segment)
                        self.hasUnsavedText = true
                        try await self.checkpointCurrent()
                    },
                    onDuplicates: { [weak self] duplicates in
                        guard let self, self.current?.processing != nil else { throw CancellationError() }
                        self.current?.processing?.duplicates.append(contentsOf: duplicates)
                        self.hasUnsavedText = true
                        try await self.checkpointCurrent()
                    }
                )
            } catch is CancellationError {
                await finish(issue: "Stopped before both audio sources were ready.")
            } catch {
                await finish(issue: error.localizedDescription)
            }
        }
    }

    func stop() {
        guard isActive else { return }
        stopRequested = true
        phase = .finishing
        if capture.isBusy { capture.stop() }
        else { preparation?.cancel() }
    }

    private func receive(_ event: MeetingCaptureEvent) {
        switch event {
        case .sourceReady(let source):
            readySources.insert(source)
            if !stopRequested && readySources.count == MeetingAudioSource.allCases.count { phase = .recording }
        case .level(let source, let level):
            levels[source] = level ?? 0
        case .stopping(let issue):
            stopRequested = true
            phase = .finishing
            levels = [:]
            if let issue { error = issue }
        case .finished(let issue):
            phase = .finishing
            finalization = Task { @MainActor [weak self] in await self?.finish(issue: issue) }
        }
    }

    private func finish(issue: String?) async {
        checkpointTask?.cancel()
        checkpointTask = nil
        pendingSaveError = nil
        current?.endedAt = Date()
        current?.state = issue == nil ? .completed : .interrupted
        current?.issue = issue
        if let issue { error = issue }
        hasUnsavedText = true
        do { try await finalizeRecording() }
        catch {
            recordingNeedsRetry = true
            current?.state = .interrupted
            let detail = "Save recording: \(error.localizedDescription). Staged audio is preserved; retry saving."
            current?.issue = [issue, detail].compactMap { $0 }.joined(separator: " ")
            if let archive {
                do { current?.recording?.tracks = try await archive.availableTracks() }
                catch { current?.issue = "\(current?.issue ?? detail) Read available audio: \(error.localizedDescription)" }
            }
            self.error = current?.issue
        }
        do { try await saveCurrent() }
        catch { self.error = "Save meeting session: \(error.localizedDescription). Keep this window and retry saving." }
        levels = [:]
        phase = .idle
    }

    private func checkpointCurrent() async throws {
        if let failure = pendingSaveError {
            pendingSaveError = nil
            throw failure
        }
        let interval = Duration.milliseconds(1500)
        if let last = lastSavedAt {
            let elapsed = ContinuousClock.now - last
            if elapsed < interval {
                if checkpointTask == nil {
                    let remaining = interval - elapsed
                    checkpointTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: remaining)
                        guard !Task.isCancelled, let self else { return }
                        self.checkpointTask = nil
                        guard self.hasUnsavedText, self.phase == .recording else { return }
                        do {
                            try await self.saveCurrent()
                        } catch {
                            self.pendingSaveError = error
                            self.error = "Save meeting checkpoint: \(error.localizedDescription)"
                            self.stop()
                        }
                    }
                }
                return
            }
        }
        checkpointTask?.cancel()
        checkpointTask = nil
        try await saveCurrent()
    }

    private func saveCurrent() async throws {
        guard let store, let current else { throw CocoaError(.fileNoSuchFile) }
        isSaving = true
        defer { isSaving = false }
        do {
            records = try await store.save(current)
            lastSavedAt = ContinuousClock.now
            hasUnsavedText = recordingNeedsRetry
        } catch {
            hasUnsavedText = true
            throw error
        }
    }

    func retrySave() async {
        guard !isActive, !isSaving, hasUnsavedText else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await finalizeRecording()
            try await saveCurrent()
            error = current?.issue
        } catch { self.error = "Save meeting session: \(error.localizedDescription)" }
    }

    private func finalizeRecording() async throws {
        guard current?.recording != nil else { return }
        if let archive {
            current?.recording?.tracks = try await archive.finish()
        }
        current?.recording?.isFinalized = true
        archive = nil
        recordingNeedsRetry = false
    }

    private func recoverRecording(_ record: MeetingTranscript) async throws -> (MeetingTranscript, String?) {
        guard let recordingFiles else { throw CocoaError(.fileNoSuchFile) }
        let candidate = MeetingAudioArchive(files: recordingFiles, sessionID: record.id)
        var recovered = record
        do {
            recovered.recording?.tracks = try await candidate.finish()
            recovered.recording?.isFinalized = true
            return (recovered, nil)
        } catch {
            let issue = "Recover meeting recording: \(error.localizedDescription). Available tracks can be exported; retry to recover the remaining audio."
            recovered.recording?.tracks = try await candidate.availableTracks()
            return (recovered, issue)
        }
    }

    func retryRecordingRecovery() async {
        guard !isActive, !isSaving, !hasUnsavedText, let selected, let store,
              selected.recording?.isFinalized == false else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let (recovered, issue) = try await recoverRecording(selected)
            records = try await store.save(recovered)
            if current?.id == recovered.id { current = recovered }
            error = issue ?? recovered.issue
        } catch { self.error = "Recover meeting recording: \(error.localizedDescription)" }
    }

    func exportRecording(_ source: MeetingAudioSource) {
        guard !isActive, !isSaving, let selected, let recordingFiles,
              selected.recording?.tracks.contains(where: { $0.source == source }) == true else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        let date = selected.createdAt.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = "Blurt-\(date)-\(source.rawValue)\(selected.state == .completed ? "" : "-partial").m4a"
        panel.message = "This exports the \(source.title) track. Exports are outside Blurt's retention policy."
        isSaving = true
        panel.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else { self.isSaving = false; return }
            Task { @MainActor in
                defer { self.isSaving = false }
                let access = destination.startAccessingSecurityScopedResource()
                defer { if access { destination.stopAccessingSecurityScopedResource() } }
                do {
                    let original = try recordingFiles.url(sessionID: selected.id, filename: "\(source.rawValue).m4a")
                    try await Task.detached(priority: .userInitiated) {
                        try MeetingRecordingExporter.copy(from: original, to: destination)
                    }.value
                } catch { self.error = "Export recording: \(error.localizedDescription)" }
            }
        }
    }

    func copySelected(includeOriginals: Bool = false) {
        guard let selected, !selected.segments.isEmpty else { return }
        do { _ = try SystemClipboard.export(selected.plainText(includeOriginals: includeOriginals)) }
        catch { self.error = "Copy meeting transcript: \(error.localizedDescription)" }
    }
}
