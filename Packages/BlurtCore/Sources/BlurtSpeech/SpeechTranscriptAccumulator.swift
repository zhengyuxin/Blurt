import CoreMedia

nonisolated struct SpeechTranscriptAccumulator: Sendable {
    enum Update: Sendable, Equatable {
        case accepted
        case ignoredStaleVolatile
    }

    private struct Segment: Sendable {
        let range: CMTimeRange
        let text: String
    }

    private var finalSegments: [Segment] = []
    private var volatileSegments: [Segment] = []

    var finalText: String { Self.joinedText(finalSegments) }
    var previewText: String { Self.joinedText(finalSegments + volatileSegments) }
    var hasVolatileSegments: Bool { !volatileSegments.isEmpty }

    @discardableResult
    mutating func collect(text: String, range: CMTimeRange, isFinal: Bool) throws -> Update {
        try Self.validate(range)
        let segment = Segment(range: range, text: text)

        if isFinal {
            if let index = finalSegments.firstIndex(where: { CMTimeRangeEqual($0.range, range) }) {
                finalSegments[index] = segment
            } else {
                guard !finalSegments.contains(where: { Self.overlaps($0.range, range) }) else {
                    throw SpeechFailure.inconsistentResults
                }
                finalSegments.append(segment)
            }
        } else if finalSegments.contains(where: { Self.overlaps($0.range, range) }) {
            return .ignoredStaleVolatile
        }

        volatileSegments.removeAll { Self.overlaps($0.range, range) }
        if !isFinal && !text.isEmpty {
            volatileSegments.append(segment)
        }
        return .accepted
    }

    private static func validate(_ range: CMTimeRange) throws {
        guard range.isValid, range.start.isNumeric, range.duration.isNumeric,
              CMTimeCompare(range.duration, .zero) >= 0 else {
            throw SpeechFailure.inconsistentResults
        }
        // Numeric components can still overflow when CoreMedia computes the end.
        let end = CMTimeRangeGetEnd(range)
        guard end.isNumeric, CMTimeCompare(end, range.start) >= 0 else {
            throw SpeechFailure.inconsistentResults
        }
    }

    private static func overlaps(_ lhs: CMTimeRange, _ rhs: CMTimeRange) -> Bool {
        // Instantaneous results still own their start, including same-start revisions.
        if CMTimeCompare(lhs.start, rhs.start) == 0 { return true }
        return CMTimeCompare(lhs.start, CMTimeRangeGetEnd(rhs)) < 0
            && CMTimeCompare(rhs.start, CMTimeRangeGetEnd(lhs)) < 0
    }

    private static func joinedText(_ segments: [Segment]) -> String {
        segments.sorted { CMTimeCompare($0.range.start, $1.range.start) < 0 }
            .map(\.text).joined()
    }
}
