import SwiftUI
import Foundation
import BlurtCore
import BlurtSpeech

struct SpeechModelsView: View {
    @Bindable var model: BlurtModel
    @State private var inventory: [LocalSpeechEngine: SpeechAvailability] = [:]
    @State private var isChecking = false
    @State private var queryGeneration = UUID()
    @State private var inventoryLocale: String?

    private var refreshKey: String {
        "\(model.localeIdentifier)|\(model.engine.rawValue)|\(model.isPreparingModels)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 6) {
                Text("Model library").font(.headline)
                SettingsInfoButton(title: "Model library", message: "Choose an Apple system model or a native Qwen / MLX candidate. Model downloads are explicit; transcription stays on this Mac.\n\nApple models use native live results. Qwen previews run after 1, 2, 4, 6 and 8 seconds, then every 4 seconds until 32 seconds and every 6 seconds afterward. One preview runs at a time; preparation and inference can add delay. Release stops preview work before final recognition of all recorded audio.")
            }

            ForEach(LocalSpeechEngine.allCases) { engine in
                let availability = inventoryLocale == model.localeIdentifier ? inventory[engine] : nil
                Group {
                    VStack(alignment: .leading, spacing: 12) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 10) {
                                LabeledContent("Provider", value: engine.providerName)
                                LabeledContent("Language", value: availability?.localeIdentifier ?? model.localeIdentifier)
                                LabeledContent("Assets", value: availability?.description ?? (isChecking ? "Checking..." : "Not checked"))
                                if let qwenModel = engine.qwenModel {
                                    LabeledContent(
                                        "Download size",
                                        value: ByteCountFormatter.string(
                                            fromByteCount: qwenModel.definition.downloadBytes, countStyle: .file
                                        )
                                    )
                                }
                            }
                            .padding(.top, 8)
                        } label: {
                            HStack {
                                HStack(spacing: 6) {
                                    Text(engine.modelName).font(.headline)
                                    SettingsInfoButton(title: engine.modelName, message: modelInformation(engine))
                                }
                                Spacer()
                                if model.engine == engine {
                                    Label("Selected", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .accessibilityIdentifier("model-details-\(engine.rawValue)")

                        if model.engine == engine && model.isPreparingModels {
                            if let progress = model.modelProgress {
                                ProgressView(value: progress)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            Button("Cancel preparation request") {
                                model.cancelModelPreparation()
                            }
                        } else {
                            HStack {
                                Button(model.engine == engine ? "Selected" : "Use this model") {
                                    model.setEngine(engine)
                                }
                                .disabled(model.engine == engine || model.isBusy || model.isPreparingModels || isChecking)

                                Button(availability?.isReady == true
                                       ? (engine.qwenModel == nil ? "Assets installed" : "Verify / prepare")
                                       : "Use and download / prepare") {
                                    Task {
                                        model.setEngine(engine)
                                        await model.prepareModels()
                                        await reloadInventory()
                                    }
                                }
                                .disabled(model.isBusy || model.isPreparingModels || isChecking
                                          || (availability?.isReady == true && engine.qwenModel == nil)
                                          || availability?.state == .unsupported)
                            }
                        }
                    }
                    .padding(14)
                    .blurtCard(selected: model.engine == engine)
                }
            }

            Button("Refresh model availability") {
                Task {
                    await model.refreshAvailability()
                    await reloadInventory()
                }
            }
            .disabled(isChecking || model.isPreparingModels || model.isBusy)
        }
        .task(id: refreshKey) {
            guard !model.isPreparingModels else { return }
            await reloadInventory()
        }
    }

    private func modelInformation(_ engine: LocalSpeechEngine) -> String {
        var details = [
            engine.detail, engine.modelIdentifier, engine.modelRevisionDescription,
            "Vocabulary context: \(engine.supportsVocabulary ? (engine.qwenModel == nil ? "Up to 100 hints per recording; saved vocabulary is not capped." : "8 KiB per recording; no 100-term count limit.") : "Not supported by this interface").",
            "Downloads occur only after an explicit preparation action. Apple assets are shared and managed by macOS. Cancelling does not claim that already-installed files were removed."
        ]
        if let qwenModel = engine.qwenModel {
            details.append("Repository: \(qwenModel.definition.repository). 4-bit MLX community conversion. Downloads are checked against a pinned file manifest. This is not a recognition-quality or memory-budget qualification.")
        }
        return details.joined(separator: "\n\n")
    }

    private func reloadInventory() async {
        guard !model.isTesting else { return }
        let generation = UUID()
        queryGeneration = generation
        isChecking = true
        inventory = [:]
        let locale = model.localeIdentifier
        inventoryLocale = locale
        defer {
            if queryGeneration == generation { isChecking = false }
        }
        let results = await withTaskGroup(of: (LocalSpeechEngine, SpeechAvailability).self) { group in
            for engine in LocalSpeechEngine.allCases {
                group.addTask {
                    let state = await model.modelAvailability(for: engine, localeIdentifier: locale)
                    return (engine, state)
                }
            }
            var collected: [LocalSpeechEngine: SpeechAvailability] = [:]
            for await (engine, state) in group {
                collected[engine] = state
            }
            return collected
        }
        guard !Task.isCancelled, queryGeneration == generation, model.localeIdentifier == locale else { return }
        inventory = results
    }
}

struct SelectedSpeechModel: View {
    @Bindable var model: BlurtModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                modelLabel
                Spacer(minLength: 0)
                availability
            }
            VStack(alignment: .leading, spacing: 8) {
                modelLabel
                availability
            }
        }
    }

    private var modelLabel: some View {
        HStack(spacing: 6) {
            Text(model.selectedModelName)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Current model: \(model.selectedModelName)")
                .accessibilityIdentifier("currentSpeechModel")
            SettingsInfoButton(title: "Speech model", message: "\(model.selectedModelName)\nLanguage: \(model.resolvedModelLocale ?? model.localeIdentifier)\nResources: \(model.modelsReady ? "Installed" : model.modelStatus)\n\n\(model.engine.modelRevisionDescription)")
        }
    }

    private var availability: some View {
        Label(
            "\(model.modelsReady ? "Ready" : "Setup required") · \(model.resolvedModelLocale ?? model.localeIdentifier)",
            systemImage: model.modelsReady ? "checkmark.circle" : "exclamationmark.circle"
        )
        .font(.caption)
        .foregroundStyle(model.modelsReady ? Color.secondary : Color.orange)
        .fixedSize()
    }
}
