import AVFoundation
import Dispatch
import Foundation
import Speech
import Testing
@testable import BlurtSpeech

private func buffer(
    rate: Double = 48_000, frames: Int = 1024, channels: AVAudioChannelCount = 1
) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: rate,
        channels: channels, interleaved: false
    ))
    let result = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    result.frameLength = AVAudioFrameCount(frames)
    let data = try #require(result.floatChannelData)
    for channel in 0..<Int(channels) {
        for frame in 0..<frames { data[channel][frame] = 0.25 }
    }
    return result
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SpeechFailure] = []
    func append(_ failure: SpeechFailure) { lock.withLock { stored.append(failure) } }
    var values: [SpeechFailure] { lock.withLock { stored } }
}

private final class InputRaceInvocation: @unchecked Sendable {
    let pipe: AudioInputPipe
    let buffer: AVAudioPCMBuffer

    init(pipe: AudioInputPipe, buffer: AVAudioPCMBuffer) {
        self.pipe = pipe
        self.buffer = buffer
    }

    func append() { pipe.append(buffer) }
}

@Test func capturedFramesOwnTheirStorage() throws {
    let original = try buffer(frames: 16, channels: 2)
    let frame = try OwnedAudioFrame(copying: original)
    original.floatChannelData?[0][0] = 0.9
    original.floatChannelData?[1][0] = 0.8
    let copied = try #require(frame.buffer.floatChannelData)
    #expect(copied[0][0] == 0.25)
    #expect(copied[1][0] == 0.25)
    #expect(frame.buffer.frameLength == 16)
}

@Test func emptyOwnedFrameIsRejected() throws {
    let original = try buffer(frames: 1)
    original.frameLength = 0
    #expect(throws: SpeechFailure.invalidAudio) {
        try OwnedAudioFrame(copying: original)
    }
}

@Test func nonFiniteAudioIsRejectedBeforeRecognition() throws {
    let original = try buffer(frames: 16)
    original.floatChannelData?[0][4] = .nan
    #expect(throws: SpeechFailure.invalidAudio) {
        try OwnedAudioFrame(copying: original)
    }
}

@Test func oversizedIndividualAudioFrameIsRejected() throws {
    let original = try buffer(frames: 300_000)
    #expect(throws: SpeechFailure.invalidAudio) {
        try OwnedAudioFrame(copying: original)
    }
}

@Test func finishingInputDoesNotAcceptLateBuffers() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(onLevel: { _ in }, onFailure: { failures.append($0) })
    let sample = try buffer(frames: 16)
    pipe.append(sample)
    pipe.finish()
    pipe.append(sample)
    var count = 0
    for try await _ in pipe.stream { count += 1 }
    #expect(count == 1)
    #expect(failures.values.isEmpty)
}

@Test func releaseRejectsLateAudioButWaitsForTheEngineCheckBeforeEOF() async throws {
    let pipe = AudioInputPipe(onLevel: { _ in }, onFailure: { _ in })
    let sample = try buffer(frames: 16)
    pipe.append(sample)
    pipe.stopAccepting()
    pipe.append(sample)
    pipe.finish(throwing: .captureInterrupted)
    var count = 0
    await #expect(throws: SpeechFailure.captureInterrupted) {
        for try await _ in pipe.stream { count += 1 }
    }
    #expect(count == 1)
}

@Test func backpressureIsAnErrorRatherThanDroppedSpeech() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(onLevel: { _ in }, onFailure: { failures.append($0) })
    let sample = try buffer(frames: 16)
    for _ in 0..<300 { pipe.append(sample) }
    await #expect(throws: SpeechFailure.audioBackpressure) {
        for try await _ in pipe.stream {}
    }
    #expect(failures.values == [.audioBackpressure])
}

@Test func warmupUsesTheSettledFormatWithoutEnqueuingItsAudio() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(
        waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { failures.append($0) }
    )
    #expect(!pipe.hasWarmupInput)
    #expect(pipe.beginCapture() == nil)
    pipe.append(try buffer(rate: 48_000, frames: 16))
    pipe.append(try buffer(rate: 24_000, frames: 16))
    #expect(pipe.hasWarmupInput)
    let format = try #require(pipe.beginCapture())
    #expect(format.sampleRate == 24_000)
    pipe.append(try buffer(rate: 24_000, frames: 32))
    pipe.finish()
    var frameCount = 0
    for try await frame in pipe.stream {
        #expect(frame.buffer.format == format)
        frameCount += Int(frame.buffer.frameLength)
    }
    #expect(frameCount == 32)
    #expect(failures.values.isEmpty)
}

@Test func warmupFramesCannotExhaustTheRecordingQueue() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(
        waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { failures.append($0) }
    )
    let sample = try buffer(frames: 16)
    for _ in 0..<300 { pipe.append(sample) }
    #expect(pipe.hasWarmupInput)
    _ = try #require(pipe.beginCapture())
    pipe.append(sample)
    pipe.finish()
    var count = 0
    for try await _ in pipe.stream { count += 1 }
    #expect(count == 1)
    #expect(failures.values.isEmpty)
}

@Test func engineRestartRequiresFreshWarmupInput() async throws {
    let pipe = AudioInputPipe(waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { _ in })
    pipe.append(try buffer(rate: 48_000, frames: 16))
    pipe.resetWarmupInput()
    #expect(!pipe.hasWarmupInput)
    #expect(pipe.beginCapture() == nil)
    pipe.append(try buffer(rate: 24_000, frames: 16))
    #expect(pipe.beginCapture()?.sampleRate == 24_000)
    pipe.finish()
    var count = 0
    for try await _ in pipe.stream { count += 1 }
    #expect(count == 0)
}

@Test func cancellingWarmupCannotAcceptLateAudioOrActivate() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(
        waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { failures.append($0) }
    )
    let sample = try buffer(frames: 16)
    pipe.append(sample)
    pipe.finish()
    pipe.append(sample)
    pipe.resetWarmupInput()
    #expect(!pipe.hasWarmupInput)
    #expect(pipe.beginCapture() == nil)
    var count = 0
    for try await _ in pipe.stream { count += 1 }
    #expect(count == 0)
    #expect(failures.values.isEmpty)
}

@Test func formatChangeAfterCaptureStartsStillFails() async throws {
    let failures = Failures()
    let pipe = AudioInputPipe(
        waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { failures.append($0) }
    )
    pipe.append(try buffer(rate: 24_000, frames: 16))
    _ = try #require(pipe.beginCapture())
    pipe.append(try buffer(rate: 48_000, frames: 16))
    await #expect(throws: SpeechFailure.captureInterrupted) {
        for try await _ in pipe.stream {}
    }
    #expect(failures.values == [.captureInterrupted])
}

@Test func aDetectedInterruptionCannotRaceNormalStopIntoSuccessfulEOF() async throws {
    let initial = try buffer(rate: 24_000, frames: 16)
    let changed = try buffer(rate: 48_000, frames: 16)
    let producer = DispatchQueue(label: "BlurtTests.input-error", qos: .userInitiated)
    let stopping = DispatchQueue(label: "BlurtTests.input-stop", qos: .userInitiated)
    var detectedInterruptions = 0
    for _ in 0..<10_000 {
        let failures = Failures()
        let pipe = AudioInputPipe(
            waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { failures.append($0) }
        )
        pipe.append(initial)
        _ = try #require(pipe.beginCapture())
        let invocation = InputRaceInvocation(pipe: pipe, buffer: changed)
        let ready = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        finished.enter()
        producer.async {
            ready.wait()
            invocation.append()
            finished.leave()
        }
        finished.enter()
        stopping.async {
            ready.wait()
            pipe.finish()
            finished.leave()
        }
        ready.signal()
        ready.signal()
        await withCheckedContinuation { continuation in
            finished.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
        var streamFailure: SpeechFailure?
        do {
            for try await _ in pipe.stream {}
        } catch {
            streamFailure = SpeechFailure.wrapping(error)
        }
        if failures.values == [.captureInterrupted] {
            detectedInterruptions += 1
            if streamFailure != .captureInterrupted {
                Issue.record("A detected capture interruption was replaced by successful EOF.")
                return
            }
        }
    }
    #expect(detectedInterruptions > 0)
}

@Test func matchingFormatsPreserveFrameCount() async throws {
    let sample = try buffer(frames: 137)
    let converter = try AudioInputConverter(from: sample.format, to: sample.format)
    let output = try await converter.convert(OwnedAudioFrame(copying: sample))
    #expect(output.count == 1)
    #expect(output.first?.buffer.frameLength == 137)
    #expect(try await converter.finish().isEmpty)
    #expect(try await converter.finish().isEmpty)
}

@Test(arguments: [24_000.0, 48_000.0])
func resamplingDrainsPartialOutputAtEnd(rate: Double) async throws {
    let sample = try buffer(rate: rate, frames: 1024)
    let target = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
        channels: 1, interleaved: false
    ))
    let converter = try AudioInputConverter(from: sample.format, to: target)
    var output: [OwnedAudioFrame] = []
    for _ in 0..<3 {
        output += try await converter.convert(OwnedAudioFrame(copying: sample))
    }
    output += try await converter.finish()
    let frameCount = output.reduce(0) { $0 + Int($1.buffer.frameLength) }
    let expectedFrames = Int((3072 * 16_000 / rate).rounded())
    #expect(abs(frameCount - expectedFrames) <= 2)
    #expect(output.allSatisfy { $0.buffer.format == target && $0.buffer.frameLength > 0 })
}

@Test func aFinishedConverterRejectsNewFrames() async throws {
    let sample = try buffer(frames: 16)
    let converter = try AudioInputConverter(from: sample.format, to: sample.format)
    _ = try await converter.finish()
    await #expect(throws: SpeechFailure.invalidAudio) {
        try await converter.convert(OwnedAudioFrame(copying: sample))
    }
}

@Test func appleInputRejectsFloatAudioBeforeFrameworkPrecondition() throws {
    let frame = try OwnedAudioFrame(copying: buffer(rate: 16_000, frames: 1600))
    let channel = AsyncStream<AnalyzerInput>.makeStream()
    defer { channel.continuation.finish() }

    #expect(throws: SpeechFailure.unsupportedAudioFormat) {
        try OnDeviceSpeechService.yieldAnalyzerInput(frame, to: channel.continuation)
    }
}

@Test(arguments: [false, true])
func appleInputAcceptsConvertedAndPassthroughInt16Audio(resampling: Bool) async throws {
    let target = try #require(AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false
    ))
    let sample: AVAudioPCMBuffer
    if resampling {
        sample = try buffer(rate: 48_000, frames: 3072)
    } else {
        sample = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 1024))
        sample.frameLength = 1024
        let samples = try #require(sample.int16ChannelData?[0])
        for index in 0..<1024 { samples[index] = 8192 }
    }
    let converter = try AudioInputConverter(from: sample.format, to: target)
    var converted = try await converter.convert(OwnedAudioFrame(copying: sample))
    converted += try await converter.finish()
    let channel = AsyncStream<AnalyzerInput>.makeStream()
    for frame in converted {
        try OnDeviceSpeechService.yieldAnalyzerInput(frame, to: channel.continuation)
    }
    channel.continuation.finish()

    var samples: [Int16] = []
    for await input in channel.stream {
        let output = input.buffer
        #expect(output.format == target)
        let data = try #require(output.int16ChannelData?[0])
        samples += withExtendedLifetime(output) {
            Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
        }
    }
    #expect(abs(samples.count - 1024) <= 2)
    try #require(samples.count >= 900)
    #expect(samples[100..<900].allSatisfy { abs(Int($0) - 8192) <= 1 })
}

@Test func engineCapabilitiesAreNotSilentlyInterchanged() {
    #expect(!LocalSpeechEngine.standard.supportsVocabulary)
    #expect(LocalSpeechEngine.vocabulary.supportsVocabulary)
    #expect(LocalSpeechEngine.vocabulary.detail.contains("spoken punctuation"))
}

@Test func assetStatusAloneDoesNotInventASupportedLocale() {
    let unavailable = SpeechAvailability(localeIdentifier: nil, state: .installed)
    let ready = SpeechAvailability(localeIdentifier: "zh_CN", state: .installed)
    #expect(!unavailable.isReady)
    #expect(ready.isReady)
}
