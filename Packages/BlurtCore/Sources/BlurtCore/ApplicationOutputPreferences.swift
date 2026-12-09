import Foundation

public enum DictationResultVariant: String, Codable, CaseIterable, Sendable {
    case original, chinese, english

    public var title: String {
        switch self {
        case .original: "Original"
        case .chinese: "Simplified Chinese"
        case .english: "English"
        }
    }

    public var preferenceTitle: String {
        switch self {
        case .original: "Original transcription"
        case .chinese: "Polished Chinese"
        case .english: "Polished English"
        }
    }
}

public struct DictationApplication: Codable, Equatable, Sendable {
    public let bundleIdentifier: String
    public let applicationName: String

    public init?(bundleIdentifier: String, applicationName: String?) {
        guard InsertionApplicationPolicy.access(bundleIdentifier: bundleIdentifier, mode: .allow) != .prohibited else {
            return nil
        }
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = InsertionApplicationPolicy.applicationName(applicationName, bundleIdentifier: bundleIdentifier)
    }
}

public struct ApplicationOutputPreference: Codable, Equatable, Identifiable, Sendable {
    public let application: DictationApplication
    public let variant: DictationResultVariant
    public var id: String { application.bundleIdentifier }

    public init(application: DictationApplication, variant: DictationResultVariant) {
        self.application = application
        self.variant = variant
    }
}

public enum ApplicationOutputPreferences {
    private struct Envelope: Codable {
        let version: Int
        let preferences: [ApplicationOutputPreference]
    }

    public static func selection(
        for application: DictationApplication?, in preferences: [ApplicationOutputPreference],
        fallback: DictationResultVariant
    ) -> DictationResultVariant {
        preferences.first { $0.id == application?.bundleIdentifier }?.variant ?? fallback
    }

    public static func decode(_ data: Data?) throws -> [ApplicationOutputPreference] {
        guard let data else { return [] }
        guard data.count <= 131_072 else { throw ApplicationOutputPreferenceError.invalidStorage }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1 else { throw ApplicationOutputPreferenceError.invalidStorage }
        try validate(envelope.preferences)
        return envelope.preferences
    }

    public static func encode(_ preferences: [ApplicationOutputPreference]) throws -> Data {
        try validate(preferences)
        let data = try JSONEncoder().encode(Envelope(version: 1, preferences: preferences))
        guard data.count <= 131_072 else { throw ApplicationOutputPreferenceError.invalidStorage }
        return data
    }

    public static func applying(
        _ preference: ApplicationOutputPreference, to preferences: [ApplicationOutputPreference]
    ) throws -> [ApplicationOutputPreference] {
        try validate(preferences)
        let updated = preferences.filter { $0.id != preference.id } + [preference]
        try validate(updated)
        return updated.sorted {
            $0.application.applicationName.localizedCaseInsensitiveCompare($1.application.applicationName) == .orderedAscending
        }
    }

    private static func validate(_ preferences: [ApplicationOutputPreference]) throws {
        guard preferences.count <= 256, Set(preferences.map(\.id)).count == preferences.count,
              preferences.allSatisfy({
                  DictationApplication(
                    bundleIdentifier: $0.id, applicationName: $0.application.applicationName
                  ) == $0.application
              }) else { throw ApplicationOutputPreferenceError.invalidStorage }
    }
}

public enum ApplicationOutputPreferenceError: Error, LocalizedError {
    case invalidStorage

    public var errorDescription: String? {
        "Application output preferences are invalid or exceed the storage limit. No preference changes were saved."
    }
}
