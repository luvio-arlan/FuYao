import Foundation
import XCTest
@testable import FuYaoKit

final class ControlBridgeTests: XCTestCase {
    func testOnlyASampledDispatchCanProveTheFieldAcrossTheABI() throws {
        let core = RustCore()
        _ = try core.submit(["type":"startControl","taskId":"t","version":2,"ts":1])
        _ = try core.submit(["type":"userInput","taskId":"t","input":["ts":2,"source":"keyboard","text":"写入标题"] as [String:Any]])
        var clock = SceneClock<Int>()
        let first = clock.capture(instance: 4, window: "doc", focus: 1, at: 5)
        let live = clock.capture(instance: 4, window: "doc", focus: 1, at: 1500)
        let target: [String: Any] = ["kind":"element","appId":"local","label":"标题","ref":"e2","role":"AXTextField"]
        func anchor(_ sample: SceneSample) -> [String:Any] { ["objectId":"field", "sample":sample.json] }
        func observation(_ sample: SceneSample, seq: Int, value: String) -> [String:Any] {
            let node: [String: Any] = ["id":"e2","label":"标题","role":"AXTextField","value":value,"enabled":true,"depth":0,
                                      "actions":[],"bounds":["x":1,"y":2,"w":200,"h":36]]
            return HostObservation.make(seq: seq, app: "local", sample: sample, values: [:], node: node, now: 3000)
        }
        let intent: [String: Any] = ["id":"a","verb":"type","params":["text":"北岸"],"target":target,"taskId":"t",
                                    "instrRev":1,"basis":["instrRev":1,"obsSeq":1],"expectedEffect":#"element_value("e2") == "北岸""#]
        let commands = try core.submit(["type":"sceneProposal","taskId":"t","ts":1501,"intent":intent,
            "observation":observation(live,seq:1,value:"旧"),"binding":["source":anchor(first),"live":anchor(live)]])
        let all = commands.compactMap { cmd -> CoreCommand.Dispatch? in
            if case let .dispatch(d) = cmd { return d }
            return nil
        }
        XCTAssertEqual(all.count,1)
        let sent = try XCTUnwrap(all.first)
        XCTAssertEqual(sent.target.label,"标题")
        XCTAssertEqual(sent.permit?.anchor?.sample,live)
        XCTAssertEqual(sent.permit?.anchor?.objectId,"field")
        XCTAssertEqual(sent.permit?.taskId,"t")
        XCTAssertEqual(sent.permit?.instrRev,1)
        XCTAssertTrue(sent.permit?.matches(sent) == true)
        _ = try core.submit(["type":"platformReceipt","taskId":"t",
              "receipt":["actionId":"a","corrId":sent.corrId,"ts":1502,"status":"accepted"] as [String:Any]])
        let after = clock.capture(instance: 4, window: "doc", focus: 2, at: 1503)
        let signal: [String: Any] = ["actionId":"a","kind":"value_readback","ts":1504,"observed":observation(after,seq:2,value:"北岸")]
        let old = try core.submit(["type":"effectSignal","taskId":"t","signal":signal])
        XCTAssertTrue(old.isEmpty)
        let checked = try core.submit(["type":"sceneEffect","taskId":"t","corrId":sent.corrId,"instrRev":1,"anchor":anchor(after),"signal":signal])
        XCTAssertTrue(checked.contains { if case .settled(let s) = $0 { return s.status=="committed" }; return false })
    }
}


extension ControlBridgeTests {
    func testMissingOrMixedPermitFailsClosed() throws {
        let inner:[String:Any] = ["type":"dispatch","actionId":"a","verb":"type","params":["text":"x"],
            "boundTarget":["kind":"app"], "corrId":1,"expectedEffect":"unknown"]
        let p:[String:Any] = ["taskId":"t","instrRev":1,"actionId":"a","corrId":1,"epoch":1,
                             "payloadHash":"h","issuedAt":10,"expiresAt":250]
        let resize = inner.merging(["verb":"arrange_window"]) { _, b in b }
        XCTAssertThrowsError(try RustCore.decode(["type":"controlDispatch","dispatch":resize,"permit":p], requiresPermit:true))
        XCTAssertNoThrow(try RustCore.decode(inner, requiresPermit: false))
        XCTAssertThrowsError(try RustCore.decode(inner, requiresPermit: true))
        for value in [p, p.merging(["corrId":2]) { _,b in b },p.merging(["expiresAt":9]) { _,b in b }] {
            XCTAssertThrowsError(try RustCore.decode(["type":"controlDispatch","dispatch":inner,"permit":value],requiresPermit:true))
        }
    }
}

extension ControlBridgeTests {
    func testExpiredConfirmationExplainsThatTheWindowMustBeCheckedAgain() {
        let old = AppLanguage.usesEnglish
        defer { AppLanguage.apply(old ? .english : .chinese) }
        for language in [AppLanguage.chinese, .english] {
            AppLanguage.apply(language)
            let changed = CoreCommand.Settled(actionId: "a", status: "aborted", reasonCode: "confirmation_expired", undoable: false, undoneBy: nil)
            let declined = CoreCommand.Settled(actionId: "a", status: "aborted", reasonCode: "policy_denied", undoable: false, undoneBy: nil)
            XCTAssertNotEqual(changed.stopNote, declined.stopNote)
            XCTAssertTrue(changed.stopNote.contains(language.english ? "window" : "窗口"))
        }
    }

    func testReadbackUsesSamplingTimeAndPreservesTheObjectReference() throws {
        var clock = SceneClock<Int>()
        let sample = clock.capture(instance: 8, window: "window-29", focus: 0, at: 120)
        let observation = HostObservation.make(seq: 40, app: "local", sample: sample, values: ["text:e3":"present"], now: 2800)
        XCTAssertEqual(observation["capturedAt"] as? UInt64,120)
        XCTAssertEqual(observation["windowId"] as? String,sample.windowId)
        XCTAssertEqual(observation["focusEpoch"] as? UInt64,sample.focusEpoch)
        let tree = try XCTUnwrap(observation["tree"] as? [String:Any])
        XCTAssertEqual(tree["covers"] as? [String],["text:e3"])
    }
}
