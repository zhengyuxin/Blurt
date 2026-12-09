import Testing
@testable import BlurtSpeech

@Suite("Microphone continuity")
struct CaptureContinuityTests {
    @Test func configurationChangeCannotBecomeSuccessfulEOF() {
        let continuity = recording()
        #expect(continuity.configurationChanged())
        #expect(continuity.finishByUser(engineRunning: true) == .interrupted)
    }

    @Test func stoppedEngineCannotFinalizeAPrefixWithoutNotification() {
        let continuity = recording()
        #expect(continuity.finishByUser(engineRunning: false) == .interrupted)
    }

    @Test func normalStopIsNotReclassifiedByItsOwnTeardown() {
        let continuity = recording()
        #expect(continuity.finishByUser(engineRunning: true) == .finish)
        #expect(!continuity.configurationChanged())
        #expect(continuity.finishByUser(engineRunning: false) == .alreadyEnded)
    }

    @Test func asynchronousReleaseStillChecksTheEngineBeforeSuccessfulEOF() {
        let continuity = recording()
        continuity.requestFinish()
        #expect(!continuity.isCapturing)
        #expect(continuity.finishByUser(engineRunning: false) == .interrupted)
    }

    @Test func configurationChangeWhileReleaseWaitsForDeviceQueueIsAnInterruption() {
        let continuity = recording()
        continuity.requestFinish()
        #expect(continuity.configurationChanged(at: 0.3))
        #expect(continuity.finishByUser(engineRunning: true) == .interrupted)
    }

    @Test func delayedFinishKeepsItsOwnTeardownOutOfContinuityChecks() {
        let continuity = recording()
        continuity.requestFinish()
        #expect(continuity.finishByUser(engineRunning: true) == .finish)
        #expect(!continuity.configurationChanged())
    }

    @Test func cancellationDoesNotBecomeAnotherInterruption() {
        let continuity = recording()
        continuity.close()
        #expect(!continuity.configurationChanged())
        #expect(continuity.finishByUser(engineRunning: false) == .alreadyEnded)
    }

    @Test func setupChangesBeforeCaptureAreNotLostSpeech() {
        let continuity = CaptureContinuity()
        #expect(!continuity.configurationChanged())
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 0.25, engineRunning: true, inputAvailable: true
        ) == .ready)
        #expect(continuity.finishByUser(engineRunning: true) == .finish)
    }

    @Test func delayedStartupNotificationWaitsForReadinessInsteadOfInterrupting() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        // Native input negotiation can precede start, with its notification arriving later.
        continuity.engineStarted(at: 0.7)
        #expect(continuity.advancePreparation(
            at: 0.72, engineRunning: true, inputAvailable: true
        ) == .waiting)
        #expect(!continuity.isCapturing)
        #expect(!continuity.configurationChanged(at: 0.788))
        #expect(continuity.advancePreparation(
            at: 0.99, engineRunning: true, inputAvailable: true
        ) == .waiting)
        #expect(continuity.advancePreparation(
            at: 1.05, engineRunning: true, inputAvailable: true
        ) == .ready)
        #expect(continuity.isCapturing)
        #expect(continuity.finishByUser(engineRunning: true) == .finish)
    }

    @Test func noFramesMeansTheMicrophoneIsNotReady() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 0.25, engineRunning: true, inputAvailable: false
        ) == .waiting)
        #expect(!continuity.isCapturing)
        #expect(continuity.advancePreparation(
            at: 3, engineRunning: true, inputAvailable: false
        ) == .failed)
    }

    @Test func startupDeadlineCannotBeExtendedByRepeatedChanges() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        for time in [0.2, 0.4, 0.6, 1.0, 2.0, 2.9] {
            #expect(!continuity.configurationChanged(at: time))
        }
        #expect(continuity.advancePreparation(
            at: 3, engineRunning: true, inputAvailable: true
        ) == .failed)
        #expect(!continuity.isCapturing)
    }

    @Test func stoppedEngineCanRestartOnlyDuringPreparationAndOnlyTwice() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 0.25, engineRunning: false, inputAvailable: true
        ) == .restart)
        continuity.engineStarted(at: 0.3)
        #expect(continuity.advancePreparation(
            at: 0.6, engineRunning: false, inputAvailable: true
        ) == .restart)
        continuity.engineStarted(at: 0.7)
        #expect(continuity.advancePreparation(
            at: 1, engineRunning: false, inputAvailable: true
        ) == .failed)
        #expect(!continuity.isCapturing)
        #expect(continuity.advancePreparation(
            at: 1.5, engineRunning: true, inputAvailable: true
        ) == .failed)
    }

    @Test func restartMustWaitForANewQuietInterval() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 0.25, engineRunning: false, inputAvailable: true
        ) == .restart)
        continuity.engineStarted(at: 0.4)
        #expect(continuity.advancePreparation(
            at: 0.5, engineRunning: true, inputAvailable: true
        ) == .waiting)
        #expect(continuity.advancePreparation(
            at: 0.7, engineRunning: true, inputAvailable: true
        ) == .ready)
    }

    @Test func cancelledPreparationCannotStartOrRestartLater() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        continuity.close()
        #expect(!continuity.configurationChanged(at: 0.1))
        continuity.engineStarted(at: 0.2)
        continuity.prepare(at: 0.3)
        #expect(continuity.advancePreparation(
            at: 1, engineRunning: false, inputAvailable: true
        ) == .ended)
        #expect(!continuity.isCapturing)
    }

    @Test func configurationChangeAfterReadinessIsStillAnInterruption() {
        let continuity = recording()
        #expect(continuity.configurationChanged(at: 0.3))
        #expect(continuity.advancePreparation(
            at: 0.7, engineRunning: true, inputAvailable: true
        ) == .failed)
        #expect(continuity.finishByUser(engineRunning: true) == .interrupted)
    }

    @Test func aStoppedRecordingCannotUseThePreparationRetry() {
        let continuity = recording()
        #expect(continuity.advancePreparation(
            at: 0.5, engineRunning: false, inputAvailable: true
        ) == .failed)
        #expect(continuity.finishByUser(engineRunning: true) == .interrupted)
    }

    @Test func invalidPreparationTimeCannotStartRecording() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: .nan)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 1, engineRunning: true, inputAvailable: true
        ) == .failed)
        #expect(!continuity.isCapturing)
    }

    @Test func readinessReadsWarmupInputOnlyAfterTheQuietWindow() {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        var reads = 0
        func inputAvailable() -> Bool {
            reads += 1
            return true
        }
        let waiting = continuity.advancePreparation(
            at: 0.2, engineRunning: true, inputAvailable: inputAvailable()
        )
        #expect(waiting == .waiting)
        #expect(reads == 0)
        let ready = continuity.advancePreparation(
            at: 0.25, engineRunning: true, inputAvailable: inputAvailable()
        )
        #expect(ready == .ready)
        #expect(reads == 1)
    }

    private func recording() -> CaptureContinuity {
        let continuity = CaptureContinuity()
        continuity.prepare(at: 0)
        continuity.engineStarted(at: 0)
        #expect(continuity.advancePreparation(
            at: 0.25, engineRunning: true, inputAvailable: true
        ) == .ready)
        return continuity
    }
}
