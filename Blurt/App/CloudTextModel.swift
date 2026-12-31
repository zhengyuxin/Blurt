import BlurtCore
import Foundation
import Observation
import Security

nonisolated enum CloudTextProvider: String, CaseIterable, Identifiable, Sendable {
    case openAI = "Azure OpenAI"
    case translator = "Microsoft Translator"
    var id: Self { self }
}

@MainActor
@Observable
final class CloudTextModel {
    var settings = CloudTextSettings()
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var isProcessing = false
    private(set) var processingStartedAt: Date?
    private(set) var processingSeconds: Double?
    private(set) var firstPreviewSeconds: Double?
    private(set) var preview = BilingualTextPreview()
    private(set) var preferredLanguage = BilingualLanguage.english
    private(set) var resultDeployment = ""
    private(set) var resultMode = CloudTextSettings.PerformanceMode.speed
    private(set) var isVerifying = false
    private(set) var requestID: UUID?
    private(set) var chineseReview: TranscriptReview?
    private(set) var englishReview: TranscriptReview?
    private(set) var savedKeys: Set<CloudTextProvider> = []
    private(set) var checkingKeys: Set<CloudTextProvider> = []
    private(set) var keyStatusErrors: [CloudTextProvider: String] = [:]
    private var modelCatalog: [String]?
    private var modelCatalogEndpoint: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var keyStatusTask: Task<Void, Never>?
    @ObservationIgnored private var keyRevisions: [CloudTextProvider: UUID] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let service: CloudTextService
    @ObservationIgnored private let readKey: @Sendable (CloudTextProvider) async throws -> String?
    @ObservationIgnored private let writeKey: @MainActor (String, CloudTextProvider) throws -> Void
    @ObservationIgnored private let isTesting: Bool
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let storageKey = "cloudTextSettings"

    init(
        isTesting: Bool, service: CloudTextService = CloudTextService(),
        readKey: (@Sendable (CloudTextProvider) async throws -> String?)? = nil,
        writeKey: (@MainActor (String, CloudTextProvider) throws -> Void)? = nil
    ) {
        self.isTesting = isTesting
        self.service = service
        self.readKey = readKey ?? CloudTextKeychain.read
        self.writeKey = writeKey ?? CloudTextKeychain.save
        guard !isTesting else { return }
        if let data = defaults.data(forKey: storageKey) {
            do { settings = try JSONDecoder().decode(CloudTextSettings.self, from: data) }
            catch { self.error = "Cloud settings could not be read. Cloud processing remains off; save your configuration again." }
        }
        checkingKeys = Set(CloudTextProvider.allCases)
        let revisions = Dictionary(uniqueKeysWithValues: CloudTextProvider.allCases.map { ($0, UUID()) })
        keyRevisions = revisions
        let read = self.readKey
        keyStatusTask = Task { [weak self] in
            for provider in CloudTextProvider.allCases {
                do {
                    let exists = try await read(provider) != nil
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    guard self.keyRevisions[provider] == revisions[provider] else { continue }
                    if exists { self.savedKeys.insert(provider) }
                    self.checkingKeys.remove(provider)
                } catch {
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    guard self.keyRevisions[provider] == revisions[provider] else { continue }
                    self.checkingKeys.remove(provider)
                    self.keyStatusErrors[provider] = error.localizedDescription
                }
            }
        }
    }

    deinit {
        task?.cancel()
        keyStatusTask?.cancel()
    }

    var availableModels: [String]? {
        modelCatalogEndpoint == settings.openAIEndpoint ? modelCatalog : nil
    }

    func readAvailableModels() async {
        guard !isTesting, !isVerifying else { return }
        isVerifying = true
        error = nil
        notice = nil
        modelCatalog = nil
        modelCatalogEndpoint = nil
        defer { isVerifying = false }
        let generation = generation
        let configuration = settings
        let id = UUID()
        let started = ContinuousClock.now
        DictationPerformance.record(.cloudCatalogStarted, requestID: id)
        do {
            let key = try await readKey(.openAI) ?? ""
            try Task.checkCancellation()
            guard self.generation == generation, settings.openAIEndpoint == configuration.openAIEndpoint else { return }
            let models = try await service.availableModels(settings: configuration, key: key)
            try Task.checkCancellation()
            guard self.generation == generation, settings.openAIEndpoint == configuration.openAIEndpoint else { return }
            modelCatalog = models
            modelCatalogEndpoint = configuration.openAIEndpoint
            DictationPerformance.recordModelCatalog(models, requestID: id)
            DictationPerformance.record(.cloudCatalogFinished, requestID: id, seconds: Self.elapsed(since: started))
            notice = "Model catalog loaded. Entries are not verified deployments; no configuration was changed."
        } catch is CancellationError {
            return
        } catch {
            guard self.generation == generation, settings.openAIEndpoint == configuration.openAIEndpoint,
                  !Task.isCancelled else { return }
            DictationPerformance.record(.cloudCatalogFailed, requestID: id, seconds: Self.elapsed(since: started))
            self.error = error.localizedDescription
        }
    }

    func saveSettings() {
        cancel()
        guard !isTesting else { settings.enabled = false; return }
        do {
            defaults.set(try JSONEncoder().encode(settings), forKey: storageKey)
            error = nil
            notice = settings.enabled
                ? "Saved. Future completed dictations send text to your configured Azure services."
                : "Saved. Future dictations remain local."
        } catch {
            self.error = "Cloud settings could not be saved."
        }
    }

    func saveKey(_ value: String, provider: CloudTextProvider) -> Bool {
        guard !isTesting else { return false }
        do {
            try writeKey(value, provider)
            keyRevisions[provider] = UUID()
            checkingKeys.remove(provider)
            keyStatusErrors[provider] = nil
            savedKeys.insert(provider)
            error = nil
            notice = "API key saved in Keychain."
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func process(
        id: UUID, text: String, preferredLanguage: BilingualLanguage = .english,
        vocabularyHints: String = "",
        onCompleted: (@MainActor @Sendable (BilingualText) -> Void)? = nil
    ) {
        reset()
        guard !isTesting, settings.enabled else { return }
        requestID = id
        isProcessing = true
        processingStartedAt = Date()
        let started = ContinuousClock.now
        let generation = generation
        let configuration = settings
        self.preferredLanguage = preferredLanguage
        resultDeployment = configuration.selectedDeployment
        resultMode = configuration.performanceMode
        DictationPerformance.record(.cloudStarted, requestID: id)
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == generation {
                    self.isProcessing = false
                    let elapsed = started.duration(to: .now).components
                    self.processingSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                }
            }
            do {
                let keys = try await credentials(for: configuration, requestID: id)
                try Task.checkCancellation()
                guard self.generation == generation, requestID == id else { return }
                let result = try await service.process(
                    text, settings: configuration,
                    openAIKey: keys.openAI, translatorKey: keys.translator,
                    preferredLanguage: preferredLanguage,
                    vocabularyHints: vocabularyHints,
                    onProgress: { progress in
                        guard !Task.isCancelled else { return }
                        DictationPerformance.record(progress, requestID: id, seconds: Self.elapsed(since: started))
                    },
                    onPreview: { @MainActor [weak self] value in
                        guard let self, !Task.isCancelled, self.generation == generation,
                              self.requestID == id else { return }
                        self.preview = value
                        if self.firstPreviewSeconds == nil {
                            let elapsed = started.duration(to: .now).components
                            self.firstPreviewSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                            DictationPerformance.record(
                                .cloudFirstPreview, requestID: id, seconds: self.firstPreviewSeconds
                            )
                        }
                    }
                )
                try Task.checkCancellation()
                guard self.generation == generation, requestID == id else { return }
                chineseReview = TranscriptReview(requestID: id, originalText: result.chinese) {
                    _ = try SystemClipboard.export($0)
                }
                englishReview = TranscriptReview(requestID: id, originalText: result.english) {
                    _ = try SystemClipboard.export($0)
                }
                DictationPerformance.record(.cloudFinished, requestID: id, seconds: Self.elapsed(since: started))
                onCompleted?(result)
            } catch is CancellationError {
                if self.generation == generation {
                    DictationPerformance.record(.cloudCancelled, requestID: id)
                }
                return
            } catch {
                guard self.generation == generation, requestID == id, !Task.isCancelled else { return }
                self.error = error.localizedDescription
                DictationPerformance.record(.cloudFailed, requestID: id, seconds: Self.elapsed(since: started))
            }
        }
    }

    func verify(_ provider: CloudTextProvider) async {
        guard !isTesting, !isVerifying else { return }
        let verificationID = UUID()
        let started = ContinuousClock.now
        DictationPerformance.record(.cloudVerificationStarted, requestID: verificationID)
        isVerifying = true
        error = nil
        notice = nil
        defer { isVerifying = false }
        let generation = generation
        do {
            var configuration = settings
            configuration.enabled = true
            let key = try await readKey(provider) ?? ""
            try Task.checkCancellation()
            guard self.generation == generation else { return }
            if provider == .openAI {
                configuration.route = .openAI
                _ = try await service.process(
                    "Connection test.", settings: configuration,
                    openAIKey: key, translatorKey: "",
                    onProgress: { progress in
                        guard !Task.isCancelled else { return }
                        DictationPerformance.record(
                            progress, requestID: verificationID, seconds: Self.elapsed(since: started)
                        )
                    },
                    onPreview: { _ in }
                )
            } else {
                try await service.verifyTranslator(
                    settings: configuration, key: key
                )
            }
            try Task.checkCancellation()
            guard self.generation == generation else { return }
            DictationPerformance.record(
                .cloudVerificationFinished, requestID: verificationID, seconds: Self.elapsed(since: started)
            )
            notice = "\(provider.rawValue) connection verified with a fixed test phrase."
        } catch is CancellationError {
            return
        } catch {
            guard self.generation == generation, !Task.isCancelled else { return }
            DictationPerformance.record(
                .cloudVerificationFailed, requestID: verificationID, seconds: Self.elapsed(since: started)
            )
            self.error = error.localizedDescription
        }
    }

    func cancel() {
        if isProcessing { DictationPerformance.record(.cloudCancelled, requestID: requestID) }
        generation = UUID()
        task?.cancel()
        task = nil
        if isProcessing { error = "Cloud processing cancelled. The original is unchanged." }
        isProcessing = false
    }

    func reset() {
        cancel()
        requestID = nil
        chineseReview = nil
        englishReview = nil
        processingStartedAt = nil
        processingSeconds = nil
        firstPreviewSeconds = nil
        preview = BilingualTextPreview()
        resultDeployment = ""
        error = nil
    }

    private func credentials(
        for configuration: CloudTextSettings, requestID: UUID
    ) async throws -> (openAI: String, translator: String) {
        let started = ContinuousClock.now
        defer { DictationPerformance.record(.credentialsRead, requestID: requestID, seconds: Self.elapsed(since: started)) }
        try Task.checkCancellation()
        let openAI = try await readKey(.openAI) ?? ""
        try Task.checkCancellation()
        let translator: String
        if configuration.route == .translatorThenOpenAI {
            translator = try await readKey(.translator) ?? ""
        } else {
            translator = ""
        }
        try Task.checkCancellation()
        return (openAI, translator)
    }

    private nonisolated static func elapsed(since start: ContinuousClock.Instant) -> Double {
        let value = start.duration(to: .now).components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }
}

private nonisolated enum CloudTextKeychain {
    private static let readQueue = DispatchQueue(
        label: "sea5star.Blurt.credentials", qos: .userInitiated, attributes: .concurrent
    )

    private static func query(_ provider: CloudTextProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "sea5star.Blurt.CloudText",
            kSecAttrAccount as String: provider.rawValue
        ]
    }

    static func read(_ provider: CloudTextProvider) async throws -> String? {
        try Task.checkCancellation()
        // Blocking Security work must not occupy MainActor or a cooperative executor thread.
        let value: String? = try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do { continuation.resume(returning: try readBlocking(provider)) }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return value
    }

    private static func readBlocking(_ provider: CloudTextProvider) throws -> String? {
        var query = query(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw KeychainFailure(status: status) }
        return value
    }

    static func save(_ value: String, provider: CloudTextProvider) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else {
            throw CloudTextError.configuration("nonblank API key without whitespace")
        }
        let query = query(provider)
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }

    private nonisolated struct KeychainFailure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Keychain access failed (\(status)). No API key was exported." }
    }
}
