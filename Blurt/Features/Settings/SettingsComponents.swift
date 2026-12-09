import SwiftUI

struct SettingsInfoButton: View {
    let title: String
    let message: String
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12))
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("More information about \(title)")
        .accessibilityIdentifier("settings-info-\(title)")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(16)
            .frame(width: 300, alignment: .leading)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    let footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let footer {
                    SettingsInfoButton(title: title, message: footer)
                }
            }
            .padding(.horizontal, 2)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .blurtCard()
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let detail: String?
    let applicationBundleIdentifier: String?
    let horizontalInset: CGFloat
    @ViewBuilder let content: Content

    init(
        _ title: String, detail: String? = nil, applicationBundleIdentifier: String? = nil,
        horizontalInset: CGFloat = 14,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.detail = detail
        self.applicationBundleIdentifier = applicationBundleIdentifier
        self.horizontalInset = horizontalInset
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                label.frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                content.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                label
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .padding(.horizontal, horizontalInset)
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let applicationBundleIdentifier {
                ApplicationIcon(bundleIdentifier: applicationBundleIdentifier)
            }
            Text(title)
                .lineLimit(applicationBundleIdentifier == nil ? nil : 1)
            if let detail {
                SettingsInfoButton(title: title, message: detail)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsSeparator: View {
    var inset: CGFloat = 14
    var body: some View {
        Rectangle().fill(BlurtStyle.separator).frame(height: 0.5).padding(.horizontal, inset)
    }
}

struct SettingsAccessStatus: View {
    let allowed: Bool

    var body: some View {
        Label(
            allowed ? "Allowed" : "Required",
            systemImage: allowed ? "checkmark.circle.fill" : "exclamationmark.circle"
        )
        .font(.callout)
        .foregroundStyle(allowed ? Color.secondary : Color.orange)
    }
}
