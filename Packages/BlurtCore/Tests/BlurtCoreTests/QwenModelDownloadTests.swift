import Foundation
import Testing
@testable import BlurtCore

@Suite("Qwen public download transport", .serialized, .timeLimit(.minutes(1)))
struct QwenModelDownloadTests {
    @Test func ephemeralConfigurationDisablesPersistentAndAmbientIdentity() {
        let configuration = QwenModelHTTPDownloader.configuration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpAdditionalHeaders?.isEmpty != false)
        #expect(!configuration.waitsForConnectivity)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test(arguments: [
        "https://huggingface.co/model/resolve/revision/config.json",
        "https://cdn-lfs.huggingface.co/file",
        "https://cdn-lfs-us-1.hf.co/file?signature=private",
        "https://cas-bridge.xethub.hf.co/file?signature=private",
        "https://us.aws.cdn.hf.co/file?signature=private"
    ])
    func publicHTTPSRedirectHostsAreAllowedWithoutCredentialHeaders(address: String) throws {
        let request = try QwenModelHTTPDownloader.publicRequest(for: #require(URL(string: address)))
        #expect(request.url?.absoluteString == address)
        #expect(request.httpMethod == "GET")
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
    }

    @Test(arguments: [
        "http://huggingface.co/file",
        "file:///private/file",
        "https://huggingface.co.attacker.example/file",
        "https://attackerhf.co/file",
        "https://hf.space/file",
        "https://example.com/file",
        "https://user:password@huggingface.co/file",
        "https://huggingface.co:8443/file"
    ])
    func unsafeRedirectsAreRejected(address: String) throws {
        #expect(throws: QwenModelStoreError.untrustedDownloadURL) {
            try QwenModelHTTPDownloader.publicRequest(for: #require(URL(string: address)))
        }
    }

    @Test func realSessionStreamsTinyResponsesThroughTheVerifiedStore() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        defer { QwenModelURLProtocol.state.reset() }
        QwenModelURLProtocol.state.configure { request in
            request.respond(bytes: qwenTestBytes[request.request.url!.lastPathComponent]!)
        }
        let store = httpStore(root: files.directory.appendingPathComponent("models"))
        let directory = try await store.prepare(.qwen06B, onProgress: { _ in })
        #expect(try await store.requireInstalledDirectory(.qwen06B) == directory)
        #expect(await store.inspect(.qwen06B).isReady)
    }

    @Test @MainActor func taskCancellationStopsTheActualURLSessionRequest() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        defer { QwenModelURLProtocol.state.reset() }
        let started = AsyncStream<Void>.makeStream()
        let stopped = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            stopped.continuation.finish()
        }
        QwenModelURLProtocol.state.configure(
            onStop: { stopped.continuation.yield() }
        ) { _ in
            started.continuation.yield()
        }
        let root = files.directory.appendingPathComponent("models")
        let store = httpStore(root: root)
        let progress = QwenModelTestProgress()
        let preparation = Task {
            try await store.prepare(.qwen06B) { progress.values.append($0) }
        }
        var starts = started.stream.makeAsyncIterator()
        _ = await starts.next()
        preparation.cancel()
        await #expect(throws: CancellationError.self) { try await preparation.value }
        var stops = stopped.stream.makeAsyncIterator()
        #expect(await stops.next() != nil)
        #expect(!progress.values.contains(1))
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test(arguments: [206, 401, 403, 404, 500])
    func HTTPFailuresAreExplicitAndNeverPublish(status: Int) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        defer { QwenModelURLProtocol.state.reset() }
        QwenModelURLProtocol.state.configure { request in
            request.respond(bytes: Data("cfg".utf8), status: status)
        }
        let root = files.directory.appendingPathComponent("models")
        let store = httpStore(root: root)
        await #expect(throws: QwenModelStoreError.httpStatus(status)) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test(arguments: ["short", "long", "checksum"])
    func sessionBytesMustStillMatchThePinnedFile(kind: String) async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        defer { QwenModelURLProtocol.state.reset() }
        QwenModelURLProtocol.state.configure { request in
            let bytes = switch kind {
            case "short": Data("cf".utf8)
            case "long": Data("cfg-extra".utf8)
            default: Data("bad".utf8)
            }
            request.respond(bytes: bytes, includeLength: false)
        }
        let root = files.directory.appendingPathComponent("models")
        let store = httpStore(root: root)
        let expected: QwenModelStoreError = kind == "checksum"
            ? .checksumMismatch("config.json") : .sizeMismatch("config.json")
        await #expect(throws: expected) {
            try await store.prepare(.qwen06B, onProgress: { _ in })
        }
        #expect(await store.inspect(.qwen06B).state == .missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    private func httpStore(root: URL) -> QwenModelStore {
        QwenModelStore(
            rootDirectory: root, definitions: qwenTestDefinitions,
            downloader: QwenModelHTTPDownloader(configurationFactory: {
                let configuration = QwenModelHTTPDownloader.configuration()
                configuration.protocolClasses = [QwenModelURLProtocol.self]
                return configuration
            })
        )
    }
}

private final class QwenModelURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = QwenModelURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() { Self.state.start(self) }
    override func stopLoading() { Self.state.stop() }

    func respond(bytes: Data, status: Int = 200, includeLength: Bool = true) {
        let headers = includeLength ? ["Content-Length": String(bytes.count)] : [:]
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes.prefix(1))
        client?.urlProtocol(self, didLoad: bytes.dropFirst())
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class QwenModelURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var onStart: (@Sendable (QwenModelURLProtocol) -> Void)?
    private var onStop: (@Sendable () -> Void)?

    func configure(
        onStop: @escaping @Sendable () -> Void = {},
        onStart: @escaping @Sendable (QwenModelURLProtocol) -> Void
    ) {
        lock.withLock {
            self.onStart = onStart
            self.onStop = onStop
        }
    }

    func start(_ request: QwenModelURLProtocol) {
        if let action = lock.withLock({ onStart }) {
            action(request)
        } else {
            request.client?.urlProtocol(request, didFailWithError: URLError(.unsupportedURL))
        }
    }

    func stop() { lock.withLock { onStop }?() }

    func reset() {
        lock.withLock {
            onStart = nil
            onStop = nil
        }
    }
}
