import Foundation

public enum MeetingChunkBoundary: String, Codable, Sendable {
    case capacity, pause, gap, stop
}

public struct MeetingAudioChunk: Sendable {
    public let id = UUID()
    public let source: MeetingAudioSource
    public let startSeconds: Double
    public let samples: [Float]
    public let utteranceID: UUID
    public let boundary: MeetingChunkBoundary
    public var endSeconds: Double { startSeconds + Double(samples.count) / 16_000 }
}

// Each source keeps at most eight seconds of PCM. No prefix is dropped or duplicated.
public struct MeetingAudioChunker: Sendable {
    public static let maximumSamples = 8 * 16_000
    public static let valleySearchStartSamples = 6 * 16_000
    private static let valleyTailGuardSamples = 3_200
    private let source: MeetingAudioSource
    private var buffer: [Float] = []
    private var start: Double?
    private var expectedNext: Double?
    private var hasNonQuietAudio = false
    private var utteranceID = UUID()
    private var quietSamples = 0
    private var utteranceSamples = 0

    public init(source: MeetingAudioSource) { self.source = source }
    public var bufferedSampleCount: Int { buffer.count }

    public mutating func append(_ samples: [Float], at seconds: Double) throws -> [MeetingAudioChunk] {
        guard seconds.isFinite, seconds >= 0, samples.count <= Self.maximumSamples,
              samples.allSatisfy(\.isFinite) else { throw Failure.invalidInput }
        guard !samples.isEmpty else { return [] }
        var result: [MeetingAudioChunk] = []
        if let expectedNext, abs(seconds - expectedNext) > 0.5 {
            if let tail = flush(boundary: .gap) { result.append(tail) }
        }
        var offset = 0
        while offset < samples.count {
            if start == nil { start = seconds + Double(offset) / 16_000 }
            let count = min(320 - buffer.count % 320, samples.count - offset)
            buffer.append(contentsOf: samples[offset..<(offset + count)])
            utteranceSamples = min(8_000, utteranceSamples + count)
            offset += count
            if buffer.count.isMultiple(of: 320) {
                if isQuietFrame(at: buffer.count - 320) {
                    quietSamples = min(6_400, quietSamples + 320)
                } else {
                    hasNonQuietAudio = true
                    quietSamples = 0
                }
                if hasNonQuietAudio, utteranceSamples >= 8_000, quietSamples >= 6_400,
                   let paused = flush(boundary: .pause) {
                    result.append(paused)
                }
            }
            if buffer.count == Self.maximumSamples {
                if hasNonQuietAudio, let cut = valleyCutOffset(),
                   let chunk = flushPrefix(count: cut, boundary: .capacity) {
                    result.append(chunk)
                } else if let complete = flush(boundary: .capacity) {
                    result.append(complete)
                }
            }
        }
        expectedNext = seconds + Double(samples.count) / 16_000
        return result
    }

    private func valleyCutOffset() -> Int? {
        let upper = Self.maximumSamples - Self.valleyTailGuardSamples
        var minEnergy = Double.infinity
        var bestEnd: Int?
        var totalEnergy = 0.0
        var frameCount = 0
        var offset = Self.valleySearchStartSamples
        while offset + 320 <= upper {
            let energy = frameEnergy(at: offset)
            totalEnergy += energy
            frameCount += 1
            if energy < minEnergy {
                minEnergy = energy
                bestEnd = offset + 320
            }
            offset += 320
        }
        guard frameCount > 0 else { return nil }
        let meanEnergy = totalEnergy / Double(frameCount)
        guard meanEnergy > 0, minEnergy <= meanEnergy * 0.35 else { return nil }
        return bestEnd
    }

    private func frameEnergy(at offset: Int) -> Double {
        buffer[offset..<(offset + 320)].reduce(0.0) { $0 + Double($1) * Double($1) }
    }

    private func isQuietFrame(at offset: Int) -> Bool {
        frameEnergy(at: offset) < 320 * 0.003 * 0.003
    }

    public mutating func finish() -> MeetingAudioChunk? {
        flush(boundary: .stop)
    }

    private mutating func flushPrefix(count: Int, boundary: MeetingChunkBoundary) -> MeetingAudioChunk? {
        guard let start, count > 0, count < buffer.count else { return nil }
        let prefix = Array(buffer[0..<count])
        let remainder = Array(buffer[count..<buffer.count])
        let chunk = MeetingAudioChunk(
            source: source, startSeconds: start, samples: prefix, utteranceID: utteranceID, boundary: boundary
        )
        buffer = remainder
        self.start = start + Double(count) / 16_000
        hasNonQuietAudio = false
        quietSamples = 0
        utteranceSamples = min(8_000, remainder.count)
        var offset = 0
        while offset + 320 <= remainder.count {
            if isQuietFrame(at: offset) {
                quietSamples = min(6_400, quietSamples + 320)
            } else {
                hasNonQuietAudio = true
                quietSamples = 0
            }
            offset += 320
        }
        return chunk
    }

    private mutating func flush(boundary: MeetingChunkBoundary) -> MeetingAudioChunk? {
        defer {
            if boundary != .capacity {
                hasNonQuietAudio = false
                quietSamples = 0
                utteranceSamples = 0
                utteranceID = UUID()
            }
        }
        guard let start, !buffer.isEmpty else { return nil }
        let chunk = MeetingAudioChunk(
            source: source, startSeconds: start, samples: buffer, utteranceID: utteranceID, boundary: boundary
        )
        buffer = []
        self.start = nil
        if boundary == .stop || boundary == .gap { expectedNext = nil }
        return chunk
    }

    public enum Failure: Error { case invalidInput }
}
