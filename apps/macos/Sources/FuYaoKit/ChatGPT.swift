import CryptoKit
import Foundation
import Network
import Security
import Synchronization

/// 用 ChatGPT 账号登录，花的是用户自己订阅里的额度。
/// 走 OpenAI 给开源应用开的正式入口：登录在系统浏览器里完成，扶摇见不到密码，也不碰 ChatGPT 应用里的任何凭据。
actor ChatGPT {
    static let shared = ChatGPT()
    static let id = "chatgpt"

    private static let issuer = "https://auth.openai.com"
    private static let authorize = "https://auth.openai.com/api/accounts/authorize"
    private static let token = "https://auth.openai.com/api/accounts/oauth/token"
    private static let discovery = "https://auth.openai.com/.well-known/openid-configuration"
    static let resource = "https://api.openai.com/v1"
    static let scope = "chatgpt.tokens.use.direct"
    private static let fresh = "dynamic_agent_client"

    /// 整份放在钥匙串里。
    struct Session: Codable, Sendable {
        var client: String
        var access: String
        var refresh: String
        var idToken: String
        var email: String
        var until: Date
        var subject: String? = nil
        var scopes: [String]? = nil
        var enabled: Bool { scopes?.contains(ChatGPT.scope) ?? true } // Older versions stored only accounts with a direct-use grant.
    }

    private var refreshing: Task<Session, Error>?
    private var door: Door?
    private var signing = 0

    // MARK: 登录、退出

    nonisolated static var account: String? { read()?.email }

    nonisolated static var enabled: Bool { read()?.enabled ?? false }

    static func authorization(client: String?, host: String, hint: String?, state: String, nonce: String,
                              verifier: String, back: String, requestConsent: Bool) -> URL? {
        var u = URLComponents(string: Self.authorize)!
        u.queryItems = [
            .init(name: "client_id", value: client ?? fresh),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: back),
            .init(name: "ext_agent_host_id", value: host),
            .init(name: "scope", value: "openid profile email offline_access resource.invoke \(scope)"),
            .init(name: "resource", value: resource),
            .init(name: "state", value: state), .init(name: "nonce", value: nonce),
            .init(name: "code_challenge", value: b64(Data(SHA256.hash(data: Data(verifier.utf8))))),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        if client == nil { u.queryItems!.append(.init(name: "agent_name_hint", value: "FuYao")) }
        else if let hint { u.queryItems!.append(.init(name: "id_token_hint", value: hint)) }
        if requestConsent { u.queryItems!.append(.init(name: "prompt", value: "consent")) }
        return u.url
    }

    /// Never borrow a session from a different app. The callback listener starts
    /// before launching the browser and accepts exactly one matching response.
    func signIn(registration: String? = nil, new: Bool = false, consent: Bool = false,
                open: @Sendable (URL) async -> Void) async throws -> String {
        guard !signingOut else { throw Brain.Refusal(text: L("正在退出，请稍后再试。", "Sign-out is still in progress.")) }
        door?.close()
        signing += 1
        let mine = signing
        let previous = Self.read()
        let known = new ? nil : registration ?? previous?.client ?? Self.client
        if let previous, previous.client != known {
            throw Brain.Refusal(text: L("请先退出当前账号。", "Sign out of the current account first."))
        }
        let (state, nonce, verifier) = (Self.random(), Self.random(), Self.random())
        guard let host = Self.host else { throw Self.noKeychain }
        let door = try await Door(port: 0, state: state)
        defer { door.close(); if mine == signing { self.door = nil } }
        try check(mine)
        self.door = door
        let back = "http://127.0.0.1:\(door.port)/auth/callback"
        guard door.port != 0, let url = Self.authorization(client: known, host: host, hint: previous?.idToken, state: state,
                                                          nonce: nonce, verifier: verifier, back: back, requestConsent: consent) else {
            throw Brain.Refusal(text: L("无法开始登录。", "Could not start sign-in."))
        }
        await open(url)
        let got = try await door.wait(state: state, seconds: 300)
        try check(mine)
        if let e = got["error"] {
            throw Brain.Refusal(text: e == "access_denied" ? L("已取消授权。", "Authorization was declined.") : L("OpenAI 没有批准这次登录。", "OpenAI declined the sign-in."))
        }
        guard let code = got["code"], !code.isEmpty, let client = Self.settle(known: known, given: got["client_id"]) else {
            throw Brain.Refusal(text: L("登录没有完成，请重试。", "Sign-in did not complete. Please try again."))
        }
        // Persist the issued registration before exchange, even if the code expires.
        guard Vault.write("chatgpt.client", client) else { throw Self.noKeychain }
        let r: Tokens = try await Self.post(Self.token, ["grant_type": "authorization_code", "client_id": client, "code": code,
                                                        "code_verifier": verifier, "redirect_uri": back, "resource": Self.resource])
        try check(mine)
        guard let idToken = r.id_token, !r.access_token.isEmpty else {
            throw Brain.Refusal(text: L("登录没有完成，请重试。", "Sign-in did not complete. Please try again."))
        }
        let claims = try Self.verify(idToken, keys: try await Self.keys(), client: client, nonce: nonce, now: .now)
        try check(mine)
        var accounts = Self.registrations
        let prior = accounts.first(where: { $0.id == client && !$0.subject.isEmpty })?.subject ?? previous?.subject
        guard prior == nil || prior == claims.sub else {
            throw Brain.Refusal(text: L("登录的账号与原注册账号不符。", "The identity does not match this registration."))
        }
        let email = claims.email ?? L("已登录", "Signed in")
        let s = Session(client: client, access: r.access_token, refresh: r.refresh_token ?? "", idToken: idToken, email: email,
                        until: .now + (r.expires_in ?? 3600), subject: claims.sub, scopes: (r.scope ?? "").split(separator: " ").map(String.init))
        accounts.removeAll { $0.id == client }
        accounts.insert(.init(id: client, email: email, subject: claims.sub), at: 0)
        guard let data = try? JSONEncoder().encode(accounts),
              Vault.write("chatgpt.registrations", String(decoding: data, as: UTF8.self)), Self.write(s) else { throw Self.noKeychain }
        return s.email
    }

    private func check(_ n: Int) throws {
        guard n == signing, !Task.isCancelled else { throw CancellationError() }
    }

    static var noKeychain: Brain.Refusal { Brain.Refusal(text: L("无法将账号存入钥匙串。", "Could not save this account in Keychain.")) }

    func cancel() { signing += 1; door?.close() }
    private var signingOut = false

    /// Return whether the remote session has also been revoked.
    func signOut() async -> Bool {
        guard !signingOut else { return false }
        signingOut = true
        defer { signingOut = false }
        cancel()
        refreshing?.cancel()
        refreshing = nil
        guard let s = Self.read() else { return true }
        let revoked = s.refresh.isEmpty ? false : await Self.revoke(s)
        guard Vault.write(Self.id, "") else { return false }
        return revoked
    }

    private static func revoke(_ s: Session) async -> Bool {
        struct Doc: Decodable { let issuer: String; let revocation_endpoint: String? }
        var request = URLRequest(url: URL(string: discovery)!)
        request.timeoutInterval = 8
        for attempt in 0...1 {
            do {
                let (data, status) = try await Link.limited(request)
                guard status == 200, let doc = try? JSONDecoder().decode(Doc.self, from: data), doc.issuer == issuer,
                      let address = doc.revocation_endpoint, Self.theirs(address) else { return false }
                let _: Nothing = try await Self.post(address, ["token": s.refresh, "token_type_hint": "refresh_token", "client_id": s.client])
                return true
            } catch {
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(550)) }
            }
        }
        return false
    }

    struct Registration: Codable, Sendable, Identifiable {
        var id: String
        var email: String
        var subject: String
    }
    nonisolated static var registrations: [Registration] {
        if let saved = Vault.read("chatgpt.registrations", legacy: false).flatMap({ try? JSONDecoder().decode([Registration].self, from: Data($0.utf8)) }) { return saved }
        // 旧版本存的那份不去翻，登录信息里本来就有同样的内容。
        return read().map { [.init(id: $0.client, email: $0.email, subject: $0.subject ?? "")] } ?? []
    }

    // MARK: 取用

    /// 一把当下能用的令牌。快过期就先换新；同时来几个请求，只换一次。
    func access(force: Bool = false) async throws -> String {
        guard !signingOut, let s = Self.read() else { throw Brain.Refusal(text: L("请先登录 ChatGPT。", "Sign in to ChatGPT first.")) }
        guard s.enabled else { throw Brain.Refusal(text: L("请授权扶摇使用 ChatGPT 订阅额度。", "Allow FuYao to use your ChatGPT plan.")) }
        if !force, s.until.timeIntervalSinceNow > 120 { return s.access }
        if let t = refreshing { return try await t.value.access }
        guard !s.refresh.isEmpty else { throw Brain.Refusal(text: L("请重新登录 ChatGPT。", "Sign in to ChatGPT again.")) }
        let t = Task { try await self.renew(s) }
        refreshing = t
        defer { refreshing = nil }
        return try await t.value.access
    }

    private func renew(_ s: Session) async throws -> Session {
        do {
            let r: Tokens = try await Self.post(Self.token, ["grant_type": "refresh_token", "client_id": s.client, "refresh_token": s.refresh, "resource": Self.resource])
            var n = s
            (n.access, n.refresh, n.until) = (r.access_token, r.refresh_token ?? s.refresh, .now + (r.expires_in ?? 3600))
            if let i = r.id_token { n.idToken = i }
            if let scope = r.scope { n.scopes = scope.split(separator: " ").map(String.init) }
            guard !Task.isCancelled, !signingOut, Self.read()?.refresh == s.refresh else { throw CancellationError() }
            guard Self.write(n) else { throw Self.noKeychain }
            guard n.enabled else { throw Brain.Refusal(text: L("ChatGPT 订阅授权已关闭。", "ChatGPT plan access is disabled.")) }
            return n
        } catch let e as Rejected where ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(e.code) {
            if Self.read()?.refresh == s.refresh { Vault.write(Self.id, "") }
            throw Brain.Refusal(text: L("登录已过期，请重新登录 ChatGPT。", "Your session expired. Sign in to ChatGPT again."))
        }
    }

    // MARK: 零件

    struct Tokens: Decodable { let access_token: String; let refresh_token: String?; let id_token: String?; let expires_in: Double?; let scope: String? }
    private struct Nothing: Decodable {}
    private struct Rejected: LocalizedError { let code: String; var errorDescription: String? { L("OpenAI 未能完成登录（\(code)）。", "OpenAI sign-in failed (\(code)).") } }

    static func read() -> Session? { Vault.read(id).flatMap { try? JSONDecoder().decode(Session.self, from: Data($0.utf8)) } }
    private static func write(_ s: Session) -> Bool { (try? JSONEncoder().encode(s)).map { Vault.write(id, String(decoding: $0, as: UTF8.self)) } ?? false }

    /// 第一次登录时发下来的应用身份，之后一直用它。不是秘密。
    private static var client: String? {
        get { Vault.read("chatgpt.client", legacy: false) ?? read()?.client }
        set { Vault.write("chatgpt.client", newValue ?? "") }
    }

    /// 一串随机编号，只用来把这台机器上的安装和别的区分开。
    private static var host: String? {
        if let h = Vault.read("chatgpt.host", legacy: false) { return h }
        let h = "urn:uuid:" + UUID().uuidString.lowercased()
        return Vault.write("chatgpt.host", h) ? h : nil
    }

    /// 回来的身份要对得上：第一次必须给一个新的，以后不许变。
    static func settle(known: String?, given: String?) -> String? {
        if let given, given.isEmpty || given.utf8.count > 512 || !given.utf8.allSatisfy({ (33...126).contains($0) }) { return nil }
        guard let known else { return given == fresh ? nil : given }
        return given == nil || given == known ? known : nil
    }

    private static func theirs(_ address: String) -> Bool {
        guard let u = URL(string: address), u.scheme == "https", let h = u.host() else { return false }
        return h == "openai.com" || h.hasSuffix(".openai.com")
    }

    static func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    static func unb64(_ s: some StringProtocol) -> Data? {
        let t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }

    private static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess else { return b64(Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) })) }
        return b64(Data(b))
    }

    static func form(_ f: [String: String]) -> Data {
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
    }

    private static func post<T: Decodable>(_ address: String, _ f: [String: String]) async throws -> T {
        var r = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        r.httpBody = form(f)
        let d: Data, status: Int
        do { (d, status) = try await Link.limited(r) } catch { throw Brain.Refusal(text: L("连不上 OpenAI。", "Could not reach OpenAI.")) }
        guard (200..<300).contains(status) else {
            let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            throw Rejected(code: o?["error"] as? String ?? (o?["error"] as? [String: Any])?["code"] as? String ?? "\(status)")
        }
        if let n = Nothing() as? T { return n }
        guard let v = try? JSONDecoder().decode(T.self, from: d) else { throw Brain.Refusal(text: L("无法读取 OpenAI 登录信息。", "Unexpected sign-in response from OpenAI.")) }
        return v
    }

    // MARK: 核对身份

    struct Key: Decodable, Sendable { let kid: String?; let kty: String; let n: String?; let e: String? }
    struct Claims: Decodable, Sendable { let sub: String; let iss: String; let exp: Double; let nonce: String?; let email: String?; let aud: Audience; let azp: String? }
    enum Audience: Decodable, Sendable {
        case one(String), many([String])
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .one(s) } else { self = .many(try c.decode([String].self)) }
        }
        var all: [String] { switch self { case .one(let s): [s]; case .many(let a): a } }
    }

    private static func keys() async throws -> [Key] {
        struct Doc: Decodable { let issuer: String; let jwks_uri: String }
        struct Set: Decodable { let keys: [Key] }
        guard let (d, status) = try? await Link.limited(URLRequest(url: URL(string: discovery)!)), status == 200, let doc = try? JSONDecoder().decode(Doc.self, from: d), doc.issuer == issuer, theirs(doc.jwks_uri),
              let (k, keyStatus) = try? await Link.limited(URLRequest(url: URL(string: doc.jwks_uri)!)), keyStatus == 200, let set = try? JSONDecoder().decode(Set.self, from: k) else { throw Brain.Refusal(text: L("无法验证 OpenAI 登录信息。", "Could not verify the OpenAI sign-in response.")) }
        return set.keys
    }

    /// 签名、签发方、收件人、有效期、一次性编号，一项不对就不认。
    static func verify(_ jwt: String, keys: [Key], client: String, nonce: String, now: Date) throws -> Claims {
        struct Head: Decodable { let alg: String; let kid: String? }
        let bad = Brain.Refusal(text: L("登录凭证无效。", "The sign-in credentials could not be verified."))
        let p = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 3, let hd = unb64(p[0]), let head = try? JSONDecoder().decode(Head.self, from: hd), head.alg == "RS256",
              let sig = unb64(p[2]), let key = keys.first(where: { $0.kty == "RSA" && $0.kid == head.kid }), let n = key.n.flatMap({ unb64($0) }), let e = key.e.flatMap({ unb64($0) }) else { throw bad }
        let der = Self.der(0x30, Self.int(n) + Self.int(e))
        guard let pub = SecKeyCreateWithData(der as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(pub, .rsaSignatureMessagePKCS1v15SHA256, Data("\(p[0]).\(p[1])".utf8) as CFData, sig as CFData, nil),
              let body = unb64(p[1]), let c = try? JSONDecoder().decode(Claims.self, from: body) else { throw bad }
        guard c.iss == issuer, !c.sub.isEmpty, c.nonce == nonce, c.exp > now.timeIntervalSince1970,
              c.aud.all.contains(client), c.aud.all.count == 1 || c.azp == client,
              c.azp == nil || c.azp == client else { throw bad }
        return c
    }

    private static func der(_ tag: UInt8, _ body: Data) -> Data {
        var len = Data()
        if body.count < 128 { len = Data([UInt8(body.count)]) } else {
            var n = body.count, b: [UInt8] = []
            while n > 0 { b.insert(UInt8(n & 255), at: 0); n >>= 8 }
            len = Data([0x80 | UInt8(b.count)] + b)
        }
        return Data([tag]) + len + body
    }

    private static func int(_ d: Data) -> Data {
        let t = Data(d.drop { $0 == 0 })
        return der(2, (t.first ?? 0) & 0x80 != 0 ? Data([0]) + t : t)
    }
}

/// 只在登录时开一会儿的小门，只听本机，只收一次回信。
final class Door: Sendable {
    private typealias Values = [String: String]
    private struct Mailbox {
        var state: String
        var accepting = false
        var done = false
        var waiter: CheckedContinuation<Values, Error>?
        var early: Result<Values, Error>?
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.fuyao.door")
    private let inbox: Mutex<Mailbox>
    private static var gone: Brain.Refusal { Brain.Refusal(text: L("已取消登录。", "Sign-in cancelled.")) }

    init(port: UInt16, state: String = "") async throws {
        try Task.checkCancellation()
        inbox = Mutex(Mailbox(state: state))
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            c.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 10) { [weak c] in c?.cancel() }
            self.read(c, Data())
        }
        let l = listener, q = queue
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let started = Mutex(false)
            l.stateUpdateHandler = { [weak l] state in
                let ready: Bool
                switch state {
                case .ready: ready = true
                case .failed, .waiting, .cancelled: ready = false
                default: return
                }
                guard started.withLock({ done in
                    guard !done else { return false }
                    done = true
                    return true
                }) else { return }
                if ready { c.resume() }
                else {
                    l?.cancel()
                    c.resume(throwing: Brain.Refusal(text: L("无法开启登录端口，请重试。", "Could not open a local sign-in port. Try again.")))
                }
            }
            l.start(queue: q)
        }
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    func wait(state: String, seconds: Double) async throws -> [String: String] {
        let values = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Values, Error>) in
                let immediate: Result<Values, Error>? = inbox.withLock { box in
                    guard !state.isEmpty, box.state.isEmpty || box.state == state else { return .failure(Self.gone) }
                    if let early = box.early { box.early = nil; return early }
                    guard !box.done, box.waiter == nil else { return .failure(Self.gone) }
                    (box.state, box.waiter) = (state, c)
                    return nil
                }
                if let immediate { c.resume(with: immediate); return }
                queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                    self?.end(.failure(Brain.Refusal(text: L("登录超时，请重试。", "Sign-in timed out. Try again."))))
                }
            }
        } onCancel: { close() }
        try Task.checkCancellation()
        return values
    }

    func close() {
        end(.failure(Self.gone), discard: true)
        listener.cancel()
    }

    // Resume only after releasing the lock. Cancellation, timeout and a
    // response arriving before wait() can race, but only one consumes a code.
    private func end(_ result: Result<Values, Error>, discard: Bool = false) {
        let c = inbox.withLock { box -> CheckedContinuation<Values, Error>? in
            if discard { box.early = nil }
            guard !box.done else { return nil }
            box.done = true
            if box.waiter == nil && !discard { box.early = result }
            defer { box.waiter = nil }
            return box.waiter
        }
        c?.resume(with: result)
    }

    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, over, e in
            guard let self, let d, e == nil else { return c.cancel() }
            let all = got + d
            guard all.count <= 32_768 else { return c.cancel() }
            guard all.range(of: Data("\r\n\r\n".utf8)) != nil else { return over ? c.cancel() : self.read(c, all) }
            self.reply(c, String(decoding: all, as: UTF8.self))
        }
    }

    private func reply(_ c: NWConnection, _ head: String) {
        let w = head.prefix { $0 != "\r\n" }.split(separator: " ")
        var got: [String: String] = [:]
        if w.count == 3, w[0] == "GET", let u = URLComponents(string: String(w[1])), u.scheme == nil, u.host == nil, u.fragment == nil, u.path == "/auth/callback" {
            for q in u.queryItems ?? [] {
                guard got[q.name] == nil, let value = q.value else { got = [:]; break }
                got[q.name] = value
            }
        }
        let validResponse = (got["code"]?.isEmpty == false && got["error"] == nil)
            || (got["error"]?.isEmpty == false && got["code"] == nil)
        let mine = inbox.withLock { box -> Bool in
            guard validResponse, !box.state.isEmpty, got["state"] == box.state, !box.done, !box.accepting else { return false }
            box.accepting = true
            return true
        }
        let ok = mine && got["error"] == nil
        let title = ok ? L("已收到登录信息", "Sign-in response received") : mine ? L("未完成登录", "Sign-in cancelled") : L("此地址已失效", "This link is no longer valid")
        let detail = L("请返回扶摇查看结果。可以关闭此页面。", "Return to FuYao to check your connection. You can close this tab.")
        let page = "<!doctype html><meta charset=utf-8><title>FuYao</title><body style=\"font:17px -apple-system;display:grid;place-items:center;height:90vh;color:#1c1d22;background:#f6f8fd\"><div style=text-align:center><h2>\(title)</h2><p style=color:#5f6068>\(detail)</div>"
        let body = Data(page.utf8)
        let reply = Data("HTTP/1.1 \(mine ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n".utf8) + body
        c.send(content: reply, completion: .contentProcessed { [got] _ in
            c.cancel()
            if mine { self.end(.success(got)) }
        })
    }
}
