import Foundation

extension ModelStore {
    /// Generated request bodies and incremental decoding are shared. The
    /// bundled model has a private channel with no network fallback or key.
    func response(_ p: ModelProfile, request: [String: Any], body: Data, refresh: Bool,
                  beforeDispatch: (Int) throws -> Void) async throws -> LocalRunner.Stream {
        try p.validate()
        if p.onDevice {
            guard let runner else { throw LocalIssue.runner }
            return runner.stream(body)
        }
        guard let address = request["url"] as? String, let url = URL(string: address),
              let base = URL(string: p.baseUrl), url.host() == base.host(), url.port == base.port,
              url.scheme == base.scheme else {
            throw Brain.Refusal(text: L("模型服务地址不匹配。", "The model endpoint doesn’t match the selected service."))
        }
        try Link.check(url)
        var q = URLRequest(url: url)
        q.httpMethod = "POST"
        q.httpBody = body
        let owner = session
        let key = try await credential(p, force: refresh)
        try Task.checkCancellation()
        guard session == owner, active?.id == p.id else { throw CancellationError() }
        for h in request["headers"] as? [[String]] ?? [] where h.count == 2 {
            if h[1].contains("{key}") {
                if !key.isEmpty { q.setValue(h[1].replacingOccurrences(of: "{key}", with: key), forHTTPHeaderField: h[0]) }
            } else { q.setValue(h[1], forHTTPHeaderField: h[0]) }
        }
        if !p.local { try beforeDispatch(body.count) }
        return Link.stream(q)
    }
}
