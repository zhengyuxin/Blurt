import AppKit
import BlurtCore
import Carbon
import CoreGraphics
import Foundation

@MainActor
final class GlobalPushToTalk {
    private static var nextRegistrationID: UInt32 = 0
    let registrationID: UInt32
    private var eventTap: InputEventTap?
    private var tapContext: FnTapContext?
    private var monitorGeneration: UUID?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private let shortcut: DictationShortcut
    private var hold: DictationShortcutState
    private var pendingStart: Task<Void, Never>?
    private var needsFreshRelease = false
    private var interceptedUntilRelease = false
    private var doubleTap = ShortcutDoubleTapState()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastInputTimestamp: TimeInterval?
    private var minimumEventTimestamp: TimeInterval = 0
    private let onPress: @MainActor (TimeInterval) -> UUID?
    private let interceptPress: @MainActor () -> Bool
    private let doubleTapContext: @MainActor () -> UUID?
    private let hasHeldReview: @MainActor () -> Bool
    private let onDoubleTap: @MainActor (UUID) -> Void
    private let onPrewarm: @MainActor () -> Void
    private let onPrewarmCancel: @MainActor () -> Void
    private let watchesDoubleTap: Bool
    private let onRelease: @MainActor (UUID) -> Void
    private let onCancel: @MainActor (UUID) -> Void
    private let onMonitoringStopped: @MainActor (String) -> Void
    private let inputMonitoringAvailable: @MainActor () -> Bool
    private let physicalKeyState: (@MainActor () -> Bool)?

    static var hasListeningAccess: Bool { CGPreflightListenEventAccess() }
    static func requestListeningAccess() -> Bool { CGRequestListenEventAccess() }

    var isEnabled: Bool {
        if !shortcut.isModifierKey { return hotKey != nil && inputMonitoringAvailable() }
        return eventTap?.isEnabled == true
    }

    private var timestamp: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    init(
        shortcut: DictationShortcut = .fn,
        mode: DictationShortcutMode = .hold,
        fastHoldDelay: FastHoldDelay = .milliseconds100,
        interceptPress: @escaping @MainActor () -> Bool = { false },
        recognizesDoubleTap: Bool = false,
        doubleTapContext: @escaping @MainActor () -> UUID? = { nil },
        hasHeldReview: @escaping @MainActor () -> Bool = { false },
        onDoubleTap: @escaping @MainActor (UUID) -> Void = { _ in },
        onPrewarm: @escaping @MainActor () -> Void = {},
        onPrewarmCancel: @escaping @MainActor () -> Void = {},
        onPress: @escaping @MainActor (TimeInterval) -> UUID?,
        onRelease: @escaping @MainActor (UUID) -> Void,
        onCancel: @escaping @MainActor (UUID) -> Void,
        onMonitoringStopped: @escaping @MainActor (String) -> Void,
        inputMonitoringAvailable: @escaping @MainActor () -> Bool = { true },
        physicalKeyState: (@MainActor () -> Bool)? = nil
    ) {
        Self.nextRegistrationID &+= 1
        registrationID = Self.nextRegistrationID
        self.shortcut = shortcut
        self.interceptPress = interceptPress
        watchesDoubleTap = recognizesDoubleTap && mode != .toggle
        self.doubleTapContext = doubleTapContext
        self.hasHeldReview = hasHeldReview
        self.onDoubleTap = onDoubleTap
        self.onPrewarm = onPrewarm
        self.onPrewarmCancel = onPrewarmCancel
        hold = DictationShortcutState(mode: mode, fastHoldDelay: fastHoldDelay)
        self.onPress = onPress
        self.onRelease = onRelease
        self.onCancel = onCancel
        self.onMonitoringStopped = onMonitoringStopped
        self.inputMonitoringAvailable = inputMonitoringAvailable
        self.physicalKeyState = physicalKeyState
    }

    func enable() throws {
        guard !isEnabled else { return }
        disable()
        guard shortcut.isValid else { throw FnShortcutFailure.invalidShortcut }
        guard shortcut.supportsHold || hold.mode == .toggle else {
            throw DictationShortcutBinding.ConfigurationError.toggleRequired
        }
        if !shortcut.isModifierKey {
            let context = FnTapContext(owner: self, registrationID: registrationID)
            try enableRegisteredShortcut(context)
            tapContext = context
            monitorGeneration = context.generation
            needsFreshRelease = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(shortcut.keyCode))
            observeSessionLifecycle()
            return
        }
        guard Self.hasListeningAccess else { throw FnShortcutFailure.permissionRequired }
        let generation = UUID()
        monitorGeneration = generation
        needsFreshRelease = shortcut.keyCode != 57 && isPhysicallyDown
        do {
            eventTap = try InputEventTap(receivesKeyDown: false) { [weak self] event in
                guard let self, self.monitorGeneration == generation else { return }
                switch event.kind {
                case .flagsChanged:
                    if let code = event.keyCode {
                        self.receiveModifierFlags(keyCode: code, flags: event.flags, at: event.timestamp)
                    } else {
                        self.monitorStopped()
                    }
                case .timeout:
                    self.monitorStopped(reason: "Shortcut monitoring timed out and stopped.")
                case .disabledBySystem:
                    self.monitorStopped(reason: "macOS or the user disabled shortcut monitoring.")
                case .keyDown: break
                }
            }
        } catch {
            disable()
            throw FnShortcutFailure.monitorUnavailable
        }
        guard isEnabled else {
            disable()
            throw FnShortcutFailure.monitorUnavailable
        }
        observeSessionLifecycle()
    }

    func disable() {
        monitorGeneration = nil
        eventTap?.disable()
        interceptedUntilRelease = false
        lastInputTimestamp = nil
        minimumEventTimestamp = 0
        interruptHold()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        if let hotKey {
            let status = UnregisterEventHotKey(hotKey)
            self.hotKey = nil
            if status != noErr {
                onMonitoringStopped("The previous shortcut could not be unregistered (\(status)). Restart Blurt before enabling it again.")
            }
        }
        if let hotKeyHandler {
            RemoveEventHandler(hotKeyHandler)
            self.hotKeyHandler = nil
        }
        eventTap = nil
        tapContext = nil
    }

    private func receive(isDown: Bool, at eventTime: TimeInterval) {
        guard isEnabled else { interruptHold(); return }
        guard eventTime.isFinite, eventTime >= 0,
              lastInputTimestamp.map({ eventTime >= $0 }) ?? true else {
            interruptHold()
            needsFreshRelease = true
            return
        }
        guard eventTime >= minimumEventTimestamp else { return }
        lastInputTimestamp = eventTime
        if needsFreshRelease {
            if !isDown { needsFreshRelease = false }
            return
        }
        if interceptedUntilRelease {
            if !isDown { interceptedUntilRelease = false }
            return
        }
        if isDown, interceptPress() {
            interruptHold()
            interceptedUntilRelease = true
            return
        }
        let context = watchesDoubleTap ? doubleTapContext() : nil
        if watchesDoubleTap {
            if doubleTap.changed(isDown: isDown, at: eventTime, contextID: context), let context {
                interruptHold()
                onDoubleTap(context)
                return
            }
        }
        switch hold.changed(isDown: isDown, at: eventTime) {
        case .none: break
        case .armed(let pressID):
            pendingStart?.cancel()
            if hold.mode == .toggle {
                activate(pressID, pressedAt: eventTime)
                return
            }
            // Hold and Fast modes start the microphone on key-down so hardware startup overlaps hold detection.
            if hold.mode != .toggle { onPrewarm() }
            let activationDelay = hold.mode == .fastHold && (context != nil || hasHeldReview())
                ? FnHoldState.minimumHoldDuration : hold.activationDelay
            pendingStart = Task { @MainActor [weak self] in
                do {
                    let elapsed = max(0, ProcessInfo.processInfo.systemUptime - eventTime)
                    let remaining = max(0, activationDelay - elapsed)
                    try await Task.sleep(for: .seconds(remaining))
                } catch is CancellationError {
                    return
                } catch {
                    self?.monitorStopped()
                    return
                }
                guard let self, !Task.isCancelled, self.isEnabled,
                      self.isPhysicallyDown else { return }
                self.activate(pressID, pressedAt: eventTime)
                if !self.isPhysicallyDown { self.interruptHold() }
            }
        case .released(_, let request):
            pendingStart?.cancel()
            pendingStart = nil
            if let request { onRelease(request) } else { onPrewarmCancel() }
        case .interrupted(let request):
            pendingStart?.cancel()
            pendingStart = nil
            onPrewarmCancel()
            if let request { onCancel(request) }
        }
    }

    private func activate(_ pressID: UUID, pressedAt: TimeInterval) {
        guard hold.beginActivation(pressID: pressID, at: timestamp) else { return }
        doubleTap.interrupt()
        let request = onPress(pressedAt)
        if request == nil { onPrewarmCancel() }
        if let request {
            DictationPerformance.record(
                .shortcutActivated, requestID: request, seconds: max(0, timestamp - pressedAt)
            )
        }
        let attached = hold.attach(requestID: request, to: pressID)
        if !attached, let request { onCancel(request) }
    }

    func recordingEnded(_ requestID: UUID) { hold.recordingEnded(requestID) }

    func noteInterveningKey() {
        doubleTap.interrupt()
        if pendingStart != nil { onPrewarmCancel() }
        pendingStart?.cancel()
    }

    private var isPhysicallyDown: Bool {
        if let physicalKeyState { return physicalKeyState() }
        return shortcut.isModifierKey
            ? shortcut.matchesModifierFlags(CGEventSource.flagsState(.combinedSessionState).rawValue)
            : CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(shortcut.keyCode))
    }

    private func receiveModifierFlags(keyCode: UInt16, flags: UInt64, at eventTime: TimeInterval) {
        if watchesDoubleTap, keyCode != shortcut.keyCode { doubleTap.interrupt() }
        if shortcut.keyCode == 57 {
            guard keyCode == 57,
                  DictationShortcut.Modifiers(eventFlags: flags) == shortcut.modifiers else { return }
            receive(isDown: true, at: eventTime)
            receive(isDown: false, at: eventTime)
        } else {
            receive(isDown: shortcut.matchesModifierFlags(flags), at: eventTime)
        }
    }

    private func enableRegisteredShortcut(_ context: FnTapContext) throws {
        let events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let installed = events.withUnsafeBufferPointer {
            InstallEventHandler(
                GetApplicationEventTarget(), Self.hotKeyCallback, $0.count, $0.baseAddress,
                Unmanaged.passUnretained(context).toOpaque(), &hotKeyHandler
            )
        }
        guard installed == noErr else { throw FnShortcutFailure.registrationFailed(installed) }
        var modifiers: UInt32 = 0
        if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), modifiers, EventHotKeyID(signature: 0x426C7274, id: registrationID),
            GetApplicationEventTarget(), 0, &hotKey
        )
        guard status == noErr, hotKey != nil else {
            if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
            hotKeyHandler = nil
            throw FnShortcutFailure.registrationFailed(status)
        }
    }

    private nonisolated static let hotKeyCallback: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        let registration = Unmanaged<FnTapContext>.fromOpaque(context).takeUnretainedValue()
        var identifier = EventHotKeyID()
        guard GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
        ) == noErr, identifier.signature == 0x426C7274, identifier.id == registration.registrationID else {
            return OSStatus(eventNotHandledErr)
        }
        let owner = registration.owner
        let generation = registration.generation
        let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        let timestamp = GetEventTime(event)
        DispatchQueue.main.async {
            guard owner.monitorGeneration == generation else { return }
            owner.receive(isDown: isDown, at: timestamp)
        }
        return noErr
    }

    private func interruptHold() {
        doubleTap.interrupt()
        if pendingStart != nil { onPrewarmCancel() }
        pendingStart?.cancel()
        pendingStart = nil
        if case .interrupted(let request) = hold.interrupt(), let request {
            onCancel(request)
        }
    }

    private func monitorStopped(reason: String = "Shortcut monitoring stopped.") {
        disable()
        onMonitoringStopped("\(reason) Check permissions and enable it again explicitly. No recording will restart automatically.")
    }

    private func observeSessionLifecycle() {
        guard let generation = monitorGeneration else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let owner = self else { return }
                Task { @MainActor [owner] in
                    guard owner.monitorGeneration == generation else { return }
                    owner.minimumEventTimestamp = owner.timestamp
                    owner.interruptHold()
                    owner.needsFreshRelease = true
                }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let owner = self else { return }
                Task { @MainActor [owner] in
                    guard owner.monitorGeneration == generation else { return }
                    owner.minimumEventTimestamp = owner.timestamp
                    owner.interruptHold()
                    owner.needsFreshRelease = owner.isPhysicallyDown
                }
            })
        }
    }

}

// Carbon delivery and handler removal both stay on the main event loop.
private nonisolated final class FnTapContext: Sendable {
    let owner: GlobalPushToTalk
    let generation = UUID()
    let registrationID: UInt32
    init(owner: GlobalPushToTalk, registrationID: UInt32) {
        self.owner = owner
        self.registrationID = registrationID
    }
}

private enum FnShortcutFailure: LocalizedError {
    case permissionRequired
    case monitorUnavailable
    case invalidShortcut
    case registrationFailed(OSStatus)
    var errorDescription: String? {
        switch self {
        case .permissionRequired:
            "Fn and modifier-key shortcuts need Input Monitoring permission. Grant it in System Settings, then enable the shortcuts."
        case .monitorUnavailable:
            "macOS could not create the modifier-key monitor. The shortcut remains disabled; system security settings were not changed."
        case .invalidShortcut:
            "This keyboard shortcut could not be recognized."
        case .registrationFailed(let status):
            "macOS could not reserve this shortcut (\(status)). It may already be in use; choose another combination."
        }
    }
}
