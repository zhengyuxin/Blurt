import Foundation

public enum PersistenceError: Error, Equatable, Sendable, LocalizedError {
    case notFileURL
    case corruptDocument
    case unsupportedVersion(Int)
    case invalidRetention
    case invalidTimestamp
    case invalidHistoryRecord(UUID)
    case conflictingHistoryRecord(UUID)
    case duplicateIdentifier(UUID)
    case invalidVocabularyEntry(UUID)
    case invalidVocabularyImportTerm(String)
    case duplicateCanonicalTerm(existingID: UUID)
    case invalidMaximumEnabledCount(Int)
    case enabledVocabularyLimitExceeded(limit: Int, currentEnabledCount: Int, requestedEnabledCount: Int)

    public var errorDescription: String? {
        switch self {
        case .notFileURL: "The store requires a local file URL."
        case .corruptDocument: "The store document is corrupt or has an invalid structure."
        case .unsupportedVersion: "The store document has an unsupported version."
        case .invalidRetention: "History retention must be finite and nonnegative."
        case .invalidTimestamp: "The history timestamp is invalid."
        case .invalidHistoryRecord: "The transcript has blank text or invalid timing data."
        case .conflictingHistoryRecord: "A different transcript already uses this identifier."
        case .duplicateIdentifier: "The store contains duplicate identifiers."
        case .invalidVocabularyEntry: "A vocabulary term or alias is invalid."
        case .invalidVocabularyImportTerm: "An imported vocabulary term is invalid."
        case .duplicateCanonicalTerm: "Another vocabulary entry already uses this canonical term."
        case .invalidMaximumEnabledCount: "The enabled vocabulary limit must be finite and nonnegative."
        case .enabledVocabularyLimitExceeded(let limit, let current, _):
            "The current recognition context is limited to \(limit) enabled terms (\(current) currently enabled). Disable an unused term or save the new term as disabled."
        }
    }
}
