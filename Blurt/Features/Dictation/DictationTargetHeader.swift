import AppKit
import BlurtCore
import SwiftUI

struct DictationTargetPresentation {
    enum Status {
        case bound, preparing, pasteRequested, copyOnly, unavailable

        var title: String {
            switch self {
            case .bound: "Bound"
            case .preparing: "Preparing paste"
            case .pasteRequested: "Check app"
            case .copyOnly: "Copy only"
            case .unavailable: "Unavailable"
            }
        }
    }

    let application: DictationApplication?
    let status: Status
    let warning: String?

    @MainActor
    init(model: BlurtModel) {
        let insertion = model.reviewedInsertion
        let target = insertion.target
        application = target.flatMap {
            DictationApplication(bundleIdentifier: $0.bundleIdentifier, applicationName: $0.applicationName)
        } ?? model.dictationApplication
        switch insertion.phase {
        case .pasteRequested:
            status = .pasteRequested
        case .blocked:
            status = .unavailable
        case .available, .preparing, .posting:
            if let target, model.supportsReviewInsertion,
               model.insertionAccess(for: target.bundleIdentifier) == .allowed {
                status = insertion.isInProgress ? .preparing : .bound
            } else {
                status = .unavailable
            }
        case .unavailable:
            if let application, model.supportsReviewInsertion,
               model.insertionAccess(for: application.bundleIdentifier) == .allowed {
                status = .unavailable
            } else {
                status = .copyOnly
            }
        }
        warning = status == .unavailable || status == .pasteRequested ? insertion.message : nil
    }

    var title: String {
        guard application != nil else { return "Result stays in Blurt" }
        switch status {
        case .bound, .preparing: return "Insert target"
        case .pasteRequested: return "Paste requested in"
        case .copyOnly: return "Source application"
        case .unavailable: return "Original application"
        }
    }
}

struct DictationTargetHeader: View {
    @Bindable var model: BlurtModel

    var body: some View {
        let presentation = DictationTargetPresentation(model: model)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ApplicationIcon(
                    bundleIdentifier: presentation.application?.bundleIdentifier, size: 32,
                    fallbackSymbol: presentation.application == nil ? "doc.on.clipboard" : "app"
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(presentation.title).font(.caption).foregroundStyle(.secondary)
                    Text(presentation.application?.applicationName ?? "No insertion target")
                        .font(.headline)
                        .lineLimit(1)
                        .help(presentation.application?.applicationName ?? "No insertion target")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("dictationTargetApplication")
                Spacer(minLength: 4)
                Text(presentation.status.title)
                    .font(.caption)
                    .foregroundStyle(presentation.status == .unavailable ? Color.orange : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        (presentation.status == .unavailable ? Color.orange : Color.secondary).opacity(0.08),
                        in: Capsule()
                    )
                    .fixedSize()
                    .accessibilityIdentifier("dictationTargetState")
                SettingsInfoButton(title: "Insertion target", message: "This app is captured when dictation begins; it does not follow the foreground application. Switching to another app invalidates the target. Insert requests one paste only after review and never sends Enter or confirms delivery. Window mode cannot check the field, caret or selection. Keep the editing position unchanged; a selection may be replaced. If no target is available, use Copy.")
            }
            if let warning = presentation.warning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(presentation.status == .unavailable ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(BlurtStyle.surface)
    }
}
