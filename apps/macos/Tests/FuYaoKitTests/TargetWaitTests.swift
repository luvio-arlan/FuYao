import Foundation
import XCTest
@testable import FuYaoKit

@MainActor final class TargetWaitTests: XCTestCase {
    private let boxes = [
        CGRect(x:0,y:0,width:640,height:560), CGRect(x:16,y:40,width:340,height:32),
        CGRect(x:20,y:440,width:130,height:32), CGRect(x:24,y:310,width:180,height:16),
        CGRect(x:236,y:310,width:240,height:20)
    ]

    private func scene(_ tick: Int, applied: Bool) -> [SceneNode] {
        [SceneNode(role:"AXWindow",label:"屏幕"),
         SceneNode(role:"AXTextField",label:"标题",value:applied ? "北岸" : "旧",ident:"title",edit:true,focused:true,parent:0),
         SceneNode(role:"AXButton",label:"存草稿",ident:"save",press:true,parent:0),
         SceneNode(role:"AXStaticText",value:String(120_000 + tick),ident:"clock",parent:0),
         SceneNode(role:"AXStaticText",value:"草稿",ident:"FuYao.savedDraftTitle",parent:0)]
    }

    private func sample(_ i: Int, at time: Int) -> SceneSample {
        .init(frameId:UInt64(i),capturedAt:UInt64(time),instance:4,focusEpoch:2,maskRev:1,windowId:"doc")
    }

    /// A virtual copy of the existing 35 ms polling loop. Real semantic
    /// observations cross Swift → Rust. This is not a desktop latency result.
    private func trial(dynamic: Bool, local: Bool, period: Int) throws -> (Int,Int) {
        let brain = Brain()
        let wait = TargetWait(result:.field("北岸"),verified:sample(2,at:101),passiveIDs:["clock"])
        var recent = [TargetWait.Reading]()
        var reads = 0
        var elapsed = 0
        while true {
            let nodes = scene(dynamic ? reads : 0, applied:reads>0)
            let stamp = sample(reads*2+1, at:100+elapsed)
            let frame = try ObservationFrame(app:"Board",window:"屏幕",windowKey:"doc",sample:stamp,
                partial:false,elements:nodes,frames:boxes,words:[])
            let reply = try brain.observe(frame)
            reads += 1
            if reads > 1 {
                if elapsed > 800 || reply["changed"] as? Bool == false { return (elapsed,reads-1) }
                if local, recent.count < 3 {
                    recent.append(.init(sample:stamp,nodes:nodes,frames:boxes,target:1))
                    if recent.count == 3 && wait.stable(recent[0],recent[1],recent[2],now:stamp.capturedAt) {
                        return (elapsed,reads-1)
                    }
                }
            }
            elapsed += period
        }
    }

    func testUnrelatedCounterMustNotHoldAConfirmedFieldFor800ms() async throws {
        let steady = try trial(dynamic:false,local:false,period:35)
        let old = try trial(dynamic:true,local:false,period:35)
        let result = try trial(dynamic:true,local:true,period:35)
        XCTAssertEqual(steady.1,2)
        XCTAssertGreaterThan(old.0,800)
        XCTAssertLessThanOrEqual(result.0,old.0*7/10)
        XCTAssertEqual(result.1,3)
    }
}

extension TargetWaitTests {
    func testDynamicLabelAloneIsNeverASuccessCriterion() async throws {
        let wait = TargetWait(result:.field("北岸"),verified:sample(1,at:100),passiveIDs:["clock"])
        let normal = (1...3).map {
            TargetWait.Reading(sample:sample($0+1,at:100+40*$0),nodes:scene($0,applied:true),frames:boxes,target:1)
        }
        func matches(_ frames: [TargetWait.Reading], now: UInt64 = 230) -> Bool {
            wait.stable(frames[0],frames[1],frames[2],now:now)
        }
        XCTAssertTrue(matches(normal))
        for id in ["", "price", "amount", "balance"] {
            var other = normal
            for i in other.indices { other[i].nodes[3].ident = id }
            XCTAssertFalse(matches(other),id)
        }
        var repeated = normal
        for i in repeated.indices { repeated[i].nodes[4].ident = "clock" }
        XCTAssertFalse(matches(repeated))
        XCTAssertFalse(matches(normal,now:219))
        XCTAssertFalse(matches(normal,now:471))
        for i in normal.indices {
            for fault in ["mask","sample","old","time","spacing","other","lost","window","realm","focus","partial",
                          "empty","target","bounds","order","hidden","editable","secret","cover","change",
                          "overlay","trigger","title","button","status","once","numeric","geometry","reverse"] {
                var all = normal, r = all[i]
                let t = try XCTUnwrap(r.sample)
                let observed = fault == "spacing" ? [179,141,181][i] : t.capturedAt
                let patch: SceneSample? = .init(frameId:fault == "old" ? 1 : t.frameId,
                    capturedAt:fault == "time" ? 90 : observed, instance:fault == "realm" ? 7 : 4,
                    focusEpoch:fault == "focus" ? 3 : 2,maskRev:fault == "mask" ? 2 : 1,
                    windowId:fault == "window" ? "wrong" : "doc")
                r = .init(sample:fault == "sample" ? nil : patch,nodes:r.nodes,frames:r.frames,target:r.target)
                switch fault {
                case "other": r.nodes[3].value = "price:12"
                case "lost": r.nodes.removeLast()
                case "partial": r.partial = true
                case "empty": r.frames = []
                case "target": r.target = 3
                case "bounds": r.target = -1
                case "order": r.nodes.swapAt(2,3)
                case "hidden": r.nodes[1].shown = false
                case "editable": r.nodes[3].edit = true
                case "secret": r.nodes[3].secret = true
                case "cover": r.frames[3] = boxes[1]
                case "change": r.nodes[1].value = "东岸"
                case "overlay": r.nodes[4].role = "AXSheet"
                case "trigger": r.nodes[3].press = true
                case "title": r.nodes[0].label = "另一页"
                case "button": r.nodes[2].label = "提交"
                case "status": r.nodes[4].value = "失败"
                case "once": r.nodes[3].value = i == 0 ? "120002" : "120001"
                case "numeric": r.nodes[3].value = "12.0"
                case "geometry": r.frames[0].size.width += 1
                case "reverse": r.nodes[3].value = i < 2 ? "120010" : "120000"
                default: break
                }
                all[i] = r
                XCTAssertFalse(matches(all),"\(i) \(fault)")
            }
        }
        for role in ["AXSheet","AXDialog","AXMenu","AXPopover","AXBusyIndicator","AXVisualText"] {
            var all = normal
            for i in all.indices { all[i].nodes[4].role = role }
            XCTAssertFalse(matches(all),role)
        }
        var saved = normal
        for i in saved.indices { saved[i].target = 2; saved[i].nodes[4].value = "已存：北岸" }
        let draft = TargetWait(result:.draft,verified:sample(1,at:100),passiveIDs:["clock"])
        XCTAssertTrue(draft.stable(saved[0],saved[1],saved[2],now:230))
    }
}

extension TargetWaitTests {
    private struct Timing {
        var reads = 0
        var elapsed = 0
        var nanos: UInt64 = 0
    }

    /// Initial state is observed before the action. Charge each read 1...20
    /// virtual ms, then 35 ms between reads. Real processing time is separate.
    private func paired(dynamic: Bool, local: Bool, seed: Int) throws -> Timing {
        var geometry = boxes
        let extra = (seed * 43) % 76
        let labels = (0..<extra).map { SceneNode(role:"AXStaticText",value:"其他第\($0)行",parent:0) }
        geometry += (0..<extra).map { CGRect(x:400,y:20+$0*6,width:88,height:5) }
        let brain = Brain()
        _ = try brain.observe(ObservationFrame(app:"Board",window:"屏幕",windowKey:"doc",sample:sample(1,at:50),
            partial:false,elements:scene(0,applied:false)+labels,frames:geometry,words:[]))
        let wait = TargetWait(result:.field("北岸"),verified:sample(2,at:100),passiveIDs:["clock"])
        var recent = [TargetWait.Reading]()
        let start = DispatchTime.now().uptimeNanoseconds
        var t = Timing()
        while true {
            let stamp = sample(t.reads+3, at:101+t.elapsed)
            let nodes = scene(dynamic ? t.reads+1 : 0,applied:true) + labels
            let frame = try ObservationFrame(app:"Board",window:"屏幕",windowKey:"doc",sample:stamp,
                partial:false,elements:nodes,frames:geometry,words:[])
            let reply = try brain.observe(frame)
            t.elapsed += 1 + (seed*7 + t.reads*13 + seed*t.reads*17) % 20
            t.reads += 1
            if t.elapsed > 800 || reply["changed"] as? Bool == false { break }
            if local && recent.count < 3 {
                recent.append(.init(sample:stamp,nodes:nodes,frames:geometry,target:1))
                if recent.count == 3 && wait.stable(recent[0],recent[1],recent[2],now:UInt64(101+t.elapsed)) { break }
            }
            t.elapsed += 35
        }
        t.nanos = DispatchTime.now().uptimeNanoseconds - start
        return t
    }

    func testPairedWholeAndLocalWait() async throws {
        let measure = ProcessInfo.processInfo.environment["FUYAO_MEASURE_WAIT"] == "1"
        let n = measure ? 240 : 12
        for dynamic in [false,true] {
            var whole = [Timing](), local = [Timing]()
            for i in 0..<n {
                for useLocal in i.isMultiple(of:2) ? [true,false] : [false,true] {
                    let t = try paired(dynamic:dynamic,local:useLocal,seed:i)
                    if useLocal { local.append(t) } else { whole.append(t) }
                }
            }
            func median(_ v: [Int]) -> Double {
                let xs = v.sorted()
                return Double(xs[(v.count-1)/2] + xs[v.count/2]) / 2
            }
            func p95(_ v: [Int]) -> Int { v.sorted()[(v.count * 95 - 1) / 100] }
            for (variant,values) in [("whole",whole),("local",local)] where measure {
                let times = values.map(\.elapsed), us = values.map { Int($0.nanos / 1_000) }
                print("E5 dynamic=\(dynamic) wait=\(variant) n=\(n) reads_p50=\(median(values.map(\.reads))) virtual_ms_p50/p95=\(median(times))/\(p95(times)) processing_us_p50/p95=\(median(us))/\(p95(us))")
            }
            if dynamic {
                XCTAssertTrue(whole.allSatisfy { $0.elapsed > 800 })
                XCTAssertTrue(local.allSatisfy { $0.reads == 3 })
                XCTAssertLessThanOrEqual(median(local.map(\.elapsed))*10, median(whole.map(\.elapsed))*7)
            } else {
                XCTAssertTrue(whole.allSatisfy { $0.reads == 2 })
                XCTAssertEqual(whole.map(\.elapsed),local.map(\.elapsed))
                XCTAssertLessThanOrEqual(p95(local.map(\.elapsed))*10, p95(whole.map(\.elapsed))*11)
            }
        }
    }
}
