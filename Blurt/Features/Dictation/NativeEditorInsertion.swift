import AppKit
import Carbon
import BlurtCore
import CoreGraphics
import Foundation

@MainActor
final class NativeEditorInsertion: ReviewedInsertionTransport {
    private let onInvalidated: @MainActor (UUID, String) -> Void
    private let relinquishReviewFocus: @MainActor () -> Void
    private let applicationAccess: @MainActor (String) -> InsertionApplicationAccess
    private let onApplicationCandidate: @MainActor (String, String) -> Void
    private var bound: WindowTarget?

    init(
        onInvalidated: @escaping @MainActor (UUID, String) -> Void,
        relinquishReviewFocus: @escaping @MainActor () -> Void = {},
        applicationAccess: @escaping @MainActor (String) -> InsertionApplicationAccess,
        onApplicationCandidate: @escaping @MainActor (String, String) -> Void = { _, _ in }
    ) {
        self.onInvalidated = onInvalidated
        self.relinquishReviewFocus = relinquishReviewFocus
        self.applicationAccess = applicationAccess
        self.onApplicationCandidate = onApplicationCandidate
    }

    static var accessAvailable: Bool {
        BlurtRuntimeProfile.supportsInsertion && CGPreflightPostEventAccess()
    }

    static func requestAccess() {
        guard BlurtRuntimeProfile.supportsInsertion else { return }
        _ = CGRequestPostEventAccess()
    }

    func capture(requestID: UUID) throws -> ReviewedInsertionTarget {
        clear()
        guard Self.accessAvailable else { throw WindowPasteError.permission }
        guard !IsSecureEventInputEnabled() else { throw WindowPasteError.secureInput }
        guard NSApp.keyWindow?.isKeyWindow != true,
              let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              let bundle = app.bundleIdentifier,
              InsertionApplicationPolicy.validIdentifier(bundle) else { throw WindowPasteError.unsupported }
        let name = InsertionApplicationPolicy.applicationName(app.localizedName, bundleIdentifier: bundle)
        onApplicationCandidate(bundle, name)
        try requireAllowed(bundle, name: name)
        let identity = try NativeApplicationIdentity.capture(app)
        let windowID = try WindowInsertionTarget.read(processID: app.processIdentifier)
        guard app.isActive, !app.isTerminated, NSApp.keyWindow?.isKeyWindow != true else {
            throw WindowPasteError.changed
        }
        let target = ReviewedInsertionTarget(
            requestID: requestID, applicationName: name, bundleIdentifier: bundle
        )
        let record = WindowTarget(descriptor: target, app: app, windowID: windowID, identity: identity)
        bound = record
        record.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self, weak record] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self, weak record] in
                guard let self, let record, self.bound === record, !record.attempted else { return }
                if pid != record.app.processIdentifier && pid != ProcessInfo.processInfo.processIdentifier {
                    self.clear()
                    self.onInvalidated(record.descriptor.token, "You switched applications. Use Copy or start dictation in the intended window again.")
                }
            }
        }
        do {
            try validate(target)
            return target
        } catch {
            if bound === record { clear() }
            throw error
        }
    }

    func clear() {
        guard let record = bound else { return }
        bound = nil
        if let observer = record.observer {
            record.observer = nil
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func prepare(_ target: ReviewedInsertionTarget) async throws {
        let record = try checked(target, requireForeground: false)
        let currentPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard currentPID == record.app.processIdentifier ||
                currentPID == ProcessInfo.processInfo.processIdentifier else { throw WindowPasteError.changed }
        relinquishReviewFocus()
        guard bound === record, !record.app.isTerminated else { throw WindowPasteError.changed }
        guard record.app.activate(options: []) else { throw WindowPasteError.activation }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            try Task.checkCancellation()
            guard bound === record, !record.app.isTerminated else { throw WindowPasteError.changed }
            if record.app.isActive, NSApp.keyWindow?.isKeyWindow != true {
                try validate(target)
                return
            }
        }
        throw WindowPasteError.activation
    }

    func validate(_ target: ReviewedInsertionTarget) throws {
        _ = try checked(target, requireForeground: true)
    }

    private func checked(
        _ target: ReviewedInsertionTarget, requireForeground: Bool
    ) throws -> WindowTarget {
        guard Self.accessAvailable else { throw WindowPasteError.permission }
        guard !IsSecureEventInputEnabled() else { throw WindowPasteError.secureInput }
        guard let record = bound, record.descriptor == target,
              !record.attempted, !record.app.isTerminated else { throw WindowPasteError.changed }
        try requireAllowed(target.bundleIdentifier, name: target.applicationName)
        let currentIdentity = try NativeApplicationIdentity.capture(record.app)
        guard record.identity.matches(currentIdentity) else { throw WindowPasteError.changed }
        guard try WindowInsertionTarget.read(processID: record.app.processIdentifier) == record.windowID,
              bound === record else { throw WindowPasteError.changed }
        if requireForeground {
            guard record.app.isActive, NSApp.keyWindow?.isKeyWindow != true,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == record.app.processIdentifier else {
                throw WindowPasteError.activation
            }
        }
        guard bound === record, !record.attempted, !record.app.isTerminated else {
            throw WindowPasteError.changed
        }
        return record
    }

    func preparePaste(
        _ target: ReviewedInsertionTarget, text: String, clipboardChangeCount: Int
    ) throws -> PreparedReviewedPaste {
        let record = try checked(target, requireForeground: true)
        guard SystemClipboard.stillOwns(clipboardChangeCount, text: text), noShortcutModifiersHeld(),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            throw WindowPasteError.pasteUnavailable
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        return PreparedReviewedPaste { [weak self, weak record] in
            guard let self, let record, self.bound === record, !record.attempted else { return false }
            do {
                try self.validate(target)
            } catch {
                return false
            }
            guard self.bound === record, record.app.isActive,
                  SystemClipboard.stillOwns(clipboardChangeCount, text: text),
                  self.noShortcutModifiersHeld(), Self.accessAvailable,
                  !IsSecureEventInputEnabled(),
                  self.applicationAccess(target.bundleIdentifier) == .allowed else { return false }
            guard self.bound === record, !record.attempted else { return false }
            record.attempted = true
            down.postToPid(record.app.processIdentifier)
            up.postToPid(record.app.processIdentifier)
            self.clear()
            return true
        }
    }

    private func noShortcutModifiersHeld() -> Bool {
        CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
    }

    private func requireAllowed(_ bundle: String, name: String) throws {
        switch applicationAccess(bundle) {
        case .allowed: return
        case .copyOnly: throw WindowPasteError.copyOnly(name)
        case .prohibited: throw WindowPasteError.unsupported
        }
    }
}

@MainActor
private final class WindowTarget {
    let descriptor: ReviewedInsertionTarget
    let app: NSRunningApplication
    let windowID: UInt32
    let identity: InsertionProcessIdentity
    var observer: NSObjectProtocol?
    var attempted = false

    init(
        descriptor: ReviewedInsertionTarget, app: NSRunningApplication,
        windowID: UInt32, identity: InsertionProcessIdentity
    ) {
        self.descriptor = descriptor
        self.app = app
        self.windowID = windowID
        self.identity = identity
    }
}

private enum WindowPasteError: Error, LocalizedError {
    case permission, unsupported, changed, activation, pasteUnavailable, secureInput
    case copyOnly(String)

    var errorDescription: String? {
        switch self {
        case .permission:
            "Allow event-posting access for \(BlurtRuntimeProfile.name), then refresh access and start dictation in your application. Input Monitoring alone is not enough."
        case .unsupported:
            "This application cannot be enabled for insertion. Use an ordinary application input and keep Copy as a fallback."
        case .changed:
            "The original application identity, running instance or frontmost window changed. No further paste was requested."
        case .activation:
            "The original application window could not be confirmed in the foreground. Use Copy."
        case .pasteUnavailable:
            "The clipboard, permission or shortcut modifiers prevented paste. Your text remains available."
        case .secureInput:
            "Secure keyboard input is active. Insertion is disabled; use a normal text input."
        case .copyOnly(let name):
            "\(name) is Copy-only. Enable it explicitly in Settings > Output & Apps > Application rules, then start a new dictation."
        }
    }
}
