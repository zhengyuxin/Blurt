import Foundation

public nonisolated enum QwenCapturePreparation {
    public static func collect(
        prepare: @escaping @Sendable () async throws -> Void,
        capture: @escaping @Sendable () async throws -> [Float],
        onFailure: @escaping @MainActor @Sendable (any Error) -> Void
    ) async throws -> [Float] {
        async let prepared: Void = reportPreparation(prepare, onFailure: onFailure)
        let samples: [Float]
        do {
            samples = try await capture()
        } catch {
            await onFailure(error)
            throw error
        }
        try await prepared
        return samples
    }

    private static func reportPreparation(
        _ prepare: @Sendable () async throws -> Void,
        onFailure: @MainActor @Sendable (any Error) -> Void
    ) async throws {
        do {
            try await prepare()
        } catch {
            await onFailure(error)
            throw error
        }
    }
}
