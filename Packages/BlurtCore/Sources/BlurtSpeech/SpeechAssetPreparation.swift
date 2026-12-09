import Foundation

protocol SpeechAssetProvider: Sendable {
    func resolvedLocale() async -> Locale?
    func state(for locale: Locale) async -> SpeechAvailability.State
    func installationRequest(for locale: Locale) async throws -> (any SpeechAssetInstallation)?
}

protocol SpeechAssetInstallation: Sendable {
    nonisolated var progress: Progress { get }
    func downloadAndInstall() async throws
}

nonisolated enum SpeechAssetPreparation {
    static func prepare(
        using provider: any SpeechAssetProvider,
        onProgress: @escaping @MainActor @Sendable (Double?) -> Void = { _ in }
    ) async throws -> SpeechAvailability {
        try Task.checkCancellation()
        let resolvedLocale = await provider.resolvedLocale()
        try Task.checkCancellation()
        guard let locale = resolvedLocale else {
            throw SpeechFailure.unsupportedLanguage
        }
        let before = await provider.state(for: locale)
        try Task.checkCancellation()
        guard before != .unsupported else { throw SpeechFailure.unsupportedLanguage }
        if before != .installed,
           let request = try await provider.installationRequest(for: locale) {
            let progress = request.progress
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let observation = progress.observe(\.fractionCompleted, options: [.initial, .new]) { value, _ in
                    let fraction = value.fractionCompleted
                    Task { @MainActor in
                        onProgress(fraction.isFinite ? min(1, max(0, fraction)) : nil)
                    }
                }
                defer { observation.invalidate() }
                try await request.downloadAndInstall()
            } onCancel: {
                progress.cancel()
            }
        }
        try Task.checkCancellation()
        let after = await provider.state(for: locale)
        try Task.checkCancellation()
        guard after == .installed else { throw SpeechFailure.assetsNotInstalled }
        return SpeechAvailability(localeIdentifier: locale.identifier, state: after)
    }
}
