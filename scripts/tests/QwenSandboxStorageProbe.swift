import CryptoKit
import Darwin
import Foundation

@main
enum QwenSandboxStorageProbe {
    static func main() async {
        var temporary: URL?
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            guard support.path.contains("/Containers/sea5star.Blurt.StorageTests/Data/") else {
                throw StorageProbeFailure("The storage regression must run in its own App Sandbox.")
            }
            let base = support.appendingPathComponent("BlurtStorageTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
            temporary = base
            let payload = Data("sandbox storage fixture".utf8)
            let catalog = QwenModelID.qwen06B.definition
            let definition = QwenModelDefinition(
                id: .qwen06B, name: catalog.name, repository: catalog.repository,
                revision: catalog.revision, files: [
                    QwenModelFile(
                        name: "model.safetensors", byteCount: Int64(payload.count),
                        sha256: SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                    )
                ]
            )
            let store = QwenModelStore(
                rootDirectory: base.appendingPathComponent("Models"),
                definitions: [.qwen06B: definition],
                downloader: FixtureDownload(payload: payload)
            )
            let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
            guard try await store.requireInstalledDirectory(.qwen06B) == installed,
                  await store.inspect(.qwen06B).isReady else {
                throw StorageProbeFailure("The sandbox installation did not become verifiable.")
            }
            try await store.remove(.qwen06B)
            guard await store.inspect(.qwen06B).state == .missing else {
                throw StorageProbeFailure("The sandbox installation was not removed.")
            }
            try FileManager.default.removeItem(at: base)
            temporary = nil
            print("PASS: App Sandbox create, stage, hash, publish, inspect, load validation and removal.")
        } catch {
            if let temporary {
                do {
                    try FileManager.default.removeItem(at: temporary)
                } catch {
                    print("FAIL: test-directory cleanup: \(error.localizedDescription)")
                }
            }
            print("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }
}

private struct FixtureDownload: QwenModelDownloading {
    let payload: Data
    func download(
        _ file: QwenModelFile, from url: URL, into destination: QwenModelDownloadFile,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try destination.write(payload)
        onProgress(Int64(payload.count))
    }
}

private struct StorageProbeFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
