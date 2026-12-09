import Foundation
import Testing
@testable import BlurtCore

@Suite("Configurable dictation shortcut")
struct DictationShortcutTests {
    @Test func fastHoldConfigurationActivatesBeforeLegacyHold() throws {
        let legacy = DictationShortcutBinding(shortcut: .fn)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        object["mode"] = "fastHold"
        object["fastHoldDelay"] = 100
        let binding = try JSONDecoder().decode(
            DictationShortcutBinding.self, from: JSONSerialization.data(withJSONObject: object)
        )
        var state = DictationShortcutState(mode: binding.mode)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Fast hold did not arm."); return
        }
        #expect(state.beginActivation(pressID: press, at: 1.099) == false)
        #expect(state.beginActivation(pressID: press, at: 1.1) == true)
        let request = UUID()
        #expect(state.attach(requestID: request, to: press) == true)
        #expect(state.changed(isDown: false, at: 1.15) == .released(pressID: press, requestID: request))
    }

    @Test func holdKeepsTheExistingThresholdAndReleaseContract() throws {
        var state = DictationShortcutState(mode: .hold)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Hold did not arm."); return
        }
        #expect(state.beginActivation(pressID: press, at: 1.1) == false)
        #expect(state.beginActivation(pressID: press, at: 1.2) == true)
        let request = UUID()
        #expect(state.attach(requestID: request, to: press) == true)
        #expect(state.changed(isDown: false, at: 1.3) == .released(pressID: press, requestID: request))
    }

    @Test func toggleStartsImmediatelyAndStopsOnlyOnTheNextPress() {
        var state = DictationShortcutState(mode: .toggle)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Toggle did not arm."); return
        }
        #expect(state.beginActivation(pressID: press, at: 1) == true)
        let request = UUID()
        #expect(state.attach(requestID: request, to: press) == true)
        #expect(state.changed(isDown: true, at: 1.1) == .none)
        #expect(state.changed(isDown: false, at: 1.2) == .none)
        #expect(state.changed(isDown: true, at: 2) == .released(pressID: press, requestID: request))
        #expect(state.changed(isDown: true, at: 2.1) == .none)
    }

    @Test func externalCompletionDoesNotConsumeTheNextToggle() {
        var state = DictationShortcutState(mode: .toggle)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Toggle did not arm."); return
        }
        #expect(state.beginActivation(pressID: press, at: 1) == true)
        let request = UUID()
        #expect(state.attach(requestID: request, to: press) == true)
        state.recordingEnded(request)
        _ = state.changed(isDown: false, at: 2)
        guard case .armed = state.changed(isDown: true, at: 3) else {
            Issue.record("The next press should start a new dictation."); return
        }
    }

    @Test(arguments: DictationShortcutMode.allCases)
    func interruptionRevokesLateActivationAndCancelsOwnedRecording(mode: DictationShortcutMode) {
        var state = DictationShortcutState(mode: mode)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Shortcut did not arm."); return
        }

        #expect(state.beginActivation(pressID: press, at: 2) == true)
        _ = state.interrupt()
        #expect(state.attach(requestID: UUID(), to: press) == false)
        guard case .armed(let next) = state.changed(isDown: true, at: 3) else {
            Issue.record("Shortcut did not rearm."); return
        }
        #expect(state.beginActivation(pressID: next, at: 4) == true)
        let request = UUID()
        #expect(state.attach(requestID: request, to: next) == true)
        #expect(state.interrupt() == .interrupted(requestID: request))
    }

    @Test(arguments: FastHoldDelay.allCases)
    func fastHoldDelaySurvivesReleaseAndInterruption(delay: FastHoldDelay) {
        var state = DictationShortcutState(mode: .fastHold, fastHoldDelay: delay)
        for began in [1.0, 2.0, 3.0] {
            guard case .armed(let press) = state.changed(isDown: true, at: began) else {
                Issue.record("Fast hold did not rearm."); return
            }
            #expect(state.beginActivation(pressID: press, at: began + delay.seconds - 0.001) == false)
            #expect(state.beginActivation(pressID: press, at: began + delay.seconds) == true)
            if began == 2 { _ = state.interrupt() }
            else { _ = state.changed(isDown: false, at: began + delay.seconds + 0.01) }
        }
        guard case .armed(let shortPress) = state.changed(isDown: true, at: 4) else {
            Issue.record("Short tap did not arm."); return
        }
        _ = state.changed(isDown: false, at: 4 + delay.seconds / 2)
        #expect(state.beginActivation(pressID: shortPress, at: 5) == false)
    }

    @Test func legacyBindingsMigrateWithoutChangingHoldAndInvalidDelaysFail() throws {
        let binding = DictationShortcutBinding(shortcut: .fn, mode: .hold, fastHoldDelay: .milliseconds50)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(binding)) as? [String: Any])
        object.removeValue(forKey: "fastHoldDelay")
        let migrated = try JSONDecoder().decode(
            DictationShortcutBinding.self, from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(migrated.mode == .hold)
        var state = DictationShortcutState(mode: migrated.mode, fastHoldDelay: migrated.fastHoldDelay)
        guard case .armed(let press) = state.changed(isDown: true, at: 1) else {
            Issue.record("Legacy hold did not arm."); return
        }
        #expect(state.beginActivation(pressID: press, at: 1.1) == false)
        #expect(state.beginActivation(pressID: press, at: 1.2) == true)
        let fast = DictationShortcutBinding(shortcut: .fn, mode: .fastHold, fastHoldDelay: .milliseconds50)
        #expect(try JSONDecoder().decode(DictationShortcutBinding.self, from: JSONEncoder().encode(fast)) == fast)
        object["fastHoldDelay"] = -1
        let invalid = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(DictationShortcutBinding.self, from: invalid)
        }
        let caps = DictationShortcut(keyCode: 57, modifiers: [], keyLabel: "Caps Lock")
        #expect(throws: DictationShortcutBinding.ConfigurationError.self) {
            try DictationShortcutBinding.validate([.init(shortcut: caps, mode: .fastHold)])
        }
    }

    @Test func shortcutValidationAllowsSingleAndSpecialKeysAndRoundTripsConfiguration() throws {
        let custom = DictationShortcut(keyCode: 49, modifiers: [.option], keyLabel: "Space")
        #expect(custom.isValid)
        #expect(DictationShortcut.fn.isValid)
        #expect(DictationShortcut(keyCode: 0, modifiers: [], keyLabel: "A").isValid)
        #expect(DictationShortcut(keyCode: 0, modifiers: [.shift], keyLabel: "A").isValid)
        #expect(DictationShortcut(keyCode: 61, modifiers: [], keyLabel: "Right Option").isValid)
        #expect(DictationShortcut(keyCode: 53, modifiers: [], keyLabel: "Escape").isValid)
        #expect(DictationShortcut(keyCode: 122, modifiers: [], keyLabel: "F1").isValid)
        #expect(DictationShortcut(keyCode: 57, modifiers: [], keyLabel: "Caps Lock").isValid)
        #expect(!DictationShortcut(keyCode: 49, modifiers: [.option], keyLabel: "\n").isValid)
        #expect(try JSONDecoder().decode(DictationShortcut.self, from: JSONEncoder().encode(custom)) == custom)
    }

    @Test func multipleBindingsKeepFnAndRejectDuplicatePhysicalKeys() throws {
        let special = DictationShortcut(keyCode: 61, modifiers: [], keyLabel: "Right Option")
        let bindings = [
            DictationShortcutBinding(shortcut: .fn),
            DictationShortcutBinding(shortcut: special, mode: .toggle)
        ]
        try DictationShortcutBinding.validate(bindings)
        let decoded = try JSONDecoder().decode(
            [DictationShortcutBinding].self, from: JSONEncoder().encode(bindings)
        )
        #expect(decoded == bindings)
        let sameKeyDifferentLabel = DictationShortcut(keyCode: 61, modifiers: [], keyLabel: "Option R")
        #expect(throws: DictationShortcutBinding.ConfigurationError.self) {
            try DictationShortcutBinding.validate(bindings + [
                DictationShortcutBinding(shortcut: sameKeyDifferentLabel)
            ])
        }
    }

    @Test func modifierMatchingDistinguishesSidesAndCapsLockRequiresToggle() throws {
        let right = DictationShortcut(keyCode: 61, modifiers: [], keyLabel: "Right Option")
        let alternate: UInt64 = 1 << 19
        #expect(right.matchesModifierFlags(alternate | 0x40))
        #expect(!right.matchesModifierFlags(alternate | 0x20))
        #expect(!right.matchesModifierFlags(alternate | 0x40 | (1 << 18)))
        #expect(DictationShortcut.fn.matchesModifierFlags(1 << 23))
        let caps = DictationShortcut(keyCode: 57, modifiers: [], keyLabel: "Caps Lock")
        try DictationShortcutBinding.validate([.init(shortcut: caps, mode: .toggle)])
        #expect(throws: DictationShortcutBinding.ConfigurationError.self) {
            try DictationShortcutBinding.validate([.init(shortcut: caps, mode: .hold)])
        }
    }

    @Test func sharedActivityMonitoringDoesNotInterruptTheShortcutItself() {
        let function = DictationShortcut(keyCode: 79, modifiers: [], keyLabel: "F18")
        #expect(!function.isInterveningActivity(keyCode: 79, flags: 0, modifierChange: false))
        #expect(function.isInterveningActivity(keyCode: 0, flags: 0, modifierChange: false))
        #expect(function.isInterveningActivity(keyCode: 56, flags: 1 << 17, modifierChange: true))
        let chord = DictationShortcut(keyCode: 79, modifiers: [.control], keyLabel: "F18")
        #expect(!chord.isInterveningActivity(keyCode: 59, flags: 1 << 18, modifierChange: true))
        #expect(!chord.isInterveningActivity(keyCode: 79, flags: 1 << 18, modifierChange: false))
        #expect(chord.isInterveningActivity(keyCode: 79, flags: 0, modifierChange: false))
    }

    @Test func anotherShortcutCannotReleaseTheOwnersRecording() {
        var first = DictationShortcutState(mode: .hold)
        var other = DictationShortcutState(mode: .hold)
        guard case .armed(let firstPress) = first.changed(isDown: true, at: 1),
              case .armed(let otherPress) = other.changed(isDown: true, at: 1) else {
            Issue.record("Both shortcuts should arm independently."); return
        }
        let request = UUID()
        #expect(first.beginActivation(pressID: firstPress, at: 2) == true)
        #expect(first.attach(requestID: request, to: firstPress) == true)
        #expect(other.beginActivation(pressID: otherPress, at: 2) == true)
        #expect(other.attach(requestID: nil, to: otherPress) == true)
        #expect(other.changed(isDown: false, at: 3) == .released(pressID: otherPress, requestID: nil))
        #expect(first.changed(isDown: false, at: 3) == .released(pressID: firstPress, requestID: request))
    }
}
