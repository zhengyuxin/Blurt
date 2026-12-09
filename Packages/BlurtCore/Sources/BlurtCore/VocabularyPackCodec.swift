import Foundation
import OSLog

public struct VocabularyPackLoadedFile: Sendable {
    public var document: VocabularyPackFile
    public let isTextList: Bool
    public let duplicateCount: Int

    public init(document: VocabularyPackFile, isTextList: Bool = false, duplicateCount: Int = 0) {
        self.document = document
        self.isTextList = isTextList
        self.duplicateCount = duplicateCount
    }
}

public enum VocabularyPackCodec {
    public static let maximumBytes = 5 * 1_024 * 1_024
    public static let maximumEntries = 10_000

    public static func read(_ url: URL) throws -> VocabularyPackLoadedFile {
        guard url.isFileURL, ["json", "txt"].contains(url.pathExtension.lowercased()) else {
            throw VocabularyPackError.invalid("Choose a local .blurt-vocab.json or .txt file.")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize else {
            throw VocabularyPackError.invalid("The selected item is not a regular file.")
        }
        guard size <= maximumBytes else { throw VocabularyPackError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do { try handle.close() }
            catch { Logger(subsystem: "sea5star.Blurt", category: "Vocabulary").error("Close imported file: \(error.localizedDescription, privacy: .private)") }
        }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65_536, maximumBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= maximumBytes else { throw VocabularyPackError.tooLarge }
        }
        if url.pathExtension.lowercased() == "txt" { return try decodeText(data, name: "Imported word list") }
        return try VocabularyPackLoadedFile(document: decodeJSON(data))
    }

    public static func decodeText(_ data: Data, name: String) throws -> VocabularyPackLoadedFile {
        guard data.count <= maximumBytes else { throw VocabularyPackError.tooLarge }
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data(data.dropFirst(3)) : data
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw VocabularyPackError.invalid("The list must contain valid UTF-8.")
        }
        var entries: [VocabularyPackEntry] = []
        var seen = Set<String>()
        var duplicates = 0
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let term = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.isEmpty { continue }
            guard VocabularyStore.validText(term) else {
                throw VocabularyPackError.invalid("Invalid term on line \(index + 1).")
            }
            if seen.insert(VocabularyStore.canonicalKey(term)).inserted {
                guard entries.count < maximumEntries else { throw VocabularyPackError.tooLarge }
                entries.append(.init(term: term))
            } else { duplicates += 1 }
        }
        let document = VocabularyPackFile(pack: .init(name: name), entries: entries)
        try validate(document)
        return VocabularyPackLoadedFile(document: document, isTextList: true, duplicateCount: duplicates)
    }

    public static func encodeText(_ document: VocabularyPackFile) throws -> Data {
        try validate(document)
        let data = Data((document.entries.map(\.term).joined(separator: "\n") + (document.entries.isEmpty ? "" : "\n")).utf8)
        guard data.count <= maximumBytes else { throw VocabularyPackError.tooLarge }
        return data
    }

    public static func decodeJSON(_ data: Data) throws -> VocabularyPackFile {
        guard data.count <= maximumBytes else { throw VocabularyPackError.tooLarge }
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data(data.dropFirst(3)) : data
        guard String(data: bytes, encoding: .utf8) != nil else {
            throw VocabularyPackError.invalid("The file must contain valid UTF-8.")
        }
        do {
            try StrictJSONKeys.validate(bytes)
            let document = try JSONDecoder().decode(VocabularyPackFile.self, from: bytes)
            try validate(document)
            return document
        } catch let error as DecodingError {
            let context: DecodingError.Context
            switch error {
            case .dataCorrupted(let value), .keyNotFound(_, let value),
                 .typeMismatch(_, let value), .valueNotFound(_, let value): context = value
            @unknown default: throw VocabularyPackError.invalid("Unsupported JSON structure.")
            }
            throw VocabularyPackError.invalid(
                "\(context.codingPath.map(\.stringValue).joined(separator: ".")): \(context.debugDescription)"
            )
        }
    }

    public static func encodeJSON(_ document: VocabularyPackFile) throws -> Data {
        try validate(document)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(document)
        data.append(0x0a)
        guard data.count <= maximumBytes else { throw VocabularyPackError.tooLarge }
        return data
    }

    public static func validate(_ document: VocabularyPackFile) throws {
        guard VocabularyStore.validText(document.pack.name), document.pack.name.unicodeScalars.count <= 128 else {
            throw VocabularyPackError.invalid("pack.name must contain 1–128 valid text scalars.")
        }
        guard (1...2_147_483_647).contains(document.pack.revision) else {
            throw VocabularyPackError.invalid("pack.revision must be a positive 32-bit integer.")
        }
        guard document.pack.description.unicodeScalars.count <= 2_048,
              document.pack.description.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\r" || $0 == "\t"
              }), document.pack.sourceURLs.count <= 16 else {
            throw VocabularyPackError.invalid("pack.description or pack.sourceURLs exceeds its limits.")
        }
        for (index, raw) in document.pack.sourceURLs.enumerated() {
            guard raw.utf8.count <= 2_048, let url = URLComponents(string: raw),
                  url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else {
                throw VocabularyPackError.invalid("pack.sourceURLs[\(index)] must be an HTTPS URL without credentials.")
            }
        }
        guard document.entries.count <= maximumEntries else { throw VocabularyPackError.tooLarge }
        var ids = Set<String>(), terms = Set<String>()
        for (index, entry) in document.entries.enumerated() {
            let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-".utf8)
            guard (1...64).contains(entry.id.utf8.count),
                  entry.id.utf8.allSatisfy({ allowed.contains($0) }),
                  entry.id.first.map({ $0.isASCII && ($0.isLetter || $0.isNumber) }) == true,
                  ids.insert(entry.id).inserted else {
                throw VocabularyPackError.invalid("entries[\(index)].id is invalid or repeated.")
            }
            guard VocabularyStore.validText(entry.term),
                  entry.recognitionAliases.count <= 64,
                  entry.recognitionAliases.allSatisfy(VocabularyStore.validText) else {
                throw VocabularyPackError.invalid("entries[\(index)] contains an invalid term or recognition alias.")
            }
            guard terms.insert(VocabularyStore.canonicalKey(entry.term)).inserted else {
                throw VocabularyPackError.invalid("entries[\(index)].term duplicates another canonical term.")
            }
        }
    }
}
