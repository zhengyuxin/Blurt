import BlurtCore
import SwiftUI

struct WaveformSettings: View {
    @Bindable var model: BlurtModel

    static let previewHistory: WaveformHistory = {
        var history = WaveformHistory()
        for index in 0..<WaveformHistory.capacity {
            let x = Double(index) / Double(WaveformHistory.capacity - 1)
            history.append(0.12 + 0.82 * abs(sin(x * .pi * 3)) * (0.7 + 0.3 * cos(x * .pi * 11)))
        }
        return history
    }()

    var body: some View {
        SettingsGroup("Recording waveform", footer: "Static preview. Time runs left to right across the last 6 seconds; height is the recorded volume, not frequency. New readings enter on the right. Silence adds flat history. Motion pauses offscreen and respects Reduce Motion.") {
            SettingsRow("Style") {
                Picker("Recording waveform style", selection: Binding(
                    get: { model.waveformStyle }, set: { model.setWaveformStyle($0) }
                )) {
                    ForEach(WaveformStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .labelsHidden().frame(width: 200, alignment: .trailing)
                .accessibilityIdentifier("recordingWaveformStyle")
            }
            WaveformCanvas(style: model.waveformStyle, history: Self.previewHistory)
                .frame(height: 94)
                .padding(.horizontal, 14)
                .accessibilityLabel("Static \(model.waveformStyle.title) preview")
            WaveformTimeAxis()
                .padding([.horizontal, .bottom], 14)
        }
    }
}
