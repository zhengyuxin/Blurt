import AppKit
import BlurtCore
import Foundation

enum BlurtRuntimeProfile {
#if BLURT_LOCAL_INSERT
    static let supportsInsertion = true
#else
    static let supportsInsertion = false
#endif

/// Record + Transcribe is still in development and only appears in builds that opt in.
#if BLURT_MEETING_TRANSCRIPTION
    static let supportsMeetingTranscription = true
#else
    static let supportsMeetingTranscription = false
#endif

#if DEBUG && BLURT_LOCAL_INSERT
    static let name = "Blurt Local Debug"
#elseif DEBUG
    static let name = "Blurt Debug"
#else
    static let name = "Blurt"
#endif

    static func dataDirectory() throws -> URL {
        let files = FileManager.default
        let local = try files.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("Blurt", isDirectory: true)
        guard supportsInsertion else { return local }
        let container = files.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/sea5star.Blurt/Data/Library/Application Support/Blurt")
        return try LocalDataLocation.resolve(
            container: container, local: local,
            exists: { files.fileExists(atPath: $0.path) },
            hasData: { directory in
                ["history.json", "vocabulary.json", "Models"].contains {
                    files.fileExists(atPath: directory.appendingPathComponent($0).path)
                }
            }
        )
    }

    static func anotherInstanceIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "sea5star.Blurt")
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
    }
}
