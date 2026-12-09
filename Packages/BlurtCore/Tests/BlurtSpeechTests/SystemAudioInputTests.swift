import AVFoundation
import Foundation
import Testing
@testable import BlurtSpeech

private nonisolated final class TapEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [SpeechFailure] = []
    private var changes = 0
    func fail(_ error: SpeechFailure) { lock.withLock { errors.append(error) } }
    func change() { lock.withLock { changes += 1 } }
    var snapshot: ([SpeechFailure], Int) { lock.withLock { (errors, changes) } }
}

@Suite("System audio borrowed buffers")
struct SystemAudioInputTests {
    @Test(arguments: [false, true])
    func borrowedPlanarAndInterleavedFramesAreCopied(interleaved: Bool) async throws {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: interleaved
        ))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        buffer.frameLength = 32
        let planes = interleaved ? 1 : 2
        let count = interleaved ? 64 : 32
        let data = try #require(buffer.floatChannelData)
        for plane in 0..<planes { data[plane].initialize(repeating: 0.25, count: count) }
        let input = AudioInputPipe(onLevel: { _ in }, onFailure: { _ in })
        let events = TapEvents()
        let bridge = SystemAudioInputBridge(context: .init(
            input: input, configurationChanged: { events.change() }, failed: { events.fail($0) }
        ), format: format)
        bridge.receive(buffer.audioBufferList)
        for plane in 0..<planes { data[plane].update(repeating: 0.9, count: count) }
        bridge.close()
        bridge.receive(buffer.audioBufferList)
        bridge.configurationChanged()
        input.finish()
        var frames = 0
        for try await owned in input.stream {
            frames += 1
            #expect(owned.buffer.frameLength == 32)
            #expect(owned.buffer.floatChannelData?[0][0] == 0.25)
        }
        #expect(frames == 1 && events.snapshot.0.isEmpty && events.snapshot.1 == 0)
    }

    @Test func changedChannelLayoutIsNotPassedToRecognition() throws {
        let expected = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 32))
        buffer.frameLength = 32
        let input = AudioInputPipe(onLevel: { _ in }, onFailure: { _ in })
        let events = TapEvents()
        let bridge = SystemAudioInputBridge(context: .init(
            input: input, configurationChanged: { events.change() }, failed: { events.fail($0) }
        ), format: expected)
        bridge.receive(buffer.audioBufferList)
        #expect(events.snapshot.0 == [.invalidAudio])
        input.finish()
    }
}
