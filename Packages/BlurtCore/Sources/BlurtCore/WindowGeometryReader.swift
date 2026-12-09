import CoreGraphics
import Foundation

public enum WindowGeometryReader {
    /// Projects only geometry from the front-to-back on-screen list. No image,
    /// window title, owner name, document content or permission request is used.
    public static func read(mainDisplayTop: CGFloat) -> [DictationWindowGeometry]? {
        guard mainDisplayTop.isFinite,
              let descriptions = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]] else { return nil }
        return descriptions.compactMap { decode($0, mainDisplayTop: mainDisplayTop) }
    }

    static func decode(_ info: [String: Any], mainDisplayTop: CGFloat) -> DictationWindowGeometry? {
        guard let identifier = integer(info[kCGWindowNumber as String], range: 0...Int64(UInt32.max)),
              let layer = integer(info[kCGWindowLayer as String], range: Int64(Int32.min)...Int64(Int32.max)),
              let alpha = number(info[kCGWindowAlpha as String]),
              alpha >= 0, alpha <= 1,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let quartz = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              let frame = DictationWindowPlacement.appKitFrame(
                quartzFrame: quartz, mainDisplayTop: mainDisplayTop
              ) else { return nil }
        return DictationWindowGeometry(id: UInt32(identifier), frame: frame, layer: Int(layer), alpha: alpha)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func integer(_ value: Any?, range: ClosedRange<Int64>) -> Int64? {
        guard let number = number(value), number.rounded(.towardZero) == number,
              number >= Double(range.lowerBound), number <= Double(range.upperBound) else { return nil }
        return Int64(number)
    }
}
