import AVFoundation
import Dispatch
import Foundation
import Testing
@testable import BlurtSpeech

// The fake's state is shared with the test only through this lock. The fake device
// itself, like the real engine, belongs exclusively to the serial device queue.
private nonisolated final class DeviceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var context: AudioDeviceContext?
    private var log: [String] = []
    private var running = false
    private var errors: [SpeechFailure] = []
    private var mainThreadAccess = false
    private var gateTimedOut = false
    private var starts = 0
    private let blockedStart: Int?
    private let blocksConstruction: Bool
    private let blocksStop: Bool
    private let providesWarmup: Bool
    private let constructionGate = DispatchSemaphore(value: 0)
    private let startGate = DispatchSemaphore(value: 0)
    private let stopGate = DispatchSemaphore(value: 0)

    init(
        blockedStart: Int? = nil, blocksConstruction: Bool = false,
        blocksStop: Bool = false, providesWarmup: Bool = true
    ) {
        self.blockedStart = blockedStart
        self.blocksConstruction = blocksConstruction
        self.blocksStop = blocksStop
        self.providesWarmup = providesWarmup
    }

    var events: [String] { lock.withLock { log } }
    var failures: [SpeechFailure] { lock.withLock { errors } }
    var usedMainThread: Bool { lock.withLock { mainThreadAccess } }
    var timedOut: Bool { lock.withLock { gateTimedOut } }
    var startCount: Int { lock.withLock { starts } }
    var isRunning: Bool {
        get { lock.withLock { running } }
        set { lock.withLock { running = newValue } }
    }

    func record(_ event: String) {
        lock.withLock {
            log.append(event)
            mainThreadAccess = mainThreadAccess || Thread.isMainThread
        }
    }

    func recordFailure(_ failure: SpeechFailure) { lock.withLock { errors.append(failure) } }

    func construct(_ context: AudioDeviceContext) {
        lock.withLock { self.context = context }
        record("construct")
        if blocksConstruction { wait(constructionGate) }
    }

    func start() throws {
        let count = lock.withLock {
            starts += 1
            return starts
        }
        record("start\(count)")
        if count == blockedStart { wait(startGate) }
        // Simulates a native start that finishes even after cancellation, including
        // a late callback. The session, not this deliberately uncooperative fake,
        // must prevent it from publishing readiness or retaining any audio.
        isRunning = true
        if providesWarmup { try emitFrame() }
        record("started\(count)")
    }

    func stop() {
        record("stop")
        if blocksStop { wait(stopGate) }
        isRunning = false
        notifyConfigurationChange()
        record("stopped")
    }

    func notifyConfigurationChange() {
        let current: AudioDeviceContext? = lock.withLock { self.context }
        current?.configurationChanged()
    }

    func emitFrame(rate: Double = 48_000) throws {
        // Read the property first: a same-named local in the #require expression
        // does not type-check on older Swift compilers.
        let current: AudioDeviceContext? = lock.withLock { self.context }
        let deviceContext = try #require(current)
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        buffer.frameLength = 16
        let samples = try #require(buffer.floatChannelData)
        for index in 0..<16 { samples[0][index] = 0.25 }
        deviceContext.input.append(buffer)
    }

    func releaseConstruction() { constructionGate.signal() }
    func releaseStart() { startGate.signal() }
    func releaseStop() { stopGate.signal() }

    private func wait(_ gate: DispatchSemaphore) {
        if gate.wait(timeout: .now() + 5) == .timedOut {
            lock.withLock { gateTimedOut = true }
        }
    }
}

private nonisolated final class FakeAudioDevice: AudioCaptureDevice {
    private let probe: DeviceProbe

    init(context: AudioDeviceContext, probe: DeviceProbe) {
        self.probe = probe
        probe.construct(context)
    }

    var isRunning: Bool { probe.isRunning }
    func start(isCancelled: @Sendable () -> Bool) throws { try probe.start() }
    func stop() { probe.stop() }
    deinit { probe.record("destroy") }
}

private nonisolated final class DeviceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 0.0
    var now: Double {
        get { lock.withLock { time } }
        set { lock.withLock { time = newValue } }
    }
}

private struct DeviceWaitTimeout: Error {}

@MainActor
private func waitUntil(_ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while try !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("The fake device did not reach its expected state.")
            throw DeviceWaitTimeout()
        }
        try await Task.sleep(for: .milliseconds(1))
    }
}

private func drain(_ queue: DispatchQueue) async {
    await withCheckedContinuation { continuation in
        queue.async { continuation.resume() }
    }
}

@MainActor
private struct DeviceFixture {
    let queue = DispatchQueue(label: "BlurtTests.audio-device")
    let clock = DeviceClock()
    let probe: DeviceProbe
    let input: AudioInputPipe
    let session: AudioDeviceSession

    init(probe: DeviceProbe = DeviceProbe()) {
        self.probe = probe
        let input = AudioInputPipe(
            waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { probe.recordFailure($0) }
        )
        self.input = input
        let clock = clock
        session = AudioDeviceSession(
            requestID: UUID(), input: input, queue: queue,
            factory: { FakeAudioDevice(context: $0, probe: probe) },
            clock: { clock.now }, onFailure: { probe.recordFailure($0) }
        )
    }

    func start() async {
        session.start()
        await drain(queue)
    }

    func becomeReady() async throws {
        await start()
        clock.now = 0.25
        try await waitUntil { try session.readiness() != nil }
    }

    func cancel() async {
        session.requestStop(finishing: false)
        await session.stop()
    }
}

@Suite("Serial audio device lifecycle")
@MainActor
struct AudioDeviceSessionTests {
    @Test(arguments: [0, 150])
    func qwenValidationStartsWhileMicrophoneIsStillStarting(termCount: Int) async throws {
        let probe = DeviceProbe(blockedStart: 1)
        let queue = DispatchQueue(label: "BlurtTests.parallel-preparation")
        let service = OnDeviceSpeechService(
            deviceFactory: { FakeAudioDevice(context: $0, probe: probe) },
            deviceQueue: queue, microphoneAuthorized: { true }
        )
        defer { service.cancelCurrent(); probe.releaseStart() }
        var events: [SpeechCaptureEvent] = []
        let directory = URL(fileURLWithPath: "/nonexistent/Blurt-preload-fixture")
        try service.start(
            requestID: UUID(), engine: .qwen06B, localeIdentifier: "en-US",
            canonicalTerms: (0..<termCount).map { "FixtureTerm\($0)" },
            modelDirectory: directory, modelValidator: {
                probe.record("verify-model")
                try await Task.sleep(for: .seconds(30))
                return directory
            }
        ) { events.append($0) }
        try await waitUntil { probe.events.contains("start1") }
        try await waitUntil { probe.events.contains("verify-model") }
        #expect(!probe.events.contains("started1"))
        #expect(events.isEmpty)
        service.cancelCurrent()
        probe.releaseStart()
        try await waitUntil { !service.isBusy }
        #expect(events.isEmpty)
    }

    @Test(arguments: [false, true])
    func blockedStartupDoesNotBlockTheMainActorAndCleanupExcludesANewRun(release: Bool) async throws {
        let probe = DeviceProbe(blockedStart: 1, blocksStop: true, providesWarmup: false)
        defer { probe.releaseStart(); probe.releaseStop() }
        let queue = DispatchQueue(label: "BlurtTests.service-device")
        let service = OnDeviceSpeechService(
            deviceFactory: { FakeAudioDevice(context: $0, probe: probe) },
            deviceQueue: queue, microphoneAuthorized: { true }
        )
        var events: [SpeechCaptureEvent] = []
        let id = UUID()
        try service.start(
            requestID: id, engine: .standard, localeIdentifier: "en-US", canonicalTerms: []
        ) { events.append($0) }
        try await waitUntil { probe.events.contains("start1") }

        var heartbeat = false
        let mainActorWork = Task { @MainActor in heartbeat = true }
        await mainActorWork.value
        #expect(heartbeat)
        #expect(!probe.events.contains("started1"))
        #expect(!probe.usedMainThread)
        if release {
            service.finish(requestID: id)
            #expect(events.contains {
                if case .failed(id, .captureInterrupted, _) = $0 { return true }
                return false
            })
        } else {
            service.cancel(requestID: id)
            #expect(events.isEmpty)
        }
        #expect(service.isBusy)
        #expect(throws: SpeechFailure.alreadyRecording) {
            try service.start(
                requestID: UUID(), engine: .standard, localeIdentifier: "en-US", canonicalTerms: []
            ) { _ in }
        }

        probe.releaseStart()
        try await waitUntil { probe.events.contains("stop") }
        #expect(service.isBusy)
        #expect(!events.contains { if case .started = $0 { true } else { false } })
        #expect(throws: SpeechFailure.alreadyRecording) {
            try service.start(
                requestID: UUID(), engine: .standard, localeIdentifier: "en-US", canonicalTerms: []
            ) { _ in }
        }
        probe.releaseStop()
        try await waitUntil { !service.isBusy }
        #expect(probe.events.last == "destroy")
        #expect(!probe.timedOut)
        #expect(!probe.usedMainThread)

        let nextID = UUID()
        try service.start(
            requestID: nextID, engine: .standard, localeIdentifier: "en-US", canonicalTerms: []
        ) { events.append($0) }
        try await waitUntil { probe.startCount == 2 }
        service.cancel(requestID: id)
        service.finish(requestID: id)
        #expect(service.isBusy)
        service.cancel(requestID: nextID)
        probe.releaseStop()
        try await waitUntil { !service.isBusy }
        #expect(probe.events.filter { $0 == "destroy" }.count == 2)
    }

    @Test func cancellationDuringConstructionNeverCallsHardwareStart() async throws {
        let probe = DeviceProbe(blocksConstruction: true)
        defer { probe.releaseConstruction() }
        let fixture = DeviceFixture(probe: probe)
        fixture.session.start()
        try await waitUntil { probe.events.contains("construct") }
        fixture.session.requestStop(finishing: false)
        let cleanup = Task { await fixture.session.stop() }
        probe.releaseConstruction()
        await cleanup.value
        #expect(probe.startCount == 0)
        #expect(probe.events == ["construct", "stop", "stopped", "destroy"])
        #expect(!probe.usedMainThread)
        #expect(!probe.timedOut)
    }

    @Test func delayedStartupAfterCancellationCannotPublishReadinessOrAudio() async throws {
        let probe = DeviceProbe(blockedStart: 1)
        defer { probe.releaseStart() }
        let fixture = DeviceFixture(probe: probe)
        fixture.session.start()
        try await waitUntil { probe.events.contains("start1") }
        fixture.session.requestStop(finishing: false)
        let cleanup = Task { await fixture.session.stop() }
        fixture.clock.now = 1
        probe.releaseStart()
        await cleanup.value
        #expect(throws: CancellationError.self) { try fixture.session.readiness() }
        #expect(!fixture.input.hasWarmupInput)
        #expect(fixture.input.beginCapture() == nil)
        var count = 0
        for try await _ in fixture.input.stream { count += 1 }
        #expect(count == 0)
        #expect(probe.failures.isEmpty)
        #expect(probe.events.last == "destroy")
    }

    @Test func deadlineRemainsReadableWhileHardwareStartIsBlocked() async throws {
        let probe = DeviceProbe(blockedStart: 1)
        defer { probe.releaseStart() }
        let fixture = DeviceFixture(probe: probe)
        fixture.session.start()
        try await waitUntil { probe.events.contains("start1") }
        fixture.clock.now = 3
        #expect(throws: SpeechFailure.microphoneNotReady) { try fixture.session.readiness() }
        #expect(!probe.events.contains("started1"))
        fixture.session.requestStop(finishing: false)
        probe.releaseStart()
        await fixture.session.stop()
        #expect(!fixture.session.continuity.isCapturing)
    }

    @Test func readinessRequiresTheQuietWindowAndFreshPostChangeFrames() async throws {
        let fixture = DeviceFixture()
        await fixture.start()
        fixture.clock.now = 0.2
        #expect(try fixture.session.readiness() == nil)
        fixture.probe.notifyConfigurationChange()
        #expect(!fixture.input.hasWarmupInput)
        fixture.clock.now = 0.45
        await drain(fixture.queue)
        #expect(try fixture.session.readiness() == nil)
        fixture.clock.now = 0.5
        try fixture.probe.emitFrame(rate: 24_000)
        try await waitUntil { try fixture.session.readiness() != nil }
        #expect(try fixture.session.readiness()?.format.sampleRate == 24_000)
        let readyAt = try #require(fixture.session.readiness()?.captureStartedAt)
        #expect(readyAt == 0.5)
        fixture.clock.now = 0.7
        #expect(try fixture.session.readiness()?.captureStartedAt == readyAt)
        fixture.probe.notifyConfigurationChange()
        #expect(throws: SpeechFailure.captureInterrupted) { try fixture.session.readiness() }
        await #expect(throws: SpeechFailure.captureInterrupted) {
            for try await _ in fixture.input.stream {}
        }
        await fixture.cancel()
    }

    @Test func stoppedPreparationRestartsWithoutWaitingBeforeTheNewQuietWindow() async throws {
        let fixture = DeviceFixture()
        await fixture.start()
        do {
            fixture.clock.now = 0.02
            fixture.probe.isRunning = false
            fixture.probe.notifyConfigurationChange()
            try await waitUntil { fixture.probe.startCount == 2 }
            await drain(fixture.queue)
            #expect(try fixture.session.readiness() == nil)
            #expect(!fixture.session.continuity.isCapturing)
            fixture.clock.now = 0.26
            #expect(try fixture.session.readiness() == nil)
            fixture.clock.now = 0.28
            try await waitUntil { try fixture.session.readiness() != nil }
            #expect(fixture.probe.startCount == 2)
            #expect(fixture.probe.failures.isEmpty)
            await fixture.cancel()
        } catch {
            await fixture.cancel()
            throw error
        }
    }

    @Test func cancellationWhileRouteRestartIsBlockedCannotResurrectCapture() async throws {
        let probe = DeviceProbe(blockedStart: 2)
        defer { probe.releaseStart() }
        let fixture = DeviceFixture(probe: probe)
        await fixture.start()
        probe.isRunning = false
        fixture.clock.now = 0.25
        try await waitUntil { probe.startCount == 2 }
        fixture.session.requestStop(finishing: false)
        probe.releaseStart()
        await fixture.session.stop()
        #expect(throws: CancellationError.self) { try fixture.session.readiness() }
        #expect(!fixture.input.hasWarmupInput)
        #expect(probe.events.last == "destroy")
        #expect(!probe.timedOut)
    }

    @Test func releaseChecksActualEngineStateRatherThanLastReadySnapshot() async throws {
        let fixture = DeviceFixture()
        try await fixture.becomeReady()
        fixture.session.requestStop(finishing: true)
        fixture.probe.isRunning = false
        try fixture.probe.emitFrame()
        await fixture.session.stop()
        #expect(fixture.probe.failures == [.captureInterrupted])
        await #expect(throws: SpeechFailure.captureInterrupted) {
            for try await _ in fixture.input.stream {}
        }
    }

    @Test func silentEngineStopDuringRecordingIsDetectedWithoutAConfigurationNotification() async throws {
        let fixture = DeviceFixture()
        try await fixture.becomeReady()
        fixture.probe.isRunning = false
        try await waitUntil { fixture.probe.failures == [.captureInterrupted] }
        #expect(throws: SpeechFailure.captureInterrupted) { try fixture.session.readiness() }
        await #expect(throws: SpeechFailure.captureInterrupted) {
            for try await _ in fixture.input.stream {}
        }
        await fixture.cancel()
    }

    @Test func normalReleaseRejectsLateFramesAndIgnoresItsOwnStopNotification() async throws {
        let fixture = DeviceFixture()
        try await fixture.becomeReady()
        try fixture.probe.emitFrame()
        fixture.session.requestStop(finishing: true)
        #expect(!fixture.session.continuity.isCapturing)
        try fixture.probe.emitFrame()
        await fixture.session.stop()
        var count = 0
        for try await frame in fixture.input.stream {
            #expect(frame.buffer.format.commonFormat == .pcmFormatFloat32)
            count += 1
        }
        #expect(count == 1)
        #expect(fixture.probe.failures.isEmpty)
        #expect(!fixture.probe.usedMainThread)
    }

    @Test func configurationChangeBetweenReleaseAndDeviceStopStillFailsTheStream() async throws {
        let fixture = DeviceFixture()
        try await fixture.becomeReady()
        fixture.session.requestStop(finishing: true)
        fixture.probe.notifyConfigurationChange()
        await fixture.session.stop()
        #expect(fixture.probe.failures == [.captureInterrupted])
        await #expect(throws: SpeechFailure.captureInterrupted) {
            for try await _ in fixture.input.stream {}
        }
    }

    @Test func oldCleanupCannotStopAnotherSessionOnTheSameExecutor() async throws {
        let old = DeviceFixture()
        try await old.becomeReady()
        await old.cancel()
        let nextProbe = DeviceProbe()
        let nextInput = AudioInputPipe(
            waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { _ in }
        )
        let clock = old.clock
        let next = AudioDeviceSession(
            requestID: UUID(), input: nextInput, queue: old.queue,
            factory: { FakeAudioDevice(context: $0, probe: nextProbe) },
            clock: { clock.now }, onFailure: { nextProbe.recordFailure($0) }
        )
        next.start()
        await drain(old.queue)
        clock.now = 0.5
        try await waitUntil { try next.readiness() != nil }
        old.probe.notifyConfigurationChange()
        await old.session.stop()
        #expect(nextProbe.isRunning)
        #expect(nextProbe.events.filter { $0 == "stop" }.isEmpty)
        #expect(try next.readiness() != nil)
        next.requestStop(finishing: false)
        await next.stop()
    }
}
