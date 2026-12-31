import Foundation

public actor QwenModelStore {
    private let rootDirectory: URL
    private let definitions: [QwenModelID: QwenModelDefinition]
    private let downloader: any QwenModelDownloading
    private var preparation: QwenModelPreparation?
    private var inspectedFingerprints: [QwenModelID: [String: QwenModelFingerprint]] = [:]

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
        definitions = Dictionary(uniqueKeysWithValues: QwenModelID.allCases.map { ($0, $0.definition) })
        downloader = QwenModelHTTPDownloader()
    }

    init(
        rootDirectory: URL, definitions: [QwenModelID: QwenModelDefinition],
        downloader: any QwenModelDownloading
    ) {
        self.rootDirectory = rootDirectory
        self.definitions = definitions
        self.downloader = downloader
    }

    public func inspect(_ model: QwenModelID) async -> QwenModelAvailability {
        if preparation?.model == model {
            return QwenModelAvailability(
                state: .preparing, detail: "Downloading and verifying the local Qwen model.",
                directory: nil
            )
        }
        do {
            try Task.checkCancellation()
            let definition = try definition(for: model)
            guard let root = try QwenModelDirectory.root(at: rootDirectory, create: false),
                  let directory = try root.child(model.rawValue) else {
                return QwenModelAvailability(
                    state: .missing, detail: QwenModelStoreError.notInstalled.localizedDescription,
                    directory: nil
                )
            }
            try validate(directory, definition: definition, hashFiles: false)
            return QwenModelAvailability(
                state: .installed, detail: "The pinned Qwen model is installed locally.",
                directory: directory.url
            )
        } catch is CancellationError {
            return QwenModelAvailability(
                state: .invalid, detail: "Qwen model inspection was cancelled.", directory: nil
            )
        } catch {
            return QwenModelAvailability(
                state: .invalid, detail: Self.sanitized(error).localizedDescription, directory: nil
            )
        }
    }

    public func prepare(
        _ model: QwenModelID,
        onProgress: @escaping @MainActor @Sendable (Double?) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        guard preparation == nil else { throw QwenModelStoreError.preparationInProgress }
        let request = QwenModelPreparation(model: model, onProgress: onProgress)
        preparation = request
        defer {
            request.invalidate()
            preparation = nil
        }
        return try await withTaskCancellationHandler {
            var root: QwenModelDirectory?
            var stagingName: String?
            let definition = try definition(for: model)
            let allowed = Self.allowedFiles(definition)
            do {
                try request.checkCancellation()
                guard let directory = try QwenModelDirectory.root(at: rootDirectory, create: true) else {
                    throw QwenModelStoreError.storageFailure
                }
                root = directory
                let previous = try directory.child(model.rawValue)
                if let previous {
                    _ = try previous.validateContents(allowed: allowed)
                    do {
                        try validate(previous, definition: definition, hashFiles: true)
                        try request.checkCancellation()
                        await request.report(completed: 1, total: 1, installed: true)
                        return previous.url
                    } catch let error as QwenModelStoreError {
                        switch error {
                        case .invalidInstallation, .sizeMismatch, .checksumMismatch:
                            break
                        default:
                            throw error
                        }
                    }
                }
                await request.report(completed: 0, total: definition.downloadBytes)
                try request.checkCancellation()
                let name = ".blurt-\(model.rawValue)-\(UUID().uuidString).staging"
                let staging = try directory.makeChild(name)
                stagingName = name
                var verified: [QwenModelReceipt.File] = []
                var completed: Int64 = 0
                for file in definition.files {
                    try request.checkCancellation()
                    let output = try staging.makeFile(file.name)
                    let offset = completed
                    let url = try Self.downloadURL(file, definition: definition)
                    do {
                        try await downloader.download(file, from: url, into: output) { bytes in
                            let count = offset + min(file.byteCount, max(0, bytes))
                            Task { @MainActor in
                                request.report(completed: count, total: definition.downloadBytes)
                            }
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as QwenModelStoreError {
                        throw error
                    } catch {
                        throw QwenModelStoreError.downloadFailed
                    }
                    try request.checkCancellation()
                    try output.finish()
                    let fingerprint = try staging.verify(file)
                    verified.append(QwenModelReceipt.File(
                        name: file.name, byteCount: file.byteCount, sha256: file.sha256,
                        fingerprint: fingerprint
                    ))
                    completed += file.byteCount
                    await request.report(completed: completed, total: definition.downloadBytes)
                }
                try request.checkCancellation()
                let receipt = QwenModelReceipt(
                    version: 1, model: model, repository: definition.repository,
                    revision: definition.revision, files: verified
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let receiptFile = try staging.makeFile(QwenModelReceipt.name)
                try receiptFile.write(encoder.encode(receipt))
                try receiptFile.finish()
                try validate(staging, definition: definition, hashFiles: false)
                try request.commit {
                    try directory.publish(
                        staging: staging, named: name, as: model.rawValue, replacing: previous
                    )
                }
                if previous != nil {
                    try directory.removeChild(name, allowedFiles: allowed)
                }
                stagingName = nil
                await request.report(completed: 1, total: 1, installed: true)
                return directory.url.appendingPathComponent(model.rawValue, isDirectory: true)
            } catch {
                request.invalidate()
                if let root, let stagingName {
                    do {
                        try root.removeChild(stagingName, allowedFiles: allowed)
                    } catch {
                        throw QwenModelStoreError.cleanupFailed
                    }
                }
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                throw Self.sanitized(error)
            }
        } onCancel: {
            request.cancel()
        }
    }

    public func prepareForLoading(_ model: QwenModelID) async throws -> URL {
        let directory = try verifiedDirectory(model, hashFiles: true)
        try directory.discardGeneratedTokenizer()
        return directory.url
    }

    /// Verifies that an already-loaded model's pinned directory and files remain intact via
    /// receipt and descriptor fingerprints, re-hashing bytes only when metadata changed.
    public func verifyLoadedDirectory(_ model: QwenModelID) async throws -> URL {
        try verifiedDirectory(model, hashFiles: false).url
    }

    public func requireInstalledDirectory(_ model: QwenModelID) async throws -> URL {
        try verifiedDirectory(model, hashFiles: true).url
    }

    private func verifiedDirectory(_ model: QwenModelID, hashFiles: Bool) throws -> QwenModelDirectory {
        do {
            try Task.checkCancellation()
            let definition = try definition(for: model)
            guard let root = try QwenModelDirectory.root(at: rootDirectory, create: false),
                  let directory = try root.child(model.rawValue) else {
                throw QwenModelStoreError.notInstalled
            }
            // Receipts accelerate listings and warm re-checks, never replace hashing before a cold load.
            try validate(directory, definition: definition, hashFiles: hashFiles)
            try Task.checkCancellation()
            try directory.confirmRootStillExists()
            return directory
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.sanitized(error)
        }
    }

    public func remove(_ model: QwenModelID) async throws {
        try Task.checkCancellation()
        guard preparation?.model != model else { throw QwenModelStoreError.preparationInProgress }
        do {
            let definition = try definition(for: model)
            guard let root = try QwenModelDirectory.root(at: rootDirectory, create: false) else { return }
            try root.confirmRootStillExists()
            try root.removeChild(model.rawValue, allowedFiles: Self.allowedFiles(definition))
            inspectedFingerprints[model] = nil
        } catch {
            throw Self.sanitized(error)
        }
    }

    private func definition(for model: QwenModelID) throws -> QwenModelDefinition {
        guard let definition = definitions[model], definition.id == model else {
            throw QwenModelStoreError.invalidInstallation
        }
        return definition
    }

    private func validate(
        _ directory: QwenModelDirectory, definition: QwenModelDefinition, hashFiles: Bool
    ) throws {
        _ = try directory.validateContents(allowed: Self.allowedFiles(definition))
        let receipt: QwenModelReceipt
        do {
            receipt = try JSONDecoder().decode(
                QwenModelReceipt.self, from: directory.readReceipt(QwenModelReceipt.name)
            )
        } catch is DecodingError {
            throw QwenModelStoreError.invalidInstallation
        }
        guard receipt.version == 1, receipt.model == definition.id,
              receipt.repository == definition.repository, receipt.revision == definition.revision,
              receipt.files.count == definition.files.count else {
            throw QwenModelStoreError.invalidInstallation
        }
        for (expected, verified) in zip(definition.files, receipt.files) {
            try Task.checkCancellation()
            guard verified.name == expected.name, verified.byteCount == expected.byteCount,
                  verified.sha256 == expected.sha256,
                  verified.fingerprint.byteCount == expected.byteCount else {
                throw QwenModelStoreError.invalidInstallation
            }
            let fingerprint = try directory.fingerprint(expected.name)
            // Cached filesystem identities may change without changing the pinned bytes.
            if hashFiles || (fingerprint != verified.fingerprint
                             && inspectedFingerprints[definition.id]?[expected.name] != fingerprint) {
                let checked = try directory.verify(expected)
                inspectedFingerprints[definition.id, default: [:]][expected.name] = checked
            }
        }
    }

    private static func allowedFiles(_ definition: QwenModelDefinition) -> Set<String> {
        Set(definition.files.map(\.name)).union([QwenModelReceipt.name, "tokenizer.json"])
    }

    private static func downloadURL(
        _ file: QwenModelFile, definition: QwenModelDefinition
    ) throws -> URL {
        guard !file.name.contains("/"), !file.name.contains(".."),
              let url = URL(string:
                "https://huggingface.co/\(definition.repository)/resolve/\(definition.revision)/\(file.name)"
              ) else {
            throw QwenModelStoreError.untrustedDownloadURL
        }
        return url
    }

    private static func sanitized(_ error: any Error) -> QwenModelStoreError {
        (error as? QwenModelStoreError) ?? .storageFailure
    }
}

private struct QwenModelReceipt: Codable {
    static let name = ".blurt-qwen-receipt.json"

    let version: Int
    let model: QwenModelID
    let repository: String
    let revision: String
    let files: [File]

    struct File: Codable {
        let name: String
        let byteCount: Int64
        let sha256: String
        let fingerprint: QwenModelFingerprint
    }
}

private final class QwenModelPreparation: @unchecked Sendable {
    let model: QwenModelID
    private let lock = NSLock()
    private var cancelled = false
    private var active = true
    private let onProgress: @MainActor @Sendable (Double?) -> Void
    @MainActor private var lastProgress = -1.0

    init(model: QwenModelID, onProgress: @escaping @MainActor @Sendable (Double?) -> Void) {
        self.model = model
        self.onProgress = onProgress
    }

    func cancel() { lock.withLock { cancelled = true } }
    func invalidate() { lock.withLock { active = false } }

    func checkCancellation() throws {
        try Task.checkCancellation()
        guard lock.withLock({ !cancelled && active }) else { throw CancellationError() }
    }

    func commit(_ action: () throws -> Void) throws {
        try lock.withLock {
            guard !cancelled, active, !Task.isCancelled else { throw CancellationError() }
            try action()
        }
    }

    @MainActor func report(completed: Int64, total: Int64, installed: Bool = false) {
        guard lock.withLock({ active && !cancelled }) else { return }
        let value = installed ? 1 : min(0.99, Double(completed) / Double(max(1, total)))
        guard value > lastProgress else { return }
        lastProgress = value
        onProgress(value)
    }
}
