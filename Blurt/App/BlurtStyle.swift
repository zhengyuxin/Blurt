import AppKit
import SwiftUI

enum BlurtStyle {
    static let canvasColor = adaptive(light: 0.985, dark: 0.105)
    static let sidebarColor = adaptive(light: 0.965, dark: 0.12)
    static let surfaceColor = adaptive(light: 1, dark: 0.145)
    static let canvas = Color(nsColor: canvasColor)
    static let sidebar = Color(nsColor: sidebarColor)
    static let surface = Color(nsColor: surfaceColor)
    static let separator = Color.primary.opacity(0.08)
    static let border = Color.primary.opacity(0.10)
    static let cardRadius: CGFloat = 14

    private static func adaptive(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            NSColor(
                calibratedWhite: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light,
                alpha: 1
            )
        }
    }
}

private struct BlurtCardSurface: ViewModifier {
    var selected: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: BlurtStyle.cardRadius, style: .continuous)
        content
            .background {
                shape.fill(BlurtStyle.surface)
                    .overlay {
                        if selected { shape.fill(Color.accentColor.opacity(0.035)) }
                    }
            }
            .overlay {
                shape.strokeBorder(selected ? Color.accentColor.opacity(0.7) : BlurtStyle.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func blurtCard(selected: Bool = false) -> some View {
        modifier(BlurtCardSurface(selected: selected))
    }
}

struct BlurtButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(configuration.role == .destructive ? Color.red : Color.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(BlurtStyle.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(BlurtStyle.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}
