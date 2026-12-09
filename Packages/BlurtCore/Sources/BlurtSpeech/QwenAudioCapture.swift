import AVFoundation
import BlurtCore
import Foundation

nonisolated enum QwenAudioCapture {
    static func collect(
        from stream: AsyncThrowingStream<OwnedAudioFrame, Error>, inputFormat: AVAudioFormat,
        onPreview: (@Sendable ([Float]) async -> Void)? = nil
    ) async throws -> [Float] {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(QwenAudioBuffer.sampleRate),
            channels: 1, interleaved: false
        ) else { throw SpeechFailure.unsupportedAudioFormat }
        let converter = try AudioInputConverter(from: inputFormat, to: target)
        var audio = QwenAudioBuffer()
        var nextPreview = QwenAudioBuffer.firstPreviewSampleCount
        for try await frame in stream {
            try Task.checkCancellation()
            for converted in try await converter.convert(frame) {
                try append(converted.buffer, to: &audio)
            }
            try Task.checkCancellation()
            if let onPreview, audio.sampleCount >= nextPreview {
                nextPreview = audio.nextPreviewSampleCount
                await onPreview(try audio.finish())
            }
        }
        try Task.checkCancellation()
        for converted in try await converter.finish() {
            try append(converted.buffer, to: &audio)
        }
        return try audio.finish()
    }

    private static func append(_ buffer: AVAudioPCMBuffer, to audio: inout QwenAudioBuffer) throws {
        guard let channel = buffer.floatChannelData?[0] else { throw SpeechFailure.invalidAudio }
        try audio.append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
    }
}
