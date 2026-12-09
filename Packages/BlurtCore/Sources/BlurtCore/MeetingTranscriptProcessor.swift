import Foundation

public actor MeetingTranscriptProcessor {
    private var evidence: [MeetingEchoEvidence] = []
    private var newestTime = 0.0

    public init() {}

    public func ingest(
        _ segment: MeetingTranscriptSegment, samples: [Float]
    ) throws -> [MeetingEchoDuplicate] {
        try validateAudio(segment, samples: samples)
        guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              segment.text.count <= 16_000 else { throw Failure.invalidInput }
        let next = try MeetingEchoEvidence(segment: segment, samples: samples)
        if let index = evidence.firstIndex(where: { $0.segment.id == segment.id }) {
            let pending = evidence[index]
            guard !pending.hasTranscript, pending.segment.source == .system,
                  segment.source == .system, pending.segment.startSeconds == segment.startSeconds,
                  pending.segment.endSeconds == segment.endSeconds,
                  pending.samples == next.samples, pending.bandPowers == next.bandPowers else {
                throw Failure.invalidInput
            }
            evidence[index] = next
        } else {
            evidence.append(next)
        }
        prune(at: segment.endSeconds)
        return try findDuplicates(after: segment)
    }

    public func observeSystemAudio(
        id: UUID, startSeconds: Double, samples: [Float]
    ) throws -> [MeetingEchoDuplicate] {
        let segment = MeetingTranscriptSegment(
            id: id, source: .system, startSeconds: startSeconds,
            endSeconds: startSeconds + Double(samples.count) / 16_000, text: ""
        )
        try validateAudio(segment, samples: samples)
        guard !evidence.contains(where: { $0.segment.id == id }) else { throw Failure.invalidInput }
        var next = try MeetingEchoEvidence(segment: segment, samples: samples)
        next.hasTranscript = false
        evidence.append(next)
        prune(at: segment.endSeconds)
        return try findDuplicates(after: segment)
    }

    private func validateAudio(_ segment: MeetingTranscriptSegment, samples: [Float]) throws {
        guard segment.startSeconds.isFinite, segment.startSeconds >= 0,
              segment.endSeconds.isFinite, segment.endSeconds >= segment.startSeconds,
              !samples.isEmpty, samples.count <= MeetingAudioChunker.maximumSamples,
              samples.allSatisfy(\.isFinite),
              abs(segment.endSeconds - segment.startSeconds - Double(samples.count) / 16_000) < 0.001 else {
            throw Failure.invalidInput
        }
    }

    private func prune(at time: Double) {
        newestTime = max(newestTime, time)
        evidence.removeAll { $0.segment.endSeconds < newestTime - 90 }
        while evidence.count > 96 || evidence.reduce(0, { $0 + $1.samples.count }) > 180_000 {
            evidence.removeFirst()
        }
    }

    private func findDuplicates(after segment: MeetingTranscriptSegment) throws -> [MeetingEchoDuplicate] {
        var duplicates: [MeetingEchoDuplicate] = []
        let references = evidence.filter { $0.segment.source == .system }
        for index in evidence.indices where evidence[index].segment.source == .microphone
            && !evidence[index].suppressed
            && (evidence[index].segment.id == segment.id
                || (segment.source == .system
                    && segment.startSeconds < evidence[index].segment.endSeconds + 0.35
                    && segment.endSeconds > evidence[index].segment.startSeconds - 0.35)) {
            if let ids = try MeetingEchoMatcher.match(microphone: evidence[index], references: references) {
                evidence[index].suppressed = true
                duplicates.append(.init(microphoneID: evidence[index].segment.id, systemIDs: ids))
            }
        }
        return duplicates
    }

    public enum Failure: Error, LocalizedError {
        case invalidInput
        public var errorDescription: String? {
            "Meeting echo matching received invalid audio or transcript timing. Original results have been retained."
        }
    }
}
