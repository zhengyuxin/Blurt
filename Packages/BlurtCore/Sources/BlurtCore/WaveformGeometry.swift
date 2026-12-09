import Foundation

public enum WaveformStyle: String, CaseIterable, Sendable {
    case particles, aurora, fine, monochrome, rainbow

    public var title: String {
        switch self {
        case .particles: "Particle ribbon"
        case .aurora: "Aurora waves"
        case .fine: "Fine waveform"
        case .monochrome: "Mono bars"
        case .rainbow: "Rainbow bars"
        }
    }

    public func shouldAnimate(recording: Bool, visible: Bool, reduceMotion: Bool) -> Bool {
        recording && visible && !reduceMotion
    }

}

public struct WaveformHistory: Equatable, Sendable {
    public static let capacity = 64
    public private(set) var samples: [Double] = []

    public init() { samples.reserveCapacity(Self.capacity) }

    public static func normalized(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    public mutating func append(_ value: Double?) {
        if samples.count == Self.capacity { samples.removeFirst() }
        samples.append(Self.normalized(value))
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

}

public struct WaveformPresentation: Equatable, Sendable {
    public static let windowDuration = 6.0
    public static let sampleInterval = 0.1
    private static let maximumGap = 0.25
    private static let capacity = 128

    private struct Reading: Equatable, Sendable {
        let time: TimeInterval
        let level: Double
    }

    private var readings: [Reading] = []
    public private(set) var updatedAt = 0.0
    private var gateOpen = false

    public init() { readings.reserveCapacity(Self.capacity) }

    public init(history: WaveformHistory) {
        readings = history.samples.enumerated().map {
            let age = Double(history.samples.count - 1 - $0.offset) / Double(max(1, history.samples.count - 1))
            return Reading(time: -age * Self.windowDuration, level: $0.element)
        }
        gateOpen = (history.samples.last ?? 0) >= 0.10
    }

    public var hasSignal: Bool { frame(at: updatedAt).hasSignal }

    public func frame(at time: TimeInterval) -> WaveformFrame {
        let now = time.isFinite ? max(updatedAt, time) : updatedAt
        let start = now - Self.windowDuration
        guard let first = readings.first, let last = readings.last else { return .silence }
        var knots = [Reading(time: first.time - Self.sampleInterval, level: 0)]
        knots.reserveCapacity(readings.count + 8)
        var previous: Reading?
        for reading in readings {
            if let previous, reading.time - previous.time > Self.maximumGap {
                knots.append(Reading(time: previous.time + Self.maximumGap, level: previous.level))
                knots.append(Reading(time: previous.time + Self.maximumGap, level: 0))
                knots.append(Reading(time: max(previous.time + Self.maximumGap, reading.time - Self.sampleInterval), level: 0))
            }
            knots.append(reading)
            previous = reading
        }
        // Hold the newest observation briefly, but never invent a long signal across missing updates.
        if now - last.time > Self.maximumGap {
            knots.append(Reading(time: last.time + Self.maximumGap, level: last.level))
            knots.append(Reading(time: last.time + Self.maximumGap, level: 0))
            knots.append(Reading(time: now, level: 0))
        } else if now > last.time {
            knots.append(Reading(time: now, level: last.level))
        }

        var left = Reading(time: start, level: 0)
        var columns: [WaveformColumn] = []
        columns.reserveCapacity(knots.count + 1)
        for knot in knots {
            if knot.time < start {
                left = knot
                continue
            }
            if columns.isEmpty, knot.time > start {
                let progress = (start - left.time) / (knot.time - left.time)
                columns.append(WaveformColumn(x: 0, amplitude: left.level + (knot.level - left.level) * progress))
            }
            columns.append(WaveformColumn(
                x: WaveformHistory.normalized((knot.time - start) / Self.windowDuration),
                amplitude: knot.level
            ))
        }
        return WaveformFrame(columns: columns)
    }

    public mutating func append(_ level: Double?, at time: TimeInterval) {
        // Stale or repeated observations must not revise previously captured history.
        guard time.isFinite, readings.last.map({ time > $0.time }) ?? true else { return }
        let value = WaveformHistory.normalized(level)
        gateOpen = value >= (gateOpen ? 0.06 : 0.10)
        readings.append(Reading(time: time, level: gateOpen ? value : 0))
        updatedAt = time
        let cutoff = time - Self.windowDuration - Self.maximumGap
        while readings.count > 1, readings[1].time < cutoff { readings.removeFirst() }
        if readings.count > Self.capacity { readings.removeFirst(readings.count - Self.capacity) }
    }

    public mutating func reset() { self = Self() }
}

public struct WaveformColumn: Equatable, Sendable {
    public let x: Double
    public let amplitude: Double
}

public struct WaveformFrame: Equatable, Sendable {
    public let columns: [WaveformColumn]
    public var hasSignal: Bool { columns.contains { $0.amplitude > 0 } }

    public static let silence = Self(columns: [
        WaveformColumn(x: 0, amplitude: 0), WaveformColumn(x: 1, amplitude: 0)
    ])
}
