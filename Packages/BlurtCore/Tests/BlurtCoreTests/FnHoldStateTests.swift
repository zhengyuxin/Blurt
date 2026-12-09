import Foundation
import Testing
@testable import BlurtCore

@Suite("Fn push-to-talk ownership")
struct FnHoldStateTests {
    private func press(_ state: inout FnHoldState, at time: TimeInterval = 1) throws -> UUID {
        guard case .armed(let id) = state.flagsChanged(keyCode: 63, functionDown: true, at: time) else {
            throw Failure.didNotArm
        }
        return id
    }

    @Test func onlyThePhysicalFnModifierArmsRecording() {
        var state = FnHoldState()
        #expect(state.flagsChanged(keyCode: 56, functionDown: true, at: 1) == .none)
        #expect(state.flagsChanged(keyCode: 122, functionDown: true, at: 1) == .none)
        #expect(!state.isHeld)
        guard case .armed = state.flagsChanged(keyCode: 63, functionDown: true, at: 1) else {
            Issue.record("Fn did not arm.")
            return
        }
        #expect(state.isHeld)
    }

    @Test func activationWaitsForTheLongPressThreshold() throws {
        var state = FnHoldState()
        let id = try press(&state)
        #expect(state.beginActivation(pressID: id, at: 1.19) == false)
        #expect(state.beginActivation(pressID: id, at: 1.2) == true)
        #expect(state.beginActivation(pressID: id, at: 1.3) == false)
    }

    @Test func aShortTapCannotStartLater() throws {
        var state = FnHoldState()
        let id = try press(&state)
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 1.1)
                == .released(pressID: id, requestID: nil))
        #expect(state.beginActivation(pressID: id, at: 2) == false)
        #expect(state.attach(requestID: UUID(), to: id) == false)
    }

    @Test func releaseOnlyFinishesTheRequestAcceptedForThatHold() throws {
        var state = FnHoldState()
        let id = try press(&state)
        let request = UUID()
        #expect(state.beginActivation(pressID: id, at: 1.3) == true)
        #expect(state.attach(requestID: request, to: id) == true)
        #expect(state.flagsChanged(keyCode: 63, functionDown: true, at: 1.4) == .none)
        #expect(state.flagsChanged(keyCode: 56, functionDown: false, at: 1.5) == .none)
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 2)
                == .released(pressID: id, requestID: request))
        #expect(!state.isHeld)
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 3) == .none)
    }

    @Test func rejectedRecordingDoesNotAcquireAnUnrelatedRequest() throws {
        var state = FnHoldState()
        let id = try press(&state)
        #expect(state.beginActivation(pressID: id, at: 1.3) == true)
        #expect(state.attach(requestID: nil, to: id) == true)
        #expect(state.attach(requestID: UUID(), to: id) == false)
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 2)
                == .released(pressID: id, requestID: nil))
    }

    @Test func anOldPendingActivationCannotOwnANewHold() throws {
        var state = FnHoldState()
        let first = try press(&state)
        _ = state.flagsChanged(keyCode: 63, functionDown: false, at: 1.1)
        let second = try press(&state, at: 2)
        #expect(first != second)
        #expect(state.beginActivation(pressID: first, at: 3) == false)
        #expect(state.attach(requestID: UUID(), to: first) == false)
        #expect(state.beginActivation(pressID: second, at: 3) == true)
    }

    @Test func interruptionCancelsOnlyTheOwnedRequest() throws {
        var state = FnHoldState()
        let id = try press(&state)
        let request = UUID()
        #expect(state.beginActivation(pressID: id, at: 1.3) == true)
        #expect(state.attach(requestID: request, to: id) == true)
        #expect(state.interrupt() == .interrupted(requestID: request))
        #expect(!state.isHeld)
        #expect(state.beginActivation(pressID: id, at: 2) == false)
        #expect(state.interrupt() == .interrupted(requestID: nil))
    }

    @Test func targetActivityDuringTheHoldThresholdCannotRetargetALateStart() throws {
        var state = FnHoldState()
        let id = try press(&state)
        state.invalidatePendingActivation()
        #expect(state.beginActivation(pressID: id, at: 1.3) == false)
        #expect(state.attach(requestID: UUID(), to: id) == false)
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 1.4)
                == .released(pressID: id, requestID: nil))
        let next = try press(&state, at: 2)
        #expect(state.beginActivation(pressID: next, at: 2.3) == true)
    }

    @Test func targetActivityAfterActivationDoesNotStealTheRecordingRelease() throws {
        var state = FnHoldState()
        let id = try press(&state)
        let request = UUID()
        #expect(state.beginActivation(pressID: id, at: 1.3) == true)
        #expect(state.attach(requestID: request, to: id) == true)
        state.invalidatePendingActivation()
        #expect(state.flagsChanged(keyCode: 63, functionDown: false, at: 1.4)
                == .released(pressID: id, requestID: request))
    }

    @Test func invalidTimingNeverStartsRecording() {
        var state = FnHoldState()
        #expect(state.flagsChanged(keyCode: 63, functionDown: true, at: .nan)
                == .interrupted(requestID: nil))
        #expect(!state.isHeld)
    }

    private enum Failure: Error { case didNotArm }
}
