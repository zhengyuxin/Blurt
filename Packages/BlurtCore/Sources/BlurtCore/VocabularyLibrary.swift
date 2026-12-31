import Foundation

public struct InstalledVocabularyPack: Codable, Equatable, Identifiable, Sendable {
    public let document: VocabularyPackFile
    public var isEnabled: Bool
    public let installationOrder: Int64
    public var id: UUID { document.pack.id }
}

public enum VocabularyTermSource: Hashable, Sendable {
    case personal(UUID)
    case pack(UUID, String)
}

public struct ResolvedVocabularyTerm: Identifiable, Equatable, Sendable {
    public let source: VocabularyTermSource
    public let term: String
    public let recognitionAliases: [String]
    public let isEnabled: Bool
    /// `VocabularyStore.canonicalKey(term)`, computed once because sorting and lookups need it repeatedly.
    public let canonicalKey: String
    public var id: VocabularyTermSource { source }

    public init(source: VocabularyTermSource, term: String, recognitionAliases: [String], isEnabled: Bool) {
        self.init(
            source: source, term: term, recognitionAliases: recognitionAliases, isEnabled: isEnabled,
            canonicalKey: VocabularyStore.canonicalKey(term)
        )
    }

    init(source: VocabularyTermSource, term: String, recognitionAliases: [String], isEnabled: Bool, canonicalKey: String) {
        self.source = source
        self.term = term
        self.recognitionAliases = recognitionAliases
        self.isEnabled = isEnabled
        self.canonicalKey = canonicalKey
    }
}

public struct VocabularyLibrarySnapshot: Equatable, Sendable {
    public let personalEntries: [VocabularyEntry]
    public let packs: [InstalledVocabularyPack]

    public init(personalEntries: [VocabularyEntry] = [], packs: [InstalledVocabularyPack] = []) {
        self.personalEntries = personalEntries
        self.packs = packs
    }

    public var resolvedEntries: [ResolvedVocabularyTerm] {
        var providers: [String: ResolvedVocabularyTerm] = [:]
        for entry in personalEntries {
            let key = VocabularyStore.canonicalKey(entry.term)
            providers[key] = .init(
                source: .personal(entry.id), term: entry.term,
                recognitionAliases: entry.recognitionAliases, isEnabled: entry.isEnabled, canonicalKey: key
            )
        }
        for pack in packs.sorted(by: Self.packOrder) where pack.isEnabled {
            for entry in pack.document.entries {
                let key = VocabularyStore.canonicalKey(entry.term)
                if providers[key] == nil {
                    providers[key] = .init(
                        source: .pack(pack.id, entry.id), term: entry.term,
                        recognitionAliases: entry.recognitionAliases, isEnabled: true, canonicalKey: key
                    )
                }
            }
        }
        return providers.values.sorted { $0.canonicalKey < $1.canonicalKey }
    }

    public var contextualStrings: [String] {
        Self.prioritizedContextTerms(from: resolvedEntries)
    }

    public var contextualEntries: [VocabularyContextEntry] {
        Self.prioritizedContextEntries(from: resolvedEntries)
    }

    /// Enabled personal terms come first (in canonical order), followed by enabled pack terms,
    /// so large vocabulary packs never crowd out personal or CJK terms under context budgets.
    public static func prioritizedContextTerms(from resolved: [ResolvedVocabularyTerm]) -> [String] {
        prioritizedContextEntries(from: resolved).map(\.term)
    }

    public static func prioritizedContextEntries(from resolved: [ResolvedVocabularyTerm]) -> [VocabularyContextEntry] {
        var personal: [VocabularyContextEntry] = []
        var packed: [VocabularyContextEntry] = []
        for entry in resolved where entry.isEnabled {
            let item = VocabularyContextEntry(term: entry.term, recognitionAliases: entry.recognitionAliases)
            switch entry.source {
            case .personal: personal.append(item)
            case .pack: packed.append(item)
            }
        }
        return personal + packed
    }

    static func packOrder(_ left: InstalledVocabularyPack, _ right: InstalledVocabularyPack) -> Bool {
        left.installationOrder == right.installationOrder
            ? left.id.uuidString < right.id.uuidString : left.installationOrder < right.installationOrder
    }
}

public struct VocabularyPackChange: Identifiable, Equatable, Sendable {
    public let previous: VocabularyPackEntry
    public let next: VocabularyPackEntry
    public var id: String { next.id }
}

public struct VocabularyPackPreview: Sendable {
    public enum Action: Sendable { case install, update, unchanged }
    public let document: VocabularyPackFile
    public let action: Action
    public let existingRevision: Int?
    public let existingEnabled: Bool
    public let previousMetadata: VocabularyPackMetadata?
    public let added: [VocabularyPackEntry]
    public let removed: [VocabularyPackEntry]
    public let changed: [VocabularyPackChange]
    public let metadataChanged: Bool
    public let personalOverlapCount: Int
    public let otherPackOverlapCount: Int
    public let repeatedAliasCount: Int
    public let sameNameCount: Int
    let expected: VocabularyLibrarySnapshot
}
