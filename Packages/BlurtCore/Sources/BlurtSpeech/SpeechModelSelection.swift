import Foundation

public nonisolated struct SpeechModelSelection: Sendable {
    public private(set) var engine: LocalSpeechEngine
    public private(set) var localeIdentifier: String
    public private(set) var status = "Not checked"
    private var availability: SpeechAvailability?
    private var requestGeneration = UUID()

    public var isReady: Bool { availability?.isReady == true }
    public var resolvedLocaleIdentifier: String? { availability?.localeIdentifier }
    public var modelDirectory: URL? { availability?.modelDirectory }

    public init(engine: LocalSpeechEngine, localeIdentifier: String) {
        self.engine = engine
        self.localeIdentifier = localeIdentifier
    }

    public mutating func select(engine: LocalSpeechEngine) {
        self.engine = engine
        resetAvailability()
    }

    public mutating func select(localeIdentifier: String) {
        self.localeIdentifier = localeIdentifier
        resetAvailability()
    }

    public mutating func preparationFailed(reason: String) {
        resetAvailability(status: "Preparation failed: \(reason)")
    }

    @discardableResult
    public mutating func resetAvailability(status: String = "Not checked") -> UUID {
        requestGeneration = UUID()
        availability = nil
        self.status = status
        return requestGeneration
    }

    @discardableResult
    public mutating func receive(_ result: SpeechAvailability, for request: UUID) -> Bool {
        guard requestGeneration == request else { return false }
        if engine.qwenModel != nil, result.isReady, result.modelDirectory == nil {
            availability = nil
            status = "The Qwen model directory could not be verified."
            return true
        }
        availability = result
        status = result.description
        return true
    }
}
