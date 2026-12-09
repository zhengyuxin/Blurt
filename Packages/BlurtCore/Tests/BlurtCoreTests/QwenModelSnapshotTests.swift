import Foundation
import Testing
@testable import BlurtCore

@Suite("Qwen verified public snapshot")
struct QwenModelSnapshotTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLURT_QWEN_VALIDATION_SNAPSHOT"] != nil))
    func realSnapshotPassesTheProductionCatalogAndLoadingBoundary() async throws {
        let sourcePath = try #require(ProcessInfo.processInfo.environment["BLURT_QWEN_VALIDATION_SNAPSHOT"])
        let destinationPath = try #require(ProcessInfo.processInfo.environment["BLURT_QWEN_VALIDATION_STORE"])
        let source = URL(fileURLWithPath: sourcePath, isDirectory: true)
        let root = URL(fileURLWithPath: destinationPath, isDirectory: true)
        let store = QwenModelStore(
            rootDirectory: root, definitions: [.qwen06B: QwenModelID.qwen06B.definition],
            downloader: QwenModelTestDownloader { file, _, destination, report in
                guard let input = InputStream(url: source.appendingPathComponent(file.name)) else {
                    throw CocoaError(.fileReadUnknown)
                }
                input.open()
                defer { input.close() }
                var bytes = [UInt8](repeating: 0, count: 1_048_576)
                var written: Int64 = 0
                while true {
                    try Task.checkCancellation()
                    let count = input.read(&bytes, maxLength: bytes.count)
                    guard count >= 0 else { throw input.streamError ?? CocoaError(.fileReadUnknown) }
                    if count == 0 { break }
                    try destination.write(Data(bytes.prefix(count)))
                    written += Int64(count)
                    report(written)
                }
            }
        )
        let installed = try await store.prepare(.qwen06B, onProgress: { _ in })
        let tokenizer = installed.appendingPathComponent("tokenizer.json")
        try Data("{broken-derived-cache".utf8).write(to: tokenizer)

        let verified = try await store.prepareForLoading(.qwen06B)

        #expect(verified == installed)
        #expect(!FileManager.default.fileExists(atPath: tokenizer.path))
        #expect(try await store.requireInstalledDirectory(.qwen06B) == installed)
        #expect(await store.inspect(.qwen06B).isReady)
    }
}
