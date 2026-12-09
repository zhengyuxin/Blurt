import Foundation

struct MeetingEchoEvidence: Sendable {
    let segment: MeetingTranscriptSegment
    let samples: [Float]
    let bandPowers: [[Float]]
    var hasTranscript = true
    var suppressed = false

    init(segment: MeetingTranscriptSegment, samples: [Float]) throws {
        self.segment = segment
        self.samples = stride(from: 0, to: samples.count - 15, by: 16).map { start in
            samples[start..<(start + 16)].reduce(0, +) / 16
        }
        bandPowers = try MeetingEchoSpectrum.bandPowers(samples)
    }
}

enum MeetingEchoMatcher {
    static func match(
        microphone: MeetingEchoEvidence, references: [MeetingEchoEvidence]
    ) throws -> [UUID]? {
        let candidates = references.filter {
            $0.segment.source == .system
                && $0.segment.endSeconds > microphone.segment.startSeconds - 0.35
                && $0.segment.startSeconds < microphone.segment.endSeconds + 0.35
        }.sorted { $0.segment.startSeconds < $1.segment.startSeconds }
        let referenceIDs = candidates.filter(\.hasTranscript).map(\.segment.id)
        guard microphone.samples.count >= 160, !referenceIDs.isEmpty else { return nil }
        guard isDistinctive(microphone.samples) else { return nil }

        let origin = microphone.segment.startSeconds - 0.35
        var reference = [Float](repeating: 0, count: microphone.samples.count + 700)
        var covered = [Bool](repeating: false, count: reference.count)
        for candidate in candidates {
            let offset = Int(((candidate.segment.startSeconds - origin) * 1_000).rounded())
            for index in candidate.samples.indices where reference.indices.contains(offset + index) {
                reference[offset + index] = candidate.samples[index]
                covered[offset + index] = true
            }
        }
        let input = microphone.samples
        var scores: [(offset: Int, score: Double)] = []
        for offset in stride(from: 0, through: 700, by: 2) {
            if let score = correlation(input, reference, covered: covered, offset: offset) {
                scores.append((offset, score))
            }
        }
        if var best = scores.max(by: { $0.score < $1.score }) {
            for offset in max(0, best.offset - 1)...min(700, best.offset + 1) {
                if let score = correlation(input, reference, covered: covered, offset: offset), score > best.score {
                    best = (offset, score)
                }
            }
            if best.score >= 0.94,
               !scores.contains(where: { abs($0.offset - best.offset) > 20 && $0.score > best.score - 0.04 }),
               consistentWindows(input, reference, covered: covered, offset: best.offset) {
                return referenceIDs
            }
        }
        return try MeetingRoomEchoMatcher.matches(
            microphone: microphone, candidates: candidates, reference: reference, covered: covered
        ) ? referenceIDs : nil
    }

    private static func correlation(
        _ input: [Float], _ reference: [Float], covered: [Bool], offset: Int
    ) -> Double? {
        var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        var count = 0
        for index in stride(from: 0, to: input.count, by: 4) {
            guard covered[offset + index] else {
                if abs(input[index]) > 0.001 { return nil }
                continue
            }
            let a = Double(reference[offset + index]), b = Double(input[index])
            x += a; y += b; xx += a * a; yy += b * b; xy += a * b
            count += 1
        }
        guard count >= 40 else { return nil }
        let n = Double(count)
        let varianceX = xx - x * x / n, varianceY = yy - y * y / n
        guard varianceX > n * 0.000001, varianceY > n * 0.000001 else { return nil }
        return abs(xy - x * y / n) / sqrt(varianceX * varianceY)
    }

    private static func isDistinctive(_ samples: [Float]) -> Bool {
        for shift in stride(from: 20, through: min(120, samples.count / 3), by: 2) {
            var xx = 0.0, yy = 0.0, xy = 0.0
            for index in stride(from: 0, to: samples.count - shift, by: 4) {
                let a = Double(samples[index]), b = Double(samples[index + shift])
                xx += a * a; yy += b * b; xy += a * b
            }
            if xx > 0, yy > 0, abs(xy) / sqrt(xx * yy) > 0.98 { return false }
        }
        return true
    }

    private static func consistentWindows(
        _ input: [Float], _ reference: [Float], covered: [Bool], offset: Int
    ) -> Bool {
        var voicedSamples = 0
        for start in stride(from: 0, to: input.count, by: 100) {
            let end = min(input.count, start + 100)
            var inputEnergy = 0.0, referenceEnergy = 0.0, cross = 0.0
            for index in start..<end {
                let a = Double(reference[offset + index]), b = Double(input[index])
                inputEnergy += b * b
                referenceEnergy += a * a
                cross += a * b
            }
            guard inputEnergy > Double(end - start) * 0.000001 else { continue }
            guard (start..<end).allSatisfy({ covered[offset + $0] || abs(input[$0]) <= 0.001 }),
                  referenceEnergy > 0 else { return false }
            let explained = cross * cross / (referenceEnergy * inputEnergy)
            guard explained >= 0.85 else { return false }
            voicedSamples += end - start
        }
        return voicedSamples >= 160
    }
}
