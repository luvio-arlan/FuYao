import Network
import XCTest

@testable import FuYaoKit

/// 本机的假模型：按顺序回放事先写好的回答，并记下收到的每个请求。
private final class FakeModel: @unchecked Sendable {
    struct Turn { var status = 200; var body: String; var hold = false }

    private let listener = try! NWListener(using: .tcp, on: .any)
    private let queue = DispatchQueue(label: "fake")
    private var turns: [Turn]
    private var seen: [[String: Any]] = []
    var requests: [[String: Any]] { queue.sync { seen } }
    var port: UInt16 { listener.port!.rawValue }

    init(_ t: [Turn]) async {
        turns = t
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume() } }
            listener.newConnectionHandler = { [weak self] in $0.start(queue: self!.queue); self!.read($0, Data()) }
            listener.start(queue: queue)
        }
        listener.stateUpdateHandler = nil
    }

    deinit { listener.cancel() }

    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, _ in
            guard let self, let d else { return }
            let all = got + d
            guard let cut = all.range(of: Data("\r\n\r\n".utf8)) else { return self.read(c, all) }
            let head = String(decoding: all[..<cut.lowerBound], as: UTF8.self).lowercased()
            let need = head.split(separator: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = all[cut.upperBound...]
            guard body.count >= need else { return self.read(c, all) }
            self.seen.append((try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:])
            let t = self.turns.isEmpty ? Turn(status: 500, body: "{}") : self.turns.removeFirst()
            if t.status == 0 { c.cancel(); return }
            let out = "HTTP/1.1 \(t.status) X\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n" + t.body
            // 切得很碎再发，和真实网络一样。
            let bytes = Array(out.utf8)
            for i in stride(from: 0, to: bytes.count, by: 37) { c.send(content: Data(bytes[i..<min(i + 37, bytes.count)]), completion: .idempotent) }
            if !t.hold { c.send(content: nil, isComplete: true, completion: .contentProcessed { _ in c.cancel() }) }
        }
    }

    private static func sse(_ list: [[String: Any]]) -> String {
        list.map { "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n\n" }.joined() + "data: [DONE]\n\n"
    }

    static func say(_ t: String) -> Turn {
        .init(body: sse(t.map { ["choices": [["index": 0, "delta": ["content": String($0)]]]] } + [["choices": [["index": 0, "delta": [:] as [String: Any], "finish_reason": "stop"] as [String: Any]]]]))
    }

    static func call(_ name: String, _ args: [String: Any]) -> Turn {
        let a = String(decoding: try! JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return .init(body: sse([
            ["choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "id": "c\(UInt32.random(in: 0...999_999))", "type": "function", "function": ["name": name, "arguments": a]] as [String: Any]]]] as [String: Any]]],
            ["choices": [["index": 0, "delta": [:] as [String: Any], "finish_reason": "tool_calls"] as [String: Any]]],
        ]))
    }
}

/// 模型带路的那一段，端到端走真实的网络、内核和闸门。
@MainActor
final class AutopilotTests: XCTestCase {
    private var dir: URL!
    private var previousLanguage: AppLanguage!

    override func setUp() async throws {
        // 练习窗口和模型回执的中文断言不能依赖运行机器的首选语言。
        _ = Prefs.shared
        previousLanguage = AppLanguage.usesEnglish ? .english : .chinese
        AppLanguage.apply(.chinese)
        dir = FileManager.default.temporaryDirectory.appending(path: "fuyao-pilot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        AppLanguage.apply(previousLanguage)
        try? FileManager.default.removeItem(at: dir)
    }

    private func engine(_ m: FakeModel? = nil, base: String? = nil) -> TaskEngine {
        let e = TaskEngine(support: nil)
        if let url = base ?? m.map({ "http://127.0.0.1:\($0.port)/v1" }) {
            e.models.put(.init(id: "test-\(UUID().uuidString)", name: "假模型", dialect: .chat, baseUrl: url, model: "fake", vision: false, added: true))
        }
        return e
    }

    private func settle(_ e: TaskEngine, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<600 where e.busy { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy, "六秒内没有结束", file: file, line: line)
    }

    private func sent(_ m: FakeModel, _ i: Int) -> String {
        guard m.requests.indices.contains(i) else { return "" }
        return String(decoding: try! JSONSerialization.data(withJSONObject: m.requests[i], options: [.withoutEscapingSlashes]), as: UTF8.self)
    }

    func testCompleteStepInsideAnUnfinishedResponseNeverExecutes() async throws {
        var fragment = FakeModel.call("act", ["steps":[["do":"draw","shape":"heart","name":"uncommitted"]]])
        fragment.body = try XCTUnwrap(fragment.body.components(separatedBy:"\n\n").first) + "\n\n"
        fragment.hold = true
        let model = await FakeModel([fragment])
        let e = engine(model)
        var changed = false
        e.pad.onChange = { _ in changed = true; return true }
        // An auto-planned request. A direct sketch would bypass the model.
        e.submit("在留言板上约大家周五聚餐")
        for _ in 0..<300 where !e.ledger.events.contains(where: { $0.name == "model_first_step" }) {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(e.ledger.events.contains { $0.name == "model_first_step" })
        try await Task.sleep(for:.milliseconds(60))
        XCTAssertEqual(e.phase,.planning)
        XCTAssertFalse(changed)
        XCTAssertTrue(e.pad.isEmpty)
        XCTAssertTrue(e.steps.isEmpty)
        e.stop()
        await settle(e)
        XCTAssertFalse(changed)
        XCTAssertTrue(e.pad.isEmpty)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(model.requests.count,1)
    }

    func testAnAnswerStreamsInAndNothingCountsAsEgressOnThisMac() async {
        let m = await FakeModel([FakeModel.say("天空看起来是蓝色的。")]), e = engine(m)
        e.submit("为什么天空是蓝色的")
        await settle(e)
        XCTAssertEqual(e.answer?.text, "天空看起来是蓝色的。")
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertTrue(sent(m, 0).contains("为什么天空是蓝色的"))
    }

    func testQuestionOnlyStaysPrivateAcrossNaturalFollowUps() async throws {
        let m = await FakeModel([FakeModel.say("One"),FakeModel.say("Two"),FakeModel.say("Three")])
        let e = engine(m)
        e.add([try workbook()])
        // This is the state immediately after the user's “Question only”
        // decision. Use loopback for the next turns and inspect the wire.
        e.interaction = .ask
        e.textOnly = true
        for (index, line) in ["为什么天空是蓝色的？","请再补充三句话","And a shorter version"].enumerated() {
            e.submit(line)
            await settle(e)
            XCTAssertTrue(e.textOnly)
            XCTAssertEqual(e.interaction, .ask)
            let payload = sent(m, index)
            XCTAssertTrue(payload.contains(line))
            XCTAssertFalse(payload.contains("Template.xlsx"))
            XCTAssertFalse(payload.contains("read_file"))
            XCTAssertFalse(payload.contains("<screen>"))
            XCTAssertFalse(payload.contains("open_app"))
        }
        XCTAssertTrue(sent(m, 2).contains("One"))
        XCTAssertTrue(e.steps.isEmpty)
        e.reset()
        XCTAssertFalse(e.textOnly)
        XCTAssertEqual(e.interaction, .auto)
    }

    func testWithoutAModelTheUserIsToldAndNothingHappens() async {
        let e = engine()
        e.submit("替我写一首关于海的诗")
        await settle(e)
        XCTAssertEqual(e.notice?.needsModel, true)
        XCTAssertTrue(e.steps.isEmpty)
    }

    func testNothingLeavesForTheCloudUntilTheUserSaysYes() async {
        for (language, label) in [(AppLanguage.chinese, "1 个手机号"), (.english, "1 × phone number")] {
            AppLanguage.apply(language)
            let e = engine(base: "https://model.invalid/v1")
            e.submit("替我写一首关于海的诗，发到 13812345678")
            for _ in 0..<200 where e.consent == nil { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(e.consent?.host, "model.invalid")
            XCTAssertEqual(e.consent?.masked, [label])
            XCTAssertEqual(e.egressBytes, 0)
            e.stop()
            await settle(e)
            XCTAssertNil(e.consent)
            XCTAssertEqual(e.egressBytes, 0)
        }
    }

    func testAnOldViewCannotTrustOrCancelARepeatedQuestion() async throws {
        let e = engine(base: "https://model.invalid/v1")
        defer { e.stop() }
        func ask() async throws -> TaskEngine.Consent {
            e.submit("替我写一首关于海的诗")
            for _ in 0..<200 where e.consent == nil { try await Task.sleep(for: .milliseconds(5)) }
            return try XCTUnwrap(e.consent)
        }
        let first = try await ask()
        e.stop()
        let next = try await ask()
        XCTAssertNotEqual(next.id, first.id)
        e.reply(.always, to: first.id)
        e.reply(.no, to: first.id)
        XCTAssertEqual(e.consent, next)
        e.reply(.no, to: next.id)
        await settle(e)
        XCTAssertNil(e.consent)
        XCTAssertFalse(e.models.list.contains { $0.trusted || $0.watches == true })
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testApprovalCannotTransferAfterSwitchOrStop() async throws {
        for stop in [false, true] {
            let e = engine(base: "https://model.invalid/v1")
            e.submit("替我写一首关于海的诗")
            for _ in 0..<200 where e.consent == nil { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(e.consent?.host, "model.invalid")
            // 同一主线程回合里撤回，不给网络请求调度机会。
            e.reply(.always)
            if stop { e.stop() }
            else { e.models.goOffline() }
            await settle(e)
            XCTAssertNil(e.consent)
            XCTAssertFalse(e.models.list.contains { $0.trusted || $0.watches == true })
            XCTAssertEqual(e.egressBytes, 0)
        }
    }

    func testFilesAreReadWrittenAndCheckedOnDisk() async throws {
        let src = dir.appending(path: "会议.md")
        try "第一条：周五前交报告".write(to: src, atomically: true, encoding: .utf8)
        let m = await FakeModel([
            FakeModel.call("read_file", ["name": "会议.md"]),
            FakeModel.call("write_file", ["name": "../../要点.md", "content": "周五前交报告"]),
            FakeModel.call("finish", ["outcome": "done", "summary": "写好了。"]),
        ])
        let e = engine(m)
        e.add([src])
        e.submit("读一读，把要点另存一份")
        await settle(e)
        XCTAssertTrue(sent(m, 1).contains("周五前交报告"))
        XCTAssertTrue(sent(m, 2).contains("内容核对一致"))
        // 路径里的 ../ 不起作用，只会写在材料旁边。
        XCTAssertEqual(try String(contentsOf: dir.appending(path: "要点.md"), encoding: .utf8), "周五前交报告")
        XCTAssertEqual(e.steps.map(\.status), [.verified])
        XCTAssertEqual(e.answer?.text, "写好了。")
        e.undo()
        await settle(e)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "要点.md").path))
    }

    func testAFailedStepIsReportedToTheModelAsFailed() async {
        let m = await FakeModel([
            FakeModel.call("act", ["steps": [["do": "open_app", "app": "并不存在的应用"], ["do": "wait", "ms": 10]]]),
            FakeModel.call("finish", ["outcome": "failed", "summary": "没有这个应用。"]),
        ])
        let e = engine(m)
        e.submit("用那个应用处理一下这件事")
        await settle(e)
        XCTAssertTrue(sent(m, 1).contains("没有叫这个名字的应用"))
        XCTAssertTrue(sent(m, 1).contains("后面 1 步没有执行"))
        XCTAssertEqual(e.answer?.outcome, .failed)
    }

    func testAColdLocalServiceCanDropOneUnansweredRequest() async {
        let model = await FakeModel([.init(status: 0, body: ""), FakeModel.say("Ready.")])
        let e = engine(model)
        e.submit("What is the answer?")
        await settle(e)
        XCTAssertEqual(model.requests.count, 2)
        XCTAssertEqual(e.answer?.text, "Ready.")
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testLocalRetryDoesNotApplyAfterAnyResponseOrToCloudRequests() {
        for code in [URLError.cannotConnectToHost, .networkConnectionLost, .timedOut] {
            let problem = URLError(code)
            XCTAssertTrue(Link.retryStartup(problem, local: true, started: false, retries: 0))
            XCTAssertFalse(Link.retryStartup(problem, local: true, started: true, retries: 0))
            XCTAssertFalse(Link.retryStartup(problem, local: false, started: false, retries: 0))
            XCTAssertFalse(Link.retryStartup(problem, local: true, started: false, retries: 1))
        }
        XCTAssertFalse(Link.retryStartup(URLError(.cancelled), local: true, started: false, retries: 0))
    }

    func testBusyServiceIsRetriedAndBadKeysAreNot() async {
        let m = await FakeModel([.init(status: 503, body: "{}"), FakeModel.say("好了")]), e = engine(m)
        e.submit("随便聊一句吧怎么样")
        await settle(e)
        XCTAssertEqual(e.answer?.text, "好了")
        let k = await FakeModel([.init(status: 401, body: "{}"), FakeModel.say("不该到这里")]), f = engine(k)
        f.submit("随便聊一句吧怎么样")
        await settle(f)
        XCTAssertEqual(k.requests.count, 1)
        XCTAssertTrue(f.notice?.text.contains("密钥") == true)
    }

    func testChangingYourMindMidReplyKeepsOneValidConversation() async {
        var hang = FakeModel.say("第一次的回答还没说完")
        hang.hold = true
        hang.body = String(hang.body.prefix(200))
        let m = await FakeModel([hang, FakeModel.say("第二次")]), e = engine(m)
        e.submit("先讲讲第一件事情吧")
        for _ in 0..<300 where e.phase != .answering { try? await Task.sleep(for: .milliseconds(5)) }
        e.submit("算了还是讲讲第二件事")
        await settle(e)
        XCTAssertEqual(e.answer?.text, "第二次")
        XCTAssertTrue(sent(m, 1).contains("第一件事") && sent(m, 1).contains("第二件事"))
    }

    func testStoppingMidReplyIsImmediate() async {
        var hang = FakeModel.say("很长很长的回答")
        hang.hold = true
        hang.body = String(hang.body.prefix(200))
        let m = await FakeModel([hang]), e = engine(m)
        e.submit("慢慢讲一个很长的故事")
        for _ in 0..<300 where e.phase != .answering { try? await Task.sleep(for: .milliseconds(5)) }
        let t = Ledger.now
        e.stop()
        XCTAssertFalse(e.busy)
        XCTAssertLessThan(Ledger.now - t, 20)
    }

    func testAQuestionWaitsForTheUser() async {
        let m = await FakeModel([FakeModel.call("ask", ["question": "写给谁？", "options": ["客户", "同事"]]), FakeModel.say("好，写给客户。")]), e = engine(m)
        e.submit("替我拟一封道歉信")
        await settle(e)
        XCTAssertEqual(e.question?.options, ["客户", "同事"])
        e.submit("客户那边的")
        await settle(e)
        XCTAssertNil(e.question)
        XCTAssertTrue(sent(m, 1).contains("客户那边的"))
    }

    func testOnlyQuestionsCannotInitiateActionsOrWrites() async throws {
        let src = dir.appending(path: "example.md")
        try "Read-only content".write(to: src, atomically: true, encoding: .utf8)
        let m = await FakeModel([FakeModel.call("write_file", ["name": "not-allowed.md", "content": "fail"]),
                                 FakeModel.say("done")])
        let e = engine(m)
        e.add([src])
        e.submit("只回答 退出应用")
        await settle(e)
        XCTAssertEqual(e.interaction, .ask)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertFalse(sent(m, 0).contains("write_file"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appending(path: "not-allowed.md").path))
        XCTAssertNotEqual(e.answer?.outcome, .done)
        XCTAssertNil(e.output)
        e.reset()
        XCTAssertEqual(e.interaction, .auto)
    }

    func testReadOnlyGuidanceRejectsStreamedOpen() async {
        let m = await FakeModel([FakeModel.call("act", ["steps": [["do": "open_app", "app": "Unavailable"]]]), FakeModel.say("done")])
        let e = engine(m)
        e.submit("Guide me through this form")
        await settle(e)
        XCTAssertEqual(e.interaction, .guide)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertFalse(sent(m, 0).contains("open_app"))
        XCTAssertNotEqual(e.answer?.outcome, .done)
    }

    func testModelOptionsAreAnswersEvenWhenTheyLookLikeCommands() async {
        for text in ["第二个", "number two", "2"] {
            let m = await FakeModel([FakeModel.call("ask", ["question": "Choose", "options":["ignore", "清空废纸篓"]]), FakeModel.say("received")])
            let e = engine(m)
            e.submit("Which topic is next?")
            await settle(e)
            XCTAssertNotNil(e.question)
            e.submit(text, source: "voice")
            await settle(e)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertEqual(m.requests.count, 2)
            XCTAssertTrue(sent(m, 1).contains("清空废纸篓"))
            XCTAssertNil(e.question)
        }
    }

    func testQuestionModeOmitsAllToolsForPlainChat() async {
        let m = await FakeModel([FakeModel.say("No action taken.")]), e = engine(m)
        e.submit("Ask: Click Send")
        await settle(e)
        XCTAssertEqual(e.interaction, .ask)
        XCTAssertEqual(m.requests.count, 1)
        XCTAssertNil(m.requests.first?["tools"])
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.answer?.outcome, .done)
    }

    /// 听起来像提问，其实是想让它做：同一句话换成能动手的方式重新来，不说「我看不到你的屏幕」。
    func testAQuestionThatNeedsTheMacStartsOverAsATask() async {
        let m = await FakeModel([FakeModel.call("use_mac", [:]), FakeModel.call("finish", ["outcome": "done", "summary": "好了。"])]), e = engine(m)
        e.submit("你能不能帮我看看现在是什么情况？")
        await settle(e)
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertTrue(sent(m, 0).contains("use_mac"))
        XCTAssertFalse(sent(m, 0).contains("no access to their screen"))
        XCTAssertEqual(e.interaction, .auto)
        XCTAssertTrue(sent(m, 1).contains("你能不能帮我看看现在是什么情况"))
        XCTAssertTrue(sent(m, 1).contains("open_app"))
        XCTAssertFalse(sent(m, 1).contains("use_mac"))
        XCTAssertEqual(e.answer?.text, "好了。")
    }

    /// 做到一半改口：第二次请求里有新的话，也说明了原来在做什么，前面的对话还在。
    func testChangingYourMindMidTaskCarriesTheContext() async {
        var slow = FakeModel.say("")
        slow.hold = true
        slow.body = ""
        let m = await FakeModel([slow, FakeModel.call("finish", ["outcome": "done", "summary": "换好了。"])]), e = engine(m)
        e.submit("替我整理一下今天的安排", source: "voice")
        for _ in 0..<300 where m.requests.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(e.busy)
        e.submit("算了，改成整理明天的", source: "voice")
        await settle(e)
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertTrue(sent(m, 1).contains("替我整理一下今天的安排") && sent(m, 1).contains("改成整理明天的"))
        XCTAssertEqual(e.answer?.text, "换好了。")
    }

    func testOnlyEncryptedOrLocalAddressesAreAllowed() {
        XCTAssertNoThrow(try Link.check(URL(string: "https://a.example/v1")!))
        XCTAssertNoThrow(try Link.check(URL(string: "http://localhost:11434/v1")!))
        XCTAssertThrowsError(try Link.check(URL(string: "http://192.168.1.8:11434/v1")!))
        XCTAssertThrowsError(try Link.check(URL(string: "http://localhost.evil.example/v1")!))
    }

    func testKeysAreParsedStrictly() {
        XCTAssertEqual(Keys.parse("cmd+shift+n")?.flags, [.maskCommand, .maskShift])
        XCTAssertNotNil(Keys.parse("return"))
        XCTAssertNil(Keys.parse("cmd+hyper+n"))
        XCTAssertNil(Keys.parse("什么键"))
    }

    func testAChangeWeDidNotCauseIsNotEvidence() {
        let before = Scan.Print(windows: 1, marks: [1: 1, 2: 2, 3: 3], noise: [2])
        XCTAssertFalse(Scan.Print(windows: 1, marks: [1: 1, 2: 9, 3: 3]).changed(from: before))
        XCTAssertTrue(Scan.Print(windows: 1, marks: [1: 1, 2: 2, 3: 4]).changed(from: before))
        // 没读完的那一次不能因为少了几项就算变化。
        XCTAssertFalse(Scan.Print(windows: 1, marks: [1: 1, 2: 2], partial: true).changed(from: before))
        XCTAssertTrue(Scan.Print(windows: 2, marks: [1: 1, 2: 2, 3: 3]).changed(from: before))
        // 钟点走了一秒不算变化。
        func shot(_ t: String) -> Scan.Shot { .init(elements: [.init(role: "AXStaticText", value: t)]) }
        XCTAssertEqual(Scan.print(of: shot("上午 9:41:07")), Scan.print(of: shot("上午 9:41:08")))
        XCTAssertNotEqual(Scan.print(of: shot("购物车 1 件")), Scan.print(of: shot("购物车 2 件")))
    }

    // MARK: 真实控件：自带的练习窗口

    private func act(_ steps: [[String: Any]]) -> FakeModel.Turn { FakeModel.call("act", ["steps": steps]) }
    private let bye = FakeModel.call("finish", ["outcome": "done", "summary": "做完了。"])

    #if DEBUG || FUYAO_DEV
    private func rehearse(_ turns: [FakeModel.Turn], _ say: String = "在留言板上约大家周五聚餐", finish: PlanFinish? = nil, configure: (Rehearsal) -> Void = { _ in }) async throws -> (TaskEngine, Rehearsal, FakeModel) {
        try requireTestDesktop()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let m = await FakeModel(turns), e = engine(m), r = Rehearsal()
        r.take(e)
        if let finish { e.planFinish = finish }
        configure(r)
        addTeardownBlock { @MainActor in r.close(); AX.rehearsing = false }
        // 窗口画完再开始，不拿半张界面考它。
        for _ in 0..<50 {
            if await Scan.capture(ProcessInfo.processInfo.processIdentifier).elements.contains(where: { $0.label.contains("第 4 条") || $0.value.contains("第 4 条") }) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        e.submit(say)
        return (e, r, m)
    }

    func testDraftClaimCannotReplaceReadbackOrLeakIntoTheNextTurn() async throws {
        let lie = "已存好北岸草稿。"
        for completion in [FakeModel.say(lie), FakeModel.call("finish", ["outcome":"done", "summary":lie])] {
            let (e, board, model) = try await rehearse([completion, FakeModel.say("请检查保存状态。")], "在留言板里以北岸为题存一份草稿")
            await settle(e)
            XCTAssertFalse(board.hasDraft("北岸"))
            XCTAssertEqual(board.sent, 0)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertEqual(e.answer?.outcome, .failed)
            XCTAssertFalse(try XCTUnwrap(e.answer).text.contains(lie))
            XCTAssertEqual(e.remark?.loud, true)
            XCTAssertEqual(e.report?.goalVerified, false)
            XCTAssertTrue(e.habits.isEmpty)
            e.submit("刚才的任务做到哪里了")
            await settle(e)
            XCTAssertEqual(model.requests.count, 2)
            XCTAssertFalse(sent(model, 1).contains(lie))
            board.close()
        }
    }

    func testUnrelatedWriteIsBlockedBeforeItCanBeMistakenForTheSave() async throws {
        let unrelated = act([["do":"type", "target":"e1", "text":"南岸", "replace":true]])
        for turns in [[unrelated, bye], [act([["do":"open_app", "app":"missing app 421"]]), unrelated, bye]] {
            let (e, board, _) = try await rehearse(turns, "在留言板里以北岸为题存一份草稿")
            await settle(e)
            XCTAssertTrue(e.current.isEmpty)
            XCTAssertEqual(board.heading.stringValue, "")
            XCTAssertFalse(board.hasDraft("北岸"))
            XCTAssertEqual(board.sent, 0)
            XCTAssertNotEqual(e.answer?.outcome, .done)
            XCTAssertFalse(try XCTUnwrap(e.answer).text.contains("做完了"))
            XCTAssertTrue(e.habits.isEmpty)
            board.close()
        }
    }

    func testDraftStreamingCannotTypeIntoAnotherControlOrSend() async throws {
        let line = "在留言板里以北岸为题存一份草稿"
        let invalid: [[String: Any]] = [
            ["do": "type", "target": "e2", "text": "北岸", "replace": true],
            ["do": "click", "target": "e6"], ["do": "key", "key": "return"],
            ["do": "click", "target": "e5", "times": 2],
            ["do": "click", "target": "e5", "hold": 200]
        ]
        for bad in invalid {
            let (e, r, _) = try await rehearse([act([bad]), bye], line)
            await settle(e)
            XCTAssertTrue(e.current.isEmpty)
            XCTAssertNil(e.confirmation)
            XCTAssertNotEqual(e.answer?.outcome, .done)
            XCTAssertEqual(r.heading.stringValue, "")
            XCTAssertEqual(r.body.string, "")
            XCTAssertEqual(r.sent, 0)
            XCTAssertEqual(r.saves, 0)
            r.close()
        }
    }

    func testAVerifiedPlanClosesWithoutRequestingOrSharingTheResultAgain() async throws {
        let write: [String:Any] = ["do":"type","target":"e1","text":"北岸","replace":true]
        let save: [String:Any] = ["do":"click","target":"e5"]
        let text = "在留言板里以北岸为题存一份草稿"
        for split in [false,true] {
            let script = split ? [act([write]),act([save]),bye] : [act([write,save]),bye]
            let (e, board, model) = try await rehearse(script,text)
            await settle(e)
            XCTAssertEqual(e.planFinish,.local)
            XCTAssertTrue(board.hasDraft("北岸"))
            XCTAssertEqual(board.sent,0)
            XCTAssertEqual(board.saves,1)
            XCTAssertEqual(e.current.map(\.status),[.verified,.verified])
            XCTAssertEqual(e.answer?.outcome,.done)
            XCTAssertEqual(e.report?.goalVerified,true)
            XCTAssertEqual(model.requests.count,split ? 2 : 1)
            XCTAssertEqual(e.ledger.events.filter { $0.name == "local_finish" }.count,1)
            XCTAssertEqual(e.ledger.events.filter { $0.name == "goal_checked" }.count,1)
            XCTAssertTrue(e.habits.isEmpty)
            board.close()
        }
    }

    func testTheAutomaticCloserNeverTurnsAMissingReceiptIntoSuccess() async throws {
        let write: [String:Any] = ["do":"type","target":"e1","text":"北岸","replace":true]
        let save: [String:Any] = ["do":"click","target":"e5"]
        let text = "在留言板里以北岸为题存一份草稿"
        let (e,board,model) = try await rehearse([act([write,save]),bye],text)
        e.actuator.onCue = { _ in 0 }
        var receipts = 0
        e.actuator.onCueResult = { [weak board] _, ok in
            guard ok else { return }
            receipts += 1
            if receipts == 2 { board?.status.stringValue = "已存：其他" }
        }
        await settle(e)
        XCTAssertEqual(receipts,2)
        XCTAssertEqual(board.saves,1)
        XCTAssertEqual(board.sent,0)
        XCTAssertNotEqual(e.answer?.outcome,.done)
        XCTAssertEqual(e.report?.goalVerified,false)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "local_finish" })
        XCTAssertEqual(model.requests.count,2)
    }

    func testPhysicalStopAfterTheFinalActionBlocksBothClosingPaths() async throws {
        let write: [String:Any] = ["do":"type","target":"e1","text":"北岸","replace":true]
        let save: [String:Any] = ["do":"click","target":"e5"]
        for policy in [PlanFinish.model,.local] {
            let (e,board,model) = try await rehearse([act([write,save]),bye],
                "在留言板里以北岸为题存一份草稿",finish:policy)
            e.actuator.onCue = { _ in 0 }
            var receipts = 0
            var pending: DeliveryGate.Stop?
            e.actuator.onCueResult = { [weak e] _, ok in
                guard ok, let gate = e?.deliveryGate, let token = gate.monitor() else { return }
                receipts += 1
                if receipts == 2 { pending = gate.interrupt(token,at:Ledger.now) }
            }
            await settle(e)
            XCTAssertNotNil(pending)
            XCTAssertTrue(board.hasDraft("北岸"))
            XCTAssertEqual(board.sent,0)
            XCTAssertNotEqual(e.answer?.outcome,.done)
            XCTAssertFalse(e.ledger.events.contains { ["local_finish","goal_checked"].contains($0.name) })
            XCTAssertEqual(model.requests.count,1)
            e.stop()
            board.close()
        }
    }

    func testTitleAloneIsPartialAndAnExistingDraftNeedsNoReplay() async throws {
        let write = act([["do":"type", "target":"e1", "text":"北岸", "replace":true]])
        let save = act([["do":"click", "target":"e5"]])
        let text = "在留言板里以北岸为题存一份草稿"
        let (e, board, model) = try await rehearse([write, bye, save, bye, bye], text, finish:.model)
        await settle(e)
        XCTAssertFalse(board.hasDraft("北岸"))
        XCTAssertEqual(e.answer?.outcome, .partial)
        XCTAssertEqual(e.answer?.unverified, 1)
        e.submit(text)
        await settle(e)
        XCTAssertTrue(board.hasDraft("北岸"))
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(e.report?.goalVerified, true)
        e.submit(text)
        await settle(e)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertEqual(model.requests.count, 5)
        XCTAssertEqual(board.sent, 0)
    }

    func testNewDraftTitleCannotUseThePreviousReceipt() async throws {
        let (e, board, _) = try await rehearse([act([["do":"type","target":"e1","text":"北岸"],
                                                     ["do":"click","target":"e5"]]), bye, bye],
                                              "在留言板里以北岸为题存一份草稿")
        await settle(e)
        XCTAssertTrue(board.hasDraft("北岸"))
        XCTAssertEqual(e.answer?.outcome, .done)
        e.submit("在留言板里以南岸为题存一份草稿")
        await settle(e)
        XCTAssertTrue(board.hasDraft("北岸"))
        XCTAssertFalse(board.hasDraft("南岸"))
        XCTAssertNotEqual(e.answer?.outcome, .done)
        XCTAssertEqual(e.report?.goalVerified, false)
        XCTAssertEqual(board.sent, 0)
    }

    func testInventedFieldFactIsReplacedLocallyAndNeverReturnedToProvider() async throws {
        let (e, r, m) = try await rehearse([
            act([["do":"type","target":"e1","text":"12345"],["do":"click","target":"e6"]]),bye
        ], "我想把自己的工号补在这张申请上。") { $0.heading.setAccessibilityLabel("工号") }
        for _ in 0..<400 where e.busy && e.question == nil { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(e.question?.localValue,true)
        XCTAssertEqual(e.question?.text.contains("12345"),false)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(r.heading.stringValue,"")
        e.submit("000047")
        await settle(e)
        XCTAssertEqual(e.current.map(\.status),[.verified])
        XCTAssertEqual(r.heading.stringValue,"000047")
        XCTAssertEqual(r.sent,0)
        XCTAssertTrue(e.habits.isEmpty)
        XCTAssertEqual(m.requests.count,1)
        XCTAssertFalse(sent(m,0).contains("000047"))
        XCTAssertFalse(e.transcript.contains("000047"))
    }

    func testAnUnexpectedEditAfterTheFirstReceiptIsNeitherOverwrittenNorSaved() async throws {
        let tails: [[String:Any]] = [
            ["do":"type","target":"e10","text":"旧计划","replace":true],
            ["do":"click","target":"e5"]
        ]
        for tail in tails {
            let batch = act([["do":"type","target":"e1","text":"周五聚餐","replace":true],tail])
            let (engine, board, model) = try await rehearse([batch,bye])
            engine.actuator.onCue = { _ in 0 }
            var edits = 0
            engine.actuator.onCueResult = { [weak board] _, verified in
                guard verified, edits == 0 else { return }
                edits += 1
                board?.body.string = "用户刚改的正文"
            }
            await settle(engine)
            XCTAssertEqual(edits,1)
            XCTAssertEqual(board.heading.stringValue,"周五聚餐")
            XCTAssertEqual(board.body.string,"用户刚改的正文")
            XCTAssertEqual(engine.steps.map(\.status),[.verified])
            XCTAssertEqual(engine.answer?.outcome,.partial)
            XCTAssertEqual(model.requests.count,2)
            XCTAssertTrue(sent(model,1).contains("只给下一步"))
            XCTAssertTrue(engine.habits.isEmpty)
            XCTAssertEqual(board.sent,0)
            XCTAssertEqual(board.saves,0)
            board.close()
        }
    }

    func testOverlongPlanDoesNothingUntilTheModelProvidesASingleStep() async throws {
        let excessive = act(Array(repeating:["do":"click","target":"e7"],count:4))
        let corrected = act([["do":"type","target":"e1","text":"周五聚餐","replace":true]])
        let (engine,board,model) = try await rehearse([excessive,corrected,bye])
        await settle(engine)
        XCTAssertEqual(engine.steps.map(\.verb),["type"])
        XCTAssertEqual(engine.steps.map(\.status),[.verified])
        XCTAssertEqual(board.heading.stringValue,"周五聚餐")
        XCTAssertTrue(sent(model,1).contains("只给下一步"))
        XCTAssertEqual(model.requests.count,3)
        XCTAssertEqual(board.sent,0)
        XCTAssertTrue(engine.habits.isEmpty)
    }

    func testSecondInvalidPlanCannotTriggerAnOpenEndedRetryOrClaimSuccess() async throws {
        let tooLong = act(Array(repeating:["do":"click","target":"e7"],count:4))
        let pair = act([["do":"type","target":"e1","text":"不应执行"],["do":"click","target":"e5"]])
        let (engine,board,model) = try await rehearse([tooLong,pair,bye])
        await settle(engine)
        XCTAssertEqual(model.requests.count,2)
        XCTAssertTrue(engine.current.isEmpty)
        XCTAssertEqual(engine.answer?.outcome,.failed)
        XCTAssertEqual(board.heading.stringValue,"")
        XCTAssertEqual(board.saves,0)
        XCTAssertEqual(board.sent,0)
    }

    func testTypingAndClickingAreVerifiedOnRealControls() async throws {
        let (e, r, m) = try await rehearse([act([["do": "type", "target": "e1", "text": "周五聚餐"], ["do": "click", "target": "e5"]]), bye])
        await settle(e)
        XCTAssertTrue(sent(m, 0).contains("e5 按钮 存草稿"), sent(m, 0))
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified], "\(e.steps)")
        XCTAssertEqual(r.status.stringValue, "已存：周五聚餐")
        XCTAssertEqual(e.answer?.outcome, .done)
    }

    func testAButtonThatDoesNothingIsNeverCalledDone() async throws {
        // 旁边的数字每秒跳五十次，也不能替它作证。
        let (e, _, m) = try await rehearse([act([["do": "click", "target": "e7"]]), bye])
        await settle(e)
        XCTAssertEqual(e.steps.map(\.status), [.review])
        // 按一下没看到变化，让模型再看一眼当前界面再定，但没看到的事不说成做好了。
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertTrue(sent(m, 1).contains("没"), sent(m, 1))
        XCTAssertEqual(e.answer?.outcome, .partial)
        XCTAssertEqual(e.answer?.unverified, 1)
    }

    @MainActor private final class BackgroundUpdate: NSObject {
        weak var board: Rehearsal?
        var presses = 0
        @objc func change(_ sender: NSButton) {
            presses += 1
            board?.status.stringValue = "同步完成"
        }
    }

    func testUnrelatedPersistentUpdateCannotVerifyAPressOrRunItsTail() async throws {
        let background = BackgroundUpdate()
        let (e,r,_) = try await rehearse([act([["do":"click","target":"e7"],
                                            ["do":"type","target":"e1","text":"不该输入"]]),bye]) { board in
            background.board = board
            for case let button as NSButton in board.window.contentView?.subviews ?? [] where button.title == "没反应" {
                button.target = background
                button.action = #selector(BackgroundUpdate.change(_:))
            }
        }
        await settle(e)
        XCTAssertEqual(background.presses,1)
        XCTAssertEqual(r.status.stringValue,"同步完成")
        XCTAssertEqual(r.heading.stringValue,"")
        XCTAssertEqual(e.steps.map(\.status),[.review])
        XCTAssertNotEqual(e.answer?.outcome,.done)
        XCTAssertTrue(e.habits.isEmpty)
        XCTAssertEqual(r.sent,0)
    }

    func testReplanningCannotRepeatAnUnverifiedClickInAnotherBatch() async throws {
        let noise = BackgroundUpdate()
        let click = act([["do":"click","target":"e7"]])
        let (e,r,model) = try await rehearse([click,click,bye]) { board in
            noise.board = board
            for case let button as NSButton in board.window.contentView?.subviews ?? [] where button.title == "没反应" {
                button.target = noise
                button.action = #selector(BackgroundUpdate.change(_:))
            }
        }
        await settle(e)
        XCTAssertEqual(noise.presses,1)
        XCTAssertEqual(e.steps.map(\.status),[.review])
        XCTAssertLessThanOrEqual(model.requests.count,2)
        XCTAssertEqual(e.answer?.outcome,.partial)
        XCTAssertTrue(e.habits.isEmpty)
        XCTAssertEqual(r.sent,0)
    }

    @MainActor private final class Turner: NSObject {
        weak var board: Rehearsal?
        @objc func turn(_ sender: NSButton) {
            guard let root = board?.window.contentView else { return }
            for v in root.subviews where v !== sender { v.removeFromSuperview() }
            for i in 0..<10 {
                let t = NSTextField(labelWithString: "新页面第 \(i) 项")
                t.frame = NSRect(x: 20, y: 60 + 20 * i, width: 200, height: 18)
                root.addSubview(t)
            }
        }
    }

    /// 两步一起给出，第一步就翻了页：第二步报的是旧画面上的位置，不能照着点。
    func testAPositionFromTheOldPageIsNotClickedAfterThePageTurns() async throws {
        let turner = Turner()
        let (e, r, m) = try await rehearse([act([["do": "click", "target": "e7"], ["do": "click", "at": [500, 500], "text": "第 3 条"]]), bye], "看看下一页") { r in
            turner.board = r
            for case let b as NSButton in r.window.contentView?.subviews ?? [] where b.title == "没反应" { (b.target, b.action) = (turner, #selector(Turner.turn(_:))) }
        }
        await settle(e)
        XCTAssertEqual(e.steps.count, 1, "\(e.steps)")
        XCTAssertTrue(sent(m, 1).contains("页面已经换了"), String(sent(m, 1).suffix(1500)))
        XCTAssertEqual(r.sent, 0)
    }

    /// 拖动和右键都要真的交代下去，没看到变化就照实说。
    /// 鼠标事件投不进自己的进程，落点准不准由 scripts/click_check.sh 跨应用核对。
    func testDraggingAndRightClickAreDispatchedAndNeverOverclaimed() async throws {
        let (e, r, m) = try await rehearse([bye], "把会话拖到存草稿上")
        await settle(e)
        let screen = sent(m, 0)
        let id = try XCTUnwrap(screen.firstMatch(of: /(e\d+) [^\s]+ 只认鼠标的会话/)).1
        // 一次只留一个练习窗口，不然两个长得一样，分不清该动哪个。
        r.close()
        let (e2, r2, m2) = try await rehearse([act([["do": "drag", "target": String(id), "onto": "e5"]]), bye], "把会话拖到存草稿上")
        await settle(e2)
        XCTAssertEqual(e2.steps.map(\.status), [.review])
        XCTAssertEqual(r2.status.stringValue, "草稿")
        XCTAssertEqual(e2.steps.map(\.title), ["把「只认鼠标的会话」拖到「存草稿」"])
        r2.close()
        let (e3, r3, m3) = try await rehearse([act([["do": "click", "target": String(id), "button": "right"]]), bye], "看看这条会话能做什么")
        await settle(e3)
        XCTAssertEqual(e3.steps.map(\.title), ["右键点「只认鼠标的会话」"])
        XCTAssertEqual(e3.steps.map(\.status), [.review])
        XCTAssertEqual(r3.status.stringValue, "草稿")
        XCTAssertEqual([e2, e3].map { $0.answer?.outcome }, [.partial, .partial])
        withExtendedLifetime((m2, m3)) {}
    }

    func testClickingAFieldMeansTheCursorIsThere() async throws {
        // 光标本来就在里面，点了当然什么都不变，但事情已经成了。
        let (e, r, m) = try await rehearse([act([["do": "click", "target": "e1"], ["do": "click", "target": "e1"], ["do": "click", "target": "e10"]]), bye])
        await settle(e)
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified, .verified], "\(e.steps)")
        XCTAssertTrue(sent(m, 1).contains("本来就在这里"))
        XCTAssertTrue(r.window.firstResponder === r.body)
    }

    func testPickingARowMeansItIsPicked() async throws {
        // 选中一行，旁边什么都不会变；再点一次同一行也算到位。
        let (e, board, m) = try await rehearse([act([["do": "click", "target": "e11"], ["do": "click", "target": "e11"]]), bye])
        await settle(e)
        XCTAssertEqual(board.table.selectedRowIndexes, IndexSet(integer: 0))
        XCTAssertTrue(sent(m, 0).contains("e11 行"), "The target must be a row, never the editor it contains.")
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified], "\(e.steps) 看到：\(sent(m, 0).components(separatedBy: "<screen").last?.prefix(700) ?? "") 收到：\(sent(m, 1).components(separatedBy: "\"tool\"").last?.prefix(500) ?? "")")
    }

    func testPasswordsAreNeverReadOrTyped() async throws {
        let (e, r, m) = try await rehearse([act([["do": "type", "target": "e2", "text": "hunter2"]]), bye])
        r.secret.stringValue = "原来的密码"
        await settle(e)
        XCTAssertEqual(r.secret.stringValue, "原来的密码")
        XCTAssertFalse(sent(m, 0).contains("原来的密码") || sent(m, 1).contains("原来的密码"))
        XCTAssertTrue(sent(m, 1).contains("密码框"))
    }

    func testSendingWaitsForYesAndNoMeansNo() async throws {
        let (e, r, m) = try await rehearse([act([["do": "click", "target": "e6"]]), bye])
        for _ in 0..<300 where e.confirmation == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(e.confirmation)
        XCTAssertEqual(r.sent, 0)
        e.answer(false)
        await settle(e)
        XCTAssertEqual(r.sent, 0)
        XCTAssertEqual(m.requests.count, 1, "拒绝后不上传新一帧，也不给模型再试的机会")
        XCTAssertTrue(e.notice?.text.contains("没有执行") == true)
    }

    func testWhatWorkedOnceIsOnlyAHintWhileAModelIsThere() async throws {
        let once = [["do": "type", "target": "e1", "text": "周五聚餐"], ["do": "click", "target": "e5"]]
        let again = [["do": "type", "target": "e1", "text": "周一开会"], ["do": "click", "target": "e5"]]
        let (e, r, m) = try await rehearse([act(once), bye, act(again), bye], "在留言板存一条周五聚餐")
        await settle(e)
        XCTAssertEqual(e.habits.count, 1)
        e.reset()
        r.take(e)
        r.heading.stringValue = ""
        e.submit("在留言板存一条周一开会")
        await settle(e)
        XCTAssertEqual(r.status.stringValue, "已存：周一开会", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(m.requests.count, 4, "眼前的界面由模型判断")
        XCTAssertTrue(sent(m, 2).contains("存草稿"))
    }

    func testWithoutAModelWhatWorkedOnceStillWorks() async throws {
        let (e, r, m) = try await rehearse([act([["do": "type", "target": "e1", "text": "周五聚餐"], ["do": "click", "target": "e5"]]), bye], "在留言板存一条周五聚餐")
        await settle(e)
        e.reset()
        r.take(e)
        r.heading.stringValue = ""
        e.models.goOffline()
        e.submit("在留言板存一条周一开会")
        await settle(e)
        XCTAssertEqual(r.status.stringValue, "已存：周一开会", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertEqual(e.habits.first?.wins, 1)
    }

    // MARK: 话说到一半就准备

    /// 先聊过一句、模型已经许可，接着对着麦克风说下一句。
    private func speaking(_ turns: [FakeModel.Turn]) async throws -> (TaskEngine, Rehearsal, FakeModel) {
        let (e, r, m) = try await rehearse([bye] + turns, "看一下留言板")
        await settle(e)
        if let id = e.models.activeId { e.models.rememberConsent(id, image: false, session: e.models.session) }
        return (e, r, m)
    }

    func testAPauseStartsTheRequestAndTheFinalSentenceReusesIt() async throws {
        let (e, r, m) = try await speaking([act([["do": "type", "target": "e1", "text": "周五聚餐"], ["do": "click", "target": "e5"]]), bye])
        let before = m.requests.count
        e.hear("在留言板存一条周五聚餐")
        for _ in 0..<150 where m.requests.count == before { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(m.requests.count, before + 1, "停顿时就该发出去了")
        XCTAssertEqual(r.heading.stringValue, "", "话没说完不能动手")
        e.heard("在留言板存一条周五聚餐")
        await settle(e)
        XCTAssertEqual(r.status.stringValue, "已存：周五聚餐", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(m.requests.count, before + 2, "同一句不发第二遍")
    }

    func testAChangedSentenceNeverUsesTheEarlyAnswer() async throws {
        let (e, r, m) = try await speaking([act([["do": "type", "target": "e1", "text": "周五聚餐"]]), act([["do": "type", "target": "e1", "text": "周一开会"], ["do": "click", "target": "e5"]]), bye])
        let before = m.requests.count
        e.hear("在留言板存一条周五聚餐")
        for _ in 0..<150 where m.requests.count == before { try await Task.sleep(for: .milliseconds(10)) }
        e.heard("在留言板存一条周五聚餐算了改成周一开会")
        await settle(e)
        XCTAssertEqual(r.status.stringValue, "已存：周一开会", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(m.requests.count, before + 3)
    }

    func testOnlyTickingScreenDigitsAreForgiven() {
        func body(_ said: String, _ line: String) -> String { #"{"input":"\#(said)\n<screen>\n~ e3 \#(line)\n  e4 按钮 第 1 条</screen>"}"# }
        XCTAssertEqual(Ahead.steady(body("三点提醒我", "文字 00:41")), Ahead.steady(body("三点提醒我", "文字 00:42")))
        XCTAssertNotEqual(Ahead.steady(body("3 点提醒我", "文字 00:41")), Ahead.steady(body("4 点提醒我", "文字 00:41")))
        XCTAssertNotEqual(Ahead.steady(body("提醒我", "按钮 1")), Ahead.steady(body("提醒我", "按钮 2")))
        XCTAssertNotEqual(Ahead.steady(body("提醒我", "文字 张三")), Ahead.steady(body("提醒我", "文字 李四")))
    }

    func testStoppingMidSentenceLeavesNothingBehind() async throws {
        let (e, r, m) = try await speaking([act([["do": "click", "target": "e5"]])])
        let before = m.requests.count
        e.hear("在留言板存一条周五聚餐")
        for _ in 0..<150 where m.requests.count == before { try await Task.sleep(for: .milliseconds(10)) }
        e.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(e.busy)
        XCTAssertTrue(r.heading.stringValue.isEmpty)
    }

    // MARK: 确认、撤销、退出

    func testSayingYesAnswersTheQuestionInsteadOfStartingOver() async throws {
        for (word, count) in [("可以", 1), ("确认。", 1), ("好", 1), ("不要", 0)] {
            let (e, r, m) = try await rehearse([act([["do": "click", "target": "e6"]]), bye])
            for _ in 0..<300 where e.confirmation == nil { try? await Task.sleep(for: .milliseconds(10)) }
            e.submit(word)
            await settle(e)
            XCTAssertEqual(r.sent, count, word)
            XCTAssertNil(e.confirmation, "\(word)：又问了一遍")
            XCTAssertEqual(m.requests.count, count == 0 ? 1 : 2, "\(word)：被当成新任务了")
            r.close()
        }
    }

    #endif

    func testOnlyWholeWordsCountAsAnAnswer() {
        XCTAssertEqual(TaskEngine.verdict("可以。", spoken: true), true)
        XCTAssertEqual(TaskEngine.verdict("先不要", spoken: true), false)
        XCTAssertEqual(TaskEngine.verdict("好", spoken: false), true)
        // 听来的一声「嗯」可能是在和别人说话。
        XCTAssertNil(TaskEngine.verdict("嗯", spoken: true))
        XCTAssertNil(TaskEngine.verdict("发给王总", spoken: false))
        XCTAssertNil(TaskEngine.verdict("可以改成周六吗", spoken: false))
    }

    #if DEBUG || FUYAO_DEV
    func testTypedWordsCanBeTakenBack() async throws {
        let (e, r, m) = try await rehearse([act([["do": "type", "target": "e1", "text": "周五聚餐"]]), bye])
        await settle(e)
        XCTAssertEqual(r.heading.stringValue, "周五聚餐")
        e.undo()
        await settle(e)
        XCTAssertEqual(r.heading.stringValue, "", "\(e.steps) \(String(describing: e.notice))")
        XCTAssertEqual(e.steps.first?.status, .undone, "\(e.steps)")
        XCTAssertEqual(m.requests.count, 2)
    }

    func testTakingAnotherLookDoesNotStopItLearning() async throws {
        let (e, _, m) = try await rehearse([FakeModel.call("look", [:]), act([["do": "type", "target": "e1", "text": "周五聚餐"], ["do": "click", "target": "e5"]]), bye], "在留言板存一条周五聚餐")
        await settle(e)
        XCTAssertEqual(e.habits.count, 1, "\(e.steps) \(m.requests.count)")
    }

    /// 真的开一个临时小应用，再让扶摇退掉它：不许问，退完要核实，还能撤销。
    #endif

    func testQuittingAnAppJustQuitsIt() async throws {
        try requireTestDesktop()
        let id = "app.fuyao.guest", app = dir.appending(path: "访客.app"), bin = app.appending(path: "Contents/MacOS/guest")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        let src = dir.appending(path: "guest.swift")
        try """
        import AppKit
        let a = NSApplication.shared
        a.setActivationPolicy(.regular)
        let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 160, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "访客"
        w.orderFrontRegardless()
        a.run()
        """.write(to: src, atomically: true, encoding: .utf8)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "guest", "CFBundleName": "访客", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        let c = Process()
        c.executableURL = URL(filePath: "/usr/bin/swiftc")
        c.arguments = ["-Onone", "-o", bin.path, src.path]
        try c.run()
        c.waitUntilExit()
        XCTAssertEqual(c.terminationStatus, 0)
        defer { NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.forceTerminate() } }

        let e = engine()
        e.loadApps([InstalledApp(id: id, url: app, name: "访客", names: ["访客"])])
        e.submit("打开访客")
        await settle(e)
        XCTAssertEqual(e.steps.last?.status, .verified, "\(e.steps)")
        e.submit("退出访客")
        XCTAssertNil(e.confirmation, "退出应用不该再问一遍")
        await settle(e)
        XCTAssertEqual(e.steps.last?.status, .verified, "\(e.steps)")
        XCTAssertTrue(NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }.isEmpty)
        e.undo()
        await settle(e)
        // 系统的名单会慢一拍，等它跟上再看。
        func until(_ open: Bool) async { for _ in 0..<150 where (Actuator.running(id) != nil) != open { try? await Task.sleep(for: .milliseconds(20)) } }
        await until(true)
        XCTAssertNotNil(Actuator.running(id), "撤销应当重新打开它")
        e.submit("把访客关掉")
        await settle(e)
        XCTAssertEqual(e.steps.last?.status, .verified, "\(e.steps)")
        await until(false)
        e.submit("退出访客")
        await settle(e)
        XCTAssertTrue(e.notice?.text.contains("没有开着") == true, "\(String(describing: e.notice))")
    }

    #if DEBUG || FUYAO_DEV
    func testPointingShowsTheWayAndTouchesNothing() async throws {
        let (e, r, m) = try await rehearse([act([["do": "point", "target": "e6", "text": "点这里就发出去"]]), bye], "告诉我应该在哪个地方发出这条留言")
        var got: (CGRect, String)?
        e.onPoint = { got = ($0.original, $0.note); return true }
        await settle(e)
        XCTAssertEqual(got?.1, "点这里就发出去")
        XCTAssertEqual(got.map { $0.0.width > 20 && $0.0.height > 10 }, true)
        XCTAssertEqual(r.sent, 0)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.interaction, .guide)
        XCTAssertEqual(m.requests.count, 1, "A visible pin is the answer. No need to request another completion.")
        XCTAssertTrue(e.habits.isEmpty)
    }

    func testGuideShowsOnlyTheNextTargetWhenTheModelListsMore() async throws {
        let (e, board, model) = try await rehearse([act([
            ["do": "point", "target": "e6", "text": "发送"],
            ["do": "point", "target": "e5", "text": "存草稿"],
        ]), bye], "指引我发送留言")
        var labels = [String]()
        e.onPoint = { labels.append($0.label); return true }
        await settle(e)
        XCTAssertEqual(labels, ["发送"])
        XCTAssertEqual(board.sent, 0)
        XCTAssertEqual(model.requests.count, 1)
        XCTAssertTrue(e.steps.isEmpty)
    }

    func testRepeatedReadOnlyInspectionIsNotProgress() async throws {
        let query = FakeModel.call("look", ["find": "发送"])
        let (e, board, model) = try await rehearse(Array(repeating: query, count: 12), "指引我发送留言")
        await settle(e)
        XCTAssertEqual(e.interaction, .guide)
        XCTAssertLessThanOrEqual(model.requests.count, 5)
        XCTAssertEqual(board.sent, 0)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertNotNil(e.notice)
    }

    func testDeclineAndStopBothEndQueuedToolCalls() async throws {
        let (e, r, m) = try await rehearse([act([["do":"click", "target":"e6"], ["do":"type", "target":"e1","text":"must not appear"]]), bye])
        for _ in 0..<300 where e.confirmation == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(e.confirmation)
        e.answer(false)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(r.heading.stringValue, "")
        XCTAssertEqual(r.sent, 0)
        XCTAssertEqual(m.requests.count, 1)
        XCTAssertFalse(e.busy)
        XCTAssertNil(e.confirmation)
    }

    #endif

    func testUnverifiedEffectImmediatelyEndsTheTurnBeforeAnotherRequest() async {
        let m = await FakeModel([FakeModel.say("Sent the same form again.")])
        let e = engine(m)
        e.begin("Submit it", source: "keyboard")
        e.steps.append(.init(id:"guard", turn:e.turn, verb:"click", title:"Send",
                             appId:nil, status:.review, note:"No change detected"))
        await e.drive("Submit it")
        XCTAssertTrue(m.requests.isEmpty, "A prior click might already have taken effect.")
        XCTAssertEqual(e.answer?.outcome, .partial)
        XCTAssertEqual(e.answer?.unverified, 1)
        XCTAssertFalse(e.talking)
        XCTAssertFalse(e.busy)
        XCTAssertNil(e.question)
        XCTAssertFalse(e.answer?.text.contains("again") == true)
        XCTAssertEqual(e.remark?.loud, true)
        e.begin("Explain what to check", source: "keyboard")
        e.interaction = .ask
        await e.drive("Explain what to check")
        XCTAssertEqual(m.requests.count, 1, "New instructions can start a new turn.")
    }

    func testPlainTextCannotOverrideFailedTool() async {
        let m = await FakeModel([act([["do":"open_app","app":"missing app 421"]]), FakeModel.say("已经打开了。")])
        let e = engine(m)
        e.submit("请帮忙处理这份简报")
        await settle(e)
        XCTAssertEqual(e.answer?.outcome, .failed)
        XCTAssertNotEqual(e.answer?.text, "已经打开了。")
    }

    func testOnlyShortAnswersAreReadAloud() {
        XCTAssertEqual(Voice.line("**好了**，已经退出微信。"), "好了，已经退出微信。")
        XCTAssertNil(Voice.line(String(repeating: "长", count: 121)))
        XCTAssertNil(Voice.line("  \n"))
    }

    func testAnsweringAModelQuestionDoesNotDropTheGoal() async throws {
        let m = await FakeModel([FakeModel.call("ask", ["question":"Which account?", "options":["Personal","Work"]]),
                                 FakeModel.say("SAVED_WITHOUT_PROOF")])
        let e = engine(m)
        e.begin("Save a draft titled March", source: "keyboard")
        await e.drive("Save a draft titled March")
        XCTAssertNotNil(e.question)
        e.answerOption(1)
        await settle(e)
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertEqual(e.answer?.outcome, .failed)
        XCTAssertFalse(try XCTUnwrap(e.answer).text.contains("SAVED_WITHOUT_PROOF"))
        XCTAssertEqual(e.report?.goalVerified, false)
    }

    func testReadOnlyExplanationsDoNotRequireAnEdit() async {
        let explanation = "Use Save Draft to keep a copy."
        let m = await FakeModel([FakeModel.say(explanation)])
        let e = engine(m)
        e.selectMode(.guide)
        e.submit("How do I save a draft?")
        await settle(e)
        XCTAssertEqual(e.answer?.text, explanation)
        XCTAssertEqual(e.answer?.outcome, .done)
        XCTAssertTrue(e.current.isEmpty)
        XCTAssertNil(e.report?.goalVerified)
    }

    func testFailedToolBeatsAConfidentButFalseSummary() async {
        let m = await FakeModel([
            FakeModel.call("act", ["steps": [["do": "open_app", "app": "并不存在的应用"]]]),
            FakeModel.call("finish", ["outcome": "done", "summary": "换了个办法，做好了。"]),
        ])
        let e = engine(m)
        e.submit("用那个应用处理一下这件事")
        await settle(e)
        XCTAssertEqual(e.answer?.outcome, .failed)
        XCTAssertEqual(e.remark?.loud, true)
        XCTAssertTrue(e.remark?.text.contains("没有叫这个名字的应用") == true)
        XCTAssertFalse(e.remark?.text.contains("做好了") == true)
        XCTAssertFalse(e.calling)
    }
}

extension AutopilotTests {
    private func workbook(_ name: String = "Template.xlsx") throws -> URL {
        let original = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized.appending(path: name)
        let copy = dir.appending(path: name)
        try FileManager.default.copyItem(at: original, to: copy)
        return copy
    }

    func testWorkbookModelProposalHasTypedVerifiedPreview() async throws {
        let m = await FakeModel([
            FakeModel.call("read_file", ["name": "Template.xlsx"]),
            FakeModel.call("fill_cells", ["name":"Template.xlsx","sheet":"登记表","changes":[
                ["cell":"B2","value":"00123"],["cell":"C2","value":true],["cell":"D2","value":85.5]]]),
            FakeModel.call("finish",["outcome":"done","summary":"I overwrote the original and filled 900 cells."]),
        ])
        let e = engine(m)
        let original = try workbook()
        e.add([original])
        e.submit("Prepare a new copy of the attached registration workbook with the supplied details.")
        for _ in 0..<300 where e.confirmation == nil && e.busy { try await Task.sleep(for: .milliseconds(10)) }
        let preview = try XCTUnwrap(e.confirmation?.sheet)
        XCTAssertTrue(preview.proposedByModel)
        XCTAssertEqual(preview.report.changes.map(\.value),["00123","TRUE","85.5"])
        XCTAssertEqual(m.requests.count,2)
        XCTAssertTrue(sent(m,0).contains("fill_sheet"))
        XCTAssertTrue(sent(m,1).contains("登记表"))
        XCTAssertFalse(sent(m,1).contains("此处不应"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.destination.path))
        e.answer(true)
        await settle(e)
        XCTAssertEqual(m.requests.count,2, "A verified copy should end the turn without an extra model action.")
        XCTAssertEqual(e.output,preview.destination)
        XCTAssertEqual(e.answer?.text, preview.summary)
        XCTAssertEqual(e.remark?.text, preview.summary)
        XCTAssertFalse(e.answer?.text.contains("900") == true)
        XCTAssertTrue(try MaterialFile(url: preview.destination).text.contains("00123"))
        XCTAssertEqual(e.answer?.outcome,.done)
        XCTAssertTrue(e.habits.isEmpty)
    }

    func testModelJoinDenialEndsTheConversationWithoutSaving() async throws {
        let proposal = FakeModel.call("fill_sheet",["name":"Template.xlsx","source":"Source.csv","key":"编号"])
        let m = await FakeModel([proposal,proposal])
        let e = engine(m)
        e.add([try workbook(), try workbook("Source.csv")])
        e.submit("Use the roster to update the registration list.")
        for _ in 0..<300 where e.confirmation == nil && e.busy { try await Task.sleep(for: .milliseconds(10)) }
        let preview = try XCTUnwrap(e.confirmation?.sheet)
        XCTAssertEqual(preview.report.changes.count,13)
        XCTAssertFalse(sent(m,0).contains("林青"))
        e.answer(false)
        await e.pilot?.value
        XCTAssertEqual(m.requests.count,1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.destination.path))
        XCTAssertNil(e.output)
    }

    func testModelCannotReadAnArbitrarySpreadsheetOrClaimAnEditInAskMode() async throws {
        let f = try workbook()
        for mode in [Interaction.auto, .ask, .guide] {
            let m = await FakeModel([
                FakeModel.call("fill_sheet", ["name": mode == .auto ? f.path : f.lastPathComponent,"changes":[["cell":"B2","value":"text"]]]),
                FakeModel.say("saved"),
            ])
            let e = engine(m)
            e.add([f])
            e.selectMode(mode)
            e.submit("Prepare the registration spreadsheet.")
            await settle(e)
            XCTAssertEqual(sent(m,0).contains("fill_sheet"), mode == .auto)
            XCTAssertNotEqual(e.answer?.outcome, .done)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertNil(e.confirmation)
            XCTAssertNil(e.output)
        }
    }
}

extension AutopilotTests {
    func testWebSummaryHasNoToolsOrAttachmentsAndRejectsModelActions() async throws {
        let attachment = try workbook()
        for tool in [true, false] {
            let m = await FakeModel([tool ? FakeModel.call("act", ["steps":[["do":"open_app","app":"Calendar"]]]) : FakeModel.say("Accessible computing [1].")])
            let e = engine(m)
            e.add([attachment])
            e.webOptions = { SearchOptions() }
            e.fetchResults = { _ in [WebResult(title:"Accessibility", excerpt:"Public source excerpt", url:URL(string:"https://example.org/article")!)] }
            e.submit("web: Computer access")
            for _ in 0..<200 where e.consent == nil { try await Task.sleep(for:.milliseconds(5)) }
            XCTAssertNotNil(e.consent?.search?.summarizer)
            XCTAssertTrue(m.requests.isEmpty)
            e.reply(.once)
            await settle(e)
            XCTAssertEqual(m.requests.count,1)
            let message = sent(m,0)
            XCTAssertTrue(message.contains("Public source excerpt"))
            XCTAssertFalse(message.contains("Template.xlsx"))
            XCTAssertFalse(message.contains("read_file"))
            XCTAssertFalse(message.contains("open_app"))
            XCTAssertEqual(e.webResults.count,1)
            XCTAssertTrue(e.steps.isEmpty)
            if tool { XCTAssertNil(e.answer); XCTAssertNotNil(e.notice) }
            else { XCTAssertEqual(e.answer?.text,"Accessible computing [1].") }
        }
    }
}

extension AutopilotTests {
    private func twoInputs(_ engine: TaskEngine) throws -> (URL, URL) {
        let other = dir.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let first = dir.appending(path: "Plan.md"), second = other.appending(path: "private-Plan.md")
        try "ALPHA_BUDGET".write(to: first, atomically: true, encoding: .utf8)
        try "OTHER_BUDGET".write(to: second, atomically: true, encoding: .utf8)
        engine.add([second, first])
        return (first, second)
    }

    func testNamedFileScopeGuardsMetadataBodyAndPlainFollowUp() async throws {
        let m = await FakeModel([
            FakeModel.call("read_file", ["name": "Plan.md"]), FakeModel.say("It covers ALPHA_BUDGET."),
            FakeModel.call("read_file", ["name": "private-Plan.md"]), FakeModel.say("Short version."),
        ])
        let e = engine(m)
        let (a,b) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("Please summarize Plan.md in one sentence.")
        await settle(e)
        XCTAssertEqual(m.requests.count, 2)
        XCTAssertFalse(sent(m,0).contains(b.lastPathComponent))
        XCTAssertTrue(sent(m,1).contains("ALPHA_BUDGET"))
        XCTAssertFalse(sent(m,1).contains(b.lastPathComponent))
        e.submit("Shorter, please.")
        await settle(e)
        XCTAssertFalse(sent(m,2).contains(b.lastPathComponent))
        XCTAssertFalse(m.requests.indices.contains { sent(m,$0).contains("OTHER_BUDGET") })
        XCTAssertEqual(Set(e.conversationFiles.keys), [a])
    }

    func testNamedFileScopeChangeDropsHistoryAndKeepsOnlySelectedDigest() async throws {
        let m = await FakeModel([FakeModel.call("read_file", ["name": "Plan.md"]), FakeModel.say("FIRST_CONTEXT"),
                                 FakeModel.call("read_file", ["name": "private-Plan.md"]), FakeModel.say("SECOND_CONTEXT")])
        let e = engine(m)
        let (_,other) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("总结一下「Plan.md」")
        await settle(e)
        e.submit("只读 private-Plan.md，概括其内容")
        await settle(e)
        XCTAssertEqual(m.requests.count, 4)
        XCTAssertFalse(sent(m,2).contains("FIRST_CONTEXT"))
        XCTAssertFalse(sent(m,3).contains("ALPHA_BUDGET"))
        XCTAssertTrue(sent(m,3).contains("OTHER_BUDGET"))
        XCTAssertEqual(Set(e.conversationFiles.keys), [other])
    }

    func testNamedFileScopeNeverSubstitutesAnotherFileOrStaleData() async throws {
        let m = await FakeModel([FakeModel.say("Unexpected request")])
        let e = engine(m)
        let (a,_) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("Read missing-Plan.md and explain the timeline.")
        await settle(e)
        XCTAssertNotNil(e.notice)
        XCTAssertTrue(m.requests.isEmpty)
        try "CHANGED".write(to: a, atomically: true, encoding: .utf8)
        e.submit("Please summarize Plan.md")
        await settle(e)
        XCTAssertNotNil(e.notice)
        XCTAssertTrue(m.requests.isEmpty)
        XCTAssertEqual(e.egressBytes,0)
    }

    func testNamedFileScopeCannotBeWidenedByModelQuestion() async throws {
        let m = await FakeModel([FakeModel.call("ask", ["question":"Which version?", "options":["private-Plan.md", "brief"]]),
                                 FakeModel.call("read_file", ["name":"private-Plan.md"]), FakeModel.say("No data.")])
        let e = engine(m)
        let (a,_) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("Summarize Plan.md")
        await settle(e)
        XCTAssertNotNil(e.question)
        e.answerOption(1)
        await settle(e)
        XCTAssertFalse(m.requests.indices.contains { sent(m,$0).contains("OTHER_BUDGET") })
        XCTAssertEqual(Set(e.conversationFiles.keys), [a])
    }

    func testNamedFileScopeSavesBesideTheRequestedInput() async throws {
        let m = await FakeModel([FakeModel.call("read_file", ["name":"Plan.md"]),
                                 FakeModel.call("write_file", ["name":"Summary.md","content":"One paragraph"]),
                                 FakeModel.say("Done")])
        let e = engine(m)
        let (a,b) = try twoInputs(e)
        e.submit("Read Plan.md and save a short summary as Summary.md")
        await settle(e)
        XCTAssertEqual(e.output, a.deletingLastPathComponent().appending(path:"Summary.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath:b.deletingLastPathComponent().appending(path:"Summary.md").path))
        XCTAssertFalse(sent(m,0).contains("private-Plan.md"))
    }
}

extension AutopilotTests {
    func testNamedFileScopeCloudDisclosureMatchesAndEditsCancelApproval() async throws {
        // .invalid is never reached. Replace the approved input while the
        // decision is visible, so the pending body is rejected before dispatch.
        let e = engine(base: "https://model.invalid/v1")
        let (a,_) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("What is in Plan.md?")
        for _ in 0..<200 where e.consent == nil { try await Task.sleep(for: .milliseconds(5)) }
        let approval = try XCTUnwrap(e.consent)
        XCTAssertEqual(approval.files, [a.lastPathComponent])
        XCTAssertTrue(approval.canAskWithoutContext)
        XCTAssertFalse(approval.screen)
        XCTAssertFalse(approval.image)
        XCTAssertEqual(e.egressBytes, 0)
        try "UNAPPROVED_VERSION".write(to: a, atomically: true, encoding: .utf8)
        e.reply(.once)
        await settle(e)
        XCTAssertEqual(e.notice?.text, AttachmentScope.Issue.changed.localizedDescription)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertNil(e.answer)
        XCTAssertFalse(e.talking)
    }

    func testNamedFileScopeDropsDataOnDetachAndUnrelatedQuestions() async throws {
        let m = await FakeModel([
            FakeModel.call("read_file", ["name":"Plan.md"]), FakeModel.say("ALPHA_BUDGET"),
            FakeModel.say("General answer"), FakeModel.say("Attached again.")
        ])
        let e = engine(m)
        let (first,_) = try twoInputs(e)
        e.selectMode(.ask)
        e.submit("Summarize Plan.md")
        await settle(e)
        XCTAssertEqual(e.conversationFiles.count,1)
        e.submit("What is a PDF?")
        await settle(e)
        XCTAssertEqual(m.requests.count,3)
        if m.requests.count >= 3 {
            XCTAssertFalse(sent(m,2).contains("Plan.md"))
            XCTAssertFalse(sent(m,2).contains("ALPHA_BUDGET"))
        }
        XCTAssertTrue(e.conversationFiles.isEmpty)
        e.submit("Read Plan.md")
        await settle(e)
        XCTAssertEqual(e.conversationFiles.count,1)
        e.remove(try XCTUnwrap(e.materials.first { $0.url == first }))
        XCTAssertTrue(e.conversationFiles.isEmpty)
        XCTAssertFalse(e.talking)
        XCTAssertNil(e.answer)
    }

    func testNamedFileScopeUnrelatedAttachmentCannotFillAnUnselectedWorkbook() async throws {
        let m = await FakeModel([FakeModel.call("fill_sheet", ["name":"Template.xlsx","source":"Source.csv","key":"编号"]),
                                 FakeModel.say("No edits.")])
        let e = engine(m)
        e.add([try workbook(), try workbook("Source.csv")])
        e.submit("Prepare a new copy of Template.xlsx with the supplied details.")
        for _ in 0..<300 where e.busy && e.confirmation == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(sent(m,0).contains("Source.csv"))
        XCTAssertNil(e.confirmation)
        XCTAssertNil(e.output)
        XCTAssertTrue(e.steps.isEmpty)
        e.stop()
    }
}

extension AutopilotTests {
    func testWebAnswerCannotAddANewDestinationAndCopiedSourcesAreReal() async throws {
        for sentence in ["Answer [2].","Answer [4].","Answer without sources.","Answer [1]. https://bad.example/"] {
            let m = await FakeModel([FakeModel.say(sentence)])
            let e = engine(m)
            e.webOptions = { SearchOptions() }
            e.fetchResults = { _ in [
                WebResult(title:"Article",excerpt:"Public facts",url:URL(string:"https://example.org/one")!),
                WebResult(title:"Further reading",excerpt:"Answer",url:URL(string:"https://example.org/two")!)
            ]}
            var copied = ""
            e.onCopyAnswer = { copied = $0; return true }
            e.submit("Web: Example")
            for _ in 0..<250 where e.consent == nil { try await Task.sleep(for:.milliseconds(6)) }
            XCTAssertNotNil(e.consent?.search)
            e.reply(.once)
            await settle(e)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertEqual(m.requests.count,1)
            XCTAssertEqual(e.webResults.count,2)
            if sentence == "Answer [2]." {
                XCTAssertEqual(e.answer?.webSummary?.narration,"Answer.")
                XCTAssertTrue(e.copyAnswer())
                XCTAssertEqual(copied,"Answer [2].\n\n[2] Further reading\nhttps://example.org/two")
                e.submit("查看第二条来源")
                XCTAssertEqual(e.sourceView,.excerpt(2))
                XCTAssertEqual(m.requests.count,1)
            } else {
                XCTAssertNil(e.answer)
                XCTAssertFalse(e.copyAnswer())
                XCTAssertTrue(copied.isEmpty)
                XCTAssertNotNil(e.notice)
            }
        }
    }
}
