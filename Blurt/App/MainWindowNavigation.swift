import AppKit
import Observation
import OSLog
import SwiftUI

enum MainDestination: Hashable {
    case dictate, history, vocabulary
    case settings(SettingsPage)

    var settingsPage: SettingsPage? {
        if case .settings(let page) = self { page } else { nil }
    }
}

@MainActor
final class ApplicationWindowPresentation {
    enum Surface { case main, meeting }
    private var openSurfaces: Set<Surface> = []
    private let setActivationPolicy: @MainActor (NSApplication.ActivationPolicy) -> Bool
    private let activateApplication: @MainActor () -> Void
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "WindowPresentation")

    init(
        setActivationPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Bool = {
            NSApp.activationPolicy() == $0 || NSApp.setActivationPolicy($0)
        },
        activateApplication: @escaping @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    ) {
        self.setActivationPolicy = setActivationPolicy
        self.activateApplication = activateApplication
    }

    func show(_ surface: Surface) {
        openSurfaces.insert(surface)
        updateActivationPolicy(.regular)
        activate()
    }

    func close(_ surface: Surface) {
        openSurfaces.remove(surface)
        if openSurfaces.isEmpty { updateActivationPolicy(.accessory) }
    }

    func activate() { activateApplication() }

    private func updateActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        if !setActivationPolicy(policy) {
            logger.error("macOS refused the window activation policy \(policy.rawValue, privacy: .public).")
        }
    }
}

@MainActor
@Observable
final class MainWindowNavigation: NSObject {
    var selection: MainDestination? = .dictate {
        didSet {
            updateTitleVisibility()
            if selection?.settingsPage == nil {
                restoreLevel()
            } else if window?.isKeyWindow == true {
                raiseLevel()
            }
        }
    }
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var windowWasClosed = false
    @ObservationIgnored private var previousLevel: NSWindow.Level?
    @ObservationIgnored private let presentation: ApplicationWindowPresentation

    init(
        setActivationPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Bool = {
            NSApp.activationPolicy() == $0 || NSApp.setActivationPolicy($0)
        },
        activateApplication: @escaping @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) },
        presentation: ApplicationWindowPresentation? = nil
    ) {
        self.presentation = presentation ?? ApplicationWindowPresentation(
            setActivationPolicy: setActivationPolicy, activateApplication: activateApplication
        )
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applicationResigned(_:)),
                           name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationActivated(_:)),
                           name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    func showDictate(openMainWindow: () -> Void) {
        show(.dictate, openMainWindow: openMainWindow)
    }

    func showSettings(openMainWindow: () -> Void) {
        show(.settings(.shortcuts), openMainWindow: openMainWindow)
    }

    private func show(_ destination: MainDestination, openMainWindow: () -> Void) {
        selection = destination
        pending = true
        presentation.show(.main)
        openMainWindow()
        schedulePresentation()
    }

    func attach(_ window: NSWindow) {
        guard window.canBecomeKey else { return }
        guard self.window !== window else {
            updateTitleVisibility()
            schedulePresentation()
            return
        }
        if let previous = self.window {
            restoreLevel()
            NotificationCenter.default.removeObserver(self, name: nil, object: previous)
        }
        self.window = window
        windowWasClosed = false
        updateTitleVisibility()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowResigned(_:)),
                           name: NSWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowActivated(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowClosed(_:)),
                           name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(windowVisibilityChanged(_:)),
                           name: NSWindow.didChangeOcclusionStateNotification, object: window)
        schedulePresentation()
    }

    private func schedulePresentation() {
        guard pending else { return }
        DispatchQueue.main.async { [weak self] in self?.presentIfReady() }
    }

    private func presentIfReady() {
        guard pending, let window else { return }
        guard !windowWasClosed || window.isVisible else { return }
        windowWasClosed = false
        pending = false
        raiseLevel()
        if window.isMiniaturized { window.deminiaturize(nil) }
        presentation.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func restoreLevel() {
        if let previousLevel { window?.level = previousLevel }
        previousLevel = nil
    }

    private func updateTitleVisibility() {
        window?.titleVisibility = .visible
    }

    private func raiseLevel() {
        guard selection?.settingsPage != nil, let window else { return }
        guard !windowWasClosed || window.isVisible else { return }
        if previousLevel == nil { previousLevel = window.level }
        // Keep settings above the dictation panel only for this interaction.
        window.level = NSWindow.Level(rawValue: max(window.level.rawValue, NSWindow.Level.floating.rawValue))
    }

    @objc private func windowActivated(_ notification: Notification) {
        guard !windowWasClosed || window?.isVisible == true else { return }
        windowWasClosed = false
        raiseLevel()
        schedulePresentation()
    }

    @objc private func windowVisibilityChanged(_ notification: Notification) {
        schedulePresentation()
    }

    @objc private func windowResigned(_ notification: Notification) {
        if window?.attachedSheet == nil { restoreLevel() }
    }

    @objc private func applicationResigned(_ notification: Notification) { restoreLevel() }

    @objc private func applicationActivated(_ notification: Notification) {
        if previousLevel != nil { window?.makeKeyAndOrderFront(nil) }
    }

    @objc private func windowClosed(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        pending = false
        windowWasClosed = true
        restoreLevel()
        // SwiftUI can reopen this cached window without reattaching its content view.
        presentation.close(.main)
    }
}

struct OpenBlurtSettingsButton: View {
    let navigation: MainWindowNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            navigation.showSettings { openWindow(id: "main") }
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
        .accessibilityIdentifier("openBlurtSettings")
    }
}

struct MainWindowRegistration: NSViewRepresentable {
    let navigation: MainWindowNavigation

    func makeNSView(context: Context) -> RegistrationView {
        let view = RegistrationView()
        view.navigation = navigation
        return view
    }

    func updateNSView(_ view: RegistrationView, context: Context) {
        view.navigation = navigation
        if let window = view.window { navigation.attach(window) }
    }

    final class RegistrationView: NSView {
        weak var navigation: MainWindowNavigation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { navigation?.attach(window) }
        }
    }
}
