import AudioToolbox
import AVFoundation
import Foundation
import OSLog

// Like the AVAudioEngine device, this owner is confined to AudioDeviceSession's queue.
nonisolated final class AudioQueueCaptureDevice: AudioCaptureDevice {
    private struct PropertyObservation {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private let context: AudioDeviceContext
    private let callbacks = DispatchQueue(label: "sea5star.Blurt.audioqueue-input", qos: .userInitiated)
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "AudioCapture")
    private var queue: AudioQueueRef?
    private var bridge: AudioQueueInputBridge?
    private var observations: [PropertyObservation] = []

    init(context: AudioDeviceContext) { self.context = context }
    deinit { stop() }

    static func prepareMetadata() throws {
        _ = try InputMetadata.read()
    }

    var isRunning: Bool {
        guard let queue, bridge?.needsRestart == false else { return false }
        do { return try Self.running(queue) }
        catch {
            context.failed(.wrapping(error))
            return false
        }
    }

    func start(isCancelled: @Sendable () -> Bool) throws {
        stop()
        guard !isCancelled() else { throw CancellationError() }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw SpeechFailure.microphonePermission
        }
        let metadata = try InputMetadata.read()
        var description = metadata.format
        guard let format = AVAudioFormat(streamDescription: &description),
              format.commonFormat == .pcmFormatFloat32 else { throw SpeechFailure.unsupportedAudioFormat }
        let bridge = AudioQueueInputBridge(context: context, format: format)
        self.bridge = bridge
        do {
            try Self.check(AudioQueueNewInputWithDispatchQueue(
                &queue, &description, 0, callbacks
            ) { queue, buffer, _, _, _ in
                bridge.receive(buffer) { AudioQueueEnqueueBuffer(queue, buffer, 0, nil) }
            })
            guard let queue else { throw SpeechFailure.noAudioInput }
            var actual = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try Self.check(AudioQueueGetProperty(queue, kAudioQueueProperty_StreamDescription, &actual, &formatSize))
            guard let actualFormat = AVAudioFormat(streamDescription: &actual), actualFormat == format else {
                throw SpeechFailure.unsupportedAudioFormat
            }
            for _ in 0..<3 {
                guard !isCancelled() else { throw CancellationError() }
                var buffer: AudioQueueBufferRef?
                try Self.check(AudioQueueAllocateBuffer(queue, 256 * description.mBytesPerFrame, &buffer))
                guard let buffer else { throw SpeechFailure.audioAllocation }
                try Self.check(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
            }
            try observe(
                AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDefaultInputDevice,
                scope: kAudioObjectPropertyScopeGlobal, bridge: bridge
            )
            try observe(
                metadata.device, selector: kAudioDevicePropertyNominalSampleRate,
                scope: kAudioObjectPropertyScopeGlobal, bridge: bridge, requiresRestart: false
            )
            try observe(
                metadata.device, selector: kAudioDevicePropertyDeviceIsAlive,
                scope: kAudioObjectPropertyScopeGlobal, bridge: bridge
            )
            try observe(
                metadata.device, selector: kAudioDevicePropertyStreamConfiguration,
                scope: kAudioObjectPropertyScopeInput, bridge: bridge
            )
            guard !isCancelled() else { throw CancellationError() }
            let current = try InputMetadata.read()
            guard current.device == metadata.device,
                  current.format.mChannelsPerFrame == metadata.format.mChannelsPerFrame else {
                throw SpeechFailure.microphoneNotReady
            }
            try Self.check(AudioQueueStart(queue, nil))
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            while try !Self.running(queue) {
                guard !isCancelled() else { throw CancellationError() }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw SpeechFailure.microphoneNotReady }
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard !isCancelled() else { throw CancellationError() }
        } catch {
            stop()
            throw error
        }
    }

    private func observe(
        _ object: AudioObjectID, selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope, bridge: AudioQueueInputBridge, requiresRestart: Bool = true
    ) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            bridge.configurationChanged(requiresRestart: requiresRestart)
        }
        try Self.check(AudioObjectAddPropertyListenerBlock(object, &address, nil, block))
        observations.append(PropertyObservation(object: object, address: address, block: block))
    }

    func stop() {
        bridge?.close()
        for var observation in observations {
            let status = AudioObjectRemovePropertyListenerBlock(
                observation.object, &observation.address, nil, observation.block
            )
            if status != noErr { logger.error("Audio input listener cleanup failed: \(status, privacy: .public).") }
        }
        observations.removeAll()
        if let queue {
            let status = AudioQueueDispose(queue, true)
            if status != noErr {
                logger.error("Audio input disposal failed: \(status, privacy: .public).")
                context.failed(.system(domain: "AudioQueue dispose", code: Int(status)))
            }
            self.queue = nil
        }
        callbacks.sync {}
        bridge = nil
    }

    private static func running(_ queue: AudioQueueRef) throws -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &size))
        return running != 0
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw SpeechFailure.system(domain: "Audio input", code: Int(status)) }
    }

    private struct InputMetadata {
        let device: AudioObjectID
        let format: AudioStreamBasicDescription

        static func defaultDevice() throws -> AudioObjectID {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )
            var device = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try AudioQueueCaptureDevice.check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device))
            guard device != kAudioObjectUnknown else { throw SpeechFailure.noAudioInput }
            return device
        }

        static func read() throws -> Self {
            let device = try defaultDevice()
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
            )
            var rate: Float64 = 0
            var size = UInt32(MemoryLayout<Float64>.size)
            try AudioQueueCaptureDevice.check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate))
            address.mSelector = kAudioDevicePropertyStreamConfiguration
            address.mScope = kAudioObjectPropertyScopeInput
            try AudioQueueCaptureDevice.check(AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size))
            guard size >= UInt32(MemoryLayout<AudioBufferList>.size), size <= 64 * 1024 else {
                throw SpeechFailure.unsupportedAudioFormat
            }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { raw.deallocate() }
            try AudioQueueCaptureDevice.check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw))
            guard size >= UInt32(MemoryLayout<AudioBufferList>.size) else { throw SpeechFailure.unsupportedAudioFormat }
            let list = raw.assumingMemoryBound(to: AudioBufferList.self)
            let count = Int(list.pointee.mNumberBuffers)
            guard count > 0, count <= 64,
                  MemoryLayout<AudioBufferList>.size + (count - 1) * MemoryLayout<AudioBuffer>.size <= Int(size) else {
                throw SpeechFailure.unsupportedAudioFormat
            }
            var channels: UInt32 = 0
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                guard buffer.mNumberChannels <= 64, channels <= 64 - buffer.mNumberChannels else {
                    throw SpeechFailure.unsupportedAudioFormat
                }
                channels += buffer.mNumberChannels
            }
            guard rate.isFinite, rate > 0, channels > 0 else { throw SpeechFailure.noAudioInput }
            return Self(device: device, format: AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
                mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0
            ))
        }
    }
}
