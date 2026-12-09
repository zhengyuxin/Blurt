import Foundation

public struct VocabularyContextSelection: Equatable, Sendable {
    public let terms: [String]
    public let totalCount: Int
    public let excludedControlTerms: Int
    public var isPartial: Bool { terms.count < totalCount }
    public var context: String { terms.joined(separator: ", ") }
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
