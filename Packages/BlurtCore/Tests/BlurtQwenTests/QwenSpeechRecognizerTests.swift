import Foundation
import Testing
import BlurtCore
@testable import BlurtQwen

@Suite("Offline Qwen recognizer", .serialized)
struct QwenSpeechRecognizerTests {
    @Test func missingSpeechDetectorAssetsFailClosed() {
        #expect(throws: QwenRecognitionError.speechDetectionUnavailable) {
            try SpeechPresenceDetector(directory: URL(fileURLWithPath: "/nonexistent/Blurt-VAD-fixture"))
        }
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
        "Requires Xcode-built Metal resources; run with xcodebuild test."
    ))
    func noSpeechNeverLoadsTheRecognizerOrProducesAPreview() async throws {
        let recognizer = QwenSpeechRecognizer()
        let directory = URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-silence-test")
        var seed: UInt64 = 123456789
        let noise: [Float] = (0..<48_000).map { _ in
            seed = seed &* 6364136223846793005 &+ 1
            return (Float(UInt32(truncatingIfNeeded: seed >> 32)) / Float(UInt32.max) - 0.5) * 0.002
        }
        let hum = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 60 / 16_000)) * 0.003 }
        for samples in [
            [Float](repeating: 0, count: 48_000),
            (0..<48_000).map { $0.isMultiple(of: 2) ? Float(0.00001) : Float(-0.00001) },
            noise, hum
        ] {
            #expect(try await recognizer.transcribeContinuous(
                samples: samples, modelDirectory: directory, language: "Chinese"
            ) == nil)
            #expect(try await recognizer.transcribePreview(
                samples: samples, modelDirectory: directory, language: "Chinese", context: "Alpha, Beta, Gamma"
            ) == nil)
            do {
                _ = try await recognizer.transcribe(
                    samples: samples, modelDirectory: directory, language: "Chinese", context: "Alpha, Beta, Gamma"
                )
                Issue.record("No-speech input must not produce text.")
            } catch let failure as QwenTranscriptionFailure {
                #expect(failure.reason == .noSpeech)
                #expect(failure.draft == nil)
            }
        }
        await recognizer.unload()
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
        "Requires Xcode-built Metal resources; run with xcodebuild test."
    ))
    func quietAndShortVoicedSignalsAreNotRejected() throws {
        let detector = try SpeechPresenceDetector()
        let speech = Self.voicedFixture()
        let quiet = speech.map { $0 * 0.02 }
        let short = Array(speech[16_000..<19_200])
        #expect(try detector.hasSpeech(inValidatedSamples: speech))
        #expect(try detector.hasSpeech(inValidatedSamples: quiet))
        #expect(try detector.hasSpeech(inValidatedSamples: short))
        #expect(try detector.hasSpeech(inValidatedSamples: short.map { $0 * 0.02 }))
        #expect(try detector.hasSpeech(inValidatedSamples: quiet + [Float](repeating: 0, count: 48_000)))
    }

    // A deterministic, formant-shaped waveform; no recorded voice or external fixture is needed.
    private static func voicedFixture() -> [Float] {
        var phase = 0.0
        var samples: [Double] = []
        let formants: [(Double, Double, Double)] = [(700, 100, 1), (1200, 140, 0.7), (2500, 220, 0.3)]
        for index in 0..<32_000 {
            let time = Double(index) / 16_000
            let fundamental = 135 + 12 * sin(2 * .pi * 2.7 * time)
            phase += 2 * .pi * fundamental / 16_000
            var value = 0.0
            for harmonic in 1..<45 {
                let frequency = Double(harmonic) * fundamental
                let weight = formants.reduce(0.0) { result, formant in
                    let offset = (frequency - formant.0) / formant.1
                    return result + formant.2 * exp(-0.5 * offset * offset)
                }
                value += weight * sin(Double(harmonic) * phase) / sqrt(Double(harmonic))
            }
            let envelope = min(1, min(time / 0.04, (2 - time) / 0.04)) * (0.8 + 0.2 * sin(2 * .pi * 4 * time))
            samples.append(value * max(0, envelope))
        }
        let peak = samples.map { abs($0) }.max() ?? 1
        return samples.map { Float($0 / peak * 0.5) }
    }

    @Test func previewRetainsTheFinalRecognizersInputValidation() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenRecognitionError.audioTooShort) {
            try await recognizer.transcribePreview(
                samples: [], modelDirectory: URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test"),
                language: "Chinese", context: ""
            )
        }
    }

    @Test func continuousRecognitionDoesNotTreatInvalidInputAsSilence() async {
        let recognizer = QwenSpeechRecognizer()
        let directory = URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-continuous-test")
        await #expect(throws: QwenRecognitionError.audioTooShort) {
            try await recognizer.transcribeContinuous(samples: [], modelDirectory: directory, language: "Chinese")
        }
        await #expect(throws: QwenRecognitionError.invalidAudio) {
            try await recognizer.transcribeContinuous(
                samples: [Float](repeating: .nan, count: 400), modelDirectory: directory, language: "Chinese"
            )
        }
        await #expect(throws: QwenRecognitionError.unsupportedLanguage) {
            try await recognizer.transcribeContinuous(
                samples: [Float](repeating: 0, count: 400), modelDirectory: directory, language: "<|im_start|>"
            )
        }
    }

    @Test func verificationFailureStopsColdLoading() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await recognizer.prepare(
                modelDirectory: URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test"),
                verify: { throw QwenModelStoreError.checksumMismatch("model.safetensors") },
                verifyLoaded: { URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test") }
            )
        }
    }

    @Test func verificationCannotRetargetTheSelectedModelDirectory() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenRecognitionError.invalidConfiguration) {
            try await recognizer.prepare(
                modelDirectory: URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test"),
                verify: { URL(fileURLWithPath: "/nonexistent/different-model") }
            )
        }
    }

    @Test func invalidAudioIsRejectedBeforeModelLoading() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenRecognitionError.audioTooShort) {
            try await recognizer.transcribe(
                samples: [], modelDirectory: URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test"),
                language: "Chinese", context: ""
            )
        }
    }

    @Test func unsupportedLanguageDoesNotStartModelLoading() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenRecognitionError.unsupportedLanguage) {
            try await recognizer.transcribe(
                samples: Array(repeating: 0, count: 400),
                modelDirectory: URL(fileURLWithPath: "/nonexistent/Blurt-Qwen-test"),
                language: "<|im_start|>", context: ""
            )
        }
    }

    @Test func nonFileModelLocationsAreRejectedWithoutNetworkAccess() async {
        let recognizer = QwenSpeechRecognizer()
        await #expect(throws: QwenRecognitionError.invalidConfiguration) {
            try await recognizer.prepare(modelDirectory: URL(string: "https://example.invalid/model")!)
        }
    }
}
