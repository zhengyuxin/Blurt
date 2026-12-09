import Foundation
import Testing
@testable import BlurtCore

@Suite("Application insertion policy")
struct InsertionApplicationPolicyTests {
    @Test func configurableDefaultPreservesOverridesAndRestrictedApplications() {
        let ordinary = "org.example.Editor"
        #expect(InsertionApplicationPolicy.access(
            bundleIdentifier: ordinary, mode: .defaultRule, defaultRule: .copyOnly
        ) == .copyOnly)
        #expect(InsertionApplicationPolicy.access(
            bundleIdentifier: ordinary, mode: .allow, defaultRule: .copyOnly
        ) == .allowed)
        #expect(InsertionApplicationPolicy.access(
            bundleIdentifier: ordinary, mode: .copyOnly, defaultRule: .insert
        ) == .copyOnly)
        for id in ["com.apple.Terminal", "com.microsoft.teams2", "com.mitchellh.ghostty"] {
            #expect(InsertionApplicationPolicy.access(
                bundleIdentifier: id, mode: .defaultRule, defaultRule: .insert
            ) == .copyOnly)
        }
        #expect(InsertionApplicationPolicy.access(
            bundleIdentifier: "com.apple.SecurityAgent", mode: .allow, defaultRule: .insert
        ) == .prohibited)
    }

    @Test func confirmationUsesTheConfiguredDefault() throws {
        let enabled = InsertionApplicationRule(
            bundleIdentifier: "org.example.Editor", applicationName: "Editor", mode: .allow
        )
        #expect(throws: InsertionApplicationRuleError.confirmationRequired) {
            try InsertionApplicationRules.applying(
                enabled, to: [], confirmed: false, defaultRule: .copyOnly
            )
        }
        #expect(try InsertionApplicationRules.applying(
            enabled, to: [], confirmed: true, defaultRule: .copyOnly
        ) == [enabled])
        let disabled = InsertionApplicationRule(
            bundleIdentifier: enabled.bundleIdentifier, applicationName: "Editor", mode: .copyOnly
        )
        #expect(try InsertionApplicationRules.applying(
            .init(bundleIdentifier: enabled.bundleIdentifier, applicationName: "Editor", mode: .defaultRule),
            to: [disabled], confirmed: false, defaultRule: .copyOnly
        ).isEmpty)
    }

    @Test func ordinaryApplicationsAreEnabledByDefault() {
        for id in ["com.sublimetext.4", "com.apple.Safari", "com.microsoft.Word", "org.example.Editor", "com.knollsoft.Hyperkey"] {
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .defaultRule) == .allowed)
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .allow) == .allowed)
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .copyOnly) == .copyOnly)
        }
    }

    @Test func terminalAndPriorTeamsScopeRemainDefaultExceptions() {
        for id in ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.teams2", "com.mitchellh.ghostty",
                   "com.termius-dmg.mac", "com.googlecode.iterm2-nightly"] {
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .defaultRule) == .copyOnly)
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .allow) == .allowed)
        }
    }

    @Test func protectedProcessesAndInvalidIdentifiersCannotBeEnabled() {
        for id in ["sea5star.Blurt", "com.apple.loginwindow", "com.apple.SecurityAgent", "", "invalid\napp"] {
            #expect(InsertionApplicationPolicy.access(bundleIdentifier: id, mode: .allow) == .prohibited)
        }
    }

    @Test func terminalExecutionWarningIsNotUsedToDescribeTeams() {
        for id in ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty"] {
            #expect(InsertionApplicationPolicy.requiresExtraWarning(id))
        }
        #expect(!InsertionApplicationPolicy.requiresExtraWarning("com.microsoft.teams2"))
        #expect(!InsertionApplicationPolicy.requiresExtraWarning("com.apple.TextEdit"))
        #expect(!InsertionApplicationPolicy.requiresExtraWarning("com.knollsoft.Hyperkey"))
    }

    @Test func reenablingAnExplicitCopyOnlyRuleStillNeedsConfirmation() throws {
        let rule = InsertionApplicationRule(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .allow)
        let previous = InsertionApplicationRule(
            bundleIdentifier: rule.bundleIdentifier, applicationName: rule.applicationName, mode: .copyOnly
        )
        #expect(throws: InsertionApplicationRuleError.confirmationRequired) {
            try InsertionApplicationRules.applying(rule, to: [previous], confirmed: false)
        }
        let enabled = try InsertionApplicationRules.applying(rule, to: [previous], confirmed: true)
        #expect(enabled == [rule])
        let disabled = try InsertionApplicationRules.applying(
            .init(bundleIdentifier: rule.bundleIdentifier, applicationName: "Safari", mode: .copyOnly),
            to: enabled, confirmed: false
        )
        #expect(disabled.first?.mode == .copyOnly)
    }

    @Test(arguments: ["com.sublimetext.4", "com.apple.Safari", "org.example.Editor"])
    func restoringDefaultNeedsConfirmationIfItRemovesAnExplicitDisable(bundle: String) {
        let disabled = InsertionApplicationRule(
            bundleIdentifier: bundle, applicationName: "Editor", mode: .copyOnly
        )
        #expect(throws: InsertionApplicationRuleError.confirmationRequired) {
            try InsertionApplicationRules.applying(
                .init(bundleIdentifier: disabled.bundleIdentifier, applicationName: disabled.applicationName, mode: .defaultRule),
                to: [disabled], confirmed: false
            )
        }

    }

    @Test func enablingARestrictedDefaultRequiresConfirmation() throws {
        for id in ["com.apple.Terminal", "com.microsoft.teams2"] {
            let rule = InsertionApplicationRule(bundleIdentifier: id, applicationName: "Application", mode: .allow)
            #expect(throws: InsertionApplicationRuleError.confirmationRequired) {
                try InsertionApplicationRules.applying(rule, to: [], confirmed: false)
            }
            #expect(try InsertionApplicationRules.applying(rule, to: [], confirmed: true) == [rule])
        }
    }

    @Test func persistedExplicitCopyOnlyOverridesSurviveTheNewDefault() throws {
        let rules = [
            InsertionApplicationRule(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .copyOnly)
        ]
        let restored = try InsertionApplicationRules.decode(InsertionApplicationRules.encode(rules))
        let rule = try #require(restored.first)
        #expect(InsertionApplicationPolicy.access(bundleIdentifier: rule.bundleIdentifier, mode: rule.mode) == .copyOnly)
        #expect(InsertionApplicationPolicy.access(bundleIdentifier: rule.bundleIdentifier, mode: .defaultRule) == .allowed)
    }

    @Test func rulesRoundTripWithoutTurningDefaultsIntoAllowances() throws {
        let rules = [
            InsertionApplicationRule(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .allow),
            InsertionApplicationRule(bundleIdentifier: "com.sublimetext.4", applicationName: "Sublime Text", mode: .copyOnly)
        ]
        #expect(try InsertionApplicationRules.decode(InsertionApplicationRules.encode(rules)) == rules)
        #expect(try InsertionApplicationRules.decode(nil).isEmpty)
        let reset = try InsertionApplicationRules.applying(
            .init(bundleIdentifier: "com.apple.Safari", applicationName: "Safari", mode: .defaultRule),
            to: rules, confirmed: false
        )
        #expect(reset == [rules[1]])
    }

    @Test func corruptAmbiguousAndFutureRulesAreRejected() {
        for raw in [
            "not-json",
            #"{"version":2,"rules":[]}"#,
            #"{"version":1,"rules":[{"bundleIdentifier":"com.apple.Safari","applicationName":"Safari","mode":"allow"},{"bundleIdentifier":"com.apple.Safari","applicationName":"Safari","mode":"copyOnly"}]}"#
        ] {
            #expect(throws: (any Error).self) {
                try InsertionApplicationRules.decode(Data(raw.utf8))
            }
        }
    }
}
