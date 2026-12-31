import AppKit
import BlurtCore
import Combine
import OSLog
import SwiftUI

@MainActor
final class DictationWindowController: NSObject, NSWindowDelegate {
    typealias EscapeMonitorInstaller = @MainActor (
        @escaping @MainActor @Sendable (ShortcutInputEvent) -> Void
    ) throws -> (@MainActor () -> Void)
    typealias ApplicationMonitorInstaller = @MainActor (
        @escaping @MainActor @Sendable (Int32, Bool) -> Void
    ) -> (@MainActor () -> Void)

    private var panel: NSPanel?
    private weak var model: BlurtModel?
    private let makePanel: @MainActor () -> NSPanel
    private let hasKeyboardFocus: @MainActor () -> Bool
    private let installEscapeMonitor: EscapeMonitorInstaller
    private let frontmostProcessID: @MainActor () -> Int32?
    private let installApplicationMonitor: ApplicationMonitorInstaller?
    private var stopApplicationMonitor: (@MainActor () -> Void)?
    private var applicationGeneration = UUID()
    private var previousApplication: Int32?
    private var stopEscapeMonitor: (@MainActor () -> Void)?
    private var escapeGeneration = UUID()
    private var onEscapeUnavailable: (@MainActor (String) -> Void)?
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "DictationWindow")
    var isVisible: Bool { panel?.isVisible == true }

    init(
        makePanel: @escaping @MainActor () -> NSPanel = {
            DictationPanel(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
        },
        hasKeyboardFocus: @escaping @MainActor () -> Bool = { NSApp.isActive || NSApp.keyWindow != nil },
        installEscapeMonitor: @escaping EscapeMonitorInstaller = { handler in
            let tap = try InputEventTap(receivesKeyDown: true, handler: handler)
            return { tap.disable() }
        },
        frontmostProcessID: @escaping @MainActor () -> Int32? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        installApplicationMonitor: ApplicationMonitorInstaller? = nil
    ) {
        self.makePanel = makePanel
        self.hasKeyboardFocus = hasKeyboardFocus
        self.installEscapeMonitor = installEscapeMonitor
        self.frontmostProcessID = frontmostProcessID
        self.installApplicationMonitor = installApplicationMonitor
        super.init()
    }

    func show(model: BlurtModel, focus: Bool, onEscapeUnavailable: @escaping @MainActor (String) -> Void) {
        self.model = model
        self.onEscapeUnavailable = onEscapeUnavailable
        model.invalidateQuickInsertGesture()
        let previousFrame = panel?.frame
        if panel == nil {
            let window = makePanel()
            window.title = "\(BlurtRuntimeProfile.name) Dictation"
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.backgroundColor = BlurtStyle.canvasColor
            window.isFloatingPanel = true
            window.becomesKeyOnlyIfNeeded = true
            window.hidesOnDeactivate = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.delegate = self
            let content = NSHostingView(rootView: DictationWindowContent(
                model: model, close: { [weak self] in self?.panel?.performClose(nil) }
            ))
            // The panel owns its viewport; content changes must not resize its window.
            content.sizingOptions = []
            content.autoresizingMask = [.width, .height]
            let viewport = NSView(frame: NSRect(origin: .zero, size: window.contentLayoutRect.size))
            content.frame = viewport.bounds
            viewport.addSubview(content)
            window.contentView = viewport
            window.contentMinSize = window.contentRect(forFrameRect: NSRect(
                origin: .zero, size: NSSize(width: 500, height: 320)
            )).size
            panel = window
        }
        positionPanel(preference: model.dictationPlacement, previousFrame: previousFrame)
        if focus { panel?.makeKeyAndOrderFront(nil) }
        else { panel?.orderFrontRegardless() }
        startEscapeMonitoring()
        startApplicationMonitoring()
    }

    private static func observeApplications(
        _ handler: @escaping @MainActor @Sendable (Int32, Bool) -> Void
    ) -> @MainActor () -> Void {
        let subscription = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                let ordinary = app.activationPolicy == .regular
                Task { @MainActor in handler(pid, ordinary) }
            }
        return { subscription.cancel() }
    }

    private func startApplicationMonitoring() {
        stopApplicationMonitoring()
        guard isVisible, let model, !model.isTesting || installApplicationMonitor != nil else { return }
        previousApplication = frontmostProcessID()
        let generation = applicationGeneration
        let install = installApplicationMonitor ?? Self.observeApplications
        stopApplicationMonitor = install { [weak self] pid, ordinary in
            guard let self, self.applicationGeneration == generation, self.isVisible,
                  pid > 0, self.frontmostProcessID() == pid else { return }
            let isBlurt = pid == ProcessInfo.processInfo.processIdentifier
            guard ordinary || isBlurt else { return }
            let previous = self.previousApplication
            self.previousApplication = pid
            guard previous != pid, !isBlurt, let model = self.model,
                  !model.keepsDictationWindowOpenOnAppSwitch else { return }
            self.closeIfVisible()
        }
    }

    private func stopApplicationMonitoring() {
        applicationGeneration = UUID()
        previousApplication = nil
        let stop = stopApplicationMonitor
        stopApplicationMonitor = nil
        stop?()
    }

    private func startEscapeMonitoring() {
        stopEscapeMonitoring()
        guard panel?.isVisible == true else { return }
        let generation = escapeGeneration
        let shownAt = ProcessInfo.processInfo.systemUptime
        do {
            stopEscapeMonitor = try installEscapeMonitor { [weak self] event in
                guard let self, self.escapeGeneration == generation else { return }
                if event.stopsMonitoring {
                    self.stopEscapeMonitoring()
                    self.reportEscapeFailure("Input monitoring stopped: \(event.kind)")
                    return
                }
                guard event.kind == .keyDown, event.keyCode == 53,
                      DictationShortcut.Modifiers(eventFlags: event.flags).isEmpty,
                      event.timestamp.isFinite, event.timestamp >= shownAt,
                      let panel = self.panel, panel.isVisible, !panel.isKeyWindow,
                      !self.hasKeyboardFocus() else { return }
                self.closeIfVisible()
            }
        } catch {
            reportEscapeFailure("Input monitoring could not start: \(error)")
        }
    }

    private func stopEscapeMonitoring() {
        escapeGeneration = UUID()
        let stop = stopEscapeMonitor
        stopEscapeMonitor = nil
        stop?()
    }

    private func reportEscapeFailure(_ reason: String) {
        logger.error("Background Escape unavailable. \(reason, privacy: .public)")
        onEscapeUnavailable?("Esc outside Blurt is unavailable. Click the dictation window before pressing Esc, or use its close button.")
    }

    private func positionPanel(
        preference: DictationPlacementPreference, previousFrame: CGRect?
    ) {
        guard let panel else { return }
        let screens = NSScreen.screens.map {
            DictationScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        let windows: [DictationWindowGeometry]
        if preference == .pointerWindow, let primary {
            if let geometry = WindowGeometryReader.read(mainDisplayTop: primary.frame.maxY) {
                windows = geometry
            } else {
                logger.notice("Window geometry unavailable; using the pointer display.")
                windows = []
            }
        } else {
            windows = []
        }
        let excluded = UInt32(exactly: panel.windowNumber).map { Set([$0]) } ?? []
        guard let placement = DictationWindowPlacement.resolve(
            pointer: NSEvent.mouseLocation, screens: screens, windows: windows,
            panelSize: panel.frame.size, previousFrame: previousFrame,
            preference: preference, excludedWindowIDs: excluded
        ) else {
            logger.notice("No valid display geometry is available for dictation-window placement.")
            return
        }
        panel.contentMinSize = panel.contentRect(forFrameRect: NSRect(
            origin: .zero,
            size: NSSize(width: min(500, placement.frame.width), height: min(320, placement.frame.height))
        )).size
        panel.setFrame(placement.frame, display: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        stopApplicationMonitoring()
        stopEscapeMonitoring()
        model?.invalidateQuickInsertGesture()
        if model?.canCancelDictation == true { model?.cancelDictation() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        stopApplicationMonitoring()
        stopEscapeMonitoring()
    }

    func hideForInsertion() {
        stopApplicationMonitoring()
        stopEscapeMonitoring()
        model?.invalidateQuickInsertGesture()
        panel?.orderOut(nil)
    }

    @discardableResult
    func closeIfVisible() -> Bool {
        guard let panel, panel.isVisible else { return false }
        panel.performClose(nil)
        return true
    }

    func dispose() {
        stopApplicationMonitoring()
        stopEscapeMonitoring()
        onEscapeUnavailable = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        model = nil
    }
}

final class DictationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.isPlainEscape(event) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if Self.isPlainEscape(event) {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    private static func isPlainEscape(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.keyCode == 53
            && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    }
}

struct DictationWindowContent: View {
    @Bindable var model: BlurtModel
    let close: @MainActor @Sendable () -> Void

    var body: some View {
        presentation
            .background(BlurtStyle.canvas)
            .buttonStyle(BlurtButtonStyle())
    }

    @ViewBuilder private var presentation: some View {
        if let failure = model.dictationStartFailure {
            VStack(alignment: .leading, spacing: 12) {
                Label("Recording did not start", systemImage: "mic.slash")
                    .font(.headline)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("dictationWindowStatus")
                Text(failure).textSelection(.enabled)
                Text("Release the shortcut and hold it again after resolving this.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.review != nil {
                    HStack(spacing: 10) {
                        Button("View previous result") { model.showDictationWindow() }
                            .accessibilityIdentifier("viewPreviousDictationResult")
                        Button("Discard previous result", role: .destructive) {
                            model.discardReview()
                            if model.review == nil { close() }
                        }
                        .disabled(model.isBusy || model.isSavingHistory)
                        .accessibilityIdentifier("discardPreviousDictationResult")
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            DictationTargetHeader(model: model)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.review == nil || model.isBusy {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                statusHeading.fixedSize()
                                Spacer(minLength: 0)
                                recordingHint.fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                statusHeading
                                recordingHint
                            }
                        }
                    }

                    RecordingStartupLatencyView(
                        timing: model.startupTiming, isStarting: model.isStartingRecording,
                        unavailable: model.startupTimingUnavailable
                    )
                    if model.isRecording {
                        RecordingWaveformSection(model: model, showsTimeAxis: false)
                            .frame(height: 48)
                    }
                    if let error = model.errorMessage {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                        Button("Dismiss error") { model.dismissError() }
                    }
                    if let notice = model.vocabularyContextNotice {
                        Text(notice).font(.caption).foregroundStyle(.orange)
                    }
                    if model.review == nil, let notice = model.notice,
                       notice != model.errorMessage,
                       notice != DictationTargetPresentation(model: model).warning {
                        Text(notice).font(.callout).foregroundStyle(.secondary)
                    }

                    if model.isShowingLiveDraft {
                        LiveTranscriptPreview(model: model, compact: true)
                    } else if model.review != nil {
                        TranscriptReviewCard(
                            model: model, copyTitle: "Copy and close", showsInsertionStatus: false,
                            onCopied: { close() }, onInserted: { close() }, onDismissed: { close() }
                        )
                    } else if !model.isBusy, model.errorMessage == nil {
                        if !model.microphoneAuthorized {
                            Text("Allow microphone access in Permissions & Privacy.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !model.modelsReady {
                            Text("Prepare a model in Speech & Models.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.canCancelDictation {
                        HStack {
                            Button("Cancel dictation", role: .destructive) { model.cancelDictation() }
                            Spacer()
                        }
                    }

                }
                .padding(12)
            }
        }
    }

    private var hasIdleError: Bool { model.errorMessage != nil && !model.isBusy }

    private var statusHeading: some View {
        HStack(spacing: 6) {
            Image(systemName: hasIdleError ? "exclamationmark.triangle"
                  : model.isRecording ? "mic.fill" : "waveform")
                .font(.title3)
                .foregroundStyle(hasIdleError ? Color.orange
                                 : model.isRecording ? Color.red : Color.accentColor)
            Text(hasIdleError ? "Needs attention" : model.statusTitle)
                .font(.headline)
                .accessibilityIdentifier("dictationWindowStatus")
            SettingsInfoButton(
                title: "Dictation details",
                message: "Model: \(model.selectedModelName)\n\n\(model.shortcutInstruction)\n\n\(model.statusDetail)"
            )
            if model.isBusy && !model.isRecording { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder private var recordingHint: some View {
        if model.isStartingRecording {
            Text(model.recordingUsesToggle ? "Wait for Recording before speaking." : "Keep holding until Recording.")
                .font(.caption).foregroundStyle(.secondary)
        } else if model.isRecording {
            Text(model.recordingUsesToggle ? "Press \(model.recordingShortcutName) to finish." : "Release to finish.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
