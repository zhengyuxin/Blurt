import CoreGraphics
import BlurtCore
import Foundation
import Synchronization

nonisolated struct ShortcutInputEvent: Sendable {
    nonisolated enum Kind: Sendable, Equatable {
        case keyDown, flagsChanged, timeout, disabledBySystem
    }

    let kind: Kind
    let keyCode: UInt16?
    let flags: UInt64
    let timestamp: TimeInterval

    var stopsMonitoring: Bool { kind == .timeout || kind == .disabledBySystem }
}

// The locked gate closes on the input thread, before the main actor drains queued actions.
nonisolated final class ShortcutInputDelivery: Sendable {
    private nonisolated enum State: Sendable { case active, failed, cancelled }
    let id = UUID()
    let receivesKeyDown: Bool
    private let state = Mutex(State.active)
    private let handler: @MainActor @Sendable (ShortcutInputEvent) -> Void

    init(receivesKeyDown: Bool, handler: @escaping @MainActor @Sendable (ShortcutInputEvent) -> Void) {
        self.receivesKeyDown = receivesKeyDown
        self.handler = handler
    }

    var isActive: Bool { state.withLock { $0 == .active } }
    func cancel() { state.withLock { $0 = .cancelled } }

    func enqueue(_ event: ShortcutInputEvent) {
        let accepted = state.withLock { state in
            guard state == .active else { return false }
            if event.stopsMonitoring { state = .failed }
            return true
        }
        guard accepted else { return }
        DispatchQueue.main.async { [self] in
            let deliver = state.withLock { $0 == (event.stopsMonitoring ? .failed : .active) }
            guard deliver else { return }
            handler(event)
        }
    }
}

// Only the run-loop reference crosses threads; publication is protected by ready.
nonisolated final class InputEventLoop: @unchecked Sendable {
    static let shared = InputEventLoop()
    private let ready = NSCondition()
    private var runLoop: CFRunLoop?

    private init() {
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()!
            var context = CFRunLoopSourceContext()
            context.perform = { _ in }
            let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)!
            CFRunLoopAddSource(loop, keepAlive, .defaultMode)
            ready.lock()
            runLoop = loop
            ready.broadcast()
            ready.unlock()
            // A source, not a timer or polling interval, keeps this thread asleep between events.
            CFRunLoopRun()
            withExtendedLifetime(keepAlive) {}
        }
        thread.name = "Blurt shortcut input"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func perform(_ action: @escaping @Sendable () -> Void) {
        ready.lock()
        while runLoop == nil { ready.wait() }
        let loop = runLoop!
        ready.unlock()
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, action)
        CFRunLoopWakeUp(loop)
    }

    @MainActor func performAndWait(_ action: @escaping @Sendable () -> Void) {
        let completed = DispatchSemaphore(value: 0)
        perform {
            action()
            completed.signal()
        }
        completed.wait()
    }
}

@MainActor
final class InputEventTap {
    private let delivery: ShortcutInputDelivery

    init(receivesKeyDown: Bool, handler: @escaping @MainActor @Sendable (ShortcutInputEvent) -> Void) throws {
        let delivery = ShortcutInputDelivery(receivesKeyDown: receivesKeyDown, handler: handler)
        guard InputEventHub.shared.add(delivery) else {
            delivery.cancel()
            throw Failure.unavailable
        }
        self.delivery = delivery
    }

    var isEnabled: Bool { delivery.isActive }

    func disable() {
        delivery.cancel()
        InputEventHub.shared.remove(delivery.id)
    }

    deinit {
        delivery.cancel()
        InputEventHub.shared.remove(delivery.id)
    }

    private enum Failure: Error { case unavailable }
}

// One native tap preserves ordering between modifier and intervening-activity subscriptions.
// Native resources and the subscription collection are confined to InputEventLoop.
// The unchecked boundary is limited to this confinement; each delivery has its own locked gate.
private nonisolated final class InputEventHub: @unchecked Sendable {
    static let shared = InputEventHub()
    private var deliveries: [ShortcutInputDelivery] = []
    private var installation: Installation?

    private nonisolated struct Installation {
        let tap: CFMachPort
        let source: CFRunLoopSource
        let context: Context
    }

    private nonisolated final class Context: Sendable {
        let hub: InputEventHub
        init(hub: InputEventHub) { self.hub = hub }
    }

    @MainActor func add(_ delivery: ShortcutInputDelivery) -> Bool {
        InputEventLoop.shared.performAndWait { [self] in
            var added = false
            defer { if !added { delivery.cancel() } }
            if !deliveries.contains(where: \.isActive) { removeNativeSource() }
            guard CGPreflightListenEventAccess() else { return }
            if installation == nil {
                let context = Context(hub: self)
                let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
                    | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
                guard let tap = CGEvent.tapCreate(
                    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                    eventsOfInterest: mask, callback: Self.callback,
                    userInfo: Unmanaged.passUnretained(context).toOpaque()
                ) else { return }
                guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                    CFMachPortInvalidate(tap)
                    return
                }
                installation = Installation(tap: tap, source: source, context: context)
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            guard let installation, CGEvent.tapIsEnabled(tap: installation.tap) else {
                if deliveries.isEmpty { removeNativeSource() }
                return
            }
            deliveries.append(delivery)
            added = true
        }
        return delivery.isActive
    }

    func remove(_ id: UUID) {
        InputEventLoop.shared.perform { [self] in
            deliveries.removeAll { $0.id == id }
            if !deliveries.contains(where: \.isActive) { removeNativeSource() }
        }
    }

    private func removeNativeSource() {
        guard let installation else { return }
        // This runs between callbacks on their own loop. Keep userInfo alive through invalidation.
        withExtendedLifetime(installation.context) {
            CGEvent.tapEnable(tap: installation.tap, enable: false)
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), installation.source, .defaultMode)
            CFRunLoopSourceInvalidate(installation.source)
            CFMachPortInvalidate(installation.tap)
        }
        self.installation = nil
    }

    private func receive(_ event: ShortcutInputEvent) {
        for delivery in deliveries where event.kind != .keyDown || delivery.receivesKeyDown {
            delivery.enqueue(event)
        }
        if event.stopsMonitoring {
            DictationPerformance.record(event.kind == .timeout ? .inputTapTimeout : .inputTapDisabled)
            InputEventLoop.shared.perform { [self] in
                if !deliveries.contains(where: \.isActive) { removeNativeSource() }
            }
        }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, opaque in
        guard let opaque else { return Unmanaged.passUnretained(event) }
        let context = Unmanaged<Context>.fromOpaque(opaque).takeUnretainedValue()
        let kind: ShortcutInputEvent.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .flagsChanged: kind = .flagsChanged
        case .tapDisabledByTimeout: kind = .timeout
        case .tapDisabledByUserInput: kind = .disabledBySystem
        default: return Unmanaged.passUnretained(event)
        }
        context.hub.receive(ShortcutInputEvent(
            kind: kind,
            keyCode: kind == .keyDown || kind == .flagsChanged
                ? UInt16(exactly: event.getIntegerValueField(.keyboardEventKeycode)) : nil,
            flags: kind == .keyDown || kind == .flagsChanged ? event.flags.rawValue : 0,
            timestamp: Double(event.timestamp) / 1_000_000_000
        ))
        return Unmanaged.passUnretained(event)
    }
}
