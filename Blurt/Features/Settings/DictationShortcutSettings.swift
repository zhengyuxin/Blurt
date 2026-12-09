import AppKit
import BlurtCore
import SwiftUI

struct DictationShortcutSettings: View {
    @Bindable var model: BlurtModel
    @State private var showsRecorder = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Key bindings").font(.subheadline.weight(.semibold))
                SettingsInfoButton(
                    title: "Key bindings",
                    message: "Hold + double tap waits 200 ms. Turn on the bolt (Fast mode) to start recording on key-down, without a hold filter; use it for a dedicated key. To change a key, remove it and add a new shortcut. With a result held in the panel, double-tap inserts it; holding for 200 ms starts again without confusing the first tap with recording. Wait for Recording before speaking."
                )
                Spacer()
                Button("Add shortcut") { showsRecorder = true }
                    .accessibilityIdentifier("recordDictationShortcut")
                Button("Reset") {
                    model.setDictationShortcuts([DictationShortcutBinding(shortcut: .fn)])
                }
            }
            .padding(14)
            ForEach(model.dictationShortcuts) { binding in
                SettingsSeparator()
                SettingsRow(binding.shortcut.displayName) {
                    HStack(spacing: 8) {
                        Picker("Activation for \(binding.shortcut.displayName)", selection: Binding(
                            get: { binding.mode == .toggle ? DictationShortcutMode.toggle : .hold },
                            set: { mode in
                                update(binding) {
                                    // Choosing hold keeps an existing fast setting.
                                    if mode == .toggle { $0.mode = .toggle }
                                    else if $0.mode == .toggle { $0.mode = .hold }
                                }
                            }
                        )) {
                            if binding.shortcut.supportsHold {
                                Text("Hold + double tap").tag(DictationShortcutMode.hold)
                            }
                            Text("Press to toggle").tag(DictationShortcutMode.toggle)
                        }
                        .labelsHidden()
                        .frame(width: 155)
                        if binding.shortcut.supportsHold && binding.mode != .toggle {
                            Toggle(isOn: Binding(
                                get: { binding.mode == .fastHold },
                                set: { fast in
                                    update(binding) {
                                        $0.mode = fast ? .fastHold : .hold
                                        $0.fastHoldDelay = .immediate
                                    }
                                }
                            )) {
                                Label("Fast mode", systemImage: binding.mode == .fastHold ? "bolt.fill" : "bolt")
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(binding.mode == .fastHold ? Color.yellow : Color.secondary)
                            }
                            .toggleStyle(.button)
                            .tint(.yellow)
                            .help("Fast mode for \(binding.shortcut.displayName): recording starts on key-down instead of after 200 ms. With a result held in the panel, double-tap still inserts it and a new hold waits 200 ms.")
                            .accessibilityIdentifier("fastStart-\(binding.shortcut.displayName)")
                        }
                        Button(role: .destructive) {
                            model.setDictationShortcuts(model.dictationShortcuts.filter { $0.id != binding.id })
                        } label: { Image(systemName: "minus.circle") }
                            .help("Remove \(binding.shortcut.displayName)")
                    }
                }
            }
        }
        .disabled(model.isBusy)
        .sheet(isPresented: $showsRecorder) {
            ShortcutRecorderSheet(model: model, editing: nil)
        }
    }

    private func update(_ binding: DictationShortcutBinding, _ change: (inout DictationShortcutBinding) -> Void) {
        var bindings = model.dictationShortcuts
        guard let index = bindings.firstIndex(where: { $0.id == binding.id }) else { return }
        change(&bindings[index])
        model.setDictationShortcuts(bindings)
    }
}

struct DictationShortcutSummary: View {
    let shortcutName: String
    let isEnabled: Bool

    var body: some View {
        Label(title, systemImage: "keyboard")
            .accessibilityIdentifier("dictationShortcutSummary")
    }

    private var title: String {
        guard !shortcutName.isEmpty else { return "No shortcut" }
        return isEnabled ? shortcutName : "\(shortcutName) · Off"
    }
}

struct DefaultInsertionSettings: View {
    @Bindable var model: BlurtModel

    var body: some View {
        SettingsRow("Default Insert", detail: "Default output for apps without a saved choice. Original starts with Polish hidden; automatic cloud processing is controlled separately.") {
            Picker("Default output", selection: Binding(
                get: { model.defaultInsertionVariant },
                set: { model.setDefaultInsertionVariant($0) }
            )) {
                ForEach(DictationResultVariant.allCases, id: \.self) { variant in
                    Text(variant.preferenceTitle).tag(variant)
                }
            }
            .labelsHidden()
            .frame(width: 190, alignment: .trailing)
            .disabled(model.isBusy)
            .accessibilityIdentifier("defaultInsertionVariant")
            .help("Click a result card title to select another version. Use a Hold + double tap shortcut to insert it.")
        }
    }
}

private struct ShortcutRecorderSheet: View {
    @Bindable var model: BlurtModel
    let editing: DictationShortcutBinding?
    @Environment(\.dismiss) private var dismiss
    @State private var candidate: DictationShortcut?
    @State private var error: String?
    @State private var wasEnabled = false

    var body: some View {
        VStack(spacing: 18) {
            Text("Record a dictation shortcut").font(.headline)
            Text("Press any key, special key or key combination. Escape can also be recorded; use Cancel to close.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ShortcutCaptureView(onCapture: { value in
                guard value.isValid else {
                    error = "This keyboard key could not be recognized."
                    candidate = nil
                    return
                }
                candidate = value
                error = nil
            })
            .frame(height: 1)
            Text(candidate?.displayName ?? "Press your shortcut")
                .font(.title2.monospaced())
                .frame(maxWidth: .infinity, minHeight: 60)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            if candidate?.supportsHold == false {
                Text("Caps Lock uses Press to toggle and keeps its system action.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Use shortcut") {
                    guard let candidate else { return }
                    let mode = candidate.supportsHold ? (editing?.mode ?? model.dictationShortcutMode) : .toggle
                    var bindings = model.dictationShortcuts
                    if let editing, let index = bindings.firstIndex(where: { $0.id == editing.id }) {
                        bindings[index].shortcut = candidate
                        bindings[index].mode = mode
                    } else {
                        bindings.append(DictationShortcutBinding(shortcut: candidate, mode: mode))
                    }
                    if model.setDictationShortcuts(bindings) { dismiss() }
                    else { error = model.errorMessage }
                }
                .buttonStyle(.borderedProminent)
                .disabled(candidate == nil)
            }
        }
        .padding(24)
        .frame(width: 400)
        .onAppear {
            wasEnabled = model.globalShortcutEnabled
            if wasEnabled { model.setGlobalShortcutEnabled(false) }
        }
        .onDisappear {
            if wasEnabled { model.setGlobalShortcutEnabled(true) }
        }
    }
}

struct ShortcutCaptureView: NSViewRepresentable {
    var onCapture: @MainActor (DictationShortcut) -> Void

    func makeNSView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.onCapture = onCapture
        return view
    }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.onCapture = onCapture
    }

    final class CaptureView: NSView {
        var onCapture: (@MainActor (DictationShortcut) -> Void)?
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            keyDown(with: event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard !event.isARepeat else { return }
            let modifiers = DictationShortcut.Modifiers(eventFlags: UInt64(event.modifierFlags.rawValue))
            let label = Self.keyNames[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(event.keyCode)"
            onCapture?(DictationShortcut(keyCode: event.keyCode, modifiers: modifiers, keyLabel: label))
        }

        private static let keyNames: [UInt16: String] = [
            36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 76: "Enter",
            53: "Escape", 54: "Right Command", 55: "Left Command",
            56: "Left Shift", 57: "Caps Lock", 58: "Left Option", 59: "Left Control",
            60: "Right Shift", 61: "Right Option", 62: "Right Control", 63: "Fn",
            123: "Left", 124: "Right", 125: "Down", 126: "Up",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
            79: "F18", 80: "F19", 90: "F20", 115: "Home", 119: "End",
            116: "Page Up", 121: "Page Down", 117: "Forward Delete", 127: "Power"
        ]

        override func flagsChanged(with event: NSEvent) {
            guard let label = Self.keyNames[event.keyCode] else { return }
            let key = DictationShortcut(keyCode: event.keyCode, modifiers: [], keyLabel: label)
            guard key.isModifierKey,
                  event.keyCode == 57 || key.modifierIsDown(eventFlags: UInt64(event.modifierFlags.rawValue)) else { return }
            onCapture?(DictationShortcut(
                keyCode: event.keyCode,
                modifiers: DictationShortcut.Modifiers(eventFlags: UInt64(event.modifierFlags.rawValue))
                    .subtracting(key.ownModifier),
                keyLabel: label
            ))
        }
    }
}
