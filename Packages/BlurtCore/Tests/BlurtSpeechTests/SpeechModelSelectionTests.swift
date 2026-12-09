import Foundation
import Testing
@testable import BlurtSpeech

@Suite("Selected model readiness")
struct SpeechModelSelectionTests {
    @Test func aSelectionStartsUnverified() {
        let selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")

        #expect(selection.engine == .standard)
        #expect(selection.localeIdentifier == "zh-CN")
        #expect(!selection.isReady)
        #expect(selection.resolvedLocaleIdentifier == nil)
        #expect(selection.status == "Not checked")
    }

    @Test func onlyTheCurrentAvailabilityRequestCanUpdateReadiness() {
        var selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")
        let oldRequest = selection.resetAvailability()
        let currentRequest = selection.resetAvailability(status: "Checking local model")

        let acceptedOld = selection.receive(installed, for: oldRequest)
        #expect(!acceptedOld)
        #expect(!selection.isReady)
        let acceptedCurrent = selection.receive(installed, for: currentRequest)
        #expect(acceptedCurrent)
        #expect(selection.isReady)
        #expect(selection.resolvedLocaleIdentifier == "zh_CN")
        #expect(selection.status == installed.description)
    }

    @Test(arguments: SelectionChange.allCases)
    func selectingAnotherConfigurationClearsTheInstalledLabel(change: SelectionChange) {
        var selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")
        let request = selection.resetAvailability()
        let accepted = selection.receive(installed, for: request)
        #expect(accepted)

        change.apply(to: &selection)

        #expect(!selection.isReady)
        #expect(selection.resolvedLocaleIdentifier == nil)
        #expect(selection.status == "Not checked")
    }

    @Test(arguments: SelectionChange.allCases)
    func anOldCompletionIsRejectedBeforeTheNextRefreshStarts(change: SelectionChange) {
        var selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")
        let oldRequest = selection.resetAvailability(status: "Checking local model")

        change.apply(to: &selection)

        let accepted = selection.receive(installed, for: oldRequest)
        #expect(!accepted)
        #expect(!selection.isReady)
        #expect(selection.resolvedLocaleIdentifier == nil)
        #expect(selection.status == "Not checked")
    }

    @Test func cancellationRejectsALateInstalledResult() {
        var selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")
        let request = selection.resetAvailability(status: "Preparing public assets")

        selection.resetAvailability(status: "Preparation cancelled")

        let accepted = selection.receive(installed, for: request)
        #expect(!accepted)
        #expect(selection.status == "Preparation cancelled")
        #expect(!selection.isReady)
    }

    @Test func preparationFailureKeepsItsReasonAndRejectsALateReadyResult() {
        var selection = SpeechModelSelection(engine: .standard, localeIdentifier: "zh-CN")
        let request = selection.resetAvailability()
        selection.receive(installed, for: request)

        selection.preparationFailed(reason: "Model directory could not be opened.")

        #expect(selection.status == "Preparation failed: Model directory could not be opened.")
        #expect(!selection.isReady)
        let accepted = selection.receive(installed, for: request)
        #expect(!accepted)
    }

    @Test func changingQwenModelsRevokesTheVerifiedDirectory() {
        var selection = SpeechModelSelection(engine: .qwen06B, localeIdentifier: "zh-CN")
        let request = selection.resetAvailability()
        let availability = SpeechAvailability(
            localeIdentifier: "zh-CN", state: .installed,
            modelDirectory: URL(fileURLWithPath: "/models/verified-small")
        )
        selection.receive(availability, for: request)
        #expect(selection.modelDirectory != nil)
        selection.select(engine: .qwen17B)
        #expect(selection.modelDirectory == nil)
        let accepted = selection.receive(availability, for: request)
        #expect(!accepted)
        #expect(!selection.isReady)
    }

    @Test func qwenReadinessRequiresAVerifiedDirectory() {
        var selection = SpeechModelSelection(engine: .qwen06B, localeIdentifier: "zh-CN")
        let request = selection.resetAvailability()
        selection.receive(installed, for: request)
        #expect(!selection.isReady)
        #expect(selection.status.contains("directory"))
    }

    private var installed: SpeechAvailability {
        SpeechAvailability(localeIdentifier: "zh_CN", state: .installed)
    }
}

enum SelectionChange: CaseIterable, Sendable {
    case engine
    case locale

    func apply(to selection: inout SpeechModelSelection) {
        switch self {
        case .engine:
            selection.select(engine: .vocabulary)
            #expect(selection.engine == .vocabulary)
        case .locale:
            selection.select(localeIdentifier: "en-US")
            #expect(selection.localeIdentifier == "en-US")
        }
    }
}
