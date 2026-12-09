import Foundation
import Testing
@testable import BlurtCore

@Suite("Vocabulary pack interchange")
struct VocabularyPackCodecTests {
    static let example = Data(#"""
    {
      "format":"blurt.vocabulary-pack","schemaVersion":1,
      "pack":{"id":"919AF06F-A8AB-4934-B6DB-D4B85C1DFA80","name":"Cloud Native","revision":1},
      "entries":[{"id":"kubernetes","term":"Kubernetes","recognitionAliases":["库伯内特斯"]},
                 {"id":"kubectl","term":"kubectl"}]
    }
    """#.utf8)

    @Test func completePackRoundTripsWithoutLocalState() throws {
        let document = try VocabularyPackCodec.decodeJSON(Self.example)
        #expect(document.pack.name == "Cloud Native")
        #expect(document.entries[1].recognitionAliases.isEmpty)
        let encoded = try VocabularyPackCodec.encodeJSON(document)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(text.contains("919af06f-a8ab-4934-b6db-d4b85c1dfa80"))
        #expect(!text.contains("isEnabled") && !text.contains("installationOrder"))
        #expect(text.hasSuffix("\n"))
        #expect(try VocabularyPackCodec.decodeJSON(encoded) == document)
    }

    @Test(arguments: [
        (#""term":"Kubernetes""#, #""term":"Kubernetes","term":"Overwrite""#),
        (#""term":"Kubernetes""#, #""term":"Kubernetes","\u0074erm":"Overwrite""#),
        (#""revision":1"#, #""revision":1,"enabled":true"#),
        (#""schemaVersion":1"#, #""schemaVersion":2"#),
        (#""revision":1"#, #""revision":0"#),
        (#""revision":1"#, #""revision":1.5"#),
        (#""term":"Kubernetes""#, #""term":" bad ""#),
        (#""term":"kubectl""#, #""term":"KUBERNETES""#),
        (#""id":"kubectl""#, #""id":"kubernetes""#),
        (#""id":"kubectl""#, #""id":"../invalid""#),
        (#""term":"kubectl""#, #""term":"bad\nterm""#),
        (#""term":"kubectl""#, #""term":null"#)
    ])
    func rejectsAmbiguousOrInvalidDocuments(original: String, replacement: String) {
        let data = Data(String(decoding: Self.example, as: UTF8.self)
            .replacingOccurrences(of: original, with: replacement).utf8)
        #expect(throws: (any Error).self) { try VocabularyPackCodec.decodeJSON(data) }
    }

    @Test func textListsPreserveLiteralTermsAndReportDuplicatesAndInvalidLines() throws {
        let data = Data([0xef, 0xbb, 0xbf]) + Data(" Kubernetes \r\nKUBERNETES\r\n\r\nC#\r\n#include\r\na,b\r\n".utf8)
        let first = try VocabularyPackCodec.decodeText(data, name: "Shared words")
        let second = try VocabularyPackCodec.decodeText(data, name: "Shared words")
        #expect(first.document.entries.map(\.term) == ["Kubernetes", "C#", "#include", "a,b"])
        #expect(first.duplicateCount == 1)
        #expect(first.document.pack.id != second.document.pack.id)
        #expect(first.document.entries.allSatisfy { $0.recognitionAliases.isEmpty })
        #expect(try VocabularyPackCodec.encodeText(first.document) == Data("Kubernetes\nC#\n#include\na,b\n".utf8))
        #expect(throws: VocabularyPackError.self) {
            try VocabularyPackCodec.decodeText(Data("Valid\nbad\tterm\n".utf8), name: "Words")
        }
        #expect(throws: VocabularyPackError.self) {
            try VocabularyPackCodec.decodeJSON(Data([0xff, 0xfe, 0x01]))
        }
        #expect(throws: VocabularyPackError.tooLarge) {
            try VocabularyPackCodec.decodeJSON(Data(repeating: 32, count: VocabularyPackCodec.maximumBytes + 1))
        }
    }

    @Test func boundedFileReaderUsesDeclaredFormatsAndRejectsDirectories() throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        try Self.example.write(to: files.file)
        let loaded = try VocabularyPackCodec.read(files.file)
        #expect(!loaded.isTextList && loaded.document.pack.name == "Cloud Native")
        let directory = files.file.deletingLastPathComponent().appendingPathComponent("not-a-file.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        #expect(throws: VocabularyPackError.self) { try VocabularyPackCodec.read(directory) }
        try Data("{malformed".utf8).write(to: files.file)
        #expect(throws: VocabularyPackError.self) { try VocabularyPackCodec.read(files.file) }
    }

    @Test func programmaticExportsEnforceLimitsAndCanonicalUniqueness() throws {
        var document = try VocabularyPackCodec.decodeJSON(Self.example)
        document.entries[0].recognitionAliases = Array(repeating: "alias", count: 65)
        #expect(throws: VocabularyPackError.self) { try VocabularyPackCodec.encodeJSON(document) }
        document.entries[0].recognitionAliases = []
        document.entries = [
            .init(id: "composed", term: "Café"),
            .init(id: "decomposed", term: "CAFE\u{301}")
        ]
        #expect(throws: VocabularyPackError.self) { try VocabularyPackCodec.encodeJSON(document) }
        document.entries = (0...VocabularyPackCodec.maximumEntries).map { .init(id: "id-\($0)", term: "Term \($0)") }
        #expect(throws: VocabularyPackError.tooLarge) { try VocabularyPackCodec.encodeJSON(document) }
    }

    @Test func starterPublishingIdentitiesAreStableAndEmptyRevisionIsPortable() throws {
        for pack in VocabularyPack.builtIn {
            let first = try pack.portableFile()
            let second = try pack.portableFile()
            #expect(first == second)
            #expect(try VocabularyPackCodec.decodeJSON(VocabularyPackCodec.encodeJSON(first)) == first)
        }
        var document = try VocabularyPackCodec.decodeJSON(Self.example)
        document.entries = []
        document.pack.revision = 2
        #expect(try VocabularyPackCodec.decodeJSON(VocabularyPackCodec.encodeJSON(document)) == document)
    }
}
