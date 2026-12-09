import Foundation

public struct MeetingEchoDuplicate: Codable, Equatable, Sendable {
    public let microphoneID: UUID
    public let systemIDs: [UUID]

    public init(microphoneID: UUID, systemIDs: [UUID]) {
        self.microphoneID = microphoneID
        self.systemIDs = systemIDs
    }
}

public struct MeetingTranscriptProcessing: Codable, Equatable, Sendable {
    public let version: Int
    public let cleansRepeatedFillers: Bool?
    public var duplicates: [MeetingEchoDuplicate]

    public init(cleansRepeatedFillers: Bool = false) {
        version = 1
        self.cleansRepeatedFillers = cleansRepeatedFillers
        duplicates = []
    }
}

extension MeetingTranscript {
    public func presentationSegments(
        includeOriginals: Bool = false, grouped: Bool = true
    ) -> [MeetingTranscriptSegment] {
        guard !includeOriginals, let processing else { return orderedSegments }
        let hidden = Set(processing.duplicates.map(\.microphoneID))
        let visible = orderedSegments.filter { !hidden.contains($0.id) }.map { segment in
            guard processing.cleansRepeatedFillers == true else { return segment }
            return MeetingTranscriptSegment(
                id: segment.id, source: segment.source, startSeconds: segment.startSeconds,
                endSeconds: segment.endSeconds, text: RepeatedFillerCleanup.clean(segment.text),
                utteranceID: segment.utteranceID, boundary: segment.boundary
            )
        }
        guard grouped else { return visible }
        var paragraphs: [MeetingTranscriptSegment] = []
        var lastBySource: [MeetingAudioSource: Int] = [:]
        for segment in visible {
            if let index = lastBySource[segment.source],
               let utterance = segment.utteranceID,
               paragraphs[index].utteranceID == utterance,
               paragraphs[index].boundary == .capacity,
               segment.startSeconds - paragraphs[index].endSeconds <= 0.5 {
                let old = paragraphs[index]
                paragraphs[index] = .init(
                    id: old.id, source: old.source, startSeconds: old.startSeconds,
                    endSeconds: segment.endSeconds, text: old.text + " " + segment.text,
                    utteranceID: utterance, boundary: segment.boundary
                )
            } else {
                lastBySource[segment.source] = paragraphs.count
                paragraphs.append(segment)
            }
        }
        return paragraphs
    }
}
