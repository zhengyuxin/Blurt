import Foundation

public enum TranscriptKind: String, Codable, CaseIterable, Sendable {
    case finalized
    case unfinished
}

public enum DeliveryStatus: String, Codable, CaseIterable, Sendable {
    case held
    case delivered
    case uncertain
    case cancelled
}

public struct TranscriptRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var text: String
    public var kind: TranscriptKind
    public var deliveryStatus: DeliveryStatus
    public var localeIdentifier: String
    /// Processing duration only; this is not automatic-delivery latency.
    public var processingMilliseconds: Double?
    /// Identifier for the selected recognition engine/model on new transcripts.
    public var recognitionModelIdentifier: String?
    /// Complete generated results, separate from the immutable recognition original.
    public var polished: BilingualText?

    public init(
        text: String,
        kind: TranscriptKind = .finalized,
        deliveryStatus: DeliveryStatus = .held,
        localeIdentifier: String = "zh-CN",
        processingMilliseconds: Double? = nil,
        id: UUID = UUID(),
        createdAt: Date = Date(),
        recognitionModelIdentifier: String? = nil,
        polished: BilingualText? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.kind = kind
        self.deliveryStatus = deliveryStatus
        self.localeIdentifier = localeIdentifier
        self.processingMilliseconds = processingMilliseconds
        self.recognitionModelIdentifier = recognitionModelIdentifier
        self.polished = polished
    }

    public func text(for variant: DictationResultVariant) -> String? {
        switch variant {
        case .original: text
        case .chinese: polished?.chinese
        case .english: polished?.english
        }
    }
}

public struct VocabularyEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var term: String
    /// Observed recognition evidence, never authorization for string replacement.
    public var recognitionAliases: [String]
    public var isEnabled: Bool

    public init(
        term: String,
        recognitionAliases: [String] = [],
        isEnabled: Bool = true,
        id: UUID = UUID()
    ) {
        self.id = id
        self.term = term
        self.recognitionAliases = recognitionAliases
        self.isEnabled = isEnabled
    }
}

func hasNonblankText(_ text: String) -> Bool {
    let blank = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
    return text.unicodeScalars.contains { !blank.contains($0) }
}
