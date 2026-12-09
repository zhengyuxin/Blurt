import Foundation

extension VocabularyStore {
    var packFileURL: URL {
        fileURL.deletingLastPathComponent()
            .appendingPathComponent(fileURL.deletingPathExtension().lastPathComponent + "-packs.json")
    }

    public func loadLibrary() throws -> VocabularyLibrarySnapshot {
        try JSONFile.transaction { try readLibrary() }
    }

    public func previewPack(_ document: VocabularyPackFile) throws -> VocabularyPackPreview {
        _ = try VocabularyPackCodec.encodeJSON(document)
        return try JSONFile.transaction { try Self.makePackPreview(document, library: readLibrary()) }
    }

    public func importPack(_ preview: VocabularyPackPreview, enabled: Bool = false) throws -> VocabularyLibrarySnapshot {
        try JSONFile.transaction {
            let library = try readLibrary()
            guard library == preview.expected else { throw VocabularyPackError.stalePreview }
            if preview.action == .unchanged { return library }
            var packs = library.packs
            if let index = packs.firstIndex(where: { $0.id == preview.document.pack.id }) {
                let old = packs[index]
                packs[index] = InstalledVocabularyPack(
                    document: preview.document, isEnabled: old.isEnabled, installationOrder: old.installationOrder
                )
            } else {
                let order = packs.map(\.installationOrder).max() ?? 0
                guard order < Int64.max else { throw VocabularyPackError.invalid("Pack installation order is exhausted.") }
                packs.append(InstalledVocabularyPack(document: preview.document, isEnabled: enabled, installationOrder: order + 1))
            }
            try JSONFile.write(packs, to: packFileURL)
            return .init(personalEntries: library.personalEntries, packs: packs)
        }
    }

    public func setPackEnabled(id: UUID, enabled: Bool) throws -> VocabularyLibrarySnapshot {
        try JSONFile.transaction {
            let library = try readLibrary()
            var packs = library.packs
            guard let index = packs.firstIndex(where: { $0.id == id }) else { throw VocabularyPackError.stalePreview }
            if packs[index].isEnabled != enabled {
                packs[index].isEnabled = enabled
                try JSONFile.write(packs, to: packFileURL)
            }
            return .init(personalEntries: library.personalEntries, packs: packs)
        }
    }

    public func deletePack(id: UUID) throws -> VocabularyLibrarySnapshot {
        try JSONFile.transaction {
            let library = try readLibrary()
            guard library.packs.contains(where: { $0.id == id }) else { throw VocabularyPackError.stalePreview }
            let packs = library.packs.filter { $0.id != id }
            try JSONFile.write(packs, to: packFileURL)
            return .init(personalEntries: library.personalEntries, packs: packs)
        }
    }

    private func readLibrary() throws -> VocabularyLibrarySnapshot {
        let personal = try readValidated().sorted(by: Self.ordered)
        let packs = try JSONFile.read(InstalledVocabularyPack.self, from: packFileURL)
        var ids = Set<UUID>()
        for pack in packs {
            guard ids.insert(pack.id).inserted, pack.installationOrder > 0 else {
                throw VocabularyPackError.invalid("The installed pack catalog has repeated identities or an invalid order.")
            }
            try VocabularyPackCodec.validate(pack.document)
        }
        return .init(personalEntries: personal, packs: packs.sorted(by: VocabularyLibrarySnapshot.packOrder))
    }

    private static func makePackPreview(
        _ document: VocabularyPackFile, library: VocabularyLibrarySnapshot
    ) throws -> VocabularyPackPreview {
        let old = library.packs.first { $0.id == document.pack.id }
        let action: VocabularyPackPreview.Action
        if let old {
            guard document.pack.revision >= old.document.pack.revision else { throw VocabularyPackError.downgrade }
            if document.pack.revision == old.document.pack.revision {
                guard document == old.document else { throw VocabularyPackError.revisionConflict }
                action = .unchanged
            } else { action = .update }
        } else { action = .install }
        let oldEntries = Dictionary(uniqueKeysWithValues: (old?.document.entries ?? []).map { ($0.id, $0) })
        let newEntries = Dictionary(uniqueKeysWithValues: document.entries.map { ($0.id, $0) })
        let personal = Set(library.personalEntries.map { canonicalKey($0.term) })
        let otherTerms = Set(library.packs.filter { $0.id != document.pack.id }
            .flatMap { $0.document.entries.map { canonicalKey($0.term) } })
        return VocabularyPackPreview(
            document: document, action: action, existingRevision: old?.document.pack.revision,
            existingEnabled: old?.isEnabled ?? false,
            previousMetadata: old?.document.pack,
            added: document.entries.filter { oldEntries[$0.id] == nil },
            removed: (old?.document.entries ?? []).filter { newEntries[$0.id] == nil },
            changed: document.entries.compactMap { entry in
                guard let before = oldEntries[entry.id], before != entry else { return nil }
                return VocabularyPackChange(previous: before, next: entry)
            },
            metadataChanged: old.map {
                $0.document.pack.name != document.pack.name
                    || $0.document.pack.description != document.pack.description
                    || $0.document.pack.sourceURLs != document.pack.sourceURLs
            } ?? false,
            personalOverlapCount: document.entries.filter { personal.contains(canonicalKey($0.term)) }.count,
            otherPackOverlapCount: document.entries.filter { otherTerms.contains(canonicalKey($0.term)) }.count,
            repeatedAliasCount: document.entries.reduce(0) {
                $0 + $1.recognitionAliases.count - Set($1.recognitionAliases.map(canonicalKey)).count
            },
            sameNameCount: library.packs.filter {
                $0.id != document.pack.id && canonicalKey($0.document.pack.name) == canonicalKey(document.pack.name)
            }.count,
            expected: library
        )
    }
}
