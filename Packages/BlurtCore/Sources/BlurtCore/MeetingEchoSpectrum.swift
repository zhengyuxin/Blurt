import Accelerate
import Foundation

final class MeetingEchoSpectrum {
    private let setup: vDSP_DFT_Setup
    private let size: Int
    private let window: [Float]

    init(size: Int, windowLength: Int? = nil) throws {
        guard let setup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD) else {
            throw Failure.unavailable
        }
        self.setup = setup
        self.size = size
        let count = windowLength ?? size
        window = (0..<count).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(count - 1))) }
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    private func transform(_ samples: [Float], range: Range<Int>) throws -> (real: [Float], imaginary: [Float]) {
        let mean = samples[range].reduce(0.0) { $0 + Double($1) } / Double(range.count)
        var input = [Float](repeating: 0, count: size)
        for index in 0..<range.count { input[index] = (samples[range.lowerBound + index] - Float(mean)) * window[index] }
        let imaginary = [Float](repeating: 0, count: size)
        var realOutput = [Float](repeating: 0, count: size)
        var imaginaryOutput = [Float](repeating: 0, count: size)
        vDSP_DFT_Execute(setup, input, imaginary, &realOutput, &imaginaryOutput)
        guard realOutput.allSatisfy(\.isFinite), imaginaryOutput.allSatisfy(\.isFinite) else { throw Failure.invalidAudio }
        return (realOutput, imaginaryOutput)
    }

    static func bandPowers(_ samples: [Float]) throws -> [[Float]] {
        guard samples.count >= 320 else { return Array(repeating: [], count: 4) }
        let fft = try MeetingEchoSpectrum(size: 512, windowLength: 320)
        // Four voice bands from 125 Hz to 4 kHz at the capture stream's 16 kHz rate.
        let bands = [4..<16, 16..<32, 32..<64, 64..<128]
        var result = Array(repeating: [Float](), count: bands.count)
        for start in stride(from: 0, through: samples.count - 320, by: 320) {
            let transformed = try fft.transform(samples, range: start..<(start + 320))
            for (band, bins) in bands.enumerated() {
                let power = bins.reduce(0.0) { sum, bin in
                    sum + Double(transformed.real[bin]) * Double(transformed.real[bin])
                        + Double(transformed.imaginary[bin]) * Double(transformed.imaginary[bin])
                }
                guard power.isFinite, power <= Double(Float.greatestFiniteMagnitude) else { throw Failure.invalidAudio }
                result[band].append(Float(power))
            }
        }
        return result
    }

    func coherence(reference: [Float], microphone: [Float], range: Range<Int>) throws -> Double {
        guard range.count >= size * 2 else { return 0 }
        var xx = [Double](repeating: 0, count: size / 2 + 1)
        var yy = xx, crossReal = xx, crossImaginary = xx
        for start in stride(from: range.lowerBound, through: range.upperBound - size, by: size / 2) {
            let x = try transform(reference, range: start..<(start + size))
            let y = try transform(microphone, range: start..<(start + size))
            for bin in xx.indices {
                let xr = Double(x.real[bin]), xi = Double(x.imaginary[bin])
                let yr = Double(y.real[bin]), yi = Double(y.imaginary[bin])
                xx[bin] += xr * xr + xi * xi
                yy[bin] += yr * yr + yi * yi
                crossReal[bin] += xr * yr + xi * yi
                crossImaginary[bin] += xi * yr - xr * yi
            }
        }
        var weight = 0.0, sum = 0.0
        for bin in xx.indices {
            let frequency = Double(bin) * 1_000 / Double(size)
            guard frequency >= 70, frequency <= 450, xx[bin] > 1e-15, yy[bin] > 1e-15 else { continue }
            let coherence = (crossReal[bin] * crossReal[bin] + crossImaginary[bin] * crossImaginary[bin])
                / (xx[bin] * yy[bin])
            weight += xx[bin]
            sum += min(1, coherence) * xx[bin]
        }
        return weight > 0 ? sum / weight : 0
    }

    enum Failure: Error, LocalizedError {
        case unavailable, invalidAudio
        var errorDescription: String? {
            "Meeting echo spectral analysis could not process the audio. Original results have been retained."
        }
    }
}
