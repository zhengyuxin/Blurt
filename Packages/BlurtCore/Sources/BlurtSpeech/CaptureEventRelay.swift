import Foundation

// Lets a microphone that starts before its request exists (prewarm on key-down) report
// to that request once it is adopted. Levels before adoption are dropped; a failure before
// adoption is remembered so the device is never adopted silently broken.
nonisolated final class CaptureEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var onLevel: (@Sendable (Double?) -> Void)?
    private var onFailure: (@Sendable (SpeechFailure) -> Void)?
    private var pendingFailure: SpeechFailure?

    var hasFailed: Bool { lock.withLock { pendingFailure != nil } }

    func level(_ value: Double?) {
        lock.withLock { onLevel }?(value)
    }

    func fail(_ failure: SpeechFailure) {
        let handler: (@Sendable (SpeechFailure) -> Void)? = lock.withLock {
            if pendingFailure == nil { pendingFailure = failure }
            return onFailure
        }
        handler?(failure)
    }

    /// Returns false if the device already failed; the caller must then discard it.
    func bind(
        onLevel: @escaping @Sendable (Double?) -> Void,
        onFailure: @escaping @Sendable (SpeechFailure) -> Void
    ) -> Bool {
        lock.withLock {
            guard pendingFailure == nil else { return false }
            self.onLevel = onLevel
            self.onFailure = onFailure
            return true
        }
    }
}
