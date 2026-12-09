import AppKit
import BlurtCore
import Foundation
import Security

enum NativeApplicationIdentity {
    static func capture(_ application: NSRunningApplication) throws -> InsertionProcessIdentity {
        guard !application.isTerminated, let bundle = application.bundleIdentifier else {
            throw NativeIdentityError.unavailable
        }
        let identity = try signingIdentity(processID: application.processIdentifier)
        let snapshot = InsertionProcessIdentity(
            processID: application.processIdentifier, bundleIdentifier: bundle,
            signingIdentifier: identity.identifier, codeIdentity: identity.unique,
            launchDate: application.launchDate
        )
        guard snapshot.isValid, !application.isTerminated else { throw NativeIdentityError.unavailable }
        return snapshot
    }

    static func signingIdentity(processID: pid_t) throws -> (identifier: String, unique: Data) {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: 0)
        guard processID > 0,
              SecCodeCopyGuestWithAttributes(
                nil, [kSecGuestAttributePid as String: NSNumber(value: processID)] as CFDictionary,
                flags, &code
              ) == errSecSuccess,
              let code, SecCodeCheckValidity(code, flags, nil) == errSecSuccess,
              SecCodeCopyStaticCode(code, flags, &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess,
              let values = information as? [String: Any],
              let identifier = values[kSecCodeInfoIdentifier as String] as? String,
              let unique = values[kSecCodeInfoUnique as String] as? Data,
              !identifier.isEmpty, !unique.isEmpty,
              SecCodeCheckValidity(code, flags, nil) == errSecSuccess else {
            throw NativeIdentityError.unavailable
        }
        return (identifier, unique)
    }
}

private enum NativeIdentityError: Error, LocalizedError {
    case unavailable

    var errorDescription: String? {
        "The running application's signed identity could not be pinned. Use Copy; no process is trusted by name alone."
    }
}
