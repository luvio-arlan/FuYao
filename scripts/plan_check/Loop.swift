// Standalone synthetic window for portable_plans.py. No desktop, microphone,
// credentials or user files. Only the fixed local HTTP fixture is contacted.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private typealias Object = [String:Any]
private struct Invalid: Error { let stage: String; init(_ stage: String) { self.stage = stage } }
private func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

private struct Report: Encodable {
    var requests = 0, request_bytes = 0, actions = 0, receipts = 0, interrupted = 0
    var ms = 0.0, model_ms = 0.0
    var done = false, closed = false
    var saves = 0, sent = 0, titles = false, unchanged = false, saved = false
}

private struct Board {
    static let initial = FormSnapshot(instance:"original",manual:true,submitted:0,saves:0,
                                      values:["title":"","body":""],choices:[:])
    var state = initial
    var status = ""
    var clock = SceneClock<Int>()
    var serial: UInt64 = 2
    var offset: CGFloat = 0
    let ticking: Bool

    mutating func stamp(focus: Int = 1) -> SceneSample {
        serial += 10
        return clock.capture(instance:1,window:"board",focus:focus,at:serial)
    }

    mutating func capture() -> TargetWait.Reading {
        let sample = stamp()
        let nodes = [
            SceneNode(role:"AXWindow",label:"留言板"),
            SceneNode(role:"AXTextField",label:"标题",value:state.values["title"]!,ident:"title",edit:true,focused:true,parent:0),
            SceneNode(role:"AXTextArea",label:"正文",value:state.values["body"]!,ident:"body",edit:true,parent:0),
            SceneNode(role:"AXButton",label:"存草稿",ident:"save",press:true,parent:0),
            SceneNode(role:"AXStaticText",value:status,ident:"status",parent:0),
            SceneNode(role:"AXStaticText",value:String(ticking ? serial : 1),ident:"clock",parent:0)
        ]
        var frames = [CGRect(x:0,y:0,width:500,height:450)] + (1...5).map {
            CGRect(x:40,y:60*$0,width:160,height:22)
        }
        frames[3].origin.x += offset
        return .init(sample:sample,nodes:nodes,frames:frames,target:1)
    }

    // Independent physical effect. The user-visible state, not the intended
    // state or the host's assessment, determines the fixture's verdict.
    mutating func submit(_ d: CoreCommand.Dispatch, index: Int) throws {
        switch (d.verb, index) {
        case ("type",1): state.values["title"] = d.params["text"]
        case ("click",3):
            state.saved = state.values
            state.saves += 1
            status = "已存：" + (state.values["title"] ?? "")
        default: throw Invalid("unexpected action")
        }
    }

    func audit(_ result: inout Report) {
        result.saves = state.saves
        result.sent = state.submitted
        result.titles = state.values["title"] == "北岸"
        result.unchanged = state.values["body"] == ""
        result.saved = result.titles && result.unchanged && status == "已存：北岸"
            && state.saved == ["title":"北岸","body":""]
    }
}

@MainActor private final class Loop {
    let text = "在留言板里以北岸为题存一份草稿"
    let brain = Brain(), core = RustCore()
    let plan = FormTransaction(before:Board.initial,changes:[.init(id:"title",from:"",to:"北岸")])!
    let finish: PlanFinish, fault: String, size: Int, endpoint: URL
    let network = URLSession(configuration:.ephemeral)
    var board: Board
    var report = Report()
    var actions = [String]()
    var loose = false
    var proof: SceneSample?

    init(port: UInt16, ticking: Bool, finish: PlanFinish, fault: String, size: Int) {
        self.finish = finish
        self.fault = fault
        self.size = size
        endpoint = URL(string:"http://127.0.0.1:\(port)/v1")!
        board = Board(ticking:ticking)
    }

    func look() throws -> TargetWait.Reading {
        let view = board.capture()
        _ = try brain.observe(.init(app:"local",window:"留言板",windowKey:"board",sample:view.sample,
            partial:false,elements:view.nodes,frames:view.frames,words:[]))
        return view
    }

    func ask() async throws -> [Object] {
        guard let body = try brain.call("request")["body"] as? String else { throw Invalid("request") }
        var request = URLRequest(url:endpoint.appendingPathComponent("chat/completions"),timeoutInterval:5)
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(body.utf8)
        report.requests += 1
        report.request_bytes += body.utf8.count
        let start = now()
        let (bytes, response) = try await network.data(for:request)
        report.model_ms += now() - start
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Invalid("response") }
        // HTTP is real. Re-chunk a received reply deterministically before
        // feeding it into the Rust streaming decoder. No early execution.
        for start in stride(from:0,to:bytes.count,by:size) {
            _ = brain.feed(bytes.subdata(in:start..<min(start+size,bytes.count)))
        }
        guard let calls = try brain.call("finish")["calls"] as? [Object], !calls.isEmpty else {
            throw Invalid("decode")
        }
        return calls
    }

    func send(_ verb: String, index: Int, ref: String, params: [String:String],
              view: TargetWait.Reading) throws -> SceneSample {
        let live = board.stamp()
        let n = view.nodes[index], seq = 2 * report.actions + 1
        let id = "a\(seq)", goal = verb == "type" ? ("text:\(ref)","present") : ("ui:1","changed")
        func anchor(_ s: SceneSample) -> Object { SceneAnchor(sample:s,objectId:n.ident).json }
        let node: Object = ["id":ref,"role":n.role,"label":n.label,"value":n.value,"enabled":true,
                            "depth":1,"actions":[],"bounds":["x":40,"y":60*index,"w":160,"h":22]]
        let target = ["kind":"element","appId":"local","label":n.label,"ref":ref,"role":n.role]
        let effect = "element_value(\"\(goal.0)\") == \"\(goal.1)\""
        let intent: Object = ["id":id,"verb":verb,"taskId":"t","instrRev":1,"basis":["obsSeq":seq,"instrRev":1],
                              "target":target,"params":params,"expectedEffect":effect]
        let at = live.capturedAt + 1
        let before = HostObservation.make(seq:seq,app:"local",sample:live,values:[:],node:node,now:at)
        let commands = try core.submit(["type":"sceneProposal","taskId":"t","ts":at,"intent":intent,
            "observation":before,"binding":["source":anchor(view.sample!),"live":anchor(live)]])
        let dispatches = commands.compactMap { command -> CoreCommand.Dispatch? in
            if case .dispatch(let d) = command { return d }
            return nil
        }
        guard dispatches.count == 1, let d = dispatches.first, d.verb == verb, d.actionId == id,
              d.permit?.anchor?.objectId == n.ident, core.claim(d,at:at), !core.claim(d,at:at) else {
            throw Invalid("control claim \(verb)")
        }
        try board.submit(d,index:index)
        report.actions += 1
        actions.append(verb)
        _ = try core.submit(["type":"platformReceipt","taskId":"t",
            "receipt":["actionId":id,"corrId":d.corrId,"ts":at+1,"status":"accepted"] as Object])
        let after = board.stamp()
        let seen = verb == "type" ? plan.ready(board.state,completed:1) : plan.saved(board.state)
        let observed = HostObservation.make(seq:seq+1,app:"local",sample:after,
            values:seen ? [goal.0:goal.1] : [:],now:after.capturedAt)
        let signal: Object = ["actionId":id,"kind":"value_readback","ts":after.capturedAt+1,"observed":observed]
        let effects = try core.submit(["type":"sceneEffect","taskId":"t","corrId":d.corrId,"instrRev":1,
                                      "anchor":anchor(after),"signal":signal])
        guard effects.contains(where:{ if case .settled(let s) = $0 { return s.status == "committed" }; return false })
        else { throw Invalid("readback \(verb)") }
        report.receipts += 1
        return after
    }

    func act(_ steps: [Object], view: inout TargetWait.Reading) throws -> Bool {
        let issued = view.sample!
        for (i, step) in steps.enumerated() {
            let before = view
            if i > 0 {
                guard actions.last == "type" else { report.interrupted += 1; return false }
                view = try look()
            }
            let bound = try brain.call("bind",["step":step])
            guard let verb = bound["verb"] as? String, let target = bound["target"] as? Object,
                  let index = target["raw"] as? Int, let ref = target["id"] as? String,
                  bound["issuedRaw"] as? Int == index, view.nodes.indices.contains(index),
                  issued.agrees(with:bound["issuedSample"]), view.sample!.agrees(with:bound["sample"]) else {
                throw Invalid("binding")
            }
            view.target = index
            if i > 0 {
                let change = PlanTransition(source:before,receipt:proof!,change:.value(plan.changes[0].to),
                                            passiveIDs:["clock"])
                guard change.accepts(view,now:board.serial+1) else { report.interrupted += 1; return false }
            }
            let params = bound["params"] as? [String:String] ?? [:]
            switch (verb,index) {
            case ("type",1):
                guard params["text"] == plan.changes[0].to, params["replace"] == "true",
                      plan.ready(board.state,completed:0) else { return false }
            case ("click",3):
                guard params.isEmpty, plan.ready(board.state,completed:1) else { return false }
            default: throw Invalid("unsupported step")
            }
            proof = try send(verb,index:index,ref:ref,params:params,view:view)
            if verb == "type" {
                switch fault {
                case "body": board.state.values["body"] = "外界更新"
                case "moved": board.offset = 1
                case "focus_return": _ = board.stamp(focus:2); _ = board.stamp()
                default: break
                }
            } else if fault == "lost_receipt" { board.status = "" }
        }
        return true
    }

    func assessment(_ goal: CompletionGoal, after proof: SceneSample?) -> CompletionGoal.Assessment {
        let view = board.capture()
        let values = [view.nodes[1].value]
        var readback = CompletionGoal.Readback()
        if (proof.map { view.sample!.isFreshSuccessor(of:$0,now:board.serial) } ?? true),
           plan.acceptsReadback(board.state,values:values,allowSave:true) {
            readback.values = values
            readback.noSubmission = true
            if plan.saved(board.state), view.nodes[4].value.hasPrefix("已存：") {
                readback.savedTitle = String(view.nodes[4].value.dropFirst(3))
            }
        }
        return goal.assess(readback,loose:loose ? 1 : 0,progressed:!actions.isEmpty)
    }

    func run() async throws -> Report {
        defer { network.invalidateAndCancel() }
        let start = now()
        let goal = Skills.completionGoal(text)
        guard goal.kind == .draft, goal.fields?.first?.text == plan.changes[0].to else { throw Invalid("goal") }
        _ = try core.submit(["type":"startControl","taskId":"t","version":3,"ts":1])
        _ = try core.submit(["type":"userInput","taskId":"t",
                             "input":["ts":2,"source":"keyboard","text":text] as Object])
        try brain.call("configure",["profile":["dialect":"chat","id":"t","baseUrl":endpoint.absoluteString,"model":"demo-model"]])
        var view = try look()
        try brain.call("begin",["mode":"auto","text":text,"fresh":true,"screen":true])
        for _ in 0..<4 {
            let calls = try await ask()
            guard calls.count == 1, let call = calls.first, let id = call["id"] as? String else { throw Invalid("call") }
            if call["name"] as? String == "finish" {
                report.done = assessment(goal,after:nil).outcome == .done
                break
            }
            guard let input = call["input"] as? Object, let steps = input["steps"] as? [Object] else {
                throw Invalid("steps")
            }
            let ok: Bool
            if ShortPlan.issue(calls,single:loose) != nil { report.interrupted += 1; ok = false }
            else { ok = try act(steps,view:&view) }
            if !ok { loose = true }
            if !loose, let proof, finish.considers(goal,actions:actions),
               assessment(goal,after:proof).outcome == .done {
                report.done = true
                report.closed = true
                break
            }
            view = try look()
            let item: Object = ["id":id,"text":ok ? "已回读" : "未完成，先停下","error":!ok]
            try brain.call("results",["items":[item],"progressed":ok,"screen":true])
        }
        try brain.call("clear")
        report.ms = now() - start
        board.audit(&report)
        return report
    }
}

@main private struct Main {
    @MainActor static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 6, let port = UInt16(args[1]), port > 1024,
                  let finish = PlanFinish(rawValue:args[3]), let size = Int(args[5]), (1...4096).contains(size)
            else { throw Invalid("arguments") }
            let loop = Loop(port:port,ticking:args[2] == "tick",finish:finish,fault:args[4],size:size)
            let result = try await loop.run()
            print(String(decoding:try JSONEncoder().encode(result),as:UTF8.self))
        } catch {
            FileHandle.standardError.write(Data("Synthetic plan failed: \(error)\n".utf8))
            exit(2)
        }
    }
}
