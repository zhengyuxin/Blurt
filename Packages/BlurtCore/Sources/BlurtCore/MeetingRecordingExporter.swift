import Foundation
import OSLog

public enum MeetingRecordingExporter {
    public static func copy(from source: URL, to destination: URL) throws {
        guard source.isFileURL, destination.isFileURL,
              source.resolvingSymlinksInPath().standardizedFileURL.path
                != destination.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".Blurt-audio-export-\(UUID()).m4a")
        let manager = FileManager.default
        defer {
            if manager.fileExists(atPath: temporary.path) {
                do { try manager.removeItem(at: temporary) }
                catch {
                    Logger(subsystem: "sea5star.Blurt", category: "Meeting")
                        .error("Remove temporary audio export: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        try manager.copyItem(at: source, to: temporary)
        if manager.fileExists(atPath: destination.path) {
            let values = try destination.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw CocoaError(.fileWriteInvalidFileName) }
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
    }
}
