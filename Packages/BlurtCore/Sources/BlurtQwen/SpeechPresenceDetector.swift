import BlurtCore
import CryptoKit
import Foundation
import MLX
import MLXAudioVAD

// Owned and used only by QwenSpeechRecognizer's actor; state resets for every audio prefix.
final class SpeechPresenceDetector {
    private let model: SileroVAD

    init(directory: URL? = nil) throws {
        guard let directory = directory ?? Self.bundledDirectory(), directory.isFileURL else {
            throw QwenRecognitionError.speechDetectionUnavailable
        }
        do {
            try Self.verify(
                directory.appendingPathComponent("config.json"), bytes: 549,
                sha256: "f411ebae77d635372a636645fca4a4bb574b2da73e49b21bfef9685ae90e31bc"
            )
            try Self.verify(
                directory.appendingPathComponent("model.safetensors"), bytes: 2_179_454,
                sha256: "185e0bc3ee2c48ce425a37209fe917a1aca22ab6b85799430dd1b4894087a8b8"
            )
            model = try SileroVAD.fromModelDirectory(directory)
            model.train(false)
        } catch {
            throw QwenRecognitionError.speechDetectionUnavailable
        }
    }

    func hasSpeech(inValidatedSamples samples: [Float], allowsQuietSpeechBoost: Bool = true) throws -> Bool {
        try Task.checkCancellation()
        var peak: Float = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
        }
        // Below ~-86 dBFS even the 64x boost stays under 0.0032 and cannot contain speech.
        if peak < 5e-5 { return false }
        let audio = MLXArray(samples)
        if try detect(audio, sampleCount: samples.count) { return true }
        guard allowsQuietSpeechBoost else { return false }
        try Task.checkCancellation()
        // A fixed-gain second pass protects quiet speech without changing the ASR input
        // or rescaling earlier frames differently as a recording prefix grows.
        return try detect(clip(audio * 64, min: -1, max: 1), sampleCount: samples.count)
    }

    private func detect(_ audio: MLXArray, sampleCount: Int) throws -> Bool {
        let chunkSize = model.config.branch16k.chunkSize
        guard chunkSize == 512, model.config.branch16k.sampleRate == 16_000 else {
            throw QwenRecognitionError.speechDetectionUnavailable
        }
        var state = try model.initialState(sampleRate: 16_000)
        var voicedFrames = 0
        for offset in stride(from: 0, to: sampleCount, by: chunkSize) {
            try Task.checkCancellation()
            let count = min(chunkSize, sampleCount - offset)
            var chunk = audio[offset..<(offset + count)]
            if count < chunkSize {
                chunk = concatenated([chunk, MLXArray.zeros([chunkSize - count])])
            }
            let (prediction, nextState) = try model.feed(chunk: chunk, state: state, sampleRate: 16_000)
            let probability = prediction.item(Float.self)
            guard probability.isFinite, (0...1).contains(probability) else {
                throw QwenRecognitionError.speechDetectionUnavailable
            }
            state = nextState
            voicedFrames = probability >= 0.5 ? voicedFrames + 1 : 0
            // Two 32ms frames retain brief words without accepting a single isolated spike.
            if voicedFrames >= 2 { return true }
        }
        try Task.checkCancellation()
        return false
    }

    private static func verify(_ url: URL, bytes: Int, sha256: String) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == bytes else {
            throw QwenRecognitionError.speechDetectionUnavailable
        }
        let data = try Data(contentsOf: url)
        guard data.count == bytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw QwenRecognitionError.speechDetectionUnavailable
        }
    }

    private static func bundledDirectory() -> URL? {
        let owner = Bundle(for: ResourceAnchor.self)
        var roots = [Bundle.main.resourceURL, owner.resourceURL].compactMap { $0 }
        if Bundle.main.bundleURL.pathExtension != "app" {
            roots.append(Bundle.main.bundleURL)
            roots.append(owner.bundleURL.deletingLastPathComponent())
        }
        for root in roots {
            if let bundle = Bundle(url: root.appendingPathComponent("BlurtCore_BlurtQwen.bundle")),
               let directory = bundle.url(forResource: "SileroVAD", withExtension: nil) {
                return directory
            }
        }
        return nil
    }

    private final class ResourceAnchor: NSObject {}
}
