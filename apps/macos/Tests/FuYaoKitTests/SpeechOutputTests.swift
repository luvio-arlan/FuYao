import AVFoundation
import XCTest
@testable import FuYaoKit

final class SpeechOutputTests: XCTestCase {
    func testCloudNarratorOnlySeesMatchingFirstPartyReplies() throws {
        var p = try XCTUnwrap(ModelProfile.presets.first { $0.id == "openai" })
        var s = SpeechOutput()
        XCTAssertEqual(s.route(replyFrom: p, requested: false), .system)
        s.source = .realtime
        XCTAssertEqual(s.route(replyFrom: nil, requested: false), .system)
        XCTAssertEqual(s.route(replyFrom: p, requested: true), .system)
        XCTAssertEqual(s.route(replyFrom: p, requested: false), .realtime)
        for other in ModelProfile.presets where other.id != "openai" {
            XCTAssertEqual(s.route(replyFrom: other, requested: false), .system)
        }
        p.baseUrl = "https://custom.example.org/v1"
        XCTAssertEqual(s.route(replyFrom: p, requested: false), .system)
        XCTAssertThrowsError(try RealtimeVoice.request(""))
        XCTAssertThrowsError(try RealtimeVoice.request("abc\nx: 1"))
        let r = try RealtimeVoice.request("fixture")
        XCTAssertEqual(r.url?.scheme, "wss")
        XCTAssertEqual(r.url?.host(), "api.openai.com")
        XCTAssertEqual(r.url?.path, "/v1/realtime")
    }

    func testLocalNarratorTakesNoCredentialsAndNeverLeavesLoopback() throws {
        var s = SpeechOutput()
        XCTAssertThrowsError(try s.localRequest("Not enabled"))
        s.source = .local
        let r = try s.localRequest("Hello, world")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.absoluteString, "http://127.0.0.1:8880/v1/audio/speech")
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(json["input"] as? String, "Hello, world")
        XCTAssertEqual(json["response_format"] as? String, "wav")
        for base in ["https://api.example.org","http://192.168.2.2", "http://127.0.0.1.example.org", "http://localhost:1234/v1?key=abc", "http://user@127.0.0.1"] {
            s.base = base
            XCTAssertThrowsError(try s.localRequest("Hello"))
        }
        s.base = "http://[::1]:1234/v1"
        XCTAssertTrue(s.acceptsLocalEndpoint)
        s.voice = "../../sample.wav"
        XCTAssertFalse(s.acceptsLocalEndpoint)
    }

    func testRealtimeReassemblesOnlyCompletedAudioAndNeverSendsAudioInput() throws {
        let text = "Hello\n\"{}\""
        let request = try RealtimeVoice.script(text)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "response.create")
        let body = try XCTUnwrap(json["response"] as? [String:Any])
        XCTAssertEqual(body["output_modalities"] as? [String], ["audio"])
        XCTAssertFalse(request.contains("input_audio"))
        XCTAssertFalse(request.contains("input_image"))
        XCTAssertEqual(body["conversation"] as? String, "none")
        var buffer = RealtimeVoice.Buffer()
        let pcm = Data(repeating: 0, count: 4_800)
        XCTAssertNil(try buffer.accept(event("response.created", ["response":["id":"id1"]])))
        for part in [pcm.prefix(774), pcm.suffix(4_026)] {
            XCTAssertNil(try buffer.accept(event("response.output_audio.delta", ["delta":part.base64EncodedString(),"response_id":"id1"])))
        }
        let done = try event("response.done", ["response":["id":"id1", "status":"completed"]])
        let file = try XCTUnwrap(buffer.accept(done))
        XCTAssertEqual(file.count, 44 + pcm.count)
        XCTAssertEqual(file.suffix(pcm.count), pcm)
        let decoder = try AVAudioPlayer(data: file)
        XCTAssertEqual(decoder.duration, 0.1, accuracy: 0.001)
        XCTAssertEqual(decoder.numberOfChannels, 1)
        XCTAssertThrowsError(try buffer.accept(done))
    }

    func testMalformedTruncatedAndCrossResponseAudioIsDiscarded() throws {
        let done = try event("response.done", ["response":["status":"completed"]])
        var b = RealtimeVoice.Buffer()
        XCTAssertThrowsError(try b.accept(done))
        b = RealtimeVoice.Buffer()
        XCTAssertNil(try b.accept(event("response.created", ["response":["id":"a"]])))
        XCTAssertThrowsError(try b.accept(event("response.output_audio.delta", ["delta":"AQI=", "response_id":"b"])))
        XCTAssertThrowsError(try b.accept(event("response.output_audio.delta", ["delta":"??"])))
        XCTAssertThrowsError(try b.accept(event("error", [:])))
        XCTAssertNil(try b.accept(event("response.output_audio.delta", ["delta":"AA=="])))
        XCTAssertThrowsError(try b.accept(event("response.done", ["response":["status":"completed","id":"a"]])))
        XCTAssertThrowsError(try RealtimeVoice.script(String(repeating: "a", count: 241)))
    }

    private func event(_ type: String, _ body: [String:Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body.merging(["type":type]) { _, new in new })
    }
}
