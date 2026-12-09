#!/usr/bin/env swift
// Blurt icon design source. Uses AltMap's vector surface and lighting.
// Run: swift docs/design/icon-2026-11-06/render-design.swift [green|purple]
// Outputs remain in this design folder; this does not modify app resources.

import AppKit
import CoreGraphics
import Foundation

// MARK: - Geometry

/// macOS gives an app icon a 1024pt canvas but expects the artwork to sit on
/// an 824pt grid, leaving the margin for the drop shadow. The previous icon
/// was 952pt — nearly full bleed — which both crowded out any shadow and made
/// Blurt sit visibly larger than its neighbours in the Dock.
private let canvas: CGFloat = 1024
private let bodySide: CGFloat = 824
private let bodyOrigin = (canvas - bodySide) / 2

// The body palette, lighting and 824 / 1024 footprint follow AltMap's
// existing vector artwork. This is an intentional family-style choice.
private func speechGlyph() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 370, y: 306))
    p.addLine(to: CGPoint(x: 654, y: 306))
    p.addCurve(to: CGPoint(x: 760, y: 412), control1: CGPoint(x: 713, y: 306), control2: CGPoint(x: 760, y: 353))
    p.addLine(to: CGPoint(x: 760, y: 550))
    p.addCurve(to: CGPoint(x: 654, y: 656), control1: CGPoint(x: 760, y: 609), control2: CGPoint(x: 713, y: 656))
    p.addLine(to: CGPoint(x: 466, y: 656))
    p.addLine(to: CGPoint(x: 350, y: 736))
    p.addLine(to: CGPoint(x: 364, y: 656))
    p.addCurve(to: CGPoint(x: 264, y: 550), control1: CGPoint(x: 308, y: 653), control2: CGPoint(x: 264, y: 607))
    p.addLine(to: CGPoint(x: 264, y: 412))
    p.addCurve(to: CGPoint(x: 370, y: 306), control1: CGPoint(x: 264, y: 353), control2: CGPoint(x: 311, y: 306))
    p.closeSubpath()
    for (x, y, h) in [(390.0, 436.0, 90.0), (490.0, 391.0, 180.0), (590.0, 421.0, 120.0)] {
        p.addRoundedRect(in: CGRect(x: x, y: y, width: 44, height: h), cornerWidth: 22, cornerHeight: 22)
    }
    return p
}

/// A superellipse rather than a circular-cornered rectangle. macOS corners are
/// continuous — the curvature ramps in instead of starting abruptly — and at
/// icon sizes the difference between the two reads as "not quite a Mac app".
private func squircle(in rect: CGRect, exponent: Double = 5) -> CGPath {
    let path = CGMutablePath()
    let a = Double(rect.width / 2)
    let b = Double(rect.height / 2)
    let cx = Double(rect.midX)
    let cy = Double(rect.midY)
    let steps = 720

    for step in 0...steps {
        let t = 2 * Double.pi * Double(step) / Double(steps)
        let cosT = cos(t)
        let sinT = sin(t)
        // |x/a|^n + |y/b|^n = 1, parameterised so the sign follows the angle.
        let x = cx + a * copysign(pow(abs(cosT), 2 / exponent), cosT)
        let y = cy + b * copysign(pow(abs(sinT), 2 / exponent), sinT)
        let point = CGPoint(x: x, y: y)
        if step == 0 {
            path.move(to: point)
        } else {
            path.addLine(to: point)
        }
    }
    path.closeSubpath()
    return path
}

private func strokedPath(_ points: [CGPoint], width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: points[0])
    for point in points.dropFirst() {
        path.addLine(to: point)
    }
    return path.copy(
        strokingWithWidth: width,
        lineCap: .round,
        lineJoin: .round,
        miterLimit: 10
    )
}

// MARK: - Palette

private func srgb(_ red: Int, _ green: Int, _ blue: Int, _ alpha: CGFloat = 1)
    -> CGColor {
    CGColor(
        srgbRed: CGFloat(red) / 255,
        green: CGFloat(green) / 255,
        blue: CGFloat(blue) / 255,
        alpha: alpha
    )
}

// Keep the original blue deliverable; alternatives are written to subfolders.
private let paletteName = CommandLine.arguments.dropFirst().first ?? "blue"
private let palette: (top: CGColor, mid: CGColor, bottom: CGColor) = {
    switch paletteName {
    case "green":
        return (srgb(70, 214, 154), srgb(20, 171, 107), srgb(6, 116, 75))
    case "purple":
        return (srgb(176, 135, 255), srgb(139, 83, 231), srgb(91, 43, 181))
    case "blue":
        return (srgb(64, 158, 255), srgb(16, 131, 243), srgb(6, 92, 200))
    default:
        fatalError("Choose blue, green or purple")
    }
}()
private let bodyTop = palette.top
private let bodyMid = palette.mid
private let bodyBottom = palette.bottom

// MARK: - Drawing

/// Where the artwork is going, which decides how much of the silhouette the
/// icon has to carry itself.
enum IconDestination {
    /// The app bundle: squircle on the 824 grid, its own cast shadow and rim.
    case bundle
    /// The website: an opaque square filling the canvas. The page rounds the
    /// corners and draws the glow, so carrying either here would double them.
    case site
}

private func drawIcon(
    in context: CGContext,
    side: CGFloat,
    destination: IconDestination = .bundle
) {
    let scale = side / canvas
    context.saveGState()
    // Work in the 1024 reference space and let the transform do the sizing, so
    // every size is the same drawing rather than a resampled copy of one.
    context.scaleBy(x: scale, y: scale)
    // Flip to a top-left origin: every measurement above was read off a bitmap.
    context.translateBy(x: 0, y: canvas)
    context.scaleBy(x: 1, y: -1)

    let bodyRect = destination == .bundle
        ? CGRect(
            x: bodyOrigin,
            y: bodyOrigin,
            width: bodySide,
            height: bodySide
        )
        : CGRect(x: 0, y: 0, width: canvas, height: canvas)
    let body = destination == .bundle
        ? squircle(in: bodyRect)
        : CGPath(rect: bodyRect, transform: nil)

    // 1. The cast shadow. Two passes: a wide ambient one that seats the icon
    //    on the surface, and a tighter, darker one directly beneath it. One
    //    pass alone reads either as a smudge or as a hard outline.
    //
    //    Skipped for the site, where the page draws its own glow behind the
    //    icon and a second shadow inside the clip would only muddy it.
    if destination == .bundle {
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -22),
            blur: 46,
            color: srgb(4, 30, 66, 0.28)
        )
        context.addPath(body)
        context.setFillColor(bodyMid)
        context.fillPath()
        context.setShadow(
            offset: CGSize(width: 0, height: -7),
            blur: 14,
            color: srgb(4, 30, 66, 0.22)
        )
        context.addPath(body)
        context.fillPath()
        context.restoreGState()
    }

    // 2. The body itself, lit from above.
    context.saveGState()
    context.addPath(body)
    context.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    if let fill = CGGradient(
        colorsSpace: space,
        colors: [bodyTop, bodyMid, bodyBottom] as CFArray,
        locations: [0, 0.55, 1]
    ) {
        context.drawLinearGradient(
            fill,
            start: CGPoint(x: 0, y: bodyRect.minY),
            end: CGPoint(x: 0, y: bodyRect.maxY),
            options: []
        )
    }

    // 3. A soft sheen across the top third, and a matching pool of shade at
    //    the foot. This is what stops the gradient reading as a flat ramp.
    if let sheen = CGGradient(
        colorsSpace: space,
        colors: [
            srgb(255, 255, 255, 0.26),
            srgb(255, 255, 255, 0),
        ] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            sheen,
            start: CGPoint(x: 0, y: bodyRect.minY),
            end: CGPoint(x: 0, y: bodyRect.minY + bodySide * 0.38),
            options: []
        )
    }
    if let shade = CGGradient(
        colorsSpace: space,
        colors: [
            srgb(0, 32, 80, 0),
            srgb(0, 32, 80, 0.18),
        ] as CFArray,
        locations: [0, 1]
    ) {
        context.drawLinearGradient(
            shade,
            start: CGPoint(x: 0, y: bodyRect.maxY - bodySide * 0.30),
            end: CGPoint(x: 0, y: bodyRect.maxY),
            options: []
        )
    }
    context.restoreGState()

    // 4. The lit edge. Clipping to the body and then to the stroked outline
    //    keeps the highlight inside the shape, so the silhouette stays crisp
    //    while the rim picks up light at the top and loses it at the bottom.
    //
    //    Skipped for the site: the rim only makes sense drawn along the real
    //    silhouette, and there the silhouette is a CSS `border-radius` applied
    //    afterwards. A rim traced along the square would be cut at each corner.
    if destination == .bundle {
        context.saveGState()
        context.addPath(body)
        context.clip()
        context.addPath(
            body.copy(
                strokingWithWidth: 7,
                lineCap: .round,
                lineJoin: .round,
                miterLimit: 10
            )
        )
        context.clip()
        if let rim = CGGradient(
            colorsSpace: space,
            colors: [
                srgb(255, 255, 255, 0.62),
                srgb(255, 255, 255, 0.06),
                srgb(0, 40, 96, 0.24),
            ] as CFArray,
            locations: [0, 0.45, 1]
        ) {
            context.drawLinearGradient(
                rim,
                start: CGPoint(x: 0, y: bodyRect.minY),
                end: CGPoint(x: 0, y: bodyRect.maxY),
                options: []
            )
        }
        context.restoreGState()
    }

    // A single white speech shape with a three-bar waveform cut through it.
    // Even-odd fill preserves the blue surface through the negative space.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -5), blur: 13, color: srgb(2, 26, 60, 0.30))
    context.setFillColor(srgb(255, 255, 255))
    context.addPath(speechGlyph())
    context.drawPath(using: .eoFill)
    context.restoreGState()

    context.restoreGState()
}

private func renderIcon(
    side: Int,
    destination: IconDestination = .bundle
) -> CGImage {
    let dimension = CGFloat(side)
    guard let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("could not create a \(side)pt context")
    }
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high
    drawIcon(in: context, side: dimension, destination: destination)
    guard let image = context.makeImage() else {
        fatalError("could not render at \(side)pt")
    }
    return image
}

private func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        "public.png" as CFString,
        1,
        nil
    ) else {
        fatalError("could not open \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("could not write \(url.path)")
    }
}

// MARK: - Design deliverables (not installed into the application)

let designRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let output = paletteName == "blue" ? designRoot : designRoot.appendingPathComponent(paletteName)
let fm = FileManager.default
let appSet = output.appendingPathComponent("AppIcon.appiconset")
let iconSet = output.appendingPathComponent("Blurt.iconset")
try fm.createDirectory(at: appSet, withIntermediateDirectories: true)
try fm.createDirectory(at: iconSet, withIntermediateDirectories: true)
var catalog: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let name = "AppIcon-\(size)\(suffix).png"
        let rendered = renderIcon(side: size * scale)
        write(rendered, to: appSet.appendingPathComponent(name))
        write(rendered, to: iconSet.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        catalog.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let catalogData = try JSONSerialization.data(withJSONObject: ["images": catalog, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
try catalogData.write(to: appSet.appendingPathComponent("Contents.json"))
write(renderIcon(side: 1024), to: output.appendingPathComponent("Blurt-AppIcon-1024.png"))
let utility = Process()
utility.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
utility.arguments = ["-c", "icns", "-o", output.appendingPathComponent("Blurt.icns").path, iconSet.path]
try utility.run()
utility.waitUntilExit()
precondition(utility.terminationStatus == 0)
try fm.removeItem(at: iconSet)

func menuPath(_ state: String) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 5, y: 2))
    p.addLine(to: CGPoint(x: 13, y: 2))
    p.addCurve(to: CGPoint(x: 17, y: 6), control1: CGPoint(x: 15.2, y: 2), control2: CGPoint(x: 17, y: 3.8))
    p.addLine(to: CGPoint(x: 17, y: 10))
    p.addCurve(to: CGPoint(x: 13, y: 14), control1: CGPoint(x: 17, y: 12.2), control2: CGPoint(x: 15.2, y: 14))
    p.addLine(to: CGPoint(x: 7.5, y: 14))
    p.addLine(to: CGPoint(x: 3.5, y: 16.5))
    p.addLine(to: CGPoint(x: 4, y: 13.9))
    p.addCurve(to: CGPoint(x: 1, y: 10), control1: CGPoint(x: 2.3, y: 13.5), control2: CGPoint(x: 1, y: 11.9))
    p.addLine(to: CGPoint(x: 1, y: 6))
    p.addCurve(to: CGPoint(x: 5, y: 2), control1: CGPoint(x: 1, y: 3.8), control2: CGPoint(x: 2.8, y: 2))
    p.closeSubpath()
    return p
}

func drawMenu(_ c: CGContext, state: String, ink: CGColor = srgb(0, 0, 0)) {
    c.setFillColor(ink)
    let p = CGMutablePath()
    p.addPath(menuPath(state))
    // Even-odd compound geometry preserves real holes in PDF and PNG.
    // PDF contexts do not reliably encode the bitmap .clear blend mode.
    switch state {
    case "Recording":
        p.addEllipse(in: CGRect(x: 6.5, y: 5.5, width: 5, height: 5))
    case "Attention":
        p.addRoundedRect(in: CGRect(x: 8, y: 4, width: 2, height: 5), cornerWidth: 1, cornerHeight: 1)
        p.addEllipse(in: CGRect(x: 8, y: 10, width: 2, height: 2))
    default:
        for (x, y, h) in [(5.0, 6.0, 4.0), (8.25, 4.5, 7.0), (11.5, 5.5, 5.0)] {
            p.addRoundedRect(in: CGRect(x: x, y: y, width: 1.5, height: h), cornerWidth: 0.75, cornerHeight: 0.75)
        }
    }
    c.addPath(p)
    c.drawPath(using: .eoFill)
}

func menuImage(state: String, scale: Int, ink: CGColor = srgb(0, 0, 0)) -> CGImage {
    let c = CGContext(data: nil, width: 18 * scale, height: 18 * scale, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    c.translateBy(x: 0, y: 18)
    c.scaleBy(x: 1, y: -1)
    drawMenu(c, state: state, ink: ink)
    return c.makeImage()!
}

for state in ["Idle", "Recording", "Attention"] {
    let asset = output.appendingPathComponent("MenuBar\(state).imageset")
    try fm.createDirectory(at: asset, withIntermediateDirectories: true)
    var box = CGRect(x: 0, y: 0, width: 18, height: 18)
    let pdf = CGContext(asset.appendingPathComponent("MenuBar\(state).pdf") as CFURL, mediaBox: &box, nil)!
    pdf.beginPDFPage(nil)
    pdf.translateBy(x: 0, y: 18)
    pdf.scaleBy(x: 1, y: -1)
    drawMenu(pdf, state: state)
    pdf.endPDFPage()
    pdf.closePDF()
    let info: [String: Any] = ["images": [["filename": "MenuBar\(state).pdf", "idiom": "mac"]], "info": ["author": "xcode", "version": 1], "properties": ["preserves-vector-representation": true, "template-rendering-intent": "template"]]
    try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]).write(to: asset.appendingPathComponent("Contents.json"))
    for scale in [1, 2] {
        write(menuImage(state: state, scale: scale), to: output.appendingPathComponent("MenuBar-\(state)-\(scale)x.png"))
    }
}

// A review sheet with native-size examples and deliberately enlarged detail.
let width = 1560, height = 1120
let board = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
board.translateBy(x: 0, y: CGFloat(height))
board.scaleBy(x: 1, y: -1)
board.setFillColor(srgb(244, 246, 250))
board.fill(CGRect(x: 0, y: 0, width: width, height: height))
func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor = .labelColor, bold: Bool = false) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: board, flipped: true)
    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: color])
    NSGraphicsContext.restoreGraphicsState()
}
func draw(_ image: CGImage, _ rect: CGRect) {
    board.saveGState()
    board.translateBy(x: rect.minX, y: rect.maxY)
    board.scaleBy(x: 1, y: -1)
    board.draw(image, in: CGRect(origin: .zero, size: rect.size))
    board.restoreGState()
}
label("Blurt", 72, 48, 46, bold: true)
label("VOICE INTO WORDS  /  ICON DESIGN", 74, 108, 17, .secondaryLabelColor)
draw(renderIcon(side: 512), CGRect(x: 45, y: 164, width: 512, height: 512))
label("Speech bubble + voice waveform", 580, 205, 28, bold: true)
label("AltMap family: \(paletteName) surface, white sign, soft depth", 580, 251, 19, .secondaryLabelColor)
// Optional reference icon for side-by-side comparison; skipped when unset.
let altPath = ProcessInfo.processInfo.environment["BLURT_REFERENCE_ICON"] ?? ""
if let img = NSImage(contentsOfFile: altPath), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    draw(cg, CGRect(x: 580, y: 305, width: 160, height: 160))
    label("AltMap reference", 585, 477, 17, .secondaryLabelColor)
}
draw(renderIcon(side: 256), CGRect(x: 790, y: 305, width: 160, height: 160))
label("Blurt", 843, 477, 17, .secondaryLabelColor)
label("APP ICON / ACTUAL PIXEL SIZES", 580, 545, 15, .secondaryLabelColor)
var sizeX: CGFloat = 580
for size: Int in [16, 32, 64, 128] {
    draw(renderIcon(side: size), CGRect(x: sizeX, y: 590, width: CGFloat(size), height: CGFloat(size)))
    label("\(size)", sizeX, 730, 14, .secondaryLabelColor)
    sizeX += CGFloat(size) + 46
}
label("MENU BAR / 18 PT TEMPLATE", 74, 790, 17, .secondaryLabelColor)
for (row, dark) in [false, true].enumerated() {
    let y = CGFloat(840 + row * 106)
    board.setFillColor(dark ? srgb(40, 44, 52) : srgb(228, 232, 239))
    board.fill(CGRect(x: 72, y: y, width: 1416, height: 84))
    label(dark ? "Dark" : "Light", 96, y + 29, 17, dark ? .white : .black)
    for (index, state) in ["Idle", "Recording", "Attention"].enumerated() {
        let x = CGFloat(260 + index * 385)
        let ink = dark ? srgb(255, 255, 255) : srgb(0, 0, 0)
        draw(menuImage(state: state, scale: 1, ink: ink), CGRect(x: x, y: y + 33, width: 18, height: 18))
        draw(menuImage(state: state, scale: 8, ink: ink), CGRect(x: x + 43, y: y + 15, width: 54, height: 54))
        label(state, x + 116, y + 30, 17, dark ? .white : .black)
    }
}
label("Design preview only. Attention is an optional future state; app behavior is unchanged.", 74, 1066, 15, .secondaryLabelColor)
write(board.makeImage()!, to: output.appendingPathComponent("Blurt-Icon-Design.png"))
print("Rendered Blurt icon design, app catalog, ICNS, menu templates and review sheet in \(output.path)")
