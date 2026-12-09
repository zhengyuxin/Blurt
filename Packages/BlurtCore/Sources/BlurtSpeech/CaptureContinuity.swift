import Foundation

nonisolated final class CaptureContinuity: @unchecked Sendable {
    enum End: Equatable, Sendable { case finish, alreadyEnded, interrupted }
    enum Preparation: Equatable, Sendable { case waiting, ready, restart, failed, ended }
    private enum State { case idle, preparing, capturing, finishing, ended, interrupted }
    private let lock = NSLock()
    private var state: State = .idle
    private var preparationBeganAt = 0.0
    private var lastPreparationChangeAt = 0.0
    private var hasStartedEngine = false
    private var restarts = 0
    private let preparationTimeout: TimeInterval

    init(preparationTimeout: TimeInterval = 3) { self.preparationTimeout = preparationTimeout }

    var isCapturing: Bool { lock.withLock { state == .capturing } }

    func prepare(at time: TimeInterval) {
        lock.withLock {
            guard state == .idle else { return }
            guard time.isFinite, time >= 0 else {
                state = .interrupted
                return
            }
            state = .preparing
            preparationBeganAt = time
            lastPreparationChangeAt = time
        }
    }

    func engineStarted(at time: TimeInterval) {
        lock.withLock {
            guard state == .preparing else { return }
            guard time.isFinite, time >= preparationBeganAt else {
                state = .interrupted
                return
            }
            hasStartedEngine = true
            lastPreparationChangeAt = max(lastPreparationChangeAt, time)
        }
    }

    func advancePreparation(
        at time: TimeInterval, engineRunning: Bool, inputAvailable: @autoclosure () -> Bool
    ) -> Preparation {
        lock.withLock {
            switch state {
            case .idle, .finishing, .ended: return .ended
            case .interrupted: return .failed
            case .capturing:
                if engineRunning { return .ready }
                state = .interrupted
                return .failed
            case .preparing: break
            }
            guard time.isFinite, time >= preparationBeganAt,
                  preparationTimeout.isFinite, preparationTimeout > 0,
                  time - preparationBeganAt < preparationTimeout else {
                state = .interrupted
                return .failed
            }
            guard hasStartedEngine else { return .waiting }
            if !engineRunning {
                guard restarts < 2 else {
                    state = .interrupted
                    return .failed
                }
                restarts += 1
                hasStartedEngine = false
                return .restart
            }
            // Only a running engine can stabilize; every restart begins a new quiet interval.
            guard time - lastPreparationChangeAt >= 0.25 else { return .waiting }
            guard inputAvailable() else { return .waiting }
            state = .capturing
            return .ready
        }
    }

    func configurationChanged(
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
        invalidatePreparation: () -> Void = {}
    ) -> Bool {
        lock.withLock {
            if state == .preparing {
                // Invalidation and the readiness read share this lock, so stale warmup
                // metadata cannot authorize capture across a configuration callback.
                invalidatePreparation()
                guard time.isFinite else {
                    state = .interrupted
                    return false
                }
                lastPreparationChangeAt = max(lastPreparationChangeAt, time)
                return false
            }
            guard state == .capturing || state == .finishing else { return false }
            state = .interrupted
            return true
        }
    }

    // Release stops capture immediately, but the queue must still inspect the actual
    // engine before accepting EOF. Route changes during this gap remain interruptions.
    func requestFinish() {
        lock.withLock {
            switch state {
            case .capturing: state = .finishing
            case .idle, .preparing: state = .interrupted
            case .finishing, .ended, .interrupted: break
            }
        }
    }

    func finishByUser(engineRunning: Bool) -> End {
        lock.withLock {
            switch state {
            case .capturing, .finishing:
                if engineRunning {
                    state = .ended
                    return .finish
                }
                state = .interrupted
                return .interrupted
            case .ended:
                return .alreadyEnded
            case .idle, .preparing, .interrupted:
                state = .interrupted
                return .interrupted
            }
        }
    }

    func close() {
        lock.withLock {
            if state != .interrupted { state = .ended }
        }
    }
}
