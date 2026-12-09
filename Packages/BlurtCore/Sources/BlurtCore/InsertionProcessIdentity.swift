import Foundation

public struct InsertionProcessIdentity: Equatable, Sendable {
    public let processID: Int32
    public let bundleIdentifier: String
    public let signingIdentifier: String
    public let codeIdentity: Data
    public let launchDate: Date?

    public init(
        processID: Int32, bundleIdentifier: String, signingIdentifier: String,
        codeIdentity: Data, launchDate: Date?
    ) {
        self.processID = processID
        self.bundleIdentifier = bundleIdentifier
        self.signingIdentifier = signingIdentifier
        self.codeIdentity = codeIdentity
        self.launchDate = launchDate
    }

    public var isValid: Bool {
        processID > 0 && InsertionApplicationPolicy.validIdentifier(bundleIdentifier) &&
            !signingIdentifier.isEmpty && signingIdentifier.utf8.count <= 1024 &&
            !codeIdentity.isEmpty && codeIdentity.count <= 128 &&
            (launchDate?.timeIntervalSince1970.isFinite ?? true)
    }

    public func matches(_ other: Self) -> Bool {
        isValid && other.isValid && self == other
    }
}
