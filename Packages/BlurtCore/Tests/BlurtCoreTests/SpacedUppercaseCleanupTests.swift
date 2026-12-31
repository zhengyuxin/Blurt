import Testing
@testable import BlurtCore

@Suite("Spaced uppercase acronym cleanup")
struct SpacedUppercaseCleanupTests {
    @Test func collapsesTwoAndMoreSpacedUppercaseLetters() {
        #expect(SpacedUppercaseCleanup.clean("P R") == "PR")
        #expect(SpacedUppercaseCleanup.clean("U I") == "UI")
        #expect(SpacedUppercaseCleanup.clean("A I") == "AI")
        #expect(SpacedUppercaseCleanup.clean("A P I") == "API")
        #expect(SpacedUppercaseCleanup.clean("C L I") == "CLI")
        #expect(SpacedUppercaseCleanup.clean("U R L") == "URL")
        #expect(SpacedUppercaseCleanup.clean("C I C D") == "CICD")
        #expect(SpacedUppercaseCleanup.clean("A  P   I") == "API")
    }

    @Test func handlesMixedChineseAndEnglishWithOrWithoutSpaces() {
        #expect(SpacedUppercaseCleanup.clean("这个 A P I 很好用") == "这个 API 很好用")
        #expect(SpacedUppercaseCleanup.clean("看下P R吧") == "看下PR吧")
        #expect(SpacedUppercaseCleanup.clean("帮我看下 P R 和 C I") == "帮我看下 PR 和 CI")
    }

    @Test func handlesTrailingPunctuationNumbersAndNewlines() {
        #expect(SpacedUppercaseCleanup.clean("Check the A P I.") == "Check the API.")
        #expect(SpacedUppercaseCleanup.clean("A P I, C L I, and U R L.") == "API, CLI, and URL.")
        #expect(SpacedUppercaseCleanup.clean("G P T 4") == "GPT 4")
        #expect(SpacedUppercaseCleanup.clean("A P I\nC L I") == "API\nCLI")
    }

    @Test func preservesSingleLettersAttachedWordsDottedAndSeparatedLists() {
        #expect(SpacedUppercaseCleanup.clean("I am") == "I am")
        #expect(SpacedUppercaseCleanup.clean("A Cat") == "A Cat")
        #expect(SpacedUppercaseCleanup.clean("Plan A") == "Plan A")
        #expect(SpacedUppercaseCleanup.clean("PlanA B") == "PlanA B")
        #expect(SpacedUppercaseCleanup.clean("A, B, C") == "A, B, C")
        #expect(SpacedUppercaseCleanup.clean("A / B") == "A / B")
        #expect(SpacedUppercaseCleanup.clean("U. S. A.") == "U. S. A.")
        #expect(SpacedUppercaseCleanup.clean("A I'm") == "A I'm")
        #expect(SpacedUppercaseCleanup.clean("A I\u{2019}m") == "A I\u{2019}m")
        #expect(SpacedUppercaseCleanup.clean("no spaces here") == "no spaces here")
    }
}
