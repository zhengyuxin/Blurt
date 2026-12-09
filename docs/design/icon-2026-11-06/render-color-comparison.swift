#!/usr/bin/env swift
import AppKit
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let width = 1440, height = 940
let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.translateBy(x: 0, y: CGFloat(height))
c.scaleBy(x: 1, y: -1)
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}
c.setFillColor(color(246, 247, 251))
c.fill(CGRect(x: 0, y: 0, width: width, height: height))
func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool = false, ink: NSColor = .labelColor) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: ink])
    NSGraphicsContext.restoreGraphicsState()
}
func image(_ url: URL, _ rect: CGRect) {
    let img = NSImage(contentsOf: url)!
    let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    c.saveGState()
    c.translateBy(x: rect.minX, y: rect.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(cg, in: CGRect(origin: .zero, size: rect.size))
    c.restoreGState()
}
text("Blurt  /  色彩对比", 76, 45, 36, bold: true)
text("同一图形 · 同一质感 · 两种个性", 78, 101, 20, ink: .secondaryLabelColor)
for (i, name) in ["green", "purple"].enumerated() {
    let x = CGFloat(125 + i * 690)
    let folder = root.appendingPathComponent(name)
    image(folder.appendingPathComponent("Blurt-AppIcon-1024.png"), CGRect(x: x - 40, y: 157, width: 500, height: 500))
    text(name == "green" ? "翡翠绿" : "鸢尾紫", x + 130, 668, 28, bold: true)
    text(name == "green" ? "清新、安静，偏日常工具感" : "柔和、有辨识度，偏表达与创作", x + 35, 712, 20, ink: .secondaryLabelColor)
    text(name == "green" ? "#46D69A  →  #14AB6B  →  #06744B" : "#B087FF  →  #8B53E7  →  #5B2BB5", x + 28, 750, 17, ink: .secondaryLabelColor)
    image(folder.appendingPathComponent("AppIcon.appiconset/AppIcon-32.png"), CGRect(x: x + 82, y: 812, width: 32, height: 32))
    image(folder.appendingPathComponent("AppIcon.appiconset/AppIcon-32@2x.png"), CGRect(x: x + 151, y: 796, width: 64, height: 64))
    image(folder.appendingPathComponent("AppIcon.appiconset/AppIcon-128.png"), CGRect(x: x + 254, y: 764, width: 128, height: 128))
}
text("32 / 64 / 128 px  ·  状态栏继续使用独立单色模板", 78, 906, 16, ink: .secondaryLabelColor)
let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("Blurt-Green-Purple.png"))
print("Rendered green / purple color comparison")
