import Testing
@testable import BlurtCore

@Suite("Bounded recognition context")
struct VocabularyContextTests {
    @Test func qwenUsesMoreThanOneHundredTermsWhenTheyFit() throws {
        let terms = (1...150).map { "Term\($0)" }
        let selection = try VocabularyContextBudget.qwen.select(terms)
        #expect(selection.terms == terms)
        #expect(!selection.isPartial)
        #expect(selection.context.utf8.count <= VocabularyContextBudget.qwenMaximumBytes)
    }

    @Test func byteBudgetKeepsWholeUnicodeTermsAndReportsOmissions() throws {
        let terms = ["中文", "TooLongForBudget", "A"]
        let selection = try VocabularyContextBudget(maximumUTF8Bytes: 9).select(terms)
        #expect(selection.terms == ["中文", "A"])
        #expect(selection.context.utf8.count == 9)
        #expect(selection.totalCount == 3 && selection.isPartial)
        #expect(terms.count == 3)
    }

    @Test func appleLimitsHintsWithoutRejectingTheVocabulary() throws {
        let selection = try VocabularyContextBudget.apple.select((1...101).map { "Term\($0)" })
        #expect(selection.terms.count == 100)
        #expect(selection.totalCount == 101 && selection.isPartial)
    }

    @Test func qwenControlTokensAreExcludedWithoutDiscardingOrdinaryTerms() throws {
        let selection = try VocabularyContextBudget.qwen.select(["Namespace", "<|end|>", "nodeSelector"])
        #expect(selection.terms == ["Namespace", "nodeSelector"])
        #expect(selection.excludedControlTerms == 1 && selection.isPartial)
    }

    @Test func invalidBudgetsAndPhrasesFailExplicitly() {
        #expect(throws: VocabularyContextError.self) {
            try VocabularyContextBudget(maximumPhrases: -1).select(["word"])
        }
        #expect(throws: VocabularyContextError.self) { try VocabularyContextBudget.qwen.select(["\n"]) }
    }

    @Test func qwenSelectionPacksRecognitionAliasCluesWithinRemainingByteBudget() throws {
        let entries = [
            VocabularyContextEntry(term: "Kubernetes", recognitionAliases: ["kube net", "<|im_end|>", "kubernetes"]),
            VocabularyContextEntry(term: "Blurt", recognitionAliases: ["blart"])
        ]
        let selection = try VocabularyContextBudget(maximumUTF8Bytes: 120, excludesControlTokens: true).select(entries)
        #expect(selection.terms == ["Kubernetes", "Blurt"])
        #expect(selection.aliasClues == ["kube net -> Kubernetes", "blart -> Blurt"])
        #expect(selection.context.utf8.count <= 120)
        #expect(selection.context.contains("Spelling clues: kube net -> Kubernetes; blart -> Blurt"))
        #expect(!selection.context.contains("<|im_end|>"))

        let hints = VocabularyContextBudget.cloudHints(from: entries, matching: "we use blart today", maximumUTF8Bytes: 40)
        #expect(hints == "Blurt (misheard as: blart)")
    }
}
