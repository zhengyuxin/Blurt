#if BLURT_TEAMS_PROBE
import AppKit
import ApplicationServices
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class TeamsCapabilityProbe {
    private(set) var isTrusted = false
    private(set) var isReading = false
    private(set) var status = "Read-only experiment. No text will be inserted or sent."
    private(set) var facts: [TeamsProbeFact] = []

    func refreshTrust() {
        isTrusted = AXIsProcessTrusted()
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshTrust()
        status = isTrusted
            ? "Accessibility is available for this probe process."
            : "Grant this separate probe Accessibility yourself in System Settings, then refresh."
    }

    func inspectFocusedTeamsElement() async {
        refreshTrust()
        guard isTrusted else {
            status = "This probe process has no Accessibility permission. No target was read."
            return
        }
        guard !isReading else { return }
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.microsoft.teams2")
            .filter { !$0.isTerminated }
        guard applications.count == 1, let application = applications.first else {
            status = applications.isEmpty
                ? "Teams is not running. The probe will not launch or activate it."
                : "More than one Teams process matches. No target was selected."
            return
        }
        isReading = true
        defer { isReading = false }
        let pid = application.processIdentifier
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let snapshot = await Task.detached {
            TeamsAXReader.inspect(pid: pid)
        }.value
        facts = [
            TeamsProbeFact(name: "Target application", value: "com.microsoft.teams2"),
            TeamsProbeFact(name: "Teams is frontmost", value: frontmost ? "Yes" : "No"),
        ] + snapshot.facts
        status = snapshot.status
    }
}

nonisolated struct TeamsProbeFact: Identifiable, Sendable {
    let name: String
    let value: String
    var id: String { name }
}

private nonisolated struct TeamsProbeSnapshot: Sendable {
    let status: String
    let facts: [TeamsProbeFact]
}

private nonisolated enum TeamsAXReader {
    static func inspect(pid: pid_t) -> TeamsProbeSnapshot {
        let application = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            application, kAXFocusedUIElementAttribute as CFString, &value
        )
        guard focusedStatus == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return TeamsProbeSnapshot(
                status: "The focused Teams element could not be read. This is not a delivery pass.",
                facts: [TeamsProbeFact(
                    name: "Focused element status",
                    value: focusedStatus == .success ? "Unexpected or missing element value" : "\(focusedStatus.rawValue)"
                )]
            )
        }
        // The CF bridge follows an explicit type-ID check.
        let element = value as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(element, 0.25)

        let role = stringAttribute(kAXRoleAttribute, element: element)
        let subrole = stringAttribute(kAXSubroleAttribute, element: element)
        var facts = [
            TeamsProbeFact(name: "AX role", value: role ?? "Unavailable"),
            TeamsProbeFact(name: "AX subrole", value: subrole ?? "Unavailable"),
            TeamsProbeFact(name: "AX identifier", value: stringAttribute(kAXIdentifierAttribute, element: element) ?? "Unavailable"),
            TeamsProbeFact(name: "AXValue writable", value: writability(kAXValueAttribute, element: element)),
            TeamsProbeFact(name: "AXSelectedText writable", value: writability(kAXSelectedTextAttribute, element: element)),
            TeamsProbeFact(name: "AXSelectedTextRange writable", value: writability(kAXSelectedTextRangeAttribute, element: element)),
        ]
        guard role == kAXTextAreaRole else {
            return TeamsProbeSnapshot(
                status: "The focused item is not an identified chat text area. No text content was read. Select a controlled empty Teams draft yourself and inspect again.",
                facts: facts
            )
        }
        guard subrole != kAXSecureTextFieldSubrole else {
            return TeamsProbeSnapshot(status: "Secure input was not inspected.", facts: facts)
        }

        if let text = stringAttribute(kAXValueAttribute, element: element) {
            facts.append(TeamsProbeFact(name: "Text length (UTF-16)", value: "\(text.utf16.count)"))
            facts.append(TeamsProbeFact(name: "Field is empty", value: text.isEmpty ? "Yes" : "No"))
        } else {
            facts.append(TeamsProbeFact(name: "Text value", value: "Unavailable; not assumed empty"))
        }
        facts.append(TeamsProbeFact(name: "Selected range", value: selectedRange(element)))
        return TeamsProbeSnapshot(
            status: "Read-only metadata collected. Text content was not displayed or saved. This does not qualify automatic insertion or message submission.",
            facts: facts
        )
    }

    private static func stringAttribute(_ attribute: String, element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func writability(_ attribute: String, element: AXUIElement) -> String {
        var settable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        guard result == .success else { return "Unavailable (\(result.rawValue))" }
        return settable.boolValue ? "Yes (not a safe-write proof)" : "No"
    }

    private static func selectedRange(_ element: AXUIElement) -> String {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element, kAXSelectedTextRangeAttribute as CFString, &value
        )
        guard result == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else {
            return "Unavailable (\(result.rawValue))"
        }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cfRange else { return "Unexpected value type" }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else { return "Could not decode range" }
        return "location \(range.location), length \(range.length)"
    }
}

struct TeamsCapabilityProbeView: View {
    @State private var probe = TeamsCapabilityProbe()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Teams input capability probe")
                .font(.title.bold())
            Text("Separate assistive experiment: read-only, no microphone, no clipboard, no typing and no message submission.")
                .foregroundStyle(.secondary)
            Text(probe.status)
                .textSelection(.enabled)
            HStack {
                Button("Request Accessibility") { probe.requestAccessibility() }
                Button("Refresh permission") { probe.refreshTrust() }
                Button("Inspect focused Teams element") {
                    Task { await probe.inspectFocusedTeamsElement() }
                }
                .disabled(!probe.isTrusted || probe.isReading)
            }
            LabeledContent("This process is trusted", value: probe.isTrusted ? "Yes" : "No")
            if probe.isReading { ProgressView().controlSize(.small) }
            List(probe.facts) { fact in
                LabeledContent(fact.name, value: fact.value)
            }
            Text("A writable attribute is not proof that a message composer can be changed safely. No automatic writer exists in this probe.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(minWidth: 680, minHeight: 480)
        .task { probe.refreshTrust() }
    }
}
#endif
