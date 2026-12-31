import CryptoKit
import Foundation
import Testing
@testable import BlurtCore

@Suite("Verified explicit Qwen asset store")
struct QwenModelStoreTests {
    @Test(arguments: ["device", "modificationDate"])
    func metadataChangesReverifyValidFilesWithoutDownloading(change: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let installed = try await qwenTestStore(root: root).prepare(.qwen06B, onProgress: { _ in })
        let receiptURL = installed.appendingPathComponent(".blurt-qwen-receipt.json")
        if change == "device" {
            var receipt = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any]
            )
            var records = try #require(receipt["files"] as? [[String: Any]])
            for index in records.indices {
                var fingerprint = try #require(records[index]["fingerprint"] as? [String: Any])
                let device = try #require(fingerprint["device"] as? Int64)
                fingerprint["device"] = device + 1
                records[index]["fingerprint"] = fingerprint
            }
            receipt["files"] = records
            try JSONSerialization.data(withJSONObject: receipt).write(to: receiptURL)
        } else {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1)],
                ofItemAtPath: installed.appendingPathComponent("model.safetensors").path
            )
        }
        let originalReceipt = try Data(contentsOf: receiptURL)
        let store = qwenTestStore(root: root, downloader: .unexpected)

        #expect(await store.inspect(.qwen06B).isReady)
        #expect(try await store.requireInstalledDirectory(.qwen06B) == installed)
        #expect(try await store.prepareForLoading(.qwen06B) == installed)
        #expect(try await store.prepare(.qwen06B, onProgress: { _ in }) == installed)
        #expect(try Data(contentsOf: receiptURL) == originalReceipt)
    }

    @Test func changedMetadataDoesNotAcceptSameSizeCorruptWeights() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let installed = try await qwenTestStore(root: root).prepare(.qwen06B, onProgress: { _ in })
        let weights = installed.appendingPathComponent("model.safetensors")
        var changed = try Data(contentsOf: weights)
        changed[0] ^= 1
        try changed.write(to: weights)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: weights.path
        )
        let store = qwenTestStore(root: root, downloader: .unexpected)

        #expect(await store.inspect(.qwen06B).state == .invalid)
        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await store.requireInstalledDirectory(.qwen06B)
        }
    }

    @Test func inspectionCacheCannotHideChangedBytesAfterMetadataRevalidation() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let weights = installed.appendingPathComponent("model.safetensors")
        let timestamp = Date(timeIntervalSince1970: 1)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: weights.path)
        #expect(await store.inspect(.qwen06B).isReady)
        #expect(await store.inspect(.qwen06B).isReady)
        var changed = try Data(contentsOf: weights)
        changed[0] ^= 1
        try changed.write(to: weights)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: weights.path)

        #expect(await store.inspect(.qwen06B).state == .invalid)
        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await store.requireInstalledDirectory(.qwen06B)
        }
    }

    @Test func allowedModelRootDoesNotRequireReadingItsAncestors() async throws {
        let files = try StoreTestFiles()
        let parent = files.directory.appendingPathComponent("search-only", isDirectory: true)
        let allowed = parent.appendingPathComponent("allowed", isDirectory: true)
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        defer {
            do {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: parent.path
                )
            } catch {
                Issue.record(error)
            }
            files.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o100], ofItemAtPath: parent.path)
        let root = allowed.appendingPathComponent("models", isDirectory: true)
        let store = qwenTestStore(root: root)

        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })

        #expect(await store.inspect(.qwen06B).isReady)
        #expect(try await store.requireInstalledDirectory(.qwen06B) == installed)
        try await store.remove(.qwen06B)
        #expect(await store.inspect(.qwen06B).state == .missing)
    }

    @Test(arguments: ["{broken", "{\"model\":\"altered\"}"])
    func loadingRebuildsDerivedTokenizerWithoutDownloadingWeights(contents: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let installed = try await qwenTestStore(root: root).prepare(.qwen06B, onProgress: { _ in })
        let tokenizer = installed.appendingPathComponent("tokenizer.json")
        let weights = installed.appendingPathComponent("model.safetensors")
        let receipt = installed.appendingPathComponent(".blurt-qwen-receipt.json")
        let originalWeights = try Data(contentsOf: weights)
        let originalReceipt = try Data(contentsOf: receipt)
        try Data(contents.utf8).write(to: tokenizer)
        let store = qwenTestStore(root: root, downloader: .unexpected)

        #expect(try await store.requireInstalledDirectory(.qwen06B) == installed)
        #expect(FileManager.default.fileExists(atPath: tokenizer.path))
        #expect(try await store.prepareForLoading(.qwen06B) == installed)

        #expect(!FileManager.default.fileExists(atPath: tokenizer.path))
        #expect(try Data(contentsOf: weights) == originalWeights)
        #expect(try Data(contentsOf: receipt) == originalReceipt)
        #expect(await store.inspect(.qwen06B).isReady)
    }

    @Test func verifyLoadedDirectoryPreservesDerivedTokenizerAndDetectsTampering() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let installed = try await qwenTestStore(root: root).prepare(.qwen06B, onProgress: { _ in })
        let tokenizer = installed.appendingPathComponent("tokenizer.json")
        try Data("{\"ok\":true}".utf8).write(to: tokenizer)
        let store = qwenTestStore(root: root, downloader: .unexpected)

        #expect(try await store.verifyLoadedDirectory(.qwen06B) == installed)
        #expect(FileManager.default.fileExists(atPath: tokenizer.path))

        let weights = installed.appendingPathComponent("model.safetensors")
        var changed = try Data(contentsOf: weights)
        changed[0] ^= 1
        try changed.write(to: weights)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: weights.path
        )
        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await store.verifyLoadedDirectory(.qwen06B)
        }
    }

    @Test func loadingHashesBytesEvenWhenReceiptFingerprintsWereUpdated() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let weights = installed.appendingPathComponent("model.safetensors")
        var changed = try Data(contentsOf: weights)
        changed[0] ^= 1
        try changed.write(to: weights)
        let openedDirectory = try QwenModelDirectory.root(at: installed, create: false)
        let directory = try #require(openedDirectory)
        let receiptURL = installed.appendingPathComponent(".blurt-qwen-receipt.json")
        var receipt = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        var records = try #require(receipt["files"] as? [[String: Any]])
        let index = try #require(records.firstIndex { $0["name"] as? String == "model.safetensors" })
        records[index]["fingerprint"] = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(directory.fingerprint("model.safetensors"))
        )
        receipt["files"] = records
        try JSONSerialization.data(withJSONObject: receipt).write(to: receiptURL)
        #expect(await store.inspect(.qwen06B).isReady)

        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await store.prepareForLoading(.qwen06B)
        }
    }

    @Test func missingInspectionAndLoadNeverCreateOrDownloadFiles() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let calls = QwenModelTestCounter()
        let store = QwenModelStore(
            rootDirectory: root, definitions: qwenTestDefinitions,
            downloader: QwenModelTestDownloader { _, _, _, _ in
                await calls.increment()
                throw QwenModelStoreError.downloadFailed
            }
        )
        let availability = await store.inspect(.qwen06B)
        #expect(availability.state == .missing)
        #expect(!availability.isReady)
        #expect(availability.directory == nil)
        await #expect(throws: QwenModelStoreError.notInstalled) {
            try await store.requireInstalledDirectory(.qwen06B)
        }
        #expect(await calls.value == 0)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test @MainActor func publishesOnlyCompleteVerifiedFilesAndSurvivesRestart() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let gate = QwenModelTestGate()
        let progress = QwenModelTestProgress()
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            file, _, destination, report in
            try destination.write(qwenTestBytes[file.name]!)
            report(file.byteCount)
            if file.name == "model.safetensors" { await gate.pause() }
        })
        let preparation = Task {
            try await store.prepare(.qwen06B) { value in
                if value == 1 {
                    #expect(FileManager.default.fileExists(
                        atPath: root.appendingPathComponent("qwen06B").path
                    ))
                }
                progress.values.append(value)
            }
        }
        await gate.waitUntilEntered()
        let pending = await store.inspect(.qwen06B)
        #expect(pending.state == .preparing)
        #expect(!pending.isReady)
        #expect(pending.directory == nil)
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent("qwen06B").path
        ))
        #expect(!progress.values.contains(1))
        await gate.open()
        let installed = try await preparation.value
        #expect(installed == root.appendingPathComponent("qwen06B", isDirectory: true))
        #expect(progress.values.first == 0)
        #expect(progress.values.last == 1)
        #expect(progress.values.contains(0.25))
        let numeric = progress.values.compactMap { $0 }
        #expect(numeric == numeric.sorted())
        #expect(numeric.allSatisfy { $0.isFinite && (0...1).contains($0) })
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["qwen06B"])
        let restarted = qwenTestStore(root: root, downloader: .unexpected)
        #expect(await restarted.inspect(.qwen06B).isReady)
        #expect(try await restarted.requireInstalledDirectory(.qwen06B) == installed)
        #expect(try await restarted.prepare(.qwen06B, onProgress: { _ in }) == installed)
    }

    @Test(arguments: [-1, 1]) func rejectsIncorrectByteCounts(delta: Int) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            file, _, destination, report in
            var data = qwenTestBytes[file.name]!
            if file.name == "model.safetensors" {
                if delta < 0 { data.removeLast() } else { data.append(0) }
            }
            try destination.write(data)
            report(Int64(data.count))
        })
        await #expect(throws: QwenModelStoreError.sizeMismatch("model.safetensors")) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func hashFailureCleansStagingAndAllowsAnExplicitRetry() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let attempts = QwenModelTestCounter()
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            file, _, destination, report in
            var data = qwenTestBytes[file.name]!
            if file.name == "model.safetensors", await attempts.increment() == 1 {
                data[0] ^= 1
            }
            try destination.write(data)
            report(file.byteCount)
        })
        await #expect(throws: QwenModelStoreError.checksumMismatch("model.safetensors")) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(await attempts.value == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        _ = try await store.prepare(.qwen06B, onProgress: { _ in })
        #expect(await attempts.value == 2)
        #expect(await store.inspect(.qwen06B).isReady)
    }

    @Test(arguments: [false, true]) func corruptOrMissingCachedFilesAreNeverReady(
        missing: Bool
    ) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let cachedFile = installed.appendingPathComponent("config.json")
        if missing {
            try FileManager.default.removeItem(at: cachedFile)
        } else {
            let attributes = try FileManager.default.attributesOfItem(atPath: cachedFile.path)
            try Data("bad".utf8).write(to: cachedFile)
            try FileManager.default.setAttributes(
                [.modificationDate: attributes[.modificationDate]!],
                ofItemAtPath: cachedFile.path
            )
        }
        #expect(await store.inspect(.qwen06B).state == .invalid)
        let restarted = qwenTestStore(root: root, downloader: .unexpected)
        #expect(await restarted.inspect(.qwen06B).state == .invalid)
        await #expect(throws: (any Error).self) {
            try await restarted.requireInstalledDirectory(.qwen06B)
        }
    }

    @Test(arguments: ["missing", "malformed", "revision"]) func receiptMustMatchPinnedCatalog(
        damage: String
    ) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let receipt = installed.appendingPathComponent(".blurt-qwen-receipt.json")
        switch damage {
        case "missing":
            try FileManager.default.removeItem(at: receipt)
        case "malformed":
            try Data("{broken".utf8).write(to: receipt)
        default:
            var object = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any]
            )
            object["revision"] = String(repeating: "0", count: 40)
            try JSONSerialization.data(withJSONObject: object).write(to: receipt)
        }
        #expect(await store.inspect(.qwen06B).state == .invalid)
        await #expect(throws: (any Error).self) {
            try await store.requireInstalledDirectory(.qwen06B)
        }
    }

    @Test @MainActor func cancellationRejectsLateSuccessAndLateProgress() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let gate = QwenModelTestGate()
        let oldProgress = QwenModelTestProgress()
        let callback = QwenModelTestCallback()
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            file, _, destination, report in
            try destination.write(qwenTestBytes[file.name]!)
            if file.name == "model.safetensors" {
                await callback.save(report)
                await gate.pause()
            }
            report(file.byteCount)
        })
        let preparation = Task {
            try await store.prepare(.qwen06B) { oldProgress.values.append($0) }
        }
        await gate.waitUntilEntered()
        preparation.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await preparation.value }
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let before = oldProgress.values
        await callback.report(Int64.max)
        _ = try await store.prepare(.qwen17B, onProgress: { _ in })
        #expect(oldProgress.values == before)
        #expect(!oldProgress.values.contains(1))
        #expect(await store.inspect(.qwen17B).isReady)
        #expect(await store.inspect(.qwen06B).state == .missing)
    }

    @Test func onePreparationOwnsTheStoreAndCannotBeRemovedWhileActive() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let gate = QwenModelTestGate()
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            file, _, destination, report in
            if file.name == "config.json" { await gate.pause() }
            try destination.write(qwenTestBytes[file.name]!)
            report(file.byteCount)
        })
        let preparation = Task {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        await gate.waitUntilEntered()
        await #expect(throws: QwenModelStoreError.preparationInProgress) {
            try await store.prepare(.qwen17B, onProgress: { _ in })
        }
        await #expect(throws: QwenModelStoreError.preparationInProgress) {
            try await store.remove(.qwen06B)
        }
        await gate.open()
        _ = try await preparation.value
    }

    @Test(arguments: [false, true]) func failedReplacementPreservesThePreviousInstallation(
        cancel: Bool
    ) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let original = qwenTestStore(root: root)
        let installed = try await original.prepare(.qwen06B, onProgress: { _ in })
        let receiptURL = installed.appendingPathComponent(".blurt-qwen-receipt.json")
        let receipt = try Data(contentsOf: receiptURL)
        let current = qwenTestDefinitions[.qwen06B]!
        let replacement = QwenModelDefinition(
            id: current.id, name: current.name, repository: current.repository,
            revision: String(repeating: "a", count: 40), files: current.files
        )
        let gate = QwenModelTestGate()
        let store = QwenModelStore(
            rootDirectory: root, definitions: [.qwen06B: replacement],
            downloader: QwenModelTestDownloader { file, _, destination, _ in
                try destination.write(qwenTestBytes[file.name]!)
                await gate.pause()
                if !cancel { throw URLError(.notConnectedToInternet) }
            }
        )
        let preparation = Task {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        await gate.waitUntilEntered()
        if cancel { preparation.cancel() }
        await gate.open()
        await #expect(throws: (any Error).self) { try await preparation.value }
        #expect(try Data(contentsOf: receiptURL) == receipt)
        #expect(await original.inspect(.qwen06B).isReady)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["qwen06B"])
    }

    @Test func successfulReplacementIsAtomicAndRemainsVerifiable() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let original = qwenTestStore(root: root)
        _ = try await original.prepare(.qwen06B, onProgress: { _ in })
        let current = qwenTestDefinitions[.qwen06B]!
        let next = QwenModelDefinition(
            id: current.id, name: current.name, repository: current.repository,
            revision: String(repeating: "b", count: 40), files: current.files
        )
        let store = QwenModelStore(
            rootDirectory: root, definitions: [.qwen06B: next],
            downloader: QwenModelTestDownloader.valid
        )
        let directory = try await store.prepare(.qwen06B, onProgress: { _ in })
        #expect(try await store.requireInstalledDirectory(.qwen06B) == directory)
        #expect(await original.inspect(.qwen06B).state == .invalid)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["qwen06B"])
    }

    @Test func removalIsLimitedToTheSelectedModelsOwnedFiles() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let small = try await store.prepare(.qwen06B, onProgress: { _ in })
        let large = try await store.prepare(.qwen17B, onProgress: { _ in })
        let sentinel = root.appendingPathComponent("unrelated.json")
        try Data("untouched".utf8).write(to: sentinel)
        try Data("derived tokenizer".utf8).write(
            to: small.appendingPathComponent("tokenizer.json")
        )
        try await store.remove(.qwen06B)
        #expect(!FileManager.default.fileExists(atPath: small.path))
        #expect(try await store.requireInstalledDirectory(.qwen17B) == large)
        #expect(try Data(contentsOf: sentinel) == Data("untouched".utf8))
        try await store.remove(.qwen06B)
        #expect(await store.inspect(.qwen06B).state == .missing)
    }

    @Test func removalRefusesForeignChildrenWithoutDeletingAnyFiles() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root)
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let foreign = installed.appendingPathComponent("unrelated-document.txt")
        try Data("keep".utf8).write(to: foreign)
        await #expect(throws: QwenModelStoreError.unsafePath) {
            try await store.remove(.qwen06B)
        }
        #expect(try Data(contentsOf: foreign) == Data("keep".utf8))
        #expect(FileManager.default.fileExists(
            atPath: installed.appendingPathComponent("model.safetensors").path
        ))
    }

    @Test(arguments: ["root", "ancestor", "model", "asset", "receipt", "tokenizer"])
    func symlinksNeverAllowReadingWritingOrDeletingOutsideTheRoot(target: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let outside = files.directory.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let sentinel = outside.appendingPathComponent("keep.txt")
        try Data("private sentinel".utf8).write(to: sentinel)
        var root = files.directory.appendingPathComponent("models")
        switch target {
        case "root":
            try FileManager.default.createSymbolicLink(at: root, withDestinationURL: outside)
        case "ancestor":
            let link = files.directory.appendingPathComponent("linked")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            root = link.appendingPathComponent("models")
        case "model":
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("qwen06B"), withDestinationURL: outside
            )
        default:
            let installed = try await qwenTestStore(root: root).prepare(
                .qwen06B, onProgress: { _ in }
            )
            let name = switch target {
            case "asset": "config.json"
            case "receipt": ".blurt-qwen-receipt.json"
            default: "tokenizer.json"
            }
            let link = installed.appendingPathComponent(name)
            if target != "tokenizer" { try FileManager.default.removeItem(at: link) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sentinel)
        }
        let store = qwenTestStore(root: root, downloader: .unexpected)
        #expect(await store.inspect(.qwen06B).state == .invalid)
        await #expect(throws: (any Error).self) {
            try await store.requireInstalledDirectory(.qwen06B)
        }
        await #expect(throws: (any Error).self) {
            try await store.prepareForLoading(.qwen06B)
        }
        await #expect(throws: (any Error).self) { try await store.remove(.qwen06B) }
        #expect(try Data(contentsOf: sentinel) == Data("private sentinel".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep.txt"])
    }

    @Test func aRealDiskObstructionFailsWithoutPermissionsOrNetwork() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("not-a-directory")
        try Data("keep".utf8).write(to: root)
        let store = qwenTestStore(root: root, downloader: .unexpected)
        #expect(await store.inspect(.qwen06B).state == .invalid)
        await #expect(throws: (any Error).self) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(try Data(contentsOf: root) == Data("keep".utf8))
    }

    @Test func closedDestinationWriteFailsAndCleansRealStagingFiles() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let root = files.directory.appendingPathComponent("models")
        let store = qwenTestStore(root: root, downloader: QwenModelTestDownloader {
            _, _, destination, _ in
            try destination.finish()
            try destination.write(Data("cannot write".utf8))
        })
        await #expect(throws: QwenModelStoreError.storageFailure) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func nonFileRootsAndUntrustedErrorsAreSanitized() async throws {
        let remote = QwenModelStore(rootDirectory: try #require(URL(string: "https://example.com")))
        #expect(await remote.inspect(.qwen06B).state == .invalid)
        await #expect(throws: QwenModelStoreError.invalidRoot) {
            try await remote.prepare(.qwen06B, onProgress: { _ in })
        }
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = qwenTestStore(
            root: files.directory.appendingPathComponent("models"),
            downloader: QwenModelTestDownloader { _, _, _, _ in
                throw NSError(
                    domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "https://cas-bridge.xethub.hf.co/file?token=do-not-show"
                    ]
                )
            }
        )
        do {
            _ = try await store.prepare(.qwen06B, onProgress: { _ in })
            Issue.record("A failed download was accepted.")
        } catch {
            #expect(error is any LocalizedError)
            #expect(!error.localizedDescription.contains("token"))
            #expect(!error.localizedDescription.contains("https://"))
        }
    }
}

let qwenTestBytes = [
    "config.json": Data("cfg".utf8),
    "model.safetensors": Data("123456789".utf8)
]

let qwenTestDefinitions = Dictionary(uniqueKeysWithValues: QwenModelID.allCases.map { model in
    let catalog = model.definition
    return (model, QwenModelDefinition(
        id: model, name: catalog.name, repository: catalog.repository, revision: catalog.revision,
        files: ["config.json", "model.safetensors"].map { name in
            let data = qwenTestBytes[name]!
            return QwenModelFile(
                name: name, byteCount: Int64(data.count),
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            )
        }
    ))
})

func qwenTestStore(
    root: URL, downloader: QwenModelTestDownloader = .valid
) -> QwenModelStore {
    QwenModelStore(
        rootDirectory: root, definitions: qwenTestDefinitions, downloader: downloader
    )
}

struct QwenModelTestDownloader: QwenModelDownloading {
    typealias Action = @Sendable (
        QwenModelFile, URL, QwenModelDownloadFile, @escaping @Sendable (Int64) -> Void
    ) async throws -> Void

    let action: Action

    init(_ action: @escaping Action) { self.action = action }

    func download(
        _ file: QwenModelFile, from url: URL, into destination: QwenModelDownloadFile,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try await action(file, url, destination, onProgress)
    }

    static let valid = Self { file, url, destination, report in
        #expect(url.scheme == "https")
        #expect(url.host == "huggingface.co")
        #expect(url.path.contains("/resolve/"))
        #expect(url.query == nil)
        try destination.write(qwenTestBytes[file.name]!)
        report(file.byteCount)
    }

    static let unexpected = Self { _, _, _, _ in
        Issue.record("No download was authorized by this operation.")
        throw QwenModelStoreError.downloadFailed
    }
}

actor QwenModelTestCounter {
    var value = 0
    @discardableResult func increment() -> Int {
        value += 1
        return value
    }
}

actor QwenModelTestGate {
    private var entered = false
    private var opened = false
    private var entering: [CheckedContinuation<Void, Never>] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pause() async {
        entered = true
        entering.forEach { $0.resume() }
        entering.removeAll()
        if !opened {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    func waitUntilEntered() async {
        if !entered {
            await withCheckedContinuation { entering.append($0) }
        }
    }

    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting.removeAll()
    }
}

actor QwenModelTestCallback {
    private var callback: (@Sendable (Int64) -> Void)?
    func save(_ callback: @escaping @Sendable (Int64) -> Void) { self.callback = callback }
    func report(_ count: Int64) { callback?(count) }
}

@MainActor final class QwenModelTestProgress {
    var values: [Double?] = []
}
