import BlurtCore
import Foundation
import Observation

@MainActor
@Observable
final class MeetingOptimizationSettings {
    private(set) var preferences = MeetingOptimizationPreferences()
    private(set) var error: String?
    private(set) var isAvailable = true
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        do {
            if let defaults { preferences = try MeetingOptimizationPreferences.load(from: defaults) }
        } catch {
            isAvailable = false
            self.error = "Load transcription optimization: \(error.localizedDescription) Choose the setting again before starting a new session."
        }
    }

    @discardableResult
    func save(removesRepeatedFillers: Bool) -> Bool {
        do {
            let candidate = MeetingOptimizationPreferences(removesRepeatedFillers: removesRepeatedFillers)
            if let defaults { try candidate.save(to: defaults) }
            preferences = candidate
            error = nil
            isAvailable = true
            return true
        } catch {
            self.error = "Save transcription optimization: \(error.localizedDescription)"
            return false
        }
    }
}
