import Foundation

// Codable otherwise accepts duplicate keys before a schema decoder can inspect them.
struct StrictJSONKeys {
    private let bytes: [UInt8]
    private var position = 0

    static func validate(_ data: Data) throws {
        var scanner = StrictJSONKeys(bytes: Array(data))
        try scanner.value(depth: 0, path: "$")
        scanner.skipWhitespace()
        guard scanner.position == scanner.bytes.count else { throw scanner.invalid("Trailing JSON content.") }
    }

    private mutating func value(depth: Int, path: String) throws {
        guard depth <= 8 else { throw invalid("JSON nesting exceeds the pack structure.") }
        skipWhitespace()
        guard position < bytes.count else { throw invalid("Unexpected end of JSON.") }
        switch bytes[position] {
        case 123:
            position += 1
            skipWhitespace()
            if consume(125) { return }
            var keys = Set<String>()
            while true {
                skipWhitespace()
                let key = try string()
                guard keys.insert(key).inserted else {
                    throw invalid("Repeated object key at \(path).\(key.prefix(80)).")
                }
                skipWhitespace()
                guard consume(58) else { throw invalid("Expected ':' after an object key.") }
                try value(depth: depth + 1, path: path + "." + String(key.prefix(80)))
                skipWhitespace()
                if consume(125) { return }
                guard consume(44) else { throw invalid("Expected ',' or '}' in object.") }
            }
        case 91:
            position += 1
            skipWhitespace()
            if consume(93) { return }
            var index = 0
            while true {
                try value(depth: depth + 1, path: "\(path)[\(index)]")
                index += 1
                skipWhitespace()
                if consume(93) { return }
                guard consume(44) else { throw invalid("Expected ',' or ']' in array.") }
            }
        case 34:
            _ = try string()
        default:
            let start = position
            while position < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[position]) {
                position += 1
            }
            guard position > start else { throw invalid("Expected a JSON value.") }
        }
    }

    private mutating func string() throws -> String {
        let start = position
        guard consume(34) else { throw invalid("Expected a quoted JSON string.") }
        while position < bytes.count {
            let byte = bytes[position]
            position += 1
            if byte == 34 {
                return try JSONDecoder().decode(String.self, from: Data(bytes[start..<position]))
            }
            if byte == 92 {
                guard position < bytes.count else { throw invalid("Incomplete string escape.") }
                position += 1
            }
        }
        throw invalid("Unterminated JSON string.")
    }

    private mutating func skipWhitespace() {
        while position < bytes.count, [9, 10, 13, 32].contains(bytes[position]) { position += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        guard position < bytes.count, bytes[position] == byte else { return false }
        position += 1
        return true
    }

    private func invalid(_ message: String) -> VocabularyPackError {
        .invalid("\(message) Byte \(position).")
    }
}
