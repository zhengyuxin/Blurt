import Foundation

public struct VocabularyContextEntry: Equatable, Sendable {
    public let term: String
    public let recognitionAliases: [String]

    public init(term: String, recognitionAliases: [String] = []) {
        self.term = term
        self.recognitionAliases = recognitionAliases
    }
}

public struct VocabularyContextSelection: Equatable, Sendable {
    public let terms: [String]
    public let totalCount: Int
    public let excludedControlTerms: Int
    public let aliasClues: [String]
    public var isPartial: Bool { terms.count < totalCount }
    public var context: String {
        let base = terms.joined(separator: ", ")
        guard !aliasClues.isEmpty else { return base }
        let header = base.isEmpty ? "Spelling clues: " : "\nSpelling clues: "
        return base + header + aliasClues.joined(separator: "; ")
    }

    public init(
        terms: [String], totalCount: Int, excludedControlTerms: Int,
        aliasClues: [String] = []
    ) {
        self.terms = terms
        self.totalCount = totalCount
        self.excludedControlTerms = excludedControlTerms
        self.aliasClues = aliasClues
    }
}

public struct VocabularyContextBudget: Sendable {
    public static let qwenMaximumBytes = 8 * 1024
    public static let qwen = Self(maximumUTF8Bytes: qwenMaximumBytes, excludesControlTokens: true)
    public static let apple = Self(maximumPhrases: 100)

    public let maximumPhrases: Int?
    public let maximumUTF8Bytes: Int?
    public let excludesControlTokens: Bool

    public init(maximumPhrases: Int? = nil, maximumUTF8Bytes: Int? = nil, excludesControlTokens: Bool = false) {
        self.maximumPhrases = maximumPhrases
        self.maximumUTF8Bytes = maximumUTF8Bytes
        self.excludesControlTokens = excludesControlTokens
    }

    public func select(_ terms: [String]) throws -> VocabularyContextSelection {
        guard maximumPhrases.map({ $0 >= 0 }) ?? true,
              maximumUTF8Bytes.map({ $0 >= 0 }) ?? true else { throw VocabularyContextError.invalidBudget }
        var selected: [String] = []
        var bytes = 0
        var excluded = 0
        for term in terms {
            guard hasNonblankText(term),
                  !term.contains(where: \.isNewline) else { throw VocabularyContextError.invalidPhrase }
            if excludesControlTokens, term.contains("<|") || term.contains("|>") {
                excluded += 1
                continue
            }
            if let maximumPhrases, selected.count >= maximumPhrases { continue }
            let addedBytes = term.utf8.count + (selected.isEmpty ? 0 : 2)
            if let maximumUTF8Bytes, addedBytes > maximumUTF8Bytes - bytes { continue }
            selected.append(term)
            bytes += addedBytes
        }
        return VocabularyContextSelection(terms: selected, totalCount: terms.count, excludedControlTerms: excluded)
    }

    public func select(_ entries: [VocabularyContextEntry]) throws -> VocabularyContextSelection {
        let base = try select(entries.map(\.term))
        guard let maximumUTF8Bytes else { return base }
        var usedBytes = base.terms.joined(separator: ", ").utf8.count
        let selectedKeys = Set(base.terms.map(VocabularyStore.canonicalKey))
        var clues: [String] = []
        var seenClues = Set<String>()
        for entry in entries {
            let termKey = VocabularyStore.canonicalKey(entry.term)
            guard selectedKeys.contains(termKey) else { continue }
            for alias in entry.recognitionAliases {
                guard hasNonblankText(alias), !alias.contains(where: \.isNewline) else { continue }
                if excludesControlTokens, alias.contains("<|") || alias.contains("|>") { continue }
                let aliasKey = VocabularyStore.canonicalKey(alias)
                guard aliasKey != termKey, seenClues.insert("\(aliasKey)->\(termKey)").inserted else { continue }
                let clue = "\(alias) -> \(entry.term)"
                let separatorBytes = clues.isEmpty
                    ? (base.terms.isEmpty ? "Spelling clues: " : "\nSpelling clues: ").utf8.count
                    : "; ".utf8.count
                let addedBytes = separatorBytes + clue.utf8.count
                guard usedBytes + addedBytes <= maximumUTF8Bytes else { continue }
                clues.append(clue)
                usedBytes += addedBytes
            }
        }
        return VocabularyContextSelection(
            terms: base.terms, totalCount: base.totalCount,
            excludedControlTerms: base.excludedControlTerms, aliasClues: clues
        )
    }

    public static func cloudHints(
        from entries: [VocabularyContextEntry], matching transcript: String,
        maximumUTF8Bytes: Int = 4_096
    ) -> String {
        guard maximumUTF8Bytes > 0 else { return "" }
        var matched: [VocabularyContextEntry] = []
        var unmatched: [VocabularyContextEntry] = []
        for entry in entries {
            let matches = transcript.localizedCaseInsensitiveContains(entry.term)
                || entry.recognitionAliases.contains {
                    hasNonblankText($0) && transcript.localizedCaseInsensitiveContains($0)
                }
            if matches { matched.append(entry) } else { unmatched.append(entry) }
        }
        var items: [String] = []
        var usedBytes = 0
        for entry in matched + unmatched {
            guard hasNonblankText(entry.term),
                  !entry.term.contains(where: \.isNewline),
                  !entry.term.contains("<|"), !entry.term.contains("|>") else { continue }
            let validAliases = entry.recognitionAliases.filter {
                hasNonblankText($0) && !$0.contains(where: \.isNewline)
                    && !$0.contains("<|") && !$0.contains("|>")
                    && VocabularyStore.canonicalKey($0) != VocabularyStore.canonicalKey(entry.term)
            }
            let item = validAliases.isEmpty
                ? entry.term
                : "\(entry.term) (misheard as: \(validAliases.joined(separator: ", ")))"
            let addedBytes = item.utf8.count + (items.isEmpty ? 0 : 2)
            guard usedBytes + addedBytes <= maximumUTF8Bytes else { continue }
            items.append(item)
            usedBytes += addedBytes
        }
        return items.joined(separator: "; ")
    }
}

public enum VocabularyContextError: Error, LocalizedError {
    case invalidBudget, invalidPhrase
    public var errorDescription: String? {
        switch self {
        case .invalidBudget: "The recognition context budget is invalid."
        case .invalidPhrase: "An enabled vocabulary phrase is blank or contains a newline."
        }
    }
}
