//
//  BlurtApp.swift
//  Blurt
//
//  Created by Zheng Yuxin on 2026/9/8.
//

import SwiftUI
import AppKit
import BlurtCore
import OSLog

@main
struct BlurtApp: App {
#if BLURT_TEAMS_PROBE
    var body: some Scene {
        Window("Blurt Teams Probe", id: "teams-probe") {
            TeamsCapabilityProbeView()
        }
        .defaultSize(width: 800, height: 600)
    }
#else
    @NSApplicationDelegateAdaptor(BlurtApplicationDelegate.self) private var delegate
    private var model: BlurtModel { delegate.model }
    private var navigation: MainWindowNavigation { delegate.navigation }

    var body: some Scene {
        Window(BlurtRuntimeProfile.name, id: "main") {
            ContentView(model: model, navigation: navigation)
        }
        .defaultSize(width: 1000, height: 720)
        .defaultLaunchBehavior(model.showsInitialWindow ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .appSettings) {
                OpenBlurtSettingsButton(navigation: navigation)
                    .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra(
            "Blurt",
            image: model.isRecording || model.meeting.isActive ? "MenuBarRecording" : "MenuBarIdle"
        ) {
            BlurtMenu(model: model, navigation: navigation)
        }
    }
#endif
}

private struct BlurtMenu: View {
    @Bindable var model: BlurtModel
    let navigation: MainWindowNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.statusTitle)
        Text(model.selectedModelName)
            .font(.caption)
        DictationShortcutSummary(shortcutName: model.shortcutName, isEnabled: model.globalShortcutEnabled)
            .font(.caption)
        Divider()
        Button("Open Blurt") {
            navigation.showDictate { openWindow(id: "main") }
        }
        Button("Open dictation window") {
            model.showDictationWindow()
        }
        if BlurtRuntimeProfile.supportsMeetingTranscription {
            Divider()
            if model.meeting.isActive {
                MeetingMenuStatus(status: model.meeting.status, startedAt: model.meeting.current?.createdAt)
                Button("Stop Transcription") { model.meeting.stop() }
                    .disabled(model.meeting.phase == .finishing)
            } else {
                Button("Record + Transcribe") { model.startMeeting() }
                    .disabled(model.isBusy || model.isPreparingModels)
            }
            Button("Open transcription sessions") { model.showMeetingWindow() }
        }
        Divider()
        if model.canCancelDictation {
            Button(model.isInserting ? "Cancel insertion" : "Cancel dictation") { model.cancelDictation() }
        }
        if model.review != nil {
            if model.supportsReviewInsertion {
                Button("Insert reviewed text") { Task { await model.insertReview() } }
                    .disabled(!model.canInsertReview)
            }
            Button("Copy reviewed text") {
                model.copyReview()
            }
            .disabled(!model.canCopyReview)
        }
        OpenBlurtSettingsButton(navigation: navigation)
        Divider()
        Text(model.supportsReviewInsertion ? "Review, then explicitly Insert or Copy" : "Review, copy, then paste manually")
        Button("Quit Blurt") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

struct MeetingMenuStatus: View {
    let status: String
    let startedAt: Date?

    var body: some View {
        Text(status)
        if let startedAt {
            // Ticking Date text recursively invalidates NSHostingMenu on the current macOS.
            Text("Started at \(startedAt.formatted(date: .omitted, time: .shortened))")
        }
    }
}

@MainActor
final class BlurtApplicationDelegate: NSObject, NSApplicationDelegate {
    let model: BlurtModel
    let navigation: MainWindowNavigation
    private var initializationTask: Task<Void, Never>?
    private var terminationRequested = false
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "ApplicationLifecycle")

    override convenience init() {
        self.init(presentation: ApplicationWindowPresentation())
    }

    init(presentation: ApplicationWindowPresentation, meetingWindow: MeetingWindowController? = nil) {
        navigation = MainWindowNavigation(presentation: presentation)
        model = BlurtModel(meetingWindow: meetingWindow ?? MeetingWindowController(presentation: presentation))
        super.init()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        !model.reopenMeetingWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard initializationTask == nil else { return }
        initializationTask = Task {
            await model.initialize()
            if !Task.isCancelled { logger.notice("Background application initialization finished.") }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationRequested else { return .terminateLater }
        guard model.prepareToQuit() else { return .terminateCancel }
        terminationRequested = true
        initializationTask?.cancel()
        Task {
            await initializationTask?.value
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
