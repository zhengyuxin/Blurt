import Foundation

public struct VocabularyImportPreview: Equatable, Sendable {
    public var additions: [String]
    public var existingCount: Int
    public var duplicateCount: Int
    public var enabledCountAfterImport: Int

    public init(
        additions: [String],
        existingCount: Int,
        duplicateCount: Int,
        enabledCountAfterImport: Int
    ) {
        self.additions = additions
        self.existingCount = existingCount
        self.duplicateCount = duplicateCount
        self.enabledCountAfterImport = enabledCountAfterImport
    }
}

public struct VocabularyImportResult: Sendable {
    public var entries: [VocabularyEntry]
    public var addedCount: Int
    public var existingCount: Int
    public var duplicateCount: Int

    public init(entries: [VocabularyEntry], addedCount: Int, existingCount: Int, duplicateCount: Int) {
        self.entries = entries
        self.addedCount = addedCount
        self.existingCount = existingCount
        self.duplicateCount = duplicateCount
    }
}
