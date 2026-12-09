import AppKit
import BlurtCore
import BlurtSpeech
import Carbon
import Darwin
import Foundation
import SwiftUI
import Synchronization
import Vision
@testable import Blurt
@testable import BlurtQwen

private struct PendingCloudTextTransport: CloudTextTransport {
    func send(_ request: URLRequest) async throws -> Data { throw CloudTextError.response }

    func stream(_ request: URLRequest, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await Task.sleep(for: .seconds(60))
        throw CloudTextError.response
    }
}

private actor ModelCatalogTransportFixture: CloudTextTransport {
    private(set) var requests: [URLRequest] = []

    func send(_ request: URLRequest) async throws -> Data {
        requests.append(request)
        return Data(#"{"object":"list","data":[{"id":"gpt-5.4-mini"},{"id":"gpt-chat-latest"}]}"#.utf8)
    }
}

private actor DeferredCloudTextTransport: CloudTextTransport {
    private var requested = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private(set) var requests = 0

    func send(_ request: URLRequest) async throws -> Data { throw CloudTextError.response }
    func stream(_ request: URLRequest, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        requests += 1
        requested = true
        startWaiter?.resume()
        startWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
        let text = #"{"chinese":"保留三十秒。","english":"Keep thirty seconds."}"#
        await onDelta(text)
        return text
    }
    func waitUntilRequested() async {
        if !requested { await withCheckedContinuation { startWaiter = $0 } }
    }
    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private final class BlockingCredentialFixture: Sendable {
    private struct State: Sendable {
        var value: String?
        var fails: Bool
        var calls = 0
        var ranOnMain = false
        var released = false
    }

    private let state: Mutex<State>
    private let gate = DispatchGroup()

    init(value: String? = "synthetic-fixture-key", fails: Bool = false) {
        state = Mutex(State(value: value, fails: fails))
        gate.enter()
    }

    var calls: Int { state.withLock { $0.calls } }
    var ranOnMain: Bool { state.withLock { $0.ranOnMain } }

    func read(_ provider: CloudTextProvider) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let snapshot = state.withLock { state in
                    state.calls += 1
                    state.ranOnMain = state.ranOnMain || Thread.isMainThread
                    return (state.value, state.fails)
                }
                gate.wait()
                if snapshot.1 { continuation.resume(throwing: CloudTextError.connection) }
                else { continuation.resume(returning: snapshot.0) }
            }
        }
    }

    func save(_ value: String, provider: CloudTextProvider) {
        state.withLock { $0.value = value; $0.fails = false }
    }

    func release() {
        let release = state.withLock {
            guard !$0.released else { return false }
            $0.released = true
            return true
        }
        if release { gate.leave() }
    }
}

private actor CountingCloudTextTransport: CloudTextTransport {
    private(set) var requests = 0
    private(set) var preferredChinese = false

    func send(_ request: URLRequest) async throws -> Data {
        requests += 1
        throw CloudTextError.response
    }

    func stream(_ request: URLRequest, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        requests += 1
        if let data = request.httpBody,
           let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let messages = body["messages"] as? [[String: String]] {
            preferredChinese = messages.contains {
                $0["content"]?.contains("Write the \"chinese\" field first") == true
            }
        }
        let content = #"{"chinese":"合成测试。","english":"Synthetic fixture."}"#
        await onDelta(content)
        return content
    }
}

private final class InputLoopThreadFixture: Sendable {
    private struct State: Sendable {
        var thread: ObjectIdentifier?
        var calls = 0
        var valid = true
    }

    private let state = Mutex(State())
    func record() {
        let current = ObjectIdentifier(Thread.current)
        state.withLock {
            $0.valid = $0.valid && !Thread.isMainThread && ($0.thread == nil || $0.thread == current)
            $0.thread = current
            $0.calls += 1
        }
    }
    var usedOneBackgroundThread: Bool { state.withLock { $0.valid && $0.calls == 2 } }
}

@main
@MainActor
struct SettingsLayoutProbe {
    private struct LayoutCase {
        let content: AnyView
        let size: CGSize
        let requiredLabels: [String]
        var dark = false
        var forbiddenLabels: [String] = []
    }

    private enum Failure: Error, CustomStringConvertible {
        case assertion(String)

        var description: String {
            switch self {
            case .assertion(let message): message
            }
        }
    }

    static func main() {
        do {
            try require(
                Bundle.main.bundleIdentifier == "sea5star.Blurt.SettingsLayoutTests",
                "The isolated probe identity is required."
            )
            if CommandLine.arguments.contains("--preferences") {
                try checkPreferences()
                return
            }
            try require(
                ProcessInfo.processInfo.environment["BLURT_TESTING"] == "1",
                "The isolated test profile is required."
            )
            if CommandLine.arguments.contains("--geometry") {
                try checkGeometry()
                return
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            if CommandLine.arguments.contains("--meeting-unclean-writer") {
                let arguments = CommandLine.arguments
                guard arguments.count == 4, let id = UUID(uuidString: arguments[3]) else {
                    throw Failure.assertion("The unclean writer requires its isolated directory and session ID.")
                }
                var failure: Error?
                Task {
                    do {
                        let archive = MeetingAudioArchive(
                            files: MeetingRecordingFiles(dataDirectory: URL(fileURLWithPath: arguments[2])),
                            sessionID: id
                        )
                        try await archive.prepare()
                        try await archive.append([Float](repeating: 0.1, count: 16_000), source: .system, at: 0.2)
                        _exit(0)
                    } catch { failure = error }
                }
                try waitFor(timeout: 10) { failure != nil }
                if let failure { throw failure }
                throw Failure.assertion("The unclean writer did not terminate.")
            }
            if CommandLine.arguments.contains("--meeting-dock") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkMeetingDock(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 10) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--background-startup") {
                try checkBackgroundStartup()
                return
            }
            if CommandLine.arguments.contains("--model-discovery") {
                var result: Result<Void, Error>?
                Task {
                    do {
                        try await checkModelDiscovery()
                        result = .success(())
                    } catch { result = .failure(error) }
                }
                try waitFor(timeout: 5) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--vocabulary-context-budget") {
                var result: Result<Void, Error>?
                Task {
                    do {
                        try await checkVocabularyContextBudget()
                        result = .success(())
                    } catch { result = .failure(error) }
                }
                try waitFor(timeout: 5) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--vocabulary-packs") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkVocabularyPacks(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 10) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--vocabulary-selection") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkVocabularySelection(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 15) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--history-generated") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkGeneratedHistory(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 10) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--dictation-window-size") {
                var result: Result<Void, Error>?
                Task {
                    do {
                        try await checkDictationWindowSize()
                        result = .success(())
                    } catch { result = .failure(error) }
                }
                try waitFor(timeout: 10) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--permission-guide") {
                try checkPermissionGuide()
                return
            }
            if CommandLine.arguments.contains("--shortcuts") {
                try checkShortcutRegistration()
                return
            }
            if CommandLine.arguments.contains("--dictation-close") {
                try checkDictationClose()
                try checkBackgroundDictationEscape()
                return
            }
            if CommandLine.arguments.contains("--application-switch") {
                try checkApplicationSwitchClosing()
                return
            }
            if CommandLine.arguments.contains("--dictation-targets") {
                var result: Result<Void, Error>?
                Task { @MainActor in
                    do {
                        try await checkDictationTargets()
                        result = .success(())
                    } catch {
                        result = .failure(error)
                    }
                }
                try waitFor(timeout: 5) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--waveforms") {
                try checkWaveformRendering()
                return
            }
            if CommandLine.arguments.contains("--waveform-motion") {
                try checkWaveformMotion()
                return
            }
            if CommandLine.arguments.contains("--settings-presentation") {
                try checkSettingsPresentation()
                return
            }
            if CommandLine.arguments.contains("--startup-timing") {
                try checkStartupTiming()
                return
            }
            if CommandLine.arguments.contains("--meeting-session") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkMeetingSession(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 10) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--meeting-scroll") {
                try checkMeetingScroll()
                return
            }
            if CommandLine.arguments.contains("--continuous-speech-guard") {
                var result: Result<Void, Error>?
                Task {
                    do { try await checkContinuousSpeechGuard(); result = .success(()) }
                    catch { result = .failure(error) }
                }
                try waitFor(timeout: 20) { result != nil }
                try result?.get()
                return
            }
            if CommandLine.arguments.contains("--meeting-menu") {
                let menu = NSHostingMenu(rootView: MeetingMenuStatus(
                    status: "Recording system audio + microphone", startedAt: Date()
                ))
                for _ in 0..<10 {
                    menu.update()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                }
                try require(menu.items.contains { $0.title.hasPrefix("Started at") },
                            "The native recording menu must expose static start time without a ticking Date view.")
                report("Native recording menu: repeated time/state updates do not recurse or open a window.")
                return
            }
            if CommandLine.arguments.contains("--original-fast-path") {
                try checkOriginalFastPath()
                return
            }
            if CommandLine.arguments.contains("--responsiveness") {
                try checkResponsiveness()
                return
            }
            let name = CommandLine.arguments.dropFirst().first ?? "standalone"
            try checkLayout(name)
            report("Settings \(name) passed; no windows were shown or activated.")
        } catch {
            report("Settings probe failed: \(error)")
            exit(1)
        }
    }

    private static func checkLayout(_ name: String) throws {
        let model = name.hasPrefix("recording-compact") ? try recordingModel(name)
            : name == "original-first" ? BlurtModel(cloudText: pendingCloudText()) : probeModel()
        defer {
            model.cloudText.reset()
            if name.hasPrefix("vocabulary-"), let directory = model.dataDirectory {
                do { try FileManager.default.removeItem(at: directory) }
                catch { report("Remove vocabulary layout fixture: \(error)") }
            }
        }
        let fixture = try layoutCase(name, model: model)
        let content = fixture.content
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, fixture.dark ? .dark : .light)
        let view = NSHostingView(rootView: content)
        let bounds = CGRect(origin: .zero, size: fixture.size)
        // Native controls need an AppKit layout context, but not a visible window.
        let window = NSWindow(
            contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: fixture.dark ? .darkAqua : .aqua)
        window.contentView = view
        view.frame = bounds
        _ = view.fittingSize
        view.frame = bounds
        view.layoutSubtreeIfNeeded()
        if name.hasPrefix("dictation-target") || name.hasPrefix("recording-compact") {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            view.layoutSubtreeIfNeeded()
        }
        if name == "vocabulary-import" {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            view.layoutSubtreeIfNeeded()
        }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Failure.assertion("Offscreen rendering was unavailable.")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let image = bitmap.cgImage,
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure.assertion("Offscreen rendering did not produce an image.")
        }
        try FileHandle.standardOutput.write(contentsOf: png)

        if name == "services-alignment" {
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            if name.hasPrefix("application-rules-expanded") {
                func descendants(_ view: NSView) -> [NSView] {
                    [view] + view.subviews.flatMap { descendants($0) }
                }
                let scrollViews = descendants(view).compactMap { $0 as? NSScrollView }
                try require(scrollViews.count == 1,
                            "Expanded application rules must use only the outer page scroll view.")
                guard let scroll = scrollViews.first, let document = scroll.documentView else {
                    throw Failure.assertion("The application-rules page must have real scrollable content.")
                }
                try require(document.frame.height > scroll.contentView.bounds.height,
                            "The expanded rows must grow beyond the viewport instead of being height capped.")
            }
            let controls = descendants(view)
            let segments = controls.compactMap { $0 as? NSSegmentedControl }
            let fields = controls.compactMap { $0 as? NSTextField }.filter(\.isEditable)
            try require(segments.count == 1 && !fields.isEmpty,
                        "The alignment fixture must contain its native segmented control and input fields.")
            guard let field = fields.first, let segment = segments.first else {
                throw Failure.assertion("Missing native cloud form controls.")
            }
            let trailing = field.convert(field.bounds, to: view).maxX
            let edge = segment.convert(segment.bounds, to: view).maxX
            try require(abs(edge - trailing) <= 4,
                        "Quality/Speed must align to the text-field trailing edge: \(edge) vs \(trailing).")
        }

        // Only this synthetic view is recognized. No screen-capture or AX grant is used.
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = name != "shortcuts-multiple" && !name.hasPrefix("shortcuts-fast")
            && (name.hasPrefix("compact-review") || name.hasPrefix("shortcuts")
                || name.hasPrefix("polish-switch") || name.hasPrefix("default-insertion")
                || name.hasPrefix("waveforms") || name == "waveform-settings"
                || name == "app-output-defaults" || name == "original-first")
            ? .fast : .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        request.customWords = fixture.requiredLabels
        try VNImageRequestHandler(cgImage: image).perform([request])
        let labels = (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { ($0.string, observation.boundingBox) }
        }
        try require(!labels.isEmpty, "Offscreen settings content was not rendered.")
        let text = labels.map(\.0).joined(separator: " ")
        var controlText = ""
        if name == "bilingual" || name == "privacy" || name.hasPrefix("dictation-popup")
            || name.hasPrefix("shortcuts-fast") {
            let controls = VNRecognizeTextRequest()
            controls.recognitionLevel = .fast
            controls.usesLanguageCorrection = false
            controls.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([controls])
            controlText = (controls.results ?? []).compactMap {
                $0.topCandidates(1).first?.string
            }.joined(separator: " ")
        }
        let compactText = (text + " " + controlText).lowercased()
            .replacingOccurrences(of: "openal", with: "openai")
            .filter { !$0.isWhitespace }
        if name == "original-first" {
            try require(model.cloudText.isProcessing && model.canCopyReview,
                        "The original must stay usable while the suspended cloud request remains pending.")
        }
        for label in fixture.requiredLabels {
            try require(
                compactText.contains(label.lowercased().filter { !$0.isWhitespace }),
                "\(name) did not render \(label); recognized fixture text: \(text)"
            )
        }
        for label in fixture.forbiddenLabels {
            try require(
                !compactText.contains(label.lowercased().filter { !$0.isWhitespace }),
                "\(name) unexpectedly displayed \(label)."
            )
        }
        if name.hasPrefix("settings-title-") {
            let base = name.hasSuffix("-dark") ? String(name.dropLast(5)) : name
            guard let page = SettingsPage.allCases.first(where: { base == "settings-title-\($0)" }) else {
                throw Failure.assertion("Unknown settings heading fixture.")
            }
            let heading = page.rawValue.lowercased().filter { !$0.isWhitespace }
            try require(!labels.contains { $0.0.lowercased().filter { !$0.isWhitespace } == heading },
                        "The page title belongs in the native toolbar, not a second content header.")
        }
        if name.hasPrefix("recording-compact") && !name.hasSuffix("processing") {
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            let waveforms = descendants(view).compactMap { $0 as? WaveformVisibilityObserver.Observer }
            try require(waveforms.count == 1, "The compact recording fixture must include its real waveform.")
            let height = waveforms[0].convert(waveforms[0].bounds, to: view).height
            try require(height > 0 && height <= 52, "The recording waveform is too tall: \(height).")
            guard let status = labels.first(where: { $0.0.contains("Recording") })?.1,
                  let hint = labels.first(where: { $0.0.contains("Release to finish") })?.1,
                  let draft = labels.first(where: { $0.0.contains("Live draft") })?.1 else {
                throw Failure.assertion("The recording status, end hint and live draft must remain visible.")
            }
            try require(abs(status.midY - hint.midY) * fixture.size.height <= 6,
                        "Recording and the release hint must share one compact row.")
            try require((status.midY - draft.midY) * fixture.size.height <= 140,
                        "Live text must remain near the waveform and the added startup-timing row.")
        }
        if name.hasPrefix("dictate-shortcut-placement") {
            guard let shortcut = labels.first(where: { $0.0.contains("F18") })?.1,
                  let button = labels.first(where: {
                      $0.0.lowercased().filter { !$0.isWhitespace }.contains("holdtodictatehere")
                  })?.1 else {
                throw Failure.assertion("The shortcut and recording button must both remain visible.")
            }
            try require(shortcut.maxY < button.minY && shortcut.maxX <= button.maxX,
                        "Configured shortcut chips must form a separate row below the action.")
            guard let status = labels.first(where: { $0.0 == model.statusTitle })?.1 else {
                throw Failure.assertion("The dictation status must remain visible.")
            }
            try require(abs(status.midY - button.midY) * fixture.size.height <= 4,
                        "The status title and recording button must share one horizontal centerline.")
        }
        if name == "output-actions-alignment" {
            guard let resetAll = labels.first(where: {
                $0.0.lowercased().contains("reset all per-app defaults")
            })?.1 else { throw Failure.assertion("The expanded output settings must expose Reset all.") }
            let resets = labels.filter { $0.0.lowercased() == "reset" }
            try require(resets.count == 2, "Both per-app Reset controls must remain visible.")
            for reset in resets {
                try require(abs(reset.1.maxX - resetAll.maxX) * fixture.size.width <= 6,
                            "Reset all must share the per-app Reset buttons' trailing edge.")
            }
        }
        try require(
            NSApplication.shared.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow },
            "The probe must never show or activate a window."
        )
    }

    private static func layoutCase(_ name: String, model: BlurtModel) throws -> LayoutCase {
        let shortcutLabels = [
            "Dictation", "Global shortcut", "Key bindings", "Add shortcut",
            "Hold + double tap"
        ]
        switch name {
        case let name where name.hasPrefix("settings-title-"):
            let base = name.hasSuffix("-dark") ? String(name.dropLast(5)) : name
            guard let page = SettingsPage.allCases.first(where: { base == "settings-title-\($0)" }) else {
                throw Failure.assertion("Unknown settings title fixture: \(name)")
            }
            let labels: [String]
            switch page {
            case .shortcuts: labels = ["Dictation", "Global shortcut", "Add shortcut"]
            case .speech: labels = ["Recognition", "Model", "Language", "Model library"]
            case .translation: labels = ["Processing", "Connection", "Credentials", "Advanced"]
            case .output: labels = ["Output preferences", "Default Insert", "Application rules"]
            case .appearance: labels = ["Dictation window", "Window placement", "Recording waveform"]
            case .permissions: labels = ["macOS permissions", "Microphone", "Input Monitoring", "Data on this Mac"]
            }
            return LayoutCase(
                content: AnyView(BlurtSettingsView(model: model, page: page)),
                size: CGSize(width: 720, height: 900),
                requiredLabels: labels, dark: name.hasSuffix("-dark"),
                forbiddenLabels: [page.subtitle]
            )
        case "permission-guide-input", "permission-guide-insertion", "permission-guide-dark":
            let kind: PermissionGuideKind = name == "permission-guide-insertion" ? .insertion : .inputMonitoring
            return LayoutCase(
                content: AnyView(PermissionGuideView(
                    kind: kind,
                    applicationURL: URL(fileURLWithPath: "/Applications/Blurt Local.app", isDirectory: true),
                    state: PermissionGuideState(), refresh: {}, close: {}
                )),
                size: CGSize(width: 400, height: 320),
                requiredLabels: [kind.title, "Blurt Local", "Waiting for permission", "Check access", "Show in Finder", "Done"],
                dark: name == "permission-guide-dark"
            )
        case "original-first":
            guard let app = DictationApplication(bundleIdentifier: "org.example.RawEditor", applicationName: "Raw Editor") else {
                throw Failure.assertion("The synthetic app identity was rejected.")
            }
            model.setApplicationOutputPreference(.init(application: app, variant: .original))
            model.prepareResultSelection(for: app)
            model.retainTranscriptReview(TranscriptRecord(
                text: "Synthetic original is ready now.", kind: .finalized,
                deliveryStatus: .held, localeIdentifier: "en-US"
            ))
            return LayoutCase(
                content: AnyView(TranscriptReviewCard(model: model).padding(16)),
                size: CGSize(width: 640, height: 300),
                requiredLabels: ["Original", "Polish", "Synthetic original is ready now."],
                forbiddenLabels: ["Translating and polishing", "Generating", "Simplified Chinese", "English"]
            )
        case "waveforms-timeline":
            var pulse = WaveformPresentation()
            pulse.append(0.8, at: 1)
            pulse.append(0, at: 1.1)
            let earlier = pulse.frame(at: 1.5)
            let later = pulse.frame(at: 3.5)
            return LayoutCase(
                content: AnyView(VStack(spacing: 12) {
                    HStack {
                        Text("Earlier").frame(maxWidth: .infinity)
                        Text("2 seconds later").frame(maxWidth: .infinity)
                    }
                    ForEach(WaveformStyle.allCases, id: \.self) { style in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(style.title).font(.caption)
                            HStack(spacing: 16) {
                                VStack(spacing: 2) {
                                    WaveformCanvas(style: style, frame: earlier)
                                    WaveformTimeAxis()
                                }
                                VStack(spacing: 2) {
                                    WaveformCanvas(style: style, frame: later)
                                    WaveformTimeAxis()
                                }
                            }.frame(height: 108)
                        }
                    }
                }.padding(16)),
                size: CGSize(width: 880, height: 800),
                requiredLabels: WaveformStyle.allCases.map(\.title) + ["Earlier", "2 seconds later", "6s ago", "Now"]
            )
        case "waveforms", "waveforms-dark", "waveforms-silent", "waveforms-strong":
            var history = WaveformSettings.previewHistory
            if name == "waveforms-silent" { history.reset() }
            if name == "waveforms-strong" {
                for _ in 0..<WaveformHistory.capacity { history.append(1) }
            }
            let samples = history
            return LayoutCase(
                content: AnyView(VStack(spacing: 12) {
                    ForEach(WaveformStyle.allCases, id: \.self) { style in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(style.title).font(.caption)
                            AudioWaveformView(style: style, presentation: .init(history: samples), level: samples.samples.last, recording: true)
                                .frame(height: 108)
                        }
                    }
                }.padding(16)),
                size: CGSize(width: 640, height: 760),
                requiredLabels: WaveformStyle.allCases.map(\.title) + ["6s ago", "Now"], dark: name == "waveforms-dark"
            )
        case "waveform-settings":
            return LayoutCase(
                content: AnyView(WaveformSettings(model: model).padding(20)),
                size: CGSize(width: 640, height: 290),
                requiredLabels: ["Recording waveform", "Particle ribbon", "6s ago", "Now"],
                forbiddenLabels: ["Static preview. Time runs"]
            )
        case "output-actions-alignment":
            guard let editor = DictationApplication(bundleIdentifier: "org.example.Editor", applicationName: "Editor"),
                  let chat = DictationApplication(bundleIdentifier: "org.example.Chat", applicationName: "Chat") else {
                throw Failure.assertion("Synthetic application identities were rejected.")
            }
            model.setApplicationOutputPreference(.init(application: editor, variant: .original))
            model.setApplicationOutputPreference(.init(application: chat, variant: .english))
            return LayoutCase(
                content: AnyView(SettingsGroup("Output preferences") {
                    DefaultInsertionSettings(model: model)
                    SettingsSeparator()
                    ApplicationOutputSettings(model: model, initiallyExpanded: true)
                }.padding(20)),
                size: CGSize(width: 720, height: 360),
                requiredLabels: ["Default Insert", "Per-app defaults", "Editor", "Chat", "Reset all per-app defaults"]
            )
        case "app-output-defaults":
            guard let editor = DictationApplication(bundleIdentifier: "org.example.Editor", applicationName: "Editor"),
                  let chat = DictationApplication(bundleIdentifier: "org.example.Chat", applicationName: "Chat"),
                  let terminal = DictationApplication(bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal") else {
                throw Failure.assertion("Synthetic application identities were rejected.")
            }
            let preferences = [
                ApplicationOutputPreference(application: terminal, variant: .original),
                ApplicationOutputPreference(application: editor, variant: .chinese),
                ApplicationOutputPreference(application: chat, variant: .english)
            ]
            return LayoutCase(
                content: AnyView(VStack(spacing: 14) {
                    Text("Per-app defaults").font(.headline)
                    ForEach(preferences) {
                        ApplicationOutputPreferenceRow(preference: $0, onChange: { _ in }, onReset: {})
                    }
                }.padding(20)),
                size: CGSize(width: 640, height: 220),
                requiredLabels: ["Per-app defaults", "Terminal", "Original transcription", "Editor", "Polished Chinese", "Chat", "Polished English", "Reset"]
            )
        case "standalone", "minimum", "dark", "error", "notice":
            var labels = shortcutLabels
            if name == "error" {
                model.setLocale("unsupported-fixture-language")
                labels.append("Choose a supported language")
                labels.append("Dismiss")
            }
            if name == "notice" {
                model.setGlobalShortcutEnabled(true)
                labels.append("shortcut cannot be changed")
            }
            let navigation = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
            navigation.selection = .settings(.shortcuts)
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: navigation)),
                size: name == "minimum" ? CGSize(width: 850, height: 600) : CGSize(width: 1000, height: 720),
                requiredLabels: labels, dark: name == "dark",
                forbiddenLabels: ["Other shortcuts do not take over", "Hold a shortcut to record"]
            )
        case "recording-compact", "recording-compact-empty", "recording-compact-warning",
             "recording-compact-dark", "recording-compact-processing":
            let processing = name.hasSuffix("processing")
            return LayoutCase(
                content: AnyView(DictationWindowContent(model: model, close: {})),
                size: CGSize(width: 520, height: 360),
                requiredLabels: ["Live draft", "Cancel dictation"]
                    + (processing ? ["Transcribing on this Mac"] : ["Recording", "Release to finish"])
                    + (name.hasSuffix("empty") ? ["Listening"] : ["compact live transcript"])
                    + (name.hasSuffix("warning") ? ["Live preview paused"] : []),
                dark: name.hasSuffix("dark"),
                forbiddenLabels: [
                    "6s ago", "Now", "Read-only preview.", "Earlier words may be revised",
                    "Listening and preparing the first draft", "Live draft - may change",
                    "Insert Original", "Copy Original"
                ]
            )
        case "dictation-popup-start-blocked", "dictation-popup-start-protected":
            model.retainTranscriptReview(TranscriptRecord(
                text: "Previously held result.", kind: .finalized,
                deliveryStatus: .held, localeIdentifier: "en-US"
            ))
            model.showsPolishedResult = false
            let protected = name.hasSuffix("protected")
            if protected { model.review?.text = "Uncopied editing fixture." }
            let previous = model.review
            try require(model.startDictation(presentWindow: true) == nil,
                        "A denied new request must not capture microphone audio.")
            try require(model.review === previous
                        && model.review?.text == (protected ? "Uncopied editing fixture." : "Previously held result."),
                        "A denied new request must preserve the previous review and unexported edits.")
            return LayoutCase(
                content: AnyView(DictationWindowContent(model: model, close: {})),
                size: CGSize(width: 520, height: 360),
                requiredLabels: ["Recording did not start", "View previous result"]
                    + (protected ? ["Copy your edits"] : []),
                forbiddenLabels: ["Previously held result", "Uncopied editing fixture", "Polish"]
            )
        case "dictation-popup-minimal", "dictation-popup-error", "dictation-popup-dark":
            model.setEngine(.qwen17B)
            let hasError = name == "dictation-popup-error"
            if hasError { model.setLocale("unsupported-fixture-language") }
            return LayoutCase(
                content: AnyView(DictationWindowContent(model: model, close: {})),
                size: CGSize(width: 500, height: 380),
                requiredLabels: ["No insertion target", "Copy only"] + (hasError
                    ? ["Needs attention", "Choose a supported language", "Dismiss error"]
                    : ["Local storage needs attention", "Permissions & Privacy", "Speech & Models"]),
                dark: name == "dictation-popup-dark",
                forbiddenLabels: [
                    model.selectedModelName, model.shortcutInstruction,
                    "Native Qwen", "The audio device is getting ready", "Close (Esc)"
                ] + (hasError ? ["Ready to dictate", "Local storage needs attention"] : [])
            )
        case "dictation-target-bound", "dictation-target-blocked", "dictation-target-copy",
             "dictation-target-none", "dictation-target-dark":
            let copyOnly = name == "dictation-target-copy"
            let noTarget = name == "dictation-target-none"
            let blocked = name == "dictation-target-blocked"
            let app = noTarget ? nil : DictationApplication(
                bundleIdentifier: copyOnly ? "com.apple.Terminal" : "com.apple.Safari",
                applicationName: copyOnly ? "Terminal" : "Safari"
            )
            model.prepareResultSelection(for: app)
            let record = TranscriptRecord(
                text: "Synthetic draft for the intended app.", kind: .finalized,
                deliveryStatus: .held, localeIdentifier: "en-US"
            )
            model.retainTranscriptReview(record)
            model.showsPolishedResult = false
            if let app, !copyOnly {
                model.reviewedInsertion.bind(.init(
                    requestID: record.id, applicationName: app.applicationName,
                    bundleIdentifier: app.bundleIdentifier
                ))
            }
            if blocked {
                model.reviewedInsertion.invalidate("Target changed. Use Copy or start dictation in the intended window again.")
            }
            try require(model.canCopyReview, "A destination indicator must not prevent copying the synthetic review.")
            let destinationLabels = noTarget ? ["No insertion target", "Copy only"]
                : copyOnly ? ["Source application", "Terminal", "Copy only"]
                : blocked ? ["Safari", "Unavailable", "Target changed"]
                : ["Insert target", "Safari", "Bound"]
            return LayoutCase(
                content: AnyView(DictationWindowContent(model: model, close: {})),
                size: CGSize(width: 500, height: 380),
                requiredLabels: destinationLabels + ["Original", "Synthetic draft"],
                dark: name == "dictation-target-dark",
                forbiddenLabels: ["Close (Esc)"]
                    + (copyOnly || noTarget || blocked ? ["Insert target", "Bound"] : ["Unavailable"])
            )
        case "shortcut-summary-enabled", "shortcut-summary-off", "shortcut-summary-empty":
            let empty = name == "shortcut-summary-empty"
            try require(model.setDictationShortcuts(empty ? [] : [
                .init(shortcut: .init(keyCode: 61, modifiers: [], keyLabel: "Right Option"))
            ]), "Synthetic menu shortcuts could not be configured.")
            return LayoutCase(
                content: AnyView(DictationShortcutSummary(
                    shortcutName: model.shortcutName, isEnabled: name == "shortcut-summary-enabled"
                ).padding(20)),
                size: CGSize(width: 400, height: 100),
                requiredLabels: empty ? ["No shortcut"] : ["Right Option"] + (name == "shortcut-summary-off" ? ["Off"] : []),
                forbiddenLabels: ["F18", "Right Control", "can activate dictation", "Each shortcut uses its mode"]
                    + (name == "shortcut-summary-enabled" ? ["Off"] : [])
            )
        case "dictate-shortcut-placement", "dictate-shortcut-placement-long":
            var bindings = [
                DictationShortcutBinding(shortcut: .init(keyCode: 79, modifiers: [], keyLabel: "F18")),
                DictationShortcutBinding(shortcut: .init(keyCode: 62, modifiers: [], keyLabel: "Right Control"))
            ]
            if name.hasSuffix("-long") {
                bindings.append(.init(shortcut: .init(keyCode: 61, modifiers: [], keyLabel: "Right Option")))
                bindings.append(.init(shortcut: .init(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space")))
            }
            try require(model.setDictationShortcuts(bindings), "Synthetic shortcuts could not be configured.")
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: MainWindowNavigation(
                    setActivationPolicy: { _ in true }, activateApplication: {}
                ))),
                size: CGSize(width: 850, height: 600),
                requiredLabels: ["F18", "Right Control", "Hold to dictate here"]
                    + (name.hasSuffix("-long") ? ["Right Option", "Space"] : []),
                forbiddenLabels: ["Dictate in another app", "Global shortcut is off"]
            )
        case "dictate-compact", "dictate-compact-cloud", "dictate-compact-dark":
            model.cloudText.settings.enabled = name == "dictate-compact-cloud"
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: MainWindowNavigation(
                    setActivationPolicy: { _ in true }, activateApplication: {}
                ))),
                size: CGSize(width: 850, height: 600),
                requiredLabels: ["Hold to dictate here", "zh-CN"]
                    + (name == "dictate-compact-cloud" ? ["Text sent to Azure", "charges may apply"] : []),
                dark: name == "dictate-compact-dark",
                forbiddenLabels: [
                    "Dictate on this Mac", "Review, then choose Insert or Copy",
                    "Current model", "Resources", "Native Qwen / MLX candidate", "Result stays in Blurt"
                ]
            )
        case "selected-model-compact":
            model.setEngine(.qwen17B)
            return LayoutCase(
                content: AnyView(SelectedSpeechModel(model: model).padding(20)),
                size: CGSize(width: 540, height: 100),
                requiredLabels: ["Qwen3", "1.7B", "zh-CN"],
                forbiddenLabels: ["Current model", "Resources", "pinned revision", "community conversion"]
            )
        case "main-settings-entry":
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: MainWindowNavigation(
                    setActivationPolicy: { _ in true }, activateApplication: {}
                ))),
                size: CGSize(width: 1000, height: 720),
                requiredLabels: [
                    "Settings", "Dictate", "History", "Vocabulary", "Shortcuts",
                    "Speech & Models", "Translation & Polish", "Output & Apps",
                    "Appearance", "Permissions & Privacy"
                ],
                forbiddenLabels: ["Settings category", "Per-app defaults", "General", "Recognition", "Services"]
            )
        case "info-default":
            return LayoutCase(
                content: AnyView(SettingsGroup("Example group", footer: "Hidden group explanation") {
                    SettingsRow("Example setting", detail: "Hidden row explanation") {
                        Text("Enabled")
                    }
                }.padding(28)),
                size: CGSize(width: 560, height: 240),
                requiredLabels: ["Example group", "Example setting", "Enabled"],
                forbiddenLabels: ["Hidden group explanation", "Hidden row explanation"]
            )
        case "appearance", "appearance-keep-open", "output":
            let appearance = name.hasPrefix("appearance")
            let page: SettingsPage = appearance ? .appearance : .output
            if name == "appearance-keep-open" { model.setKeepsDictationWindowOpenOnAppSwitch(true) }
            let navigation = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
            navigation.selection = .settings(page)
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: navigation)),
                size: CGSize(width: 850, height: 600),
                requiredLabels: appearance
                    ? ["Window placement", "Mouse window", "Keep open when switching apps", "Recording waveform", "Style"]
                    : ["Default Insert", "Per-app defaults", "Application rules", "Default application rule", "Per-app rules"],
                forbiddenLabels: appearance
                    ? ["Static preview. Time runs"] : ["Polished language for apps", "Sublime Text", "Refresh applications"]
            )
        case "recognition-apple", "recognition-qwen06", "recognition-qwen17":
            if name == "recognition-qwen06" { model.setEngine(.qwen06B) }
            if name == "recognition-qwen17" { model.setEngine(.qwen17B) }
            let navigation = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
            navigation.selection = .settings(.speech)
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: navigation)),
                size: CGSize(width: 1000, height: 720),
                requiredLabels: [
                    "Model", "Language", "Chinese (Simplified)", "Model assets",
                    "Download / prepare", "Refresh status", "Model library",
                    name == "recognition-apple" ? "Apple SpeechTranscriber" :
                        (name == "recognition-qwen06" ? "0.6B" : "1.7B")
                ],
                forbiddenLabels: ["Provider", "Download size"]
            )
        case "vocabulary-library", "vocabulary-pack", "vocabulary-import", "vocabulary-export":
            let document = VocabularyPackFile(
                pack: .init(name: "Cloud Native", description: "Synthetic shared vocabulary"),
                entries: [.init(id: "kubernetes", term: "Kubernetes"),
                          .init(id: "kubectl", term: "kubectl")]
            )
            var loaded: Result<Void, Error>?
            Task {
                await model.initialize()
                do {
                    try require(await model.saveVocabulary(.init(term: "PersonalTerm")), "Save layout personal word.")
                    let preview = try await model.previewVocabularyPack(document)
                    try require(await model.importVocabularyPack(preview, enabled: true), "Import layout pack.")
                    loaded = .success(())
                } catch { loaded = .failure(error) }
            }
            try waitFor(timeout: 5) { loaded != nil }
            try loaded?.get()
            if name == "vocabulary-import" {
                var newDocument = document
                newDocument.pack.id = UUID()
                return LayoutCase(
                    content: AnyView(VocabularyPackImportView(
                        model: model, request: .init(input: .init(document: newDocument))
                    )),
                    size: CGSize(width: 660, height: 700),
                    requiredLabels: ["Import vocabulary pack", "Cloud Native", "Revision", "Personal words",
                                     "Enable this new pack after import", "New terms", "Also in other packs"],
                    forbiddenLabels: ["Checking vocabulary"]
                )
            }
            if name == "vocabulary-export" {
                return LayoutCase(
                    content: AnyView(VocabularyPackExportView(request: .init(
                        entries: [.init(source: .personal(UUID()), term: "PersonalTerm",
                                        recognitionAliases: ["PRIVATE-OBSERVATION"], isEnabled: true)]
                    ))),
                    size: CGSize(width: 600, height: 560),
                    requiredLabels: ["Create a shared vocabulary pack", "Include recognition observations", "PersonalTerm"],
                    forbiddenLabels: ["PRIVATE-OBSERVATION"]
                )
            }
            return LayoutCase(
                content: AnyView(VocabularyView(
                    model: model, initialCollection: name == "vocabulary-pack" ? .pack(document.pack.id) : .personal
                )),
                size: CGSize(width: 1000, height: 680),
                requiredLabels: ["Vocabulary", "Personal", "All enabled", "Cloud Native", "Import", "Export"]
                    + (name == "vocabulary-pack" ? ["Read-only", "Kubernetes", "kubectl", "Copy to personal"] : ["PersonalTerm"])
            )
        case "privacy":
            let navigation = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
            navigation.selection = .settings(.permissions)
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: navigation)),
                size: CGSize(width: 1000, height: 1000),
                requiredLabels: [
                    "macOS permissions", "Microphone", "Input Monitoring", "Refresh access", "Required",
                    "Data on this Mac", "text-only history", "7 days",
                    "Save audio during transcription", "Keep recording and transcript",
                    "Transcription optimization", "Remove repeated fillers",
                    "Automatic learning",
                    model.supportsReviewInsertion ? "Explicit Insert or Copy" : "Explicit Copy only",
                    "Geometry only",
                    "Your text, your choice", "Review, copy and paste",
                    "Window placement and privacy"
                ],
                forbiddenLabels: ["Allows Blurt to record audio", "Double-tap insertion and modifier keys"]
            )
        case "services-alignment":
            return LayoutCase(
                content: AnyView(CloudTextSettingsView(cloud: model.cloudText).padding(20)),
                size: CGSize(width: 720, height: 900),
                requiredLabels: ["Processing", "Connection", "Quality", "Speed", "Endpoint"]
            )
        case "services", "services-minimum", "services-enabled":
            if name == "services-enabled" { model.cloudText.settings.enabled = true }
            let navigation = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
            navigation.selection = .settings(.translation)
            return LayoutCase(
                content: AnyView(ContentView(model: model, navigation: navigation)),
                size: name == "services-minimum" ? CGSize(width: 850, height: 1000) : CGSize(width: 1000, height: 1000),
                requiredLabels: [
                    "Automatic bilingual results", "Processing route", "Azure OpenAI",
                    "Connection", "Credentials", "Processing", "Advanced",
                    "Endpoint", "Speed deployment", "Quality deployment",
                    "Quality", "Speed",
                    "Save key to Keychain", "Save configuration",
                    "Verify connection", "Read available models"
                ] + (name == "services-enabled" ? ["charges may apply"] : []),
                forbiddenLabels: ["Quality or speed", "Resource base URL", "Both modes stream", "Keys are stored only",
                                  "API version", "Polish instructions"]
            )
        case "meeting-session", "meeting-session-dark", "meeting-session-minimum", "meeting-session-recorded",
             "meeting-session-processed":
            let meeting = MeetingModel()
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Blurt-MeetingLayout-\(UUID())")
            var loaded: Result<Void, Error>?
            Task {
                do {
                    var record = MeetingTranscript(modelIdentifier: "Synthetic Qwen", localeIdentifier: "en-US")
                    record.state = .completed
                    record.endedAt = Date()
                    record.segments = [
                        .init(source: .system, startSeconds: 0, endSeconds: 8, text: "Synthetic system audio transcript."),
                        .init(source: .microphone, startSeconds: 2, endSeconds: 6, text: "Synthetic microphone transcript.")
                    ]
                    if name == "meeting-session-recorded" {
                        var recording = MeetingRecording(retentionDays: 30)
                        recording.isFinalized = true
                        recording.tracks = [
                            .init(source: .system, startSeconds: 0.1, duration: 60),
                            .init(source: .microphone, startSeconds: 0.3, duration: 59.8)
                        ]
                        record.recording = recording
                    }
                    if name == "meeting-session-processed" {
                        record.processing = MeetingTranscriptProcessing(cleansRepeatedFillers: true)
                    }
                    let store = MeetingTranscriptStore(fileURL: directory.appendingPathComponent("meetings.json"))
                    _ = try await store.save(record)
                    await meeting.configure(directory: directory)
                    try FileManager.default.removeItem(at: directory)
                    loaded = .success(())
                } catch { loaded = .failure(error) }
            }
            try waitFor { loaded != nil }
            try loaded?.get()
            return LayoutCase(
                content: AnyView(MeetingTranscriptionView(model: meeting, start: {})),
                size: CGSize(width: name.hasSuffix("-minimum") ? 650 : 800, height: 600),
                requiredLabels: ["Record + Transcribe", "Start new session", "Copy transcript", "Export",
                                 "System audio", "Microphone", "Synthetic system audio transcript",
                                 "Synthetic microphone transcript"]
                    + (name == "meeting-session-recorded" ? ["Export audio", "30 days", "Expires"] : ["Audio is not saved"])
                    + (name == "meeting-session-processed"
                       ? ["Show original segments", "confirmed echo duplicates", "repeated filler cleanup"] : []),
                dark: name.hasSuffix("-dark"),
                forbiddenLabels: ["Insert reviewed text", "Translating and polishing"]
            )
        case "meeting-export-txt", "meeting-export-md", "meeting-export-srt", "meeting-export-srt-dark",
             "meeting-export-partial":
            var record = MeetingTranscript(modelIdentifier: "Synthetic Qwen", localeIdentifier: "en-US")
            if name != "meeting-export-partial" {
                record.state = .completed
                record.endedAt = Date()
            }
            record.segments = [.init(source: .system, startSeconds: 0, endSeconds: 8, text: "Synthetic transcript.")]
            let format: MeetingExportFormat = name.contains("-srt") ? .srt : name.hasSuffix("-md") ? .markdown : .plainText
            return LayoutCase(
                content: AnyView(MeetingTranscriptExportView(record: record, options: .init(format: format))),
                size: CGSize(width: 508, height: 610),
                requiredLabels: ["Export transcript", "Plain text", "Markdown", "SRT", "Show timestamps",
                                 "Show audio sources", "Show speakers", "Speaker identification is not available",
                                 "Cancel", "Export"]
                    + (format == .srt ? ["not word-aligned", "may overlap"] : [])
                    + (name == "meeting-export-partial" ? ["snapshot", "Recording continues"] : []),
                dark: name.hasSuffix("-dark")
            )
        case "startup-timing-key", "startup-timing-button", "startup-timing-pending",
             "startup-timing-unavailable", "startup-timing-dark":
            let id = UUID()
            let pending = name.hasSuffix("-pending")
            let unavailable = name.hasSuffix("-unavailable")
            let button = name.hasSuffix("-button")
            var timing = try RecordingStartupTiming(
                requestID: id, pressedAt: button ? nil : 10, requestedAt: button ? 10 : 10.05
            )
            if !pending { try timing.complete(requestID: id, at: 10.682) }
            return LayoutCase(
                content: AnyView(RecordingStartupLatencyView(
                    timing: unavailable ? nil : timing, isStarting: pending, unavailable: unavailable
                ).padding(20)),
                size: CGSize(width: 500, height: 110),
                requiredLabels: unavailable ? ["Startup timing unavailable"]
                    : [button ? "Start" : "Key", "recording", pending ? "measuring" : "682 ms"],
                dark: name.hasSuffix("-dark"),
                forbiddenLabels: pending || unavailable ? ["682 ms", "0 ms"] : ["measuring"]
            )
        case "shortcuts-fast", "shortcuts-fast-minimum", "shortcuts-fast-dark", "shortcuts-fast-instant":
            try require(model.setDictationShortcuts([
                .init(shortcut: .fn),
                .init(shortcut: .init(keyCode: 79, modifiers: [], keyLabel: "F18"),
                      mode: .fastHold, fastHoldDelay: name.hasSuffix("-instant") ? .immediate : .milliseconds50),
                .init(shortcut: .init(keyCode: 62, modifiers: [], keyLabel: "Right Control"),
                      mode: .fastHold, fastHoldDelay: .milliseconds100)
            ]), "Fast hold fixtures were rejected.")
            return LayoutCase(
                content: AnyView(SettingsGroup("Dictation") { DictationShortcutSettings(model: model) }.padding(20)),
                size: CGSize(width: name.hasSuffix("-minimum") ? 540 : 640, height: 440),
                requiredLabels: ["Key bindings", "Fn", "Hold + double tap", "F18", "Right Control"],
                dark: name.hasSuffix("-dark"),
                forbiddenLabels: ["Fresh start after", "50 ms", "100 ms"]
            )
        case "shortcuts", "shortcuts-toggle", "shortcuts-multiple":
            if name == "shortcuts-toggle" {
                try require(model.setDictationShortcut(
                    DictationShortcut(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space"),
                    mode: .toggle
                ), "Shortcut fixture was rejected.")
            }
            if name == "shortcuts-multiple" {
                try require(model.setDictationShortcuts([
                    DictationShortcutBinding(shortcut: .fn),
                    DictationShortcutBinding(
                        shortcut: .init(keyCode: 61, modifiers: [], keyLabel: "Right Option"),
                        mode: .toggle
                    )
                ]), "Multiple shortcut fixture was rejected.")
            }
            return LayoutCase(
                content: AnyView(VStack {
                    SettingsGroup("Dictation") { DictationShortcutSettings(model: model) }
                }.padding(20)),
                size: CGSize(width: 600, height: name == "shortcuts-multiple" ? 330 : 270),
                requiredLabels: ["Key bindings", "Add shortcut", "Reset",
                                 name == "shortcuts" ? "Hold + double tap" : "Press to toggle"]
                    + (name == "shortcuts-multiple" ? ["Fn", "Right Option", "Hold + double tap"] : [])
            )
        case "stream-preview", "stream-unfinished":
            let generating = name == "stream-preview"
            return LayoutCase(
                content: AnyView(VStack {
                    StreamingResultCard(
                        title: "English", text: "A streaming preview appears before the request finishes.",
                        isProcessing: generating
                    )
                    StreamingResultCard(title: "Simplified Chinese", text: "正在生成预览。", isProcessing: generating)
                }.padding(16)),
                size: CGSize(width: 640, height: 360),
                requiredLabels: ["English", "Simplified Chinese", "A streaming preview",
                                 generating ? "Generating" : "Unfinished preview"],
                forbiddenLabels: ["Copy", "Insert", "Restore original", "Copied"]
            )
        case "default-insertion-english", "default-insertion-chinese", "default-insertion-original":
            if name == "default-insertion-chinese" { model.setDefaultInsertionVariant(.chinese) }
            if name == "default-insertion-original" { model.setDefaultInsertionVariant(.original) }
            return LayoutCase(
                content: AnyView(VStack {
                    SettingsGroup("Dictation") { DefaultInsertionSettings(model: model) }
                }.padding(20)),
                size: CGSize(width: 640, height: 160),
                requiredLabels: ["Default Insert",
                                 name == "default-insertion-chinese" ? "Polished Chinese"
                                    : name == "default-insertion-original" ? "Original transcription" : "Polished English"],
                forbiddenLabels: ["Polished language for apps"]
            )
        case "polish-switch-on", "polish-switch-off":
            try require(model.showsPolishedResult, "A new review must default to Polish ON.")
            let original = TranscriptReview(
                requestID: UUID(), originalText: "We no need do more platform work."
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            let chinese = TranscriptReview(
                requestID: UUID(), originalText: "我们不需要再做其他平台工作。"
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            let english = TranscriptReview(
                requestID: UUID(), originalText: "We do not need to do any additional platform work."
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            let polished = name == "polish-switch-on"
            return LayoutCase(
                content: AnyView(ScrollView {
                    TranscriptResultSwitcher(showsPolished: .constant(polished)) {
                        ReviewResultCard(
                            review: original, title: "Original", onCopy: {}, onInsert: {}
                        ) { Text("Recognition original.") }
                    } polished: {
                        BilingualVariantCard(
                            review: chinese, title: "Simplified Chinese", isBusy: false,
                            showsInsert: true, canInsert: false, onCopy: {}, onInsert: {}
                        )
                        BilingualVariantCard(
                            review: english, title: "English", isBusy: false,
                            showsInsert: true, canInsert: false,
                            isSelected: true, onSelect: {}, onCopy: {}, onInsert: {}
                        )
                    }
                    .padding(16)
                }),
                size: CGSize(width: 640, height: 560),
                requiredLabels: polished
                    ? ["Polish", "Original", "English", "Simplified Chinese",
                       "We no need do more platform work.", "We do not need to do any additional platform work."]
                    : ["Polish", "Original", "We no need do more platform work."],
                forbiddenLabels: polished ? [] : ["English", "Simplified Chinese"]
            )
        case "compact-review", "compact-review-long", "compact-review-dark":
            let originalText = name == "compact-review-long"
                ? String(repeating: "We only need the documentation, not extra platform work. ", count: 100)
                : "We probably only need to prepare the relevant documentation."
            let original = TranscriptReview(
                requestID: UUID(), originalText: originalText
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            let chinese = TranscriptReview(
                requestID: UUID(), originalText: "我们只需准备相关文档，无需额外处理。"
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            let english = TranscriptReview(
                requestID: UUID(), originalText: "We only need to prepare the documentation."
            ) { _ in throw Failure.assertion("Rendering must not copy.") }
            return LayoutCase(
                content: AnyView(ScrollView {
                    VStack(spacing: 10) {
                        ReviewResultCard(
                            review: original, title: "Original", onCopy: {}, onInsert: {}
                        ) { Text("Original model and insertion details.") }
                        BilingualVariantCard(
                            review: chinese, title: "Simplified Chinese", isBusy: false,
                            showsInsert: true, canInsert: false, onCopy: {}, onInsert: {}
                        )
                        BilingualVariantCard(
                            review: english, title: "English", isBusy: false,
                            showsInsert: true, canInsert: false, onCopy: {}, onInsert: {}
                        )
                    }.padding(16)
                }),
                size: CGSize(width: 640, height: 560),
                requiredLabels: ["Original", "Simplified Chinese", "English",
                                 "We only need to prepare the documentation."],
                dark: name == "compact-review-dark"
            )
        case "history-versions", "history-legacy":
            let record = TranscriptRecord(
                text: "The unchanged recognition original.",
                polished: name == "history-legacy" ? nil : BilingualText(
                    chinese: "Saved Chinese version.", english: "Saved English translation."
                )
            )
            return LayoutCase(
                content: AnyView(HistoryTranscriptVersions(record: record) { _ in
                    fatalError("A render fixture must not copy.")
                }.padding(24)),
                size: NSSize(width: 520, height: 440),
                requiredLabels: name == "history-legacy"
                    ? ["Original transcription", "No polished or translated versions were saved"]
                    : ["Original transcription", "Polished Chinese", "Polished English",
                       "The unchanged recognition original", "Saved English translation"],
                forbiddenLabels: name == "history-legacy" ? ["Saved English translation"] : []
            )
        case "bilingual":
            let chinese = TranscriptReview(requestID: UUID(), originalText: "请保留原始文本。") { _ in
                throw Failure.assertion("Offscreen rendering must not copy.")
            }
            let english = TranscriptReview(requestID: UUID(), originalText: "Keep the original text.") { _ in
                throw Failure.assertion("Offscreen rendering must not copy.")
            }
            return LayoutCase(
                content: AnyView(VStack(spacing: 12) {
                    BilingualVariantCard(
                        review: chinese, title: "Simplified Chinese", isBusy: false,
                        showsInsert: true, canInsert: false, onCopy: {}, onInsert: {}
                    )
                    BilingualVariantCard(
                        review: english, title: "English", isBusy: false,
                        showsInsert: true, canInsert: false, onCopy: {}, onInsert: {}
                    )
                }.padding(20)),
                size: CGSize(width: 640, height: 680),
                requiredLabels: ["Simplified Chinese", "English", "Keep the original text."]
            )
        case "application-rules-collapsed":
            model.setInsertionApplicationRule(.init(
                bundleIdentifier: "org.example.RuleFixture", applicationName: "Hidden rule fixture", mode: .copyOnly
            ), confirmed: false)
            return LayoutCase(
                content: AnyView(ApplicationInsertionSettings(model: model).padding(20)),
                size: CGSize(width: 620, height: 320),
                requiredLabels: ["Application rules", "Default application rule", "Per-app rules"],
                forbiddenLabels: ["Hidden rule fixture", "Refresh applications", "Reset rules"]
            )
        case "application-rules-expanded", "application-rules-expanded-minimum", "application-rules-expanded-dark":
            for index in 1...16 {
                model.setInsertionApplicationRule(.init(
                    bundleIdentifier: "org.example.RuleFixture\(index)",
                    applicationName: String(format: "Rule fixture %02d", index), mode: .copyOnly
                ), confirmed: false)
            }
            return LayoutCase(
                content: AnyView(ScrollView {
                    ApplicationInsertionSettings(model: model, initiallyExpanded: true).padding(20)
                }),
                size: CGSize(width: name.hasSuffix("-minimum") ? 540 : 720, height: 500),
                requiredLabels: ["Application rules", "Default application rule", "Per-app rules",
                                 "Rule fixture 01", "Copy only"],
                dark: name.hasSuffix("-dark")
            )
        case "application-rule-rows":
            return LayoutCase(
                content: AnyView(VStack {
                    ApplicationInsertionRuleRow(
                        rule: .init(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .allow),
                        disabled: false, onSelect: { _ in }
                    )
                    ApplicationInsertionRuleRow(
                        rule: .init(bundleIdentifier: "com.microsoft.teams2", applicationName: "Microsoft Teams", mode: .copyOnly),
                        disabled: false, onSelect: { _ in }
                    )
                }.padding(20)),
                size: CGSize(width: 580, height: 250),
                requiredLabels: ["Safari", "Allow Insert", "Microsoft Teams", "Copy only"]
            )
        case "application-default-rows":
            return LayoutCase(
                content: AnyView(VStack {
                    ApplicationInsertionRuleRow(
                        rule: .init(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .defaultRule),
                        disabled: false, onSelect: { _ in }
                    )
                    ApplicationInsertionRuleRow(
                        rule: .init(bundleIdentifier: "com.microsoft.teams2", applicationName: "Microsoft Teams", mode: .defaultRule),
                        disabled: false, onSelect: { _ in }
                    )
                }.padding(20)),
                size: CGSize(width: 580, height: 250),
                requiredLabels: ["Safari", "Default: Insert", "Microsoft Teams", "Default: Copy only"]
            )
        case "application-copy-default-rows":
            return LayoutCase(
                content: AnyView(ApplicationInsertionRuleRow(
                    rule: .init(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .defaultRule),
                    disabled: false, defaultRule: .copyOnly, onSelect: { _ in }
                ).padding(20)),
                size: CGSize(width: 580, height: 160),
                requiredLabels: ["Safari", "Default: Copy only"],
                forbiddenLabels: ["Default: Insert"]
            )
        default:
            throw Failure.assertion("Unknown layout fixture: \(name)")
        }
    }

    private static func checkPreferences() throws {
        let identifier = "sea5star.Blurt.SettingsLayoutTests"
        let defaults = UserDefaults.standard
        let previous = defaults.persistentDomain(forName: identifier)
        defer {
            if let previous { defaults.setPersistentDomain(previous, forName: identifier) }
            else { defaults.removePersistentDomain(forName: identifier) }
            defaults.synchronize()
        }
        defaults.removeObject(forKey: "dictationWindowPlacement")
        defaults.removeObject(forKey: "keepDictationWindowOpenOnAppSwitch")
        defaults.removeObject(forKey: "dictationShortcut")
        defaults.removeObject(forKey: "dictationShortcutMode")
        defaults.removeObject(forKey: "dictationShortcutBindings")
        defaults.removeObject(forKey: "defaultPolishedInsertionVariant")
        defaults.removeObject(forKey: "applicationOutputPreferences")
        defaults.removeObject(forKey: "waveformStyle")
        let windowPreferences = probeModel()
        try require(!windowPreferences.keepsDictationWindowOpenOnAppSwitch, "App-switch auto-close must default on.")
        windowPreferences.setKeepsDictationWindowOpenOnAppSwitch(true)
        try require(probeModel().keepsDictationWindowOpenOnAppSwitch, "Keep-open must persist in the isolated profile.")
        windowPreferences.setKeepsDictationWindowOpenOnAppSwitch(false)
        try require(!probeModel().keepsDictationWindowOpenOnAppSwitch, "Auto-close must be restorable.")
        defaults.set("invalid", forKey: "keepDictationWindowOpenOnAppSwitch")
        let invalidWindowPreference = probeModel()
        try require(!invalidWindowPreference.keepsDictationWindowOpenOnAppSwitch && invalidWindowPreference.errorMessage != nil,
                    "Malformed window preferences must be explicit, not silently enable keep-open.")
        defaults.removeObject(forKey: "keepDictationWindowOpenOnAppSwitch")
        try checkInsertionDefaults(defaults)
        let model = probeModel()
        try require(!model.isTesting, "Preference checks require this probe's own defaults.")
        try require(!model.showsInitialWindow, "Ordinary launches must not automatically open the main window.")
        try require(model.dictationPlacement == .pointerWindow, "New users should follow the mouse window.")
        model.setDictationPlacement(.lastPosition)
        try require(
            defaults.string(forKey: "dictationWindowPlacement") == "lastPosition",
            "Placement was not persisted."
        )
        try require(probeModel().dictationPlacement == .lastPosition, "The saved placement was not restored.")
        model.setDictationPlacement(.pointerWindow)
        try require(probeModel().dictationPlacement == .pointerWindow, "Following the mouse was not restored.")
        defaults.set("unknown-fixture-value", forKey: "dictationWindowPlacement")
        try require(probeModel().dictationPlacement == .pointerWindow, "Unknown placement must use the default.")
        try require(model.defaultInsertionVariant == .english, "English must be the initial insertion preference.")
        model.setDefaultInsertionVariant(.chinese)
        let chineseDefault = probeModel()
        try require(chineseDefault.defaultInsertionVariant == .chinese
                    && chineseDefault.selectedInsertionVariant == .chinese,
                    "Chinese insertion preference and selection were not restored.")
        chineseDefault.showsPolishedResult = false
        try require(chineseDefault.selectedInsertionVariant == .original, "Polish OFF must insert the original.")
        chineseDefault.showsPolishedResult = true
        chineseDefault.selectResultForInsertion(.english)
        try require(chineseDefault.selectedInsertionVariant == .english
                    && chineseDefault.defaultInsertionVariant == .chinese,
                    "Selecting another card must not overwrite the default language.")
        try checkApplicationOutputPreferences(defaults)
        let cloudConfiguration = model.cloudText.settings
        model.setDefaultInsertionVariant(.original)
        let originalDefault = probeModel()
        try require(originalDefault.defaultInsertionVariant == .original
                    && originalDefault.selectedInsertionVariant == .original && !originalDefault.showsPolishedResult,
                    "Original must be a persisted global default, not rejected or converted to English.")
        let unlisted = DictationApplication(bundleIdentifier: "org.example.Unlisted", applicationName: "Unlisted")
        originalDefault.prepareResultSelection(for: unlisted)
        try require(originalDefault.selectedInsertionVariant == .original,
                    "Unlisted apps must inherit the global Original choice.")
        if let unlisted {
            originalDefault.setApplicationOutputPreference(.init(application: unlisted, variant: .chinese))
            originalDefault.prepareResultSelection(for: unlisted)
            try require(originalDefault.selectedInsertionVariant == .chinese,
                        "An explicit app choice must still override a global Original default.")
            originalDefault.resetApplicationOutputPreferences(bundleIdentifier: unlisted.bundleIdentifier)
        }
        try require(model.cloudText.settings == cloudConfiguration && model.cloudText.requestID == nil,
                    "Changing the global output default must not change cloud consent or issue a request.")
        try require(model.waveformStyle == .particles, "New users must start with the particle ribbon.")
        for style in WaveformStyle.allCases {
            model.setWaveformStyle(style)
            try require(probeModel().waveformStyle == style, "Waveform style was not restored.")
        }

        defaults.set("unknown", forKey: "waveformStyle")
        let invalidWaveform = probeModel()
        try require(invalidWaveform.waveformStyle == .particles && invalidWaveform.errorMessage != nil,
                    "Invalid waveform preferences must visibly fall back to particles.")
        defaults.removeObject(forKey: "waveformStyle")
        try require(model.dictationShortcut == .fn && model.dictationShortcutMode == .hold,
                    "Existing users must retain held Fn by default.")
        try require(model.setDictationShortcut(.fn, mode: .toggle), "Toggle preference could not be saved.")
        try require(probeModel().dictationShortcutMode == .toggle, "Toggle preference was not restored.")
        defaults.removeObject(forKey: "dictationShortcutBindings")
        let combination = DictationShortcut(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space")
        defaults.set(try JSONEncoder().encode(combination), forKey: "dictationShortcut")
        defaults.set("toggle", forKey: "dictationShortcutMode")
        let migrated = probeModel()
        try require(migrated.dictationShortcut == combination
                    && migrated.dictationShortcuts.count == 2
                    && migrated.dictationShortcuts.contains(where: { $0.shortcut.isFunctionKey }),
                    "Legacy shortcut migration must retain the old binding alongside Fn.")
        let multiple = [
            DictationShortcutBinding(shortcut: .fn),
            DictationShortcutBinding(
                shortcut: .init(keyCode: 61, modifiers: [], keyLabel: "Right Option"), mode: .toggle
            ),
            DictationShortcutBinding(
                shortcut: .init(keyCode: 79, modifiers: [], keyLabel: "F18"),
                mode: .fastHold, fastHoldDelay: .immediate
            )
        ]
        try require(migrated.setDictationShortcuts(multiple), "Multiple shortcut preferences could not be saved.")
        try require(probeModel().dictationShortcuts == multiple, "Multiple shortcuts were not restored.")
        defaults.set(Data("invalid".utf8), forKey: "dictationShortcutBindings")
        let invalid = probeModel()
        try require(invalid.dictationShortcut == .fn && invalid.errorMessage != nil,
                    "Invalid stored shortcuts must produce an explicit error and keep a safe default.")
        report("Placement preference defaults and round trips passed in the isolated probe domain.")
    }

    private static func checkInsertionDefaults(_ defaults: UserDefaults) throws {
        defaults.removeObject(forKey: "defaultInsertionRule")
        defaults.removeObject(forKey: "insertionApplicationRules")
        let model = probeModel()
        guard model.supportsReviewInsertion else { return }
        let ordinary = "org.example.DefaultRule"
        let overridden = "org.example.ExplicitRule"
        try require(model.defaultInsertionRule == .insert && model.insertionAccess(for: ordinary) == .allowed,
                    "Missing preferences must preserve the previous ordinary-app Insert default.")
        model.setDefaultInsertionRule(.copyOnly)
        let restored = probeModel()
        try require(restored.defaultInsertionRule == .copyOnly
                    && restored.insertionAccess(for: ordinary) == .copyOnly,
                    "The default application rule must persist and affect unlisted applications.")
        restored.setInsertionApplicationRule(
            .init(bundleIdentifier: ordinary, applicationName: "Editor", mode: .allow), confirmed: false
        )
        try require(restored.insertionMode(for: ordinary) == .defaultRule && restored.errorMessage != nil,
                    "Enabling an app against a Copy-only default must still require confirmation.")
        restored.setInsertionApplicationRule(
            .init(bundleIdentifier: ordinary, applicationName: "Editor", mode: .allow), confirmed: true
        )
        restored.setInsertionApplicationRule(
            .init(bundleIdentifier: overridden, applicationName: "Other", mode: .copyOnly), confirmed: false
        )
        restored.setDefaultInsertionRule(.insert)
        let changed = probeModel()
        try require(changed.insertionAccess(for: ordinary) == .allowed
                    && changed.insertionAccess(for: overridden) == .copyOnly
                    && changed.insertionAccess(for: "com.apple.Terminal") == .copyOnly
                    && changed.insertionAccess(for: "com.microsoft.teams2") == .copyOnly
                    && changed.insertionAccess(for: "com.apple.SecurityAgent") == .prohibited,
                    "Changing the default must preserve overrides, terminal/Teams opt-in and protected processes.")
        defaults.set(42, forKey: "defaultInsertionRule")
        let invalid = probeModel()
        try require(invalid.insertionApplicationRulesError != nil
                    && invalid.insertionAccess(for: ordinary) == .copyOnly,
                    "Corrupt default preferences must report an error and fail closed, even for explicit allowances.")
        invalid.resetInsertionApplicationRules(confirmed: true)
        let reset = probeModel()
        try require(reset.defaultInsertionRule == .insert && reset.insertionApplicationRules.isEmpty
                    && reset.insertionApplicationRulesError == nil,
                    "Reset must remove overrides and restore the legacy Insert default.")
        report("Application default: isolated persistence, overrides, restrictions, corrupt storage and reset passed.")
    }

    private static func checkApplicationOutputPreferences(_ defaults: UserDefaults) throws {
        guard let editor = DictationApplication(bundleIdentifier: "org.example.Editor", applicationName: "Editor"),
              let terminal = DictationApplication(bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal"),
              let chat = DictationApplication(bundleIdentifier: "org.example.Chat", applicationName: "Chat") else {
            throw Failure.assertion("Synthetic application identities were rejected.")
        }
        let model = probeModel()
        let settingsBefore = model.cloudText.settings
        model.prepareResultSelection(for: editor)
        try require(model.selectedInsertionVariant == .chinese, "New apps must use the global default.")
        try require(defaults.object(forKey: "applicationOutputPreferences") == nil,
                    "Programmatic default selection must not pin an app preference.")
        model.selectResultForInsertion(.english)
        model.prepareResultSelection(for: terminal)
        model.setShowsPolishedResult(false)
        model.prepareResultSelection(for: chat)
        model.selectResultForInsertion(.chinese)
        let restored = probeModel()
        for (application, variant) in [(editor, DictationResultVariant.english), (terminal, .original), (chat, .chinese)] {
            restored.prepareResultSelection(for: application)
            try require(restored.selectedInsertionVariant == variant
                        && restored.showsPolishedResult == (variant != .original),
                        "Each app must restore its own output; Original apps must start without polished cards.")
            restored.reviewedInsertion.reset("The target became unavailable.")
            try require(restored.dictationApplication == application,
                        "Target invalidation must not change the source application for output preferences.")
        }
        restored.prepareResultSelection(for: nil)
        restored.selectResultForInsertion(.original)
        try require(probeModel().applicationOutputPreferences.count == 3,
                    "An unbound dictation must not inherit or overwrite another app's preference.")
        restored.resetApplicationOutputPreferences(bundleIdentifier: terminal.bundleIdentifier)
        let reset = probeModel()
        reset.prepareResultSelection(for: terminal)
        try require(reset.selectedInsertionVariant == .chinese && reset.applicationOutputPreferences.count == 2,
                    "Resetting one app must restore global fallback and preserve the other apps.")
        try require(model.cloudText.settings == settingsBefore && model.cloudText.requestID == nil,
                    "Remembering output choices must not change cloud settings or issue requests.")
        let corrupt = Data("unreadable preferences".utf8)
        defaults.set(corrupt, forKey: "applicationOutputPreferences")
        let invalid = probeModel()
        invalid.prepareResultSelection(for: editor)
        invalid.selectResultForInsertion(.original)
        try require(invalid.applicationOutputPreferencesError != nil && invalid.errorMessage != nil
                    && defaults.data(forKey: "applicationOutputPreferences") == corrupt,
                    "Unreadable preferences must report an error and must not be overwritten.")
        invalid.resetApplicationOutputPreferences()
        try require(probeModel().applicationOutputPreferencesError == nil,
                    "Explicit reset must recover invalid preferences.")
        report("Per-app choices: isolated persistence, reset, original-target binding and unchanged cloud policy passed.")
    }

    private static func checkWaveformRendering() throws {
        try checkWaveformVisibility()
        let silence = WaveformHistory()
        let speech = WaveformSettings.previewHistory
        for style in WaveformStyle.allCases {
            var images: [Data] = []
            let started = ContinuousClock.now
            for history in [silence, speech] {
                let renderer = ImageRenderer(content: WaveformCanvas(style: style, history: history)
                    .frame(width: 640, height: 108).environment(\.colorScheme, .light))
                guard let image = renderer.cgImage,
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw Failure.assertion("Waveform \(style.title) did not render.")
                }
                images.append(data)
            }
            try require(images[0] != images[1], "\(style.title) did not respond to microphone levels.")
            report("Waveform \(style.title): silent/active rendering differs; two offscreen renders \(started.duration(to: .now)).")
        }
        let start = ContinuousClock.now
        var total = 0.0
        let presentation = WaveformPresentation(history: speech)
        for frame in 0..<1000 {
            for column in presentation.frame(at: Double(frame % 60) / 30).columns {
                total += column.amplitude
            }
        }
        try require(total.isFinite && total > 0, "Waveform frame benchmark must produce real geometry.")
        report("Waveform geometry: 1,000 frames \(start.duration(to: .now)); this does not measure onscreen GPU composition.")
    }

    private static func checkWaveformVisibility() throws {
        final class VisibilityWindow: NSWindow {
            var reportedVisible = false
            var reportedOcclusion: NSWindow.OcclusionState = []
            override var isVisible: Bool { reportedVisible }
            override var occlusionState: NSWindow.OcclusionState { reportedOcclusion }
        }
        let window = VisibilityWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 96),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        let observer = WaveformVisibilityObserver.Observer()
        var visibility: [Bool] = []
        observer.onChange = { visibility.append($0) }
        window.contentView = observer
        window.reportedVisible = true
        window.reportedOcclusion = [.visible]
        observer.setFrameSize(CGSize(width: 480, height: 96))
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        try require(visibility.last == true, "A waveform attached before layout must become animated once it has visible bounds.")
        window.reportedOcclusion = []
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        try require(visibility.last == false, "Occluded waveforms must pause.")
        window.reportedVisible = false
        WaveformVisibilityObserver.dismantleNSView(observer, coordinator: ())
        report("Waveform visibility: post-attachment sizing enables motion; occlusion pauses it without app-focus assumptions.")
    }

    private static func checkWaveformMotion() throws {
        var failures: [String] = []
        for style in WaveformStyle.allCases {
            var presentation = WaveformPresentation(history: WaveformSettings.previewHistory)
            var previous: [UInt8]?
            var frozen = 0
            var durations: [Double] = []
            for frame in 0..<60 {
                let time = Double(frame) / 30
                if frame.isMultiple(of: 3) { presentation.append(0.5 + 0.2 * sin(time * 7), at: time) }
                let started = ContinuousClock.now
                let pixels = try waveformPixels(style: style, frame: presentation.frame(at: time))
                let elapsed = started.duration(to: .now).components
                durations.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
                if let previous, pixels == previous { frozen += 1 }
                previous = pixels
                if frame == 0 && pixels[3] != 0 { failures.append("\(style.title) has an opaque background.") }
            }
            let quiet = try waveformPixels(style: style, frame: .silence)
            var noise = WaveformPresentation()
            for (index, level) in [0.01, 0.03, 0.02, 0.04].enumerated() { noise.append(level, at: Double(index) / 10) }
            if try waveformPixels(style: style, frame: noise.frame(at: 1)) != quiet {
                failures.append("\(style.title) animates initial low-level noise.")
            }
            if frozen > 5 { failures.append("\(style.title) repeats \(frozen)/59 active frames.") }
            let warm = durations.dropFirst(3).sorted()
            report("Motion \(style.title): frozen=\(frozen)/59, CPU offscreen median=\(warm[warm.count / 2])ms p95=\(warm[Int(Double(warm.count - 1) * 0.95)])ms.")
        }
        try require(failures.isEmpty, failures.joined(separator: " "))
    }

    private static func waveformPixels(
        style: WaveformStyle, frame: WaveformFrame
    ) throws -> [UInt8] {
        let width = 480, height = 96
        let renderer = ImageRenderer(content: WaveformCanvas(style: style, frame: frame)
            .frame(width: CGFloat(width), height: CGFloat(height)).environment(\.colorScheme, .light))
        guard let image = renderer.cgImage else { throw Failure.assertion("No waveform image.") }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw Failure.assertion("No waveform pixel context.") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    private static func checkOriginalFastPath() throws {
        guard let app = DictationApplication(bundleIdentifier: "org.example.RawEditor", applicationName: "Raw Editor") else {
            throw Failure.assertion("The synthetic app identity was rejected.")
        }
        let cloud = pendingCloudText()
        defer { cloud.reset() }
        let model = BlurtModel(cloudText: cloud)
        model.setApplicationOutputPreference(.init(application: app, variant: .original))
        model.prepareResultSelection(for: app)
        let record = TranscriptRecord(
            text: "Synthetic original is ready now.", kind: .finalized,
            deliveryStatus: .held, localeIdentifier: "en-US"
        )
        model.retainTranscriptReview(record)
        try require(model.selectedInsertionVariant == .original && !model.showsPolishedResult,
                    "An app remembering Original must show only the original, without pending polished cards.")
        try require(cloud.isProcessing && cloud.requestID == record.id && cloud.chineseReview == nil
                    && cloud.englishReview == nil && !model.isBusy && model.canCopyReview
                    && model.review?.text == record.text,
                    "The original must be ready while bilingual processing is pending.")
        let started = cloud.processingStartedAt
        model.setShowsPolishedResult(true)
        model.setShowsPolishedResult(false)
        try require(cloud.processingStartedAt == started && cloud.requestID == record.id
                    && model.canCopyReview && cloud.settings.enabled,
                    "Showing or hiding background results must not restart processing or block the original.")

        model.setApplicationOutputPreference(.init(application: app, variant: .chinese))
        let next = TranscriptRecord(
            text: "A second synthetic result.", kind: .finalized,
            deliveryStatus: .held, localeIdentifier: "en-US"
        )
        model.retainTranscriptReview(next)
        try require(model.showsPolishedResult && model.selectedInsertionVariant == .chinese
                    && cloud.requestID == next.id && cloud.preferredLanguage == .chinese,
                    "Apps preferring polished text must keep their existing asynchronous processing.")
        cloud.settings.enabled = false
        model.setApplicationOutputPreference(.init(application: app, variant: .original))
        model.retainTranscriptReview(record)
        try require(!cloud.isProcessing && cloud.requestID == nil && model.canCopyReview,
                    "Original-first mode must never enable cloud processing when consent is off.")
        report("Original-first: ready review during pending cloud processing, no toggle restart, and unchanged consent passed with no network or Keychain access.")
    }

    private static func pendingCloudText() -> CloudTextModel {
        let cloud = CloudTextModel(
            isTesting: false, service: CloudTextService(transport: PendingCloudTextTransport()),
            readKey: { _ in "synthetic-fixture-key" },
            writeKey: { _, _ in throw Failure.assertion("This fixture must not save credentials.") }
        )
        cloud.settings = CloudTextSettings()
        cloud.settings.enabled = true
        cloud.settings.openAIEnabled = true
        cloud.settings.openAIEndpoint = "https://fixture.openai.azure.com"
        cloud.settings.deployment = "fixture"
        return cloud
    }

    private static func recordingModel(_ name: String) throws -> BlurtModel {
        let id = UUID()
        var session = DictationSession(automaticDelivery: .disabled)
        try require(session.handle(.begin(requestID: id, target: nil, at: 0)) == .accepted,
                    "Synthetic recording must begin through the real session lifecycle.")
        let model = probeModel(session: session)
        let pressedAt = ProcessInfo.processInfo.systemUptime - 1
        model.beginStartupTiming(requestID: id, pressedAt: pressedAt, requestedAt: pressedAt + 0.05)
        model.handleSpeechEvent(.started(id, captureStartedAt: pressedAt + 0.8))
        model.handleSpeechEvent(.level(id, 0.6))
        if !name.hasSuffix("empty") {
            model.handleSpeechEvent(.draft(id, text: "A compact live transcript."))
        }
        if name.hasSuffix("warning") {
            model.handleSpeechEvent(.previewUnavailable(id, .inputEnded))
        }
        if name.hasSuffix("processing") { model.stopDictation(id) }
        try require(model.isShowingLiveDraft && !model.canCopyReview && !model.canInsertReview,
                    "Recording fixtures must exercise real read-only live-draft state without microphone capture.")
        return model
    }

    private static func probeModel(
        session: DictationSession = DictationSession(automaticDelivery: .disabled)
    ) -> BlurtModel {
        BlurtModel(cloudText: CloudTextModel(
            isTesting: true, service: CloudTextService(transport: PendingCloudTextTransport()),
            readKey: { _ in nil },
            writeKey: { _, _ in throw Failure.assertion("This fixture must not save credentials.") }
        ), session: session)
    }

    private static func checkResponsiveness() throws {
        var result: Result<Void, Error>?
        Task { @MainActor in
            do {
                try await checkCredentialResponsiveness()
                result = .success(())
            } catch {
                result = .failure(error)
            }
        }
        try waitFor(timeout: 10) { result != nil }
        try result?.get()
        try checkInputDelivery()
        report("Responsiveness: asynchronous fake credentials, cancellation, consent, original availability, and ordered fail-closed input delivery passed without Keychain, network, microphone or global event injection.")
    }

    private static func fixtureCloud(
        _ credentials: BlockingCredentialFixture, transport: CountingCloudTextTransport
    ) -> CloudTextModel {
        let cloud = CloudTextModel(
            isTesting: false, service: CloudTextService(transport: transport),
            readKey: { try await credentials.read($0) },
            writeKey: { credentials.save($0, provider: $1) }
        )
        cloud.settings = CloudTextSettings()
        cloud.settings.enabled = true
        cloud.settings.openAIEndpoint = "https://fixture.openai.azure.com"
        cloud.settings.deployment = "fixture"
        return cloud
    }

    private static func checkCredentialResponsiveness() async throws {
        let credentials = BlockingCredentialFixture()
        defer { credentials.release() }
        let transport = CountingCloudTextTransport()
        let cloud = fixtureCloud(credentials, transport: transport)
        defer { cloud.reset() }
        try require(cloud.checkingKeys == Set(CloudTextProvider.allCases),
                    "Initialization must report Checking rather than missing keys before the asynchronous read.")
        let model = BlurtModel(cloudText: cloud)
        let record = TranscriptRecord(
            text: "Synthetic original during a blocked credential read.", kind: .finalized,
            deliveryStatus: .held, localeIdentifier: "en-US"
        )
        model.retainTranscriptReview(record)
        model.setShowsPolishedResult(false)
        try await waitForAsync { credentials.calls >= 2 }
        var heartbeat = false
        Task { @MainActor in heartbeat = true }
        try await waitForAsync { heartbeat }
        try require(!credentials.ranOnMain && cloud.isProcessing && model.canCopyReview && !model.isBusy
                    && model.review?.text == record.text && model.selectedInsertionVariant == .original,
                    "Blocked credential reads must leave MainActor and the original review available.")
        model.setShowsPolishedResult(true)
        model.selectResultForInsertion(.chinese)
        try require(model.selectedInsertionVariant == .chinese && cloud.chineseReview == nil,
                    "An unavailable polished selection must not silently become Original.")
        cloud.cancel()
        credentials.release()
        try await waitForAsync { cloud.checkingKeys.isEmpty }
        try await Task.sleep(for: .milliseconds(20))
        try require(await transport.requests == 0 && !cloud.isProcessing && model.canCopyReview,
                    "Cancellation while awaiting credentials must never start a stale cloud request.")
        cloud.settings.enabled = false
        let reads = credentials.calls
        cloud.process(id: UUID(), text: "Synthetic consent-off fixture.")
        try await Task.sleep(for: .milliseconds(20))
        try require(await transport.requests == 0 && credentials.calls == reads && cloud.requestID == nil,
                    "Credential loading and retry must not enable cloud consent or transmit while disabled.")

        let replacementCredentials = BlockingCredentialFixture()
        defer { replacementCredentials.release() }
        let replacementTransport = CountingCloudTextTransport()
        let replacement = fixtureCloud(replacementCredentials, transport: replacementTransport)
        defer { replacement.reset() }
        replacement.process(id: UUID(), text: "Superseded fixture.")
        try await waitForAsync { replacementCredentials.calls >= 2 }
        let latest = UUID()
        replacement.process(id: latest, text: "Current fixture.", preferredLanguage: .chinese)
        try await waitForAsync { replacementCredentials.calls >= 3 }
        replacementCredentials.release()
        try await waitForAsync { !replacement.isProcessing && replacement.checkingKeys.isEmpty }
        let replacementRequests = await replacementTransport.requests
        let preferredChinese = await replacementTransport.preferredChinese
        try require(replacementRequests == 1 && preferredChinese,
                    "Only the latest credential wait may issue a request, retaining preferred-language order.")
        try require(replacement.requestID == latest && replacement.chineseReview?.requestID == latest
                    && replacement.englishReview?.requestID == latest && replacement.firstPreviewSeconds != nil,
                    "The surviving request must still stream and finalize both languages.")

        let verifyingCredentials = BlockingCredentialFixture()
        defer { verifyingCredentials.release() }
        let verifyingTransport = CountingCloudTextTransport()
        let verifying = fixtureCloud(verifyingCredentials, transport: verifyingTransport)
        verifying.settings.enabled = false
        let verification = Task { await verifying.verify(.openAI) }
        try await waitForAsync { verifyingCredentials.calls >= 2 }
        verification.cancel()
        verifyingCredentials.release()
        await verification.value
        try require(await verifyingTransport.requests == 0 && !verifying.settings.enabled,
                    "Cancelling explicit verification during a credential wait must not transmit or grant consent.")

        for fails in [false, true] {
            let saved = BlockingCredentialFixture(value: nil, fails: fails)
            defer { saved.release() }
            let savedCloud = fixtureCloud(saved, transport: CountingCloudTextTransport())
            try await waitForAsync { saved.calls == 1 }
            try require(savedCloud.saveKey("new-synthetic-key", provider: .openAI),
                        "The injected explicit credential save failed.")
            saved.release()
            try await waitForAsync { savedCloud.checkingKeys.isEmpty }
            try require(savedCloud.savedKeys.contains(.openAI) && savedCloud.keyStatusErrors[.openAI] == nil,
                        "A stale startup status or failure must not overwrite a newly saved key.")
        }
        let failing = BlockingCredentialFixture(fails: true)
        defer { failing.release() }
        let failingCloud = fixtureCloud(failing, transport: CountingCloudTextTransport())
        failing.release()
        try await waitForAsync { failingCloud.checkingKeys.isEmpty }
        try require(failingCloud.keyStatusErrors.count == CloudTextProvider.allCases.count,
                    "Credential status failures must be visible instead of reporting a missing key.")
    }

    private static func waitForAsync(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try require(condition(), "The asynchronous fixture did not settle before the deadline.")
    }

    private static func checkInputDelivery() throws {
        let thread = InputLoopThreadFixture()
        InputEventLoop.shared.performAndWait { thread.record() }
        InputEventLoop.shared.performAndWait { thread.record() }
        try require(thread.usedOneBackgroundThread, "Input work must use one dedicated thread, not MainActor.")
        var received: [ShortcutInputEvent] = []
        let delivery = ShortcutInputDelivery(receivesKeyDown: true) { received.append($0) }
        let queued = ShortcutInputEvent(kind: .flagsChanged, keyCode: 63, flags: 1 << 23, timestamp: 100)
        InputEventLoop.shared.performAndWait {
            delivery.enqueue(queued)
            delivery.cancel()
            delivery.enqueue(queued)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        try require(received.isEmpty && !delivery.isActive,
                    "Disabling must discard queued and late input before MainActor can act.")

        for cause in [ShortcutInputEvent.Kind.timeout, .disabledBySystem] {
            var failures: [ShortcutInputEvent.Kind] = []
            let stopped = ShortcutInputDelivery(receivesKeyDown: false) { failures.append($0.kind) }
            InputEventLoop.shared.performAndWait {
                stopped.enqueue(queued)
                stopped.enqueue(.init(kind: cause, keyCode: nil, flags: 0, timestamp: 101))
                stopped.enqueue(queued)
            }
            try require(!stopped.isActive, "Native disable must close the gate before MainActor resumes.")
            try waitFor { !failures.isEmpty }
            try require(failures == [cause], "Timeout and system disable must remain distinct and drop stale actions.")
            stopped.cancel()
        }

        let context = UUID()
        var taps = ShortcutDoubleTapState()
        var insertions = 0
        var times: [TimeInterval] = []
        let ordered = ShortcutInputDelivery(receivesKeyDown: false) { event in
            times.append(event.timestamp)
            if taps.changed(isDown: event.flags != 0, at: event.timestamp, contextID: context) {
                insertions += 1
            }
        }
        let spaced: [TimeInterval] = [100, 100.05, 101, 101.05]
        InputEventLoop.shared.performAndWait {
            for (index, time) in spaced.enumerated() {
                ordered.enqueue(.init(kind: .flagsChanged, keyCode: 63, flags: index.isMultiple(of: 2) ? 1 : 0,
                                      timestamp: time))
            }
        }
        try waitFor { times.count == 4 }
        try require(times == spaced && insertions == 0,
                    "A delayed input batch must preserve event times, never manufacturing a double tap.")
        InputEventLoop.shared.performAndWait {
            for (index, time) in [102.0, 102.05, 102.2, 102.25].enumerated() {
                ordered.enqueue(.init(kind: .flagsChanged, keyCode: 63, flags: index.isMultiple(of: 2) ? 1 : 0,
                                      timestamp: time))
            }
        }
        try waitFor { times.count == 8 }
        try require(insertions == 1, "A genuine timestamped double tap must remain functional.")
        ordered.cancel()
    }

    private static func checkPermissionGuide() throws {
        final class PanelSpy: PermissionGuidePanel {
            var presentations = 0
            override func orderFrontRegardless() { presentations += 1 }
        }
        let application = URL(fileURLWithPath: "/Applications/Blurt Local.app", isDirectory: true)
        let drag = PermissionAppDragView(applicationURL: application)
        try require(!drag.mouseDownCanMoveWindow,
                    "Dragging the app tile must not move its enclosing guide window instead.")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try require(pasteboard.writeObjects([drag.pasteboardWriter]),
                    "The app tile must write a native file URL.")
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true]) as? [URL]
        try require(urls == [application], "The drag must carry the actual application URL, including spaces.")
        @MainActor final class AccessFixture {
            var allowed = false
            var checks = 0
        }
        let access = AccessFixture()
        var opened: [URL] = []
        var errors: [String] = []
        var panels: [PanelSpy] = []
        let controller = PermissionGuideController(
            applicationURL: application,
            openSettings: { opened.append($0); return true },
            makePanel: {
                let panel = PanelSpy()
                panels.append(panel)
                return panel
            }
        )
        defer { controller.close() }
        let refresh: @MainActor () -> Bool = { access.checks += 1; return access.allowed }
        controller.show(.inputMonitoring, refresh: refresh, onError: { errors.append($0) })
        try require(panels.count == 1 && panels[0].presentations == 1 && opened.count == 1,
                    "An explicit request must show one guide and open its System Settings page.")
        try require(!panels[0].canBecomeKey && !panels[0].canBecomeMain,
                    "The drag guide must not steal focus from System Settings.")
        try require(!controller.state.authorized && access.checks >= 1,
                    "An opened settings page must not be mistaken for granted access.")
        controller.show(.insertion, refresh: refresh, onError: { errors.append($0) })
        try require(panels.count == 1 && panels[0].presentations == 2 && opened[0] != opened[1],
                    "Both permissions must reuse one guide and open their own Settings destinations.")
        access.allowed = true
        controller.refreshAccess()
        try require(controller.state.authorized, "Only a fresh permission check may mark access available.")
        controller.close()
        let closedChecks = access.checks
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        try require(access.checks == closedChecks && controller.panel == nil,
                    "Closing the guide must stop refresh work and release its window.")
        access.allowed = false
        controller.show(.inputMonitoring, refresh: refresh, onError: { errors.append($0) })
        try require(panels.count == 2 && !controller.state.authorized,
                    "Reopening must use fresh permission state, not the previous success.")
        try require(errors.isEmpty, "A successful guide presentation must not report errors.")
        panels[1].performClose(nil)
        try require(controller.panel == nil,
                    "The native close button must release the guide just like Done.")

        let rejected = PermissionGuideController(applicationURL: application, openSettings: { _ in false })
        rejected.show(.inputMonitoring, refresh: refresh, onError: { errors.append($0) })
        try require(errors.count == 1 && rejected.panel == nil,
                    "An unavailable Settings destination must report an error without a success-shaped guide.")
        let invalid = PermissionGuideController(applicationURL: URL(fileURLWithPath: "/tmp/not-an-app"))
        invalid.show(.insertion, refresh: refresh, onError: { errors.append($0) })
        try require(errors.count == 2 && invalid.panel == nil,
                    "A non-application process must not offer a misleading drag target.")
        report("Permission guidance: native file-URL drag, focus safety, shared lifecycle and truthful access passed.")
    }

    private static func checkVocabularySelection() async throws {
        let model = probeModel()
        await model.initialize()
        do {
            try require(await model.saveVocabulary(.init(term: "PersonalTerm")), "Save selection fixture.")
            let host = NSHostingView(rootView: VocabularyView(model: model))
            let bounds = NSRect(x: 0, y: 0, width: 1000, height: 600)
            let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.frame = bounds
            func settle() async throws {
                for _ in 0..<20 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
            func descendants(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap { descendants($0) }
            }
            func renderedText() throws -> String {
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw Failure.assertion("No selection fixture bitmap.")
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                guard let image = bitmap.cgImage else { throw Failure.assertion("No selection fixture image.") }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image).perform([request])
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            }
            try await settle()
            let tables = descendants(host).compactMap { $0 as? NSTableView }
                .sorted { $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX }
            guard let sidebar = tables.first, tables.count >= 2 else {
                throw Failure.assertion("The native fixture must expose sidebar and vocabulary tables.")
            }
            sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await settle()
            let selected = try renderedText()
            try require(selected.contains("PersonalTerm") && selected.contains("Edit")
                        && !selected.contains("Copy to personal"), "Selected Personal must expose editing controls.")
            sidebar.deselectAll(nil)
            try await settle()
            let cleared = try renderedText()
            report("Personal after clearing sidebar selection: \(cleared)")
            try require(cleared.contains("PersonalTerm") && cleared.contains("Edit")
                        && !cleared.contains("Copy to personal"),
                        "Clearing collection selection must not render personal words with read-only copy controls.")
            sidebar.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await settle()
            let summary = try renderedText()
            try require(summary.contains("Copy to personal") && !summary.contains("Edit"),
                        "The All enabled collection must keep its read-only summary controls.")
            sidebar.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            try await settle()
            let returned = try renderedText()
            try require(returned.contains("Edit") && !returned.contains("Copy to personal"),
                        "Returning to Personal must restore its normal controls.")
            await model.shutdown()
        } catch {
            await model.shutdown()
            throw error
        }
        report("Vocabulary selection: Personal controls remain consistent after sidebar deselection.")
    }

    private static func checkVocabularyPacks() async throws {
        let model = probeModel()
        await model.initialize()
        do {
            let original = VocabularyEntry(term: "Kubernetes", recognitionAliases: ["private observation"], isEnabled: false)
            try require(await model.saveVocabulary(original), "Save existing personal override.")
            let starter = try VocabularyPack.builtIn[0].portableFile()
            guard let directory = model.dataDirectory else { throw Failure.assertion("No fixture directory.") }
            let source = directory.appendingPathComponent("external.blurt-vocab.json")
            try VocabularyPackCodec.encodeJSON(starter).write(to: source)
            let loaded = try VocabularyPackCodec.read(source)
            let preview = try await model.previewVocabularyPack(loaded.document)
            try require(await model.importVocabularyPack(preview, enabled: false), "Import a disabled pack.")
            try require(model.enabledTermCount == 0 && model.vocabulary == [original],
                        "Import must not activate words or rewrite personal entries.")
            try require(await model.setVocabularyPackEnabled(id: starter.pack.id, enabled: true), "Enable imported pack.")
            try require(model.enabledTermCount == starter.entries.count - 1
                        && !model.vocabularyContextTerms.contains("Kubernetes")
                        && model.vocabularyContextTerms.contains("kubectl"),
                        "Speech context must use enabled pack terms with disabled personal overrides.")
            try require(model.personalVocabularyDraft(term: "KUBERNETES", aliases: ["replacement"]) == original,
                        "Copying a matching pack word must open the original personal entry unchanged.")
            let copied = model.personalVocabularyDraft(term: "kubectl", aliases: ["observation"])
            try require(copied.isEnabled && !model.vocabulary.contains { $0.id == copied.id },
                        "Copying must create a draft with current effectiveness, not save it immediately.")
            try require(model.packWillProvideDeletedTerm(original), "Deleting this override must warn about the pack fallback.")

            let shared = VocabularyPackExportRequest(entries: [
                .init(source: .personal(original.id), term: original.term,
                      recognitionAliases: original.recognitionAliases, isEnabled: false)
            ])
            let privateSafe = try shared.data(name: "Shared", includesAliases: false, asText: false)
            let exported = try VocabularyPackCodec.decodeJSON(privateSafe)
            try require(exported.entries[0].recognitionAliases.isEmpty
                        && !String(decoding: privateSafe, as: UTF8.self).contains(original.id.uuidString.lowercased()),
                        "Default sharing must exclude personal observations and local identifiers.")
            let optedIn = try VocabularyPackCodec.decodeJSON(shared.data(name: "Shared", includesAliases: true, asText: false))
            try require(optedIn.entries[0].recognitionAliases == original.recognitionAliases, "Explicit observation export must round-trip.")
            let forwarding = VocabularyPackExportRequest(pack: starter)
            try require(try VocabularyPackCodec.decodeJSON(
                forwarding.data(name: "Ignored", includesAliases: false, asText: false)
            ) == starter, "Forwarding must preserve the entire original publishing identity and content.")

            var updated = starter
            updated.pack.revision += 1
            updated.entries.removeLast()
            let stale = try await model.previewVocabularyPack(updated)
            try require(await model.saveVocabulary(.init(term: "AnotherPersonal")), "Mutate vocabulary after preview.")
            try require(!(await model.importVocabularyPack(stale, enabled: false)),
                        "An outdated preview must not be applied.")
            let fresh = try await model.previewVocabularyPack(updated)
            try require(await model.importVocabularyPack(fresh, enabled: false), "Fresh revision update must succeed.")
            try require(model.vocabularyPacks[0].isEnabled, "Updates must preserve the pack's local enabled state.")
            try require(await model.deleteVocabularyPack(id: starter.pack.id), "Delete imported pack.")
            try require(model.vocabulary.contains(original) && model.vocabularyPacks.isEmpty,
                        "Deleting the collection must preserve personal words and observations.")
            await model.shutdown()
        } catch {
            await model.shutdown()
            throw error
        }
        report("Vocabulary packs: external file preview, disabled import, speech context, personal overrides, safe export, stale update and delete passed.")
    }

    private static func checkVocabularyContextBudget() async throws {
        let model = probeModel()
        await model.initialize()
        do {
            model.setEngine(.qwen17B)
            let terms = (1...150).map { String(format: "FixtureTerm%03d", $0) }
            try require(await model.importVocabulary(terms: terms, enabled: true),
                        "Qwen vocabulary import must no longer stop at 100 enabled terms.")
            let disabled = VocabularyEntry(term: "ExtraFixture", isEnabled: false)
            try require(await model.saveVocabulary(disabled), "An extra disabled term must remain saveable.")
            await model.setVocabularyEnabled(disabled, enabled: true)
            try require(model.enabledTermCount == 151 && model.errorMessage == nil,
                        "Manual enabling must not retain the old 100-term save gate.")
            let context = try model.engine.vocabularyContextBudget.select(
                VocabularyStore.contextualStrings(from: model.vocabulary)
            )
            try require(context.terms.count == 151 && !context.isPartial,
                        "All 151 short Qwen hints must be used when they fit the byte budget.")
            try require(model.readyStatusTitle == "Ready to dictate",
                        "A ready model must not display the obsolete >100-enabled-phrase error.")
            let preview = try await model.previewVocabularyImport(terms: ["AddedFromDialog"], enabled: true)
            try require(preview.enabledCountAfterImport == 152 && VocabularyImportView.canImport(
                preview: preview, previewMatchesInput: true, isPreviewing: false, isImporting: false, isBusy: false
            ), "The import button's eligibility must not reject a valid preview above 100 enabled terms.")
            for state in [(false, false, false, false), (true, true, false, false),
                          (true, false, true, false), (true, false, false, true)] {
                try require(!VocabularyImportView.canImport(
                    preview: preview, previewMatchesInput: state.0,
                    isPreviewing: state.1, isImporting: state.2, isBusy: state.3
                ), "Stale previews and active operations must still disable import.")
            }
            try require(model.startDictation(presentWindow: true) == nil
                        && model.dictationStartFailure?.contains("terms") != true,
                        "The isolated profile may reject microphone capture, but not because of vocabulary count.")
            await model.shutdown()
        } catch {
            await model.shutdown()
            throw error
        }
        let silentID = UUID()
        var ended = DictationSession(automaticDelivery: .disabled)
        _ = ended.handle(.begin(requestID: silentID, target: nil, at: 0))
        _ = ended.handle(.prepared(requestID: silentID, at: 0))
        _ = ended.handle(.release(requestID: silentID, at: 0))
        try require(ended.handle(.finish(requestID: silentID, outcome: .noSpeech, at: 0)) == .accepted,
                    "The status fixture must represent a completed silent recording.")
        let silent = probeModel(session: ended)
        await silent.initialize()
        do {
            silent.setEngine(.qwen17B)
            try require(await silent.importVocabulary(terms: (1...151).map { "SilentFixture\($0)" }, enabled: true),
                        "The silent-recording fixture must have more than 100 enabled terms.")
            try require(silent.readyStatusTitle == "No speech detected",
                        "The no-speech outcome must not be hidden by an obsolete vocabulary warning.")
            await silent.shutdown()
        } catch {
            await silent.shutdown()
            throw error
        }
        let id = UUID()
        var session = DictationSession(automaticDelivery: .disabled)
        _ = session.handle(.begin(requestID: id, target: nil, at: 0))
        let recording = probeModel(session: session)
        let partial = try VocabularyContextBudget(maximumUTF8Bytes: 1).select(["A", "Long"])
        recording.handleSpeechEvent(.vocabularyContext(id, partial))
        let notice = recording.vocabularyContextNotice
        recording.handleSpeechEvent(.vocabularyContext(UUID(), try VocabularyContextBudget.apple.select([])))
        try require(notice?.contains("1 of 2") == true && recording.vocabularyContextNotice == notice,
                    "Partial coverage must be explicit and stale callbacks must not replace it.")
        report("Vocabulary: >100 enabled terms, complete bounded context and request-scoped coverage passed.")
    }

    private static func checkGeneratedHistory() async throws {
        func cloud(_ transport: DeferredCloudTextTransport) -> CloudTextModel {
            let value = CloudTextModel(
                isTesting: false, service: CloudTextService(transport: transport),
                readKey: { _ in "synthetic-fixture-key" },
                writeKey: { _, _ in throw Failure.assertion("History must not write credentials.") }
            )
            value.settings = CloudTextSettings()
            value.settings.enabled = true
            value.settings.openAIEndpoint = "https://fixture.openai.azure.com"
            value.settings.deployment = "fixture"
            return value
        }
        let transport = DeferredCloudTextTransport()
        let model = BlurtModel(cloudText: cloud(transport))
        await model.initialize()
        guard model.isTesting, let directory = model.dataDirectory else {
            throw Failure.assertion("A private temporary history directory is required.")
        }
        do {
            let original = TranscriptRecord(text: "Keep 30 seconds.")
            model.retainTranscriptReview(original)
            await transport.waitUntilRequested()
            try await waitForAsync { !model.isSavingHistory }
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            await transport.release()
            try await waitForAsync { !model.cloudText.isProcessing && !model.isSavingHistory }
            try require(model.hasUnsavedPolishedHistory && model.polishedHistoryError != nil
                        && !model.prepareToQuit(),
                        "A generated-history write failure must remain visible and protect the held result.")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            await model.retrySavePolishedHistory()
            let stored = try await HistoryStore(fileURL: directory.appendingPathComponent("history.json")).load()
            try require(!model.hasUnsavedPolishedHistory && stored.count == 1
                        && stored[0].text == original.text
                        && stored[0].polished?.english == "Keep thirty seconds.",
                        "Retry must attach complete generated text without replacing the recognition original.")
            model.cloudText.englishReview?.text = "An unsaved edit."
            let requests = await transport.requests
            try require(model.history[0].polished?.english == "Keep thirty seconds."
                        && requests == 1,
                        "Review edits and history retry must not rewrite snapshots or regenerate cloud text.")
            model.discardReview()
            await model.shutdown()
        } catch {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            await transport.release()
            await model.shutdown()
            throw error
        }
        let unsavedTransport = DeferredCloudTextTransport()
        let unsaved = BlurtModel(cloudText: cloud(unsavedTransport))
        await unsaved.initialize()
        guard unsaved.isTesting, let unsavedDirectory = unsaved.dataDirectory else {
            throw Failure.assertion("Raw-save retry requires its own temporary directory.")
        }
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: unsavedDirectory.path)
            unsaved.retainTranscriptReview(TranscriptRecord(text: "Retry both snapshots."))
            await unsavedTransport.waitUntilRequested()
            await unsavedTransport.release()
            try await waitForAsync { !unsaved.cloudText.isProcessing && !unsaved.isSavingHistory }
            try require(unsaved.hasUnsavedTranscript && unsaved.hasUnsavedPolishedHistory,
                        "A failed original write must retain both original and completed generated text.")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unsavedDirectory.path)
            await unsaved.retrySaveLatest()
            try require(!unsaved.hasUnsavedTranscript && !unsaved.hasUnsavedPolishedHistory
                        && unsaved.history.count == 1
                        && unsaved.history[0].polished?.english == "Keep thirty seconds.",
                        "Retrying the original must also finish the queued generated snapshot.")
            await unsaved.shutdown()
        } catch {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unsavedDirectory.path)
            await unsavedTransport.release()
            await unsaved.shutdown()
            throw error
        }
        let delayed = DeferredCloudTextTransport()
        let cleared = BlurtModel(cloudText: cloud(delayed))
        await cleared.initialize()
        cleared.retainTranscriptReview(TranscriptRecord(text: "Delete before cloud finishes."))
        await delayed.waitUntilRequested()
        try await waitForAsync { !cleared.isSavingHistory }
        await cleared.clearHistory()
        await delayed.release()
        try await Task.sleep(for: .milliseconds(50))
        try require(cleared.history.isEmpty && !cleared.hasUnsavedPolishedHistory,
                    "Late cloud completion must not recreate cleared history.")
        await cleared.shutdown()
        report("Generated history: complete snapshots, failed-write retry, edit isolation and no resurrection passed.")
    }

    private static func checkModelDiscovery() async throws {
        let transport = ModelCatalogTransportFixture()
        let cloud = CloudTextModel(
            isTesting: false, service: CloudTextService(transport: transport),
            readKey: { _ in "synthetic-fixture-key" },
            writeKey: { _, _ in throw Failure.assertion("Discovery must not write credentials.") }
        )
        cloud.settings = CloudTextSettings()
        cloud.settings.openAIEndpoint = "https://fixture.openai.azure.com"
        let configuration = cloud.settings
        try require(await transport.requests.isEmpty, "Constructing settings must not query the model catalog.")
        await cloud.readAvailableModels()
        try require(cloud.availableModels == ["gpt-5.4-mini", "gpt-chat-latest"]
                    && cloud.settings == configuration && !cloud.isVerifying,
                    "Explicit discovery must display the catalog without enabling processing or selecting a deployment.")
        let requests = await transport.requests
        try require(requests.count == 1 && requests[0].httpMethod == "GET" && requests[0].httpBody == nil,
                    "Discovery must issue exactly one metadata-only GET.")
        cloud.settings.openAIEndpoint = "https://other.openai.azure.com"
        try require(cloud.availableModels == nil, "A catalog from another endpoint must not remain visible.")

        let credentials = BlockingCredentialFixture()
        defer { credentials.release() }
        let blockedTransport = ModelCatalogTransportFixture()
        let changed = CloudTextModel(
            isTesting: false, service: CloudTextService(transport: blockedTransport),
            readKey: credentials.read,
            writeKey: { _, _ in throw Failure.assertion("Discovery must not write credentials.") }
        )
        changed.settings = configuration
        let read = Task { await changed.readAvailableModels() }
        try await waitForAsync { credentials.calls >= 2 }
        changed.settings.openAIEndpoint = "https://changed.openai.azure.com"
        credentials.release()
        await read.value
        try require(await blockedTransport.requests.isEmpty && changed.availableModels == nil
                    && !changed.isVerifying,
                    "Changing the endpoint while credentials load must prevent stale transmission and stale results.")
        report("Model discovery: explicit single GET, unchanged configuration, stale endpoint and credential safety passed.")
    }

    private static func checkBackgroundStartup() throws {
        let delegate = BlurtApplicationDelegate()
        let lifecycle: any NSApplicationDelegate = delegate
        let launched = Notification(name: NSApplication.didFinishLaunchingNotification, object: NSApp)
        lifecycle.applicationDidFinishLaunching?(launched)
        let ownedModel: BlurtModel? = delegate.model
        guard let model = ownedModel else {
            throw Failure.assertion("Background startup must own its model without first rendering a window or menu.")
        }
        try require(model.isTesting, "Startup probes must never start microphone or keyboard listeners.")
        try waitFor {
            model.isHistoryAvailable && model.isVocabularyAvailable && !model.isInitializing
        }
        lifecycle.applicationDidFinishLaunching?(launched)
        try require(delegate.model === model, "Opening UI must share the already initialized application model.")
        try require(NSApp.activationPolicy() == .prohibited
                    && NSApp.windows.allSatisfy { !$0.isVisible },
                    "Background initialization must not present or activate a window.")
        var result: Result<Void, Error>?
        Task {
            await model.shutdown()
            let cancelled = probeModel()
            let startup = Task { await cancelled.initialize() }
            startup.cancel()
            await startup.value
            let closed = probeModel()
            await closed.shutdown()
            await closed.initialize()
            let outcome: Result<Void, Error>
            do {
                try require(!cancelled.isHistoryAvailable && !cancelled.isInitializing
                            && !closed.isHistoryAvailable && !closed.isInitializing,
                            "Cancelled startup and shutdown models must not reopen storage or restart services.")
                outcome = .success(())
            } catch { outcome = .failure(error) }
            await cancelled.shutdown()
            result = outcome
        }
        try waitFor { result != nil }
        try result?.get()
        report("Background startup: model ownership and initialization without rendering a window or menu passed.")
    }

    private static func checkContinuousSpeechGuard() async throws {
        let detector = try SpeechPresenceDetector()
        var state: UInt64 = 123456789
        let noise: [Float] = (0..<48_000).map { _ in
            state = state &* 6364136223846793005 &+ 1
            return (Float(UInt32(truncatingIfNeeded: state >> 32)) / Float(UInt32.max) - 0.5) * 0.002
        }
        let hum = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 60 / 16_000)) * 0.003 }
        let recognizer = QwenSpeechRecognizer()
        let missingModel = URL(fileURLWithPath: "/nonexistent/Blurt-continuous-silence-fixture")
        for samples in [[Float](repeating: 0, count: 48_000), noise, hum] {
            try require(try await recognizer.transcribeContinuous(
                samples: samples, modelDirectory: missingModel, language: "Chinese"
            ) == nil, "Continuous silence/noise must not load ASR or generate text.")
        }
        var phase = 0.0
        var voice: [Double] = []
        let formants: [(Double, Double, Double)] = [(700, 100, 1), (1200, 140, 0.7), (2500, 220, 0.3)]
        for index in 0..<32_000 {
            let time = Double(index) / 16_000
            let fundamental = 135 + 12 * sin(2 * .pi * 2.7 * time)
            phase += 2 * .pi * fundamental / 16_000
            var sample = 0.0
            for harmonic in 1..<45 {
                let frequency = Double(harmonic) * fundamental
                let weight = formants.reduce(0.0) {
                    $0 + $1.2 * exp(-0.5 * pow((frequency - $1.0) / $1.1, 2))
                }
                sample += weight * sin(Double(harmonic) * phase) / sqrt(Double(harmonic))
            }
            let envelope = max(0, min(1, min(time / 0.04, (2 - time) / 0.04)))
                * (0.8 + 0.2 * sin(2 * .pi * 4 * time))
            voice.append(sample * envelope)
        }
        let peak = voice.map { abs($0) }.max() ?? 1
        let ordinary = voice.map { Float($0 / peak * 0.5) }
        try require(try detector.hasSpeech(inValidatedSamples: ordinary, allowsQuietSpeechBoost: false),
                    "Conservative continuous detection must still accept ordinary voiced input.")
        do {
            _ = try await recognizer.transcribeContinuous(
                samples: ordinary, modelDirectory: missingModel, language: "Chinese"
            )
            throw Failure.assertion("Continuous recognition must not disguise model-loading failures as silence.")
        } catch let error as CocoaError {
            try require(error.code == .fileNoSuchFile, "The original model-loading failure must be preserved.")
        }
        try require(try detector.hasSpeech(inValidatedSamples: ordinary.map { $0 * 0.02 }),
                    "Legacy shortcut detection must keep its quiet-speech behavior.")
        var foundBoostOnly = false
        for gain: Float in [0.02, 0.005, 0.001, 0.0002] {
            let quiet = ordinary.map { $0 * gain }
            if try detector.hasSpeech(inValidatedSamples: quiet),
               try !detector.hasSpeech(inValidatedSamples: quiet, allowsQuietSpeechBoost: false) {
                foundBoostOnly = true
                try require(try await recognizer.transcribeContinuous(
                    samples: quiet, modelDirectory: missingModel, language: "Chinese"
                ) == nil, "Continuous ASR must not admit a boost-only signal.")
                break
            }
        }
        try require(foundBoostOnly, "The fixture must exercise the separate amplified-only decision path.")
        await recognizer.unload()
        report("Continuous speech: original-level gating, no ASR on rejected signals, ordinary speech and unchanged shortcut quiet-speech behavior passed.")
    }

    private static func checkMeetingScroll() throws {
        var record = MeetingTranscript(modelIdentifier: "fixture", localeIdentifier: "en-US")
        func segment(_ index: Int, at start: Double? = nil, long: Bool = false) -> MeetingTranscriptSegment {
            .init(
                source: index.isMultiple(of: 2) ? .system : .microphone,
                startSeconds: start ?? Double(index * 8), endSeconds: (start ?? Double(index * 8)) + 4,
                text: "Synthetic transcript \(index). " + String(repeating: "More transcribed words. ", count: long ? 300 : 4)
            )
        }
        record.segments = [segment(0)]
        let host = NSHostingView(rootView: MeetingTranscriptList(record: record, isActive: true))
        let bounds = NSRect(x: 0, y: 0, width: 650, height: 240)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = bounds
        func settle() {
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        settle()
        guard var scroll = descendants(host).compactMap({ $0 as? NSScrollView }).first else {
            throw Failure.assertion("The real transcript list must expose its native scroll view.")
        }
        func bottomDistance() throws -> CGFloat {
            guard let document = scroll.documentView else { throw Failure.assertion("Missing transcript document.") }
            return document.isFlipped
                ? document.bounds.maxY - scroll.documentVisibleRect.maxY
                : scroll.documentVisibleRect.minY - document.bounds.minY
        }
        func requireLatest(_ scenario: String) throws {
            settle()
            let distance = try bottomDistance()
            report("Transcript \(scenario): \(distance) points below the visible viewport.")
            try require(distance <= 4, "Live transcript must show the newest content (\(scenario)); \(distance) points remain below the viewport.")
        }
        func scrollToTop() throws {
            guard let document = scroll.documentView else { throw Failure.assertion("Missing transcript document.") }
            scroll.contentView.scroll(to: NSPoint(
                x: 0, y: document.isFlipped ? document.bounds.minY
                    : max(document.bounds.minY, document.bounds.maxY - scroll.contentView.bounds.height)
            ))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
        }

        record.segments += (1..<4).map { segment($0) }
        host.rootView = MeetingTranscriptList(record: record, isActive: true)
        settle()
        try require((scroll.documentView?.bounds.height ?? 0) > scroll.contentView.bounds.height,
                    "The live fixture must overflow the viewport so missing auto-scroll is observable.")
        try requireLatest("new dual-source segments")

        record.segments += (4..<30).map { segment($0) }
        host.rootView = MeetingTranscriptList(record: record, isActive: true)
        try requireLatest("the original thirty-card scenario")

        try scrollToTop()
        record.segments.append(segment(30, at: 2))
        host.rootView = MeetingTranscriptList(record: record, isActive: true)
        try requireLatest("late segment inserted before the chronological tail")

        record.segments.append(segment(31, long: true))
        host.rootView = MeetingTranscriptList(record: record, isActive: true)
        try requireLatest("a final card taller than the viewport")

        record.segments.append(segment(32))
        host.rootView = MeetingTranscriptList(record: record, isActive: false)
        try requireLatest("final segment arriving as capture finishes")

        try scrollToTop()
        record.segments.append(segment(33))
        host.rootView = MeetingTranscriptList(record: record, isActive: false)
        settle()
        try require(try bottomDistance() > scroll.contentView.bounds.height,
                    "Refreshing a saved session must not force a historical reader to the bottom.")

        var reopened = MeetingTranscript(modelIdentifier: "fixture", localeIdentifier: "en-US")
        reopened.segments = record.segments
        host.rootView = MeetingTranscriptList(record: reopened, isActive: true)
        settle()
        guard let reopenedScroll = descendants(host).compactMap({ $0 as? NSScrollView }).first else {
            throw Failure.assertion("The reopened transcript must keep a native scroll view.")
        }
        scroll = reopenedScroll
        try requireLatest("opening an active session with existing text")

        var fresh = MeetingTranscript(modelIdentifier: "fixture", localeIdentifier: "en-US")
        host.rootView = MeetingTranscriptList(record: fresh, isActive: true)
        settle()
        guard let freshScroll = descendants(host).compactMap({ $0 as? NSScrollView }).first else {
            throw Failure.assertion("A new transcript must keep a native scroll view while listening.")
        }
        scroll = freshScroll
        fresh.segments = (0..<4).map { segment($0) }
        host.rootView = MeetingTranscriptList(record: fresh, isActive: true)
        try requireLatest("first results replacing the listening placeholder")

        fresh.processing = MeetingTranscriptProcessing()
        let utterance = UUID()
        let first = MeetingTranscriptSegment(
            source: .system, startSeconds: 0, endSeconds: 8, text: "Beginning of the same utterance.",
            utteranceID: utterance, boundary: .capacity
        )
        fresh.segments = [first]
        host.rootView = MeetingTranscriptList(record: fresh, isActive: true)
        settle()
        fresh.segments.append(.init(
            source: .system, startSeconds: 8, endSeconds: 16,
            text: String(repeating: "Continuing the same utterance. ", count: 100),
            utteranceID: utterance, boundary: .capacity
        ))
        try require(fresh.presentationSegments().count == 1 && fresh.presentationSegments().first?.id == first.id,
                    "Recognition batches must grow one stable paragraph rather than add eight-second cards.")
        host.rootView = MeetingTranscriptList(record: fresh, isActive: true)
        try requireLatest("an existing paragraph grows without adding a card")
        host.rootView = MeetingTranscriptList(record: fresh, isActive: true, includeOriginalSegments: true)
        try requireLatest("switching to original recognition batches")
        report("Meeting scrolling: live arrival, chronological insertion, long cards, final flush, reopening, grouped growth and history browsing passed without showing a window.")
    }

    private static func checkMeetingSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Blurt-MeetingTest-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let model = MeetingModel()
        await model.configure(directory: directory)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            var prepared = false
            model.start(modelIdentifier: "fixture", locale: "en-US", prepare: {
                prepared = true
                throw Failure.assertion("Preparation should not run when the initial checkpoint cannot be saved.")
            }, transcribe: { _ in throw Failure.assertion("No capture may start in this fixture.") })
            try await waitForAsync { !model.isActive }
            try require(!prepared && model.hasUnsavedText && model.error != nil,
                        "A failed initial checkpoint must prevent recording and retain retryable session state.")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            await model.retrySave()
            try require(!model.hasUnsavedText && model.records.count == 1
                        && model.records[0].state == .interrupted,
                        "Retry must save an honest interrupted session without opening audio devices.")
            try require(model.current?.processing?.cleansRepeatedFillers == false,
                        "A new meeting must not enable filler cleanup by default.")

            model.start(modelIdentifier: "fixture", locale: "en-US", prepare: {
                try await Task.sleep(for: .seconds(30))
            }, transcribe: { _ in throw Failure.assertion("Cancellation must prevent audio capture.") })
            try await waitForAsync { !model.isSaving && model.current?.state == .recording }
            model.stop()
            try await waitForAsync { !model.isActive }
            try require(model.current?.state == .interrupted && !model.hasUnsavedText,
                        "Stopping during preparation must save state and never begin a late capture.")

            try require(model.recordingSettings.save(savesAudio: true, days: "45"),
                        "A valid opt-in recording setting must save.")
            try require(model.optimizationSettings.save(removesRepeatedFillers: true),
                        "Filler cleanup must require an explicit settings change.")
            model.start(modelIdentifier: "fixture", locale: "en-US", prepare: {
                try await Task.sleep(for: .seconds(30))
            }, transcribe: { _ in throw Failure.assertion("Cancellation must prevent audio capture.") })
            try await waitForAsync { !model.isSaving && model.current?.state == .recording }
            try require(model.recordingSettings.save(savesAudio: false, days: "2"),
                        "Settings changes during preparation must be accepted for the next session.")
            try require(model.optimizationSettings.save(removesRepeatedFillers: false),
                        "Optimization preference changes must apply only to future sessions.")
            try require(model.current?.processing?.cleansRepeatedFillers == true,
                        "Changing the preference must not silently change a current session's cleanup policy.")
            try require(model.current?.recording?.retentionDays == 45,
                        "Changing preferences must not mutate the active session's recording/retention snapshot.")
            model.stop()
            try await waitForAsync { !model.isActive }
            try require(model.current?.recording?.isFinalized == true && !model.hasUnsavedText,
                        "Cancelling before capture must finalize an honest empty recording without blocking Quit.")
            try require(!FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("MeetingRecordings").path
            ), "No archive may be created when preparation is cancelled before capture.")

            var interrupted = MeetingTranscript(modelIdentifier: "fixture", localeIdentifier: "en-US")
            interrupted.recording = MeetingRecording(retentionDays: 30)
            let store = MeetingTranscriptStore(fileURL: directory.appendingPathComponent("meetings.json"))
            _ = try await store.save(interrupted)
            let writer = Process()
            writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            writer.arguments = ["--meeting-unclean-writer", directory.path, interrupted.id.uuidString]
            writer.standardOutput = FileHandle.nullDevice
            try writer.run()
            writer.waitUntilExit()
            try require(writer.terminationStatus == 0, "The synthetic writer must terminate without closing its CAF.")
            let relaunched = MeetingModel()
            await relaunched.configure(directory: directory)
            relaunched.selectedID = interrupted.id
            try require(relaunched.selected?.state == .interrupted
                        && relaunched.selected?.recording?.isFinalized == true
                        && relaunched.selected?.recording?.tracks.count == 1,
                        "Relaunch must recover CAF audio after abrupt process exit without a final JSON checkpoint.")

            let suite = "BlurtRecordingSettingsProbe-\(UUID())"
            guard let defaults = UserDefaults(suiteName: suite) else { throw Failure.assertion("No test defaults.") }
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = MeetingRecordingSettings(defaults: defaults)
            try require(!settings.preferences.savesAudio && settings.preferences.retentionDays == 30,
                        "Fresh recording settings must be off with a 30-day default.")
            try require(settings.save(savesAudio: true, days: "60"), "Valid settings must persist.")
            let restored = MeetingRecordingSettings(defaults: defaults)
            try require(restored.preferences == settings.preferences, "Recording settings must survive relaunch.")
            try require(!settings.save(days: "0") && settings.error != nil
                        && settings.preferences.retentionDays == 60,
                        "Invalid retention must be visible and must not overwrite the saved policy.")
            let optimization = MeetingOptimizationSettings(defaults: defaults)
            try require(!optimization.preferences.removesRepeatedFillers,
                        "Fresh optimization settings must be off.")
            try require(optimization.save(removesRepeatedFillers: true), "The opt-in must persist.")
            let restoredOptimization = MeetingOptimizationSettings(defaults: defaults)
            try require(restoredOptimization.preferences.removesRepeatedFillers,
                        "The optimization preference must survive relaunch.")
            defaults.set(Data("broken".utf8), forKey: MeetingOptimizationPreferences.storageKey)
            let invalidOptimization = MeetingOptimizationSettings(defaults: defaults)
            try require(!invalidOptimization.isAvailable && invalidOptimization.error != nil,
                        "Invalid stored optimization settings must be explicit, not silently replaced.")
            try FileManager.default.removeItem(at: directory)
        } catch {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            model.stop()
            try FileManager.default.removeItem(at: directory)
            throw error
        }
        report("Meeting session: cancellation, checkpoint retry, recording preference snapshots, persistence and audio recovery passed.")
    }

    private static func checkStartupTiming() throws {
        let pressedAt = ProcessInfo.processInfo.systemUptime - 2
        func preparing(_ id: UUID) throws -> BlurtModel {
            var session = DictationSession(automaticDelivery: .disabled)
            try require(session.handle(.begin(requestID: id, target: nil, at: 0)) == .accepted,
                        "Timing fixture must use a real preparing session.")
            let model = probeModel(session: session)
            model.beginStartupTiming(requestID: id, pressedAt: pressedAt, requestedAt: pressedAt + 0.05)
            return model
        }
        let id = UUID()
        let model = try preparing(id)
        model.handleSpeechEvent(.started(UUID(), captureStartedAt: pressedAt + 0.5))
        try require(model.startupTiming?.totalMilliseconds == nil, "Stale callbacks must not publish timing.")
        model.handleSpeechEvent(.started(id, captureStartedAt: pressedAt + 0.682))
        try require(model.isRecording && abs((model.startupTiming?.totalMilliseconds ?? -1) - 682) < 0.001,
                    "The visible measurement must use actual capture time, not delayed UI callback time.")
        model.stopDictation(id)
        try require(model.startupTiming?.totalMilliseconds != nil, "The measured value must survive release.")
        _ = model.startDictation()
        try require(model.startupTiming == nil, "Even a blocked new attempt must not display the old latency.")

        let cancelledID = UUID()
        let cancelled = try preparing(cancelledID)
        cancelled.cancelDictation()
        cancelled.handleSpeechEvent(.started(cancelledID, captureStartedAt: pressedAt + 0.682))
        try require(!cancelled.isRecording && cancelled.startupTiming?.totalMilliseconds == nil,
                    "A cancelled startup must not gain a successful timing from a late callback.")

        let invalidID = UUID()
        let invalid = try preparing(invalidID)
        invalid.handleSpeechEvent(.started(invalidID, captureStartedAt: pressedAt - 1))
        try require(invalid.isRecording && invalid.startupTiming == nil && invalid.startupTimingUnavailable,
                    "Invalid timing must be explicit without blocking otherwise valid recording.")
        report("Startup timing: original-event propagation, actual capture endpoint, stale/cancel guards and retention passed.")
    }

    private static func checkMeetingDock() async throws {
        final class WindowSpy: NSWindow {
            var frontRequests = 0
            var minimized = false
            var restores = 0
            override var isVisible: Bool { false }
            override var isMiniaturized: Bool { minimized }
            override func makeKeyAndOrderFront(_ sender: Any?) { frontRequests += 1 }
            override func deminiaturize(_ sender: Any?) { minimized = false; restores += 1 }
        }
        var policies: [NSApplication.ActivationPolicy] = []
        var policiesAtActivation: [NSApplication.ActivationPolicy?] = []
        let presentation = ApplicationWindowPresentation(setActivationPolicy: {
            policies.append($0)
            return true
        }, activateApplication: { policiesAtActivation.append(policies.last) })
        let window = WindowSpy(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        var creations = 0
        let controller = MeetingWindowController(presentation: presentation, makeWindow: {
            creations += 1
            return window
        })
        let application = BlurtApplicationDelegate(presentation: presentation, meetingWindow: controller)
        let delegate: any NSApplicationDelegate = application
        try require(delegate.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) == true,
                    "Without a transcription window, reopening must preserve the normal main-window behavior.")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Blurt-MeetingDock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let meeting = application.model.meeting
        await meeting.configure(directory: directory)
        meeting.start(
            modelIdentifier: "Synthetic Qwen", locale: "en-US",
            prepare: { try await Task.sleep(for: .seconds(60)) },
            transcribe: { _ in throw Failure.assertion("The Dock probe must not capture audio.") }
        )
        defer { meeting.stop() }
        try require(meeting.isActive, "The fixture must have a live transcription session.")
        controller.show(model: meeting, start: {})
        try require(policies.last == .regular && policiesAtActivation.last == .regular,
                    "Record + Transcribe must show the Dock icon before activating its window.")
        for hasVisibleWindows in [true, false] {
            window.minimized = true
            meeting.selectedID = nil
            let previousFronts = window.frontRequests
            let defaultReopen = delegate.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: hasVisibleWindows)
            try require(defaultReopen == false && window.frontRequests == previousFronts + 1 && !window.minimized,
                        "A Dock click must restore the same transcript even when another Blurt window is visible.")
            try require(meeting.isActive && meeting.selectedID == meeting.current?.id,
                        "Reopening must display the current transcript without restarting or stopping capture.")
        }
        try require(creations == 1 && window.restores == 2, "Reopening must reuse and deminiaturize the same window.")
        let main = WindowSpy(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        application.navigation.attach(main)
        application.navigation.showDictate {}
        await Task.yield()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: main)
        try require(policies.last == .regular, "Closing the main window must not hide an open transcription from Dock.")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try require(meeting.phase == .preparing && policies.last == .regular,
                    "Switching applications must leave transcription and its Dock entry intact.")
        application.navigation.showSettings {}
        try require(controller.windowShouldClose(window), "Closing the transcript must retain its normal stop behavior.")
        window.close()
        try await waitForAsync { !meeting.isActive }
        try require(policies.last == .regular, "Closing transcription must not hide an open main window from Dock.")
        try require(delegate.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: true) == true,
                    "A stopped, closed transcript must not hijack normal Dock reopen.")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: main)
        try require(policies.last == .accessory, "Closing the last ordinary window must restore menu-bar-only mode.")
        controller.show(model: meeting, start: {})
        try require(policies.last == .regular && creations == 1, "Session history must reopen the cached transcript window.")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try require(policies.last == .accessory, "Closing reopened history must release its Dock entry.")
        try require(NSApp.activationPolicy() == .prohibited && NSApp.windows.allSatisfy { !$0.isVisible },
                    "The Dock probe must remain offscreen and never activate the actual test app.")
        report("Transcription Dock: visibility, active transcript restore, minimization, shared main-window lifetime and close/reopen passed.")
    }

    private static func checkSettingsPresentation() throws {
        final class WindowSpy: NSWindow {
            var frontRequests = 0
            var minimized = false
            var restores = 0
            var key = false
            var simulatedVisible = false
            var simulatedSheet: NSWindow?
            override var isVisible: Bool { simulatedVisible }
            override var isKeyWindow: Bool { key }
            override var isMiniaturized: Bool { minimized }
            override var attachedSheet: NSWindow? { simulatedSheet }
            override func makeKeyAndOrderFront(_ sender: Any?) { frontRequests += 1 }
            override func deminiaturize(_ sender: Any?) { minimized = false; restores += 1 }
        }
        var activations = 0
        var sceneRequests = 0
        var policies: [NSApplication.ActivationPolicy] = []
        var policiesAtActivation: [NSApplication.ActivationPolicy?] = []
        let presenter = MainWindowNavigation(setActivationPolicy: {
            policies.append($0)
            return true
        }, activateApplication: {
            activations += 1
            policiesAtActivation.append(policies.last)
        })
        let window = WindowSpy(contentRect: CGRect(x: 0, y: 0, width: 880, height: 640),
                               styleMask: [.titled], backing: .buffered, defer: false)
        presenter.selection = .history
        presenter.showSettings { sceneRequests += 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        try require(activations == 1 && sceneRequests == 1, "Settings must activate the app and request its one scene.")
        try require(policies == [.regular] && policiesAtActivation == [.regular],
                    "Opening the main window must enter the Dock before activating the application.")
        try require(presenter.selection == .settings(.shortcuts),
                    "Menu Settings must navigate the main window from its current page to Shortcuts.")
        presenter.attach(window)
        try waitFor { window.frontRequests >= 1 }
        try require(window.level == .floating && activations == 2,
                    "An asynchronously created Settings window must become key and move above the dictation panel.")
        try require(window.titleVisibility == .visible,
                    "Settings must show its title in the existing native toolbar.")
        window.simulatedSheet = NSWindow()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try require(window.level == .floating, "Settings must not fall behind dictation when its own sheet takes focus.")
        window.simulatedSheet = nil
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try require(window.level == .normal, "Settings must not stay always-on-top after focus moves elsewhere.")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try require(window.level == .floating, "Refocusing Settings must raise it above the dictation panel again.")
        window.minimized = true
        let policiesBeforeMinimizing = policies
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        try require(policies == policiesBeforeMinimizing,
                    "A minimized main window must keep its Dock entry so it can be restored.")
        let initialFrontRequests = window.frontRequests
        presenter.selection = .settings(.permissions)
        presenter.showSettings { sceneRequests += 1 }
        try waitFor { window.frontRequests > initialFrontRequests }
        try require(window.restores == 1 && sceneRequests == 2,
                    "Repeated Settings requests must restore and raise the same window.")
        try require(presenter.selection == .settings(.shortcuts),
                    "Repeated menu requests must select the default settings page in the same main window.")
        window.minimized = true
        let beforeOpenBlurt = window.frontRequests
        presenter.showDictate { sceneRequests += 1 }
        try require(presenter.selection == .dictate,
                    "Open Blurt must return to Dictate instead of reopening the last settings page.")
        try waitFor { window.frontRequests > beforeOpenBlurt }
        try require(window.restores == 2 && sceneRequests == 3,
                    "Open Blurt must restore the existing main window, not create a settings window.")
        try require(window.level == .normal, "Leaving settings must restore normal main-window ordering.")
        try require(window.titleVisibility == .visible,
                    "Leaving settings must preserve the native titles used by other main-window pages.")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try require(window.level == .normal, "Ordinary main-window navigation must not become always-on-top.")
        window.key = true
        presenter.selection = .settings(.appearance)
        try require(window.level == .floating,
                    "Selecting settings in the active main sidebar must also rise above the dictation panel.")
        presenter.selection = .history
        try require(window.level == .normal, "Returning to History must restore normal window ordering.")
        try require(policies.allSatisfy { $0 == .regular },
                    "Dictate, History, Vocabulary and settings share one main-window Dock lifetime.")
        let otherWindow = NSPanel()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: otherWindow)
        try require(policies.last == .regular, "Closing a popup must not hide an open main window from the Dock.")
        window.key = false
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try require(window.level == .normal, "Settings must return to normal level when another app is activated.")
        try require(!window.isVisible, "The presentation regression must not show native windows.")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try require(policies.last == .accessory,
                    "Closing the main window must return to menu-bar-only mode.")
        for cycle in 1...4 {
            let frontBeforeReopen = window.frontRequests
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            presenter.showSettings {}
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            try require(window.frontRequests == frontBeforeReopen,
                        "A closed cached window must wait for the requested scene to actually reappear.")
            window.simulatedVisible = true
            NotificationCenter.default.post(
                name: cycle.isMultiple(of: 2) ? NSWindow.didChangeOcclusionStateNotification
                    : NSWindow.didBecomeKeyNotification,
                object: window
            )
            try waitFor { window.frontRequests > frontBeforeReopen }
            window.simulatedVisible = false
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            try require(policies.last == .accessory,
                        "Closing cached main window on reopen cycle \(cycle) must hide Dock without a new attach callback.")
        }
        let replacement = WindowSpy(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        let closedFrontRequests = window.frontRequests
        presenter.showSettings { sceneRequests += 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        try require(window.frontRequests == closedFrontRequests,
                    "Waiting for asynchronous scene recreation must not resurrect the closed old window.")
        presenter.attach(replacement)
        try waitFor { replacement.frontRequests >= 1 }
        try require(window.frontRequests == closedFrontRequests,
                    "Recreating the Settings scene must not reopen the discarded old window.")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        try require(policies.last == .regular, "A stale close must not hide a replacement main window's Dock entry.")
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: replacement)
        try require(policies.last == .accessory, "Closing the replacement main window must hide the Dock entry.")
        let routes = MainWindowNavigation(setActivationPolicy: { _ in true }, activateApplication: {})
        for page in SettingsPage.allCases {
            routes.selection = .settings(page)
            routes.showDictate {}
            try require(routes.selection == .dictate, "Open Blurt retained the \(page.rawValue) destination.")
            routes.showSettings {}
            try require(routes.selection == .settings(.shortcuts), "Settings must retain its distinct destination.")
        }
        var hostedPolicies: [NSApplication.ActivationPolicy] = []
        let hostedNavigation = MainWindowNavigation(setActivationPolicy: {
            hostedPolicies.append($0)
            return true
        }, activateApplication: {})
        let hostedWindow = WindowSpy(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 720),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        hostedWindow.isReleasedWhenClosed = false
        hostedWindow.identifier = NSUserInterfaceItemIdentifier("main")
        let hostedView = NSHostingView(rootView: ContentView(model: probeModel(), navigation: hostedNavigation))
        hostedWindow.contentView = hostedView
        hostedView.frame = CGRect(x: 0, y: 0, width: 1000, height: 720)
        hostedView.layoutSubtreeIfNeeded()
        hostedNavigation.showSettings {}
        try waitFor { hostedWindow.frontRequests > 0 }
        let backdrop = NSWindow(
            contentRect: hostedWindow.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        try require(!backdrop.canBecomeKey && !backdrop.canBecomeMain,
                    "The decorative-window fixture must not be a main application window.")
        hostedNavigation.attach(backdrop)
        hostedWindow.close()
        try waitFor { hostedPolicies.last == .accessory }
        try require(NSApp.activationPolicy() == .prohibited,
                    "Dock lifecycle probes must not change the test process's real activation policy.")
        report("Unified Settings presentation: repeated cached-window Dock lifetime, delayed replacement, miniaturization and ordering passed.")
    }

    private static func checkShortcutRegistration() throws {
        let capture = ShortcutCaptureView.CaptureView()
        var captured: [DictationShortcut] = []
        capture.onCapture = { captured.append($0) }
        guard let chord = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option],
            timestamp: 0, windowNumber: 0, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ), let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 53
        ) else { throw Failure.assertion("Could not construct local recorder input.") }
        capture.keyDown(with: chord)
        capture.keyDown(with: escape)
        for (code, flags) in [(UInt16(61), UInt((1 << 19) | 0x40)), (UInt16(63), UInt(1 << 23))] {
            guard let event = NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            ) else { throw Failure.assertion("Could not construct a local modifier event.") }
            capture.flagsChanged(with: event)
        }
        try require(captured == [
            DictationShortcut(keyCode: 49, modifiers: [.control, .option], keyLabel: "Space"),
            DictationShortcut(keyCode: 53, modifiers: [], keyLabel: "Escape"),
            DictationShortcut(keyCode: 61, modifiers: [], keyLabel: "Right Option"),
            .fn
        ], "Shortcut recorder must capture Escape, a standalone special key and Fn.")
        let combination = DictationShortcut(
            keyCode: 80, modifiers: [.control, .option, .command], keyLabel: "F19"
        )
        let request = UUID()
        var starts = 0
        var stops: [UUID] = []
        var cancellations: [UUID] = []
        var errors: [String] = []
        let shortcut = GlobalPushToTalk(
            shortcut: combination, mode: .toggle,
            onPress: { _ in starts += 1; return request },
            onRelease: { stops.append($0) },
            onCancel: { cancellations.append($0) },
            onMonitoringStopped: { errors.append($0) }
        )
        defer { shortcut.disable() }
        try shortcut.enable()
        try require(shortcut.isEnabled, "Custom shortcut was not registered.")
        let conflicting = GlobalPushToTalk(
            shortcut: combination, onPress: { _ in nil }, onRelease: { _ in },
            onCancel: { _ in }, onMonitoringStopped: { errors.append($0) }
        )
        defer { conflicting.disable() }
        var rejected = false
        do { try conflicting.enable() } catch { rejected = true }
        try require(rejected && !conflicting.isEnabled, "A reserved combination must be rejected.")

        var secondStarts = 0
        let second = GlobalPushToTalk(
            shortcut: .init(keyCode: 79, modifiers: [.control, .option, .command], keyLabel: "F18"),
            mode: .toggle, onPress: { _ in secondStarts += 1; return UUID() },
            onRelease: { _ in }, onCancel: { _ in }, onMonitoringStopped: { errors.append($0) }
        )
        defer { second.disable() }
        try second.enable()
        try require(second.registrationID != shortcut.registrationID, "Bindings require distinct native IDs.")
        let singleKey = GlobalPushToTalk(
            shortcut: .init(keyCode: 90, modifiers: [], keyLabel: "F20"),
            mode: .toggle, onPress: { _ in nil }, onRelease: { _ in },
            onCancel: { _ in }, onMonitoringStopped: { errors.append($0) }
        )
        defer { singleKey.disable() }
        try singleKey.enable()
        try require(singleKey.isEnabled, "An unmodified special key must register.")

        func send(
            _ kind: UInt32, to target: GlobalPushToTalk,
            at timestamp: TimeInterval? = nil, drain: Bool = true
        ) throws {
            var event: EventRef?
            try require(CreateEvent(nil, OSType(kEventClassKeyboard), kind,
                                    timestamp ?? GetCurrentEventTime(), 0, &event) == noErr,
                        "Could not create an isolated hotkey event.")
            guard let event else { throw Failure.assertion("Hotkey event is missing.") }
            defer { ReleaseEvent(event) }
            var identifier = EventHotKeyID(signature: 0x426C7274, id: target.registrationID)
            try require(SetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size, &identifier
            ) == noErr, "Could not attach the hotkey identity.")
            try require(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr,
                        "The registered application callback did not handle its event.")
            if drain { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        }

        try send(UInt32(kEventHotKeyPressed), to: second)
        try send(UInt32(kEventHotKeyReleased), to: second)
        try require(secondStarts == 1 && starts == 0, "One binding activated another binding.")
        try send(UInt32(kEventHotKeyPressed), to: shortcut)
        try send(UInt32(kEventHotKeyPressed), to: shortcut)
        try send(UInt32(kEventHotKeyReleased), to: shortcut)
        try require(starts == 1 && stops.isEmpty, "Toggle must ignore repeats and key release.")
        try send(UInt32(kEventHotKeyPressed), to: shortcut)
        try require(stops == [request], "Second press did not finish its recording.")
        try send(UInt32(kEventHotKeyReleased), to: shortcut)
        try send(UInt32(kEventHotKeyPressed), to: shortcut)
        shortcut.disable()
        try require(cancellations == [request], "Disabling must cancel the owned recording.")
        try require(errors.isEmpty, "Shortcut cleanup reported errors: \(errors)")
        try require(!shortcut.isEnabled, "Shortcut registration was not removed.")
        var closes = 0
        var unwantedStarts = 0
        let closeShortcut = GlobalPushToTalk(
            shortcut: .init(keyCode: 64, modifiers: [.control, .option, .command], keyLabel: "F17"),
            mode: .hold,
            interceptPress: { closes += 1; return true },
            onPress: { _ in unwantedStarts += 1; return UUID() },
            onRelease: { _ in }, onCancel: { _ in }, onMonitoringStopped: { errors.append($0) }
        )
        defer { closeShortcut.disable() }
        try closeShortcut.enable()
        try send(UInt32(kEventHotKeyPressed), to: closeShortcut)
        try send(UInt32(kEventHotKeyPressed), to: closeShortcut)
        try require(closes == 1 && unwantedStarts == 0,
                    "Close interception must run immediately and ignore key repeat.")
        try send(UInt32(kEventHotKeyReleased), to: closeShortcut)
        try send(UInt32(kEventHotKeyPressed), to: closeShortcut)
        try require(closes == 2 && unwantedStarts == 0, "Close interception did not rearm on release.")
        @MainActor final class PhysicalKeyState {
            var down = true
        }
        let physical = PhysicalKeyState()
        var delayedStarts = 0
        var forwardedPress: TimeInterval?
        let delayedHold = GlobalPushToTalk(
            shortcut: .init(keyCode: 113, modifiers: [.control, .option, .command], keyLabel: "F15"),
            onPress: { pressedAt in forwardedPress = pressedAt; delayedStarts += 1; return UUID() },
            onRelease: { _ in }, onCancel: { _ in },
            onMonitoringStopped: { errors.append($0) },
            physicalKeyState: { physical.down }
        )
        defer { delayedHold.disable() }
        try delayedHold.enable()
        let oldPress = GetCurrentEventTime() - 0.3
        try send(UInt32(kEventHotKeyPressed), to: delayedHold, at: oldPress, drain: false)
        try waitFor(timeout: 0.15) { delayedStarts == 1 }
        try require(forwardedPress.map { abs($0 - oldPress) < 0.000001 } == true,
                    "The startup measurement must receive the original event time, not callback time.")
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: delayedHold, at: oldPress + 0.05)
        try send(UInt32(kEventHotKeyPressed), to: delayedHold, at: oldPress + 0.1, drain: false)
        try send(UInt32(kEventHotKeyReleased), to: delayedHold, at: oldPress + 0.15, drain: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        try require(delayedStarts == 1, "An already released short tap must not start recording after delayed delivery.")
        delayedHold.disable()
        for delay in FastHoldDelay.allCases {
            physical.down = true
            var fastStarts: [Double] = []
            var fastReleases: [UUID] = []
            var fastInserts = 0
            let fastRequest = UUID()
            let fast = GlobalPushToTalk(
                shortcut: .init(keyCode: 113, modifiers: [.control, .option, .command], keyLabel: "F15"),
                mode: .fastHold, fastHoldDelay: delay, recognizesDoubleTap: true,
                doubleTapContext: { nil }, onDoubleTap: { _ in fastInserts += 1 },
                onPress: { _ in fastStarts.append(ProcessInfo.processInfo.systemUptime); return fastRequest },
                onRelease: { fastReleases.append($0) }, onCancel: { _ in },
                onMonitoringStopped: { errors.append($0) }, physicalKeyState: { physical.down }
            )
            defer { fast.disable() }
            try fast.enable()
            let pressed = GetCurrentEventTime()
            try send(UInt32(kEventHotKeyPressed), to: fast, at: pressed, drain: false)
            try waitFor(timeout: delay.seconds + 0.06) { fastStarts.count == 1 }
            try require(fastStarts[0] - pressed >= delay.seconds && fastStarts[0] - pressed < 0.19,
                        "Fast hold must use its selected delay, not the legacy 200 ms timer.")
            physical.down = false
            try send(UInt32(kEventHotKeyReleased), to: fast)
            try require(fastReleases == [fastRequest], "Fast hold release must stop its owned request.")
            for kind in [kEventHotKeyPressed, kEventHotKeyReleased, kEventHotKeyPressed, kEventHotKeyReleased] {
                try send(UInt32(kind), to: fast, drain: false)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            try require(fastInserts == 0 && fastStarts.count == 1,
                        "Fresh fast mode must not insert without a held result or record already released taps.")
            physical.down = true
            try send(UInt32(kEventHotKeyPressed), to: fast, drain: false)
            DispatchQueue.main.async { fast.noteInterveningKey() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.13))
            try require(fastStarts.count == 1, "Intervening typing must cancel fast activation.")
            physical.down = false
            try send(UInt32(kEventHotKeyReleased), to: fast)
        }
        @MainActor final class HeldReviewState {
            var context: UUID?
            var visible = true
            init(context: UUID) { self.context = context }
        }
        let heldToken = UUID()
        let held = HeldReviewState(context: heldToken)
        var heldStarts: [Double] = []
        var heldInserts: [UUID] = []
        let reviewShortcut = GlobalPushToTalk(
            shortcut: .init(keyCode: 113, modifiers: [.control, .option, .command], keyLabel: "F15"),
            mode: .fastHold, fastHoldDelay: .immediate, recognizesDoubleTap: true,
            doubleTapContext: { held.context }, hasHeldReview: { held.visible },
            onDoubleTap: { heldInserts.append($0) },
            onPress: { _ in heldStarts.append(ProcessInfo.processInfo.systemUptime); return UUID() },
            onRelease: { _ in }, onCancel: { _ in }, onMonitoringStopped: { errors.append($0) },
            physicalKeyState: { physical.down }
        )
        defer { reviewShortcut.disable() }
        try reviewShortcut.enable()
        physical.down = true
        try send(UInt32(kEventHotKeyPressed), to: reviewShortcut, drain: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        try require(heldStarts.isEmpty, "The first tap must preserve a held result past the 50 ms fast threshold.")
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: reviewShortcut)
        physical.down = true
        try send(UInt32(kEventHotKeyPressed), to: reviewShortcut)
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: reviewShortcut)
        try require(heldInserts == [heldToken] && heldStarts.isEmpty,
                    "Fast mode must double-tap insert the held result without starting or cancelling a recording.")
        held.context = nil
        physical.down = true
        try send(UInt32(kEventHotKeyPressed), to: reviewShortcut, drain: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: reviewShortcut)
        try require(heldStarts.isEmpty && heldInserts == [heldToken],
                    "An unavailable held target must not turn a short tap into a destructive new recording.")
        held.context = heldToken
        physical.down = true
        let heldPress = GetCurrentEventTime()
        try send(UInt32(kEventHotKeyPressed), to: reviewShortcut, at: heldPress, drain: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        try require(heldStarts.isEmpty, "A new recording over a held result must await gesture disambiguation.")
        try waitFor(timeout: 0.15) { heldStarts.count == 1 }
        try require(heldStarts[0] - heldPress >= 0.2, "Held-review replacement must keep the 200 ms hold window.")
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: reviewShortcut)
        held.visible = false
        held.context = nil
        physical.down = true
        try send(UInt32(kEventHotKeyPressed), to: reviewShortcut, drain: false)
        try waitFor(timeout: 0.14) { heldStarts.count == 2 }
        physical.down = false
        try send(UInt32(kEventHotKeyReleased), to: reviewShortcut)

        var insertContext: UUID? = UUID()
        var insertGestures: [UUID] = []
        var unexpectedRecordings = 0
        @MainActor final class MonitoringGate {
            var isAvailable = true
        }
        let monitoring = MonitoringGate()
        let insertShortcut = GlobalPushToTalk(
            shortcut: .init(keyCode: 106, modifiers: [.control, .option, .command], keyLabel: "F16"),
            mode: .hold, recognizesDoubleTap: true,
            doubleTapContext: { insertContext },
            onDoubleTap: { insertGestures.append($0) },
            onPress: { _ in unexpectedRecordings += 1; return UUID() },
            onRelease: { _ in }, onCancel: { _ in }, onMonitoringStopped: { errors.append($0) },
            inputMonitoringAvailable: { monitoring.isAvailable }
        )
        defer { insertShortcut.disable() }
        try insertShortcut.enable()
        try send(UInt32(kEventHotKeyPressed), to: insertShortcut)
        try send(UInt32(kEventHotKeyReleased), to: insertShortcut)
        try require(insertGestures.isEmpty, "A single tap must not insert.")
        try send(UInt32(kEventHotKeyPressed), to: insertShortcut)
        try send(UInt32(kEventHotKeyReleased), to: insertShortcut)
        try require(insertGestures.count == 1 && insertGestures.first == insertContext
                    && unexpectedRecordings == 0, "Double tap must insert once without starting recording.")
        try send(UInt32(kEventHotKeyPressed), to: insertShortcut)
        try send(UInt32(kEventHotKeyReleased), to: insertShortcut)
        insertShortcut.noteInterveningKey()
        try send(UInt32(kEventHotKeyPressed), to: insertShortcut)
        try send(UInt32(kEventHotKeyReleased), to: insertShortcut)
        try require(insertGestures.count == 1, "Intervening typing must cancel the first tap.")
        insertContext = nil
        try send(UInt32(kEventHotKeyPressed), to: insertShortcut)
        try send(UInt32(kEventHotKeyReleased), to: insertShortcut)
        try require(insertGestures.count == 1, "An unavailable target must not accept the gesture.")
        insertShortcut.disable()
        try insertShortcut.enable()
        insertContext = UUID()
        let delayed = GetCurrentEventTime() - 3
        for (index, offset) in [0.0, 0.05, 1, 1.05].enumerated() {
            try send(UInt32(index.isMultiple(of: 2) ? kEventHotKeyPressed : kEventHotKeyReleased),
                     to: insertShortcut, at: delayed + offset, drain: false)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        try require(insertGestures.count == 1 && unexpectedRecordings == 0,
                    "Queued Carbon events must use original event timestamps rather than batch delivery time.")
        monitoring.isAvailable = false
        for kind in [kEventHotKeyPressed, kEventHotKeyReleased, kEventHotKeyPressed, kEventHotKeyReleased] {
            try send(UInt32(kind), to: insertShortcut)
        }
        try require(insertGestures.count == 1 && unexpectedRecordings == 0 && !insertShortcut.isEnabled,
                    "A failed input-monitor gate must stop Carbon actions before its queued failure handler runs.")
        try require(errors.isEmpty, "Shortcut gesture setup or cleanup reported an error.")
        report("Native multiple shortcut IDs, standalone special keys, recorder, conflicts and cancellation passed; no keys were injected into other apps.")
    }

    private static func checkDictationTargets() async throws {
        let model = probeModel()
        guard let safari = DictationApplication(bundleIdentifier: "com.apple.Safari", applicationName: "Safari"),
              let terminal = DictationApplication(bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal") else {
            throw Failure.assertion("Synthetic destination app identities were rejected.")
        }
        let target = ReviewedInsertionTarget(
            requestID: UUID(), applicationName: safari.applicationName, bundleIdentifier: safari.bundleIdentifier
        )
        try require(!model.canCancelDictation, "A model without an active request must not advertise Cancel dictation.")
        model.prepareResultSelection(for: terminal)
        try require(DictationTargetPresentation(model: model).status == .copyOnly,
                    "A terminal source without explicit opt-in must be labeled Copy only.")
        model.reviewedInsertion.bind(target)
        let bound = DictationTargetPresentation(model: model)
        try require(bound.application == safari && bound.status == .bound,
                    "The actual bound target must take precedence over a different source-app preference.")
        model.prepareResultSelection(for: safari)
        model.reviewedInsertion.invalidate("The original target changed.")
        let invalid = DictationTargetPresentation(model: model)
        try require(invalid.application == safari && invalid.status == .unavailable
                    && invalid.warning == "The original target changed.",
                    "Invalidation must preserve source identity but never advertise it as a valid destination.")
        model.reviewedInsertion.reset("Insertion permission is required.")
        try require(DictationTargetPresentation(model: model).status == .unavailable,
                    "An ordinary source app is not a bound target when capture failed.")
        model.prepareResultSelection(for: nil)
        let local = DictationTargetPresentation(model: model)
        try require(local.application == nil && local.status == .copyOnly && local.warning == nil,
                    "Local dictation without a captured app must be Copy only, not the current foreground app.")

        final class Transport: ReviewedInsertionTransport {
            let onPrepare: () throws -> Void
            init(onPrepare: @escaping () throws -> Void) { self.onPrepare = onPrepare }
            func prepare(_ target: ReviewedInsertionTarget) async throws { try onPrepare() }
            func validate(_ target: ReviewedInsertionTarget) throws {}
            func preparePaste(
                _ target: ReviewedInsertionTarget, text: String, clipboardChangeCount: Int
            ) throws -> PreparedReviewedPaste { PreparedReviewedPaste { true } }
        }
        model.prepareResultSelection(for: safari)
        model.reviewedInsertion.bind(target)
        let success = await model.reviewedInsertion.request(
            requestID: target.requestID, text: "Synthetic result.",
            using: Transport {
                let preparing = DictationTargetPresentation(model: model)
                try require(preparing.status == .preparing && preparing.application == safari,
                            "Preparing insertion must retain the bound app identity.")
                try require(model.canCancelDictation, "Active reviewed insertion must remain cancellable.")
            },
            reviewIsCurrent: { true }, copy: { _ in 1 }
        )
        let requested = DictationTargetPresentation(model: model)
        try require(success && requested.status == .pasteRequested
                    && requested.warning?.contains("not a confirmed delivery") == true,
                    "A posted paste must not be presented as confirmed delivery or another available insertion.")
        try require(!model.canCancelDictation, "Completed insertion must not retain a no-op cancellation action.")
        model.reviewedInsertion.bind(target)
        let failed = await model.reviewedInsertion.request(
            requestID: target.requestID, text: "Synthetic result.",
            using: Transport { throw ReviewedInsertionError.changed },
            reviewIsCurrent: { true },
            copy: { _ in throw Failure.assertion("Failed preparation must not copy anything.") }
        )
        try require(!failed && model.reviewedInsertion.target != nil
                    && DictationTargetPresentation(model: model).status == .unavailable,
                    "A failed insertion can retain its descriptor; phase must still prevent a Bound label.")
        report("Dictation target: captured identity, Copy-only, invalidation, preparation and unconfirmed delivery passed without input or clipboard operations.")
    }

    private static func checkDictationWindowSize() async throws {
        final class PanelSpy: NSPanel {
            var shown = false
            override var isVisible: Bool { shown }
            override var isKeyWindow: Bool { false }
            override var occlusionState: NSWindow.OcclusionState { shown ? .visible : [] }
            override func orderFrontRegardless() {
                shown = true
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
            }
            override func makeKeyAndOrderFront(_ sender: Any?) { orderFrontRegardless() }
            override func orderOut(_ sender: Any?) {
                shown = false
                NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
            }
        }
        let transport = CountingCloudTextTransport()
        let cloud = CloudTextModel(
            isTesting: false, service: CloudTextService(transport: transport),
            readKey: { _ in "synthetic-fixture-key" },
            writeKey: { _, _ in throw Failure.assertion("Sizing must not change credentials.") }
        )
        cloud.settings = CloudTextSettings()
        cloud.settings.enabled = true
        cloud.settings.openAIEndpoint = "https://fixture.openai.azure.com"
        cloud.settings.deployment = "fixture"
        let model = BlurtModel(cloudText: cloud)
        await model.initialize()
        model.setDictationPlacement(.lastPosition)
        let initialSize = CGSize(width: 520, height: 360)
        let panel = PanelSpy(
            contentRect: CGRect(origin: .zero, size: initialSize),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        let controller = DictationWindowController(
            makePanel: { panel }, hasKeyboardFocus: { false },
            installEscapeMonitor: { _ in {} }
        )
        func checkSize(_ expected: CGSize, phase: String) async throws {
            for _ in 0..<4 {
                panel.contentView?.layoutSubtreeIfNeeded()
                _ = panel.contentView?.fittingSize
                try await Task.sleep(for: .milliseconds(30))
            }
            let actual = panel.contentRect(forFrameRect: panel.frame).size
            report("Panel \(phase): size=\(actual), min=\(panel.contentMinSize), max=\(panel.contentMaxSize).")
            let minimum = panel.contentRect(forFrameRect: CGRect(
                origin: .zero, size: CGSize(width: 500, height: 320)
            )).size
            try require(panel.contentMinSize.width >= minimum.width
                        && panel.contentMinSize.height >= minimum.height,
                        "Content layout replaced the panel-owned size bounds during \(phase): \(panel.contentMinSize).")
            try require(abs(actual.width - expected.width) <= 1 && abs(actual.height - expected.height) <= 1,
                        "Panel resized itself during \(phase): expected \(expected), actual \(actual).")
        }
        do {
            controller.show(model: model, focus: false, onEscapeUnavailable: { _ in })
            try await checkSize(initialSize, phase: "initial presentation")
            model.retainTranscriptReview(TranscriptRecord(
                text: "Test, test.", kind: .finalized, deliveryStatus: .held, localeIdentifier: "en-US"
            ))
            try await waitForAsync { cloud.englishReview != nil && !model.isSavingHistory }
            try await checkSize(initialSize, phase: "three short result cards")
            model.review?.text = String(repeating: "Synthetic long review text. ", count: 100)
            try await checkSize(initialSize, phase: "long editor content")
            _ = model.startDictation(presentWindow: false)
            try require(model.dictationStartFailure != nil, "The sizing test must exercise the rejected-start branch.")
            try await checkSize(initialSize, phase: "rejected start")
            model.showDictationWindow()
            try await checkSize(initialSize, phase: "return to held review")
            let manualSize = CGSize(width: 600, height: 420)
            panel.setContentSize(manualSize)
            model.review?.restoreOriginal()
            model.showsPolishedResult = false
            try await checkSize(manualSize, phase: "manual resize and collapsed results")
            model.showsPolishedResult = true
            controller.hideForInsertion()
            controller.show(model: model, focus: false, onEscapeUnavailable: { _ in })
            try await checkSize(manualSize, phase: "reopened resized panel")
            try require(await transport.requests == 1, "Layout changes must not issue additional cloud requests.")
            controller.dispose()
            await model.shutdown()
        } catch {
            controller.dispose()
            await model.shutdown()
            throw error
        }
        report("Dictation panel geometry remains stable across results, errors and manual resizing; no windows were shown.")
    }

    private static func checkDictationClose() throws {
        final class CloseDelegate: NSObject, NSWindowDelegate {
            var requests = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool {
                requests += 1
                return false
            }
        }
        let panel = DictationPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false
        )
        let delegate = CloseDelegate()
        panel.delegate = delegate
        let editor = NSTextView()
        editor.string = "Keep these unexported edits."
        panel.contentView = editor
        panel.makeFirstResponder(editor)
        guard let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ) else { throw Failure.assertion("Could not construct local Escape input.") }
        try require(panel.performKeyEquivalent(with: escape), "Escape did not request closing the dictation panel.")
        try require(delegate.requests == 1, "Escape bypassed the panel's close lifecycle.")
        try require(editor.string == "Keep these unexported edits.", "Escape discarded the review text.")
        panel.sendEvent(escape)
        try require(delegate.requests == 2, "Focused-editor Escape did not request closing.")
        guard let closeButton = panel.standardWindowButton(.closeButton) else {
            throw Failure.assertion("The native titlebar close button must remain available.")
        }
        closeButton.performClick(nil)
        try require(delegate.requests == 3, "The native close button bypassed the panel's close lifecycle.")
        try require(editor.string == "Keep these unexported edits.", "The native close button discarded review text.")
        try require(!panel.isVisible, "The close regression must remain offscreen.")
        panel.delegate = nil
        panel.contentView = nil
        report("Dictation Escape and the native close button share the close lifecycle and preserve editor contents.")
    }

    private static func checkApplicationSwitchClosing() throws {
        final class PanelSpy: NSPanel {
            var shown = false
            var closes = 0
            override var isVisible: Bool { shown }
            override func orderFrontRegardless() { shown = true }
            override func makeKeyAndOrderFront(_ sender: Any?) { shown = true }
            override func orderOut(_ sender: Any?) { shown = false }
            override func performClose(_ sender: Any?) {
                guard delegate?.windowShouldClose?(self) != false else { return }
                closes += 1
                shown = false
                delegate?.windowWillClose?(Notification(name: NSWindow.willCloseNotification, object: self))
            }
        }
        @MainActor final class Applications {
            var current: Int32? = 10
            var handlers: [@MainActor @Sendable (Int32, Bool) -> Void] = []
            var stops = 0
        }
        let apps = Applications()
        func controller(_ panel: PanelSpy) -> DictationWindowController {
            DictationWindowController(
                makePanel: { panel }, installEscapeMonitor: { _ in {} },
                frontmostProcessID: { apps.current },
                installApplicationMonitor: { handler in
                    apps.handlers.append(handler)
                    return { apps.stops += 1 }
                }
            )
        }
        let panel = PanelSpy()
        let window = controller(panel)
        defer { window.dispose() }
        let model = probeModel()
        model.setDictationPlacement(.lastPosition)
        model.retainTranscriptReview(TranscriptRecord(text: "Saved original."))
        model.review?.text = "Keep these unexported edits."
        window.show(model: model, focus: false, onEscapeUnavailable: { _ in })
        let first = apps.handlers[0]
        first(10, true)
        first(20, true)
        try require(panel.shown, "Same-app and stale activation notifications must not close a newly shown panel.")
        apps.current = ProcessInfo.processInfo.processIdentifier
        first(ProcessInfo.processInfo.processIdentifier, false)
        try require(panel.shown, "Interacting with Blurt must not close the panel.")
        apps.current = 10
        first(10, true)
        try require(!panel.shown && panel.closes == 1 && model.review?.text == "Keep these unexported edits.",
                    "Leaving Blurt must use normal close while preserving uncopied review edits.")
        model.setKeepsDictationWindowOpenOnAppSwitch(true)
        window.show(model: model, focus: false, onEscapeUnavailable: { _ in })
        let second = apps.handlers[1]
        apps.current = 20
        first(20, true)
        second(20, true)
        try require(panel.shown && panel.closes == 1, "Keep-open and obsolete listeners must preserve the current panel.")
        model.setKeepsDictationWindowOpenOnAppSwitch(false)
        try require(panel.shown, "Changing the preference must not immediately close the panel.")
        apps.current = 30
        second(30, false)
        try require(panel.shown, "Transient non-regular system helpers must not close dictation.")
        second(30, true)
        try require(!panel.shown && panel.closes == 2, "A new ordinary-app switch must close by default.")
        window.show(model: model, focus: false, onEscapeUnavailable: { _ in })
        guard let beforeHide = apps.handlers.last else { throw Failure.assertion("The shown panel needs its listener.") }
        window.hideForInsertion()
        apps.current = 40
        beforeHide(40, true)
        try require(!panel.shown && panel.closes == 2, "Insertion focus handoff must detach app-switch closing.")
        try require(apps.stops == 3, "All three completed visibility lifetimes must release their listeners.")

        let recordingPanel = PanelSpy()
        let recordingWindow = controller(recordingPanel)
        defer { recordingWindow.dispose() }
        let recording = try recordingModel("recording-compact")
        recordingWindow.show(model: recording, focus: false, onEscapeUnavailable: { _ in })
        apps.current = 50
        apps.handlers.last?(50, true)
        try require(!recordingPanel.shown && !recording.isRecording && !recording.canCancelDictation,
                    "Default app-switch closing must cancel active dictation rather than keep recording invisibly.")
        report("Application switching: default close, keep-open, own-app/stale guards, edit retention and recording cancellation passed.")
    }

    private static func checkBackgroundDictationEscape() throws {
        final class PanelSpy: NSPanel {
            var shown = false
            var key = false
            var focusRequests = 0
            var closeRequests = 0
            override var isVisible: Bool { shown }
            override var isKeyWindow: Bool { key }
            override func orderFrontRegardless() { shown = true }
            override func makeKeyAndOrderFront(_ sender: Any?) { shown = true; key = true; focusRequests += 1 }
            override func orderOut(_ sender: Any?) { shown = false; key = false }
            override func performClose(_ sender: Any?) {
                closeRequests += 1
                guard delegate?.windowShouldClose?(self) != false else { return }
                shown = false
                key = false
                delegate?.windowWillClose?(Notification(name: NSWindow.willCloseNotification, object: self))
            }
        }
        let panel = PanelSpy(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false
        )
        @MainActor final class FocusState {
            var ownsKeys = false
            var failMonitoring = false
        }
        let focus = FocusState()
        var subscriptions: [ShortcutInputDelivery] = []
        var warnings: [String] = []
        let controller = DictationWindowController(
            makePanel: { panel }, hasKeyboardFocus: { focus.ownsKeys },
            installEscapeMonitor: { handler in
                if focus.failMonitoring { throw Failure.assertion("Synthetic monitoring failure.") }
                let delivery = ShortcutInputDelivery(receivesKeyDown: true, handler: handler)
                subscriptions.append(delivery)
                return { delivery.cancel() }
            }
        )
        defer { controller.dispose() }
        let model = probeModel()
        model.retainTranscriptReview(TranscriptRecord(
            text: "Synthetic original.", kind: .finalized, deliveryStatus: .held, localeIdentifier: "en-US"
        ))
        model.review?.text = "Keep these unexported edits."
        controller.show(model: model, focus: false, onEscapeUnavailable: { warnings.append($0) })
        try require(panel.shown && panel.focusRequests == 0,
                    "Shortcut presentation must show the popup without taking keyboard focus.")
        guard let delivery = subscriptions.last else {
            throw Failure.assertion("A non-key dictation popup must listen for Escape from the active app.")
        }
        func send(_ delivery: ShortcutInputDelivery, code: UInt16 = 53, flags: UInt64 = 0,
                  timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            delivery.enqueue(.init(kind: .keyDown, keyCode: code, flags: flags, timestamp: timestamp))
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        send(delivery, code: 36)
        send(delivery, flags: CGEventFlags.maskCommand.rawValue)
        send(delivery, timestamp: 0)
        focus.ownsKeys = true
        send(delivery)
        focus.ownsKeys = false
        panel.key = true
        send(delivery)
        panel.key = false
        try require(panel.shown && panel.closeRequests == 0,
                    "Other keys, modified/stale Escape and Blurt's own focused input must not close the popup.")
        send(delivery)
        try require(!panel.shown && panel.closeRequests == 1 && !delivery.isActive,
                    "Background Escape must close the popup through its delegate and stop monitoring.")
        try require(model.review?.text == "Keep these unexported edits." && panel.focusRequests == 0,
                    "Background closing must preserve edits and never activate the popup.")
        controller.show(model: model, focus: false, onEscapeUnavailable: { warnings.append($0) })
        guard let current = subscriptions.last else { throw Failure.assertion("The reopened popup needs a listener.") }
        send(delivery)
        try require(panel.shown, "An old Escape subscription must not close a newly shown popup.")
        current.enqueue(.init(kind: .keyDown, keyCode: 53, flags: 0,
                              timestamp: ProcessInfo.processInfo.systemUptime))
        controller.show(model: model, focus: false, onEscapeUnavailable: { warnings.append($0) })
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        try require(panel.shown && !current.isActive && subscriptions.filter(\.isActive).count == 1,
                    "Re-showing must discard already queued Escape and keep just one listener.")
        guard let latest = subscriptions.last else { throw Failure.assertion("Missing replacement listener.") }
        controller.hideForInsertion()
        try require(!latest.isActive && !panel.shown, "Hiding for insertion must remove the Escape subscription.")
        controller.show(model: model, focus: false, onEscapeUnavailable: { warnings.append($0) })
        guard let stopped = subscriptions.last else { throw Failure.assertion("Missing listener after insertion hide.") }
        stopped.enqueue(.init(kind: .disabledBySystem, keyCode: nil, flags: 0,
                              timestamp: ProcessInfo.processInfo.systemUptime))
        try waitFor { !warnings.isEmpty }
        try require(panel.shown && !stopped.isActive,
                    "Monitoring failure must be reported without closing the popup or claiming Escape still works.")
        controller.dispose()
        try require(!panel.shown && subscriptions.allSatisfy { !$0.isActive },
                    "Disposal must remove all background Escape listeners.")
        focus.failMonitoring = true
        let previousWarnings = warnings.count
        controller.show(model: model, focus: false, onEscapeUnavailable: { warnings.append($0) })
        try require(panel.shown && warnings.count == previousWarnings + 1 && panel.focusRequests == 0,
                    "Missing monitoring permission must be reported without taking focus or hiding the popup.")
        controller.dispose()
        report("Background Escape: non-key close, focus safety, edits, modifiers, stale input and listener lifecycle passed without native input monitoring.")
    }

    private static func checkGeometry() throws {
        let screens = NSScreen.screens.map {
            DictationScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame)
        }
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first else {
            throw Failure.assertion("No display is available for the geometry probe.")
        }
        let windows = WindowGeometryReader.read(mainDisplayTop: primary.frame.maxY)
        guard let placement = DictationWindowPlacement.resolve(
            pointer: NSEvent.mouseLocation, screens: screens, windows: windows ?? [],
            panelSize: CGSize(width: 640, height: 582)
        ) else { throw Failure.assertion("Available display geometry did not produce a placement.") }
        try require(placement.visibleFrame.contains(placement.frame), "Placement extended beyond the display.")
        report("Sandbox geometry: metadataAvailable=\(windows != nil), windowAnchor=\(placement.anchor == .pointerWindow), fitsDisplay=true.")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.assertion(message) }
    }

    private static func waitFor(timeout: TimeInterval = 2, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        try require(condition(), "A queued native presentation did not finish before the deadline.")
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
    }
}
