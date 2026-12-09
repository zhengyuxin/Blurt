import CoreGraphics
import Foundation
import Testing
@testable import BlurtCore

@Suite("Pointer-window dictation placement")
struct DictationWindowPlacementTests {
    private let primary = DictationScreenGeometry(
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 24, width: 1920, height: 1030)
    )
    private let size = CGSize(width: 640, height: 560)

    @Test func centersOnTheFrontmostOrdinaryWindowUnderThePointer() throws {
        let windows = [
            window(1, CGRect(x: 1200, y: 200, width: 600, height: 700)),
            window(2, CGRect(x: 200, y: 200, width: 1000, height: 700)),
            window(3, CGRect(x: 0, y: 24, width: 1920, height: 1030))
        ]
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 400, y: 400), screens: [primary], windows: windows, panelSize: size
        ))
        #expect(result.anchor == .pointerWindow)
        #expect(result.frame == CGRect(x: 380, y: 270, width: 640, height: 560))
    }

    @Test func ignoresItsOwnPanelTransparentWindowsAndOtherLayers() throws {
        let covering = CGRect(x: 250, y: 200, width: 900, height: 750)
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 500, y: 500), screens: [primary],
            windows: [
                window(1, covering),
                DictationWindowGeometry(id: 2, frame: covering, layer: 3, alpha: 1),
                DictationWindowGeometry(id: 3, frame: covering, layer: 0, alpha: 0),
                window(4, CGRect(x: 200, y: 200, width: 1000, height: 700))
            ],
            panelSize: size, excludedWindowIDs: [1]
        ))
        #expect(result.frame == CGRect(x: 380, y: 270, width: 640, height: 560))
    }

    @Test func everyPresentationFollowsTheNewPointerEvenWithAnExistingPanel() throws {
        let left = DictationScreenGeometry(
            frame: CGRect(x: -1600, y: 0, width: 1600, height: 900),
            visibleFrame: CGRect(x: -1600, y: 0, width: 1600, height: 874)
        )
        let first = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 400, y: 400), screens: [primary, left],
            windows: [window(1, CGRect(x: 200, y: 200, width: 1000, height: 700))],
            panelSize: size
        ))
        let next = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: -1000, y: 300), screens: [primary, left],
            windows: [window(2, CGRect(x: -1500, y: 100, width: 1200, height: 700))],
            panelSize: size, previousFrame: first.frame
        ))
        #expect(next.anchor == .pointerWindow)
        #expect(next.frame == CGRect(x: -1220, y: 170, width: 640, height: 560))
    }

    @Test func missingWindowMetadataFallsBackToThePointerDisplay() throws {
        let upper = DictationScreenGeometry(
            frame: CGRect(x: 0, y: 1080, width: 1280, height: 900),
            visibleFrame: CGRect(x: 0, y: 1080, width: 1280, height: 874)
        )
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 500, y: 1500), screens: [primary, upper], windows: [], panelSize: size
        ))
        #expect(result.anchor == .pointerScreen)
        #expect(upper.visibleFrame.contains(result.frame))
        #expect(result.frame.midX == upper.visibleFrame.midX)
        #expect(result.frame.midY == upper.visibleFrame.midY)
    }

    @Test func oversizedPanelsAndTinyTargetWindowsStayInsideTheDisplay() throws {
        let screen = DictationScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 640, height: 360),
            visibleFrame: CGRect(x: 0, y: 20, width: 640, height: 320)
        )
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 620, y: 300), screens: [screen],
            windows: [window(1, CGRect(x: 600, y: 280, width: 30, height: 30))],
            panelSize: CGSize(width: 1200, height: 900)
        ))
        #expect(screen.visibleFrame.contains(result.frame))
        #expect(result.frame.width == 608)
        #expect(result.frame.height == 288)
    }

    @Test func aWindowSpanningDisplaysUsesThePortionOnThePointerDisplay() throws {
        let left = DictationScreenGeometry(
            frame: CGRect(x: -1600, y: 0, width: 1600, height: 900),
            visibleFrame: CGRect(x: -1600, y: 0, width: 1600, height: 874)
        )
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: -200, y: 500), screens: [primary, left],
            windows: [window(1, CGRect(x: -600, y: 200, width: 1500, height: 650))],
            panelSize: size
        ))
        #expect(result.anchor == .pointerWindow)
        #expect(left.visibleFrame.contains(result.frame))
    }

    @Test func retainingPositionDoesNotFollowThePointerToAnotherWindow() throws {
        let previous = CGRect(x: 40, y: 80, width: 640, height: 560)
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 1400, y: 700), screens: [primary],
            windows: [window(2, CGRect(x: 1200, y: 200, width: 600, height: 700))],
            panelSize: size, previousFrame: previous, preference: .lastPosition
        ))
        #expect(result.anchor == .lastPosition)
        #expect(result.frame == previous)
    }

    @Test func offscreenRetainedPositionIsRecoveredWithoutInventingADisplay() throws {
        let result = try #require(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: 400, y: 400), screens: [primary], windows: [],
            panelSize: size, previousFrame: CGRect(x: -3000, y: 800, width: 640, height: 560),
            preference: .lastPosition
        ))
        #expect(primary.visibleFrame.contains(result.frame))
        #expect(DictationWindowPlacement.resolve(
            pointer: .zero, screens: [], windows: [], panelSize: size
        ) == nil)
    }

    @Test func quartzCoordinatesConvertCorrectlyAboveAndLeftOfTheMainDisplay() {
        #expect(DictationWindowPlacement.appKitFrame(
            quartzFrame: CGRect(x: 100, y: 100, width: 800, height: 500), mainDisplayTop: 1080
        ) == CGRect(x: 100, y: 480, width: 800, height: 500))
        #expect(DictationWindowPlacement.appKitFrame(
            quartzFrame: CGRect(x: -1400, y: -1000, width: 800, height: 600), mainDisplayTop: 1080
        ) == CGRect(x: -1400, y: 1480, width: 800, height: 600))
    }

    @Test func invalidGeometryCannotBecomeAPlacement() {
        #expect(DictationWindowPlacement.resolve(
            pointer: CGPoint(x: CGFloat.nan, y: 0), screens: [primary], windows: [], panelSize: size
        ) == nil)
        #expect(DictationWindowPlacement.resolve(
            pointer: .zero, screens: [primary], windows: [],
            panelSize: CGSize(width: -1, height: 400)
        ) == nil)
        #expect(DictationWindowPlacement.appKitFrame(
            quartzFrame: .infinite, mainDisplayTop: 1080
        ) == nil)
    }

    private func window(_ id: UInt32, _ frame: CGRect) -> DictationWindowGeometry {
        DictationWindowGeometry(id: id, frame: frame, layer: 0, alpha: 1)
    }
}
