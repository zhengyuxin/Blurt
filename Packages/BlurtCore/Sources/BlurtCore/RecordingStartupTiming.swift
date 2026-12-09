import Foundation

public struct RecordingStartupTiming: Equatable, Sendable {
    public let requestID: UUID
    public let pressedAt: TimeInterval?
    public let requestedAt: TimeInterval
    public private(set) var captureStartedAt: TimeInterval?

    public init(requestID: UUID, pressedAt: TimeInterval?, requestedAt: TimeInterval) throws {
        guard requestedAt.isFinite, requestedAt >= 0,
              pressedAt.map({ $0.isFinite && $0 >= 0 && $0 <= requestedAt }) ?? true else {
            throw TimingError.invalidTimestamp
        }
        self.requestID = requestID
        self.pressedAt = pressedAt
        self.requestedAt = requestedAt
    }

    public var activationMilliseconds: Double? {
        pressedAt.map { (requestedAt - $0) * 1000 }
    }

    public var captureSetupMilliseconds: Double? {
        captureStartedAt.map { max(0, $0 - requestedAt) * 1000 }
    }

    public var totalMilliseconds: Double? {
        captureStartedAt.map { ($0 - (pressedAt ?? requestedAt)) * 1000 }
    }

    @discardableResult
    public mutating func complete(requestID: UUID, at time: TimeInterval) throws -> Bool {
        guard self.requestID == requestID, captureStartedAt == nil else { return false }
        // A microphone prewarmed on key-down can be ready before the request exists,
        // but never before the key itself.
        guard time.isFinite, time >= (pressedAt ?? requestedAt),
              ((time - (pressedAt ?? requestedAt)) * 1000).isFinite else {
            throw TimingError.invalidTimestamp
        }
        captureStartedAt = time
        return true
    }

    public enum TimingError: Error { case invalidTimestamp }
}
