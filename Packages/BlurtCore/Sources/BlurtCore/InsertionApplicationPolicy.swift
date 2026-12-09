import Foundation

public enum InsertionApplicationMode: String, Codable, CaseIterable, Sendable {
    case defaultRule, allow, copyOnly

    public var title: String {
        switch self {
        case .defaultRule: "Default"
        case .allow: "Allow Insert"
        case .copyOnly: "Copy only"
        }
    }
}

public enum InsertionApplicationAccess: Equatable, Sendable {
    case allowed, copyOnly, prohibited
}

public enum InsertionApplicationDefault: String, CaseIterable, Sendable {
    case insert, copyOnly

    public var title: String {
        switch self {
        case .insert: "Insert"
        case .copyOnly: "Copy only"
        }
    }
}

public enum InsertionApplicationDefaultRestriction: Equatable, Sendable {
    case terminal, priorTeamsScope
}

public struct InsertionApplicationRule: Codable, Equatable, Identifiable, Sendable {
    public let bundleIdentifier: String
    public let applicationName: String
    public let mode: InsertionApplicationMode
    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, applicationName: String, mode: InsertionApplicationMode) {
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.mode = mode
    }
}

public enum InsertionApplicationPolicy {
    public static func applicationName(_ candidate: String?, bundleIdentifier: String) -> String {
        let proposed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines)
        return proposed.flatMap {
            !$0.isEmpty && $0.utf16.count <= 256 &&
                !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? $0 : nil
        } ?? bundleIdentifier
    }

    public static func validIdentifier(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.utf8.count <= 255 &&
            identifier.unicodeScalars.allSatisfy {
                (48...57).contains($0.value) || (65...90).contains($0.value) ||
                    (97...122).contains($0.value) || [45, 46, 95].contains($0.value)
            }
    }

    public static func access(
        bundleIdentifier: String, mode: InsertionApplicationMode,
        defaultRule: InsertionApplicationDefault = .insert
    ) -> InsertionApplicationAccess {
        let identifier = bundleIdentifier.lowercased()
        let protected = [
            "sea5star.blurt", "com.apple.loginwindow", "com.apple.securityagent",
            "com.apple.systemuiserver", "com.apple.dock", "com.apple.screensaver.engine"
        ]
        guard validIdentifier(bundleIdentifier),
              !protected.contains(identifier), !identifier.hasPrefix("sea5star.blurt.") else {
            return .prohibited
        }
        switch mode {
        case .allow: return .allowed
        case .copyOnly: return .copyOnly
        case .defaultRule:
            return defaultRestriction(bundleIdentifier) == nil && defaultRule == .insert ? .allowed : .copyOnly
        }
    }

    public static func requiresExtraWarning(_ bundleIdentifier: String) -> Bool {
        defaultRestriction(bundleIdentifier) == .terminal
    }

    public static func defaultRestriction(_ bundleIdentifier: String) -> InsertionApplicationDefaultRestriction? {
        let identifier = bundleIdentifier.lowercased()
        if identifier.hasPrefix("com.microsoft.teams") { return .priorTeamsScope }
        let segments = identifier.split(separator: ".").map(String.init)
        let terminalNames: Set<String> = [
            "terminal", "iterm", "iterm2", "ghostty", "wezterm", "alacritty",
            "kitty", "warp", "warp-stable", "warp-preview", "termius", "tabby", "hyper"
        ]
        return segments.contains { segment in
            terminalNames.contains(segment) || terminalNames.contains { segment.hasPrefix($0 + "-") }
        } ? .terminal : nil
    }
}

public enum InsertionApplicationRules {
    private struct Envelope: Codable {
        let version: Int
        let rules: [InsertionApplicationRule]
    }

    public static func decode(_ data: Data?) throws -> [InsertionApplicationRule] {
        guard let data else { return [] }
        guard data.count <= 131_072 else { throw InsertionApplicationRuleError.invalidStorage }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1 else { throw InsertionApplicationRuleError.invalidStorage }
        try validate(envelope.rules)
        return envelope.rules
    }

    public static func encode(_ rules: [InsertionApplicationRule]) throws -> Data {
        try validate(rules)
        let data = try JSONEncoder().encode(Envelope(version: 1, rules: rules))
        guard data.count <= 131_072 else { throw InsertionApplicationRuleError.invalidStorage }
        return data
    }

    public static func applying(
        _ rule: InsertionApplicationRule, to rules: [InsertionApplicationRule], confirmed: Bool,
        defaultRule: InsertionApplicationDefault = .insert
    ) throws -> [InsertionApplicationRule] {
        try validate(rules)
        try validate([rule])
        let next = InsertionApplicationPolicy.access(
            bundleIdentifier: rule.bundleIdentifier, mode: rule.mode, defaultRule: defaultRule
        )
        guard next != .prohibited else { throw InsertionApplicationRuleError.prohibited }
        let previousMode = rules.first { $0.bundleIdentifier == rule.bundleIdentifier }?.mode ?? .defaultRule
        let previous = InsertionApplicationPolicy.access(
            bundleIdentifier: rule.bundleIdentifier, mode: previousMode, defaultRule: defaultRule
        )
        if next == .allowed, previous != .allowed, !confirmed {
            throw InsertionApplicationRuleError.confirmationRequired
        }
        var updated = rules.filter { $0.bundleIdentifier != rule.bundleIdentifier }
        if rule.mode != .defaultRule { updated.append(rule) }
        try validate(updated)
        return updated
    }

    private static func validate(_ rules: [InsertionApplicationRule]) throws {
        guard rules.count <= 256,
              Set(rules.map(\.bundleIdentifier)).count == rules.count else {
            throw InsertionApplicationRuleError.invalidStorage
        }
        for rule in rules {
            guard InsertionApplicationPolicy.validIdentifier(rule.bundleIdentifier),
                  hasNonblankText(rule.applicationName), rule.applicationName.utf16.count <= 512,
                  !rule.applicationName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw InsertionApplicationRuleError.invalidStorage
            }
        }
    }
}

public enum InsertionApplicationRuleError: Error, LocalizedError, Equatable {
    case invalidStorage, confirmationRequired, prohibited

    public var errorDescription: String? {
        switch self {
        case .invalidStorage:
            "Application insertion rules are invalid or exceed the storage limit. No rule changes were saved."
        case .confirmationRequired:
            "Confirm the window-level insertion risks before enabling this application."
        case .prohibited:
            "Insertion into Blurt or system authentication processes cannot be enabled."
        }
    }
}
