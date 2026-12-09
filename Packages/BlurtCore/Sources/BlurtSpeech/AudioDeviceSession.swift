import AVFoundation
import BlurtCore
import Dispatch
import Foundation

nonisolated struct AudioDeviceContext: Sendable {
    let input: AudioInputPipe
    let configurationChanged: @Sendable () -> Void
    let failed: @Sendable (SpeechFailure) -> Void
}

// A device is created, used, stopped and released exclusively on its session's queue.
// In particular, implementations must not publish AVAudioEngine or AVAudioNode references.
nonisolated protocol AudioCaptureDevice: AnyObject {
    var isRunning: Bool { get }
    func start(isCancelled: @Sendable () -> Bool) throws
    func stop()
}

// Only this owner crosses executors. `device` is queue-confined, including destruction;
// the lock protects published readiness and stop intent, never a hardware operation.
// Input/continuity have their own locks. Callbacks retain neither the device nor its owner.
// RecordingRun retains this session until stop() has released the device on the queue;
// its deinit also schedules that stop if it is abandoned before normal cleanup.
nonisolated final class AudioDeviceSession: @unchecked Sendable {
    typealias Factory = @Sendable (AudioDeviceContext) -> any AudioCaptureDevice
    private enum Stop { case finish, cancel }

    static let liveFactory: Factory = { AudioEngineCaptureDevice(context: $0) }
    static let lowLatencyFactory: Factory = { AudioQueueCaptureDevice(context: $0) }

    struct Readiness {
        let format: AVAudioFormat
        let captureStartedAt: TimeInterval
    }

    let continuity: CaptureContinuity
    private let preparationTimeout: TimeInterval
    private let input: AudioInputPipe
    private let requestID: UUID
    private let queue: DispatchQueue
    private let factory: Factory
    private let clock: @Sendable () -> TimeInterval
    private let onFailure: @Sendable (SpeechFailure) -> Void
    private let preparationBeganAt: TimeInterval
    private let lock = NSLock()
    private var requestedStop: Stop?
    private var failure: SpeechFailure?
    private var readyCapture: Readiness?
    private var device: (any AudioCaptureDevice)?

    init(
        requestID: UUID, input: AudioInputPipe, queue: DispatchQueue,
        factory: @escaping Factory = liveFactory,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        preparationTimeout: TimeInterval = 3,
        onFailure: @escaping @Sendable (SpeechFailure) -> Void
    ) {
        self.requestID = requestID
        self.input = input
        self.queue = queue
        self.factory = factory
        self.clock = clock
        self.onFailure = onFailure
        self.preparationTimeout = preparationTimeout
        continuity = CaptureContinuity(preparationTimeout: preparationTimeout)
        preparationBeganAt = clock()
        continuity.prepare(at: preparationBeganAt)
    }

    func start() {
        queue.async { [self] in
            guard !isStopping else { return }
            let beganAt = clock()
            let context = AudioDeviceContext(
                input: input, configurationChanged: { [weak self] in self?.configurationChanged() },
                failed: { [weak self] in self?.reportFailure($0) }
            )
            device = factory(context)
            // Construction itself can block. A cancellation during it must never start input.
            guard !isStopping else { return }
            startDevice(beganAt: beganAt)
        }
    }

    // This read never waits for the device queue, even when a native start/stop is blocked.
    func readiness() throws -> Readiness? {
        try lock.withLock {
            if let failure { throw failure }
            guard requestedStop == nil else { throw CancellationError() }
            if let readyCapture {
                guard continuity.isCapturing else { throw SpeechFailure.captureInterrupted }
                return readyCapture
            }
            guard clock() - preparationBeganAt < preparationTimeout else { throw SpeechFailure.microphoneNotReady }
            return nil
        }
    }

    func requestStop(finishing: Bool) {
        lock.withLock {
            // Cancellation can supersede an earlier release, but never the reverse.
            if requestedStop == nil || !finishing {
                requestedStop = finishing ? .finish : .cancel
            }
            if finishing {
                continuity.requestFinish()
            } else {
                continuity.close()
            }
            // Do not publish successful EOF until the queue checks the actual engine state.
            input.stopAccepting()
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let finishing = lock.withLock { requestedStop == .finish }
                if finishing {
                    switch continuity.finishByUser(engineRunning: device?.isRunning == true) {
                    case .finish, .alreadyEnded:
                        input.finish()
                    case .interrupted:
                        reportFailure(.captureInterrupted)
                    }
                } else {
                    continuity.close()
                    input.finish()
                }
                tearDownDevice()
                continuation.resume()
            }
        }
    }

    private var isStopping: Bool { lock.withLock { requestedStop != nil || failure != nil } }

    private func startDevice(beganAt: TimeInterval? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isStopping, let device else { return }
        input.resetWarmupInput()
        let beganAt = beganAt ?? clock()
        do {
            try device.start(isCancelled: { [self] in isStopping })
            DictationPerformance.record(
                .microphoneEngineStarted, requestID: requestID, seconds: clock() - beganAt
            )
            guard !isStopping else { return }
            continuity.engineStarted(at: clock())
            pollDevice()
        } catch {
            guard !isStopping else { return }
            reportFailure(.wrapping(error))
        }
    }

    private func pollDevice() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isStopping, let device else { return }
        switch continuity.advancePreparation(
            at: clock(), engineRunning: device.isRunning, inputAvailable: input.hasWarmupInput
        ) {
        case .ready:
            if lock.withLock({ readyCapture == nil }) {
                guard let format = input.beginCapture(), device.isRunning, continuity.isCapturing else {
                    reportFailure(.captureInterrupted)
                    return
                }
                // Retained pre-roll means the recording really begins at its first frame.
                let now = clock()
                let captureStartedAt = input.captureOrigin.map { min(now, max(preparationBeganAt, $0)) } ?? now
                let published = lock.withLock {
                    guard requestedStop == nil && failure == nil else { return false }
                    readyCapture = Readiness(format: format, captureStartedAt: captureStartedAt)
                    return true
                }
                if published {
                    DictationPerformance.record(
                        .captureReady, requestID: requestID, seconds: captureStartedAt - preparationBeganAt
                    )
                }
            }
        case .restart:
            startDevice()
            return
        case .waiting:
            break
        case .failed:
            let wasReady = lock.withLock { readyCapture != nil }
            reportFailure(wasReady ? .captureInterrupted : .microphoneNotReady)
            return
        case .ended:
            return
        }
        // Check real hardware state throughout recording as well as at release. A silent
        // engine stop must not turn a captured prefix into a successful transcript.
        let interval: DispatchTimeInterval = continuity.isCapturing ? .milliseconds(20) : .milliseconds(5)
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.pollDevice()
        }
    }

    private func configurationChanged() {
        if continuity.configurationChanged(at: clock(), invalidatePreparation: {
            input.resetWarmupInput()
        }) {
            reportFailure(.captureInterrupted)
        }
    }

    private func reportFailure(_ error: SpeechFailure) {
        let report = lock.withLock {
            guard failure == nil, requestedStop != .cancel else { return false }
            failure = error
            continuity.close()
            input.finish(throwing: error)
            return true
        }
        if report { onFailure(error) }
    }

    private func tearDownDevice() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let device else { return }
        let beganAt = clock()
        device.stop()
        self.device = nil
        DictationPerformance.record(
            .microphoneStopped, requestID: requestID, seconds: clock() - beganAt
        )
    }
}

private nonisolated final class AudioEngineCaptureDevice: AudioCaptureDevice {
    private let engine = AVAudioEngine()
    private let input: AudioInputPipe
    private var observer: NSObjectProtocol?
    private var tapInstalled = false

    init(context: AudioDeviceContext) {
        input = context.input
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in context.configurationChanged() }
    }

    var isRunning: Bool { engine.isRunning }

    func start(isCancelled: @Sendable () -> Bool) throws {
        guard !isCancelled() else { throw CancellationError() }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SpeechFailure.microphonePermission
        }
        let node = engine.inputNode
        if tapInstalled {
            node.removeTap(onBus: 0)
            tapInstalled = false
        }
        guard !isCancelled() else { throw CancellationError() }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechFailure.noAudioInput
        }
        node.installTap(
            onBus: 0, bufferSize: 1024, format: nil,
            block: OnDeviceSpeechService.microphoneTap(input: input)
        )
        tapInstalled = true
        guard !isCancelled() else { throw CancellationError() }
        engine.prepare()
        guard !isCancelled() else { throw CancellationError() }
        try engine.start()
    }

    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
    }
}
