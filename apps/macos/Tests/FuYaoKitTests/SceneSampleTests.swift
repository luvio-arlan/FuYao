import Foundation
import XCTest
@testable import FuYaoKit

@MainActor final class SceneSampleTests: XCTestCase {
    func testSampleRoundTripAndBindingAreLocalAndOrdered() async throws {
        var clock = SceneClock<String>()
        let sample = clock.capture(instance: 100, window: "doc-42", focus: "title", at: 7560)
        let field = SceneNode(role: "AXTextField", label: "标题", value: "旧", edit: true, focused: true)
        let secret = SceneNode(role: "AXTextField", label: "never-public", value: "sensitive", edit: true, secret: true)
        let hidden = SceneNode(role: "AXButton", label: "never-shown", press: true, shown: false)
        func encode(_ s: SceneSample?, key: String = "doc-42") throws -> ObservationFrame {
            try .init(app: "Forms", window: "Test", windowKey: key, sample: s,
                      partial: false, elements: [field,secret,hidden], frames: [], words: [])
        }
        let v1 = try encode(nil)
        let v2 = try encode(sample)
        XCTAssertEqual(v2.bytes.count, v1.bytes.count + 36)
        XCTAssertEqual(Array(v2.bytes.prefix(4)),Array("FYO2".utf8))
        XCTAssertEqual(Array(v2.bytes.dropFirst(4).dropLast(36)), Array(v1.bytes.dropFirst(4)))
        let wire = String(decoding: v2.bytes, as: UTF8.self)
        for label in ["never-public","sensitive","never-shown"] { XCTAssertFalse(wire.contains(label)) }
        let brain = Brain()
        let reply = try brain.observe(v2)
        XCTAssertTrue(sample.agrees(with: reply["sample"]))
        XCTAssertThrowsError(try brain.observe(v2))
        let bound = try brain.call("bind", ["step": ["do":"open_app", "app":"Calendar"]])
        XCTAssertTrue(sample.agrees(with: bound["sample"]))
        XCTAssertThrowsError(try encode(sample, key: "other"))
        let next = clock.capture(instance: 100, window: "doc-42", focus: "title", at: 7570)
        XCTAssertFalse(next.agrees(with: bound["sample"]))
        XCTAssertFalse(sample.agrees(with: nil))
        XCTAssertEqual(try brain.observe(encode(next))["changed"] as? Bool, false)
        XCTAssertFalse(sample.agrees(with: try brain.call("bind", ["step": ["do":"open_app","app":"Calendar"]])["sample"]))
    }

    func testMixedSamplesDetectFocusReturningAndEnrichmentPreservesOriginalAge() async throws {
        var clock = SceneClock<String?>()
        let a = clock.capture(instance: 1, window: "a", focus: "A", at: 200)
        let same = clock.capture(instance: 1, window: "a", focus: "A", at: 202)
        XCTAssertEqual(a.focusEpoch,same.focusEpoch)
        XCTAssertLessThan(a.frameId,same.frameId)
        let full = try XCTUnwrap(clock.enrich(same))
        XCTAssertEqual(full.capturedAt,same.capturedAt)
        XCTAssertGreaterThan(full.frameId,same.frameId)
        let blank = clock.capture(instance: 1, window: "a", focus: nil, at: 207)
        let back = clock.capture(instance: 1, window: "a", focus: "A", at: 208)
        XCTAssertNotEqual(blank.focusEpoch,back.focusEpoch)
        XCTAssertNotEqual(a.focusEpoch,back.focusEpoch)
        XCTAssertNil(clock.enrich(same))
        let newDocument = clock.capture(instance: 1, window: "b", focus: "A", at: 209)
        let relaunched = clock.capture(instance: 2, window: "b", focus: "A", at: 210)
        XCTAssertNotEqual(newDocument.focusEpoch,back.focusEpoch)
        XCTAssertNotEqual(newDocument.focusEpoch,relaunched.focusEpoch)
        clock.invalidate()
        XCTAssertNil(clock.enrich(relaunched))
    }
}

extension SceneSampleTests {
    /// Pair identical payloads on two independent handles. Alternate the order
    /// every trial. This measures encode + FFI + local response, excluding AX.
    func testSampleMaskingAndSceneEqualityAcrossVersions() async throws {
        let measure = ProcessInfo.processInfo.environment["FUYAO_MEASURE_SCENE"] == "1"
        let sizes = measure ? [(80,80),(500,500),(3500,3500),(3500,80)] : [(80,80)]
        for (count,visible) in sizes {
            let elements = (0..<count).map { i in
                SceneNode(role: "AXTextField", label: "课程 \(i)", value: "编号 \(i)", ident: "test-\(i)",
                          edit: true, focused: i == 1, secret: i.isMultiple(of: 19), shown: i < visible)
            }
            let agents = [Brain(),Brain()]
            var clock = SceneClock<Int>()
            var times: [[Double]] = [[],[]]
            var bytes = [0,0]
            for i in 0..<(measure ? 125 : 4) {
                let sample = clock.capture(instance: 1, window: "fixture", focus: 1, at: UInt64(i+1))
                var replies = [NSDictionary]()
                for j in [i%2,1-i%2] {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let frame = try ObservationFrame(app: "Test", window: "Form", windowKey: "fixture",
                        sample: j == 0 ? nil : sample, partial: false, elements: elements, frames: [], words: [])
                    var reply = try agents[j].observe(frame)
                    let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
                    if i >= 5 { times[j].append(duration) }
                    bytes[j] = frame.bytes.count
                    XCTAssertEqual(reply["changed"] as? Bool, i == 0)
                    XCTAssertEqual(reply.removeValue(forKey: "sample") != nil, j == 1)
                    replies.append(NSDictionary(dictionary: reply))
                }
                XCTAssertEqual(replies[0], replies[1])
                XCTAssertEqual(bytes[1]-bytes[0],36)
            }
            if measure {
                let ordered = times.map { $0.sorted() }
                let paired = zip(times[0],times[1]).map { $1 - $0 }.sorted()
                print("SCENE n=\(count) shown=\(visible) pairs=\(paired.count) v1_p50_us=\(Int(ordered[0][59])) v1_p95_us=\(Int(ordered[0][113])) v2_p50_us=\(Int(ordered[1][59])) v2_p95_us=\(Int(ordered[1][113])) difference_p50_us=\(Int(paired[59])) bytes=\(bytes[1])")
            }
        }
    }
}

extension SceneSampleTests {
    func testLocalFrameEchoRequiresTheExactIntegerSchema() async throws {
        let s = SceneSample(frameId: 1, capturedAt: 141, instance: 2, focusEpoch: 3, maskRev: 1, windowId: "local")
        let good = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        XCTAssertTrue(s.agrees(with: good))
        for value in [true,0,1.0,-1,"1"] as [Any] {
            var d = good
            d["frameId"] = value
            XCTAssertFalse(s.agrees(with: d))
        }
        XCTAssertFalse(s.agrees(with: good.merging(["extra":3]) { a,_ in a }))
    }
}
