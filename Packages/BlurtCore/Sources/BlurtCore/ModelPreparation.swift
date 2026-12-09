import Foundation

@MainActor
public enum ModelPreparation {
    public static func run<Result: Sendable>(
        release: @MainActor () async throws -> Void,
        prepare: @MainActor () async throws -> Result
    ) async throws -> Result {
        try Task.checkCancellation()
        try await release()
        try Task.checkCancellation()
        let result = try await prepare()
        try Task.checkCancellation()
        return result
    }
}
