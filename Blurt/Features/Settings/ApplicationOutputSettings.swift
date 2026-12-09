import BlurtCore
import SwiftUI

struct ApplicationOutputSettings: View {
    @Bindable var model: BlurtModel
    @State private var expanded = false
    @State private var confirmsReset = false

    init(model: BlurtModel, initiallyExpanded: Bool = false) {
        self.model = model
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 0) {
                if let error = model.applicationOutputPreferencesError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                ForEach(model.applicationOutputPreferences) { preference in
                    ApplicationOutputPreferenceRow(preference: preference, onChange: {
                        model.setApplicationOutputPreference(.init(application: preference.application, variant: $0))
                    }, onReset: {
                        model.resetApplicationOutputPreferences(bundleIdentifier: preference.id)
                    })
                    SettingsSeparator(inset: 0)
                }
                if !model.applicationOutputPreferences.isEmpty || model.applicationOutputPreferencesError != nil {
                    HStack {
                        Spacer()
                        Button("Reset all per-app defaults") { confirmsReset = true }
                    }
                    .padding(.top, 12)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Text("Per-app defaults")
                SettingsInfoButton(title: "Per-app defaults", message: "Selecting a result card or switching Polish remembers the output for the app where dictation started. Unlisted apps use Default Insert. Cloud processing and insertion permissions do not change.")
            }
        }
        .padding(14)
        .disabled(model.isBusy)
        .confirmationDialog("Reset all per-app output choices?", isPresented: $confirmsReset) {
            Button("Reset all", role: .destructive) { model.resetApplicationOutputPreferences() }
        } message: {
            Text("Future dictations will use Default Insert until you select a different output in each app.")
        }
    }
}

struct ApplicationOutputPreferenceRow: View {
    let preference: ApplicationOutputPreference
    let onChange: (DictationResultVariant) -> Void
    let onReset: () -> Void

    var body: some View {
        HStack {
            ApplicationIcon(bundleIdentifier: preference.id)
            Text(preference.application.applicationName)
                .lineLimit(1).help(preference.id)
            Spacer(minLength: 8)
            Picker("Output for \(preference.application.applicationName)", selection: Binding(
                get: { preference.variant }, set: onChange
            )) {
                ForEach(DictationResultVariant.allCases, id: \.self) { variant in
                    Text(variant.preferenceTitle).tag(variant)
                }
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .labelsHidden().frame(width: 190, alignment: .trailing)
            Button("Reset", action: onReset)
                .help("Use the global default for this app's next dictation.")
        }
    }
}
