import AudioToolbox
import AVFoundation
import Foundation
import OSLog

// A private, nonmuting tap. The aggregate contains only this tap, never a microphone subdevice.
nonisolated final class SystemAudioCaptureDevice: AudioCaptureDevice {
    private let context: AudioDeviceContext
    private let callbacks = DispatchQueue(label: "sea5star.Blurt.system-audio", qos: .userInitiated)
    private let logger = Logger(subsystem: "sea5star.Blurt", category: "SystemAudio")
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var bridge: SystemAudioInputBridge?
    private var observers: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var started = false

    init(context: AudioDeviceContext) { self.context = context }
    deinit { stop() }

    var isRunning: Bool {
        guard started, bridge?.invalidated == false else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = Self.address(kAudioDevicePropertyDeviceIsRunning)
        let status = AudioObjectGetPropertyData(aggregate, &address, 0, nil, &size, &value)
        if status != noErr {
            context.failed(.system(domain: "System audio state", code: Int(status)))
            return false
        }
        return value != 0
    }

    func start(isCancelled: @Sendable () -> Bool) throws {
        stop()
        guard !isCancelled() else { throw CancellationError() }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Blurt system transcription"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        if let identifier = Bundle.main.bundleIdentifier { description.bundleIDs = [identifier] }
        do {
            try Self.check(AudioHardwareCreateProcessTap(description, &tap))
            var rawFormat = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = Self.address(kAudioTapPropertyFormat)
            try Self.check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &rawFormat))
            guard let format = AVAudioFormat(streamDescription: &rawFormat),
                  format.sampleRate.isFinite, format.sampleRate > 0 else { throw SpeechFailure.unsupportedAudioFormat }
            let bridge = SystemAudioInputBridge(context: context, format: format)
            self.bridge = bridge
            let definition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Blurt private system audio",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(definition as CFDictionary, &aggregate))
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, callbacks) { _, input, _, _, _ in
                bridge.receive(input)
            })
            for (object, selector) in [
                (tap, kAudioTapPropertyFormat),
                (AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
            ] {
                var property = Self.address(selector)
                let block: AudioObjectPropertyListenerBlock = { _, _ in bridge.configurationChanged() }
                try Self.check(AudioObjectAddPropertyListenerBlock(object, &property, nil, block))
                observers.append((object, property, block))
            }
            guard !isCancelled() else { throw CancellationError() }
            try Self.check(AudioDeviceStart(aggregate, ioProc))
            started = true
            guard !isCancelled() else { throw CancellationError() }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        bridge?.close()
        for (object, property, block) in observers {
            var address = property
            reportCleanup(AudioObjectRemovePropertyListenerBlock(object, &address, nil, block))
        }
        observers.removeAll()
        if aggregate != kAudioObjectUnknown {
            if started { reportCleanup(AudioDeviceStop(aggregate, ioProc)) }
            if let ioProc { reportCleanup(AudioDeviceDestroyIOProcID(aggregate, ioProc)) }
            reportCleanup(AudioHardwareDestroyAggregateDevice(aggregate))
        }
        if tap != kAudioObjectUnknown { reportCleanup(AudioHardwareDestroyProcessTap(tap)) }
        callbacks.sync {}
        started = false
        ioProc = nil
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        bridge = nil
    }

    private func reportCleanup(_ status: OSStatus) {
        if status != noErr { logger.error("System audio cleanup failed: \(status, privacy: .public).") }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw SpeechFailure.system(domain: "System audio capture", code: Int(status)) }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }
}

nonisolated final class SystemAudioInputBridge: @unchecked Sendable {
    private let lock = NSLock()
    private let context: AudioDeviceContext
    private let format: AVAudioFormat
    private var active = true
    private var changed = false

    init(context: AudioDeviceContext, format: AVAudioFormat) {
        self.context = context
        self.format = format
    }
    var invalidated: Bool { lock.withLock { changed } }
    func close() { lock.withLock { active = false } }
    func configurationChanged() {
        lock.withLock {
            guard active else { return }
            changed = true
            context.configurationChanged()
        }
    }
    func receive(_ data: UnsafePointer<AudioBufferList>) {
        let failure = lock.withLock { () -> SpeechFailure? in
            guard active, !changed else { return nil }
            let expected = format.isInterleaved ? 1 : Int(format.channelCount)
            guard expected > 0, expected <= 64, Int(data.pointee.mNumberBuffers) == expected else {
                return .invalidAudio
            }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
            let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
            guard bytesPerFrame > 0 else { return .invalidAudio }
            guard let first = buffers.first, first.mDataByteSize > 0 else { return nil }
            let frames = Int(first.mDataByteSize) / bytesPerFrame
            guard frames > 0, buffers.allSatisfy({
                $0.mData != nil && Int($0.mDataByteSize) <= 1_048_576 / expected
                    && Int($0.mDataByteSize) == frames * bytesPerFrame
                    && $0.mNumberChannels == (format.isInterleaved ? format.channelCount : 1)
            }), let borrowed = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: data) else {
                return .invalidAudio
            }
            context.input.append(borrowed)
            return nil
        }
        if let failure { context.failed(failure) }
    }
}
