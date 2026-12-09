import Foundation
import Testing
import BlurtCore

@Suite("Vocabulary persistence")
struct VocabularyStoreTests {
    @Test func builtInVocabularyPacksAreStableAndValid() {
        let packs: [VocabularyPack] = VocabularyPack.builtIn
        #expect(packs.map(\.id) == ["kubernetes", "azure", "windows-apps"])
        #expect(packs.count == 3)
        #expect(Set(packs.map(\.id)).count == packs.count)
        #expect(packs.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty && !$0.terms.isEmpty })
        #expect(packs.flatMap(\.terms).count == 95)
        #expect(packs.flatMap(\.terms).allSatisfy { term in
            !term.isEmpty && term == term.trimmingCharacters(in: .whitespacesAndNewlines)
        })
    }

    @Test func previewImportCountsAndDoesNotWrite() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let existing = VocabularyEntry(term: "Azure")
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.upsert(existing)
        let bytes = try Data(contentsOf: files.file)
        let preview = try await store.previewImport(
            terms: ["  Azure  ", "", "Kubernetes", "kubernetes", "  Windows Terminal  "],
            enabled: true
        )
        #expect(preview.additions == ["Kubernetes", "Windows Terminal"])
        #expect(preview.existingCount == 1)
        #expect(preview.duplicateCount == 1)
        #expect(preview.enabledCountAfterImport == 3)
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func successfulImportIsAtomicAndStable() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let result = try await store.importTerms(
            ["  kubernetes  ", "Azure", "azure", "Windows Terminal", "Kubernetes"],
            enabled: true
        )
        #expect(result.addedCount == 3)
        #expect(result.existingCount == 0)
        #expect(result.duplicateCount == 2)
        #expect(result.entries.map(\.term) == ["Azure", "kubernetes", "Windows Terminal"])
        #expect(result.entries.allSatisfy { $0.recognitionAliases.isEmpty })
        #expect(result.entries.allSatisfy { $0.isEnabled })
        let reloaded = try await VocabularyStore(fileURL: files.file).load()
        #expect(reloaded == result.entries)
    }

    @Test func duplicateOnlyImportIsIdempotentWithoutRewriting() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms(["Azure", "Kubernetes"], enabled: true)
        let bytes = try Data(contentsOf: files.file)
        let result = try await store.importTerms(["azure", "KUBERNETES"], enabled: true)
        #expect(result.addedCount == 0)
        #expect(result.existingCount == 2)
        #expect(result.duplicateCount == 0)
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func canonicallyEquivalentBatchTermsKeepTheFirstInputForm() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let result = try await VocabularyStore(fileURL: files.file).importTerms(
            [" e\u{301} ", "\u{E9}", "E\u{301}"], enabled: false
        )
        #expect(result.addedCount == 1)
        #expect(result.entries.map(\.term) == ["e\u{301}"])
        #expect(result.entries.first?.isEnabled == false)
    }

    @Test func importPreservesExistingDisabledEntriesAndAliases() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let existing = VocabularyEntry(
            term: "Kubernetes", recognitionAliases: ["cube", "cluster"], isEnabled: false
        )
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.upsert(existing)
        let bytes = try Data(contentsOf: files.file)
        let result = try await store.importTerms(["Azure"], enabled: true)
        #expect(result.entries.contains(existing))
        #expect(result.entries.contains(where: { $0.term == "Azure" && $0.isEnabled }))
        #expect(try Data(contentsOf: files.file) != bytes)
        let loaded = try await store.load()
        #expect(loaded.contains(existing))
    }

    @Test func invalidBatchTermAbortsWholeImportWithoutWriting() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
        await #expect(throws: (any Error).self) {
            try await store.importTerms(["Azure", "bad\nterm", "Kubernetes"], enabled: true)
        }
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
    }

    @Test func enabledLimitsRejectWritesButDisabledImportsCanExceedTheLimit() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms(["Azure"], enabled: true)
        let bytes = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(limit: 1, currentEnabledCount: 1, requestedEnabledCount: 1)) {
            try await store.importTerms(["Kubernetes"], enabled: true, maximumEnabledCount: 1)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        let disabled = try await store.importTerms(
            ["Kubernetes", "Windows Terminal"], enabled: false, maximumEnabledCount: 1
        )
        #expect(disabled.addedCount == 2)
        #expect(disabled.entries.filter(\.isEnabled).count == 1)
    }

    @Test func negativeEnabledLimitFailsExplicitly() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.invalidMaximumEnabledCount(-1)) {
            try await store.importTerms(["Azure"], enabled: true, maximumEnabledCount: -1)
        }
    }

    @Test func manualAddAndEnableRespectTheLimitAtomically() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let existing = VocabularyEntry(term: "Azure")
        _ = try await store.upsert(existing)
        var extra = VocabularyEntry(term: "Kubernetes")
        let original = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 1, currentEnabledCount: 1, requestedEnabledCount: 1
        )) {
            try await store.upsert(extra, maximumEnabledCount: 1)
        }
        #expect(try Data(contentsOf: files.file) == original)
        extra.isEnabled = false
        _ = try await store.upsert(extra, maximumEnabledCount: 1)
        let disabled = try Data(contentsOf: files.file)
        extra.isEnabled = true
        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 1, currentEnabledCount: 1, requestedEnabledCount: 1
        )) {
            try await store.upsert(extra, maximumEnabledCount: 1)
        }
        #expect(try Data(contentsOf: files.file) == disabled)
        #expect(try await store.load().count == 2)
    }

    @Test func existingOverLimitVocabularyCanBeEditedAndReducedWithoutDeletingTerms() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        var first = VocabularyEntry(term: "Azure")
        let second = VocabularyEntry(term: "Kubernetes")
        _ = try await store.upsert(first)
        _ = try await store.upsert(second)
        first.recognitionAliases = ["observed spelling"]
        #expect(try await store.upsert(first, maximumEnabledCount: 1).filter(\.isEnabled).count == 2)
        first.isEnabled = false
        let recovered = try await store.upsert(first, maximumEnabledCount: 1)
        #expect(recovered.count == 2)
        #expect(recovered.filter(\.isEnabled).count == 1)
        #expect(recovered.contains(first) && recovered.contains(second))
        await #expect(throws: PersistenceError.invalidMaximumEnabledCount(-1)) {
            try await store.upsert(first, maximumEnabledCount: -1)
        }
    }

    @Test(arguments: ["not json", "{}", "{\"version\":1,\"entries\":[{}]}"])
    func corruptImportDocumentsArePreserved(json: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data(json.utf8)
        try bytes.write(to: files.file)
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.corruptDocument) {
            try await store.previewImport(terms: ["Azure"], enabled: true)
        }
        await #expect(throws: PersistenceError.corruptDocument) {
            try await store.importTerms(["Azure"], enabled: true)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func unsupportedImportDocumentsArePreserved() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data("{\"version\":2,\"newShape\":true}".utf8)
        try bytes.write(to: files.file)
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.unsupportedVersion(2)) {
            try await store.previewImport(terms: ["Azure"], enabled: true)
        }
        await #expect(throws: PersistenceError.unsupportedVersion(2)) {
            try await store.importTerms(["Azure"], enabled: true)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func missingVocabularyIsEmptyWithoutCreatingAFile() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        #expect(try await VocabularyStore(fileURL: files.file).load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
    }

    @Test func canonicalSpellingAndEvidenceSurviveReopening() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let entries = [
            VocabularyEntry(term: "CrashLoopBackOff", recognitionAliases: ["crash loop back off"]),
            VocabularyEntry(term: "\u{5DE5}\u{7A0B}\u{5E08}\u{1F469}\u{200D}\u{1F4BB}", recognitionAliases: ["e\u{301}"])
        ]
        let store = VocabularyStore(fileURL: files.file)
        for entry in entries { _ = try await store.upsert(entry) }
        let loaded = try await VocabularyStore(fileURL: files.file).load()
        #expect(loaded == entries)
        try #require(loaded.count == 2)
        #expect(Array(loaded[1].recognitionAliases[0].utf8) == Array("e\u{301}".utf8))
        let persisted = try JSONDecoder().decode(
            TestEnvelope<VocabularyEntry>.self, from: Data(contentsOf: files.file)
        )
        #expect(persisted.version == 1)
        #expect(persisted.entries == entries)
    }

    @Test func upsertByIdentifierEditsOnlyThatEntry() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let retained = VocabularyEntry(term: "Azure")
        var edited = VocabularyEntry(term: "Kubernetes", recognitionAliases: ["cube"])
        _ = try await store.upsert(retained)
        _ = try await store.upsert(edited)
        edited.term = "K8s"
        edited.isEnabled = false
        edited.recognitionAliases = ["new evidence"]
        #expect(try await store.upsert(edited) == [retained, edited])
        #expect(try await VocabularyStore(fileURL: files.file).load() == [retained, edited])
    }

    @Test func disabledTermsAndAllAliasesStayOutOfRecognitionContext() {
        let enabled = VocabularyEntry(term: "Kubernetes", recognitionAliases: ["cube", "other private evidence"])
        let disabled = VocabularyEntry(term: "Disabled", recognitionAliases: ["disabled alias"], isEnabled: false)
        let other = VocabularyEntry(term: "Azure", recognitionAliases: ["a sure"])
        let context = VocabularyStore.contextualStrings(from: [enabled, disabled, other])
        #expect(context == ["Azure", "Kubernetes"])
        #expect(VocabularyStore.contextualStrings(from: [other, disabled, enabled]) == context)
        #expect(VocabularyStore.contextualStrings(from: [disabled]).isEmpty)
    }

    @Test func recognitionContextDoesNotSilentlyTruncate() {
        let entries = (0..<140).map { VocabularyEntry(term: String(format: "Term %03d", $0)) }
        let context = VocabularyStore.contextualStrings(from: entries.reversed())
        #expect(context == entries.map(\.term))
        #expect(context.count == 140)
    }

    @Test func duplicateCanonicalTermsAreExplicitConflictsEvenWhenDisabled() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let existing = VocabularyEntry(term: "Kubernetes", isEnabled: false)
        _ = try await store.upsert(existing)
        let bytes = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.duplicateCanonicalTerm(existingID: existing.id)) {
            try await store.upsert(VocabularyEntry(term: "kUBERNETES"))
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == [existing])
    }

    @Test func canonicallyEquivalentUnicodeTermsCannotCreateAmbiguity() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let first = VocabularyEntry(term: "e\u{301}")
        _ = try await store.upsert(first)
        await #expect(throws: PersistenceError.duplicateCanonicalTerm(existingID: first.id)) {
            try await store.upsert(VocabularyEntry(term: "\u{E9}"))
        }
        let loaded = try await store.load()
        #expect(Array(try #require(loaded.first).term.utf8) == Array(first.term.utf8))
    }

    @Test func sharedAliasesDoNotBecomeMappingsOrCanonicalConflicts() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let first = VocabularyEntry(term: "Alpha", recognitionAliases: ["shared", "Beta"])
        let second = VocabularyEntry(term: "Beta", recognitionAliases: ["shared"])
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.upsert(first)
        let loaded = try await store.upsert(second)
        #expect(loaded == [first, second])
        #expect(VocabularyStore.contextualStrings(from: loaded) == ["Alpha", "Beta"])
        let recovered = try #require(loaded.first)
        #expect(recovered.recognitionAliases == ["shared", "Beta"])
    }

    @Test func invalidTermsAliasesAndLengthsDoNotChangeTheDocument() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let valid = VocabularyEntry(term: "Keep")
        _ = try await store.upsert(valid)
        let bytes = try Data(contentsOf: files.file)
        let invalidText = [
            "", " ", "\u{200D}", " \u{200C} ", " leading", "trailing ", "two\nlines", "tab\tterm",
            "nul\u{0}", "override\u{202E}", "line\u{2028}separator",
            String(repeating: "x", count: 257)
        ]
        var entries = invalidText.map { VocabularyEntry(term: $0) }
        entries += invalidText.map { VocabularyEntry(term: "Term", recognitionAliases: [$0]) }
        entries.append(VocabularyEntry(term: "Term", recognitionAliases: Array(repeating: "alias", count: 65)))
        for entry in entries {
            await #expect(throws: PersistenceError.invalidVocabularyEntry(entry.id)) {
                try await store.upsert(entry)
            }
            #expect(try Data(contentsOf: files.file) == bytes)
        }
    }

    @Test func unicodeScalarBoundsCannotBeBypassedWithCombiningCharacters() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let entry = VocabularyEntry(term: "e" + String(repeating: "\u{301}", count: 256))
        await #expect(throws: PersistenceError.invalidVocabularyEntry(entry.id)) {
            try await VocabularyStore(fileURL: files.file).upsert(entry)
        }
    }

    @Test func deletionPersistsAndMissingIdentifiersAreHarmless() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let entry = VocabularyEntry(term: "Delete")
        let keep = VocabularyEntry(term: "Keep")
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.upsert(entry)
        _ = try await store.upsert(keep)
        #expect(try await store.delete(id: entry.id) == [keep])
        #expect(try await store.delete(id: UUID()) == [keep])
        #expect(try await VocabularyStore(fileURL: files.file).load() == [keep])
    }

    @Test(arguments: ["not json", "{}", "{\"version\":1,\"entries\":[{}]}"])
    func corruptDocumentsArePreserved(json: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data(json.utf8)
        try bytes.write(to: files.file)
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.corruptDocument) { try await store.load() }
        await #expect(throws: PersistenceError.corruptDocument) {
            try await store.upsert(VocabularyEntry(term: "Do not overwrite"))
        }
        await #expect(throws: PersistenceError.corruptDocument) { try await store.delete(id: UUID()) }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func unsupportedDocumentsArePreserved() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let bytes = Data("{\"version\":2,\"newShape\":true}".utf8)
        try bytes.write(to: files.file)
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.unsupportedVersion(2)) { try await store.load() }
        await #expect(throws: PersistenceError.unsupportedVersion(2)) {
            try await store.upsert(VocabularyEntry(term: "Do not overwrite"))
        }
        await #expect(throws: PersistenceError.unsupportedVersion(2)) { try await store.delete(id: UUID()) }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func duplicateIdentifiersAndCanonicalTermsInFilesAreRejected() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let first = VocabularyEntry(term: "Azure")
        let duplicate = VocabularyEntry(term: "azure")
        let store = VocabularyStore(fileURL: files.file)
        let repeatedID = try JSONEncoder().encode(TestEnvelope(entries: [first, first]))
        try repeatedID.write(to: files.file)
        await #expect(throws: PersistenceError.duplicateIdentifier(first.id)) { try await store.load() }
        #expect(try Data(contentsOf: files.file) == repeatedID)
        let repeatedTerm = try JSONEncoder().encode(TestEnvelope(entries: [first, duplicate]))
        try repeatedTerm.write(to: files.file)
        await #expect(throws: PersistenceError.duplicateCanonicalTerm(existingID: first.id)) {
            try await store.load()
        }
        #expect(try Data(contentsOf: files.file) == repeatedTerm)
    }

    @Test func invalidVocabularyOnDiskCannotBeOverwrittenByAnEdit() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let invalid = VocabularyEntry(term: "valid", recognitionAliases: ["bad\nalias"])
        let bytes = try JSONEncoder().encode(TestEnvelope(entries: [invalid]))
        try bytes.write(to: files.file)
        let store = VocabularyStore(fileURL: files.file)
        await #expect(throws: PersistenceError.invalidVocabularyEntry(invalid.id)) {
            try await store.upsert(VocabularyEntry(term: "valid", id: invalid.id))
        }
        #expect(try Data(contentsOf: files.file) == bytes)
    }

    @Test func independentlyChangedVocabularyIsReloadedBeforeEdits() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let firstStore = VocabularyStore(fileURL: files.file)
        let secondStore = VocabularyStore(fileURL: files.file)
        let first = VocabularyEntry(term: "Alpha")
        let second = VocabularyEntry(term: "Beta")
        var third = VocabularyEntry(term: "Gamma")
        _ = try await firstStore.upsert(first)
        _ = try await firstStore.load()
        _ = try await secondStore.upsert(second)
        #expect(try await firstStore.upsert(third) == [first, second, third])
        _ = try await secondStore.delete(id: first.id)
        third.isEnabled = false
        #expect(try await firstStore.upsert(third) == [second, third])
    }

    @Test func ioFailuresAndNonFileURLsAreNotEmptySuccess() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let directoryStore = VocabularyStore(fileURL: files.directory)
        await #expect(throws: (any Error).self) { try await directoryStore.load() }
        await #expect(throws: (any Error).self) {
            try await directoryStore.upsert(VocabularyEntry(term: "No write"))
        }
        let nonFile = VocabularyStore(fileURL: URL(string: "https://example.invalid/vocabulary.json")!)
        await #expect(throws: PersistenceError.notFileURL) { try await nonFile.load() }
        await #expect(throws: PersistenceError.notFileURL) {
            try await nonFile.upsert(VocabularyEntry(term: "No network"))
        }
    }
}
