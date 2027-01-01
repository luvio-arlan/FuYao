import Foundation
import XCTest
@testable import FuYaoKit

final class FormPlanTests: XCTestCase {
    func testUTF8SourcesAreCheckedAgainstTheOriginalInputBeforeAnyActuation() throws {
        let raw = "  扶摇，姓名填入「Ma\u{301}ria」，工号填入「00127」，先不要提交。"
        let turn = try Skills.resolve(raw, ParseContext(), previous: .auto)
        let plan = try XCTUnwrap(turn.form)
        XCTAssertEqual(plan.action, .fill)
        XCTAssertTrue(plan.explicitLimit)
        XCTAssertFalse(plan.allowSubmit)
        XCTAssertEqual(plan.values.count, 2)
        XCTAssertTrue(plan.matches(turn, raw: raw))
        XCTAssertFalse(plan.matches(turn, raw: String(raw.dropFirst())))
        XCTAssertFalse(plan.matches(turn, raw: raw.precomposedStringWithCanonicalMapping))
        XCTAssertFalse(plan.matches(turn, raw: raw.replacingOccurrences(of: "00127", with: "00001")))
    }

    func testOnlyExplicitPositiveFormActionsReceiveAPlan() throws {
        func resolve(_ s: String) throws -> Skills.Turn {
            try Skills.resolve(s, ParseContext(), previous: .auto)
        }
        XCTAssertEqual(try resolve("别帮我填写工号").form?.action, .preview)
        XCTAssertEqual(try resolve("请在工号栏输入 00042，暂不提交。").form?.action, .fill)
        XCTAssertEqual(try resolve("请把我的姓名填上。").form?.action, .requestField)
        XCTAssertEqual(try resolve("暂时不要提交，帮忙存为草稿。").form?.action, .saveDraft)
        XCTAssertNil(try resolve("输入不要提交").form)
        let quoted = try resolve("把‘别提交’写进备注")
        XCTAssertEqual(quoted.form?.action, .fill)
        XCTAssertEqual(quoted.form?.explicitLimit, false)
        XCTAssertEqual(quoted.parsed.commands, [.fill([.init(label: "备注", text: "别提交")], sheet: false, worksheet: nil)])
    }

    func testCombinedFormNeverTurnsIntoTwoIndependentCommands() throws {
        let raw = "工号填 00042，部门填研发，存个草稿，别交"
        let turn = try Skills.resolve(raw, .init(), previous: .auto)
        let plan = try XCTUnwrap(turn.form)
        XCTAssertEqual(plan.action, .saveDraft)
        XCTAssertEqual(plan.values.count, 2)
        XCTAssertTrue(plan.explicitLimit)
        XCTAssertTrue(plan.matches(turn, raw: raw))
        XCTAssertFalse(plan.matches(turn, raw: raw.replacingOccurrences(of: "研发", with: "设计")))
        func replaced(_ commands: [Parsed.Command]) -> Skills.Turn {
            Skills.Turn(scope: .auto, body: raw, parsed: Parsed(commands: commands, unresolved: []), answer: nil)
        }
        let fill = try XCTUnwrap(turn.parsed.commands.first)
        XCTAssertFalse(plan.matches(replaced([fill]), raw: raw))
        XCTAssertFalse(plan.matches(replaced([fill, .click("发送")]), raw: raw))
        XCTAssertFalse(plan.matches(replaced([fill, .click("保存草稿"), .click("发送")]), raw: raw))
    }

    func testInvalidBoundsAndCommandsFailClosed() throws {
        let text = "工号填入00123"
        let t = try Skills.resolve(text, ParseContext(), previous: .auto)
        let p = try XCTUnwrap(t.form)
        for bounds in [(-1, 3), (2, 1), (0, Int.max), (1, 2), (0, 0)] {
            let wrong = FormPlan(action: .fill, allowSubmit: false, explicitLimit: false,
                                 values: [.init(start: bounds.0, end: bounds.1)])
            XCTAssertFalse(wrong.matches(t, raw: text))
        }
        let invalid = FormPlan(action: .fill, allowSubmit: true, explicitLimit: false, values: p.values)
        XCTAssertFalse(invalid.matches(t, raw: text))
        let click = try Skills.resolve("点击提交", ParseContext(), previous: .auto)
        XCTAssertFalse(p.matches(click, raw: text))
        let save = try XCTUnwrap(Skills.resolve("先存成草稿，暂时不要提交。", ParseContext(), previous: .auto).form)
        XCTAssertFalse(save.matches(click, raw: "点击提交"))
    }
}
