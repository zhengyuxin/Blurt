import Foundation

public enum RepeatedFillerCleanup {
    public static func clean(_ text: String) -> String {
        guard !text.contains(where: { "\"'“”‘’「」『』".contains($0) }) else { return text }
        let characters = Array(text)
        var result: [Character] = []
        var cursor = 0
        while cursor < characters.count {
            let filler = characters[cursor]
            guard isFiller(filler), cursor == 0 || isBoundary(characters[cursor - 1]) else {
                result.append(filler)
                cursor += 1
                continue
            }
            var end = cursor + 1
            var count = 1
            while end < characters.count {
                var next = end
                while next < characters.count, isSoftSeparator(characters[next]) { next += 1 }
                guard next < characters.count, characters[next] == filler else { break }
                count += 1
                end = next + 1
            }
            var after = end
            while after < characters.count, isSoftSeparator(characters[after]) { after += 1 }
            if count >= 2, after > end, after < characters.count,
               !isFiller(characters[after]), characters[after].isLetter || characters[after].isNumber,
               !isMeaningfulResponse(filler: filler, following: characters[after...]) {
                cursor = after
            } else {
                result.append(contentsOf: characters[cursor..<end])
                cursor = end
            }
        }
        return String(result)
    }

    private static func isFiller(_ character: Character) -> Bool {
        "额呃嗯啊".contains(character)
    }

    private static func isMeaningfulResponse(filler: Character, following: ArraySlice<Character>) -> Bool {
        if let ending = following.first(where: { "。.!！？?\n\r".contains($0) }), "!！？?".contains(ending) {
            return true
        }
        guard "嗯啊".contains(filler) else { return false }
        let response = String(following.prefix(12)).lowercased()
        return [
            "好", "是", "对", "没", "不", "谢谢", "明白", "了解", "收到", "知道",
            "可以", "行", "同意", "当然", "确实", "yes", "no", "ok", "right", "sure"
        ].contains { response.hasPrefix($0) }
    }

    private static func isSoftSeparator(_ character: Character) -> Bool {
        "，,、 \t".contains(character)
    }

    private static func isBoundary(_ character: Character) -> Bool {
        isSoftSeparator(character) || "。.!！？?\n\r；;：:".contains(character)
    }
}
