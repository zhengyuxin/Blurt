import Foundation

public actor VocabularyStore {
    let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> [VocabularyEntry] {
        try JSONFile.transaction {
            try readValidated().sorted(by: Self.ordered)
        }
    }

    /// Terms and aliases allow 1...256 Unicode scalars, no surrounding whitespace,
    /// and no control/newline characters other than script/emoji joining characters.
    /// At most 64 recognition aliases may be recorded per entry.
    public func upsert(_ entry: VocabularyEntry, maximumEnabledCount: Int? = nil) throws -> [VocabularyEntry] {
        try JSONFile.transaction {
            try Self.validate(entry)
            var entries = try readValidated()
            let key = Self.canonicalKey(entry.term)
            if let existing = entries.first(where: {
                $0.id != entry.id && Self.canonicalKey($0.term) == key
            }) {
                throw PersistenceError.duplicateCanonicalTerm(existingID: existing.id)
            }
            let index = entries.firstIndex(where: { $0.id == entry.id })
            let wasEnabled = index.map { entries[$0].isEnabled } ?? false
            try Self.validateEnabledAdditions(
                maximumEnabledCount: maximumEnabledCount,
                currentEnabledCount: entries.filter(\.isEnabled).count,
                addedEnabledCount: entry.isEnabled && !wasEnabled ? 1 : 0
            )
            if let index {
                entries[index] = entry
            } else {
                entries.append(entry)
            }
            entries.sort(by: Self.ordered)
            try JSONFile.write(entries, to: fileURL)
            return entries
        }
    }

    public func delete(id: UUID) throws -> [VocabularyEntry] {
        try JSONFile.transaction {
            let entries = try readValidated()
            let retained = entries.filter { $0.id != id }.sorted(by: Self.ordered)
            if entries.count != retained.count {
                try JSONFile.write(retained, to: fileURL)
            }
            return retained
        }
    }

    public func previewImport(terms: [String], enabled: Bool) throws -> VocabularyImportPreview {
        try JSONFile.transaction {
            let entries = try readValidated()
            return try Self.previewImport(terms: terms, enabled: enabled, existingEntries: entries)
        }
    }

    public func importTerms(
        _ terms: [String], enabled: Bool, maximumEnabledCount: Int? = nil
    ) throws -> VocabularyImportResult {
        try JSONFile.transaction {
            let entries = try readValidated()
            let plan = try Self.makeImportPlan(
                terms: terms, enabled: enabled, existingEntries: entries
            )
            try Self.validateEnabledAdditions(
                maximumEnabledCount: maximumEnabledCount,
                currentEnabledCount: plan.currentEnabledCount,
                addedEnabledCount: plan.addedEnabledCount
            )
            let sorted: [VocabularyEntry]
            if plan.additions.isEmpty {
                sorted = entries.sorted(by: Self.ordered)
            } else {
                sorted = (entries + plan.additions).sorted(by: Self.ordered)
                try JSONFile.write(sorted, to: fileURL)
            }
            return VocabularyImportResult(
                entries: sorted,
                addedCount: plan.additions.count,
                existingCount: plan.existingCount,
                duplicateCount: plan.duplicateCount
            )
        }
    }

    /// Pass store-validated entries. Returns every enabled canonical spelling;
    /// it neither injects aliases nor silently truncates or rewrites the terms.
    public nonisolated static func contextualStrings(from entries: [VocabularyEntry]) -> [String] {
        entries.filter(\.isEnabled).sorted(by: ordered).map(\.term)
    }

    func readValidated() throws -> [VocabularyEntry] {
        let entries = try JSONFile.read(VocabularyEntry.self, from: fileURL)
        var identifiers = Set<UUID>()
        var canonicalTerms: [String: UUID] = [:]
        for entry in entries {
            try Self.validate(entry)
            guard identifiers.insert(entry.id).inserted else {
                throw PersistenceError.duplicateIdentifier(entry.id)
            }
            let key = Self.canonicalKey(entry.term)
            if let existingID = canonicalTerms[key] {
                throw PersistenceError.duplicateCanonicalTerm(existingID: existingID)
            }
            canonicalTerms[key] = entry.id
        }
        return entries
    }

    private static func previewImport(
        terms: [String], enabled: Bool, existingEntries: [VocabularyEntry]
    ) throws -> VocabularyImportPreview {
        let plan = try makeImportPlan(terms: terms, enabled: enabled, existingEntries: existingEntries)
        return VocabularyImportPreview(
            additions: plan.additions.map(\.term),
            existingCount: plan.existingCount,
            duplicateCount: plan.duplicateCount,
            enabledCountAfterImport: plan.enabledCountAfterImport
        )
    }

    private static func makeImportPlan(
        terms: [String], enabled: Bool, existingEntries: [VocabularyEntry]
    ) throws -> VocabularyImportPlan {
        let existingByKey = Dictionary(
            uniqueKeysWithValues: existingEntries.map { (canonicalKey($0.term), $0) }
        )
        let currentEnabledCount = existingEntries.filter(\.isEnabled).count
        var seenKeys = Set<String>()
        var additions: [VocabularyEntry] = []
        var existingCount = 0
        var duplicateCount = 0

        for rawTerm in terms {
            let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.isEmpty { continue }
            guard validText(term) else {
                throw PersistenceError.invalidVocabularyImportTerm(term)
            }
            let key = canonicalKey(term)
            if existingByKey[key] != nil {
                if seenKeys.insert(key).inserted {
                    existingCount += 1
                } else {
                    duplicateCount += 1
                }
                continue
            }
            if !seenKeys.insert(key).inserted {
                duplicateCount += 1
                continue
            }
            additions.append(
                VocabularyEntry(term: term, recognitionAliases: [], isEnabled: enabled)
            )
        }

        return VocabularyImportPlan(
            additions: additions,
            existingCount: existingCount,
            duplicateCount: duplicateCount,
            currentEnabledCount: currentEnabledCount,
            addedEnabledCount: enabled ? additions.count : 0,
            enabledCountAfterImport: currentEnabledCount + (enabled ? additions.count : 0)
        )
    }

    private nonisolated static func validateEnabledAdditions(
        maximumEnabledCount: Int?, currentEnabledCount: Int, addedEnabledCount: Int
    ) throws {
        guard let maximumEnabledCount else { return }
        guard maximumEnabledCount >= 0 else {
            throw PersistenceError.invalidMaximumEnabledCount(maximumEnabledCount)
        }
        if addedEnabledCount > 0, currentEnabledCount + addedEnabledCount > maximumEnabledCount {
            throw PersistenceError.enabledVocabularyLimitExceeded(
                limit: maximumEnabledCount, currentEnabledCount: currentEnabledCount,
                requestedEnabledCount: addedEnabledCount
            )
        }
    }

    private nonisolated static func validate(_ entry: VocabularyEntry) throws {
        guard validText(entry.term),
              entry.recognitionAliases.count <= 64,
              entry.recognitionAliases.allSatisfy(validText) else {
            throw PersistenceError.invalidVocabularyEntry(entry.id)
        }
    }

    public nonisolated static func validText(_ text: String) -> Bool {
        guard hasNonblankText(text),
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              text.unicodeScalars.count <= 256 else { return false }
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        return text.unicodeScalars.allSatisfy {
            !forbidden.contains($0) || $0.value == 0x200C || $0.value == 0x200D
        }
    }

    private nonisolated static let canonicalLocale = Locale(identifier: "en_US_POSIX")

    public nonisolated static func canonicalKey(_ term: String) -> String {
        term.folding(options: [.caseInsensitive], locale: canonicalLocale)
            .precomposedStringWithCanonicalMapping
    }

    nonisolated static func ordered(_ lhs: VocabularyEntry, _ rhs: VocabularyEntry) -> Bool {
        let leftKey = canonicalKey(lhs.term)
        let rightKey = canonicalKey(rhs.term)
        if leftKey != rightKey { return leftKey < rightKey }
        if !lhs.term.utf8.elementsEqual(rhs.term.utf8) {
            return lhs.term.utf8.lexicographicallyPrecedes(rhs.term.utf8)
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

private struct VocabularyImportPlan {
    var additions: [VocabularyEntry]
    var existingCount: Int
    var duplicateCount: Int
    var currentEnabledCount: Int
    var addedEnabledCount: Int
    var enabledCountAfterImport: Int
}
