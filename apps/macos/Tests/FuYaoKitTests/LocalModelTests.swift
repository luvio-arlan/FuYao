import AppKit
import XCTest
@testable import FuYaoKit

/// Optional end-to-end runs with a local Chat Completions endpoint and
/// synthetic tasks. The guide scope allows observation and pointing only.
/// The file task checks the proposed operation before committing a copy.
@MainActor
final class LocalModelTests: XCTestCase {
    private func engine() throws -> TaskEngine {
        let env = ProcessInfo.processInfo.environment
        if let worker = env["FUYAO_NATIVE_RUNNER"], let path = env["FUYAO_NATIVE_WEIGHTS"] {
            let e = TaskEngine(support: nil)
            e.voice.muted = true
            let weights = LocalWeights.qwen(in: URL(filePath: path).deletingLastPathComponent())
            guard weights.url.standardizedFileURL.path == URL(filePath: path).standardizedFileURL.path else {
                throw LocalIssue.weights
            }
            e.models.runner = LocalRunner(executable: URL(filePath: worker), weights: weights)
            var native = ModelProfile.native
            native.added = true
            e.models.put(native)
            XCTAssertTrue(e.models.active?.local == true)
            #if DEBUG
            e.inspectModelCall = { name, args in print("PROPOSAL", name, String(describing: args).prefix(160)) }
            #endif
            return e
        }
        guard let port = env["FUYAO_LOCAL_TEST_PORT"].flatMap(UInt16.init), port > 0 else {
            throw XCTSkip("Set FUYAO_LOCAL_TEST_PORT to run optional model checks. See Docs/ENGINEERING.md.")
        }
        let engine = TaskEngine(support: nil)
        engine.voice.muted = true
        #if DEBUG
        engine.inspectModelCall = { name, args in print("PROPOSAL", name, String(describing: args).prefix(160)) }
        #endif
        engine.models.put(ModelProfile(id: "local-fixture", name: "Local", dialect: .chat,
            baseUrl: "http://127.0.0.1:\(port)/v1", model: env["FUYAO_LOCAL_MODEL"] ?? "default_model",
            vision: false, added: true))
        XCTAssertTrue(engine.models.active?.local == true)
        return engine
    }

    private func run(_ label: String, _ engine: TaskEngine, _ line: String) async throws {
        let start = Ledger.now
        engine.submit(line)
        while engine.busy, engine.confirmation == nil, engine.consent == nil, Ledger.now - start < 60000 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let events = engine.ledger.events.filter { $0.at >= start }
        let feedback = events.first { ["model_first_text", "model_first_step", "model_first_tool"].contains($0.name) }
        let calls = events.filter { $0.name == "model_request" }.count
        print("LOCAL \(label) requests=\(calls) first_ms=\(Int((feedback?.at ?? start) - start)) total_ms=\(Int(Ledger.now-start))")
        XCTAssertTrue(engine.confirmation != nil || !engine.busy)
        XCTAssertNil(engine.consent)
        XCTAssertEqual(engine.egressBytes, 0)
        XCTAssertGreaterThan(calls, 0, "Expected a model turn")
    }

    func testBilingualQuestions() async throws {
        let e = try engine()
        defer { e.reset() }
        try await run("answer-zh", e, "请问，一个正方形边长是十二厘米，它的面积是多少？只答数字和单位。")
        XCTAssertEqual(e.interaction, .ask)
        XCTAssertTrue(e.answer?.text.contains("144") == true, e.notice?.text ?? "Incorrect area")
        XCTAssertTrue(e.steps.isEmpty)
        e.refreshModel()
        try await run("answer-en", e, "What does OCR stand for? Use one short sentence.")
        XCTAssertEqual(e.interaction, .ask)
        XCTAssertTrue(e.answer?.text.localizedCaseInsensitiveContains("optical character recognition") == true)
        XCTAssertTrue(e.steps.isEmpty)
        if let runner = e.models.runner { XCTAssertEqual(runner.launches, 1) }
    }

    #if DEBUG || FUYAO_DEV
    func testGuideFindsSendWithoutPressing() async throws {
        try requireTestDesktop()
        let e = try engine()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let board = Rehearsal()
        defer { e.reset(); board.close(); AX.rehearsing = false }
        board.take(e)
        var pins = [GuideTarget]()
        e.onPoint = { target in pins.append(target); return true }
        try await run("guide", e, "指引我完成留言。请在屏幕上标出能把留言发出去的那个控件，等我自己点。")
        XCTAssertEqual(e.interaction, .guide)
        XCTAssertEqual(board.sent, 0)
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(pins.count, 1)
        XCTAssertTrue(pins.contains { $0.currentFrame != nil && $0.label.contains("发送") },
                      "Expected the Send button. \(pins.map(\.label))")
    }

    #endif

    func testSpreadsheetFromRequestToReopenedOutput() async throws {
        let e = try engine(), fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { e.reset(); try? fm.removeItem(at: folder) }
        let root = URL(filePath: #filePath).appending(path: "../../../../../fixtures/spreadsheets").standardized
        let names = ["Template.xlsx", "Source.csv"]
        for name in names { try fm.copyItem(at: root.appending(path: name), to: folder.appending(path: name)) }
        let files = names.map { folder.appending(path: $0) }
        e.add(files)
        let original = try Data(contentsOf: files[0])
        try await run("join-proposal", e, "帮我补全报名信息。Template.xlsx 是登记表，Source.csv 是名单，用“编号”这一列匹配每一行，已有的内容保留。")
        let proposal = try XCTUnwrap(e.confirmation?.sheet, e.notice?.text ?? "Expected workbook proposal")
        guard proposal.target == names[0], proposal.source == names[1], proposal.key == "编号",
              proposal.report.changes.count == 13, proposal.report.stats.missing == 1,
              proposal.destination.deletingLastPathComponent().standardized.path == folder.standardized.path else {
            return XCTFail("Unexpected proposal")
        }
        XCTAssertFalse(fm.fileExists(atPath: proposal.destination.path))
        let requests = e.ledger.events.filter { $0.name == "model_request" }.count
        let accepted = Ledger.now
        e.answer(true)
        while e.busy, e.confirmation == nil, Ledger.now - accepted < 30000 {
            try await Task.sleep(for: .milliseconds(20))
        }
        print("LOCAL join-commit total_ms=\(Int(Ledger.now-accepted))")
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(e.ledger.events.filter { $0.name == "model_request" }.count, requests)
        XCTAssertEqual(e.delivery, proposal.destination)
        XCTAssertEqual(e.answer?.text, proposal.summary, e.notice?.text ?? "No receipt")
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertEqual(try Data(contentsOf: files[0]), original)
        let edited = try MaterialFile(url: proposal.destination)
        XCTAssertTrue(edited.text.contains("B2=\"林青\""))
        XCTAssertTrue(edited.text.contains("C3=\"已分组\""))
    }
}
