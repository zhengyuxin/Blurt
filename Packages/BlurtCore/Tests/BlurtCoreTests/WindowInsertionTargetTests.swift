import CoreGraphics
import AppKit
import Foundation
import Testing
@testable import BlurtCore

@Suite("Window-level insertion target")
struct WindowInsertionTargetTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLURT_READONLY_WINDOW_PROBE"] == "1"))
    @MainActor
    func liveSublimeWindowMetadataDoesNotRequireAXCaretAccess() throws {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.sublimetext.4")
        #expect(applications.count == 1)
        let application = try #require(applications.first)
        let window = try WindowInsertionTarget.read(processID: application.processIdentifier)
        #expect(window > 0)
    }

    @Test func oneVisibleOrdinaryWindowCanBindWithoutCaretMetadata() throws {
        let result = try WindowInsertionTarget.select(processID: 77, windows: [
            window(id: 1, pid: 12), window(id: 2, pid: 77),
            window(id: 3, pid: 77, layer: 3), window(id: 4, pid: 77, opacity: 0)
        ])
        #expect(result == 2)
    }

    @Test func frontToBackOrderChoosesAWindowAndChangingItCannotRetainTheOldIdentity() throws {
        let first = window(id: 1, pid: 77)
        let second = window(id: 2, pid: 77)
        #expect(try WindowInsertionTarget.select(processID: 77, windows: [first, second]) == 1)
        #expect(try WindowInsertionTarget.select(processID: 77, windows: [second, first]) == 2)
    }

    @Test func missingOrWrongProcessWindowsCannotBecomeATarget() {
        #expect(throws: WindowInsertionTargetError.noWindow) {
            try WindowInsertionTarget.select(processID: 77, windows: [window(id: 1, pid: 88)])
        }
    }

    @Test func malformedMetadataDoesNotBecomeAWindow() {
        #expect(throws: WindowInsertionTargetError.invalidMetadata) {
            try WindowInsertionTarget.select(processID: 77, windows: [
                window(id: 0, pid: 77)
            ])
        }
        #expect(throws: WindowInsertionTargetError.invalidMetadata) {
            try WindowInsertionTarget.select(processID: 77, windows: [
                window(id: 1, pid: 77, opacity: .nan)
            ])
        }
    }

    @Test func decoderUsesOnlyNumericWindowMetadata() throws {
        var info: [String: Any] = [
            kCGWindowOwnerPID as String: 77,
            kCGWindowNumber as String: 42,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRect(x: 10, y: 20, width: 800, height: 600).dictionaryRepresentation,
            kCGWindowName as String: "This title must not be used",
            kCGWindowOwnerName as String: "This name must not be used"
        ]
        let parsed = try WindowInsertionTarget.decode(info)
        #expect(parsed.windowID == 42)
        #expect(parsed.processID == 77)
        let invalidIDs: [Any] = [true, -1, 2.5, "42"]
        for invalid in invalidIDs {
            info[kCGWindowNumber as String] = invalid
            #expect(throws: WindowInsertionTargetError.invalidMetadata) {
                try WindowInsertionTarget.decode(info)
            }
        }
    }

    private func window(
        id: UInt32, pid: Int32, layer: Int = 0, opacity: Double = 1
    ) -> InsertionWindow {
        .init(
            windowID: id, processID: pid, layer: layer, opacity: opacity,
            bounds: CGRect(x: 10, y: 20, width: 800, height: 600)
        )
    }
}
