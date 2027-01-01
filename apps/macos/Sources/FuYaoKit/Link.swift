import Foundation
import Synchronization

/// 与模型的连接。收到一块就交一块，不攒、不逐字节。全应用只有这里会联网。
enum Link {
    static let session = transport(loopback: false)
    private static let localSession = transport(loopback: true)

    private static func transport(loopback: Bool) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 90
        c.timeoutIntervalForResource = 900
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        if loopback { c.connectionProxyDictionary = [:] }
        c.urlCache = nil
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: Guard(), delegateQueue: nil)
    }

    // A server still loading local weights can fail before HTTP headers.
    // Never replay a started stream, tool call or a billed cloud request.
    static func retryStartup(_ error: Error, local: Bool, started: Bool, retries: Int) -> Bool {
        guard local, !started, retries == 0, let code = (error as? URLError)?.code else { return false }
        return [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(code)
    }

    enum Piece: Sendable { case status(Int), data(Data) }

    /// 明文 http 只许连本机：局域网里的明文等于把屏幕内容念给所有人听。
    static func check(_ url: URL) throws {
        guard let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil,
              !host.contains("%"), !url.absoluteString.contains("\\") else { throw Brain.Refusal(text: L("服务地址无效，不能包含账号、密码或片段。", "Remove credentials or fragments from the service URL.")) }
        let local = ModelProfile.isLocal(host)
        guard url.scheme == "https" || (url.scheme == "http" && local) else {
            throw Brain.Refusal(text: L("只连接 HTTPS 地址。本机的模型服务可以用 HTTP。", "Use HTTPS. HTTP is available for services on this Mac."))
        }
    }

    static func limited(_ request: URLRequest, maximum: Int = 1_048_576) async throws -> (Data, Int) {
        guard let url = request.url else { throw URLError(.badURL) }
        try check(url)
        var bytes = Data(), status = 0
        for try await piece in stream(request, maximum: maximum) {
            try Task.checkCancellation()
            switch piece {
            case .status(let code): status = code
            case .data(let data): bytes.append(data)
            }
        }
        try Task.checkCancellation()
        return (bytes, status)
    }

    static func stream(_ r: URLRequest, maximum: Int = 16_000_000) -> AsyncThrowingStream<Piece, Error> {
        AsyncThrowingStream { c in
            guard let url = r.url, let host = url.host(), (try? check(url)) != nil else {
                c.finish(throwing: URLError(.badURL))
                return
            }
            let channel = ModelProfile.isLocal(host) ? localSession : session
            let t = channel.dataTask(with: r)
            t.delegate = Pipe(c, maximum: maximum)
            c.onTermination = { _ in t.cancel() }
            t.resume()
        }
    }

    static func say(_ e: Error, _ p: ModelProfile) -> String {
        switch (e as? URLError)?.code {
        case .cannotConnectToHost where p.local: L("本机的 \(p.name) 没有在运行。请先启动它。", "Start \(p.name) on this Mac, then try again.")
        case .notConnectedToInternet: L("没有连上网络。本机指令仍可用。", "You’re offline. Local commands still work.")
        case .timedOut: L("\(p.name) 太久没有回应。", "\(p.name) timed out.")
        case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .secureConnectionFailed: L("连不上 \(p.host)。", "Can’t connect to \(p.host).")
        default: (e as? Brain.Refusal)?.text ?? L("和 \(p.name) 的连接中断了。", "Lost the connection to \(p.name).")
        }
    }

    /// 不跟随跳转：密钥和内容只交给用户选定的那个地址。
    private final class Guard: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }

    private final class Pipe: NSObject, URLSessionDataDelegate {
        private let received = Mutex(0)
        let out: AsyncThrowingStream<Piece, Error>.Continuation
        let maximum: Int
        init(_ c: AsyncThrowingStream<Piece, Error>.Continuation, maximum: Int) { out = c; self.maximum = maximum }

        func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive r: URLResponse) async -> URLSession.ResponseDisposition {
            out.yield(.status((r as? HTTPURLResponse)?.statusCode ?? 0))
            return .allow
        }

        func urlSession(_: URLSession, dataTask task: URLSessionDataTask, didReceive d: Data) {
            let fits = received.withLock { used in
                guard maximum >= used, d.count <= maximum - used else { return false }
                used += d.count
                return true
            }
            guard fits else {
                out.finish(throwing: Brain.Refusal(text: L("回复内容过大，已断开连接。", "Response size limit exceeded. Disconnected.")))
                task.cancel()
                return
            }
            out.yield(.data(d))
        }
        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError e: Error?) { out.finish(throwing: e) }
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }
}
