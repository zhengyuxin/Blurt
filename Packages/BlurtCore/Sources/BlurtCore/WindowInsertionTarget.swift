import CoreGraphics
import Foundation

public struct InsertionWindow: Equatable, Sendable {
    public let windowID: UInt32
    public let processID: Int32
    public let layer: Int
    public let opacity: Double
    public let bounds: CGRect

    public init(windowID: UInt32, processID: Int32, layer: Int, opacity: Double, bounds: CGRect) {
        self.windowID = windowID
        self.processID = processID
        self.layer = layer
        self.opacity = opacity
        self.bounds = bounds
    }
}

public enum WindowInsertionTarget {
    public static func read(processID: Int32) throws -> UInt32 {
        guard processID > 0,
              let descriptions = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]] else { throw WindowInsertionTargetError.invalidMetadata }
        var windows: [InsertionWindow] = []
        for description in descriptions {
            guard integer(description[kCGWindowOwnerPID as String], lower: 1, upper: Double(Int32.max))
                == Double(processID) else { continue }
            windows.append(try decode(description))
        }
        return try select(processID: processID, windows: windows)
    }

    public static func select(processID: Int32, windows: [InsertionWindow]) throws -> UInt32 {
        guard processID > 0 else { throw WindowInsertionTargetError.invalidMetadata }
        // CGWindowListCopyWindowInfo returns on-screen windows front to back.
        for window in windows where window.processID == processID {
            guard window.opacity.isFinite, (0...1).contains(window.opacity) else {
                throw WindowInsertionTargetError.invalidMetadata
            }
            guard window.layer == 0, window.opacity > 0 else { continue }
            guard window.windowID > 0, !window.bounds.isNull, !window.bounds.isInfinite,
                  window.bounds.minX.isFinite, window.bounds.minY.isFinite,
                  window.bounds.maxX.isFinite, window.bounds.maxY.isFinite,
                  window.bounds.width > 0, window.bounds.height > 0 else {
                throw WindowInsertionTargetError.invalidMetadata
            }
            return window.windowID
        }
        throw WindowInsertionTargetError.noWindow
    }

    static func decode(_ info: [String: Any]) throws -> InsertionWindow {
        guard let owner = integer(info[kCGWindowOwnerPID as String], lower: 1, upper: Double(Int32.max)),
              let id = integer(info[kCGWindowNumber as String], lower: 1, upper: Double(UInt32.max)),
              let layer = integer(info[kCGWindowLayer as String], lower: Double(Int32.min), upper: Double(Int32.max)),
              let alpha = number(info[kCGWindowAlpha as String]), (0...1).contains(alpha),
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else {
            throw WindowInsertionTargetError.invalidMetadata
        }
        return InsertionWindow(
            windowID: UInt32(id), processID: Int32(owner),
            layer: Int(layer), opacity: alpha, bounds: frame
        )
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func integer(_ value: Any?, lower: Double, upper: Double) -> Double? {
        guard let number = number(value), number >= lower, number <= upper,
              number.rounded(.towardZero) == number else { return nil }
        return number
    }
}

public enum WindowInsertionTargetError: Error, LocalizedError, Equatable {
    case noWindow, invalidMetadata

    public var errorDescription: String? {
        switch self {
        case .noWindow:
            "The original application window is not visible. Use Copy or start Fn in that window again."
        case .invalidMetadata:
            "Application window identity could not be checked. No window or caret was guessed."
        }
    }
}
