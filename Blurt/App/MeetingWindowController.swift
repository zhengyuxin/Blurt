import AppKit
import BlurtCore
import SwiftUI

@MainActor
final class MeetingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var model: MeetingModel?
    private var isOpen = false
    private let presentation: ApplicationWindowPresentation
    private let makeWindow: @MainActor () -> NSWindow

    init(
        presentation: ApplicationWindowPresentation? = nil,
        makeWindow: @escaping @MainActor () -> NSWindow = {
            NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 800, height: 640),
                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
            )
        }
    ) {
        self.presentation = presentation ?? ApplicationWindowPresentation()
        self.makeWindow = makeWindow
    }

    func show(model: MeetingModel, start: @escaping () -> Void) {
        self.model = model
        if window == nil {
            let panel = makeWindow()
            panel.title = "Blurt · Record + Transcribe"
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.hidesOnDeactivate = false
            panel.delegate = self
            let content = NSHostingView(rootView: MeetingTranscriptionView(model: model, start: start))
            content.sizingOptions = []
            content.autoresizingMask = [.width, .height]
            let viewport = NSView(frame: NSRect(origin: .zero, size: panel.contentLayoutRect.size))
            content.frame = viewport.bounds
            viewport.addSubview(content)
            panel.contentView = viewport
            panel.contentMinSize = NSSize(width: 650, height: 450)
            panel.center()
            window = panel
        }
        present()
    }

    func reopen() -> Bool {
        guard window != nil, isOpen || model?.isActive == true else { return false }
        present()
        return true
    }

    private func present() {
        guard let window else { return }
        if let model, model.isActive { model.selectedID = model.current?.id }
        isOpen = true
        presentation.show(.meeting)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.stop()
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        isOpen = false
        presentation.close(.meeting)
    }
}
