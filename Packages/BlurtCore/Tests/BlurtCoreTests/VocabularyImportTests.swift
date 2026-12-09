import Foundation
import Testing
import BlurtCore

@Suite("Vocabulary bulk import")
struct VocabularyImportTests {
    @Test(arguments: VocabularyPack.builtIn)
    func eachPackContainsDistinctValidCanonicalTerms(pack: VocabularyPack) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let expectedCounts = ["kubernetes": 40, "azure": 30, "windows-apps": 25]
        let store = VocabularyStore(fileURL: files.file)

        #expect(pack.terms.count == expectedCounts[pack.id])
        #expect(!pack.sourceURLs.isEmpty)
        let preview = try await store.previewImport(terms: pack.terms, enabled: false)
        #expect(preview.additions == pack.terms)
        #expect(preview.existingCount == 0)
        #expect(preview.duplicateCount == 0)
        #expect(preview.enabledCountAfterImport == 0)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))

        let result = try await store.importTerms(pack.terms, enabled: false, maximumEnabledCount: 100)
        #expect(result.addedCount == pack.terms.count)
        #expect(Set(result.entries.map(\.term)) == Set(pack.terms))
        #expect(result.entries.allSatisfy { !$0.isEnabled && $0.recognitionAliases.isEmpty })
        #expect(try await VocabularyStore(fileURL: files.file).load() == result.entries)
    }

    @Test func combinedPacksAndManualTermsPreserveExistingEntriesOnReimport() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let existing = VocabularyEntry(
            term: "aZURE", recognitionAliases: ["observed azure phrase"], isEnabled: false
        )
        _ = try await store.upsert(existing)
        let terms = VocabularyPack.builtIn.flatMap(\.terms)
            + ["  Kubernetes  ", "AZURE", " Windows Terminal ", " Custom Service ", "custom service"]

        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview.additions.count == 95)
        #expect(preview.additions.last == "Custom Service")
        #expect(preview.existingCount == 1)
        #expect(preview.duplicateCount == 4)
        #expect(preview.enabledCountAfterImport == 95)

        let imported = try await store.importTerms(terms, enabled: true, maximumEnabledCount: 100)
        #expect(imported.addedCount == preview.additions.count)
        #expect(imported.existingCount == preview.existingCount)
        #expect(imported.duplicateCount == preview.duplicateCount)
        #expect(imported.entries.count == 96)
        #expect(imported.entries.filter(\.isEnabled).count == 95)
        #expect(imported.entries.first { $0.id == existing.id } == existing)
        #expect(imported.entries.filter { $0.id != existing.id }.allSatisfy {
            $0.isEnabled && $0.recognitionAliases.isEmpty
        })

        let bytes = try Data(contentsOf: files.file)
        let repeated = try await store.importTerms(terms, enabled: false, maximumEnabledCount: 100)
        #expect(repeated.addedCount == 0)
        #expect(repeated.existingCount == 96)
        #expect(repeated.duplicateCount == 4)
        #expect(repeated.entries == imported.entries)
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await VocabularyStore(fileURL: files.file).load() == imported.entries)
    }

    @Test func caseAndCanonicalUnicodeDuplicatesKeepStoredSpellingAndSignificantWhitespace() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let existing = VocabularyEntry(
            term: "Cafe\u{301}", recognitionAliases: ["observed cafe"], isEnabled: false
        )
        _ = try await store.upsert(existing)
        let terms = [
            " \tCAFE\u{301} ", "\u{A0}cafÉ\u{3000}", "Cafe", "cafe",
            "Café Ops", "CAFÉ OPS", "Café  Ops"
        ]

        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview.additions == ["Cafe", "Café Ops", "Café  Ops"])
        #expect(preview.existingCount == 1)
        #expect(preview.duplicateCount == 3)
        #expect(preview.enabledCountAfterImport == 3)
        let imported = try await store.importTerms(terms, enabled: true)
        #expect(imported.addedCount == 3)
        #expect(imported.existingCount == 1)
        #expect(imported.duplicateCount == 3)
        let preserved = try #require(imported.entries.first { $0.id == existing.id })
        #expect(preserved == existing)
        #expect(Array(preserved.term.utf8) == Array(existing.term.utf8))
        #expect(Set(imported.entries.map(\.term)) == Set(["Cafe\u{301}", "Cafe", "Café Ops", "Café  Ops"]))
    }

    @Test func emptyAndWhitespaceOnlyImportsDoNotCreateAStore() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let terms = ["", " ", "\t", "\r\n", "\u{A0}\u{3000}", "\u{2028}"]
        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview == VocabularyImportPreview(
            additions: [], existingCount: 0, duplicateCount: 0, enabledCountAfterImport: 0
        ))
        let result = try await store.importTerms(terms, enabled: true, maximumEnabledCount: 0)
        #expect(result.entries.isEmpty)
        #expect(result.addedCount == 0)
        #expect(result.existingCount == 0)
        #expect(result.duplicateCount == 0)
        #expect(!FileManager.default.fileExists(atPath: files.file.path))
    }

    @Test(arguments: [
        "bad\nterm", "bad\rterm", "bad\u{2028}term", "bad\tterm", "bad\u{0}term",
        "bad\u{202E}term", "\u{200C}", "\u{200D}", String(repeating: "x", count: 257),
        "e" + String(repeating: "\u{301}", count: 256)
    ])
    func invalidTermsAbortPreviewAndEntireImport(term: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let keep = VocabularyEntry(term: "Keep", recognitionAliases: ["observed"], isEnabled: false)
        let before = try await store.upsert(keep)
        let bytes = try Data(contentsOf: files.file)
        let terms = ["Valid new term", term, "Another valid term"]

        await #expect(throws: PersistenceError.invalidVocabularyImportTerm(term)) {
            try await store.previewImport(terms: terms, enabled: true)
        }
        await #expect(throws: PersistenceError.invalidVocabularyImportTerm(term)) {
            try await store.importTerms(terms, enabled: true, maximumEnabledCount: 100)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == before)
        #expect(try await VocabularyStore(fileURL: files.file).load() == before)
    }

    @Test func scalarBoundaryAndScriptJoiningCharactersArePreserved() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let terms = [
            String(repeating: "x", count: 256),
            "e" + String(repeating: "\u{301}", count: 255),
            "工程师👩\u{200D}💻",
            "a\u{200C}b"
        ]
        let store = VocabularyStore(fileURL: files.file)
        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview.additions.map { Array($0.utf8) } == terms.map { Array($0.utf8) })
        let result = try await store.importTerms(terms, enabled: true)
        #expect(result.addedCount == terms.count)
        #expect(Set(result.entries.map { Array($0.term.utf8) }) == Set(terms.map { Array($0.utf8) }))
        #expect(try await VocabularyStore(fileURL: files.file).load() == result.entries)
    }

    @Test func exactlyOneHundredEnabledTermsAreAcceptedWithoutTruncation() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms((0..<99).map { "Term \($0)" }, enabled: true)
        let preview = try await store.previewImport(terms: ["Last term", "last TERM"], enabled: true)
        #expect(preview.enabledCountAfterImport == 100)
        #expect(preview.duplicateCount == 1)

        let result = try await store.importTerms(
            ["Last term", "last TERM"], enabled: true, maximumEnabledCount: 100
        )
        #expect(result.addedCount == 1)
        #expect(result.entries.count == 100)
        #expect(VocabularyStore.contextualStrings(from: result.entries).count == 100)
        #expect(try await VocabularyStore(fileURL: files.file).load() == result.entries)
    }

    @Test func oneHundredAndOneEnabledTermsRejectTheWholeBatch() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let before = try await store.importTerms((0..<99).map { "Term \($0)" }, enabled: true).entries
        let bytes = try Data(contentsOf: files.file)
        let terms = ["Term 0", "New term one", "New term two", "NEW TERM ONE"]
        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview.enabledCountAfterImport == 101)
        #expect(preview.existingCount == 1)
        #expect(preview.duplicateCount == 1)

        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 100, currentEnabledCount: 99, requestedEnabledCount: 2
        )) {
            try await store.importTerms(terms, enabled: true, maximumEnabledCount: 100)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == before)
    }

    @Test func disabledMatchesDoNotUseCapacityOrBecomeEnabled() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms((0..<100).map { "Term \($0)" }, enabled: true)
        let disabled = VocabularyEntry(
            term: "Kubernetes", recognitionAliases: ["observed cluster"], isEnabled: false
        )
        let before = try await store.upsert(disabled)
        let bytes = try Data(contentsOf: files.file)
        let matched = try await store.importTerms(
            ["kubernetes", "KUBERNETES"], enabled: true, maximumEnabledCount: 100
        )
        #expect(matched.addedCount == 0)
        #expect(matched.existingCount == 1)
        #expect(matched.duplicateCount == 1)
        #expect(matched.entries == before)
        #expect(try Data(contentsOf: files.file) == bytes)

        let savedDisabled = try await store.importTerms(
            ["Kubernetes", "Azure", "Windows Terminal"], enabled: false, maximumEnabledCount: 100
        )
        #expect(savedDisabled.addedCount == 2)
        #expect(savedDisabled.entries.count == 103)
        #expect(savedDisabled.entries.filter(\.isEnabled).count == 100)
        #expect(savedDisabled.entries.first { $0.id == disabled.id } == disabled)
        #expect(savedDisabled.entries.filter { ["Azure", "Windows Terminal"].contains($0.term) }
            .allSatisfy { !$0.isEnabled })
    }

    @Test func unlimitedImportsRemainValidAboveTheHintedModelLimit() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let terms = (0..<101).map { "Term \($0)" }
        let result = try await store.importTerms(terms, enabled: true)
        #expect(result.entries.count == 101)
        #expect(VocabularyStore.contextualStrings(from: result.entries).count == 101)
        #expect(try await VocabularyStore(fileURL: files.file).load() == result.entries)

        let bytes = try Data(contentsOf: files.file)
        let noOp = try await store.importTerms(terms, enabled: true, maximumEnabledCount: 100)
        #expect(noOp.addedCount == 0)
        #expect(noOp.entries == result.entries)
        #expect(try Data(contentsOf: files.file) == bytes)
        let disabled = try await store.importTerms(
            ["Saved for later"], enabled: false, maximumEnabledCount: 100
        )
        #expect(disabled.addedCount == 1)
        #expect(disabled.entries.count == 102)
        #expect(disabled.entries.filter(\.isEnabled).count == 101)
        let afterDisabled = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 100, currentEnabledCount: 101, requestedEnabledCount: 1
        )) {
            try await store.importTerms(["Another enabled term"], enabled: true, maximumEnabledCount: 100)
        }
        #expect(try Data(contentsOf: files.file) == afterDisabled)
    }

    @Test func zeroAndNegativeLimitsPreserveTheStore() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let before = try await store.importTerms(["Keep"], enabled: false).entries
        let bytes = try Data(contentsOf: files.file)
        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 0, currentEnabledCount: 0, requestedEnabledCount: 1
        )) {
            try await store.importTerms(["New"], enabled: true, maximumEnabledCount: 0)
        }
        for enabled in [true, false] {
            await #expect(throws: PersistenceError.invalidMaximumEnabledCount(-1)) {
                try await store.importTerms(["New"], enabled: enabled, maximumEnabledCount: -1)
            }
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == before)
        let disabled = try await store.importTerms(["New"], enabled: false, maximumEnabledCount: 0)
        #expect(disabled.entries.count == 2)
        #expect(disabled.entries.allSatisfy { !$0.isEnabled })
    }

    @Test func stalePreviewCannotOverwriteEntriesAddedOrDeletedByAnotherStore() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let otherStore = VocabularyStore(fileURL: files.file)
        let deleted = VocabularyEntry(term: "Azure")
        _ = try await store.upsert(deleted)
        let terms = ["Azure", "Kubernetes"]
        let preview = try await store.previewImport(terms: terms, enabled: true)
        #expect(preview.additions == ["Kubernetes"])
        #expect(preview.existingCount == 1)

        _ = try await otherStore.delete(id: deleted.id)
        let addedElsewhere = VocabularyEntry(
            term: "kUBERNETES", recognitionAliases: ["observed elsewhere"], isEnabled: false
        )
        _ = try await otherStore.upsert(addedElsewhere)
        let imported = try await store.importTerms(terms, enabled: true, maximumEnabledCount: 100)
        #expect(imported.addedCount == 1)
        #expect(imported.existingCount == 1)
        #expect(imported.entries.contains(addedElsewhere))
        let newAzure = try #require(imported.entries.first { $0.term == "Azure" })
        #expect(newAzure.id != deleted.id)
        #expect(newAzure.isEnabled)
        #expect(try await otherStore.load() == imported.entries)
    }

    @Test func stalePreviewCannotBypassTheCurrentEnabledLimit() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let otherStore = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms((0..<99).map { "Term \($0)" }, enabled: true)
        let preview = try await store.previewImport(terms: ["Previewed term"], enabled: true)
        #expect(preview.enabledCountAfterImport == 100)
        let current = try await otherStore.importTerms(["Added elsewhere"], enabled: true).entries
        let bytes = try Data(contentsOf: files.file)

        await #expect(throws: PersistenceError.enabledVocabularyLimitExceeded(
            limit: 100, currentEnabledCount: 100, requestedEnabledCount: 1
        )) {
            try await store.importTerms(["Previewed term"], enabled: true, maximumEnabledCount: 100)
        }
        #expect(try Data(contentsOf: files.file) == bytes)
        #expect(try await store.load() == current)
    }

    @Test func stalePreviewDoesNotPreventImportAfterCapacityIsFreed() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let otherStore = VocabularyStore(fileURL: files.file)
        let initial = try await store.importTerms((0..<100).map { "Term \($0)" }, enabled: true).entries
        let preview = try await store.previewImport(terms: ["Previewed term"], enabled: true)
        #expect(preview.enabledCountAfterImport == 101)
        let deleted = try #require(initial.first)
        _ = try await otherStore.delete(id: deleted.id)

        let imported = try await store.importTerms(["Previewed term"], enabled: true, maximumEnabledCount: 100)
        #expect(imported.addedCount == 1)
        #expect(imported.entries.count == 100)
        #expect(!imported.entries.contains { $0.id == deleted.id })
        #expect(imported.entries.contains { $0.term == "Previewed term" })
    }

    @Test func concurrentImportsShareOneAtomicEnabledBudget() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        _ = try await store.importTerms((0..<99).map { "Term \($0)" }, enabled: true)
        let successes = await withTaskGroup(of: Bool.self) { group in
            for term in ["First contender", "Second contender"] {
                group.addTask {
                    let concurrentStore = VocabularyStore(fileURL: files.file)
                    do {
                        _ = try await concurrentStore.importTerms(
                            [term], enabled: true, maximumEnabledCount: 100
                        )
                        return true
                    } catch {
                        #expect(error as? PersistenceError == .enabledVocabularyLimitExceeded(
                            limit: 100, currentEnabledCount: 100, requestedEnabledCount: 1
                        ))
                        return false
                    }
                }
            }
            var count = 0
            for await succeeded in group where succeeded { count += 1 }
            return count
        }
        #expect(successes == 1)
        let persisted = try await store.load()
        #expect(persisted.count == 100)
        #expect(persisted.filter(\.isEnabled).count == 100)
    }

    @Test func invalidStoredEntriesAbortPreviewAndImportWithoutRewriting() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = VocabularyStore(fileURL: files.file)
        let first = VocabularyEntry(term: "Azure")
        let invalid = VocabularyEntry(term: "Invalid", recognitionAliases: ["bad\nobservation"])
        let cases: [([VocabularyEntry], PersistenceError)] = [
            ([first, VocabularyEntry(term: "Different", id: first.id)], .duplicateIdentifier(first.id)),
            ([first, VocabularyEntry(term: "azure", isEnabled: false)],
             .duplicateCanonicalTerm(existingID: first.id)),
            ([first, invalid], .invalidVocabularyEntry(invalid.id))
        ]
        for (entries, expectedError) in cases {
            let bytes = try JSONEncoder().encode(TestEnvelope(entries: entries))
            try bytes.write(to: files.file)
            await #expect(throws: expectedError) {
                try await store.previewImport(terms: ["New"], enabled: true)
            }
            await #expect(throws: expectedError) {
                try await store.importTerms(["New"], enabled: true)
            }
            #expect(try Data(contentsOf: files.file) == bytes)
        }
    }
}
