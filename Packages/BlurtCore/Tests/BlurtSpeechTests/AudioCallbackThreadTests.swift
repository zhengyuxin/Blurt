import AVFoundation
import Foundation
import Testing
@testable import BlurtSpeech

// Emulates the Objective-C audio framework's unchecked cross-thread block invocation.
private final class AudioThreadInvocation: @unchecked Sendable {
    let callback: AVAudioNodeTapBlock
    let buffer: AVAudioPCMBuffer
    let time: AVAudioTime

    init(callback: @escaping AVAudioNodeTapBlock, buffer: AVAudioPCMBuffer) {
        self.callback = callback
        self.buffer = buffer
        time = AVAudioTime(sampleTime: 0, atRate: buffer.format.sampleRate)
    }

    func invoke() {
        callback(buffer, time)
    }
}

@MainActor
@Test(arguments: [false, true])
func realMicrophoneTapCanRunOnAnAudioThread(invalidAudio: Bool) async throws {
    let format = try #require(AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
        channels: 1, interleaved: false
    ))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
    buffer.frameLength = 16
    let samples = try #require(buffer.floatChannelData)
    for index in 0..<16 { samples[0][index] = 0.25 }
    if invalidAudio { samples[0][0] = .nan }

    let service = OnDeviceSpeechService()
    let input = service.makeAudioInput(requestID: UUID(), onEvent: { _ in })
    let invocation = AudioThreadInvocation(
        callback: OnDeviceSpeechService.microphoneTap(input: input),
        buffer: buffer
    )
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            invocation.invoke()
            continuation.resume()
        }
    }

    input.finish()
    if invalidAudio {
        await #expect(throws: SpeechFailure.invalidAudio) {
            for try await _ in input.stream {}
        }
    } else {
        var frames = 0
        for try await frame in input.stream {
            frames += Int(frame.buffer.frameLength)
        }
        #expect(frames == 16)
    }
}

@MainActor
@Test func realTapReplaysStartupRateChangeBeforeOpeningRecording() async throws {
    func buffer(rate: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
        ))
        let result = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        result.frameLength = 16
        let samples = try #require(result.floatChannelData)
        for index in 0..<16 { samples[0][index] = 0.25 }
        return result
    }
    let service = OnDeviceSpeechService()
    let input = service.makeAudioInput(
        requestID: UUID(), waitsForCaptureStart: true, onEvent: { _ in }
    )
    let tap = OnDeviceSpeechService.microphoneTap(input: input)
    let initial = try buffer(rate: 48_000)
    let settled = try buffer(rate: 24_000)
    let continuity = CaptureContinuity()
    continuity.prepare(at: 0)
    continuity.engineStarted(at: 0.7)
    for sample in [initial, settled] {
        let invocation = AudioThreadInvocation(callback: tap, buffer: sample)
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                invocation.invoke()
                continuation.resume()
            }
        }
    }
    #expect(!continuity.configurationChanged(at: 0.788, invalidatePreparation: {
        input.resetWarmupInput()
    }))
    #expect(continuity.advancePreparation(
        at: 0.9, engineRunning: true, inputAvailable: input.hasWarmupInput
    ) == .waiting)
    let freshWarmup = AudioThreadInvocation(callback: tap, buffer: settled)
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            freshWarmup.invoke()
            continuation.resume()
        }
    }
    #expect(continuity.advancePreparation(
        at: 1.05, engineRunning: true, inputAvailable: input.hasWarmupInput
    ) == .ready)
    #expect(input.beginCapture()?.sampleRate == 24_000)
    let invocation = AudioThreadInvocation(callback: tap, buffer: settled)
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            invocation.invoke()
            continuation.resume()
        }
    }
    #expect(continuity.finishByUser(engineRunning: true) == .finish)
    input.finish()
    var frames = 0
    for try await frame in input.stream {
        #expect(frame.buffer.format.sampleRate == 24_000)
        frames += Int(frame.buffer.frameLength)
    }
    #expect(frames == 16)
}
