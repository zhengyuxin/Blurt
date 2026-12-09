import Foundation
import Observation

public struct ReviewedInsertionTarget: Equatable, Sendable {
    public let token: UUID
    public let requestID: UUID
    public let applicationName: String
    public let bundleIdentifier: String

    public init(
        requestID: UUID, applicationName: String, bundleIdentifier: String, token: UUID = UUID()
    ) {
        self.token = token
        self.requestID = requestID
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
    }
}

@MainActor
public struct PreparedReviewedPaste {
    private let action: @MainActor () -> Bool

    public init(_ action: @escaping @MainActor () -> Bool) { self.action = action }
    public func post() -> Bool { action() }
}

@MainActor
public protocol ReviewedInsertionTransport: AnyObject {
    func prepare(_ target: ReviewedInsertionTarget) async throws
    func validate(_ target: ReviewedInsertionTarget) throws
    func preparePaste(
        _ target: ReviewedInsertionTarget, text: String, clipboardChangeCount: Int
    ) throws -> PreparedReviewedPaste
}

@MainActor
@Observable
public final class ReviewedInsertion {
    public enum Phase: Equatable, Sendable {
        case unavailable, available, preparing, posting, pasteRequested, blocked
    }

    public private(set) var target: ReviewedInsertionTarget?
    public private(set) var phase: Phase = .unavailable
    public private(set) var message = "Start Fn in a supported editor to bind an insertion target."
    private var generation = UUID()

    public init() {}

    public var isInProgress: Bool { phase == .preparing || phase == .posting }

    public func bind(_ target: ReviewedInsertionTarget) {
        generation = UUID()
        self.target = target
        phase = .available
        message = "Insert will copy this text and request one paste in \(target.applicationName)."
    }

    public func invalidate(_ reason: String) {
        generation = UUID()
        target = nil
        phase = .blocked
        message = reason
    }

    public func reset(_ reason: String = "Start Fn in a supported editor to bind an insertion target.") {
        invalidate(reason)
        phase = .unavailable
    }

    public func cancel() {
        invalidate("Insertion cancelled. No further paste will be requested; an explicit clipboard export may already have occurred.")
    }

    public func canRequest(requestID: UUID, text: String) -> Bool {
        phase == .available && target?.requestID == requestID && Self.accepts(text)
    }

    public static func accepts(_ text: String) -> Bool {
        hasNonblankText(text) && text.utf16.count <= 65_536 &&
            text.unicodeScalars.allSatisfy {
                $0.value == 9 || $0.value == 10 || $0.value == 13 ||
                    !CharacterSet.controlCharacters.contains($0)
            }
    }

    @discardableResult
    public func request(
        requestID: UUID, text: String, using transport: any ReviewedInsertionTransport,
        reviewIsCurrent: @MainActor () -> Bool,
        copy: @MainActor (String) throws -> Int
    ) async -> Bool {
        guard !isInProgress else {
            message = "An insertion request is already in progress."
            return false
        }
        guard canRequest(requestID: requestID, text: text), let target else {
            if phase == .available {
                message = "The review changed or contains unsupported text. Nothing was inserted."
            }
            return false
        }
        let operation = generation
        phase = .preparing
        message = "Returning to \(target.applicationName). Nothing is sent automatically."
        do {
            try await transport.prepare(target)
            try check(operation, reviewIsCurrent: reviewIsCurrent)
            try transport.validate(target)
            try check(operation, reviewIsCurrent: reviewIsCurrent)
            let receipt = try copy(text)
            try check(operation, reviewIsCurrent: reviewIsCurrent)
            let command = try transport.preparePaste(target, text: text, clipboardChangeCount: receipt)
            try check(operation, reviewIsCurrent: reviewIsCurrent)
            phase = .posting
            let posted = command.post()
            guard generation == operation else { return posted }
            phase = posted ? .pasteRequested : .blocked
            message = posted
                ? "Paste requested in \(target.applicationName). Check the editor; this is not a confirmed delivery or submission."
                : "The target, permission or clipboard changed before paste. No paste was requested; your text remains available."
            return posted
        } catch {
            guard generation == operation else { return false }
            phase = .blocked
            message = (error as? LocalizedError)?.errorDescription
                ?? "Insertion could not be prepared. Your text remains available for Copy."
            return false
        }
    }

    private func check(_ operation: UUID, reviewIsCurrent: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        let current = reviewIsCurrent()
        try Task.checkCancellation()
        guard current, generation == operation, phase == .preparing else {
            throw ReviewedInsertionError.changed
        }
    }
}

public enum ReviewedInsertionError: Error, LocalizedError {
    case changed

    public var errorDescription: String? {
        "The review or original editor changed. No further paste was requested; use Copy or start a new dictation."
    }
}
