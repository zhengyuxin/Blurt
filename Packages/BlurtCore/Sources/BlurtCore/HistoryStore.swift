import Foundation

public actor HistoryStore {
    public enum PolishedUpdate: Sendable {
        case saved([TranscriptRecord])
        case missing([TranscriptRecord])
    }
    private let fileURL: URL
    private let retention: TimeInterval

    public init(fileURL: URL, retention: TimeInterval = 7 * 24 * 60 * 60) {
        self.fileURL = fileURL
        self.retention = retention
    }

    /// The earliest instant at which `load` or `purge` would drop one of `records`,
    /// or `nil` when there is nothing to expire.
    public nonisolated func nextExpiration(in records: [TranscriptRecord]) -> Date? {
        records.lazy.map(\.createdAt).min()?.addingTimeInterval(retention)
    }

    /// Expires entries at the retention boundary and persists the removal.
    public func load(now: Date = Date()) throws -> [TranscriptRecord] {
        try JSONFile.transaction {
            let cutoff = try expirationCutoff(now: now)
            let records = try readValidated()
            let retained = retained(records, after: cutoff)
            if retained.count != records.count {
                try JSONFile.write(retained, to: fileURL, version: 2)
            }
            return retained
        }
    }

    public func append(_ record: TranscriptRecord, now: Date = Date()) throws -> [TranscriptRecord] {
        try JSONFile.transaction {
            let cutoff = try expirationCutoff(now: now)
            try Self.validate(record)
            var records = try readValidated()
            if let existing = records.first(where: { $0.id == record.id }) {
                var existingOriginal = existing
                existingOriginal.polished = nil
                var incomingOriginal = record
                incomingOriginal.polished = nil
                // String equality alone permits canonically equivalent but different bytes.
                guard existingOriginal == incomingOriginal,
                      record.polished == nil || record.polished == existing.polished,
                      existing.text.utf8.elementsEqual(record.text.utf8),
                      existing.localeIdentifier.utf8.elementsEqual(record.localeIdentifier.utf8) else {
                    throw PersistenceError.conflictingHistoryRecord(record.id)
                }
            } else {
                records.append(record)
            }
            let retained = retained(records, after: cutoff)
            try JSONFile.write(retained, to: fileURL, version: 2)
            return retained
        }
    }

    public func attachPolished(_ polished: BilingualText, to id: UUID, now: Date = Date()) throws -> PolishedUpdate {
        try JSONFile.transaction {
            let cutoff = try expirationCutoff(now: now)
            let existing = try readValidated()
            var records = retained(existing, after: cutoff)
            guard let index = records.firstIndex(where: { $0.id == id }) else {
                if records.count != existing.count { try JSONFile.write(records, to: fileURL, version: 2) }
                return .missing(records)
            }
            records[index].polished = polished
            try Self.validate(records[index])
            try JSONFile.write(records, to: fileURL, version: 2)
            return .saved(records)
        }
    }

    public func delete(id: UUID, now: Date = Date()) throws -> [TranscriptRecord] {
        try JSONFile.transaction {
            let cutoff = try expirationCutoff(now: now)
            let records = try readValidated()
            let retained = retained(records.filter { $0.id != id }, after: cutoff)
            if retained.count != records.count {
                try JSONFile.write(retained, to: fileURL, version: 2)
            }
            return retained
        }
    }

    /// Does not treat a corrupt or unsupported document as permission to replace it.
    public func clear() throws {
        try JSONFile.transaction {
            _ = try readValidated()
            try JSONFile.write([TranscriptRecord](), to: fileURL, version: 2)
        }
    }

    public func purge(now: Date = Date()) throws -> [TranscriptRecord] {
        try load(now: now)
    }

    private func expirationCutoff(now: Date) throws -> Date {
        guard retention.isFinite, retention >= 0 else { throw PersistenceError.invalidRetention }
        let time = now.timeIntervalSinceReferenceDate
        let cutoff = time - retention
        guard time.isFinite, cutoff.isFinite else { throw PersistenceError.invalidTimestamp }
        return Date(timeIntervalSinceReferenceDate: cutoff)
    }

    private func readValidated() throws -> [TranscriptRecord] {
        let records = try JSONFile.read(TranscriptRecord.self, from: fileURL, supportedVersions: [1, 2])
        var identifiers = Set<UUID>()
        for record in records {
            try Self.validate(record)
            guard identifiers.insert(record.id).inserted else {
                throw PersistenceError.duplicateIdentifier(record.id)
            }
        }
        return records
    }

    private static func validate(_ record: TranscriptRecord) throws {
        guard hasNonblankText(record.text),
              record.createdAt.timeIntervalSinceReferenceDate.isFinite else {
            throw PersistenceError.invalidHistoryRecord(record.id)
        }
        if let duration = record.processingMilliseconds, !duration.isFinite || duration < 0 {
            throw PersistenceError.invalidHistoryRecord(record.id)
        }
        if let polished = record.polished {
            guard record.kind == .finalized,
                  [polished.chinese, polished.english].allSatisfy({
                      hasNonblankText($0) && $0.count <= 16_000
                  }) else { throw PersistenceError.invalidHistoryRecord(record.id) }
        }
    }

    private func retained(_ records: [TranscriptRecord], after cutoff: Date) -> [TranscriptRecord] {
        records.filter { $0.createdAt > cutoff }.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
