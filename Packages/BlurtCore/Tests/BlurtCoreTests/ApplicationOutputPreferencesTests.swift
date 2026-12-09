import Foundation
import Testing
@testable import BlurtCore

@Suite("Application output preferences")
struct ApplicationOutputPreferencesTests {
    @Test func choicesRoundTripIndependentlyAndUnknownAppsUseFallback() throws {
        let editor = try #require(DictationApplication(bundleIdentifier: "org.example.Editor", applicationName: "Editor"))
        let chat = try #require(DictationApplication(bundleIdentifier: "org.example.Chat", applicationName: "Chat"))
        var choices: [ApplicationOutputPreference] = []
        for variant in DictationResultVariant.allCases {
            choices = try ApplicationOutputPreferences.applying(.init(application: editor, variant: variant), to: choices)
            choices = try ApplicationOutputPreferences.applying(.init(application: chat, variant: .english), to: choices)
            choices = try ApplicationOutputPreferences.decode(ApplicationOutputPreferences.encode(choices))
            #expect(choices.count == 2)
            #expect(ApplicationOutputPreferences.selection(for: editor, in: choices, fallback: .chinese) == variant)
            #expect(ApplicationOutputPreferences.selection(for: chat, in: choices, fallback: .chinese) == .english)
            #expect(ApplicationOutputPreferences.selection(for: nil, in: choices, fallback: .chinese) == .chinese)
        }
        let renamed = try #require(DictationApplication(bundleIdentifier: editor.bundleIdentifier, applicationName: "Renamed"))
        #expect(ApplicationOutputPreferences.selection(for: renamed, in: choices, fallback: .chinese) == .english)
        choices.removeAll { $0.id == editor.bundleIdentifier }
        #expect(ApplicationOutputPreferences.selection(for: editor, in: choices, fallback: .chinese) == .chinese)
        #expect(try ApplicationOutputPreferences.decode(nil).isEmpty)
    }

    @Test func copyOnlyAppsCanRememberChoicesWithoutGrantingInsertion() throws {
        let terminal = try #require(DictationApplication(bundleIdentifier: "com.apple.Terminal", applicationName: "Terminal"))
        let saved = try ApplicationOutputPreferences.applying(.init(application: terminal, variant: .original), to: [])
        #expect(saved.first?.variant == .original)
        #expect(InsertionApplicationPolicy.access(bundleIdentifier: terminal.bundleIdentifier, mode: .defaultRule) == .copyOnly)
        #expect(DictationApplication(bundleIdentifier: "sea5star.Blurt", applicationName: "Blurt") == nil)
        #expect(DictationApplication(bundleIdentifier: "com.apple.SecurityAgent", applicationName: "Authentication") == nil)
        #expect(DictationApplication(bundleIdentifier: "bad\nid", applicationName: "Invalid") == nil)
    }

    @Test func corruptUnknownDuplicateAndOversizedStorageAreRejected() throws {
        let app = try #require(DictationApplication(bundleIdentifier: "org.example.Editor", applicationName: "Editor"))
        let preference = ApplicationOutputPreference(application: app, variant: .chinese)
        let valid = try ApplicationOutputPreferences.encode([preference])
        let json = String(decoding: valid, as: UTF8.self)
        for invalid in [
            Data("invalid".utf8),
            Data(json.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8),
            Data(json.replacingOccurrences(of: "\"chinese\"", with: "\"unknown\"").utf8),
            Data(json.replacingOccurrences(of: "org.example.Editor", with: "sea5star.Blurt").utf8),
            Data(repeating: 32, count: 131_073)
        ] {
            #expect(throws: (any Error).self) { try ApplicationOutputPreferences.decode(invalid) }
        }
        #expect(throws: (any Error).self) { try ApplicationOutputPreferences.encode([preference, preference]) }
    }
}
