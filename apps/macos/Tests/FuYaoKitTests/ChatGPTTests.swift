import Security
import XCTest

@testable import FuYaoKit

/// 登录 ChatGPT 的每一处把关。不联网，不碰钥匙串。
final class ChatGPTTests: XCTestCase {
    /// 现做一把钥匙，签一张凭证。
    private func sign(_ claims: [String: Any], alg: String = "RS256") throws -> (String, ChatGPT.Key) {
        let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let der = [UInt8](SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data)
        // SEQUENCE { INTEGER n(257 字节，含前导零), INTEGER e }
        let n = Data(der[9..<265]), e = Data(der[267...])
        let head = ChatGPT.b64(try JSONSerialization.data(withJSONObject: ["alg": alg, "kid": "k1"])), body = ChatGPT.b64(try JSONSerialization.data(withJSONObject: claims))
        let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(head).\(body)".utf8) as CFData, nil)! as Data
        return ("\(head).\(body).\(ChatGPT.b64(sig))", .init(kid: "k1", kty: "RSA", n: ChatGPT.b64(n), e: ChatGPT.b64(e)))
    }

    private let good: [String: Any] = ["sub": "someone", "iss": "https://auth.openai.com", "aud": "oaiapp_1", "nonce": "abc", "exp": 2_000_000_000, "email": "me@example.com"]

    func testOnlyAGenuineIdentityIsAccepted() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        func check(_ change: [String: Any] = [:], client: String = "oaiapp_1", alg: String = "RS256", at: Date? = nil) throws -> String? {
            let (t, k) = try sign(good.merging(change) { $1 }, alg: alg)
            return try ChatGPT.verify(t, keys: [k], client: client, nonce: "abc", now: at ?? now).email
        }
        XCTAssertEqual(try check(), "me@example.com")
        XCTAssertEqual(try check(["aud": ["oaiapp_1"]]), "me@example.com")
        XCTAssertThrowsError(try check(["iss": "https://auth.openai.com.evil.example"]))
        XCTAssertThrowsError(try check(["nonce": "别人的"]))
        XCTAssertThrowsError(try check(["sub": ""]))
        XCTAssertThrowsError(try check(["azp": "wrong-app"]))
        XCTAssertThrowsError(try check(client: "oaiapp_2"))
        XCTAssertThrowsError(try check(["aud": ["oaiapp_1", "oaiapp_9"]]))
        XCTAssertThrowsError(try check(alg: "none"))
        XCTAssertThrowsError(try check(at: Date(timeIntervalSince1970: 2_000_009_999)))
        // 换一把钥匙签的，不认。
        let (t, _) = try sign(good), (_, other) = try sign(good)
        XCTAssertThrowsError(try ChatGPT.verify(t, keys: [other], client: "oaiapp_1", nonce: "abc", now: now))
    }

    func testTheIssuedClientNeverChangesHands() {
        XCTAssertEqual(ChatGPT.settle(known: nil, given: "oaiapp_1"), "oaiapp_1")
        XCTAssertNil(ChatGPT.settle(known: nil, given: "dynamic_agent_client"))
        XCTAssertNil(ChatGPT.settle(known: nil, given: nil))
        XCTAssertEqual(ChatGPT.settle(known: "oaiapp_1", given: nil), "oaiapp_1")
        XCTAssertNil(ChatGPT.settle(known: "oaiapp_1", given: "oaiapp_2"))
    }

    func testTheDoorIgnoresStrangersAndOpensOnce() async throws {
        let d = try await Door(port: 0), at = "http://127.0.0.1:\(d.port)"
        defer { d.close() }
        async let got = d.wait(state: "s1", seconds: 5)
        try await Task.sleep(for: .milliseconds(80))
        func hit(_ p: String) async throws -> Int { ((try await URLSession.shared.data(from: URL(string: at + p)!)).1 as? HTTPURLResponse)?.statusCode ?? 0 }
        let stranger = try await hit("/auth/callback?code=x&state=wrong"), other = try await hit("/?state=s1&code=x"), real = try await hit("/auth/callback?code=ok&state=s1&client_id=oaiapp_1")
        XCTAssertEqual([stranger, other, real], [404, 404, 200])
        let r = try await got
        XCTAssertEqual(r["code"], "ok")
        XCTAssertEqual(r["client_id"], "oaiapp_1")
        let again = try await hit("/auth/callback?code=ok&state=s1")
        XCTAssertEqual(again, 404)
    }

    func testCancellingSignInFreesTheDoor() async throws {
        let d = try await Door(port: 0)
        let t = Task { try await d.wait(state: "s", seconds: 30) }
        try await Task.sleep(for: .milliseconds(50))
        d.close()
        do { _ = try await t.value; XCTFail("应当取消") } catch {}
    }

    func testAnEarlyResultCannotSurviveCancellation() async throws {
        let d = try await Door(port: 0, state: "demo")
        defer { d.close() }
        let url = URL(string: "http://127.0.0.1:\(d.port)/auth/callback?state=demo&code=fake")!
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
        d.close()
        do { _ = try await d.wait(state: "demo", seconds: 1); XCTFail("Closed before consumption") }
        catch {}
    }

    func testSimultaneousCallbacksAreAcceptedExactlyOnce() async throws {
        let d = try await Door(port: 0, state: "demo")
        defer { d.close() }
        let base = "http://127.0.0.1:\(d.port)/auth/callback?"
        for malformed in ["state=demo&code=a&error=b", "state=demo&code=a&code=b", "code=a&state&state=demo"] {
            let (_, r) = try await URLSession.shared.data(from: URL(string: base + malformed)!)
            XCTAssertEqual((r as? HTTPURLResponse)?.statusCode,404)
        }
        var accepted = [String]()
        try await withThrowingTaskGroup(of: (String, Int).self) { group in
            for i in 1...8 {
                group.addTask {
                    let token = "synthetic-\(i)"
                    let url = URL(string: "\(base)state=demo&code=\(token)")!
                    let (_, response) = try await URLSession.shared.data(from: url)
                    return (token,(response as? HTTPURLResponse)?.statusCode ?? 0)
                }
            }
            for try await (token, status) in group {
                if status == 200 { accepted.append(token) }
                else { XCTAssertEqual(status,404) }
            }
        }
        XCTAssertEqual(accepted.count,1)
        let result = try await d.wait(state:"demo",seconds:1)
        XCTAssertEqual(result["code"],accepted.first)
        do { _ = try await d.wait(state:"demo",seconds:1); XCTFail("Result delivered twice") }
        catch {}
    }

    func testBothKindsOfModelListAreUnderstood() {
        XCTAssertEqual(ModelStore.names(in: Data(#"{"data":[{"id":"models/b"},{"id":"a"}]}"#.utf8)), ["a", "b"])
        XCTAssertEqual(ModelStore.names(in: Data(#"{"models":[{"slug":"gpt-6.1-terra","visibility":"list"},{"slug":"secret","visibility":"hide"}]}"#.utf8)), ["gpt-6.1-terra"])
        XCTAssertNil(ModelStore.names(in: Data("<html>".utf8)))
    }

    func testCallbackCanArriveBeforeTheBrowserOpenReturns() async throws {
        let door = try await Door(port: 0, state: "abc")
        defer { door.close() }
        let url = URL(string: "http://127.0.0.1:\(door.port)/auth/callback?state=abc&code=ok")!
        let (_, r) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((r as? HTTPURLResponse)?.statusCode, 200)
        let result = try await door.wait(state: "abc", seconds: 1)
        XCTAssertEqual(result["code"], "ok")
    }

    func testRegistrationKeepsHostAcrossReauthorization() throws {
        for returning in [false, true] {
            let u = try XCTUnwrap(ChatGPT.authorization(client: returning ? "oaiapp_x" : nil, host: "urn:uuid:host",
                                                        hint: returning ? "a.b.c" : nil, state: "state", nonce: "nonce",
                                                        verifier: "verifier", back: "http://127.0.0.1:4400/auth/callback", requestConsent: false))
            let q = try XCTUnwrap(URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems)
            func get(_ name: String) -> String? { q.first(where: { $0.name == name })?.value }
            XCTAssertEqual(u.host, "auth.openai.com")
            XCTAssertEqual(get("ext_agent_host_id"), "urn:uuid:host")
            XCTAssertEqual(get("client_id"), returning ? "oaiapp_x" : "dynamic_agent_client")
            XCTAssertEqual(get("id_token_hint"), returning ? "a.b.c" : nil)
            XCTAssertEqual(get("agent_name_hint"), returning ? nil : "FuYao")
            XCTAssertEqual(get("code_challenge_method"), "S256")
            XCTAssertNil(get("prompt"))
        }
    }

    func testFormValuesAreFullyEscaped() {
        XCTAssertEqual(String(decoding: ChatGPT.form(["b": "x+y/z=&", "a": "1"]), as: UTF8.self), "a=1&b=x%2By%2Fz%3D%26")
    }
}
