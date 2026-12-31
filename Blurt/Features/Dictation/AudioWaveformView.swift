import AppKit
import BlurtCore
import SwiftUI

struct RecordingWaveformSection: View {
    @Bindable var model: BlurtModel
    var showsTimeAxis = true

    var body: some View {
        AudioWaveformView(
            style: model.waveformStyle, presentation: model.waveformPresentation,
            level: model.hasAudioLevel ? model.audioLevel : nil, recording: true,
            showsTimeAxis: showsTimeAxis
        )
    }
}

struct AudioWaveformView: View {
    let style: WaveformStyle
    let presentation: WaveformPresentation
    var level: Double?
    var recording = false
    var showsTimeAxis = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    private var animated: Bool {
        style.shouldAnimate(recording: recording, visible: visible, reduceMotion: reduceMotion)
            && presentation.hasSignal
    }

    var body: some View {
        let isAnimating = animated
        return VStack(spacing: 2) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isAnimating)) { _ in
                let time = isAnimating ? ProcessInfo.processInfo.systemUptime : presentation.updatedAt
                WaveformCanvas(style: style, frame: presentation.frame(at: time))
            }
            if showsTimeAxis { WaveformTimeAxis() }
        }
        .background(WaveformVisibilityObserver { visible = $0 })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level over the last six seconds, oldest on the left")
        .accessibilityValue(level?.isFinite == true ? "\(Int(WaveformHistory.normalized(level) * 100)) percent" : "Unavailable")
    }
}

struct WaveformCanvas: View {
    let style: WaveformStyle
    let frame: WaveformFrame

    init(style: WaveformStyle, frame: WaveformFrame) {
        self.style = style
        self.frame = frame
    }

    init(style: WaveformStyle, history: WaveformHistory) {
        self.init(style: style, frame: WaveformPresentation(history: history).frame(at: 0))
    }

    private static let ribbonGradient = Gradient(colors: [.cyan, .blue, .indigo, .purple, .pink])
    private static let rainbowGradient = Gradient(colors: [
        Color(red: 1, green: 0.78, blue: 0.16), .orange, .pink, .purple, .indigo, .blue
    ])
    private static let fineGradient = Gradient(colors: [.blue, .indigo, .purple, .blue])
    private static let auroraColors: [Color] = [.cyan, .blue, .purple, .pink, .orange]
    private static let auroraGradients: [Gradient] = (0..<5).map { index in
        Gradient(colors: [auroraColors[index], auroraColors[(index + 1) % auroraColors.count]])
    }

    var body: some View {
        Canvas { context, size in
            guard size.width > 32, size.height > 12 else { return }
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 16, dy: 6)
            var line = Path()
            line.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
            line.addLine(to: CGPoint(x: bounds.maxX, y: bounds.midY))
            context.stroke(line, with: .color(.secondary.opacity(0.45)), lineWidth: frame.hasSignal ? 0.75 : 1.5)
            guard frame.hasSignal else { return }
            switch style {
            case .particles: Self.particles(context: &context, bounds: bounds, columns: frame.columns)
            case .aurora: Self.aurora(context: &context, bounds: bounds, columns: frame.columns)
            case .fine, .monochrome, .rainbow:
                Self.bars(context: &context, bounds: bounds, columns: frame.columns, style: style)
            }
        }
    }

    private static func gradient(_ colors: Gradient, bounds: CGRect) -> GraphicsContext.Shading {
        .linearGradient(
            colors, startPoint: CGPoint(x: bounds.minX, y: bounds.midY),
            endPoint: CGPoint(x: bounds.maxX, y: bounds.midY)
        )
    }

    private static func particles(
        context: inout GraphicsContext, bounds: CGRect, columns: [WaveformColumn]
    ) {
        let paths = [CGMutablePath(), CGMutablePath(), CGMutablePath()]
        for column in columns {
            for row in -9...9 {
                if column.amplitude < 0.01 && row != 0 { continue }
                let distance = Double(abs(row)) / 9
                let radius = 0.65 + (1 - distance) * 0.55
                let x = bounds.minX + column.x * bounds.width
                let y = bounds.midY + Double(row) / 9 * column.amplitude * 0.43 * bounds.height
                let bucket = min(2, abs(row) / 4)
                paths[bucket].addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            }
        }
        let shading = gradient(ribbonGradient, bounds: bounds)
        for (index, path) in paths.enumerated() {
            var layer = context
            layer.opacity = [0.95, 0.65, 0.32][index]
            layer.fill(Path(path), with: shading)
        }
    }

    private static func aurora(
        context: inout GraphicsContext, bounds: CGRect, columns: [WaveformColumn]
    ) {
        for index in 0..<5 {
            var upper: [CGPoint] = []
            var lower: [CGPoint] = []
            for column in columns {
                let spread = column.amplitude * 0.43 * (1 - Double(index) * 0.12)
                let x = bounds.minX + column.x * bounds.width
                upper.append(CGPoint(x: x, y: bounds.minY + (0.5 - spread) * bounds.height))
                lower.append(CGPoint(x: x, y: bounds.minY + (0.5 + spread) * bounds.height))
            }
            var path = Path()
            path.addLines(upper + lower.reversed())
            path.closeSubpath()
            var layer = context
            layer.opacity = 0.34
            layer.fill(path, with: gradient(auroraGradients[index], bounds: bounds))
            var edge = Path()
            edge.addLines(upper)
            layer.opacity = 0.6
            layer.stroke(edge, with: .color(auroraColors[index]), lineWidth: 0.6)
        }
    }

    private static func bars(
        context: inout GraphicsContext, bounds: CGRect, columns: [WaveformColumn], style: WaveformStyle
    ) {
        let spacing = bounds.width * WaveformPresentation.sampleInterval / WaveformPresentation.windowDuration
        let width = style == .fine ? min(1.4, spacing * 0.4) : spacing * 0.58
        var path = Path()
        for column in columns {
            let height = max(1.5, column.amplitude * bounds.height * 0.86)
            let rect = CGRect(
                x: bounds.minX + column.x * bounds.width - width / 2,
                y: bounds.midY - height / 2, width: width, height: height
            )
            path.addRoundedRect(in: rect, cornerSize: CGSize(width: width / 2, height: width / 2))
        }
        context.fill(path, with: style == .monochrome ? .color(.primary) : gradient(
            style == .rainbow ? rainbowGradient : fineGradient, bounds: bounds
        ))
    }
}

struct WaveformTimeAxis: View {
    var body: some View {
        HStack {
            Text("6s ago")
            Spacer()
            Text("Now")
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .accessibilityHidden(true)
    }
}

struct WaveformVisibilityObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: Observer, context: Context) {
        view.onChange = onChange
        view.updateVisibility()
    }

    static func dismantleNSView(_ view: Observer, coordinator: ()) {
        NotificationCenter.default.removeObserver(view)
    }

    final class Observer: NSView {
        var onChange: ((Bool) -> Void)?
        private var lastVisible = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                center.addObserver(self, selector: #selector(recheck(_:)),
                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
                if let clip = enclosingScrollView?.contentView {
                    center.addObserver(self, selector: #selector(recheck(_:)),
                                       name: NSView.boundsDidChangeNotification, object: clip)
                }
            }
            updateVisibility()
        }

        override func layout() {
            super.layout()
            updateVisibility()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            updateVisibility()
        }

        @objc private func recheck(_ notification: Notification) { updateVisibility() }

        func updateVisibility() {
            let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
                && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
            guard visible != lastVisible else { return }
            lastVisible = visible
            DispatchQueue.main.async { [weak self] in self?.onChange?(visible) }
        }
    }
}
