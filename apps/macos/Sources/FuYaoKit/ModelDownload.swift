import Foundation
import Synchronization

/// The only asset downloaded by the bundled model option is the pinned GGUF.
/// Mirrors must use HTTPS and one of the Hugging Face data hosts. The digest
/// is checked separately, after the last byte and before an atomic rename.
final class ModelDownload: NSObject, URLSessionDownloadDelegate {
    // Bound UI handoffs independently of the network's chunk size. A
    // cancelled download must not later publish a file into a removed stage.
    private struct State {
        var last: Int64 = 0
        var cancelled = false
    }
    private let state = Mutex(State())
    private let destination: URL
    private let bytes: Int64
    private let events: AsyncThrowingStream<Int64, Error>.Continuation

    private init(destination: URL, bytes: Int64, events: AsyncThrowingStream<Int64, Error>.Continuation) {
        self.destination = destination
        self.bytes = bytes
        self.events = events
    }

    static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", url.port == nil || url.port == 443, url.user == nil, url.password == nil,
              let host = url.host()?.lowercased() else { return false }
        return host == "huggingface.co" || host == "hf.co" || host.hasSuffix(".hf.co")
    }

    static func receive(_ url: URL, at destination: URL, expecting bytes: Int64) throws -> AsyncThrowingStream<Int64, Error> {
        guard allowed(url), bytes > 0 else { throw LocalIssue.download }
        let (stream, events) = AsyncThrowingStream<Int64, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let loader = ModelDownload(destination: destination, bytes: bytes, events: events)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7200
        let session = URLSession(configuration: config, delegate: loader, delegateQueue: nil)
        events.onTermination = { [weak loader] reason in
            if case .cancelled = reason { loader?.state.withLock { $0.cancelled = true } }
            session.invalidateAndCancel()
        }
        session.downloadTask(with: url).resume()
        return stream
    }

    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, Self.allowed(url) else { return nil }
        return URLRequest(url: url)
    }

    func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard totalBytesWritten <= bytes, expected < 0 || expected == bytes else {
            task.cancel()
            events.finish(throwing: LocalIssue.weights)
            return
        }
        let report = state.withLock { state in
            guard !state.cancelled, totalBytesWritten == bytes || totalBytesWritten - state.last >= max(1, bytes / 500) else { return false }
            state.last = totalBytesWritten
            return true
        }
        if report { events.yield(totalBytesWritten) }
    }

    func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let response = task.response as? HTTPURLResponse, response.statusCode == 200,
              let url = response.url, Self.allowed(url) else {
            events.finish(throwing: LocalIssue.download)
            return
        }
        do {
            let actual = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard actual.flatMap(Int64.init(exactly:)) == bytes else { throw LocalIssue.weights }
            try state.withLock { state in
                guard !state.cancelled else { throw CancellationError() }
                try FileManager.default.moveItem(at: location, to: destination)
            }
            events.finish()
        } catch { events.finish(throwing: error) }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { events.finish(throwing: LocalIssue.download) }
    }
}
