import XCTest
@testable import FuYaoKit

@MainActor
final class InterruptionNoticeTests: XCTestCase {
    private func setup(_ status: TaskEngine.Status = .verified) -> TaskEngine {
        let e = TaskEngine(support: nil)
        e.begin("Test", source: "keyboard")
        e.steps = [
            .init(id: "old", turn: e.turn - 1, verb: "save", title: "Old", appId: nil, status: .verified),
            .init(id: "read", turn: e.turn, verb: "read", title: "Source", appId: nil, status: .verified),
            .init(id: "a", turn: e.turn, verb: "type", title: "Title", appId: nil, status: status, undoable: status == .verified),
        ]
        return e
    }

    func testDecliningSubmitDoesNotImplyAnEarlierEditWasReversed() {
        let e = setup()
        e.steps.append(.init(id: "b", turn: e.turn, verb: "click", title: "Submit", appId: nil))
        e.confirmation = .init(title: "Submit", detail: "", items: [], action: "",
                               core: .init(actionId: "b", hash: "b", reason: "submit"))
        e.answer(false)
        XCTAssertEqual(e.steps.map(\.status), [.verified, .verified, .verified, .stopped])
        XCTAssertEqual(e.remark?.text, L("这一步没有执行。之前已完成 1 步。", "This step was cancelled. 1 earlier step completed."))
        XCTAssertEqual(e.undoStep, "a")
        XCTAssertEqual(e.surface, .receipt)
    }

    func testStopAndTakeoverOnlyCountEditsFromThisTurn() {
        let e = setup()
        e.stop()
        XCTAssertEqual(e.remark?.text, L("已停止。已完成 1 步。", "Stopped. 1 step completed."))
        e.takeOver()
        XCTAssertEqual(e.remark?.text, L("你已接手。已完成 1 步。", "You took over. 1 step completed."))
        XCTAssertEqual(e.undoStep, "a")
        let other = setup(.undone)
        other.stop()
        XCTAssertEqual(other.remark?.text, L("已停止。", "Stopped."))
        XCTAssertNil(other.undoStep)
    }

    func testPendingAndUnknownOutcomesDoNotClaimNothingHappened() {
        let e = setup(.running)
        e.takeOver()
        XCTAssertEqual(e.notice?.text, L("你已接手。正在确认 1 步的结果。", "You took over. Checking 1 step."))
        XCTAssertEqual(e.liveCaption, e.notice?.text)
        e.settle(.init(actionId: "a", status: "uncertain", reasonCode: nil, undoable: false, undoneBy: nil))
        XCTAssertEqual(e.notice?.kind, .attention)
        XCTAssertTrue(e.notice?.text.contains(L("看一眼", "Check")) == true)
        XCTAssertTrue(e.remark?.loud == true)
        XCTAssertNil(e.undoStep)
    }
}
