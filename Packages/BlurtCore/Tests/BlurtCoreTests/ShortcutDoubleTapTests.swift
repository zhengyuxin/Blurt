import Foundation
import Testing
@testable import BlurtCore

@Suite("Explicit shortcut double tap")
struct ShortcutDoubleTapTests {
    @Test func firesOnlyAfterTheSecondShortTapIsReleased() {
        var detector = ShortcutDoubleTapState()
        let context = UUID()
        #expect(detector.changed(isDown: true, at: 1, contextID: context) == false)
        #expect(detector.changed(isDown: false, at: 1.08, contextID: context) == false)
        #expect(detector.changed(isDown: true, at: 1.2, contextID: context) == false)
        #expect(detector.changed(isDown: false, at: 1.28, contextID: context) == true)
        #expect(detector.changed(isDown: false, at: 1.29, contextID: context) == false)
    }

    @Test(arguments: [0.21, 0.6])
    func longHoldsAndWidelySeparatedTapsDoNotInsert(delay: Double) {
        var detector = ShortcutDoubleTapState()
        let context = UUID()
        _ = detector.changed(isDown: true, at: 1, contextID: context)
        _ = detector.changed(isDown: false, at: 1 + delay, contextID: context)
        _ = detector.changed(isDown: true, at: 2, contextID: context)
        #expect(detector.changed(isDown: false, at: 2.05, contextID: context) == false)
    }

    @Test func aNewReviewOrSelectionCannotCompleteAnOldGesture() {
        var detector = ShortcutDoubleTapState()
        let first = UUID()
        let second = UUID()
        _ = detector.changed(isDown: true, at: 1, contextID: first)
        _ = detector.changed(isDown: false, at: 1.05, contextID: first)
        _ = detector.changed(isDown: true, at: 1.1, contextID: second)
        #expect(detector.changed(isDown: false, at: 1.15, contextID: second) == false)
    }

    @Test func twoShortTapsOutsideTheDoubleTapWindowDoNotInsert() {
        var detector = ShortcutDoubleTapState()
        let context = UUID()
        _ = detector.changed(isDown: true, at: 1, contextID: context)
        _ = detector.changed(isDown: false, at: 1.05, contextID: context)
        _ = detector.changed(isDown: true, at: 1.6, contextID: context)
        #expect(detector.changed(isDown: false, at: 1.65, contextID: context) == false)
    }

    @Test func interveningTypingAndUnavailableTargetsInvalidateTheFirstTap() {
        var detector = ShortcutDoubleTapState()
        let context = UUID()
        _ = detector.changed(isDown: true, at: 1, contextID: context)
        _ = detector.changed(isDown: false, at: 1.05, contextID: context)
        detector.interrupt()
        _ = detector.changed(isDown: true, at: 1.1, contextID: context)
        #expect(detector.changed(isDown: false, at: 1.15, contextID: context) == false)
        _ = detector.changed(isDown: true, at: 1.2, contextID: nil)
        #expect(detector.changed(isDown: false, at: 1.25, contextID: context) == false)
    }

    @Test func repeatsAndInvalidTimeCannotProduceAnotherInsertion() {
        var detector = ShortcutDoubleTapState()
        let context = UUID()
        _ = detector.changed(isDown: true, at: 1, contextID: context)
        #expect(detector.changed(isDown: true, at: 1.01, contextID: context) == false)
        _ = detector.changed(isDown: false, at: 1.05, contextID: context)
        #expect(detector.changed(isDown: true, at: 0.9, contextID: context) == false)
        #expect(detector.changed(isDown: false, at: .nan, contextID: context) == false)
    }
}
