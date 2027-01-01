import XCTest

@testable import FuYaoKit

/// 真引擎、真文件，材料是素材库的副本。不启动任何应用，不需要任何权限。
@MainActor
final class FuYaoKitTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        dir = fm.temporaryDirectory.appending(path: "fuyao-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? fm.removeItem(at: dir) }

    private func materials(_ scene: String) throws -> [URL] {
        let root = URL(filePath: #filePath).appending(path: "../../../../../fixtures/scenarios/\(scene)/material").standardized
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { ["txt", "md"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { u in
                let to = dir.appending(path: u.lastPathComponent)
                try fm.copyItem(at: u, to: to)
                return to
            }
    }

    private func settle(_ e: TaskEngine, _ why: String = "", file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<300 where e.busy { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy, "三秒内没有落定 \(why)", file: file, line: line)
    }

    private func table(_ e: TaskEngine) throws -> QuoteTable {
        guard case .quotes(let t) = e.result else { throw XCTSkip("没有得到报价表") }
        return t
    }

    func testAbiMatchesHeader() {
        XCTAssertTrue(RustCore().version.contains("\"abi\":10005"), RustCore().version)
    }

    func testUnknownTaskIsRejected() {
        XCTAssertThrowsError(try RustCore().submit(["type": "cancel", "taskId": "nope", "ts": 1]))
    }

    func testQuotesAreSavedVerifiedAndOriginalsUntouched() async throws {
        let e = TaskEngine(support: nil), files = try materials("scene3_quote_compare")
        let before = files.map { MaterialFile.hashOnDisk($0.path) }
        e.add(files)
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        await settle(e)
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified])
        let out = try XCTUnwrap(e.output)
        XCTAssertTrue(fm.fileExists(atPath: out.path))
        XCTAssertEqual(files.map { MaterialFile.hashOnDisk($0.path) }, before)

        // 改口只换口径：同一份文件被改写，缺的运费仍是待确认，不当作零。
        e.submit("等等，按含税到手价比，运费没写的标出来")
        await settle(e)
        let t = try table(e)
        XCTAssertEqual(t.sortedBy, "landed")
        XCTAssertEqual(t.rows.first?.cells.first { $0.key == "landed" }?.text, "5,448.40")
        XCTAssertEqual(t.rows.filter { $0.rank == nil }.count, 1)
        XCTAssertEqual(e.output, out)
    }

    func testUndoingARewriteAlsoRestoresTheLens() async throws {
        let e = TaskEngine(support: nil)
        e.add(try materials("scene3_quote_compare"))
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        await settle(e)
        let out = try XCTUnwrap(e.output), first = MaterialFile.hashOnDisk(out.path)
        e.submit("按含税到手价排")
        await settle(e)
        XCTAssertNotEqual(MaterialFile.hashOnDisk(out.path), first)
        e.undo()
        await settle(e)
        XCTAssertEqual(MaterialFile.hashOnDisk(out.path), first)
        XCTAssertEqual(try table(e).lens.sort, .unitPrice)
        e.undo()
        await settle(e)
        XCTAssertFalse(fm.fileExists(atPath: out.path))
    }

    func testItMeansTheOnlyAttachment() async throws {
        let e = TaskEngine(support: nil), file = try XCTUnwrap(try materials("scene2_meeting_todos").first)
        e.add([file])
        e.submit("把它移到废纸篓")
        XCTAssertEqual(e.confirmation?.title.contains(file.lastPathComponent), true)
        XCTAssertEqual(e.confirmation?.destructive, true)
        e.answer(false)
        await settle(e)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testTrashWaitsForAnAnswer() async throws {
        let e = TaskEngine(support: nil), files = try materials("scene2_meeting_todos")
        e.add(files)
        e.submit("把这些文件移到废纸篓")
        XCTAssertEqual(e.confirmation?.items.count, files.count)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "action_dispatched" }, "确认之前不能派发")
        e.answer(false)
        await settle(e)
        XCTAssertTrue(files.allSatisfy { fm.fileExists(atPath: $0.path) })
    }

    func testStopBeforeTheHandMovesLeavesNothingBehind() async throws {
        let e = TaskEngine(support: nil), files = try materials("scene3_quote_compare")
        e.add(files)
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        e.stop()
        await settle(e)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).count, files.count, "叫停后不该再写出文件")
        XCTAssertTrue(e.steps.allSatisfy { $0.status == .stopped }, "\(e.steps.map(\.status))")
        let at = try XCTUnwrap(e.ledger.events.first { $0.name == "cancel_requested" }?.at)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "action_dispatched" && $0.at > at })
    }

    func testAfterACrashNothingIsRetriedAndTheUserIsTold() async throws {
        let live = dir.appending(path: "live"), dead = dir.appending(path: "dead")
        try [live, dead].forEach { try fm.createDirectory(at: $0, withIntermediateDirectories: true) }
        let e = TaskEngine(support: live)
        try captureInflight(e, to: dead.appending(path:"inflight.json"))
        e.add(try materials("scene3_quote_compare"))
        e.submit("把这三份供应商报价放到一张表里，按单价排")
        await settle(e)
        let again = TaskEngine(support: dead)
        XCTAssertTrue(again.notice?.text.contains(L("没有重试","Nothing was retried")) == true, again.notice?.text ?? "没有提示")
        XCTAssertTrue(again.steps.isEmpty)
    }

    func testNotUnderstoodMeansNothingIsDone() async {
        let e = TaskEngine(support: nil)
        e.submit("帮我把上周的项目复盘写成周报发给老板")
        await settle(e)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertNotNil(e.notice)
    }

    /// 面板放哪都不出屏幕；变大时让开，变小后回到用户放的地方。
    /// 指针准确落在目标上，一路向前不倒退，越远越小越久，但绝不超过各档的上限。
    func testGlide() {
        let a = CGPoint(x: 20, y: 900), b = CGPoint(x: 1300, y: 80)
        for (pace, most) in [(Pace.calm, 0.9), (.even, 0.30), (.fast, 0.20)] {
            let g = Glide(from: a, to: b, width: 24, pace: pace)
            XCTAssertLessThanOrEqual(g.duration, most)
            XCTAssertGreaterThan(g.duration, 0.08)
            let s = g.samples()
            XCTAssertEqual(s.first!.x, a.x, accuracy: 0.001)
            XCTAssertEqual(s.last!.x, b.x, accuracy: 0.001)
            XCTAssertEqual(s.last!.y, b.y, accuracy: 0.001)
        }
        var last = -1.0
        for i in 0...200 { let p = Glide.progress(Double(i) / 200); XCTAssertGreaterThanOrEqual(p, last); last = p }
        XCTAssertEqual(last, 1, accuracy: 1e-9)
        func took(_ d: Double, _ w: Double) -> Double { Glide(from: .zero, to: CGPoint(x: d, y: 0), width: w, pace: .calm).duration }
        XCTAssertLessThan(took(100, 40), took(600, 40))
        XCTAssertLessThan(took(600, 80), took(600, 20))
        XCTAssertEqual(took(0, 40), 0)
    }

    /// 用户改过的厂商照旧，新版本多出来的补上，自己加的留在最后。
    @MainActor func testModelListKeepsOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = ModelStore(support: dir)
        s.put(ModelProfile(id: "custom-1", name: "我的", dialect: .chat, baseUrl: "https://example.com", model: "m", vision: false, added: true))
        s.put(ModelProfile(id: "deepseek", name: "DeepSeek", dialect: .chat, baseUrl: "https://api.deepseek.com", model: "改过的", vision: false, added: true))
        let again = ModelStore(support: dir)
        XCTAssertEqual(again.list.map(\.id), ModelProfile.presets.map(\.id) + ["custom-1"])
        XCTAssertEqual(again.list.first { $0.id == "deepseek" }?.model, "改过的")
        XCTAssertEqual(again.activeId, "custom-1")
    }

    func testPanelSpot() {
        let v = CGRect(x: 100, y: 50, width: 1400, height: 800)
        let small = CGSize(width: 200, height: 44), big = CGSize(width: 1000, height: 600)
        XCTAssertEqual(Spot.home.top(card: small, in: v), CGPoint(x: 800, y: 818))
        let corner = Spot(top: CGPoint(x: 1390, y: 120), in: v)
        let t = corner.top(card: small, in: v)
        XCTAssertEqual(t.x, 1390, accuracy: 0.01)
        XCTAssertEqual(t.y, 120, accuracy: 0.01)
        let g = corner.top(card: big, in: v)
        XCTAssertLessThanOrEqual(g.x + 500, v.maxX)
        XCTAssertGreaterThanOrEqual(g.y - 600, v.minY)
        let lost = Spot(x: 9, y: -400).top(card: small, in: v)
        XCTAssertTrue(v.contains(lost))
    }
}
