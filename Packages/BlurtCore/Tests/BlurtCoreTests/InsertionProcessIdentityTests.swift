import Foundation
import Testing
@testable import BlurtCore

struct InsertionProcessIdentityTests {
    @Test func anIdentityIsBoundToTheInstanceAndSignedCodeRatherThanOneVendor() {
        let time = Date(timeIntervalSince1970: 100)
        let original = InsertionProcessIdentity(
            processID: 42, bundleIdentifier: "org.example.Editor",
            signingIdentifier: "org.example.Editor", codeIdentity: Data(repeating: 1, count: 20),
            launchDate: time
        )
        #expect(original.isValid)
        #expect(original.matches(original))
        for replacement in [
            InsertionProcessIdentity(processID: 43, bundleIdentifier: original.bundleIdentifier,
                                     signingIdentifier: original.signingIdentifier, codeIdentity: original.codeIdentity, launchDate: time),
            InsertionProcessIdentity(processID: 42, bundleIdentifier: "org.example.Other",
                                     signingIdentifier: original.signingIdentifier, codeIdentity: original.codeIdentity, launchDate: time),
            InsertionProcessIdentity(processID: 42, bundleIdentifier: original.bundleIdentifier,
                                     signingIdentifier: original.signingIdentifier, codeIdentity: Data(repeating: 2, count: 20), launchDate: time),
            InsertionProcessIdentity(processID: 42, bundleIdentifier: original.bundleIdentifier,
                                     signingIdentifier: original.signingIdentifier, codeIdentity: original.codeIdentity, launchDate: time.addingTimeInterval(1))
        ] {
            #expect(!original.matches(replacement))
        }
    }

    @Test func missingIdentityMaterialCannotStandInForVerifiedCode() {
        let identity = InsertionProcessIdentity(
            processID: 42, bundleIdentifier: "org.example.Editor",
            signingIdentifier: "", codeIdentity: Data(), launchDate: nil
        )
        #expect(!identity.isValid)
        #expect(!identity.matches(identity))
    }
}
