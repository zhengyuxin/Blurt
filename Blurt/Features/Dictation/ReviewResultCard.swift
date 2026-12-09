import BlurtCore
import SwiftUI

struct ReviewResultCard<Details: View>: View {
    @Bindable var review: TranscriptReview
    let title: String
    var symbol = "text.alignleft"
    var isBusy = false
    var canInsert = false
    var copyTitle = "Copy"
    var editorIdentifier = ""
    var copyIdentifier = ""
    var insertIdentifier = ""
    var onCopy: @MainActor () -> Void
    var onInsert: (@MainActor () -> Void)?
    var onDismiss: (@MainActor () -> Void)?
    var canDismiss = true
    var isSelected = false
    var onSelect: (@MainActor @Sendable () -> Void)?
    @ViewBuilder var details: () -> Details
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let onSelect {
                    Button(action: onSelect) {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            Label(title, systemImage: symbol)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("Select \(title) for double-tap insertion")
                    .accessibilityLabel("Select \(title) for insertion")
                } else {
                    Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 8)
                if review.isCurrentTextCopied {
                    Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
                Button { showsDetails.toggle() } label: {
                    Label("Details", systemImage: "info.circle").labelStyle(.iconOnly)
                }
                .help("Details and usage")
                .popover(isPresented: $showsDetails) {
                    VStack(alignment: .leading, spacing: 10, content: details)
                        .font(.callout)
                        .padding(16)
                        .frame(width: 340, alignment: .leading)
                }
                Menu {
                    Button("Restore original") { review.restoreOriginal() }
                        .disabled(isBusy || !review.hasEdits)
                    if let onDismiss {
                        Button("Dismiss result", role: .destructive, action: onDismiss)
                            .disabled(isBusy || !canDismiss)
                    }
                } label: {
                    Label("More actions", systemImage: "ellipsis").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Restore or dismiss")
            }

            Text(review.text.isEmpty ? " " : review.text + "\n")
                .font(.body)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .frame(minHeight: 40)
                .hidden()
                .accessibilityHidden(true)
                .overlay {
                    TextEditor(text: $review.text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .disabled(isBusy)
                        .accessibilityLabel("\(title) text")
                        .accessibilityIdentifier(editorIdentifier)
                }

            HStack(spacing: 14) {
                Button(action: onCopy) {
                    Label(copyTitle, systemImage: "doc.on.doc").labelStyle(.iconOnly)
                }
                .disabled(isBusy || !review.canCopy)
                .help(copyTitle)
                .accessibilityIdentifier(copyIdentifier)
                if let onInsert, canInsert {
                    Button(action: onInsert) {
                        Label("Insert", systemImage: "arrow.right.to.line").labelStyle(.iconOnly)
                    }
                    .disabled(isBusy)
                    .help("Insert into the original editor without sending")
                    .accessibilityIdentifier(insertIdentifier)
                }
                Spacer(minLength: 0)
                if !review.canCopy {
                    Text("Cleared").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(12)
        .blurtCard(selected: isSelected)
    }
}
