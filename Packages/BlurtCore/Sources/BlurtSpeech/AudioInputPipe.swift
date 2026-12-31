import AVFoundation
import Foundation

// Every buffer is copied before crossing an executor and is never mutated after hand-off.
nonisolated final class OwnedAudioFrame: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let capturedAt: TimeInterval

    init(copying source: AVAudioPCMBuffer) throws(SpeechFailure) {
        buffer = try Self.slice(source, start: 0, count: Int(source.frameLength))
        capturedAt = ProcessInfo.processInfo.systemUptime
    }

    init(takingOwned source: AVAudioPCMBuffer) throws(SpeechFailure) {
        try Self.validate(source, start: 0, count: Int(source.frameLength))
        buffer = source
        capturedAt = ProcessInfo.processInfo.systemUptime
    }

    private init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
        capturedAt = ProcessInfo.processInfo.systemUptime
    }

    func slice(start: Int, count: Int) throws(SpeechFailure) -> OwnedAudioFrame {
        OwnedAudioFrame(buffer: try Self.slice(buffer, start: start, count: count))
    }

    private static func validate(
        _ source: AVAudioPCMBuffer, start: Int, count: Int
    ) throws(SpeechFailure) {
        guard start >= 0, count > 0, start <= Int(source.frameLength),
              count <= Int(source.frameLength) - start,
              source.frameLength <= source.frameCapacity,
              source.format.sampleRate.isFinite, source.format.sampleRate > 0,
              source.format.channelCount > 0 else {
            throw .invalidAudio
        }
        let sources = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        let byteLimit = 1_048_576
        guard bytesPerFrame > 0, sources.count > 0, sources.count <= 64,
              start <= Int.max / bytesPerFrame,
              count <= byteLimit / bytesPerFrame / sources.count else {
            throw .invalidAudio
        }
        let offset = start * bytesPerFrame
        let size = count * bytesPerFrame
        for buffer in sources {
            guard offset <= Int(buffer.mDataByteSize),
                  size <= Int(buffer.mDataByteSize) - offset,
                  let input = buffer.mData else { throw .invalidAudio }
            switch source.format.commonFormat {
            case .pcmFormatFloat32:
                guard size.isMultiple(of: MemoryLayout<Float>.size),
                      offset.isMultiple(of: MemoryLayout<Float>.size) else { throw .invalidAudio }
                let samples = UnsafeBufferPointer(
                    start: input.advanced(by: offset).assumingMemoryBound(to: Float.self),
                    count: size / MemoryLayout<Float>.size
                )
                guard samples.allSatisfy(\.isFinite) else { throw .invalidAudio }
            case .pcmFormatFloat64:
                guard size.isMultiple(of: MemoryLayout<Double>.size),
                      offset.isMultiple(of: MemoryLayout<Double>.size) else { throw .invalidAudio }
                let samples = UnsafeBufferPointer(
                    start: input.advanced(by: offset).assumingMemoryBound(to: Double.self),
                    count: size / MemoryLayout<Double>.size
                )
                guard samples.allSatisfy(\.isFinite) else { throw .invalidAudio }
            default:
                break
            }
        }
    }

    private static func slice(
        _ source: AVAudioPCMBuffer, start: Int, count: Int
    ) throws(SpeechFailure) -> AVAudioPCMBuffer {
        try validate(source, start: start, count: count)
        let sources = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let bytesPerFrame = Int(source.format.streamDescription.pointee.mBytesPerFrame)
        let offset = start * bytesPerFrame
        let size = count * bytesPerFrame

        guard let result = AVAudioPCMBuffer(
            pcmFormat: source.format, frameCapacity: AVAudioFrameCount(count)
        ) else { throw .audioAllocation }
        result.frameLength = AVAudioFrameCount(count)
        let destinations = UnsafeMutableAudioBufferListPointer(result.mutableAudioBufferList)
        guard sources.count == destinations.count else { throw .invalidAudio }
        for index in sources.indices {
            guard offset <= Int(sources[index].mDataByteSize),
                  size <= Int(sources[index].mDataByteSize) - offset,
                  size <= Int(destinations[index].mDataByteSize),
                  let input = sources[index].mData,
                  let output = destinations[index].mData else {
                throw .invalidAudio
            }
            output.copyMemory(from: input.advanced(by: offset), byteCount: size)
        }
        return result
    }

    var level: Double? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        var energy = 0.0
        if let samples = buffer.floatChannelData {
            for index in 0..<frames {
                let sample = Double(samples[0][index * stride])
                guard sample.isFinite else { return nil }
                energy += sample * sample
            }
        } else if let samples = buffer.int16ChannelData {
            for index in 0..<frames {
                let sample = Double(samples[0][index * stride]) / 32768
                energy += sample * sample
            }
        } else {
            return nil
        }
        let rms = sqrt(energy / Double(frames))
        return min(1, max(0, (20 * log10(max(rms, 0.00001)) + 55) / 55))
    }
}

nonisolated final class AudioInputPipe: @unchecked Sendable {
    private enum State { case warming, capturing, stopped, closed }
    let stream: AsyncThrowingStream<OwnedAudioFrame, Error>
    private let continuation: AsyncThrowingStream<OwnedAudioFrame, Error>.Continuation
    private let lock = NSLock()
    private var state: State
    private var warmupFormat: AVAudioFormat?
    private var captureFormat: AVAudioFormat?
    // Pre-roll heard during the stability gate. It joins the recording only if the gate
    // passes without a configuration change; any reset discards it.
    private let retainsWarmupAudio: Bool
    private var warmupFrames: [OwnedAudioFrame] = []
    private var warmupDuration: TimeInterval = 0
    private var retainedCaptureOrigin: TimeInterval?
    static let maximumWarmupAudio: TimeInterval = 0.6
    private var lastMeterTime = 0.0
    private let onLevel: @Sendable (Double?) -> Void
    private let onFailure: @Sendable (SpeechFailure) -> Void

    init(
        waitsForCaptureStart: Bool = false,
        retainsWarmupAudio: Bool = false,
        onLevel: @escaping @Sendable (Double?) -> Void,
        onFailure: @escaping @Sendable (SpeechFailure) -> Void
    ) {
        let channel = AsyncThrowingStream<OwnedAudioFrame, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(256)
        )
        stream = channel.stream
        continuation = channel.continuation
        state = waitsForCaptureStart ? .warming : .capturing
        self.retainsWarmupAudio = waitsForCaptureStart && retainsWarmupAudio
        self.onLevel = onLevel
        self.onFailure = onFailure
    }

    var hasWarmupInput: Bool {
        lock.withLock { state == .warming && warmupFormat != nil }
    }

    func resetWarmupInput() {
        lock.withLock {
            if state == .warming { discardWarmupAudio(keepingFormat: false) }
        }
    }

    /// Start time of the earliest retained pre-roll frame, once capture has begun with one.
    var captureOrigin: TimeInterval? { lock.withLock { retainedCaptureOrigin } }

    func beginCapture() -> AVAudioFormat? {
        var failure: SpeechFailure?
        let format: AVAudioFormat? = lock.withLock {
            guard state == .warming, let warmupFormat else { return nil }
            captureFormat = warmupFormat
            self.warmupFormat = nil
            state = .capturing
            let retained = warmupFrames
            discardWarmupAudio(keepingFormat: true)
            for frame in retained where failure == nil && frame.buffer.format == warmupFormat {
                switch continuation.yield(frame) {
                case .enqueued:
                    if retainedCaptureOrigin == nil {
                        retainedCaptureOrigin = frame.capturedAt
                            - Double(frame.buffer.frameLength) / frame.buffer.format.sampleRate
                    }
                case .dropped: failure = .audioBackpressure
                case .terminated: failure = .inputEnded
                @unknown default: failure = .invalidAudio
                }
            }
            if let failure {
                state = .closed
                continuation.finish(throwing: failure)
                return nil
            }
            return captureFormat
        }
        if let failure { onFailure(failure) }
        return format
    }

    // Caller holds `lock`.
    private func discardWarmupAudio(keepingFormat: Bool) {
        if !keepingFormat { warmupFormat = nil }
        warmupFrames.removeAll(keepingCapacity: false)
        warmupDuration = 0
    }

    // Caller holds `lock`; `buffer` was validated by the caller.
    private func retainWarmup(_ buffer: AVAudioPCMBuffer) throws {
        if let warmupFormat, warmupFormat != buffer.format {
            discardWarmupAudio(keepingFormat: false)
        }
        warmupFormat = buffer.format
        guard retainsWarmupAudio else { return }
        let frame = try OwnedAudioFrame(copying: buffer)
        warmupFrames.append(frame)
        warmupDuration += Double(buffer.frameLength) / buffer.format.sampleRate
        while warmupDuration > Self.maximumWarmupAudio, warmupFrames.count > 1 {
            let oldest = warmupFrames.removeFirst()
            warmupDuration -= Double(oldest.buffer.frameLength) / oldest.buffer.format.sampleRate
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        append(buffer, ownsBuffer: false)
    }

    private func append(_ buffer: AVAudioPCMBuffer, ownsBuffer: Bool) {
        guard buffer.frameLength > 0 else { return }
        var failure: SpeechFailure?
        var meter: Double?
        var reportsMeter = false
        lock.withLock {
            guard state != .closed, state != .stopped else { return }
            do {
                if state == .warming {
                    guard buffer.frameLength <= buffer.frameCapacity,
                          buffer.format.sampleRate.isFinite, buffer.format.sampleRate > 0,
                          buffer.format.channelCount > 0 else { throw SpeechFailure.invalidAudio }
                    try retainWarmup(buffer)
                    return
                }
                if let captureFormat, buffer.format != captureFormat {
                    throw SpeechFailure.captureInterrupted
                }
                let frame = ownsBuffer
                    ? try OwnedAudioFrame(takingOwned: buffer)
                    : try OwnedAudioFrame(copying: buffer)
                switch continuation.yield(frame) {
                case .enqueued:
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastMeterTime >= 0.1 {
                        lastMeterTime = now
                        meter = frame.level
                        reportsMeter = true
                    }
                case .dropped:
                    state = .closed
                    failure = .audioBackpressure
                case .terminated:
                    state = .closed
                    failure = .inputEnded
                @unknown default:
                    state = .closed
                    failure = .invalidAudio
                }
            } catch {
                state = .closed
                failure = SpeechFailure.wrapping(error)
            }
            if let failure {
                discardWarmupAudio(keepingFormat: false)
                continuation.finish(throwing: failure)
            }
        }
        if reportsMeter { onLevel(meter) }
        if let failure {
            onFailure(failure)
        }
    }

    func stopAccepting() {
        lock.withLock {
            guard state != .closed else { return }
            state = .stopped
            discardWarmupAudio(keepingFormat: false)
        }
    }

    func appendInterleavedFloat32(
        _ bytes: UnsafeRawPointer?, byteCount: Int, capacity: Int, format: AVAudioFormat
    ) {
        guard byteCount != 0 else { return }
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let decision: (capture: Bool, failure: SpeechFailure?) = lock.withLock {
            guard state == .warming || state == .capturing else { return (false, nil) }
            guard bytes != nil, byteCount > 0, byteCount <= capacity, byteCount <= 1_048_576,
                  format.commonFormat == .pcmFormatFloat32,
                  format.channelCount > 0, format.sampleRate.isFinite, format.sampleRate > 0,
                  format.isInterleaved || format.channelCount == 1,
                  bytesPerFrame == Int(format.channelCount) * MemoryLayout<Float>.size,
                  byteCount.isMultiple(of: bytesPerFrame) else { return (false, .invalidAudio) }
            if state == .warming && !retainsWarmupAudio {
                warmupFormat = format
                return (false, nil)
            }
            return (true, nil)
        }
        if let failure = decision.failure { failIfActive(failure); return }
        guard decision.capture, let bytes else { return }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(byteCount / bytesPerFrame)
        ) else { failIfActive(.audioAllocation); return }
        buffer.frameLength = buffer.frameCapacity
        let buffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        guard buffers.count == 1, byteCount <= Int(buffers[0].mDataByteSize),
              let destination = buffers[0].mData else { failIfActive(.invalidAudio); return }
        destination.copyMemory(from: bytes, byteCount: byteCount)
        append(buffer, ownsBuffer: true)
    }

    private func failIfActive(_ failure: SpeechFailure) {
        let report = lock.withLock {
            guard state == .warming || state == .capturing else { return false }
            state = .closed
            discardWarmupAudio(keepingFormat: false)
            continuation.finish(throwing: failure)
            return true
        }
        if report { onFailure(failure) }
    }

    func finish(throwing failure: SpeechFailure? = nil) {
        lock.withLock {
            guard state != .closed else { return }
            state = .closed
            warmupFormat = nil
            continuation.finish(throwing: failure)
        }
    }
}

actor AudioInputConverter {
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private var finished = false

    init(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) throws {
        guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0,
              outputFormat.sampleRate.isFinite, outputFormat.sampleRate > 0,
              inputFormat.channelCount > 0, outputFormat.channelCount > 0 else {
            throw SpeechFailure.unsupportedAudioFormat
        }
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        if inputFormat == outputFormat {
            converter = nil
        } else {
            guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw SpeechFailure.unsupportedAudioFormat
            }
            self.converter = converter
        }
    }

    func convert(_ frame: OwnedAudioFrame) throws -> [OwnedAudioFrame] {
        guard !finished, frame.buffer.format == inputFormat else {
            throw SpeechFailure.invalidAudio
        }
        guard let converter else { return [frame] }
        let estimate = ceil(Double(frame.buffer.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate) + 64
        guard estimate.isFinite, estimate > 0, estimate < Double(UInt32.max) else {
            throw SpeechFailure.invalidAudio
        }
        return try drain(
            converter, cursor: ConverterCursor(frame: frame),
            capacity: max(1024, AVAudioFrameCount(estimate)), ending: false
        )
    }

    func finish() throws -> [OwnedAudioFrame] {
        guard !finished else { return [] }
        finished = true
        guard let converter else { return [] }
        return try drain(converter, cursor: ConverterCursor(frame: nil), capacity: 4096, ending: true)
    }

    private func drain(
        _ converter: AVAudioConverter,
        cursor: ConverterCursor,
        capacity: AVAudioFrameCount,
        ending: Bool
    ) throws -> [OwnedAudioFrame] {
        var result: [OwnedAudioFrame] = []
        for _ in 0..<64 {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw SpeechFailure.audioAllocation
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { packets, inputStatus in
                cursor.provide(packets: packets, status: inputStatus)
            }
            if let error { throw SpeechFailure.wrapping(error) }
            if let failure = cursor.failure { throw failure }
            guard status != .error else { throw SpeechFailure.audioConversion }

            // inputRanDry may still return valid frames, including the final partial buffer.
            if output.frameLength > 0 { result.append(try OwnedAudioFrame(copying: output)) }
            switch status {
            case .haveData:
                guard output.frameLength > 0 else { throw SpeechFailure.audioConversion }
            case .inputRanDry:
                return result
            case .endOfStream:
                guard ending else { throw SpeechFailure.audioConversion }
                return result
            case .error:
                throw SpeechFailure.audioConversion
            @unknown default:
                throw SpeechFailure.audioConversion
            }
        }
        throw SpeechFailure.audioConversion
    }
}

// The converter's Sendable input callback owns this cursor; all mutable cursor state is locked.
private nonisolated final class ConverterCursor: @unchecked Sendable {
    private let frame: OwnedAudioFrame?
    private let lock = NSLock()
    private var offset = 0
    private var retainedSlice: OwnedAudioFrame?
    private var recordedFailure: SpeechFailure?

    init(frame: OwnedAudioFrame?) {
        self.frame = frame
    }

    var failure: SpeechFailure? { lock.withLock { recordedFailure } }

    func provide(
        packets: AVAudioPacketCount,
        status: UnsafeMutablePointer<AVAudioConverterInputStatus>
    ) -> AVAudioBuffer? {
        lock.withLock { () -> AVAudioBuffer? in
            guard let frame else {
                status.pointee = .endOfStream
                return nil
            }
            let remaining = Int(frame.buffer.frameLength) - offset
            guard remaining > 0, packets > 0 else {
                status.pointee = .noDataNow
                return nil
            }
            let count = min(remaining, Int(packets))
            do {
                let slice = try frame.slice(start: offset, count: count)
                offset += count
                retainedSlice = slice
                status.pointee = .haveData
                return slice.buffer
            } catch {
                recordedFailure = SpeechFailure.wrapping(error)
                status.pointee = .noDataNow
                return nil
            }
        }
    }
}
