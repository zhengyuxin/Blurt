import Foundation

public enum TrailingPeriodCleanup {
    /// Removes a single trailing Chinese (`。`) or ASCII (`.`) period at the end of a dictation,
    /// preserving ellipses (`...`, `……`), dotted abbreviations (`U.S.A.`, `e.g.`), other sentence
    /// punctuation (`?`, `？`, `!`, `！`), and interior periods.
    public static func clean(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var end = scalars.count
        while end > 0, CharacterSet.whitespacesAndNewlines.contains(scalars[end - 1]) {
            end -= 1
        }
        guard end > 0 else { return text }

        let last = scalars[end - 1]
        let shouldStrip: Bool
        if last == "\u{3002}" { // '。'
            shouldStrip = true
        } else if last == "." {
            let precededByDot = end >= 2 && scalars[end - 2] == "."
            let isDottedAbbreviation = end >= 3 && scalars[end - 3] == "."
            shouldStrip = !precededByDot && !isDottedAbbreviation
        } else {
            shouldStrip = false
        }

        guard shouldStrip else { return text }
        let stripped = String(String.UnicodeScalarView(scalars[0..<(end - 1)]))
        guard !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return text
        }
        return stripped
    }
}
