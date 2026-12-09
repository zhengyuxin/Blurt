import AVFoundation
import BlurtCore
import BlurtQwen
import Darwin
import Foundation

@main
enum BlurtQwenProbe {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            let directory = URL(
                fileURLWithPath: try value("--model-directory", in: arguments), isDirectory: true
            )
            let audio = URL(fileURLWithPath: try value("--audio", in: arguments))
            let language = try value("--language", in: arguments)
            let samples = try readMonoAudio(audio)
            let recognizer = QwenSpeechRecognizer()
            let data: Data
            var previewPassed = true
            if arguments.contains("--live-preview") {
                let result = try await livePreview(
                    recognizer: recognizer, directory: directory, samples: samples, language: language
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                data = try encoder.encode(result)
                previewPassed = result.draftBeforeRecordingEnded && result.previewFailure == nil
            } else {
                let start = ContinuousClock.now
                let text = try await recognizer.transcribe(
                    samples: samples, modelDirectory: directory, language: language, context: ""
                )
                let result: [String: Any] = [
                    "modelDirectory": directory.path,
                    "audioSeconds": Double(samples.count) / Double(QwenAudioBuffer.sampleRate),
                    "processingSeconds": seconds(since: start),
                    "text": text
                ]
                data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            }
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
            await recognizer.unload()
            if !previewPassed {
                throw ProbeError("Live preview did not produce a valid draft before simulated recording ended.")
            }
        } catch {
            FileHandle.standardError.write(Data("Qwen probe failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    private static func livePreview(
        recognizer: QwenSpeechRecognizer, directory: URL, samples: [Float], language: String
    ) async throws -> LivePreviewReport {
        try await recognizer.prepare(modelDirectory: directory)
        let start = ContinuousClock.now
        let log = PreviewLog(start: start)
        let preview = RollingTranscriptionPreview(
            transcribe: {
                try await recognizer.transcribePreview(
                    samples: $0, modelDirectory: directory, language: language, context: ""
                )
            },
            onDraft: { await log.record($0) },
            onFailure: { await log.fail($0.localizedDescription) }
        )
        await preview.enable()
        var audio = QwenAudioBuffer()
        var nextPreview = QwenAudioBuffer.firstPreviewSampleCount
        let frameSize = QwenAudioBuffer.sampleRate / 10
        do {
            for offset in stride(from: 0, to: samples.count, by: frameSize) {
                let end = min(offset + frameSize, samples.count)
                let deadline = start.advanced(by: .seconds(Double(end) / Double(QwenAudioBuffer.sampleRate)))
                try await Task.sleep(until: deadline, clock: .continuous)
                try audio.append(Array(samples[offset..<end]))
                if audio.sampleCount >= nextPreview {
                    nextPreview = audio.nextPreviewSampleCount
                    await preview.offer(try audio.finish())
                }
            }
        } catch {
            await preview.finish()
            throw error
        }
        let recordingSeconds = seconds(since: start)
        let finishing = ContinuousClock.now
        await preview.finish()
        let previewDrainSeconds = seconds(since: finishing)
        let inferenceStarted = ContinuousClock.now
        let text = try await recognizer.transcribe(
            samples: try audio.finish(), modelDirectory: directory, language: language, context: ""
        )
        let observations = await log.observations
        return LivePreviewReport(
            modelDirectory: directory.path,
            audioSeconds: Double(samples.count) / Double(QwenAudioBuffer.sampleRate),
            recordingSeconds: recordingSeconds, finalizationSeconds: seconds(since: finishing),
            previewDrainSeconds: previewDrainSeconds, finalInferenceSeconds: seconds(since: inferenceStarted),
            drafts: observations, finalText: text, previewFailure: await log.failure,
            draftBeforeRecordingEnded: observations.contains {
                $0.elapsedSeconds < recordingSeconds && $0.text?.isEmpty == false
            }
        )
    }

    private static func value(_ name: String, in arguments: [String]) throws -> String {
        guard let index = arguments.firstIndex(of: name),
              index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
            throw ProbeError("Required: --model-directory, --audio and --language. This offline probe never downloads model files.")
        }
        return arguments[index + 1]
    }

    private struct PreviewObservation: Codable, Sendable {
        let elapsedSeconds: Double
        let text: String?
    }

    private struct LivePreviewReport: Codable, Sendable {
        let modelDirectory: String
        let audioSeconds: Double
        let recordingSeconds: Double
        let finalizationSeconds: Double
        let previewDrainSeconds: Double
        let finalInferenceSeconds: Double
        let drafts: [PreviewObservation]
        let finalText: String
        let previewFailure: String?
        let draftBeforeRecordingEnded: Bool
    }

    private actor PreviewLog {
        let start: ContinuousClock.Instant
        private(set) var observations: [PreviewObservation] = []
        private(set) var failure: String?

        init(start: ContinuousClock.Instant) { self.start = start }

        func record(_ text: String?) {
            let elapsed = start.duration(to: .now).components
            observations.append(PreviewObservation(
                elapsedSeconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18, text: text
            ))
        }

        func fail(_ description: String) { failure = description }
    }

    private static func readMonoAudio(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == Double(QwenAudioBuffer.sampleRate),
              file.processingFormat.channelCount == 1 else {
            throw ProbeError("The public validation file must be mono 16 kHz audio. Convert it explicitly before running this probe.")
        }
        guard file.length >= 400 else { throw QwenRecognitionError.audioTooShort }
        guard file.length <= QwenAudioBuffer.maximumSampleCount else { throw QwenRecognitionError.audioTooLong }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: 16_384
        ) else { throw QwenRecognitionError.invalidAudio }
        var samples: [Float] = []
        samples.reserveCapacity(Int(file.length))
        while samples.count < file.length {
            let remaining = min(Int64(buffer.frameCapacity), file.length - Int64(samples.count))
            try file.read(into: buffer, frameCount: AVAudioFrameCount(remaining))
            guard buffer.frameLength > 0, Int64(buffer.frameLength) <= remaining,
                  let channel = buffer.floatChannelData?[0] else { throw QwenRecognitionError.invalidAudio }
            withExtendedLifetime(buffer) {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        }
        return samples
    }
}

private struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
