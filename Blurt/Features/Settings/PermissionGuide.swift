import AppKit
import Observation
import SwiftUI

enum PermissionGuideKind {
    case inputMonitoring
    case insertion

    var title: String {
        switch self {
        case .inputMonitoring: "Allow dictation shortcuts"
        case .insertion: "Allow reviewed insertion"
        }
    }

    var settingsPane: String {
        switch self {
        case .inputMonitoring: "Privacy_ListenEvent"
        case .insertion: "Privacy_Accessibility"
        }
    }

    var detail: String {
        switch self {
        case .inputMonitoring:
            "Drag the app below into the Input Monitoring list, then turn on its switch."
        case .insertion:
            "Drag the app below into the system access list, then turn on its switch to allow pasting reviewed text."
        }
    }
}

@MainActor
@Observable
final class PermissionGuideState {
    var authorized = false
}

@MainActor
class PermissionGuidePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                   styleMask: [.titled, .closable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PermissionGuideController: NSObject, NSWindowDelegate {
    let state = PermissionGuideState()
    private(set) var panel: NSPanel?
    private let applicationURL: URL
    private let openSettings: @MainActor (URL) -> Bool
    private let makePanel: @MainActor () -> NSPanel
    private var refresh: (@MainActor () -> Bool)?
    private var refreshTask: Task<Void, Never>?

    init(
        applicationURL: URL = Bundle.main.bundleURL,
        openSettings: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        makePanel: @escaping @MainActor () -> NSPanel = { PermissionGuidePanel() }
    ) {
        self.applicationURL = applicationURL
        self.openSettings = openSettings
        self.makePanel = makePanel
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationActivated),
            name: NSApplication.didBecomeActiveNotification, object: nil
        )
    }

    func show(
        _ kind: PermissionGuideKind,
        refresh: @escaping @MainActor () -> Bool,
        onError: (String) -> Void
    ) {
        guard applicationURL.isFileURL, applicationURL.pathExtension == "app" else {
            close()
            onError("Open the installed Blurt application to set up access. This process is not an app bundle.")
            return
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsPane)"),
              openSettings(url) else {
            close()
            onError("Could not open System Settings. Open Privacy & Security yourself, then add Blurt using the system + button.")
            return
        }
        refreshTask?.cancel()
        self.refresh = refresh
        refreshAccess()
        let window: NSPanel
        if let panel {
            window = panel
        } else {
            window = makePanel()
            window.delegate = self
            panel = window
            if let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.maxX - window.frame.width - 24, y: area.minY + 24))
            }
        }
        window.title = kind.title
        window.contentView = NSHostingView(rootView: PermissionGuideView(
            kind: kind, applicationURL: applicationURL, state: state,
            refresh: { [weak self] in self?.refreshAccess() },
            close: { [weak self] in self?.close() }
        ))
        window.orderFrontRegardless()
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.panel != nil else { return }
                if self.panel?.isVisible == true { self.refreshAccess() }
            }
        }
    }

    func refreshAccess() {
        guard let refresh else { return }
        state.authorized = refresh()
    }

    func close() {
        refreshTask?.cancel()
        refreshTask = nil
        refresh = nil
        let window = panel
        panel = nil
        window?.delegate = nil
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        panel = nil
        close()
    }

    @objc private func applicationActivated() {
        guard panel != nil else { return }
        refreshAccess()
    }
}

struct PermissionGuideView: View {
    let kind: PermissionGuideKind
    let applicationURL: URL
    let state: PermissionGuideState
    let refresh: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(kind.title, systemImage: "arrow.up.forward")
                .font(.headline)
            Text(kind.detail)
                .fixedSize(horizontal: false, vertical: true)
            PermissionAppDragTile(applicationURL: applicationURL)
                .frame(height: 64)
            Text("Authenticate in the macOS prompt yourself. Dragging does not grant access. Reopen Blurt if macOS asks.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Label(state.authorized ? "Access available" : "Waiting for permission",
                      systemImage: state.authorized ? "checkmark.circle.fill" : "clock")
                    .foregroundStyle(state.authorized ? Color.green : Color.secondary)
                    .font(.caption)
                    .accessibilityIdentifier("permissionGuideStatus")
                Spacer(minLength: 4)
                Button("Check access", action: refresh)
                    .accessibilityIdentifier("permissionGuideRefresh")
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([applicationURL]) }
                    .accessibilityIdentifier("permissionGuideReveal")
                Spacer()
                Button("Done", action: close)
                    .accessibilityIdentifier("permissionGuideClose")
            }
            .controlSize(.small)
        }
        .padding(20)
        .frame(width: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PermissionAppDragTile: NSViewRepresentable {
    let applicationURL: URL

    func makeNSView(context: Context) -> PermissionAppDragView {
        PermissionAppDragView(applicationURL: applicationURL)
    }

    func updateNSView(_ view: PermissionAppDragView, context: Context) {}
}

@MainActor
final class PermissionAppDragView: NSView, NSDraggingSource {
    let pasteboardWriter: NSURL
    private let icon: NSImage

    init(applicationURL: URL) {
        pasteboardWriter = applicationURL as NSURL
        icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        super.init(frame: .zero)
        wantsLayer = true
        let image = NSImageView(image: icon)
        let name = Bundle(url: applicationURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? applicationURL.deletingPathExtension().lastPathComponent
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 16, weight: .medium)
        let arrow = NSImageView()
        arrow.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: "Drag application")
        arrow.contentTintColor = .secondaryLabelColor
        let stack = NSStackView(views: [image, label, NSView(), arrow])
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 36),
            image.heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("\(name), draggable application")
        setAccessibilityHelp("Drag this app to the system permission list, or use Show in Finder and the system add button.")
        toolTip = "Drag this application into the system permission list."
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 10
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: pasteboardWriter)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
