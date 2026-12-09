import Foundation

public enum DictationShortcutMode: String, Codable, CaseIterable, Sendable {
    case hold
    case fastHold
    case toggle
}

public enum FastHoldDelay: Int, Codable, CaseIterable, Sendable {
    case immediate = 0
    case milliseconds50 = 50
    case milliseconds100 = 100

    public var seconds: TimeInterval { Double(rawValue) / 1000 }
}

public struct DictationShortcut: Codable, Equatable, Sendable {
    public struct Modifiers: OptionSet, Codable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let control = Self(rawValue: 1)
        public static let option = Self(rawValue: 2)
        public static let shift = Self(rawValue: 4)
        public static let command = Self(rawValue: 8)

        public init(eventFlags: UInt64) {
            var value: Self = []
            if eventFlags & (1 << 18) != 0 { value.insert(.control) }
            if eventFlags & (1 << 19) != 0 { value.insert(.option) }
            if eventFlags & (1 << 17) != 0 { value.insert(.shift) }
            if eventFlags & (1 << 20) != 0 { value.insert(.command) }
            self = value
        }
    }

    public let keyCode: UInt16
    public let modifiers: Modifiers
    public let keyLabel: String

    public init(keyCode: UInt16, modifiers: Modifiers, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    public static let fn = Self(keyCode: 63, modifiers: [], keyLabel: "Fn")
    public var isFunctionKey: Bool { keyCode == 63 && modifiers.isEmpty }
    public var isModifierKey: Bool { (54...63).contains(keyCode) }
    public var supportsHold: Bool { keyCode != 57 }
    public var isValid: Bool {
        keyCode <= 127
            && modifiers.rawValue & ~UInt32(15) == 0
            && modifiers.intersection(ownModifier).isEmpty
            && !keyLabel.isEmpty && keyLabel.count <= 24
            && !keyLabel.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public var ownModifier: Modifiers {
        Self.modifier(forKey: keyCode)
    }

    public static func modifier(forKey keyCode: UInt16) -> Modifiers {
        switch keyCode {
        case 54, 55: .command
        case 56, 60: .shift
        case 58, 61: .option
        case 59, 62: .control
        default: []
        }
    }

    public func isInterveningActivity(keyCode: UInt16, flags: UInt64, modifierChange: Bool) -> Bool {
        if modifierChange {
            if isModifierKey { return false }
            let changed = Self.modifier(forKey: keyCode)
            return changed.isEmpty || !modifiers.contains(changed)
        }
        return self.keyCode != keyCode || modifiers != Modifiers(eventFlags: flags)
    }

    public func hasSameTrigger(as other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    public func modifierIsDown(eventFlags: UInt64) -> Bool {
        // Device-side bits distinguish left/right keys even while their counterpart stays down.
        let mask: UInt64
        switch keyCode {
        case 54: mask = 0x10
        case 55: mask = 0x08
        case 56: mask = 0x02
        case 57: mask = 1 << 16
        case 58: mask = 0x20
        case 59: mask = 0x01
        case 60: mask = 0x04
        case 61: mask = 0x40
        case 62: mask = 0x2000
        case 63: mask = 1 << 23
        default: return false
        }
        return eventFlags & mask != 0
    }

    public func matchesModifierFlags(_ flags: UInt64) -> Bool {
        modifierIsDown(eventFlags: flags)
            && (isFunctionKey || Modifiers(eventFlags: flags).subtracting(ownModifier) == modifiers)
    }

    public var displayName: String {
        (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "")
            + keyLabel
    }
}

public struct DictationShortcutBinding: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var shortcut: DictationShortcut
    public var mode: DictationShortcutMode
    public var fastHoldDelay: FastHoldDelay

    public init(
        id: UUID = UUID(), shortcut: DictationShortcut, mode: DictationShortcutMode = .hold,
        fastHoldDelay: FastHoldDelay = .milliseconds100
    ) {
        self.id = id
        self.shortcut = shortcut
        self.mode = mode
        self.fastHoldDelay = fastHoldDelay
    }

    private enum CodingKeys: String, CodingKey { case id, shortcut, mode, fastHoldDelay }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        shortcut = try values.decode(DictationShortcut.self, forKey: .shortcut)
        mode = try values.decode(DictationShortcutMode.self, forKey: .mode)
        fastHoldDelay = try values.decodeIfPresent(FastHoldDelay.self, forKey: .fastHoldDelay) ?? .milliseconds100
    }

    public static func validate(_ bindings: [Self]) throws {
        var ids: Set<UUID> = []
        for (index, binding) in bindings.enumerated() {
            guard binding.shortcut.isValid, ids.insert(binding.id).inserted else {
                throw ConfigurationError.invalid
            }
            guard binding.shortcut.supportsHold || binding.mode == .toggle else {
                throw ConfigurationError.toggleRequired
            }
            guard !bindings[..<index].contains(where: {
                $0.shortcut.hasSameTrigger(as: binding.shortcut)
            }) else { throw ConfigurationError.duplicate }
        }
    }

    public enum ConfigurationError: Error, LocalizedError {
        case invalid, duplicate, toggleRequired
        public var errorDescription: String? {
            switch self {
            case .invalid: "This keyboard shortcut could not be recognized."
            case .duplicate: "This shortcut is already in the list."
            case .toggleRequired: "Caps Lock reports state changes, not key release. Use Press to toggle."
            }
        }
    }
}

public struct DictationShortcutState: Sendable {
    public let mode: DictationShortcutMode
    private var hold: FnHoldState
    public var activationDelay: TimeInterval { hold.activationDelay }
    private var isDown = false
    private var pressID: UUID?
    private var requestID: UUID?
    private var activationAttempted = false

    public init(mode: DictationShortcutMode, fastHoldDelay: FastHoldDelay = .milliseconds100) {
        self.mode = mode
        hold = FnHoldState(fastHoldDelay: mode == .fastHold ? fastHoldDelay : nil)
    }

    public mutating func changed(isDown: Bool, at time: TimeInterval) -> FnHoldState.Action {
        if mode != .toggle { return hold.flagsChanged(keyCode: 63, functionDown: isDown, at: time) }
        guard time.isFinite, time >= 0 else { return interrupt() }
        guard self.isDown != isDown else { return .none }
        self.isDown = isDown
        guard isDown else { return .none }
        if let pressID, let requestID {
            self.pressID = nil
            self.requestID = nil
            activationAttempted = false
            return .released(pressID: pressID, requestID: requestID)
        }
        let id = UUID()
        pressID = id
        activationAttempted = false
        return .armed(id)
    }

    public mutating func beginActivation(pressID: UUID, at time: TimeInterval) -> Bool {
        if mode != .toggle { return hold.beginActivation(pressID: pressID, at: time) }
        guard self.pressID == pressID, !activationAttempted, time.isFinite, time >= 0 else { return false }
        activationAttempted = true
        return true
    }

    public mutating func attach(requestID: UUID?, to pressID: UUID) -> Bool {
        if mode != .toggle { return hold.attach(requestID: requestID, to: pressID) }
        guard self.pressID == pressID, activationAttempted, self.requestID == nil else { return false }
        self.requestID = requestID
        if requestID == nil { self.pressID = nil }
        return true
    }

    public mutating func recordingEnded(_ id: UUID) {
        guard mode == .toggle, requestID == id else { return }
        pressID = nil
        requestID = nil
        activationAttempted = false
    }

    public mutating func interrupt() -> FnHoldState.Action {
        if mode != .toggle { return hold.interrupt() }
        let request = requestID
        self = Self(mode: mode)
        return .interrupted(requestID: request)
    }
}
