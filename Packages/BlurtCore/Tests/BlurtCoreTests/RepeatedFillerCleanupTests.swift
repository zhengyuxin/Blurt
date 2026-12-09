import Foundation
import Testing
@testable import BlurtCore

@Suite("Conservative repeated filler cleanup")
struct RepeatedFillerCleanupTests {
    @Test(arguments: [
        "", "嗯", "嗯嗯", "额，额", "啊啊！", "嗯嗯，好的。", "嗯，嗯，是的。",
        "啊啊，怎么回事？", "我听到了，嗯嗯，谢谢。", "额，我们开始。",
        "金额额度不变。", "阿根廷和啊哈不是填充词。",
        "他说“额，额，我们开始”。", "\"嗯嗯，我们开始。\"", "原话是“然后，呃，呃，我们开始”。",
        "额\n额，我们开始。", "嗯，啊，我们开始。", "额额我们开始。"
    ])
    func meaningfulAmbiguousQuotedOrSingleFillersAreUnchanged(_ input: String) {
        #expect(RepeatedFillerCleanup.clean(input) == input)
    }

    @Test(arguments: [
        ("额，额，我们开始", "我们开始"),
        ("我想，呃，呃，先这样。", "我想，先这样。"),
        ("嗯嗯，我们继续讨论。", "我们继续讨论。"),
        ("啊，啊，我们开始。", "我们开始。")
    ])
    func removesOnlyRepeatedRunsBeforeSubstantiveText(input: String, expected: String) {
        #expect(RepeatedFillerCleanup.clean(input) == expected)
    }
}
