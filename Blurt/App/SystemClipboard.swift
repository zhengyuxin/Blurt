import AppKit
import BlurtCore

enum SystemClipboard {
    static func export(_ text: String) throws -> Int {
        try export(text, to: .general)
    }

    static func export(_ text: String, to pasteboard: NSPasteboard) throws -> Int {
        let version = pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string),
              stillOwns(version, text: text, in: pasteboard) else {
            throw TranscriptReviewError.clipboardUnavailable
        }
        return version
    }

    static func stillOwns(
        _ version: Int, text: String, in pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard pasteboard.changeCount == version,
              let actual = pasteboard.string(forType: .string),
              actual.utf8.elementsEqual(text.utf8) else { return false }
        return pasteboard.changeCount == version
    }
}
