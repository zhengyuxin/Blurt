import Foundation

protocol QwenModelDownloading: Sendable {
    func download(
        _ file: QwenModelFile, from url: URL, into destination: QwenModelDownloadFile,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws
}

struct QwenModelHTTPDownloader: QwenModelDownloading {
    private let configurationFactory: @Sendable () -> URLSessionConfiguration

    init(configurationFactory: @escaping @Sendable () -> URLSessionConfiguration = Self.configuration) {
        self.configurationFactory = configurationFactory
    }

    func download(
        _ file: QwenModelFile, from url: URL, into destination: QwenModelDownloadFile,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let request = try Self.publicRequest(for: url)
        let transfer = QwenModelHTTPTransfer(
            file: file, destination: destination, onProgress: onProgress
        )
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await transfer.start(request, configuration: configurationFactory())
            try Task.checkCancellation()
        } onCancel: {
            transfer.cancel()
        }
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 3_600
        configuration.httpMaximumConnectionsPerHost = 1
        return configuration
    }

    static func publicRequest(for url: URL) throws -> URLRequest {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "huggingface.co" || host.hasSuffix(".huggingface.co")
                || host == "hf.co" || host.hasSuffix(".hf.co"),
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              url.fragment == nil else {
            throw QwenModelStoreError.untrustedDownloadURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        return request
    }
}

// URLSession delivers bounded chunks; none of the complete response is retained in Data.
private final class QwenModelHTTPTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let file: QwenModelFile
    private let destination: QwenModelDownloadFile
    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var failure: (any Error)?
    private var completed = false
    private var cancelled = false
    private var received: Int64 = 0
    private var reported: Int64 = 0

    init(
        file: QwenModelFile, destination: QwenModelDownloadFile,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) {
        self.file = file
        self.destination = destination
        self.onProgress = onProgress
    }

    func start(_ request: URLRequest, configuration: URLSessionConfiguration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            lock.withLock {
                guard !cancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                queue.qualityOfService = .utility
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                self.session = session
                let task = session.dataTask(with: request)
                self.task = task
                task.resume()
            }
        }
    }

    func cancel() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let allowed = lock.withLock {
            guard !completed, !cancelled else { return false }
            guard let response = response as? HTTPURLResponse else {
                failure = QwenModelStoreError.unexpectedResponse
                return false
            }
            guard response.statusCode == 200 else {
                failure = QwenModelStoreError.httpStatus(response.statusCode)
                return false
            }
            if response.expectedContentLength >= 0, response.expectedContentLength != file.byteCount {
                failure = QwenModelStoreError.sizeMismatch(file.name)
                return false
            }
            return true
        }
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let progress: Int64? = lock.withLock {
            guard !completed, !cancelled, failure == nil else { return nil }
            guard Int64(data.count) <= file.byteCount - received else {
                failure = QwenModelStoreError.sizeMismatch(file.name)
                dataTask.cancel()
                return nil
            }
            do {
                try destination.write(data)
            } catch {
                failure = QwenModelStoreError.storageFailure
                dataTask.cancel()
                return nil
            }
            received += Int64(data.count)
            guard received == file.byteCount || received - reported >= 1_048_576 else {
                return nil
            }
            reported = received
            return received
        }
        if let progress { onProgress(progress) }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        let result: (CheckedContinuation<Void, any Error>, (any Error)?)? = lock.withLock {
            guard !completed, let continuation else { return nil }
            completed = true
            self.continuation = nil
            let result: (any Error)?
            if cancelled {
                result = CancellationError()
            } else if let failure {
                result = failure
            } else if error != nil {
                result = QwenModelStoreError.downloadFailed
            } else if received != file.byteCount {
                result = QwenModelStoreError.sizeMismatch(file.name)
            } else {
                result = nil
            }
            self.task = nil
            self.session = nil
            return (continuation, result)
        }
        session.finishTasksAndInvalidate()
        if let (continuation, error) = result {
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        do {
            guard let url = request.url else { throw QwenModelStoreError.untrustedDownloadURL }
            let sanitized = try QwenModelHTTPDownloader.publicRequest(for: url)
            let active = lock.withLock { !cancelled && !completed && failure == nil }
            completionHandler(active ? sanitized : nil)
        } catch {
            lock.withLock { failure = QwenModelStoreError.untrustedDownloadURL }
            completionHandler(nil)
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
