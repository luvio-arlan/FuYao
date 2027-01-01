import XCTest
@testable import FuYaoKit

@MainActor
final class LocalReplyTests: XCTestCase {
    private func request(_ e: TaskEngine) async throws -> Task<String, Error> {
        e.begin("Fill in my staff ID", source: "keyboard")
        let task = Task { try await e.requestLocalValue("What’s your staff ID?") }
        for _ in 0..<50 where e.question == nil { await Task.yield() }
        XCTAssertEqual(e.phase, .asking)
        XCTAssertEqual(e.question?.localValue, true)
        XCTAssertEqual(e.question?.options, [])
        return task
    }

    func testMisheardFormRequiresASpecificLocalAnswer() async throws {
        let e = TaskEngine(support: nil)
        e.enter(.form)
        e.begin("Draft", source: "voice")
        let fields = Skills.voiceDraft("Send name to Jamie and city to London, but do not submit")
        XCTAssertEqual(fields, [.init(label:"name", text:"Jamie"), .init(label:"city", text:"London")])
        XCTAssertEqual(Skills.voiceDraft("姓名田入李明城市田入伦敦先不要提交"), [.init(label:"姓名",text:"李明"),.init(label:"城市",text:"伦敦")])
        XCTAssertTrue(Skills.voiceDraft("Send name to Jamie").isEmpty)
        let task = Task { try await e.checkSpokenDraft("Fill both fields without submitting?") }
        defer { task.cancel() }
        for _ in 0..<100 where e.question == nil { await Task.yield() }
        let prompt = try XCTUnwrap(e.question)
        XCTAssertTrue(prompt.localCheck)
        for ambiguous in ["yes", "OK", "发送", "确认？", "click Save", "确认填写并提交", "一"] {
            e.heard(ambiguous)
            XCTAssertEqual(e.question?.id, prompt.id)
            XCTAssertTrue(e.steps.isEmpty)
        }
        e.heard("确认填写。")
        XCTAssertNil(e.question)
        if e.question != nil { return }
        try await task.value
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes, 0)
        XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
    }

    func testDigitsAndCommandLikeStringsArePlainData() async throws {
        for raw in ["00042", "next page", "open Calendar", "朗都回答", "确认", "No", "N", "2"] {
            let e = TaskEngine(support: nil)
            let task = try await request(e)
            let turn = e.turn
            let before = e.transcript
            e.hear(raw)
            XCTAssertNil(e.preview)
            XCTAssertEqual(e.transcript, before)
            e.heard(raw)
            let result = try await task.value
            XCTAssertEqual(result, raw)
            XCTAssertEqual(e.transcript, before)
            XCTAssertEqual(e.turn, turn)
            XCTAssertNil(e.localReply)
            XCTAssertNil(e.question)
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertFalse(e.ledger.events.contains { $0.name == "model_request" })
        }
    }

    func testCancellationDisconnectsContinuationAndStopsPartialSpeech() async throws {
        for action in 0..<5 {
            let e = TaskEngine(support: nil)
            let task = try await request(e)
            switch action {
            case 0: e.heard("stop")
            case 1: e.submit("取消")
            case 2: task.cancel()
            case 3: e.reset()
            default: e.selectMode(.ask)
            }
            do { _ = try await task.value; XCTFail("answered a cancelled question") }
            catch is CancellationError {}
            XCTAssertNil(e.localReply)
            XCTAssertNil(e.question)
            XCTAssertTrue(e.steps.isEmpty)
        }
    }

    func testLocalQuestionCannotGiveItselfAuthorityOrUseStaleAnswer() async throws {
        let e = TaskEngine(support: nil)
        e.selectMode(.guide)
        do { _ = try await e.requestLocalValue("Value?"); XCTFail("guide became editable") }
        catch {}
        e.selectMode(.auto)
        let first = try await request(e)
        let token = try XCTUnwrap(e.question?.id)
        e.stop()
        _ = try? await first.value
        let next = try await request(e)
        e.answerOption(1, questionID: token)
        XCTAssertNotNil(e.localReply)
        e.submit("A\nB")
        XCTAssertNotNil(e.localReply)
        e.submit("003")
        let result = try await next.value
        XCTAssertEqual(result, "003")
        XCTAssertTrue(e.steps.isEmpty)
    }
}
