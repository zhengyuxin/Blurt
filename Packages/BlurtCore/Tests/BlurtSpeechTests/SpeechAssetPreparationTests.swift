import Foundation
import Testing
@testable import BlurtSpeech

@Suite("Explicit model asset preparation")
struct SpeechAssetPreparationTests {
    @Test func installedAssetsDoNotRequestADownload() async throws {
        let assets = TestSpeechAssets(states: [.installed])

        let availability = try await SpeechAssetPreparation.prepare(using: assets)

        #expect(availability.isReady)
        #expect(availability.localeIdentifier == "en_US")
        #expect(await assets.requestCount == 0)
    }

    @Test func missingAssetsAreInstalledAndThenChecked() async throws {
        let assets = TestSpeechAssets(states: [.missing, .installed])

        let availability = try await SpeechAssetPreparation.prepare(using: assets)

        #expect(availability.isReady)
        #expect(await assets.requestCount == 1)
        #expect(await assets.installation.downloadCount == 1)
        #expect(await assets.checkedLocales == ["en_US", "en_US"])
        #expect(await assets.requestedLocales == ["en_US"])
    }

    @Test func unsupportedAssetsNeverRequestADownload() async {
        let assets = TestSpeechAssets(states: [.unsupported])

        await #expect(throws: SpeechFailure.unsupportedLanguage) {
            try await SpeechAssetPreparation.prepare(using: assets)
        }

        #expect(await assets.requestCount == 0)
    }

    @Test func aCompletedRequestWithoutInstalledAssetsIsNotReady() async {
        let assets = TestSpeechAssets(states: [.missing, .downloading])

        await #expect(throws: SpeechFailure.assetsNotInstalled) {
            try await SpeechAssetPreparation.prepare(using: assets)
        }

        #expect(await assets.installation.downloadCount == 1)
    }

    @Test func aConsolidatedRequestStillRequiresInstalledAssets() async throws {
        let assets = TestSpeechAssets(states: [.missing, .installed], hasRequest: false)

        let availability = try await SpeechAssetPreparation.prepare(using: assets)

        #expect(availability.isReady)
        #expect(await assets.requestCount == 1)
        #expect(await assets.installation.downloadCount == 0)
    }

    @Test func noRequestDoesNotTurnMissingAssetsIntoSuccess() async {
        let assets = TestSpeechAssets(states: [.missing], hasRequest: false)

        await #expect(throws: SpeechFailure.assetsNotInstalled) {
            try await SpeechAssetPreparation.prepare(using: assets)
        }
    }

    @Test func anUnresolvableLanguageNeverRequestsAssets() async {
        let assets = TestSpeechAssets(states: [.missing], locale: nil)

        await #expect(throws: SpeechFailure.unsupportedLanguage) {
            try await SpeechAssetPreparation.prepare(using: assets)
        }

        #expect(await assets.checkedLocales.isEmpty)
        #expect(await assets.requestCount == 0)
    }

    @Test func installationFailureIsPreservedWithoutReportingReadiness() async {
        let failure = SpeechFailure.system(domain: "TestAssetInstallation", code: 7)
        let assets = TestSpeechAssets(states: [.missing, .installed], installationFailure: failure)

        await #expect(throws: failure) {
            try await SpeechAssetPreparation.prepare(using: assets)
        }

        #expect(await assets.checkedLocales.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func progressReachesTheMainActorWithoutDownloadingRealAssets() async throws {
        let assets = TestSpeechAssets(states: [.missing, .installed])
        let updates = AsyncStream<Double?>.makeStream()
        let task = Task {
            try await SpeechAssetPreparation.prepare(using: assets) { value in
                MainActor.assertIsolated()
                updates.continuation.yield(value)
            }
        }
        defer { updates.continuation.finish() }
        var received: Set<Double> = []
        for await value in updates.stream {
            if let value { received.insert(value) }
            if received.isSuperset(of: [0.5, 1]) { break }
        }

        #expect(try await task.value.isReady)
        #expect(received.isSuperset(of: [0.5, 1]))
    }

    @Test(arguments: AssetCancellationPoint.allCases)
    func cancellationStopsPreparationAtEveryAsyncBoundary(point: AssetCancellationPoint) async {
        let assets = TestSpeechAssets(states: [.missing, .installed], cancelAt: point)
        let task = Task {
            if point == .beforePreparation {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try await SpeechAssetPreparation.prepare(using: assets)
        }

        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        switch point {
        case .beforePreparation:
            #expect(await assets.localeLookupCount == 0)
        case .locale:
            #expect(await assets.checkedLocales.isEmpty)
        case .initialStatus:
            #expect(await assets.requestCount == 0)
        case .installationRequest:
            #expect(await assets.installation.downloadCount == 0)
        case .installation:
            #expect(assets.installation.progress.isCancelled)
            #expect(await assets.checkedLocales.count == 1)
        case .finalStatus:
            break
        }
    }
}

enum AssetCancellationPoint: CaseIterable, Sendable {
    case beforePreparation
    case locale
    case initialStatus
    case installationRequest
    case installation
    case finalStatus
}

private actor TestSpeechAssets: SpeechAssetProvider {
    let installation: TestSpeechInstallation
    private var states: [SpeechAvailability.State]
    private let hasRequest: Bool
    private let cancelAt: AssetCancellationPoint?
    private let locale: Locale?
    private(set) var localeLookupCount = 0
    private(set) var requestCount = 0
    private(set) var checkedLocales: [String] = []
    private(set) var requestedLocales: [String] = []

    init(
        states: [SpeechAvailability.State], hasRequest: Bool = true,
        cancelAt: AssetCancellationPoint? = nil,
        locale: Locale? = Locale(identifier: "en_US"),
        installationFailure: SpeechFailure? = nil
    ) {
        self.states = states
        self.hasRequest = hasRequest
        self.cancelAt = cancelAt
        self.locale = locale
        installation = TestSpeechInstallation(
            cancelDuringDownload: cancelAt == .installation, failure: installationFailure
        )
    }

    func resolvedLocale() async -> Locale? {
        localeLookupCount += 1
        if cancelAt == .locale {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return locale
    }

    func state(for locale: Locale) async -> SpeechAvailability.State {
        checkedLocales.append(locale.identifier)
        if (cancelAt == .initialStatus && checkedLocales.count == 1)
            || (cancelAt == .finalStatus && checkedLocales.count == 2) {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        if states.count > 1 { return states.removeFirst() }
        return states[0]
    }

    func installationRequest(for locale: Locale) async throws -> (any SpeechAssetInstallation)? {
        requestCount += 1
        requestedLocales.append(locale.identifier)
        if cancelAt == .installationRequest {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        return hasRequest ? installation : nil
    }
}

private actor TestSpeechInstallation: SpeechAssetInstallation {
    nonisolated let progress = Progress(totalUnitCount: 100)
    private let cancelDuringDownload: Bool
    private let failure: SpeechFailure?
    private(set) var downloadCount = 0

    init(cancelDuringDownload: Bool, failure: SpeechFailure?) {
        self.cancelDuringDownload = cancelDuringDownload
        self.failure = failure
    }

    func downloadAndInstall() async throws {
        downloadCount += 1
        if let failure { throw failure }
        progress.completedUnitCount = 50
        if cancelDuringDownload {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        progress.completedUnitCount = 100
    }
}
