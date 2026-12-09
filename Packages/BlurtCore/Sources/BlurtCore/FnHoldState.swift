import Foundation

public struct FnHoldState: Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case armed(UUID)
        case released(pressID: UUID, requestID: UUID?)
        case interrupted(requestID: UUID?)
    }

    public static let minimumHoldDuration: TimeInterval = 0.2
    public let activationDelay: TimeInterval
    private var pressID: UUID?
    private var beganAt: TimeInterval?
    private var activationAttempted = false
    private var activationRevoked = false
    private var requestAttached = false
    private var acceptedRequest: UUID?

    public var isHeld: Bool { pressID != nil }
    public init(fastHoldDelay: FastHoldDelay? = nil) {
        activationDelay = fastHoldDelay?.seconds ?? Self.minimumHoldDuration
    }

    public mutating func flagsChanged(
        keyCode: UInt16, functionDown: Bool, at time: TimeInterval
    ) -> Action {
        guard time.isFinite, time >= 0,
              beganAt.map({ time >= $0 }) ?? true else {
            return interrupt()
        }
        guard keyCode == 63 else { return .none }
        if functionDown {
            guard pressID == nil else { return .none }
            let id = UUID()
            pressID = id
            beganAt = time
            activationAttempted = false
            activationRevoked = false
            requestAttached = false
            acceptedRequest = nil
            return .armed(id)
        }
        guard let id = pressID else { return .none }
        let request = acceptedRequest
        clear()
        return .released(pressID: id, requestID: request)
    }

    public mutating func beginActivation(pressID: UUID, at time: TimeInterval) -> Bool {
        guard self.pressID == pressID, !activationAttempted, !activationRevoked,
              let beganAt, time.isFinite,
              time >= beganAt + activationDelay else { return false }
        activationAttempted = true
        return true
    }

    public mutating func attach(requestID: UUID?, to pressID: UUID) -> Bool {
        guard self.pressID == pressID, activationAttempted, !activationRevoked, !requestAttached else { return false }
        acceptedRequest = requestID
        requestAttached = true
        return true
    }

    public mutating func interrupt() -> Action {
        let request = acceptedRequest
        clear()
        return .interrupted(requestID: request)
    }

    public mutating func invalidatePendingActivation() {
        guard pressID != nil, !activationAttempted else { return }
        activationRevoked = true
    }

    private mutating func clear() {
        pressID = nil
        beganAt = nil
        activationAttempted = false
        activationRevoked = false
        requestAttached = false
        acceptedRequest = nil
    }
}
