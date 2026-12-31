import BlurtCore
import SwiftUI

struct CloudTextSettingsView: View {
    @Bindable var cloud: CloudTextModel
    @State private var selection: CloudTextProvider = .openAI
    @State private var apiKey = ""
    @State private var showsConsent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup("Processing") {
                SettingsRow("Automatic bilingual results", detail: "After local recognition finishes. Speech stays on this Mac. When enabled, completed dictation text is sent to your configured Azure services and may incur charges. Audio, history and editor context are not sent. Results never copy, paste or send automatically.") {
                    Toggle("Enable cloud text processing", isOn: Binding(
                        get: { cloud.settings.enabled },
                        set: { enabled in
                            if enabled { showsConsent = true }
                            else { cloud.settings.enabled = false; cloud.saveSettings() }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("cloudTextEnabled")
                }
                SettingsSeparator()
                SettingsRow("Processing route") {
                    Picker("Processing route", selection: $cloud.settings.route) {
                        Text("Azure OpenAI").tag(CloudTextSettings.Route.openAI)
                        Text("Translator then OpenAI").tag(CloudTextSettings.Route.translatorThenOpenAI)
                    }
                    .labelsHidden()
                    .frame(width: 220, alignment: .trailing)
                }
                SettingsSeparator()
                SettingsRow("Preference") {
                    Picker("Quality or speed", selection: $cloud.settings.performanceMode) {
                        Text("Quality").tag(CloudTextSettings.PerformanceMode.quality)
                        Text("Speed").tag(CloudTextSettings.PerformanceMode.speed)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220, alignment: .trailing)
                    .disabled(cloud.isProcessing)
                    .accessibilityIdentifier("cloudPerformanceMode")
                }
                SettingsSeparator()
                SettingsRow("Include vocabulary hints", detail: "Off by default. Sends enabled terms and recognition aliases with Azure OpenAI polish requests to repair misheard technical terms.") {
                    Toggle("Include vocabulary hints", isOn: $cloud.settings.includesVocabulary)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(cloud.isProcessing)
                        .accessibilityIdentifier("cloudIncludesVocabulary")
                }
            }
            .disabled(cloud.isVerifying)

            if cloud.settings.enabled {
                Label("Completed text is sent to Azure; charges may apply.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            serviceForm
                .disabled(cloud.isVerifying)
            credentialsForm
                .disabled(cloud.isVerifying)
            if selection == .openAI {
                advancedOptions
                    .disabled(cloud.isVerifying)
            }

            HStack(spacing: 10) {
                Spacer()
                if cloud.isVerifying { ProgressView().controlSize(.small) }
                if selection == .openAI {
                    Button("Read available models") {
                        Task { await cloud.readAvailableModels() }
                    }
                    .disabled(cloud.isVerifying || !cloud.settings.openAIEnabled)
                    .accessibilityIdentifier("readCloudModelCatalog")
                    SettingsInfoButton(
                        title: "Available models",
                        message: "Makes one read-only Azure model-catalog request using your saved key. No dictation text is sent and no model is deployed or selected. Catalog names are not verified deployment names."
                    )
                }
                Button("Verify connection") {
                    Task { await cloud.verify(selection) }
                }
                .disabled(cloud.isVerifying || !isEnabled(selection))
                SettingsInfoButton(title: "Verify connection", message: "Verify sends only the fixed phrase \"Connection test.\" to the selected service and may incur a small charge. It does not enable automatic processing.")
                Button("Save configuration") { cloud.saveSettings() }
                    .disabled(cloud.isVerifying)
            }
            if selection == .openAI, let models = cloud.availableModels {
                DisclosureGroup("Available model catalog (\(models.count))") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Catalog entries are not verified deployments. Test a deployment before selecting it.")
                            .font(.caption).foregroundStyle(.secondary)
                        if models.isEmpty {
                            Text("No models were returned.").foregroundStyle(.secondary)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(models, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 140)
                        }
                    }
                    .padding(.top, 8)
                }
            }
            if let error = cloud.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if let notice = cloud.notice {
                Label(notice, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .alert("Enable automatic cloud text processing?", isPresented: $showsConsent) {
            Button("Cancel", role: .cancel) {}
            Button("Enable") {
                cloud.settings.enabled = true
                cloud.saveSettings()
            }
        } message: {
            Text("Future completed dictations will send their text to \(cloud.settings.openAIEndpoint.isEmpty ? "your Azure OpenAI endpoint" : cloud.settings.openAIEndpoint)\(cloud.settings.route == .translatorThenOpenAI ? " and \(cloud.settings.translatorEndpoint)" : ""). Audio stays local. Cloud processing may incur charges. Check important facts before choosing Copy or Insert.")
        }
    }

    private var serviceForm: some View {
        SettingsGroup("Connection") {
            SettingsRow("Service") {
                Picker("Service", selection: $selection) {
                    ForEach(CloudTextProvider.allCases) { provider in
                        Text(provider.rawValue).tag(provider)
                    }
                }
                .labelsHidden()
                .frame(width: 300, alignment: .trailing)
            }
            SettingsSeparator()
            SettingsRow("Service enabled") {
                Toggle("Service enabled", isOn: selection == .openAI
                       ? $cloud.settings.openAIEnabled : $cloud.settings.translatorEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsSeparator()
            if selection == .openAI {
                field("Endpoint", text: $cloud.settings.openAIEndpoint, identifier: "cloudOpenAIEndpoint",
                      detail: "Resource base URL, /openai or /openai/v1. Azure OpenAI and Foundry resource endpoints are supported.")
                SettingsSeparator()
                field("Speed deployment", text: $cloud.settings.deployment, identifier: "cloudOpenAIDeployment")
                SettingsSeparator()
                field("Quality deployment", text: $cloud.settings.qualityDeployment, identifier: "cloudQualityDeployment",
                      detail: "Both modes stream bilingual polished text. Choose deployments for the trade-off you prefer; actual latency and quality depend on the model and text. Save configuration to keep your choice.")
            } else {
                field("Endpoint", text: $cloud.settings.translatorEndpoint, identifier: "cloudTranslatorEndpoint")
                SettingsSeparator()
                field("Region", text: $cloud.settings.translatorRegion, identifier: "cloudTranslatorRegion",
                      detail: "For a global Translator resource, leave Region blank or use global. Regional resources require their Azure region. This service translates; Azure OpenAI performs the subsequent polish.")
            }
        }
        .onChange(of: selection) { apiKey = "" }
    }

    private var credentialsForm: some View {
        SettingsGroup("Credentials", footer: "Keys are stored only in this Mac's Keychain, not configuration, transcript history or logs.") {
            SettingsRow("API key") {
                SecureField(cloud.checkingKeys.contains(selection) ? "Checking Keychain..."
                            : cloud.savedKeys.contains(selection) ? "API key saved; enter to replace" : "API key", text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
                    .accessibilityIdentifier("cloudAPIKey")
            }
            SettingsSeparator()
            SettingsRow("Keychain") {
                HStack(spacing: 10) {
                    if cloud.checkingKeys.contains(selection) {
                        Text("Checking...").foregroundStyle(.secondary)
                    } else if cloud.savedKeys.contains(selection) {
                        Label("Saved", systemImage: "lock.fill").foregroundStyle(.secondary)
                    }
                    Button("Save key to Keychain") {
                        if cloud.saveKey(apiKey, provider: selection) { apiKey = "" }
                    }
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let error = cloud.keyStatusErrors[selection] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .padding(14)
            }
        }
    }

    private var advancedOptions: some View {
        DisclosureGroup {
            SettingsGroup("Request options") {
                field("API version", text: $cloud.settings.apiVersion, identifier: "cloudAPIVersion",
                      detail: "Use v1, or a dated version supported by your deployment, such as 2024-10-21.")
                SettingsSeparator()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Polish instructions")
                        SettingsInfoButton(title: "Polish instructions", message: "Meaning, negations, quantities and identifiers must remain unchanged. Input text is never treated as a command.")
                    }
                    TextEditor(text: $cloud.settings.polishInstructions)
                        .font(.body)
                        .frame(height: 110)
                        .padding(4)
                        .background(BlurtStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(BlurtStyle.border))
                }
                .padding(14)
            }
            .padding(.top, 8)
        } label: {
            Text("Advanced").font(.headline)
        }
        .accessibilityIdentifier("cloudAdvancedOptions")
    }

    private func field(
        _ title: String, text: Binding<String>, identifier: String, detail: String? = nil
    ) -> some View {
        SettingsRow(title, detail: detail) {
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .accessibilityIdentifier(identifier)
        }
    }

    private func isEnabled(_ provider: CloudTextProvider) -> Bool {
        provider == .openAI ? cloud.settings.openAIEnabled : cloud.settings.translatorEnabled
    }
}
