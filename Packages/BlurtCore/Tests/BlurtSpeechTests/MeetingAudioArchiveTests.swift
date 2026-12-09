import AVFoundation
import BlurtCore
import Foundation
import Testing
@testable import BlurtSpeech

@Suite("Meeting audio archive")
struct MeetingAudioArchiveTests {
    @Test func unreadableStagingIsPreservedRatherThanReportedAsAnEmptySuccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        let archive = MeetingAudioArchive(files: files, sessionID: id)
        try await archive.prepare()
        let staged = try files.url(sessionID: id, filename: "microphone.caf")
        try Data([1, 2, 3]).write(to: staged)
        await #expect(throws: (any Error).self) { try await archive.finish() }
        #expect(try Data(contentsOf: staged) == Data([1, 2, 3]))
    }

    @Test func failedSecondTrackKeepsFirstExportableAndRetryRecoversTheRest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        let archive = MeetingAudioArchive(files: files, sessionID: id)
        try await archive.prepare()
        for source in MeetingAudioSource.allCases {
            try await archive.append([Float](repeating: 0.1, count: 16_000), source: source, at: 1)
        }
        await archive.closeStaging()
        let microphone = try files.url(sessionID: id, filename: "microphone.caf")
        let backup = directory.appendingPathComponent("microphone-backup.caf")
        try FileManager.default.copyItem(at: microphone, to: backup)
        try Data([0]).write(to: microphone)
        await #expect(throws: (any Error).self) { try await archive.finish() }
        #expect(try await archive.availableTracks().map(\.source) == [.system])
        try FileManager.default.removeItem(at: microphone)
        try FileManager.default.copyItem(at: backup, to: microphone)
        #expect(try await archive.finish().count == 2)
    }

    @Test func dualTracksFinalizeToReadableM4AAndKeepOffsets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        let archive = MeetingAudioArchive(files: files, sessionID: id)
        try await archive.prepare()
        for source in MeetingAudioSource.allCases {
            let amplitude: Float = source == .system ? 0.1 : 0.5
            let samples = (0..<16_000).map { amplitude * sin(Float($0) * 0.1) }
            try await archive.append(samples, source: source, at: source == .system ? 1 : 2)
        }
        let tracks = try await archive.finish()
        #expect(tracks.count == 2)
        for track in tracks {
            #expect(track.startSeconds == (track.source == .system ? 1 : 2))
            #expect(abs(track.duration - 1) < 0.1)
            let url = try files.url(sessionID: id, filename: "\(track.source.rawValue).m4a")
            let reader = try AVAudioFile(forReading: url)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 16_000))
            try reader.read(into: buffer)
            let channel = try #require(buffer.floatChannelData?[0])
            let energy = (0..<Int(buffer.frameLength)).reduce(0.0) { $0 + Double(channel[$1] * channel[$1]) }
            #expect(energy / Double(buffer.frameLength) > (track.source == .system ? 0.001 : 0.05))
            #expect(!FileManager.default.fileExists(
                atPath: try files.url(sessionID: id, filename: "\(track.source.rawValue).caf").path
            ))
        }
        #expect(try await archive.finish() == tracks)
        await #expect(throws: (any Error).self) {
            try await archive.append([0], source: .system, at: 2)
        }
    }

    @Test func stagedAudioRecoversAndGapsStayOnTheSessionTimeline() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        var archive: MeetingAudioArchive? = MeetingAudioArchive(files: files, sessionID: id)
        try await archive?.prepare()
        try await archive?.append([Float](repeating: 0.2, count: 16_000), source: .microphone, at: 0.5)
        try await archive?.append([Float](repeating: 0.2, count: 16_000), source: .microphone, at: 2.5)
        await archive?.closeStaging()
        archive = nil
        let recovered = MeetingAudioArchive(files: files, sessionID: id)
        let tracks = try await recovered.finish()
        #expect(tracks.count == 1)
        #expect(tracks.first?.startSeconds == 0.5)
        #expect(abs(try #require(tracks.first?.duration) - 3) < 0.1)
    }

    @Test func filesystemFailureNeverReportsSuccessfulRecording() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BlurtArchive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = MeetingRecordingFiles(dataDirectory: directory)
        let id = UUID()
        let archive = MeetingAudioArchive(files: files, sessionID: id)
        try await archive.prepare()
        try FileManager.default.createDirectory(
            at: files.url(sessionID: id, filename: "microphone.caf"), withIntermediateDirectories: false
        )
        await #expect(throws: (any Error).self) {
            try await archive.append([0.1], source: .microphone, at: 0)
        }
    }
}
