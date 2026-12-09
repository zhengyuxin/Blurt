import BlurtCore
import Foundation
import Observation

@MainActor
@Observable
final class MeetingRecordingSettings {
    private(set) var preferences = MeetingRecordingPreferences()
    private(set) var error: String?
    private(set) var isAvailable = true
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        do {
            if let defaults { preferences = try MeetingRecordingPreferences.load(from: defaults) }
        } catch {
            isAvailable = false
            self.error = "Load recording settings: \(error.localizedDescription) Audio saving remains off until you save valid settings."
        }
    }

    @discardableResult
    func save(savesAudio: Bool? = nil, days: String? = nil) -> Bool {
        do {
            let candidate = try MeetingRecordingPreferences(
                savesAudio: savesAudio ?? preferences.savesAudio,
                retentionDays: try days.map(MeetingRecordingPreferences.parseDays) ?? preferences.retentionDays
            )
            if let defaults { try candidate.save(to: defaults) }
            preferences = candidate
            isAvailable = true
            error = nil
            return true
        } catch {
            self.error = "Save recording settings: \(error.localizedDescription)"
            return false
        }
    }
}
