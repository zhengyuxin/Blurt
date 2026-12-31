import Foundation
import Observation

@MainActor
@Observable
public final class TranscriptReview {
    public let requestID: UUID
    public let originalText: String
    public var text: String
    public private(set) var lastCopiedText: String?
    private var acknowledgedText: String?
    private let writeClipboard: @MainActor (String) throws -> Void

    public init(
        requestID: UUID, originalText: String,
        writeClipboard: @escaping @MainActor (String) throws -> Void
    ) {
        self.requestID = requestID
        self.originalText = originalText
        text = originalText
        self.writeClipboard = writeClipboard
    }

    public var canCopy: Bool { hasNonblankText(text) }
    public var hasEdits: Bool { !text.utf8.elementsEqual(originalText.utf8) }
    public var isCurrentTextCopied: Bool {
        lastCopiedText.map { text.utf8.elementsEqual($0.utf8) } ?? false
    }
    private var isCurrentTextAcknowledged: Bool {
        acknowledgedText.map { text.utf8.elementsEqual($0.utf8) } ?? false
    }
    public var hasUncopiedEdits: Bool {
        canCopy && hasEdits && !isCurrentTextCopied && !isCurrentTextAcknowledged
    }

    public func acknowledgeSiblingExport() {
        acknowledgedText = text
    }

    public func canReleaseAfterHistoryRemoval(originalIsUnsaved: Bool) -> Bool {
        !originalIsUnsaved && !hasUncopiedEdits
    }

    public func copy() throws {
        try copy(using: writeClipboard)
    }

    public func copy<Receipt>(using writer: @MainActor (String) throws -> Receipt) throws -> Receipt {
        guard canCopy else { throw TranscriptReviewError.emptyText }
        let exported = text
        lastCopiedText = nil
        acknowledgedText = nil
        let receipt = try writer(exported)
        lastCopiedText = exported
        return receipt
    }

    public func restoreOriginal() {
        text = originalText
        acknowledgedText = nil
    }
}

public enum TranscriptReviewError: Error, LocalizedError, Equatable {
    case emptyText
    case clipboardUnavailable

    public var errorDescription: String? {
        switch self {
        case .emptyText: "There is no text to copy."
        case .clipboardUnavailable: "The clipboard write failed. Your text remains in the review window."
        }
    }
}
