import AVFoundation
import BlurtCore
import Foundation

public actor MeetingAudioArchive {
    private let files: MeetingRecordingFiles
    private let sessionID: UUID
    private var writers: [MeetingAudioSource: AVAudioFile] = [:]
    private var offsets: [String: Double] = [:]
    private var closed = false
    private var result: [MeetingRecordingTrack]?
    private let sampleRate = 16_000.0

    public init(files: MeetingRecordingFiles, sessionID: UUID) {
        self.files = files
        self.sessionID = sessionID
    }

    public func prepare() throws { try files.prepare(sessionID: sessionID) }

    public func append(_ samples: [Float], source: MeetingAudioSource, at seconds: Double) throws {
        guard !closed else { throw Failure.closed }
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite),
              seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) / sampleRate else {
            throw Failure.invalidAudio
        }
        let writer: AVAudioFile
        if let existing = writers[source] {
            writer = existing
        } else {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                throw Failure.invalidAudio
            }
            offsets[source.rawValue] = seconds
            try JSONEncoder().encode(offsets).write(
                to: files.url(sessionID: sessionID, filename: "offsets.json"), options: .atomic
            )
            writer = try AVAudioFile(
                forWriting: files.url(sessionID: sessionID, filename: "\(source.rawValue).caf"),
                settings: format.settings
            )
            writers[source] = writer
        }
        guard let start = offsets[source.rawValue] else { throw Failure.invalidJournal }
        let position = (seconds - start) * sampleRate
        guard position >= 0, position < Double(Int64.max) else { throw Failure.invalidAudio }
        var gap = Int64(position.rounded()) - writer.framePosition
        // Preserve capture discontinuities on the recording timeline, not as spliced speech.
        while gap > 0 {
            try Task.checkCancellation()
            let count = Int(min(gap, 16_000))
            try write([Float](repeating: 0, count: count), to: writer)
            gap -= Int64(count)
        }
        try write(samples, to: writer)
    }

    private func write(_ samples: [Float], to file: AVAudioFile) throws {
        guard samples.count <= Int(UInt32.max),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)
              ), let channel = buffer.floatChannelData?[0] else { throw Failure.invalidAudio }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        channel.update(from: samples, count: samples.count)
        try file.write(from: buffer)
    }

    func closeStaging() {
        closed = true
        for writer in writers.values { writer.close() }
        writers = [:]
    }

    public func finish() throws -> [MeetingRecordingTrack] {
        if let result { return result }
        closeStaging()
        let journal = try files.url(sessionID: sessionID, filename: "offsets.json")
        if FileManager.default.fileExists(atPath: journal.path) {
            offsets = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: journal))
        }
        var tracks: [MeetingRecordingTrack] = []
        for source in MeetingAudioSource.allCases {
            let staged = try files.url(sessionID: sessionID, filename: "\(source.rawValue).caf")
            let destination = try files.url(sessionID: sessionID, filename: "\(source.rawValue).m4a")
            let hasStaging = FileManager.default.fileExists(atPath: staged.path)
            if !FileManager.default.fileExists(atPath: destination.path) {
                guard hasStaging else { continue }
                let reader = try AVAudioFile(forReading: staged)
                guard reader.length > 0 else { throw Failure.invalidAudio }
                try encode(reader, source: source, destination: destination)
            }
            guard let start = offsets[source.rawValue], start.isFinite, start >= 0 else {
                throw Failure.invalidJournal
            }
            let reader = try AVAudioFile(forReading: destination)
            guard reader.length > 0 else { throw Failure.invalidAudio }
            tracks.append(.init(
                source: source, startSeconds: start,
                duration: Double(reader.length) / reader.fileFormat.sampleRate
            ))
            reader.close()
            if hasStaging { try FileManager.default.removeItem(at: staged) }
        }
        result = tracks
        return tracks
    }

    public func availableTracks() throws -> [MeetingRecordingTrack] {
        let journal = try files.url(sessionID: sessionID, filename: "offsets.json")
        if FileManager.default.fileExists(atPath: journal.path) {
            offsets = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: journal))
        }
        return try MeetingAudioSource.allCases.compactMap { source in
            let url = try files.url(sessionID: sessionID, filename: "\(source.rawValue).m4a")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            guard let start = offsets[source.rawValue], start.isFinite, start >= 0 else {
                throw Failure.invalidJournal
            }
            let file = try AVAudioFile(forReading: url)
            defer { file.close() }
            guard file.length > 0 else { throw Failure.invalidAudio }
            return .init(source: source, startSeconds: start, duration: Double(file.length) / file.fileFormat.sampleRate)
        }
    }

    private func encode(_ reader: AVAudioFile, source: MeetingAudioSource, destination: URL) throws {
        let temporary = try files.url(sessionID: sessionID, filename: "\(source.rawValue)-encoding.m4a")
        if FileManager.default.fileExists(atPath: temporary.path) {
            guard try temporary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw MeetingRecordingFiles.Failure.unexpectedFile
            }
            try FileManager.default.removeItem(at: temporary)
        }
        let writer = try AVAudioFile(
            forWriting: temporary,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000
            ],
            commonFormat: .pcmFormatFloat32, interleaved: false
        )
        defer { writer.close(); reader.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 16_000) else {
            throw Failure.invalidAudio
        }
        while reader.framePosition < reader.length {
            try Task.checkCancellation()
            try reader.read(into: buffer)
            guard buffer.frameLength > 0 else { throw Failure.invalidAudio }
            try writer.write(from: buffer)
        }
        writer.close()
        let verification = try AVAudioFile(forReading: temporary)
        guard verification.length > 0 else { throw Failure.invalidAudio }
        verification.close()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    public enum Failure: Error, LocalizedError {
        case closed, invalidAudio, invalidJournal
        public var errorDescription: String? {
            switch self {
            case .closed: "The meeting audio archive is closed."
            case .invalidAudio: "The saved meeting audio is invalid or could not be finalized."
            case .invalidJournal: "The recording timing journal is missing or invalid. Staged audio has been preserved."
            }
        }
    }
}
