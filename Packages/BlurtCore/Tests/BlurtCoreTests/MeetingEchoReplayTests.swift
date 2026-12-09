import AVFoundation
import Foundation
import Testing
@testable import BlurtCore

@Suite("Opt-in local speaker echo replay")
struct MeetingEchoReplayTests {
    private struct Cue {
        let number: Int
        let segment: MeetingTranscriptSegment
    }
    private struct Event {
        let end: Double
        let cue: Cue?
        let systemRange: Range<Int>?
        let id: UUID
    }

    private enum Failure: Error { case invalidExport, missingTrackOffset, invalidAudio }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLURT_ECHO_REPLAY_PREFIX"] != nil), arguments: [false, true])
    func replayConfirmedSpeakerOnlySession(unrelatedReference: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let prefix = environment["BLURT_ECHO_REPLAY_PREFIX"] else { throw Failure.invalidExport }
        let cues = try readCues(URL(fileURLWithPath: prefix + ".srt"))
        let microphoneCues = cues.filter { $0.segment.source == .microphone }
        var audio: [MeetingAudioSource: [Float]] = [:]
        var offsets: [MeetingAudioSource: Double] = [:]
        for source in MeetingAudioSource.allCases {
            let samples = try readAudio(URL(fileURLWithPath: prefix + "-\(source.rawValue).m4a"))
            let matching = cues.filter { $0.segment.source == source }
            guard let first = matching.map(\.segment.startSeconds).min(),
                  let last = matching.map(\.segment.endSeconds).max() else { throw Failure.invalidExport }
            let explicit = environment["BLURT_ECHO_\(source.rawValue.uppercased())_OFFSET"].flatMap(Double.init)
            if let explicit { offsets[source] = explicit }
            else {
                guard abs(last - first - Double(samples.count) / 16_000) <= 0.005 else {
                    throw Failure.missingTrackOffset
                }
                offsets[source] = first
            }
            audio[source] = samples
            print("REPLAY \(source.rawValue) duration=\(Double(samples.count) / 16_000) offset=\(offsets[source] ?? -1) inferred=\(explicit == nil)")
        }
        let processor = MeetingTranscriptProcessor()
        var suppressed = Set<UUID>()
        if unrelatedReference {
            guard let system = audio[.system], system.count > 160_000 else { throw Failure.invalidAudio }
            audio[.system] = Array(system.dropFirst(160_000)) + [Float](repeating: 0, count: 160_000)
        }
        var events = cues.map { Event(end: $0.segment.endSeconds, cue: $0, systemRange: nil, id: $0.segment.id) }
        guard let systemSamples = audio[.system], let systemOffset = offsets[.system] else { throw Failure.invalidAudio }
        for start in stride(from: 0, to: systemSamples.count, by: MeetingAudioChunker.maximumSamples) {
            let end = min(systemSamples.count, start + MeetingAudioChunker.maximumSamples)
            guard let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 10_000 + start / MeetingAudioChunker.maximumSamples)) else {
                throw Failure.invalidExport
            }
            events.append(Event(
                end: systemOffset + Double(end) / 16_000, cue: nil, systemRange: start..<end, id: id
            ))
        }
        for event in events.sorted(by: {
            $0.end == $1.end ? $0.id.uuidString < $1.id.uuidString : $0.end < $1.end
        }) {
            if let range = event.systemRange {
                let decisions = try await processor.observeSystemAudio(
                    id: event.id, startSeconds: systemOffset + Double(range.lowerBound) / 16_000,
                    samples: Array(systemSamples[range])
                )
                suppressed.formUnion(decisions.map(\.microphoneID))
                continue
            }
            guard let cue = event.cue else { throw Failure.invalidExport }
            let segment = cue.segment
            guard let samples = audio[segment.source], let offset = offsets[segment.source] else {
                throw Failure.invalidAudio
            }
            let start = Int(((segment.startSeconds - offset) * 16_000).rounded())
            let count = Int(((segment.endSeconds - segment.startSeconds) * 16_000).rounded())
            guard start >= 0, count > 0, count <= MeetingAudioChunker.maximumSamples,
                  start + count <= samples.count else { throw Failure.invalidAudio }
            let duplicates = try await processor.ingest(segment, samples: Array(samples[start..<(start + count)]))
            suppressed.formUnion(duplicates.map(\.microphoneID))
        }
        let missed = microphoneCues.filter { !suppressed.contains($0.segment.id) }.map(\.number)
        let unpairedStartup = microphoneCues.filter { $0.segment.startSeconds < systemOffset + 0.35 }
        let fullyReferenced = microphoneCues.filter { $0.segment.startSeconds >= systemOffset + 0.35 }
        print("REPLAY unrelated_reference=\(unrelatedReference) microphone_cues=\(microphoneCues.count) suppressed=\(suppressed.count) missed_cue_numbers=\(missed) unpaired_startup_cues=\(unpairedStartup.map(\.number))")
        #expect(!microphoneCues.isEmpty)
        if unrelatedReference {
            #expect(suppressed.isEmpty, "Different recorded speech must not qualify as the microphone's echo reference.")
        } else {
            #expect(!fullyReferenced.isEmpty)
            let missedEligibleNumbers = fullyReferenced.filter { !suppressed.contains($0.segment.id) }.map(\.number)
            #expect(missedEligibleNumbers.isEmpty,
                    "Speaker-only cues with a complete reference must be suppressed; unpaired startup speech remains protected.")
        }
    }

    private func readAudio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        defer { file.close() }
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length <= 600 * 16_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw Failure.invalidAudio
        }
        try file.read(into: buffer)
        guard let samples = buffer.floatChannelData?[0], Int64(buffer.frameLength) == file.length else {
            throw Failure.invalidAudio
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
    }

    private func readCues(_ url: URL) throws -> [Cue] {
        let text = try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
        return try text.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { block in
            let lines = block.components(separatedBy: "\n")
            guard lines.count >= 3, let number = Int(lines[0]),
                  let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number)) else {
                throw Failure.invalidExport
            }
            let timing = lines[1].components(separatedBy: " --> ")
            guard timing.count == 2 else { throw Failure.invalidExport }
            let body = lines.dropFirst(2).joined(separator: "\n")
            let source: MeetingAudioSource
            let label: String
            if body.hasPrefix("[System audio] ") { source = .system; label = "[System audio] " }
            else if body.hasPrefix("[Microphone] ") { source = .microphone; label = "[Microphone] " }
            else { throw Failure.invalidExport }
            let content = String(body.dropFirst(label.count))
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
            return Cue(number: number, segment: .init(
                id: id, source: source, startSeconds: try seconds(timing[0]),
                endSeconds: try seconds(timing[1]), text: content
            ))
        }
    }

    private func seconds(_ clock: String) throws -> Double {
        let fields = clock.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        guard fields.count == 3 else { throw Failure.invalidExport }
        return fields[0] * 3_600 + fields[1] * 60 + fields[2]
    }
}
