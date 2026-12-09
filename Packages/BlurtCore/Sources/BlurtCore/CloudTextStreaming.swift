import Foundation

public enum BilingualLanguage: String, Hashable, Sendable {
    case chinese, english
}

public enum CloudTextProgress: Equatable, Sendable {
    case translatorStarted, translatorFinished
    case transportStarted, responseHeadersReceived, firstStreamEvent, firstTextDelta
    case modelIdentified(String)
}

public struct BilingualTextPreview: Equatable, Sendable {
    public let chinese: String
    public let english: String
    public init(chinese: String = "", english: String = "") {
        self.chinese = chinese
        self.english = english
    }
    public var hasText: Bool { !chinese.isEmpty || !english.isEmpty }
}

struct ChatCompletionStreamDecoder {
    private(set) var modelIdentifier: String?
    private var content = ""
    private var wireBytes = 0
    private var contentBytes = 0
    private var stopped = false
    private var done = false

    mutating func consume(_ line: String) throws -> String? {
        wireBytes += line.utf8.count + 1
        guard wireBytes <= 8_388_608, line.utf8.count <= 1_048_576 else { throw CloudTextError.response }
        if line.hasPrefix("data:") {
            guard !done else { throw CloudTextError.response }
            var value = line.dropFirst(5)
            if value.first == " " { value = value.dropFirst() }
            // AsyncBytes.lines omits empty separators; Azure sends one complete JSON event per data line.
            return try decode(String(value))
        }
        return nil
    }

    func finish() throws -> String {
        guard stopped, done, !content.isEmpty else { throw CloudTextError.response }
        return content
    }

    private mutating func decode(_ payload: String) throws -> String? {
        if payload == "[DONE]" {
            guard stopped else { throw CloudTextError.response }
            done = true
            return nil
        }
        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable { let content: String? }
                let index: Int
                let delta: Delta?
                let finish_reason: String?
            }
            let choices: [Choice]
            let model: String?

            private enum CodingKeys: String, CodingKey { case choices, model }

            init(from decoder: any Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                choices = try values.decode([Choice].self, forKey: .choices)
                // Optional diagnostics must not invalidate an otherwise valid response.
                model = try? values.decode(String.self, forKey: .model)
            }
        }
        let chunk: Chunk
        do { chunk = try JSONDecoder().decode(Chunk.self, from: Data(payload.utf8)) }
        catch { throw CloudTextError.response }
        if modelIdentifier == nil, let model = chunk.model,
           !model.isEmpty, model.utf8.count <= 128,
           model.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) {
            modelIdentifier = model
        }
        guard chunk.choices.count <= 1 else { throw CloudTextError.response }
        guard let choice = chunk.choices.first else { return nil }
        guard choice.index == 0 else { throw CloudTextError.response }
        let delta = choice.delta?.content ?? ""
        if !delta.isEmpty {
            guard !stopped else { throw CloudTextError.response }
            contentBytes += delta.utf8.count
            guard contentBytes <= 1_048_576 else { throw CloudTextError.response }
            content += delta
        }
        if let reason = choice.finish_reason {
            guard reason == "stop" else { throw CloudTextError.response }
            stopped = true
        }
        return delta.isEmpty ? nil : delta
    }
}

// This decodes display-only prefixes. Only the final strict JSON decoder can authorize a result.
enum BilingualJSONPreview {
    static func parse(_ text: String) -> BilingualTextPreview {
        let bytes = Array(text.utf8)
        var index = 0
        var chinese = ""
        var english = ""
        skipWhitespace(bytes, index: &index)
        guard index < bytes.count, bytes[index] == 123 else { return .init() }
        index += 1
        while index < bytes.count {
            skipWhitespace(bytes, index: &index)
            guard let key = string(bytes, index: &index), key.complete else { break }
            skipWhitespace(bytes, index: &index)
            guard index < bytes.count, bytes[index] == 58 else { break }
            index += 1
            skipWhitespace(bytes, index: &index)
            guard let value = string(bytes, index: &index) else { break }
            if key.text == "chinese" { chinese = value.text }
            if key.text == "english" { english = value.text }
            guard value.complete else { break }
            skipWhitespace(bytes, index: &index)
            guard index < bytes.count, bytes[index] == 44 else { break }
            index += 1
        }
        return .init(chinese: chinese, english: english)
    }

    private static func skipWhitespace(_ bytes: [UInt8], index: inout Int) {
        while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
    }

    private static func string(_ bytes: [UInt8], index: inout Int) -> (text: String, complete: Bool)? {
        guard index < bytes.count, bytes[index] == 34 else { return nil }
        let start = index
        index += 1
        var safeEnd = index
        var complete = false
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 34 {
                index += 1
                safeEnd = index
                complete = true
                break
            }
            guard byte >= 32 else { return nil }
            if byte == 92 {
                guard index + 1 < bytes.count else { break }
                if bytes[index + 1] == 117 {
                    guard index + 6 <= bytes.count else { break }
                    guard let scalar = hex(bytes, start: index + 2) else { return nil }
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard index + 12 <= bytes.count else { break }
                        guard bytes[index + 6] == 92, bytes[index + 7] == 117,
                              let low = hex(bytes, start: index + 8), (0xDC00...0xDFFF).contains(low) else {
                            return nil
                        }
                        index += 12
                    } else {
                        guard !(0xDC00...0xDFFF).contains(scalar) else { return nil }
                        index += 6
                    }
                } else {
                    guard [34, 47, 92, 98, 102, 110, 114, 116].contains(bytes[index + 1]) else { return nil }
                    index += 2
                }
            } else {
                index += 1
            }
            safeEnd = index
        }
        var data = Data(bytes[start..<safeEnd])
        if !complete { data.append(34) }
        guard let value = try? JSONDecoder().decode(String.self, from: data) else { return nil }
        return (value, complete)
    }

    private static func hex(_ bytes: [UInt8], start: Int) -> UInt32? {
        var value: UInt32 = 0
        for byte in bytes[start..<(start + 4)] {
            let digit: UInt32
            switch byte {
            case 48...57: digit = UInt32(byte - 48)
            case 65...70: digit = UInt32(byte - 55)
            case 97...102: digit = UInt32(byte - 87)
            default: return nil
            }
            value = value * 16 + digit
        }
        return value
    }
}

actor BilingualPreviewBuffer {
    private var text = ""
    private var last = BilingualTextPreview()
    private var lastPublished: ContinuousClock.Instant?
    private let publish: @Sendable (BilingualTextPreview) async -> Void

    init(publish: @escaping @Sendable (BilingualTextPreview) async -> Void) { self.publish = publish }

    func append(_ delta: String) async {
        guard !Task.isCancelled else { return }
        text += delta
        let now = ContinuousClock.now
        if let lastPublished, lastPublished.duration(to: now) < .milliseconds(80) { return }
        let preview = BilingualJSONPreview.parse(text)
        guard preview.hasText, preview != last else { return }
        last = preview
        lastPublished = now
        await publish(preview)
    }
}
