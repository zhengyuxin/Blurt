import Foundation

public struct VocabularyPackFile: Codable, Equatable, Sendable {
    public let format = "blurt.vocabulary-pack"
    public let schemaVersion = 1
    public var pack: VocabularyPackMetadata
    public var entries: [VocabularyPackEntry]

    public init(pack: VocabularyPackMetadata, entries: [VocabularyPackEntry]) {
        self.pack = pack
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey { case format, schemaVersion, pack, entries }

    public init(from decoder: Decoder) throws {
        try rejectUnknownVocabularyKeys(decoder, allowed: ["format", "schemaVersion", "pack", "entries"])
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(String.self, forKey: .format) == format,
              try values.decode(Int.self, forKey: .schemaVersion) == schemaVersion else {
            throw VocabularyPackError.invalid("Unsupported format or schemaVersion.")
        }
        pack = try values.decode(VocabularyPackMetadata.self, forKey: .pack)
        entries = try values.decode([VocabularyPackEntry].self, forKey: .entries)
    }
}

public struct VocabularyPackMetadata: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var revision: Int
    public var description: String
    public var sourceURLs: [String]

    public init(id: UUID = UUID(), name: String, revision: Int = 1, description: String = "", sourceURLs: [String] = []) {
        self.id = id
        self.name = name
        self.revision = revision
        self.description = description
        self.sourceURLs = sourceURLs
    }

    private enum CodingKeys: String, CodingKey { case id, name, revision, description, sourceURLs }

    public init(from decoder: Decoder) throws {
        try rejectUnknownVocabularyKeys(decoder, allowed: ["id", "name", "revision", "description", "sourceURLs"])
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        revision = try values.decode(Int.self, forKey: .revision)
        description = try values.contains(.description) ? values.decode(String.self, forKey: .description) : ""
        sourceURLs = try values.contains(.sourceURLs) ? values.decode([String].self, forKey: .sourceURLs) : []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id.uuidString.lowercased(), forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(revision, forKey: .revision)
        if !description.isEmpty { try values.encode(description, forKey: .description) }
        if !sourceURLs.isEmpty { try values.encode(sourceURLs, forKey: .sourceURLs) }
    }
}

public struct VocabularyPackEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var term: String
    public var recognitionAliases: [String]

    public init(id: String = UUID().uuidString.lowercased(), term: String, recognitionAliases: [String] = []) {
        self.id = id
        self.term = term
        self.recognitionAliases = recognitionAliases
    }

    private enum CodingKeys: String, CodingKey { case id, term, recognitionAliases }

    public init(from decoder: Decoder) throws {
        try rejectUnknownVocabularyKeys(decoder, allowed: ["id", "term", "recognitionAliases"])
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        term = try values.decode(String.self, forKey: .term)
        recognitionAliases = try values.contains(.recognitionAliases)
            ? values.decode([String].self, forKey: .recognitionAliases) : []
    }
}

private struct VocabularyJSONKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private func rejectUnknownVocabularyKeys(_ decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: VocabularyJSONKey.self)
    if let key = container.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
        let path = (decoder.codingPath.map(\.stringValue) + [String(key.stringValue.prefix(80))]).joined(separator: ".")
        throw VocabularyPackError.invalid("Unknown field: \(path).")
    }
}

public enum VocabularyPackError: Error, LocalizedError, Sendable, Equatable {
    case invalid(String), tooLarge, stalePreview, revisionConflict, downgrade, incorrectTarget, unavailable

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): "Invalid vocabulary pack: \(detail)"
        case .tooLarge: "The vocabulary file exceeds the 5 MiB or 10,000-entry limit. Nothing was truncated."
        case .stalePreview: "Vocabulary changed after this preview. Refresh the preview before importing."
        case .revisionConflict: "This pack ID and revision already have different content. Increase the revision or create a new pack ID."
        case .downgrade: "An older revision cannot replace the installed vocabulary pack."
        case .incorrectTarget: "The selected file does not have the ID of the pack being updated."
        case .unavailable: "Vocabulary storage is unavailable or another operation is active."
        }
    }
}
