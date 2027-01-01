import Foundation

/// Search only the user's reviewed keywords. A provider has no access to the
/// task, its files, the active app, or the credential for a model.
public struct SearchOptions: Codable, Equatable, Sendable {
    public enum Provider: String, Codable, CaseIterable, Sendable {
        case wikipedia, brave, searxng
        public var title: String {
            switch self {
            case .wikipedia: L("维基百科", "Wikipedia")
            case .brave: "Brave Search"
            case .searxng: "SearXNG"
            }
        }
    }
    public var provider = Provider.wikipedia
    public var searxng = "http://127.0.0.1:8080"
    public var summarize = true
    public init() {}

    static let account = "service.brave-search"
    public static func saveKey(_ key: String) -> Bool { Vault.write(account, key) }
    public static var hasKey: Bool { Vault.has(account) }

    func endpoint(query: String) throws -> URL {
        let raw: String
        switch provider {
        case .wikipedia:
            let lang = query.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) } ? "zh" : "en"
            raw = "https://\(lang).wikipedia.org/w/api.php"
        case .brave: raw = "https://api.search.brave.com/res/v1/web/search"
        case .searxng:
            var base = searxng.trimmingCharacters(in: .whitespacesAndNewlines)
            while base.hasSuffix("/") { base.removeLast() }
            raw = base.hasSuffix("/search") ? base : base + "/search"
        }
        try ModelProfile(id: "", name: "", dialect: .chat, baseUrl: raw, model: "", vision: false).validate()
        guard let url = URL(string: raw) else { throw URLError(.badURL) }
        return url
    }

    public func validate() throws {
        _ = try endpoint(query: "example")
    }
}

public struct WebResult: Identifiable, Equatable, Sendable {
    public let title: String
    public let excerpt: String
    public let url: URL
    public var id: URL { url }
    public var site: String { url.host() ?? "" }
    var prompt: [String: String] { ["title": title, "site": site, "excerpt": excerpt] }
}

public struct SearchDisclosure: Equatable, Sendable {
    public let query: String
    public let host: String
    public let provider: SearchOptions.Provider
    public let summarizer: String?
    public let onDevice: Bool
}

struct SearchClient: Sendable {
    let options: SearchOptions
    let query: String
    let endpoint: URL
    var beforeDispatch: (@MainActor @Sendable (Int) throws -> Void)?

    init(_ options: SearchOptions, query: String) throws {
        guard !query.isEmpty, query.count <= 400, query.utf8.count <= 2_048 else {
            throw Brain.Refusal(text: L("请输入 1 到 400 个字的查询词。", "Enter 1 to 400 characters to search."))
        }
        self.options = options
        self.query = query
        self.endpoint = try options.endpoint(query: query)
    }

    func request(key: String? = nil) throws -> URLRequest {
        let fields: [(String,String)]
        switch options.provider {
        case .wikipedia:
            fields = [("action","query"),("format","json"),("formatversion","2"),("generator","search"),
                ("gsrsearch", query),("gsrnamespace","0"),("gsrlimit","5"),("prop","extracts"),
                ("exintro","1"),("explaintext","1"),("exchars","550"),("exlimit","5")]
        case .brave:
            fields = [("q",query),("count","5"),("text_decorations","false"),("safesearch","moderate")]
        case .searxng:
            fields = [("q",query),("format","json"),("categories","general"),("safesearch","1")]
        }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        components.queryItems = fields.map { URLQueryItem(name:$0.0,value:$0.1) }
        // Many providers decode '+' as a space (e.g. C++ must survive intact).
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("FuYao/0.4.1 (https://github.com/luvio-arlan/FuYao)", forHTTPHeaderField: "User-Agent")
        if options.provider == .brave {
            guard let key, !key.isEmpty, !key.contains(where: { $0.isWhitespace || !$0.isASCII }) else {
                throw Brain.Refusal(text: L("请在「设置 → 联网搜索」中填写 Brave Search API 密钥。", "Add a Brave Search API key in Settings → Web Search."))
            }
            request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        }
        return request
    }

    func search(send: @Sendable (URLRequest) async throws -> (Data, Int) = {
        try await Link.limited($0, maximum: 1_500_000)
    }) async throws -> [WebResult] {
        try Task.checkCancellation()
        let key = options.provider == .brave ? Vault.read(SearchOptions.account) : nil
        let req = try request(key: key)
        if !ModelProfile.isLocal(endpoint.host() ?? "") {
            guard let beforeDispatch else { throw CancellationError() }
            try await beforeDispatch(query.utf8.count)
        }
        let (data, status) = try await send(req)
        switch status {
        case 200: return try parse(data)
        case 429: throw Brain.Refusal(text: L("搜索服务已达请求上限，请稍后再试。", "The search service is rate limited. Try again later."))
        case 401,403: throw Brain.Refusal(text: L("搜索服务拒绝了请求，请检查密钥或 JSON 搜索权限。", "The search service refused the request. Check the key or JSON search access."))
        default: throw Brain.Refusal(text: L("搜索服务暂时无法响应（\(status)）。", "Search service unavailable (\(status))."))
        }
    }

    /// Treat all fields as text. Never evaluate HTML, load remote assets, or
    /// derive clickable links from the model's response.
    func parse(_ data: Data) throws -> [WebResult] {
        let unavailable = Brain.Refusal(text: L("搜索服务返回的内容读不了。检查它是否开启了 JSON。", "Couldn’t read the results. Check that the service supports JSON."))
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String:Any], obj["error"] == nil else { throw unavailable }
        var collected: [WebResult] = []
        var seen = Set<String>()
        func add(title: Any?, excerpt: Any?, url: String) {
            guard collected.count < 5, let t = title as? String, let link = Self.link(url) else { return }
            let name = Self.clean(t, maximum: 160)
            guard !name.isEmpty, var key = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return }
            key.fragment = nil
            key.host = key.host?.lowercased()
            key.port = nil
            if key.path.isEmpty { key.path = "/" }
            guard let canonical = key.string, seen.insert(canonical).inserted else { return }
            let summary = Self.clean(excerpt as? String ?? "", maximum: 620)
            collected.append(WebResult(title: name, excerpt: summary, url: link))
        }
        if options.provider == .wikipedia {
            if obj["query"] == nil, obj["batchcomplete"] != nil { return [] }
            guard let q = obj["query"] as? [String:Any], let pages = q["pages"] as? [[String:Any]], let host = endpoint.host() else { throw unavailable }
            for page in pages.prefix(20).sorted(by: { ($0["index"] as? Int ?? 99) < ($1["index"] as? Int ?? 99) }) {
                guard let id = page["pageid"] as? Int, id > 0 else { continue }
                add(title: page["title"], excerpt: page["extract"], url: "https://\(host)/?curid=\(id)")
            }
        } else {
            let web = options.provider == .brave ? obj["web"] as? [String:Any] : obj
            if web == nil && obj["query"] != nil { return [] }
            guard let hits = web?["results"] as? [[String:Any]] else { throw unavailable }
            for hit in hits.prefix(24) {
                guard let url = hit["url"] as? String else { continue }
                add(title: hit["title"], excerpt: hit["description"] ?? hit["content"], url: url)
            }
        }
        return collected
    }

    static func link(_ text: String) -> URL? {
        guard text.utf8.count <= 2_048, !text.contains("\\"),
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: text), url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: true)?.lowercased(),
              host.utf8.count < 254, host.contains("."), !host.contains("%"), host.last?.isLetter == true,
              host.unicodeScalars.allSatisfy({ $0.isASCII }),
              ![".local", ".localhost", ".lan", ".internal", ".home.arpa"].contains(where: host.hasSuffix),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }

    static func nonprinting(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x09, 0x0a, 0x0d: false
        case 0...0x1f, 0x7f...0x9f, 0x061c, 0x200b, 0x200e...0x200f, 0x202a...0x202e, 0x2060...0x206f, 0xfeff: true
        default: false
        }
    }

    static func clean(_ raw: String, maximum: Int) -> String {
        let t = String(decoding: raw.utf8.prefix(4_800), as: UTF8.self).replacing(#/<[^>]{0,180}>/#, with: "")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        let plain = t.unicodeScalars.filter { !nonprinting($0) }
        return String(String(plain).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maximum))
    }
}
