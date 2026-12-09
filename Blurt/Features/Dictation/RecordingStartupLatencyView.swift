import BlurtCore
import Foundation
import SwiftUI

struct RecordingStartupLatencyView: View {
    let timing: RecordingStartupTiming?
    let isStarting: Bool
    let unavailable: Bool

    var body: some View {
        if let timing, let total = timing.totalMilliseconds {
            HStack(spacing: 6) {
                Text("\(origin(timing)) → recording: \(milliseconds(total)) ms")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("recordingStartupLatency")
                SettingsInfoButton(title: "Recording startup", message: details(timing))
            }
        } else if unavailable {
            Text("Startup timing unavailable").font(.caption).foregroundStyle(.secondary)
        } else if isStarting {
            Text("\(origin(timing)) → recording: measuring…")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func origin(_ timing: RecordingStartupTiming?) -> String {
        timing?.pressedAt == nil ? "Start" : "Key"
    }

    private func milliseconds(_ value: Double) -> String { String(format: "%.0f", value) }

    private func details(_ timing: RecordingStartupTiming) -> String {
        let activation = timing.activationMilliseconds.map {
            "Key / activation: \(milliseconds($0)) ms (hold detection and event scheduling).\n"
        } ?? ""
        let setup = timing.captureSetupMilliseconds.map {
            "Capture setup: \(milliseconds($0)) ms (application setup, hardware startup and stabilization).\n\n"
        } ?? ""
        return activation + setup
            + (timing.pressedAt == nil ? "Measured from the on-screen start action."
               : "Measured from the original system key-down event, including queued event time.")
            + " Ends at the first audio frame kept in the recording (including audio retained during the stability check), not when the window appears or redraws. Recognition and translation time are excluded. This value stays until the next start attempt."
    }
}
