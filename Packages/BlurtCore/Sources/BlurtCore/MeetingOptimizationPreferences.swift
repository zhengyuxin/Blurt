import Foundation

public struct MeetingOptimizationPreferences: Codable, Equatable, Sendable {
    public static let storageKey = "meetingOptimizationPreferences"
    public let removesRepeatedFillers: Bool

    public init(removesRepeatedFillers: Bool = false) {
        self.removesRepeatedFillers = removesRepeatedFillers
    }

    public static func load(from defaults: UserDefaults) throws -> Self {
        guard let stored = defaults.object(forKey: storageKey) else { return Self() }
        guard let data = stored as? Data else { throw Failure.invalidSettings }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    public func save(to defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.storageKey)
    }

    public enum Failure: Error, LocalizedError {
        case invalidSettings
        public var errorDescription: String? {
            "The saved transcription optimization setting is invalid. Choose it again in Privacy."
        }
    }
}
