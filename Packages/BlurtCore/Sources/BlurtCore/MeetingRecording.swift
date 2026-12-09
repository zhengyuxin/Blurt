import Foundation

public struct MeetingRecordingPreferences: Codable, Equatable, Sendable {
    public static let storageKey = "meetingRecordingPreferences"
    public var savesAudio = false
    public private(set) var retentionDays = 30

    public init() {}

    public init(savesAudio: Bool, retentionDays: Int) throws {
        guard Self.validDays(retentionDays) else { throw Failure.invalidDays }
        self.savesAudio = savesAudio
        self.retentionDays = retentionDays
    }

    public static func parseDays(_ text: String) throws -> Int {
        guard let days = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              validDays(days) else { throw Failure.invalidDays }
        return days
    }

    private static func validDays(_ days: Int) -> Bool {
        days > 0 && Double(days) * 86_400 <= Date.distantFuture.timeIntervalSinceNow
    }

    public static func load(from defaults: UserDefaults) throws -> Self {
        guard let stored = defaults.object(forKey: storageKey) else { return Self() }
        guard let data = stored as? Data else { throw Failure.invalidSettings }
        let value = try JSONDecoder().decode(Self.self, from: data)
        return try Self(savesAudio: value.savesAudio, retentionDays: value.retentionDays)
    }

    public func save(to defaults: UserDefaults) throws {
        guard Self.validDays(retentionDays) else { throw Failure.invalidDays }
        defaults.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }

    public enum Failure: Error, LocalizedError {
        case invalidDays, invalidSettings
        public var errorDescription: String? {
            switch self {
            case .invalidDays: "Enter a whole number of days greater than zero within the supported calendar range."
            case .invalidSettings: "The saved meeting recording settings are invalid. Choose them again in Privacy."
            }
        }
    }
}

public struct MeetingRecordingTrack: Codable, Equatable, Sendable {
    public let source: MeetingAudioSource
    public let startSeconds: Double
    public let duration: Double

    public init(source: MeetingAudioSource, startSeconds: Double, duration: Double) {
        self.source = source
        self.startSeconds = startSeconds
        self.duration = duration
    }
}

public struct MeetingRecording: Codable, Equatable, Sendable {
    public let retentionDays: Int
    public var tracks: [MeetingRecordingTrack] = []
    public var isFinalized = false

    public init(retentionDays: Int) { self.retentionDays = retentionDays }
}
