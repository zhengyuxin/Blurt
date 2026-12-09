import AVFoundation
import Foundation
import Testing
import BlurtCore
@testable import BlurtSpeech

@Suite("Qwen microphone conversion")
struct QwenAudioCaptureTests {
    @Test(arguments: [
        (9, [Int]()), (10, [16_000]), (40, [16_000, 32_000, 64_000])
    ])
    func firstPreviewStartsAtOneSecondWithoutDoublingSteadyWork(
        frameCount: Int, expectedSnapshots: [Int]
    ) async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        let channel = try #require(buffer.floatChannelData?[0])
        for index in 0..<1600 { channel[index] = 0.25 }
        let frames = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream()
        for _ in 0..<frameCount { frames.continuation.yield(try OwnedAudioFrame(copying: buffer)) }
        frames.continuation.finish()
        let counts = AsyncStream<Int>.makeStream()
        let complete = try await QwenAudioCapture.collect(
            from: frames.stream, inputFormat: format,
            onPreview: { _ = counts.continuation.yield($0.count) }
        )
        counts.continuation.finish()
        var actual: [Int] = []
        for await count in counts.stream { actual.append(count) }
        #expect(actual == expectedSnapshots)
        #expect(complete.count == frameCount * 1600)
    }

    @Test(.timeLimit(.minutes(1))) func snapshotsArriveWhileRecordingAndFinalAudioStaysComplete() async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        let channel = try #require(buffer.floatChannelData?[0])
        for index in 0..<1600 { channel[index] = 0.25 }
        let frames = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream()
        let snapshots = AsyncStream<[Float]>.makeStream()
        let capture = Task {
            try await QwenAudioCapture.collect(
                from: frames.stream, inputFormat: format,
                onPreview: { _ = snapshots.continuation.yield($0) }
            )
        }
        for _ in 0..<10 { frames.continuation.yield(try OwnedAudioFrame(copying: buffer)) }
        var updates = snapshots.stream.makeAsyncIterator()
        let first = try #require(await updates.next())
        #expect(first.count == 16_000)
        #expect(first.allSatisfy { $0 == 0.25 })
        for _ in 0..<10 { frames.continuation.yield(try OwnedAudioFrame(copying: buffer)) }
        let second = try #require(await updates.next())
        #expect(second.count == 32_000)
        #expect(first.count == 16_000)
        for _ in 0..<20 { frames.continuation.yield(try OwnedAudioFrame(copying: buffer)) }
        let third = try #require(await updates.next())
        #expect(third.count == 64_000)
        for _ in 0..<5 { frames.continuation.yield(try OwnedAudioFrame(copying: buffer)) }
        frames.continuation.finish()
        let complete = try await capture.value
        snapshots.continuation.finish()
        #expect(complete.count == 72_000)
        #expect(complete.allSatisfy { $0 == 0.25 })
        #expect(await updates.next() == nil)
    }

    @Test func integrityFailuresRequireModelPreparationAgain() {
        let failure = SpeechFailure.wrapping(
            QwenModelStoreError.checksumMismatch("model.safetensors")
        )
        #expect(failure == .assetsNotInstalled)
    }

    @Test func capturePreservesFloatPrecisionWithoutSpeechWrapping() async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = 1600
        let channel = try #require(buffer.floatChannelData?[0])
        let value: Float = 0.1234567
        for index in 0..<1600 { channel[index] = value }
        let stream = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream()
        stream.continuation.yield(try OwnedAudioFrame(copying: buffer))
        stream.continuation.finish()

        let samples = try await QwenAudioCapture.collect(from: stream.stream, inputFormat: format)

        #expect(samples.count == 1600)
        #expect(samples.allSatisfy { $0 == value })
    }

    @Test func captureDrainsResampledAudioWithoutSavingIt() async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        let channel = try #require(buffer.floatChannelData?[0])
        for index in 0..<1024 { channel[index] = 0.25 }
        let stream = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream()
        for _ in 0..<3 {
            stream.continuation.yield(try OwnedAudioFrame(copying: buffer))
        }
        stream.continuation.finish()

        let samples = try await QwenAudioCapture.collect(from: stream.stream, inputFormat: format)

        #expect(abs(samples.count - 1024) <= 2)
        let allFinite = samples.allSatisfy(\.isFinite)
        #expect(allFinite)
        try #require(samples.count >= 900)
        #expect(samples[100..<900].allSatisfy { abs($0 - 0.25) < 0.01 })
    }

    @Test func captureFailureDoesNotBecomeAUsablePrefix() async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
        ))
        let stream = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream()
        stream.continuation.finish(throwing: SpeechFailure.captureInterrupted)

        await #expect(throws: SpeechFailure.captureInterrupted) {
            try await QwenAudioCapture.collect(from: stream.stream, inputFormat: format)
        }
    }

    @Test func qwenDoesNotAskAppleToDownloadItsWeights() async {
        await #expect(throws: SpeechFailure.qwenAssetsManagedByApplication) {
            try await OnDeviceSpeechService.prepareAssets(
                engine: .qwen06B, localeIdentifier: "zh-CN", onProgress: { _ in
                    Issue.record("Qwen preparation must not enter Apple's asset preparation.")
                }
            )
        }
    }
}
