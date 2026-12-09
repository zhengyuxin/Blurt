import AudioToolbox
import AVFoundation
import Foundation

// Serializes disposal against callbacks. No queue-owned PCM escapes receive().
nonisolated final class AudioQueueInputBridge: @unchecked Sendable {
    private let lock = NSLock()
    private let context: AudioDeviceContext
    private let format: AVAudioFormat
    private var active = true
    private var configurationInvalidated = false

    init(context: AudioDeviceContext, format: AVAudioFormat) {
        self.context = context
        self.format = format
    }

    var needsRestart: Bool { lock.withLock { configurationInvalidated } }

    func configurationChanged(requiresRestart: Bool = true) {
        lock.withLock {
            guard active else { return }
            configurationInvalidated = configurationInvalidated || requiresRestart
            context.configurationChanged()
        }
    }

    func receive(_ buffer: AudioQueueBufferRef, enqueue: () -> OSStatus) {
        let error: OSStatus? = lock.withLock {
            guard active else { return nil }
            context.input.appendInterleavedFloat32(
                buffer.pointee.mAudioData,
                byteCount: Int(buffer.pointee.mAudioDataByteSize),
                capacity: Int(buffer.pointee.mAudioDataBytesCapacity), format: format
            )
            let status = enqueue()
            if status == noErr { return nil }
            active = false
            return status
        }
        if let error { context.failed(.system(domain: "AudioQueue enqueue", code: Int(error))) }
    }

    func close() { lock.withLock { active = false } }
}
