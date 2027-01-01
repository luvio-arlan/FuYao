import Foundation
import XCTest
@testable import FuYaoKit

final class ShortPlanTests: XCTestCase {
    private func act(_ verbs: [String]) -> [String:Any] {
        ["name":"act","input":["steps":verbs.map { ["do":$0] }]]
    }

    func testWholeResponseHasOneBudgetAndCannotSneakInParallelWork() {
        for n in 1...48 {
            let desktop = [act(Array(repeating:"type",count:n))]
            XCTAssertEqual(ShortPlan.issue(desktop, single:false),n > 3 ? .length : nil)
            XCTAssertEqual(ShortPlan.issue(desktop, single:true),n > 1 ? .length : nil)
            XCTAssertNil(ShortPlan.issue([act(Array(repeating:"draw",count:n))],single:false))
        }
        XCTAssertEqual(ShortPlan.issue([act(Array(repeating:"erase",count:49))],single:false),.length)
        XCTAssertEqual(ShortPlan.issue([act([])],single:false),.malformed)
        XCTAssertEqual(ShortPlan.issue([act(["click","invented"])],single:false),.malformed)
        XCTAssertEqual(ShortPlan.issue([act(["draw","type"])],single:false),.mixed)
        for name in ["act","write_file","finish","ask","look","read_file"] {
            XCTAssertEqual(ShortPlan.issue([act(["type"]),["name":name]],single:false),.parallel)
        }
        XCTAssertNil(ShortPlan.issue([["name":"look"]],single:true))
        XCTAssertNil(ShortPlan.issue([["name":"finish"]],single:true))
        XCTAssertEqual(ShortPlan.issue([["name":"write_file"]],single:true),.mixed)
        XCTAssertNil(ShortPlan.issue([["name":"write_file"]],single:false))
    }

    func testLocalFinishIsOnlyACandidateForTheRequestedTerminalEdit() {
        let values = [FieldValue(label:"标题",text:"北岸")]
        let draft = CompletionGoal(kind:.draft,fields:values)
        let form = CompletionGoal(kind:.fields,fields:values + [.init(label:"正文",text:"明天")])
        let others = [CompletionGoal(kind:.url,url:"https://example.com"),
                      CompletionGoal(kind:.unresolved),CompletionGoal(kind:.answer),CompletionGoal(kind:.fields)]
        let verbs = ["type","click","point","wait","read","draw"]
        var traces = [[String]]()
        traces.append([])
        for _ in 1...3 { traces += traces.flatMap { t in verbs.map { t + [$0] } } }
        for actions in traces {
            XCTAssertFalse(PlanFinish.model.considers(draft,actions:actions))
            XCTAssertEqual(PlanFinish.local.considers(draft,actions:actions),
                           actions == ["type","click"] || actions == ["click"])
            XCTAssertEqual(PlanFinish.local.considers(form,actions:actions),
                           actions == ["type"] || actions == ["type","type"])
            for goal in others {
                XCTAssertFalse(PlanFinish.local.considers(goal,actions:actions))
            }
        }
    }

    func testTheFinalReadMustFollowTheReceiptInTheSameFocusEpoch() {
        let receipt = scene(2).sample!
        XCTAssertTrue(scene(3).sample!.isFreshSuccessor(of:receipt,now:550))
        XCTAssertFalse(scene(3).sample!.isFreshSuccessor(of:receipt,now:551))
        XCTAssertFalse(scene(3).sample!.isFreshSuccessor(of:receipt,now:299))
        XCTAssertFalse(receipt.isFreshSuccessor(of:receipt,now:222))
        for i in 0...6 {
            let next = SceneSample(frameId:i == 0 ? 1 : 3,capturedAt:i == 1 ? 199 : 300,
                instance:i == 2 ? 95 : 42,focusEpoch:i == 3 ? 2 : 1,maskRev:i == 4 ? 2 : 1,
                windowId:i == 5 ? "other" : "one")
            XCTAssertEqual(next.isFreshSuccessor(of:receipt,now:333),i == 6)
        }
    }

    private func scene(_ i: UInt64) -> TargetWait.Reading {
        let s = SceneSample(frameId:i,capturedAt:100*i,instance:42,focusEpoch:1,maskRev:1,windowId:"one")
        let nodes = [
            SceneNode(role:"AXWindow",label:"工作"),
            SceneNode(role:"AXTextField",label:"标题",value:i == 1 ? "" : "北岸",edit:true,focused:true,parent:0),
            SceneNode(role:"AXTextField",label:"正文",edit:true,parent:0),
            SceneNode(role:"AXButton",label:"保存",press:true,parent:0),
            SceneNode(role:"AXStaticText",value:"联系人",parent:0),
            SceneNode(role:"AXStaticText",value:String(i),ident:"clock",parent:0),
        ]
        let frames = [CGRect(x:0,y:0,width:500,height:450)] + (1...5).map {
            CGRect(x:40,y:60*$0,width:160,height:22)
        }
        return .init(sample:s,nodes:nodes,frames:frames,target:i == 1 ? 1 : 2)
    }

    private func stamped(_ entry: TargetWait.Reading, _ sample: SceneSample?) -> TargetWait.Reading {
        .init(sample: sample, nodes: entry.nodes, frames: entry.frames, target: entry.target, partial: entry.partial)
    }

    private func transition(_ change: PlanTransition.Change = .value("北岸")) -> PlanTransition {
        .init(source:scene(1),receipt:scene(2).sample!,change:change,passiveIDs:["clock"])
    }

    /// Rust already rejects changes to the editor being addressed.
    /// The save button is untouched and can still bind. A later save
    /// must not certify a sibling edit the plan did not account for.
    @MainActor func testAValidRebindAloneCannotAuthorizeSavingAnUnrelatedEdit() async throws {
        for interveningEdit in [false,true] {
            let brain = Brain()
            func observe(_ reading: TargetWait.Reading) throws {
                let frame = try ObservationFrame(app:"Board",window:"Test",windowKey:"one",
                    sample:reading.sample,partial:false,elements:reading.nodes,frames:reading.frames,words:[])
                _ = try brain.observe(frame)
            }
            try brain.call("configure",["profile":["dialect":"chat","id":"test",
                "baseUrl":"http://localhost:11434/v1","model":"test"]])
            let t = transition()
            try observe(t.source)
            try brain.call("begin",["text":"在留言板上约大家周五聚餐","mode":"auto","fresh":true,"screen":true])
            _ = try brain.call("request")
            var live = scene(3)
            live.target = 3
            if interveningEdit { live.nodes[2].value = "用户的输入" }
            try observe(live)
            let edit: [String:Any] = ["do":"type","target":"e2","text":"第二步","replace":true]
            if interveningEdit {
                XCTAssertThrowsError(try brain.call("bind",["step":edit])) { error in
                    XCTAssertEqual((error as? Brain.Refusal)?.text,"target_outside_request")
                }
            } else {
                XCTAssertNoThrow(try brain.call("bind",["step":edit]))
            }
            let reply = try brain.call("bind",["step":["do":"click","target":"e3"]])
            XCTAssertEqual(reply["issuedRaw"] as? Int,3)
            XCTAssertEqual((reply["target"] as? [String:Any])?["raw"] as? Int,3)
            XCTAssertTrue(t.source.sample?.agrees(with:reply["issuedSample"]) == true)
            XCTAssertTrue(live.sample?.agrees(with:reply["sample"]) == true)
            XCTAssertEqual(t.accepts(live,now:301),!interveningEdit)
        }
    }

    func testOnlyExplainedChangesPermitTheNextStep() {
        let t = transition()
        XCTAssertTrue(t.accepts(scene(3),now:300))
        var save = scene(3)
        save.target = 3
        XCTAssertTrue(t.accepts(save,now:550))
        XCTAssertFalse(t.accepts(save,now:551))
        XCTAssertFalse(t.accepts(save,now:299))
        XCTAssertFalse(transition(.value("北")).accepts(save,now:310))
        XCTAssertFalse(transition(.focus).accepts(save,now:310))
        for i in 0..<24 {
            var live = scene(3)
            switch i {
            case 0: live.nodes[2].value = "我在写"
            case 1: live.nodes[4].value = "新收件人"
            case 2: live.nodes.append(.init(role:"AXSheet",parent:0)); live.frames.append(.zero)
            case 3: live.nodes[4].label = "下一页"
            case 4: live.nodes[1].value = "他人输入"
            case 5: live.nodes[1].focused = false; live.nodes[2].focused = true
            case 6: live.nodes[2].secret = true
            case 7: live.nodes[2].enabled = false
            case 8: live.nodes[2].shown = false
            case 9: live.nodes[2].parent = 4
            case 10: live.frames[2].origin.x += 1
            case 11: live.nodes[5].ident = "other"
            case 12: live.nodes[5].value = "100 ms"
            case 13: live.nodes[5].press = true
            case 14: live.nodes[5].focused = true
            case 15: live.nodes[5].value = "0"
            case 16: live.partial = true
            case 17: live = stamped(live, nil)
            case 18: live = stamped(live, scene(2).sample)
            case 19: live.nodes[1].value = ""
            case 20: live.target = 999
            case 21: live.target = -1
            case 22: live.nodes[3].enabled = false
            default: live.frames.removeLast()
            }
            XCTAssertFalse(t.accepts(live,now:333),"mutation \(i)")
        }
    }

    func testFocusTransitionMustMatchReceiptAndInactiveWindowsFailClosed() {
        var t = transition(.focus)
        var live = scene(3)
        t.source.nodes[1].value = "北岸"
        t.source.nodes[1].focused = false
        t.source.nodes[2].focused = true
        func stamp(_ n: UInt64, _ epoch: UInt64, _ instance: UInt64 = 42,
                   _ id: String = "one", mask: UInt32 = 1) -> SceneSample {
            .init(frameId:n,capturedAt:100*n,instance:instance,focusEpoch:epoch,maskRev:mask,windowId:id)
        }
        t.receipt = stamp(2,2)
        live = stamped(live, stamp(3,2))
        XCTAssertTrue(t.accepts(live,now:311))
        for s in [stamp(3,1),stamp(3,3),stamp(3,2,43),stamp(3,2,42,"two"),stamp(3,2,mask:2)] {
            live = stamped(live, s)
            XCTAssertFalse(t.accepts(live,now:311))
        }
        live = stamped(live, stamp(3,2))
        t.receipt = stamp(2,1)
        XCTAssertFalse(t.accepts(live,now:311))
    }

    func testAnIntermediateFocusChangeCannotBeHiddenByReturningToTheTarget() {
        var t = transition()
        var clock = SceneClock<String>()
        _ = clock.capture(instance:42,window:"one",focus:"heading",at:100)
        _ = clock.capture(instance:42,window:"one",focus:"body",at:110)
        t.receipt = clock.capture(instance:42,window:"one",focus:"heading",at:200)
        let post = stamped(scene(3),clock.capture(instance:42,window:"one",focus:"heading",at:300))
        XCTAssertFalse(t.accepts(post,now:311))
    }

    func testAnIndexedRowCanLeaveFocusOnTheTableOrTheRow() {
        var t = transition(.row)
        t.source.nodes[1] = SceneNode(role:"AXTable",label:"草稿",parent:0)
        t.source.nodes[2] = SceneNode(role:"AXRow",label:"今早",parent:1)
        t.source.target = 2
        var post = scene(3)
        post.nodes = t.source.nodes
        post.target = 3
        for focused in 1...3 {
            for i in 1...3 { post.nodes[i].focused = i == focused }
            XCTAssertEqual(t.accepts(post,now:311),focused != 3)
        }
        post.nodes[3].focused = false
        t.source.nodes[2].role = "AXButton"
        post.nodes = t.source.nodes
        XCTAssertFalse(t.accepts(post,now:311))
    }

    func testStableDialogsDuplicatedOrNearbyCountersAndPartialSourcesStillStop() {
        for i in 0..<9 {
            var t = transition()
            var post = scene(3)
            switch i {
            case 0: t.source.partial = true
            case 1: t.source.nodes[4].role = "AXSheet"
            case 2: t.source.nodes[4].ident = "clock"
            case 3: t.source.frames[5] = t.source.frames[2]
            case 4: t.source.frames[5] = t.source.frames[1]
            case 5: t.source.nodes[1].secret = true
            case 6: t.source.nodes[2].enabled = false
            case 7: t.source.nodes[2].shown = false
            default: t.source.nodes[1].parent = 1
            }
            post.nodes = t.source.nodes
            post.frames = t.source.frames
            post.nodes[1].value = "北岸"
            post.nodes[5].value = "3"
            XCTAssertFalse(t.accepts(post,now:321),"source \(i)")
        }
    }
}
