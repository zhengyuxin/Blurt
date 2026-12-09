import AppKit
import BlurtCore
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case shortcuts = "Shortcuts"
    case speech = "Speech & Models"
    case translation = "Translation & Polish"
    case output = "Output & Apps"
    case appearance = "Appearance"
    case permissions = "Permissions & Privacy"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .shortcuts: "keyboard"
        case .speech: "waveform"
        case .translation: "character.bubble"
        case .output: "arrow.up.forward.app"
        case .appearance: "paintbrush"
        case .permissions: "hand.raised"
        }
    }

    var subtitle: String {
        switch self {
        case .shortcuts: "Choose the keys that start recording and insert reviewed results."
        case .speech: "Choose the recognition language and manage local speech models."
        case .translation: "Configure optional Azure translation and bilingual polishing."
        case .output: "Choose default output and control insertion for each application."
        case .appearance: "Choose the dictation window's placement and recording waveform."
        case .permissions: "Review macOS access and how Blurt handles your data."
        }
    }
}

struct BlurtSettingsView: View {
    @Bindable var model: BlurtModel
    let page: SettingsPage

    var body: some View {
        detail
        .background(BlurtStyle.canvas)
        .buttonStyle(BlurtButtonStyle())
        .controlSize(.regular)
        .navigationTitle(page.rawValue)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SettingsInfoButton(title: page.rawValue, message: page.subtitle)
            }
        }
        .onAppear { model.refreshPermissionStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissionStatus()
        }
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsFeedback(model: model)
                SettingsPane(model: model, page: page)
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsFeedback: View {
    @Bindable var model: BlurtModel

    var body: some View {
        if let error = model.errorMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error).textSelection(.enabled)
                Spacer(minLength: 0)
                Button("Dismiss") { model.dismissError() }
            }
            .font(.callout)
            .padding(14)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityIdentifier("settingsError")
        }
        if let notice = model.notice {
            Label(notice, systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityIdentifier("settingsNotice")
        }
    }
}
