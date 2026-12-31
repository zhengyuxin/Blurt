import Foundation
import Testing
@testable import BlurtCore

@Suite("Managed vocabulary packs")
struct VocabularyPackStoreTests {
    static func pack(name: String = "Shared", terms: [String] = ["Kubernetes", "kubectl"]) -> VocabularyPackFile {
        .init(pack: .init(name: name), entries: terms.enumerated().map {
            .init(id: "term-\($0.offset)", term: $0.element)
        })
    }

    @Test func newPacksAreDisabledRepeatImportIsNoOpAndUpdatesPreserveLocalState() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let document = Self.pack()
        let preview = try await store.previewPack(document)
        #expect(preview.action == .install)
        let installed = try await store.importPack(preview)
        #expect(installed.packs.count == 1 && installed.contextualStrings.isEmpty)
        #expect(!installed.packs[0].isEnabled)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
        let enabled = try await store.setPackEnabled(id: document.pack.id, enabled: true)
        #expect(enabled.contextualStrings == ["kubectl", "Kubernetes"])
        let repeated = try await store.previewPack(document)
        #expect(repeated.action == .unchanged)
        #expect(try await store.importPack(repeated) == enabled)
        var updated = document
        updated.pack.revision = 2
        updated.entries.removeLast()
        updated.entries.append(.init(id: "coredns", term: "CoreDNS"))
        let update = try await store.previewPack(updated)
        #expect(update.action == .update && update.added.map(\.term) == ["CoreDNS"])
        #expect(update.removed.map(\.term) == ["kubectl"])
        let applied = try await store.importPack(update)
        #expect(applied.packs[0].isEnabled)
        #expect(applied.packs[0].installationOrder == enabled.packs[0].installationOrder)
        #expect(try await VocabularyStore(fileURL: files.file).loadLibrary() == applied)
        await #expect(throws: VocabularyPackError.downgrade) { try await store.previewPack(document) }
    }

    @Test func resolvedTermsCarryTheirCanonicalKeyAndSortByIt() {
        let personal = VocabularyEntry(term: "Cafe\u{301}", recognitionAliases: [], isEnabled: true)
        var document = Self.pack(terms: ["zsh", "CAFÉ", "Bash", "apt"])
        document.pack.name = "Shell"
        let library = VocabularyLibrarySnapshot(
            personalEntries: [personal],
            packs: [.init(document: document, isEnabled: true, installationOrder: 1)]
        )
        let resolved = library.resolvedEntries
        #expect(resolved.allSatisfy { $0.canonicalKey == VocabularyStore.canonicalKey($0.term) })
        #expect(resolved.map(\.canonicalKey) == resolved.map(\.canonicalKey).sorted())
        #expect(resolved.map(\.term) == ["apt", "Bash", "Cafe\u{301}", "zsh"])
        #expect(resolved.first { $0.term == "Cafe\u{301}" }?.source == .personal(personal.id))
    }

    @Test func contextualStringsPrioritizePersonalTermsIncludingChineseAheadOfPacks() {
        let personal = [
            VocabularyEntry(term: "zsh", recognitionAliases: [], isEnabled: true),
            VocabularyEntry(term: "专有名词", recognitionAliases: [], isEnabled: true),
            VocabularyEntry(term: "disabled-personal", recognitionAliases: [], isEnabled: false)
        ]
        var document = Self.pack(terms: ["apt", "Bash"])
        document.pack.name = "Shell"
        let library = VocabularyLibrarySnapshot(
            personalEntries: personal,
            packs: [.init(document: document, isEnabled: true, installationOrder: 1)]
        )
        #expect(library.resolvedEntries.map(\.term) == ["apt", "Bash", "disabled-personal", "zsh", "专有名词"])
        #expect(library.contextualStrings == ["zsh", "专有名词", "apt", "Bash"])
    }

    @Test func personalOverridesAndEarlierPacksSurviveDisableDeleteAndCopy() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let personal = VocabularyEntry(term: "Kubernetes", recognitionAliases: ["private observation"], isEnabled: false)
        _ = try await store.upsert(personal)
        let personalBytes = try Data(contentsOf: files.file)
        let first = Self.pack(terms: ["KUBERNETES", "kubectl"])
        let second = Self.pack(terms: ["kubernetes", "KUBECTL", "CoreDNS"])
        _ = try await store.importPack(store.previewPack(first), enabled: true)
        let library = try await store.importPack(store.previewPack(second), enabled: true)
        #expect(library.contextualStrings == ["CoreDNS", "kubectl"])
        #expect(library.resolvedEntries.first { $0.term == "Kubernetes" }?.source == .personal(personal.id))
        let disabled = try await store.setPackEnabled(id: first.pack.id, enabled: false)
        #expect(disabled.contextualStrings == ["CoreDNS", "KUBECTL"])
        _ = try await store.deletePack(id: first.pack.id)
        #expect(try Data(contentsOf: files.file) == personalBytes)
        #expect(try await store.load() == [personal])
        _ = try await store.delete(id: personal.id)
        #expect(try await store.loadLibrary().contextualStrings.contains("kubernetes"))
    }

    @Test func stalePreviewsSameVersionConflictsAndFailedWritesCannotOverwrite() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let document = Self.pack()
        let stale = try await store.previewPack(document)
        _ = try await store.upsert(.init(term: "Personal"))
        await #expect(throws: VocabularyPackError.stalePreview) { try await store.importPack(stale) }
        #expect(try await store.loadLibrary().packs.isEmpty)
        _ = try await store.importPack(store.previewPack(document))
        var conflict = document
        conflict.pack.name = "Unexpected new name"
        await #expect(throws: VocabularyPackError.revisionConflict) { try await store.previewPack(conflict) }
        conflict.pack.revision = 2
        let preview = try await store.previewPack(conflict)
        _ = try await store.setPackEnabled(id: document.pack.id, enabled: true)
        await #expect(throws: VocabularyPackError.stalePreview) { try await store.importPack(preview) }
        let before = try await store.loadLibrary()
        let current = try await store.previewPack(conflict)
        let directory = files.file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        await #expect(throws: (any Error).self) { try await store.importPack(current) }
        #expect(try await store.loadLibrary() == before)
    }

    @Test func unreadableCatalogIsNotTreatedAsAnEmptyLibraryOrReplaced() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let personal = VocabularyEntry(term: "Personal", recognitionAliases: ["kept"])
        _ = try await store.upsert(personal)
        _ = try await store.importPack(store.previewPack(Self.pack()))
        let catalog = await store.packFileURL
        let broken = Data("broken catalog".utf8)
        try broken.write(to: catalog)
        await #expect(throws: (any Error).self) { try await store.loadLibrary() }
        await #expect(throws: (any Error).self) { try await store.previewPack(Self.pack(name: "Another")) }
        #expect(try Data(contentsOf: catalog) == broken)
        #expect(try await store.load() == [personal])
    }
}
