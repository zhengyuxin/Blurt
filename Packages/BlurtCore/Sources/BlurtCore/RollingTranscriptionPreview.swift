import Foundation

/// Bounds how much audio one speculative preview decodes.
///
/// Once the not-yet-frozen audio exceeds `maximumSamples`, its older part is
/// cut at the quietest frame between `minimumCommitSamples` and the last
/// `tailGuardSamples`, decoded once and frozen. Later previews decode only the
/// audio after the newest cut, so preview cost stays bounded instead of
/// growing with the whole recording. The final transcript never uses this.
public struct RollingPreviewWindow: Equatable, Sendable {
    public let maximumSamples: Int
    public let minimumCommitSamples: Int
    public let tailGuardSamples: Int
    public let frameSamples: Int

    public init(maximumSamples: Int, minimumCommitSamples: Int, tailGuardSamples: Int, frameSamples: Int) {
        self.frameSamples = max(1, frameSamples)
        self.minimumCommitSamples = max(1, minimumCommitSamples)
        self.tailGuardSamples = max(0, tailGuardSamples)
        // Keep at least one frame of search range so every cut makes progress.
        self.maximumSamples = max(
            maximumSamples, self.minimumCommitSamples + self.tailGuardSamples + self.frameSamples
        )
    }

    /// 24 s windows, frozen in pieces of at least 12 s, never cutting the newest 3 s; 100 ms frames.
    public static let qwen = RollingPreviewWindow(
        maximumSamples: QwenAudioBuffer.sampleRate * 24,
        minimumCommitSamples: QwenAudioBuffer.sampleRate * 12,
        tailGuardSamples: QwenAudioBuffer.sampleRate * 3,
        frameSamples: QwenAudioBuffer.sampleRate / 10
    )

    /// The sample index at which audio after `offset` should next be frozen, or
    /// `nil` when the remaining audio still fits in one preview window.
    public func boundary(in samples: [Float], from offset: Int) -> Int? {
        guard offset >= 0, samples.count - offset > maximumSamples else { return nil }
        let lower = offset + minimumCommitSamples
        let upper = samples.count - tailGuardSamples
        var best = lower
        var bestEnergy = Float.infinity
        var start = lower
        while start + frameSamples <= upper {
            var energy: Float = 0
            for index in start..<(start + frameSamples) { energy += samples[index] * samples[index] }
            if energy < bestEnergy {
                bestEnergy = energy
                best = start
            }
            start += frameSamples
        }
        return best + frameSamples / 2
    }
}

/// One inference and one newest pending, validated audio prefix. A preview is
/// replaceable text, never a final transcript or an export instruction.
public actor RollingTranscriptionPreview {
    private struct Flight {
        let token: UUID
        let task: Task<Void, Never>
    }

    private struct Outcome: Sendable {
        let frozenOffset: Int
        let frozenText: [String]
        let tail: String?
    }

    private let window: RollingPreviewWindow
    private let transcribe: @Sendable ([Float]) async throws -> String?
    private let onDraft: @Sendable (String?) async -> Void
    private let onFailure: @Sendable (any Error) async -> Void
    private var ready = false
    private var finished = false
    private var latestCount = 0
    private var pending: [Float]?
    private var flight: Flight?
    private var frozenOffset = 0
    private var frozenText = ""

    public init(
        window: RollingPreviewWindow = .qwen,
        transcribe: @escaping @Sendable ([Float]) async throws -> String?,
        onDraft: @escaping @Sendable (String?) async -> Void,
        onFailure: @escaping @Sendable (any Error) async -> Void
    ) {
        self.window = window
        self.transcribe = transcribe
        self.onDraft = onDraft
        self.onFailure = onFailure
    }

    public func enable() {
        guard !finished else { return }
        ready = true
        startPending()
    }

    public func offer(_ samples: [Float]) {
        guard !finished, samples.count > latestCount else { return }
        latestCount = samples.count
        pending = samples
        startPending()
    }

    /// Cancels speculation and settles its callbacks before final inference.
    public func finish() async {
        finished = true
        pending = nil
        let current = flight?.task
        current?.cancel()
        await current?.value
    }

    /// Joins frozen and tail preview text: no space around CJK text or before
    /// closing punctuation, one space between other words.
    public static func join(_ left: String, _ right: String) -> String {
        let left = left.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = left.unicodeScalars.last else { return right }
        guard let first = right.unicodeScalars.first else { return left }
        if isCJK(last) || isCJK(first) || ",.;:!?)]}%".unicodeScalars.contains(first) {
            return left + right
        }
        return left + " " + right
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
             0xFF00...0xFFEF, 0x20000...0x2FA1F:
            true
        default:
            false
        }
    }

    private func startPending() {
        guard ready, !finished, flight == nil, let samples = pending else { return }
        pending = nil
        let token = UUID()
        let operation = transcribe
        let window = window
        let startOffset = frozenOffset
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Outcome, any Error>
            do {
                var offset = startOffset
                var frozen: [String] = []
                while let cut = window.boundary(in: samples, from: offset) {
                    try Task.checkCancellation()
                    if let text = try await operation(Array(samples[offset..<cut])) { frozen.append(text) }
                    offset = cut
                }
                try Task.checkCancellation()
                let tail = try await operation(Array(samples[offset...]))
                try Task.checkCancellation()
                result = .success(Outcome(frozenOffset: offset, frozenText: frozen, tail: tail))
            } catch {
                result = .failure(error)
            }
            await self?.complete(token, result: result)
        }
        flight = Flight(token: token, task: task)
    }

    private func complete(_ token: UUID, result: Result<Outcome, any Error>) async {
        guard flight?.token == token else { return }
        if !finished {
            switch result {
            case .success(let outcome):
                frozenOffset = outcome.frozenOffset
                frozenText = outcome.frozenText.reduce(frozenText, Self.join)
                // Short recordings never freeze anything and keep the model's text unchanged.
                await onDraft(frozenText.isEmpty ? outcome.tail : Self.join(frozenText, outcome.tail ?? ""))
            case .failure(let error):
                finished = true
                pending = nil
                await onFailure(error)
            }
        }
        flight = nil
        startPending()
    }
}
