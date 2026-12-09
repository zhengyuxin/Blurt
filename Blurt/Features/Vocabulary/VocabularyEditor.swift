import BlurtCore
import SwiftUI

struct VocabularyEditor: View {
    @Bindable var model: BlurtModel
    let entry: VocabularyEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var term: String
    @State private var aliases: String
    @State private var isEnabled: Bool
    @State private var isSaving = false

    init(model: BlurtModel, entry: VocabularyEntry?) {
        self.model = model
        self.entry = entry
        _term = State(initialValue: entry?.term ?? "")
        _aliases = State(initialValue: entry?.recognitionAliases.joined(separator: "\n") ?? "")
        _isEnabled = State(initialValue: entry?.isEnabled ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(entry == nil ? "Add a personal term" : "Edit personal term").font(.title2.bold())
            Form {
                TextField("Canonical term", text: $term, prompt: Text("CrashLoopBackOff"))
                    .accessibilityIdentifier("vocabularyTerm")
                Toggle("Enabled for recognition context", isOn: $isEnabled)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Observed recognition mistakes (one per line)")
                    TextEditor(text: $aliases).frame(height: 100).border(Color.secondary.opacity(0.3))
                        .accessibilityIdentifier("recognitionAliases")
                    Text("Observations are not automatic replacement rules. Personal words take priority over pack words.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.errorMessage { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(isSaving)
                Button("Save") {
                    isSaving = true
                    let observations = aliases.split(whereSeparator: \.isNewline)
                        .map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    let value = VocabularyEntry(
                        term: term.trimmingCharacters(in: .whitespacesAndNewlines),
                        recognitionAliases: observations, isEnabled: isEnabled, id: entry?.id ?? UUID()
                    )
                    Task {
                        if await model.saveVocabulary(value) { dismiss() }
                        isSaving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("saveVocabulary")
            }
        }
        .padding(24).frame(width: 520).interactiveDismissDisabled(isSaving)
    }
}
