import BlurtCore
import SwiftUI

struct ApplicationInsertionSettings: View {
    @Bindable var model: BlurtModel
    @State private var pendingRule: InsertionApplicationRule?
    @State private var confirmingReset = false
    @State private var expanded = false

    init(model: BlurtModel, initiallyExpanded: Bool = false) {
        self.model = model
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        SettingsGroup("Application rules", footer: "The default applies to ordinary applications without an override. Per-app choices take priority. Terminal applications and Teams remain Copy-only until explicitly enabled; system authentication processes cannot be enabled.") {
            VStack(alignment: .leading, spacing: 0) {
                if let error = model.insertionApplicationRulesError {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                }
                SettingsRow("Default application rule") {
                    Picker("Default application rule", selection: Binding(
                        get: { model.defaultInsertionRule },
                        set: { model.setDefaultInsertionRule($0) }
                    )) {
                        ForEach(InsertionApplicationDefault.allCases, id: \.self) { rule in
                            Text(rule.title).tag(rule)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180, alignment: .trailing)
                    .disabled(model.isBusy || model.insertionApplicationRulesError != nil)
                    .accessibilityIdentifier("defaultInsertionRule")
                }
                SettingsSeparator()
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.insertionApplications) { application in
                            ApplicationInsertionRuleRow(
                                rule: application,
                                disabled: model.isBusy || model.insertionApplicationRulesError != nil,
                                defaultRule: model.defaultInsertionRule,
                                horizontalInset: 0
                            ) { mode in
                                let rule = InsertionApplicationRule(
                                    bundleIdentifier: application.bundleIdentifier,
                                    applicationName: application.applicationName, mode: mode
                                )
                                let next = InsertionApplicationPolicy.access(
                                    bundleIdentifier: rule.bundleIdentifier, mode: mode,
                                    defaultRule: model.defaultInsertionRule
                                )
                                if next == .allowed, model.insertionAccess(for: rule.bundleIdentifier) != .allowed {
                                    pendingRule = rule
                                } else {
                                    model.setInsertionApplicationRule(rule, confirmed: false)
                                }
                            }
                            SettingsSeparator(inset: 0)
                        }
                        HStack {
                            Button("Refresh applications") { model.refreshInsertionApplications() }
                            Spacer()
                            Button("Reset rules") { confirmingReset = true }
                                .disabled(model.isBusy)
                        }
                        .controlSize(.small)
                        .padding(.top, 12)
                        Text("Window mode cannot identify individual fields. Use ordinary text inputs, not passwords or command consoles. Terminals have an execution-risk warning; Teams retains the earlier separate opt-in scope. System authentication processes cannot be enabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 10)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Per-app rules")
                }
                .padding(14)
                .accessibilityIdentifier("applicationRulesDisclosure")
            }
        }
        .font(.callout)
        .onAppear { model.refreshInsertionApplications() }
        .confirmationDialog(
            "Allow insertion into \(pendingRule?.applicationName ?? "this application")?",
            isPresented: Binding(
                get: { pendingRule != nil },
                set: { if !$0 { pendingRule = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let rule = pendingRule {
                Button("Allow Insert") {
                    model.setInsertionApplicationRule(rule, confirmed: true)
                    pendingRule = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingRule = nil }
        } message: {
            if let rule = pendingRule, InsertionApplicationPolicy.requiresExtraWarning(rule.bundleIdentifier) {
                Text("Higher-risk application: pasted newlines may execute commands or submit input even though Blurt does not press Enter. Window mode cannot distinguish a shell, console or message composer. Enable only for an intended input surface you will verify yourself. Insert also replaces the clipboard.")
            } else if let rule = pendingRule,
                      InsertionApplicationPolicy.defaultRestriction(rule.bundleIdentifier) == .priorTeamsScope {
                Text("Teams starts Copy-only because it was previously limited to read-only testing, not because macOS prohibits paste. Enabling permits your explicit Insert click; it does not enable automatic sending or qualify every Teams control. Use the intended message composer and check the result. The clipboard will be replaced.")
            } else {
                Text("Insert replaces the clipboard and requests one paste in the original frontmost window. Its field, caret, selection and document are not verified. Keep them unchanged, use an ordinary text input, and check the result; compatibility has not been confirmed for every application.")
            }
        }
        .alert("Reset application rules?", isPresented: $confirmingReset) {
            Button("Reset to defaults") { model.resetInsertionApplicationRules(confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your application overrides and restores the default application rule to Insert. Terminal applications and Teams will be Copy-only. No history or vocabulary is removed.")
        }
    }
}

struct ApplicationInsertionRuleRow: View {
    let rule: InsertionApplicationRule
    let disabled: Bool
    var defaultRule: InsertionApplicationDefault = .insert
    var horizontalInset: CGFloat = 14
    let onSelect: @MainActor @Sendable (InsertionApplicationMode) -> Void

    var body: some View {
        SettingsRow(
            rule.applicationName, detail: rule.bundleIdentifier,
            applicationBundleIdentifier: rule.bundleIdentifier, horizontalInset: horizontalInset
        ) {
            Picker("Insertion for \(rule.applicationName)", selection: Binding(
                get: { rule.mode }, set: onSelect
            )) {
                ForEach(InsertionApplicationMode.allCases, id: \.self) { mode in
                    Text(mode == .defaultRule ? defaultTitle : mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: 180, alignment: .trailing)
            .disabled(disabled || InsertionApplicationPolicy.access(
                bundleIdentifier: rule.bundleIdentifier, mode: .allow
            ) == .prohibited)
        }
    }

    private var defaultTitle: String {
        InsertionApplicationPolicy.access(
            bundleIdentifier: rule.bundleIdentifier, mode: .defaultRule, defaultRule: defaultRule
        ) == .allowed
            ? "Default: Insert" : "Default: Copy only"
    }
}
