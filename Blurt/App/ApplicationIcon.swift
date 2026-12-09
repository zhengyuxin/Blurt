import AppKit
import SwiftUI

struct ApplicationIcon: View {
    let bundleIdentifier: String?
    var size: CGFloat = 20
    var fallbackSymbol = "app"
    @State private var cached: (bundleIdentifier: String, image: NSImage)?

    var body: some View {
        Group {
            if let cached, cached.bundleIdentifier == bundleIdentifier {
                Image(nsImage: cached.image).resizable().scaledToFit()
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.65))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: bundleIdentifier) {
            cached = nil
            if let bundleIdentifier,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                cached = (bundleIdentifier, NSWorkspace.shared.icon(forFile: url.path))
            }
        }
    }
}
