import AppKit
import CoreGraphics

@MainActor
final class ShortcutActivityMonitor {
    private var tap: InputEventTap?
    private var generation = UUID()
    private let onActivity: @MainActor (UInt16, UInt64, Bool) -> Void
    private let onFailure: @MainActor (String) -> Void
    var isEnabled: Bool { tap?.isEnabled == true }

    init(
        onActivity: @escaping @MainActor (UInt16, UInt64, Bool) -> Void,
        onFailure: @escaping @MainActor (String) -> Void
    ) {
        self.onActivity = onActivity
        self.onFailure = onFailure
    }

    func enable() throws {
        disable()
        guard CGPreflightListenEventAccess() else { throw MonitorError.unavailable }
        let generation = generation
        do {
            tap = try InputEventTap(receivesKeyDown: true) { [weak self] event in
                guard let self, self.generation == generation else { return }
                if event.stopsMonitoring {
                    self.disable()
                    let timeout = event.kind == .timeout
                    self.onFailure(timeout
                        ? "Double-tap monitoring timed out and stopped. Enable shortcuts again explicitly."
                        : "macOS or the user disabled double-tap monitoring. Check Input Monitoring and enable shortcuts again explicitly.")
                } else if let code = event.keyCode {
                    self.onActivity(code, event.flags, event.kind == .flagsChanged)
                } else {
                    self.disable()
                    self.onFailure("Double-tap monitoring received invalid input and stopped. Enable shortcuts again explicitly.")
                }
            }
        } catch {
            throw MonitorError.unavailable
        }
    }

    func disable() {
        generation = UUID()
        tap?.disable()
        tap = nil
    }

    private enum MonitorError: LocalizedError {
        case unavailable
        var errorDescription: String? {
            "Double-tap insertion needs Input Monitoring. Grant it explicitly in System Settings, then enable shortcuts."
        }
    }
}
