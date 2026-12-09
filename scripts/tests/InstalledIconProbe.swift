import AppKit
import Foundation

// Exercise the system lookup used for file and running-application icons,
// rather than merely proving that the source PNG or bundled ICNS can load.
let application = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Applications/BlurtLocal.app")
guard let bundle = Bundle(url: application),
      bundle.bundleIdentifier == "sea5star.Blurt",
      let declared = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
      !declared.isEmpty else {
    fatalError("Install the Blurt Release at ~/Applications/BlurtLocal.app first")
}
let filename = declared.hasSuffix(".icns") ? declared : declared + ".icns"
let iconURL = application.appendingPathComponent("Contents/Resources/" + filename)
guard let packaged = NSImage(contentsOf: iconURL) else {
    fatalError("The declared packaged icon is missing or invalid")
}

func purplePixelCount(_ image: NSImage) -> Int {
    let side = 128
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = NSSize(width: side, height: side)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    var count = 0
    for y in 0..<side {
        for x in 0..<side {
            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                continue
            }
            if pixel.alphaComponent > 0.7,
               pixel.blueComponent - pixel.greenComponent > 0.12,
               pixel.redComponent - pixel.greenComponent > 0.08 {
                count += 1
            }
        }
    }
    return count
}

func requirePurple(_ image: NSImage, label: String) {
    let pixels = purplePixelCount(image)
    // The shipped artwork has about 7,600 purple pixels at 128px. The generic
    // grid has zero; leave room for system resizing and appearance differences.
    guard pixels > 4_000 else {
        fputs("FAIL \(label): system returned a placeholder or stale icon (\(pixels) purple pixels)\n", stderr)
        exit(1)
    }
    print("PASS \(label): \(pixels) purple pixels")
}

requirePurple(packaged, label: "packaged ICNS")
requirePurple(NSWorkspace.shared.icon(forFile: application.path), label: "system file icon")
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "sea5star.Blurt")
    .filter { $0.bundleURL?.standardizedFileURL == application.standardizedFileURL }
if CommandLine.arguments.contains("--require-running"), running.isEmpty {
    fputs("FAIL: the installed Blurt Release is not running\n", stderr)
    exit(1)
}
for app in running {
    guard let image = app.icon else { fatalError("Running application has no icon") }
    requirePurple(image, label: "running app PID \(app.processIdentifier)")
    print("Executable: \(app.executableURL?.path ?? "unavailable")")
}
for name in ["MenuBarIdle", "MenuBarRecording"] {
    guard let image = bundle.image(forResource: name),
          image.isTemplate, image.size == NSSize(width: 18, height: 18) else {
        fatalError("Missing or invalid 18pt menu template: \(name)")
    }
    print("PASS installed menu template: \(name)")
}
