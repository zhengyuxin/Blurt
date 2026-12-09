import CoreGraphics
import Foundation

public enum DictationPlacementPreference: String, CaseIterable, Sendable {
    case pointerWindow
    case lastPosition

    public var title: String {
        switch self {
        case .pointerWindow: "Mouse window"
        case .lastPosition: "Last position"
        }
    }
}

public struct DictationScreenGeometry: Equatable, Sendable {
    public let frame: CGRect
    public let visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

public struct DictationWindowGeometry: Equatable, Sendable {
    public let id: UInt32
    public let frame: CGRect
    public let layer: Int
    public let alpha: Double

    public init(id: UInt32, frame: CGRect, layer: Int, alpha: Double) {
        self.id = id
        self.frame = frame
        self.layer = layer
        self.alpha = alpha
    }
}

public enum DictationWindowPlacement {
    public struct Result: Equatable, Sendable {
        public enum Anchor: Equatable, Sendable {
            case pointerWindow, pointerScreen, lastPosition
        }

        public let frame: CGRect
        public let visibleFrame: CGRect
        public let anchor: Anchor
    }

    public static func resolve(
        pointer: CGPoint, screens: [DictationScreenGeometry], windows: [DictationWindowGeometry],
        panelSize: CGSize, previousFrame: CGRect? = nil,
        preference: DictationPlacementPreference = .pointerWindow,
        excludedWindowIDs: Set<UInt32> = []
    ) -> Result? {
        guard pointer.x.isFinite, pointer.y.isFinite,
              panelSize.width.isFinite, panelSize.height.isFinite,
              panelSize.width > 0, panelSize.height > 0 else { return nil }
        let available = screens.compactMap { screen -> DictationScreenGeometry? in
            guard valid(screen.frame), valid(screen.visibleFrame) else { return nil }
            let visible = screen.frame.intersection(screen.visibleFrame)
            guard valid(visible) else { return nil }
            return DictationScreenGeometry(frame: screen.frame, visibleFrame: visible)
        }
        guard let pointerScreen = available.first(where: { $0.frame.contains(pointer) })
            ?? available.min(by: { distance(pointer, $0.frame) < distance(pointer, $1.frame) })
        else { return nil }

        if preference == .lastPosition, let previousFrame, valid(previousFrame) {
            let containing = available.max {
                intersectionArea($0.visibleFrame, previousFrame) < intersectionArea($1.visibleFrame, previousFrame)
            }
            let screen = containing.flatMap {
                intersectionArea($0.visibleFrame, previousFrame) > 0 ? $0 : nil
            } ?? pointerScreen
            return Result(
                frame: fit(size: panelSize, origin: previousFrame.origin, inside: screen.visibleFrame),
                visibleFrame: screen.visibleFrame, anchor: .lastPosition
            )
        }

        let window = preference == .pointerWindow ? windows.first {
            !excludedWindowIDs.contains($0.id) && $0.layer == 0 &&
                $0.alpha.isFinite && $0.alpha > 0 && $0.alpha <= 1 &&
                valid($0.frame) && $0.frame.contains(pointer)
        } : nil
        let windowArea = window?.frame.intersection(pointerScreen.visibleFrame)
        let anchor = windowArea.flatMap { valid($0) ? $0 : nil } ?? pointerScreen.visibleFrame
        let size = fittedSize(panelSize, inside: pointerScreen.visibleFrame)
        let origin = CGPoint(x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2)
        return Result(
            frame: fit(size: size, origin: origin, inside: pointerScreen.visibleFrame),
            visibleFrame: pointerScreen.visibleFrame,
            anchor: windowArea.map { valid($0) } == true ? .pointerWindow : .pointerScreen
        )
    }

    public static func appKitFrame(quartzFrame: CGRect, mainDisplayTop: CGFloat) -> CGRect? {
        guard valid(quartzFrame), mainDisplayTop.isFinite else { return nil }
        let result = CGRect(
            x: quartzFrame.minX, y: mainDisplayTop - quartzFrame.maxY,
            width: quartzFrame.width, height: quartzFrame.height
        )
        return valid(result) ? result : nil
    }

    static func valid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite &&
            rect.maxX.isFinite && rect.maxY.isFinite && rect.width > 0 && rect.height > 0
    }

    private static func safeArea(_ visible: CGRect) -> CGRect {
        let inset = min(16, min(visible.width / 4, visible.height / 4))
        return visible.insetBy(dx: inset, dy: inset)
    }

    private static func fittedSize(_ size: CGSize, inside visible: CGRect) -> CGSize {
        let area = safeArea(visible)
        return CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
    }

    private static func fit(size: CGSize, origin: CGPoint, inside visible: CGRect) -> CGRect {
        let area = safeArea(visible)
        let size = fittedSize(size, inside: visible)
        return CGRect(
            x: min(max(origin.x, area.minX), area.maxX - size.width),
            y: min(max(origin.y, area.minY), area.maxY - size.height),
            width: size.width, height: size.height
        )
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, max(0, point.x - rect.maxX))
        let dy = max(rect.minY - point.y, max(0, point.y - rect.maxY))
        return dx * dx + dy * dy
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return valid(intersection) ? intersection.width * intersection.height : 0
    }
}
