import Foundation

public enum SpacedUppercaseCleanup {
    /// Collapses runs of 2 or more standalone single ASCII uppercase letters (`A`–`Z`)
    /// separated only by horizontal ASCII spaces (`" "`).
    public static func clean(_ text: String) -> String {
        guard text.contains(" ") else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        result.reserveCapacity(scalars.count)

        var cursor = 0
        while cursor < scalars.count {
            guard isASCIIUppercase(scalars[cursor]),
                  cursor == 0 || !isWordAttachment(scalars[cursor - 1]) else {
                result.append(scalars[cursor])
                cursor += 1
                continue
            }

            var letters: [UnicodeScalar] = [scalars[cursor]]
            var probe = cursor + 1
            var end = probe

            while probe < scalars.count {
                var spaceEnd = probe
                while spaceEnd < scalars.count, scalars[spaceEnd] == " " {
                    spaceEnd += 1
                }
                guard spaceEnd > probe,
                      spaceEnd < scalars.count,
                      isASCIIUppercase(scalars[spaceEnd]),
                      spaceEnd + 1 == scalars.count || !isWordAttachment(scalars[spaceEnd + 1]) else {
                    break
                }
                letters.append(scalars[spaceEnd])
                probe = spaceEnd + 1
                end = probe
            }

            if letters.count >= 2 {
                result.append(contentsOf: letters)
                cursor = end
            } else {
                result.append(scalars[cursor])
                cursor += 1
            }
        }
        return String(result)
    }

    private static func isASCIIUppercase(_ scalar: UnicodeScalar) -> Bool {
        (0x41...0x5A).contains(scalar.value)
    }

    private static func isWordAttachment(_ scalar: UnicodeScalar) -> Bool {
        let value = scalar.value
        return (0x41...0x5A).contains(value)
            || (0x61...0x7A).contains(value)
            || (0x30...0x39).contains(value)
            || value == 0x5F // '_'
            || value == 0x27 // '\''
            || value == 0x2019 // '’'
    }
}
