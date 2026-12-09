import Foundation

public enum MeetingAudioSource: String, Codable, CaseIterable, Sendable {
    case system, microphone

    public var title: String { self == .system ? "System audio" : "Microphone" }
}

public struct MeetingTranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let source: MeetingAudioSource
    public let startSeconds: Double
    public let endSeconds: Double
    public let text: String
    public let utteranceID: UUID?
    public let boundary: MeetingChunkBoundary?

    public init(
        id: UUID = UUID(), source: MeetingAudioSource, startSeconds: Double, endSeconds: Double, text: String,
        utteranceID: UUID? = nil, boundary: MeetingChunkBoundary? = nil
    ) {
        self.id = id
        self.source = source
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.text = text
        self.utteranceID = utteranceID
        self.boundary = boundary
    }
}

public struct MeetingTranscript: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case recording, completed, interrupted }
    public let id: UUID
    public let createdAt: Date
    public let modelIdentifier: String
    public let localeIdentifier: String
    public var state: State
    public var endedAt: Date?
    public var issue: String?
    public var segments: [MeetingTranscriptSegment]
    public var recording: MeetingRecording?
    public var processing: MeetingTranscriptProcessing?

    public var expiresAt: Date {
        createdAt.addingTimeInterval(Double(recording?.retentionDays ?? 7) * 86_400)
    }

    /// The earliest instant at which one of `records` expires, or `nil` when there are none.
    public static func nextExpiration(in records: [MeetingTranscript]) -> Date? {
        records.lazy.map(\.expiresAt).min()
    }

    public init(
        id: UUID = UUID(), createdAt: Date = Date(), modelIdentifier: String, localeIdentifier: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.modelIdentifier = modelIdentifier
        self.localeIdentifier = localeIdentifier
        state = .recording
        segments = []
    }

    public var orderedSegments: [MeetingTranscriptSegment] {
        segments.sorted {
            if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
            if $0.source != $1.source { return $0.source.rawValue < $1.source.rawValue }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    public var plainText: String {
        plainText(includeOriginals: false)
    }

    public func plainText(includeOriginals: Bool) -> String {
        presentationSegments(includeOriginals: includeOriginals).map {
            let seconds = Int($0.startSeconds)
            return String(format: "[%02d:%02d:%02d]", seconds / 3600, seconds / 60 % 60, seconds % 60)
                + " [\($0.source.title)] \($0.text)"
        }.joined(separator: "\n\n")
    }
}

public actor MeetingTranscriptStore {
    private let fileURL: URL
    private let recordingFiles: MeetingRecordingFiles

    public init(fileURL: URL) {
        self.fileURL = fileURL
        recordingFiles = MeetingRecordingFiles(dataDirectory: fileURL.deletingLastPathComponent())
    }

    public func load(now: Date = Date(), recoverInterrupted: Bool = false) throws -> [MeetingTranscript] {
        try JSONFile.transaction {
            let original = try read()
            var records = try retained(original, now: now)
            if recoverInterrupted {
                for index in records.indices where records[index].state == .recording {
                    records[index].state = .interrupted
                    records[index].endedAt = now
                    records[index].issue = records[index].recording == nil
                        ? "The previous recording did not finish normally. Only saved text is available."
                        : "The previous session did not finish normally. Saved text and recoverable audio may be incomplete."
                }
            }
            if records != original { try JSONFile.write(records, to: fileURL) }
            return records
        }
    }

    public func save(_ record: MeetingTranscript, now: Date = Date()) throws -> [MeetingTranscript] {
        try JSONFile.transaction {
            try Self.validate(record)
            var records = try retained(read(), now: now, preserving: record.id)
            guard record.expiresAt > now || records.contains(where: { $0.id == record.id }) else {
                throw Failure.expired
            }
            if let index = records.firstIndex(where: { $0.id == record.id }) {
                let old = records[index]
                guard old.createdAt == record.createdAt, old.modelIdentifier == record.modelIdentifier,
                      old.localeIdentifier == record.localeIdentifier,
                      record.segments.starts(with: old.segments),
                      old.processing?.version == record.processing?.version,
                      old.processing?.cleansRepeatedFillers == record.processing?.cleansRepeatedFillers,
                      record.processing?.duplicates.starts(with: old.processing?.duplicates ?? []) ?? true,
                      old.recording?.retentionDays == record.recording?.retentionDays,
                      old.recording?.tracks.allSatisfy({ record.recording?.tracks.contains($0) == true }) ?? true,
                      old.recording?.isFinalized != true || record.recording?.isFinalized == true else {
                    throw Failure.conflict
                }
                records[index] = record
            } else {
                records.append(record)
            }
            records.sort { $0.createdAt > $1.createdAt }
            try JSONFile.write(records, to: fileURL)
            return records
        }
    }

    private func read() throws -> [MeetingTranscript] {
        let records = try JSONFile.read(MeetingTranscript.self, from: fileURL)
        var ids = Set<UUID>()
        for record in records {
            try Self.validate(record)
            guard ids.insert(record.id).inserted else { throw Failure.invalid }
        }
        return records
    }

    private func retained(
        _ records: [MeetingTranscript], now: Date, preserving protectedID: UUID? = nil
    ) throws -> [MeetingTranscript] {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalid }
        let expired = records.filter { $0.id != protectedID && $0.expiresAt <= now }
        for record in expired where record.recording != nil {
            try recordingFiles.remove(sessionID: record.id)
        }
        return records.filter { $0.id == protectedID || $0.expiresAt > now }
    }

    private static func validate(_ record: MeetingTranscript) throws {
        guard record.createdAt.timeIntervalSinceReferenceDate.isFinite,
              !record.modelIdentifier.isEmpty, !record.localeIdentifier.isEmpty,
              record.endedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 >= record.createdAt }) ?? true,
              record.state == .recording || record.endedAt != nil else { throw Failure.invalid }
        if let recording = record.recording {
            guard recording.retentionDays > 0,
                  record.expiresAt <= .distantFuture,
                  Set(recording.tracks.map(\.source)).count == recording.tracks.count else { throw Failure.invalid }
            for track in recording.tracks {
                guard track.startSeconds.isFinite, track.startSeconds >= 0,
                      track.duration.isFinite, track.duration > 0 else { throw Failure.invalid }
            }
        }
        var ids = Set<UUID>()
        for segment in record.segments {
            guard ids.insert(segment.id).inserted, hasNonblankText(segment.text), segment.text.count <= 16_000,
                  segment.startSeconds.isFinite, segment.endSeconds.isFinite,
                  segment.startSeconds >= 0, segment.endSeconds >= segment.startSeconds,
                  segment.endSeconds < Double(Int.max / 2) else { throw Failure.invalid }
            guard (segment.utteranceID == nil) == (segment.boundary == nil) else { throw Failure.invalid }
        }
        if let processing = record.processing {
            guard processing.version == 1 else { throw Failure.invalid }
            let segments = Dictionary(uniqueKeysWithValues: record.segments.map { ($0.id, $0) })
            var hidden = Set<UUID>()
            for duplicate in processing.duplicates {
                guard hidden.insert(duplicate.microphoneID).inserted,
                      let microphone = segments[duplicate.microphoneID], microphone.source == .microphone,
                      !duplicate.systemIDs.isEmpty,
                      Set(duplicate.systemIDs).count == duplicate.systemIDs.count else { throw Failure.invalid }
                for id in duplicate.systemIDs {
                    guard let system = segments[id], system.source == .system,
                          system.startSeconds < microphone.endSeconds + 0.7,
                          system.endSeconds > microphone.startSeconds - 0.7 else { throw Failure.invalid }
                }
            }
        }
    }

    public enum Failure: Error, LocalizedError {
        case invalid, conflict, expired
        public var errorDescription: String? {
            switch self {
            case .invalid: "The meeting transcript contains invalid data."
            case .conflict: "Saving would replace previously saved meeting text. No data was changed."
            case .expired: "This meeting is outside its retention window. Export its held results before closing."
            }
        }
    }
}
