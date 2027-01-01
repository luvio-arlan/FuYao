import Foundation
import XCTest
@testable import FuYaoKit

final class CompletionGoalTests: XCTestCase {
    private let draft = CompletionGoal(kind: .draft, fields: [.init(label: "标题", text: "北岸")])

    func testUserInstructionAndRustBridgeDriveTheDecision() throws {
        let goal = Skills.completionGoal("在留言板里以北岸为题存一份草稿")
        XCTAssertEqual(goal.window, "留言板")
        XCTAssertEqual(goal.kind, .draft)
        let saved = goal.check(.init(values: ["北岸"], savedTitle: "北岸", noSubmission: true))
        XCTAssertTrue(saved.complete)
        XCTAssertFalse(goal.check(.init(values: ["北岸"], savedTitle: "南岸")).complete)
        let revised = Skills.completionGoal("以南岸为题存一份草稿")
        XCTAssertFalse(revised.check(.init(values: ["北岸"], savedTitle: "北岸", noSubmission: true)).complete)
        let field = Skills.completionGoal("工号填入「00042」，先不要提交。")
        XCTAssertTrue(field.check(.init(values: ["00042"], noSubmission: true)).complete)
        XCTAssertFalse(field.check(.init(values: ["42"], noSubmission: true)).complete)
        let url = Skills.completionGoal("Open https://example.org/a?q=1")
        XCTAssertTrue(url.check(.init(document: "https://example.org/a?q=1")).complete)
        XCTAssertFalse(url.check(.init(document: "https://example.org/a?q=2")).complete)
        XCTAssertEqual(Skills.completionGoal("如何保存草稿？").kind, .answer)
        XCTAssertEqual(Skills.completionGoal("Where is the Save button?").kind, .answer)
    }

    func testAnEmptyActionReportDoesNotCertifyAnyGoal() throws {
        let core = RustCore()
        _ = try core.submit(["type": "startTask", "taskId": "test", "ts": 1])
        _ = try core.submit(["type": "userInput", "taskId": "test",
                             "input": ["text": "以北岸为题存一份草稿", "source": "keyboard", "ts": 2] as [String: Any]])
        let commands = try core.submit(["type": "claim", "taskId": "test", "instrRev": 1, "ts": 3])
        let reports = commands.compactMap { command -> TaskReport? in
            if case .report(let report) = command { return report }
            return nil
        }
        let report = try XCTUnwrap(reports.first)
        XCTAssertTrue(report.verified.isEmpty)
        XCTAssertNil(report.goalVerified)
    }

    func testATitleAndASaveMessageDoNotRuleOutAnAutomaticSubmit() {
        XCTAssertFalse(draft.check(.init(values: ["北岸"], savedTitle: "北岸")).complete)
    }

    func testDraftNeedsBothTheRequestedTitleAndItsSaveReceipt() {
        XCTAssertFalse(draft.check(.init()).complete)
        let titleOnly = draft.check(.init(values: ["北岸"]))
        XCTAssertFalse(titleOnly.complete)
        XCTAssertEqual(titleOnly.matched, 1)
        XCTAssertEqual(titleOnly.missing, 1)
        XCTAssertFalse(draft.check(.init(values: ["北岸"], savedTitle: "南岸")).complete)
        XCTAssertFalse(draft.check(.init(values: ["南岸"], savedTitle: "北岸", noSubmission: true)).complete)
        XCTAssertFalse(draft.check(.init(values: ["北岸 "], savedTitle: "北岸", noSubmission: true)).complete)
        // A fresh read can prove a goal that was already satisfied before the request.
        XCTAssertTrue(draft.check(.init(values: ["北岸"], savedTitle: "北岸", noSubmission: true)).complete)
    }

    func testOnlyTheCurrentInstructionCanUseTheReadback() {
        let old = CompletionScope(task: "x", revision: 1, stops: 3)
        XCTAssertTrue(old.accepts(task: "x", revision: 1, stops: 3))
        XCTAssertFalse(old.accepts(task: "y", revision: 1, stops: 3))
        XCTAssertFalse(old.accepts(task: "x", revision: 2, stops: 3))
        XCTAssertFalse(old.accepts(task: "x", revision: 1, stops: 4))
        XCTAssertFalse(old.accepts(task: nil, revision: 1, stops: 3))
    }

    func testTaskOutcomeRequiresEvidenceEvenAfterAnUnrelatedSuccess() {
        let request = Skills.completionGoal("在留言板里以北岸为题存一份草稿")
        for actionSucceeded in [false, true] {
            let empty = request.assess(.init(), loose: 0, progressed: actionSucceeded)
            XCTAssertNotEqual(empty.outcome, .done)
            XCTAssertGreaterThan(empty.unverified, 0)
            let unrelated = request.assess(.init(values: ["南岸"], savedTitle: "南岸"),
                                           loose: 1, progressed: actionSucceeded)
            XCTAssertNotEqual(unrelated.outcome, .done)
            let partial = request.assess(.init(values: ["北岸"]), loose: 0, progressed: actionSucceeded)
            XCTAssertEqual(partial.outcome, .partial)
            XCTAssertEqual(partial.unverified, 1)
            let verified = request.assess(.init(values: ["北岸"], savedTitle: "北岸", noSubmission: true),
                                          loose: 0, progressed: actionSucceeded)
            XCTAssertEqual(verified.outcome, .done)
            XCTAssertEqual(verified.unverified, 0)
            XCTAssertNotEqual(verified.text, partial.text)
            let pending = request.assess(.init(values: ["北岸"], savedTitle: "北岸", noSubmission: true),
                                         loose: 1, progressed: actionSucceeded)
            XCTAssertNotEqual(pending.outcome, .done)
        }
    }

    func testEachFieldIsCheckedInPlaceWithoutNumericOrWhitespaceCoercion() {
        let goal = CompletionGoal(kind: .fields, fields: [
            .init(label: "工号", text: "00042"), .init(label: "部门", text: "设计")
        ])
        for values: [String?] in [["42", "设计"], ["00042", "研发"], [nil, "设计"], ["00042"]] {
            XCTAssertEqual(goal.check(.init(values: values, noSubmission: true)).missing, 1)
        }
        XCTAssertEqual(goal.check(.init(values: ["设计", "00042"], noSubmission: true)).missing, 2)
        XCTAssertTrue(goal.check(.init(values: ["00042", "设计"], noSubmission: true)).complete)
        XCTAssertFalse(CompletionGoal(kind: .fields).check(.init()).complete)
        XCTAssertFalse(CompletionGoal(kind: .unresolved).check(.init(values: ["00042"])).complete)
    }

    func testATextMatchWithoutASubmissionWitnessCannotCompleteAForm() {
        let goal = CompletionGoal(kind:.fields,fields:[.init(label:"工号",text:"00042")])
        for values: [String?] in [["00042"],["00042","extra"]] {
            let v = goal.assess(.init(values:values),loose:0,progressed:true)
            XCTAssertFalse(v.check.complete)
            XCTAssertEqual(v.outcome,.partial)
            XCTAssertGreaterThan(v.unverified,0)
        }
        XCTAssertFalse(goal.check(.init(values:["00042","extra"],noSubmission:true)).complete)
    }

    func testBrowserVisibilityOrSimilarURLIsInsufficient() {
        let goal = CompletionGoal(kind: .url, url: "https://example.org/Case?q=One#detail")
        for observed: String? in [nil, "", "https://example.org", "http://example.org/Case?q=One#detail",
             "https://example.org/case?q=One#detail", "https://example.org/Case?q=one#detail",
             "https://example.org/Case?q=One", "https://example.org.evil.test/Case?q=One#detail"] {
            XCTAssertFalse(goal.check(.init(document: observed)).complete)
        }
        XCTAssertTrue(goal.check(.init(document: "https://EXAMPLE.org/Case?q=One#detail")).complete)
        XCTAssertTrue(CompletionGoal.matchesURL("https://example.org", "https://example.org/"))
        XCTAssertFalse(CompletionGoal.matchesURL("file:///tmp/demo", "file:///tmp/demo"))
    }
}
