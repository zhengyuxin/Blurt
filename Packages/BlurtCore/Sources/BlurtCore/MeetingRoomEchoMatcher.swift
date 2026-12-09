import Foundation

enum MeetingRoomEchoMatcher {
    static func matches(
        microphone: MeetingEchoEvidence, candidates: [MeetingEchoEvidence],
        reference: [Float], covered: [Bool]
    ) throws -> Bool {
        let frames = microphone.bandPowers[0].count
        guard frames >= 16 else { return false }
        let input = microphone.samples
        let centered = microphone.bandPowers.map(centeredLogPower)
        var bestAverage = -1.0, bestSupported = -1.0, bestOffset = 0
        for offset in stride(from: 0, through: 700, by: 5) {
            let delay = Double(350 - offset) / 1_000
            var powers = Array(repeating: [Float](repeating: 0, count: frames), count: 4)
            var candidateIndex = 0
            for frame in 0..<frames {
                let time = microphone.segment.startSeconds + Double(frame) * 0.02 - delay
                while candidateIndex < candidates.count, candidates[candidateIndex].segment.endSeconds <= time {
                    candidateIndex += 1
                }
                guard candidateIndex < candidates.count else { break }
                let candidate = candidates[candidateIndex]
                guard time >= candidate.segment.startSeconds, !candidate.bandPowers[0].isEmpty else { continue }
                let position = (time - candidate.segment.startSeconds) * 50
                let low = min(Int(position), candidate.bandPowers[0].count - 1)
                let high = min(low + 1, candidate.bandPowers[0].count - 1)
                let fraction = Float(position - floor(position))
                for band in 0..<4 {
                    powers[band][frame] = candidate.bandPowers[band][low] * (1 - fraction)
                        + candidate.bandPowers[band][high] * fraction
                }
            }
            let scores = (0..<4).map { correlation(centered[$0], centeredLogPower(powers[$0])) }
            let average = scores.reduce(0, +) / 4
            if average > bestAverage {
                bestAverage = average
                bestSupported = scores.sorted().suffix(3).reduce(0, +) / 3
                bestOffset = offset
            }
        }
        guard bestAverage >= 0.75, bestSupported >= 0.85 else { return false }
        guard input.indices.allSatisfy({ covered[bestOffset + $0] || abs(input[$0]) <= 0.001 }) else { return false }
        let aligned = Array(reference[bestOffset..<(bestOffset + input.count)])
        let fft = try MeetingEchoSpectrum(size: input.count >= 512 ? 256 : 128)
        let score = try fft.coherence(reference: aligned, microphone: input, range: input.indices)
        guard score >= (input.count < 2_000 ? 0.8 : 0.5) else { return false }
        return try nearEndIsAbsent(reference: aligned, microphone: input)
    }

    private static func centeredLogPower(_ powers: [Float]) -> [Double] {
        let floor = Double(powers.max() ?? 0) * 0.003
        let values = powers.map { log(max(Double($0), floor) + 1e-15) }
        let mean = values.reduce(0, +) / Double(max(1, values.count))
        return values.map { $0 - mean }
    }

    private static func correlation(_ x: [Double], _ y: [Double]) -> Double {
        var xx = 0.0, yy = 0.0, xy = 0.0
        for index in x.indices {
            xx += x[index] * x[index]
            yy += y[index] * y[index]
            xy += x[index] * y[index]
        }
        return xx > 1e-10 && yy > 1e-10 ? xy / sqrt(xx * yy) : 0
    }

    private static func nearEndIsAbsent(reference: [Float], microphone: [Float]) throws -> Bool {
        guard microphone.count >= 512 else { return true }
        let starts = Array(stride(from: 0, through: microphone.count - 512, by: 256))
        let sourcePowers = starts.map { power(reference, start: $0) }
        let microphonePowers = starts.map { power(microphone, start: $0) }
        let sourcePeak = sourcePowers.max() ?? 0
        let microphonePeak = microphonePowers.max() ?? 0
        guard sourcePeak > 1e-8, microphonePeak > 1e-8 else { return false }
        let fft = try MeetingEchoSpectrum(size: 128)
        for index in starts.indices {
            // Check phase consistency even when microphone gain amplifies quiet playback.
            if sourcePowers[index] > sourcePeak * 0.02 || microphonePowers[index] > microphonePeak * 0.02 {
                let start = starts[index]
                let coherence = try fft.coherence(reference: reference, microphone: microphone, range: start..<(start + 512))
                guard coherence >= 0.4 else { return false }
            }
        }
        return true
    }

    private static func power(_ samples: [Float], start: Int) -> Double {
        samples[start..<(start + 512)].reduce(0) { $0 + Double($1) * Double($1) } / 512
    }
}
