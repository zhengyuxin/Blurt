import Foundation

public struct ShortcutDoubleTapState: Sendable {
    private var contextID: UUID?
    private var pressedAt: TimeInterval?
    private var firstRelease: TimeInterval?
    private var lastEvent: TimeInterval?

    public init() {}

    public mutating func changed(isDown: Bool, at time: TimeInterval, contextID: UUID?) -> Bool {
        guard let contextID, time.isFinite, time >= 0,
              lastEvent.map({ time >= $0 }) ?? true else {
            interrupt()
            return false
        }
        if self.contextID != contextID {
            interrupt()
            self.contextID = contextID
        }
        lastEvent = time
        if isDown {
            guard pressedAt == nil else { return false }
            pressedAt = time
            if let firstRelease, time - firstRelease > 0.4 { self.firstRelease = nil }
            return false
        }
        guard let pressedAt else { return false }
        self.pressedAt = nil
        guard time - pressedAt < FnHoldState.minimumHoldDuration else {
            firstRelease = nil
            return false
        }
        if let firstRelease, time - firstRelease <= 0.4 {
            interrupt()
            return true
        }
        firstRelease = time
        return false
    }

    public mutating func interrupt() {
        self = Self()
    }
}
