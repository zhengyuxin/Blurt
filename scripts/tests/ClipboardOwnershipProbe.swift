import AppKit
import BlurtCore
import Foundation
@testable import Blurt

@main
@MainActor
struct ClipboardOwnershipProbe {
    static func main() throws {
        if CommandLine.arguments.contains("--application-rules") {
            try checkApplicationRules()
            return
        }
        if CommandLine.arguments.contains("--expect-local"), !BlurtRuntimeProfile.supportsInsertion {
            throw Failure.wrongBuildProfile
        }
        if CommandLine.arguments.contains("--expect-sandbox"), BlurtRuntimeProfile.supportsInsertion {
            throw Failure.wrongBuildProfile
        }
        if BlurtRuntimeProfile.supportsInsertion {
            let first = try NativeApplicationIdentity.signingIdentity(processID: ProcessInfo.processInfo.processIdentifier)
            let second = try NativeApplicationIdentity.signingIdentity(processID: ProcessInfo.processInfo.processIdentifier)
            guard !first.unique.isEmpty, first.identifier == second.identifier, first.unique == second.unique else {
                throw Failure.identityMismatch
            }
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let text = "Blurt ownership fixture"
        let receipt = try SystemClipboard.export(text, to: pasteboard)
        guard SystemClipboard.stillOwns(receipt, text: text, in: pasteboard) else {
            throw Failure.missingOwnExport
        }
        guard pasteboard.setString("Different fixture text", forType: .string) else {
            throw Failure.fixtureWrite
        }
        guard !SystemClipboard.stillOwns(receipt, text: text, in: pasteboard) else {
            throw Failure.acceptedReplacedText
        }
        print("Private clipboard ownership passed; general clipboard and external input were not used.")
    }

    private static func checkApplicationRules() throws {
        let identifier = "sea5star.Blurt.SettingsLayoutTests"
        guard Bundle.main.bundleIdentifier == identifier, BlurtRuntimeProfile.supportsInsertion else {
            throw Failure.wrongBuildProfile
        }
        let defaults = UserDefaults.standard
        let previous = defaults.persistentDomain(forName: identifier)
        defer {
            if let previous { defaults.setPersistentDomain(previous, forName: identifier) }
            else { defaults.removePersistentDomain(forName: identifier) }
            defaults.synchronize()
        }
        defaults.removeObject(forKey: "insertionApplicationRules")
        let initial = BlurtModel()
        guard !initial.isTesting,
              initial.insertionAccess(for: "com.sublimetext.4") == .allowed,
              initial.insertionAccess(for: "com.apple.Safari") == .allowed,
              initial.insertionAccess(for: "com.apple.Terminal") == .copyOnly,
              initial.insertionAccess(for: "com.microsoft.teams2") == .copyOnly else {
            throw Failure.rulesMismatch
        }
        let overrides = try InsertionApplicationRules.encode([
            .init(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .copyOnly),
            .init(bundleIdentifier: "com.microsoft.teams2", applicationName: "Teams", mode: .allow)
        ])
        defaults.set(overrides, forKey: "insertionApplicationRules")
        let restored = BlurtModel()
        guard restored.insertionAccess(for: "com.apple.Safari") == .copyOnly,
              restored.insertionAccess(for: "com.microsoft.teams2") == .allowed else {
            throw Failure.rulesMismatch
        }
        defaults.set("invalid fixture", forKey: "insertionApplicationRules")
        let invalid = BlurtModel()
        guard invalid.insertionApplicationRulesError != nil,
              invalid.insertionAccess(for: "com.sublimetext.4") == .copyOnly,
              invalid.insertionAccess(for: "com.apple.Safari") == .copyOnly else {
            throw Failure.rulesMismatch
        }
        print("Application rule persistence and fail-closed loading passed in the probe's own domain.")
    }

    enum Failure: Error {
        case wrongBuildProfile, identityMismatch, rulesMismatch
        case missingOwnExport, fixtureWrite, acceptedReplacedText
    }
}
