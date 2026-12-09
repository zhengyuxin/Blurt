import AudioToolbox
import AVFoundation
import Foundation
import Testing
@testable import BlurtSpeech

private nonisolated final class QueueEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [SpeechFailure] = []
    private var changes = 0
    private var enqueues = 0
    func failed(_ error: SpeechFailure) { lock.withLock { failures.append(error) } }
    func changed() { lock.withLock { changes += 1 } }
    func enqueue() -> OSStatus { lock.withLock { enqueues += 1 }; return noErr }
    var snapshot: ([SpeechFailure], Int, Int) { lock.withLock { (failures, changes, enqueues) } }
}

@Suite("AudioQueue input ownership")
struct AudioQueueInputTests {
    private func format(channels: AVAudioChannelCount = 1) throws -> AVAudioFormat {
        try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: channels, interleaved: true
        ))
    }

    private func deliver(
        _ samples: inout [Float], to bridge: AudioQueueInputBridge, enqueue: () -> OSStatus
    ) {
        samples.withUnsafeMutableBytes { bytes in
            var buffer = AudioQueueBuffer(
                mAudioDataBytesCapacity: UInt32(bytes.count), mAudioData: bytes.baseAddress!,
                mAudioDataByteSize: UInt32(bytes.count), mUserData: nil,
                mPacketDescriptionCapacity: 0, mPacketDescriptions: nil, mPacketDescriptionCount: 0
            )
            withUnsafeMutablePointer(to: &buffer) { bridge.receive($0, enqueue: enqueue) }
        }
    }

    @Test func queueMemoryIsCopiedAndInterleavedChannelsArePreserved() async throws {
        let events = QueueEvents()
        let input = AudioInputPipe(onLevel: { _ in }, onFailure: { events.failed($0) })
        let format = try format(channels: 2)
        let bridge = AudioQueueInputBridge(context: AudioDeviceContext(
            input: input, configurationChanged: { events.changed() }, failed: { events.failed($0) }
        ), format: format)
        var samples: [Float] = [0.25, -0.5, 0.75, -1]
        deliver(&samples, to: bridge, enqueue: { events.enqueue() })
        samples = [9, 9, 9, 9]
        bridge.close()
        input.finish()
        var received = 0
        for try await frame in input.stream {
            received += 1
            #expect(frame.buffer.format == format)
            #expect(frame.buffer.frameLength == 2)
            let data = try #require(frame.buffer.floatChannelData?[0])
            #expect(Array(UnsafeBufferPointer(start: data, count: 4)) == [0.25, -0.5, 0.75, -1])
        }
        #expect(received == 1)
        #expect(events.snapshot.0.isEmpty)
        #expect(events.snapshot.2 == 1)
    }

    @Test func warmupDoesNotRetainAudioAndReleaseRejectsLateFrames() async throws {
        let events = QueueEvents()
        let input = AudioInputPipe(waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { events.failed($0) })
        let format = try format()
        let warmup: [Float] = [0.9, 0.8]
        warmup.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        #expect(input.hasWarmupInput)
        #expect(input.beginCapture() == format)
        let captured: [Float] = [0.2, 0.3]
        captured.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        input.stopAccepting()
        warmup.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        input.finish()
        var received = 0
        for try await frame in input.stream {
            received += 1
            #expect(frame.buffer.floatChannelData?[0][0] == 0.2)
        }
        #expect(received == 1)
        #expect(events.snapshot.0.isEmpty)
    }

    @Test func retainedWarmupAudioJoinsTheRecordingWhenCaptureBegins() async throws {
        let events = QueueEvents()
        let input = AudioInputPipe(
            waitsForCaptureStart: true, retainsWarmupAudio: true,
            onLevel: { _ in }, onFailure: { events.failed($0) }
        )
        let format = try format()
        for chunk: [Float] in [[0.1, 0.2], [0.3]] {
            chunk.withUnsafeBytes {
                input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
            }
        }
        #expect(input.hasWarmupInput)
        #expect(input.captureOrigin == nil)
        #expect(input.beginCapture() == format)
        let origin = try #require(input.captureOrigin)
        #expect(origin <= ProcessInfo.processInfo.systemUptime)
        let captured: [Float] = [0.4]
        captured.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        input.finish()
        var samples: [Float] = []
        for try await frame in input.stream {
            let data = try #require(frame.buffer.floatChannelData?[0])
            samples += Array(UnsafeBufferPointer(start: data, count: Int(frame.buffer.frameLength)))
        }
        #expect(samples == [0.1, 0.2, 0.3, 0.4])
        #expect(events.snapshot.0.isEmpty)
    }

    @Test func configurationResetDiscardsRetainedWarmupAudio() async throws {
        let input = AudioInputPipe(
            waitsForCaptureStart: true, retainsWarmupAudio: true, onLevel: { _ in }, onFailure: { _ in }
        )
        let format = try format()
        let stale: [Float] = [0.9]
        stale.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        input.resetWarmupInput()
        #expect(!input.hasWarmupInput)
        let fresh: [Float] = [0.5]
        fresh.withUnsafeBytes {
            input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
        }
        #expect(input.beginCapture() == format)
        input.finish()
        var samples: [Float] = []
        for try await frame in input.stream {
            let data = try #require(frame.buffer.floatChannelData?[0])
            samples += Array(UnsafeBufferPointer(start: data, count: Int(frame.buffer.frameLength)))
        }
        #expect(samples == [0.5])
    }

    @Test func retainedWarmupAudioIsBounded() throws {
        let input = AudioInputPipe(
            waitsForCaptureStart: true, retainsWarmupAudio: true, onLevel: { _ in }, onFailure: { _ in }
        )
        let format = try format()
        let chunk = [Float](repeating: 0.1, count: 4_800) // 100 ms at 48 kHz
        for _ in 0..<20 {
            chunk.withUnsafeBytes {
                input.appendInterleavedFloat32($0.baseAddress, byteCount: $0.count, capacity: $0.count, format: format)
            }
        }
        #expect(input.beginCapture() == format)
        let origin = try #require(input.captureOrigin)
        // Only the newest ~0.6 s survive, so the origin is recent, not 2 s ago.
        #expect(ProcessInfo.processInfo.systemUptime - origin < AudioInputPipe.maximumWarmupAudio + 0.5)
    }

    @Test(arguments: [0, 1, 2])
    func malformedRawInputFailsInsteadOfBecomingUsableAudio(kind: Int) async throws {
        let events = QueueEvents()
        let input = AudioInputPipe(onLevel: { _ in }, onFailure: { events.failed($0) })
        let format = try format()
        let samples: [Float] = kind == 2 ? [.nan] : [0.5]
        samples.withUnsafeBytes { bytes in
            input.appendInterleavedFloat32(
                bytes.baseAddress, byteCount: kind == 0 ? 3 : bytes.count,
                capacity: kind == 1 ? 0 : bytes.count, format: format
            )
        }
        await #expect(throws: SpeechFailure.invalidAudio) {
            for try await _ in input.stream { Issue.record("Invalid samples escaped the input boundary.") }
        }
        #expect(events.snapshot.0 == [.invalidAudio])
    }

    @Test func closedBridgeCannotReenqueueOrInvalidateAnotherCapture() async throws {
        let events = QueueEvents()
        let input = AudioInputPipe(onLevel: { _ in }, onFailure: { events.failed($0) })
        let bridge = AudioQueueInputBridge(context: AudioDeviceContext(
            input: input, configurationChanged: { events.changed() }, failed: { events.failed($0) }
        ), format: try format())
        bridge.configurationChanged()
        #expect(bridge.needsRestart)
        bridge.close()
        bridge.configurationChanged()
        var samples: [Float] = [0.5]
        deliver(&samples, to: bridge, enqueue: { events.enqueue() })
        input.finish()
        var received = 0
        for try await _ in input.stream { received += 1 }
        #expect(received == 0)
        #expect(events.snapshot.1 == 1)
        #expect(events.snapshot.2 == 0)
    }

    @Test func enqueueFailureIsExplicitAndStopsFurtherCallbacks() throws {
        let events = QueueEvents()
        let input = AudioInputPipe(waitsForCaptureStart: true, onLevel: { _ in }, onFailure: { events.failed($0) })
        let bridge = AudioQueueInputBridge(context: AudioDeviceContext(
            input: input, configurationChanged: { events.changed() }, failed: { events.failed($0) }
        ), format: try format())
        var samples: [Float] = [0.5]
        deliver(&samples, to: bridge, enqueue: { -1 })
        deliver(&samples, to: bridge, enqueue: { events.enqueue() })
        #expect(events.snapshot.0 == [.system(domain: "AudioQueue enqueue", code: -1)])
        #expect(events.snapshot.2 == 0)
        input.finish()
    }
}
