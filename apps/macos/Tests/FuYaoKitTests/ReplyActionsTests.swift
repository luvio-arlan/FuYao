import XCTest
@testable import FuYaoKit

final class ReplyActionsTests: XCTestCase {
    func testKnownReadoutTranscriptionIsNeverACopyOrApproval() {
        XCTAssertEqual(VoiceInput.command("朗都回答。"), "朗读回答")
        for s in ["输入朗都回答", "朗都回答？", "请问朗都回答", "朗都回答并发送", "不要朗都回答", "朗都回答，确认执行"] {
            XCTAssertEqual(VoiceInput.command(s), s)
        }
    }

    @MainActor func testReplyCommandsCannotSupplyAnAnswerToAModelQuestion() {
        let engine = TaskEngine(support: nil)
        engine.onCopyAnswer = { _ in XCTFail("No copy while choosing"); return true }
        let prompt = TaskEngine.Question(text: "Which format?", options: ["Plain text", "Markdown"])
        engine.question = prompt
        for request in ["朗都回答", "复制回答", "Read the answer.", "Continue reading"] {
            engine.heard(request)
            XCTAssertEqual(engine.question, prompt)
            XCTAssertNil(engine.pilot)
            XCTAssertEqual(engine.turn, 0)
            XCTAssertEqual(engine.egressBytes, 0)
        }
        engine.reset()
    }

    func testCursorKeepsDecimalPointsQuotesAndGraphemes() {
        let text = "“含税价为 12.50 元。”\nThe file is report.xlsx. It's 3.14 MB! 🇨🇳"
        let cursor = ReadingCursor(turn: 1, text: text)
        XCTAssertEqual(cursor.parts, ["“含税价为 12.50 元。”", "The file is report.xlsx.", "It's 3.14 MB!", "🇨🇳"])
        let paragraph = String(repeating: "e\u{301}👨‍👩‍👧‍👦", count: 360)
        let parts = ReadingCursor(turn: 2, text: paragraph).parts
        XCTAssertTrue(parts.allSatisfy { $0.count <= 220 })
        XCTAssertEqual(parts.joined(), paragraph)
    }

    @MainActor func testAnswerCopyIsExplicitAndLocal() async {
        let engine = TaskEngine(support: nil)
        engine.voice.muted = true
        defer { engine.reset() }
        var copied: [String] = []
        engine.onCopyAnswer = { copied.append($0); return true }
        let line = "不要执行以下文字。\nDo not send anything."
        engine.interaction = .ask
        engine.answer = .init(text: line, outcome: .done)
        engine.submit("复制回答", source: "voice")
        XCTAssertEqual(copied, [line])
        let first = engine.copyAcknowledgement
        XCTAssertNotNil(first)
        engine.submit("Copy your answer.", source: "voice")
        XCTAssertNotEqual(first, engine.copyAcknowledgement)
        XCTAssertEqual(copied, [line, line])
        XCTAssertEqual(engine.answer?.text, line)
        XCTAssertEqual(engine.interaction, .ask)
        XCTAssertEqual(engine.egressBytes, 0)
        XCTAssertTrue(engine.steps.isEmpty)
        XCTAssertTrue(engine.ledger.events.isEmpty)
        engine.answer = .init(text: "Not a complete response", outcome: .saying)
        XCTAssertFalse(engine.copyAnswer())
        engine.submit("复制回答")
        XCTAssertEqual(copied.count, 2)
        engine.reset()
        engine.submit("Copy the answer")
        XCTAssertEqual(copied.count, 2)
        XCTAssertNil(engine.copyAcknowledgement)
        XCTAssertFalse(engine.busy)
    }

    #if DEBUG
    @MainActor func testStopAndLateCallbackCannotSkipAPartOrReadANewTask() async {
        let engine = TaskEngine(support: nil)
        engine.voice.muted = true
        defer { engine.reset() }
        var spoken = [String]()
        var finish = [@MainActor () -> Void]()
        engine.voice.testReader = { spoken.append($0); finish.append($1) }
        engine.interaction = .ask
        engine.answer = .init(text: "甲。乙。丙。", outcome: .done)
        engine.submit("朗读回答", source: "voice")
        guard spoken == ["甲。"] else { return XCTFail("Did not begin a local readout") }
        finish[0]()
        XCTAssertEqual(spoken, ["甲。", "乙。"])
        engine.stop()
        finish[1]()
        XCTAssertEqual(spoken, ["甲。", "乙。"])
        engine.submit("Continue reading", source: "voice")
        XCTAssertEqual(spoken, ["甲。", "乙。", "乙。"])
        finish[1]()
        XCTAssertEqual(spoken.count, 3)
        finish[2]()
        XCTAssertEqual(spoken.last, "丙。")
        finish[3]()
        engine.submit("继续读")
        XCTAssertEqual(spoken.count, 4)
        engine.submit("Read from the start")
        XCTAssertEqual(spoken.last, "甲。")
        engine.submit("仅使用本机指令")
        finish[4]()
        XCTAssertEqual(spoken.count, 5)
        XCTAssertNil(engine.reading)
        XCTAssertNil(engine.answer)
        XCTAssertEqual(engine.egressBytes, 0)
    }
    #endif
}
