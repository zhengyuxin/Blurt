import CoreGraphics
import Foundation
import Testing
@testable import BlurtCore

@Suite("Window geometry metadata")
struct WindowGeometryReaderTests {
    @Test func onlyGeometryIsProjectedFromTheWindowDescription() throws {
        var info = description()
        info[kCGWindowName as String] = "Do not use this title"
        info[kCGWindowOwnerName as String] = "Do not use this application name"
        let window = try #require(WindowGeometryReader.decode(info, mainDisplayTop: 1080))
        #expect(window == DictationWindowGeometry(
            id: 42, frame: CGRect(x: 100, y: 480, width: 800, height: 500), layer: 0, alpha: 1
        ))
    }

    @Test func malformedOrMissingGeometryDoesNotBecomeAWindow() {
        for key in [kCGWindowNumber, kCGWindowLayer, kCGWindowAlpha, kCGWindowBounds] {
            var info = description()
            info.removeValue(forKey: key as String)
            #expect(WindowGeometryReader.decode(info, mainDisplayTop: 1080) == nil)
        }
        let invalidIdentifiers: [Any] = [true, -1, 1.5, "42"]
        for invalidID in invalidIdentifiers {
            var info = description()
            info[kCGWindowNumber as String] = invalidID
            #expect(WindowGeometryReader.decode(info, mainDisplayTop: 1080) == nil)
        }
        var info = description()
        info[kCGWindowBounds as String] = CGRect.zero.dictionaryRepresentation
        #expect(WindowGeometryReader.decode(info, mainDisplayTop: 1080) == nil)
    }

    private func description() -> [String: Any] {
        [
            kCGWindowNumber as String: 42,
            kCGWindowLayer as String: 0,
            kCGWindowAlpha as String: 1.0,
            kCGWindowBounds as String: CGRect(x: 100, y: 100, width: 800, height: 500).dictionaryRepresentation
        ]
    }
}
