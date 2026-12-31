import Testing
@testable import BlurtCore

@Suite("Trailing period cleanup")
struct TrailingPeriodCleanupTests {
    @Test func removesSingleTrailingChineseAndEnglishPeriod() {
        #expect(TrailingPeriodCleanup.clean("你好。") == "你好")
        #expect(TrailingPeriodCleanup.clean("Hello world.") == "Hello world")
        #expect(TrailingPeriodCleanup.clean("你好。  ") == "你好")
        #expect(TrailingPeriodCleanup.clean("Hello world.\n") == "Hello world")
    }

    @Test func preservesInteriorPeriodsInMultiSentenceText() {
        #expect(TrailingPeriodCleanup.clean("第一句。第二句。") == "第一句。第二句")
        #expect(TrailingPeriodCleanup.clean("First. Second.") == "First. Second")
    }

    @Test func preservesOtherPunctuationEllipsesAbbreviationsAndPeriodOnly() {
        #expect(TrailingPeriodCleanup.clean("真的吗？") == "真的吗？")
        #expect(TrailingPeriodCleanup.clean("Really?") == "Really?")
        #expect(TrailingPeriodCleanup.clean("太好了！") == "太好了！")
        #expect(TrailingPeriodCleanup.clean("Great!") == "Great!")
        #expect(TrailingPeriodCleanup.clean("Wait...") == "Wait...")
        #expect(TrailingPeriodCleanup.clean("Wait……") == "Wait……")
        #expect(TrailingPeriodCleanup.clean("U.S.A.") == "U.S.A.")
        #expect(TrailingPeriodCleanup.clean("e.g.") == "e.g.")
        #expect(TrailingPeriodCleanup.clean(".") == ".")
        #expect(TrailingPeriodCleanup.clean("。") == "。")
    }

    @Test func composesCleanlyWithSpacedUppercaseCleanup() {
        #expect(TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean("Check the A P I.")) == "Check the API")
        #expect(TrailingPeriodCleanup.clean(SpacedUppercaseCleanup.clean("看下 P R。")) == "看下 PR")
    }
}
