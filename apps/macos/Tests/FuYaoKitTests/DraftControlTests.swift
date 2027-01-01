import AppKit
import ApplicationServices
import XCTest
@testable import FuYaoKit

@MainActor
final class DraftControlTests: XCTestCase {
    private func form(_ text: String = "姓名是林青，工号是 00042。按这个顺序填，先不提交。") throws -> TaskEngine {
        let engine = TaskEngine(support: nil)
        let turn = try Skills.resolve(text, ParseContext(), previous: .auto)
        XCTAssertEqual(turn.scope, .form)
        engine.enter(turn.scope)
        let fields: [Scan.Raw] = ["姓名", "工号", "部门"].map { .init(role: "AXTextField", label:$0, edit: true) }
        // Use the same observation → issue → bind protocol as a real proposal.
        // No network transport or AX actions are involved.
        try engine.brain.call("configure", ["profile":["dialect":"chat", "id":"fixture",
            "baseUrl":"http://127.0.0.1:11434/v1", "model":"test"]])
        var clock = SceneClock<Int>()
        var shot = Scan.Shot(app: "Example", window: "Form", windowKey: "one", elements: fields)
        shot.windowRef = AXUIElementCreateApplication(1)
        shot.refs = fields.indices.map { AXUIElementCreateApplication(pid_t($0 + 2)) }
        shot.sample = clock.capture(instance: 1, window: shot.windowKey, focus: 1, at: 100)
        engine.seenShot = shot
        _ = try engine.brain.observe(shot)
        try engine.brain.call("begin", ["text": text, "mode":turn.scope.rawValue, "fresh":true, "screen":true])
        engine.basis = Basis(shot, [], pictured: false)
        _ = try engine.brain.call("request")
        return engine
    }
    private func act(_ steps: [[String:String]]) -> [String:Any] {
        ["name":"act","input":["steps":steps]]
    }
    private let first = ["do":"type","target":"e1","text":"林青"]
    private let second = ["do":"type","target":"e2","text":"00042"]

    func testAllFieldsBoundAndLiteralBeforeWriting() throws {
        let e = try form()
        let edits = try e.proposedFields([act([first,second])])
        XCTAssertEqual(edits,[.init(raw:0,text:"林青"),.init(raw:1,text:"00042")])
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertNil(e.confirmation)
        XCTAssertEqual(e.egressBytes,0)
    }

    func testNoFormProposalWithoutItsOriginalWindowAndFields() throws {
        let e = try form()
        let shot = try XCTUnwrap(e.seenShot)
        let fields = [act([first, second])]
        e.seenShot?.windowRef = AXUIElementCreateApplication(99)
        XCTAssertThrowsError(try e.proposedFields(fields))
        e.seenShot = shot
        e.seenShot?.refs[1] = AXUIElementCreateApplication(98)
        XCTAssertThrowsError(try e.proposedFields(fields))
        e.seenShot = shot
        e.basis = nil
        XCTAssertThrowsError(try e.proposedFields(fields))
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testMalformedOrParallelEditCannotStartABatch() throws {
        let e = try form()
        let good = act([first,second])
        for call in [[good,good], [act([first,first])], [act([])], [act([first,["do":"click","target":"e1"]])],
                     [act([first,["do":"key","key":"return"]])],
                     [act([first,["do":"type","target":"e9","text":"林青"]])],
                     [good,["name":"submit"]], [["name":"fill_sheet","input":["key":"Name"]]]] {
            XCTAssertThrowsError(try e.proposedFields(call))
            XCTAssertTrue(e.steps.isEmpty)
            XCTAssertNil(e.confirmation)
        }
    }

    func testGuessedValueIsRemovedAndOnlyOneFieldIsRequested() throws {
        let e = try form()
        for invented in ["42", "0004", "123456", "", "林青"] {
            let call = act([first,["do":"type","target":"e2","text":invented]])
            XCTAssertThrowsError(try e.proposedFields([call])) { error in
                let issue = error as? ControlClarification
                XCTAssertEqual(issue?.reason, .value)
                XCTAssertEqual(issue?.choices.map(\.raw), [1])
            }
        }
        XCTAssertTrue(e.steps.isEmpty)
        XCTAssertTrue(e.habits.isEmpty)
    }

    func testDraftSaveCannotBeMatchedByAPrefixOrHiddenAlias() {
        var shot = Scan.Shot()
        shot.elements = [
            .init(role:"AXButton",label:"Save draft and send",press:true),
            .init(role:"AXButton",label:"Submit",ident:"saveDraft",press:true),
            .init(role:"AXButton",label:"保存草稿并提交",press:true),
            .init(role:"AXButton",label:"Save as draft",press:true),
        ]
        shot.frames = Array(repeating: .init(x:20,y:20,width:80,height:30),count:4)
        for phrase in ["保存草稿", "Save draft", "Save as Draft"] {
            XCTAssertEqual(ControlIndex(shot).matches(phrase).map(\.raw), [3])
        }
    }

    func testHiddenAliasesAndNeighborTitlesAreNotCommands() {
        var shot = Scan.Shot()
        shot.elements = [
            .init(role: "AXButton", label: "Save and send", press:true),
            .init(role: "AXButton", label: "Publish", ident:"Save", press:true),
            .init(role: "AXButton", label: "Project 71", press:true),
            .init(role: "AXButton", press:true),
            .init(role: "AXStaticText",label:"Save",parent:3),
            .init(role: "AXStaticText",label:"and Publish",parent:3),
            .init(role: "AXTextField",label:"Phone",ident:"Email",edit:true),
            .init(role: "AXTextField",label:"学号",edit:true),
            .init(role: "AXTextField",label:"Postal address",value:"Postal code",edit:true)
        ]
        shot.frames = Array(repeating: .init(x:20,y:20,width:80,height:30), count: shot.elements.count)
        let index = ControlIndex(shot)
        XCTAssertTrue(index.matches("Save").isEmpty)
        XCTAssertTrue(index.matches("Project 7").isEmpty)
        XCTAssertTrue(index.matches("Email",fields:true).isEmpty)
        XCTAssertTrue(index.matches("邮编",fields:true).isEmpty)
        XCTAssertEqual(index.matches(["电话","Student ID"],fields:true).map { $0.map(\.raw) },[[6],[7]])
        XCTAssertEqual(index.matches("Save and Publish").map(\.raw),[3])
    }

    func testTheNamedRowMustMatchAVisibleNonEditableAnchor() throws {
        var shot = Scan.Shot()
        shot.elements = [
            .init(role:"AXGroup",label:"Project 71"),
            .init(role:"AXButton",label:"Preview",press:true,parent:0),
            .init(role:"AXRow"),
            .init(role:"AXStaticText",value:"Project 7",parent:2),
            .init(role:"AXButton",label:"预览",press:true,parent:2),
            .init(role:"AXRow"),
            .init(role:"AXTextField",value:"Project 7",edit:true,parent:5),
            .init(role:"AXButton",label:"Preview",press:true,parent:5),
            .init(role:"AXGroup",label:"Project 7",shown:false),
            .init(role:"AXButton",label:"Preview",press:true,parent:8),
        ]
        shot.frames = Array(repeating:.init(x:20,y:20,width:80,height:32),count:shot.elements.count)
        for i in shot.elements.indices { shot.indexCaption(i) }
        let index = ControlIndex(shot)
        XCTAssertEqual(index.matches("Preview",within:"Project 7",point:false).map(\.raw),[4])
        XCTAssertEqual(index.matches("预览",within:"Project 71",point:true).map(\.raw),[1])
        XCTAssertTrue(index.matches("Preview",within:"Project 17",point:false).isEmpty)
        let firstID = try XCTUnwrap(shot.guideIdentity(4))
        shot.elements[3].value = "Project 17"
        XCTAssertNotEqual(shot.guideIdentity(4),firstID)
        XCTAssertTrue(ControlIndex(shot).matches("Preview",within:"Project 7",point:false).isEmpty)
        let turn = try Skills.resolve("Show me where to click Preview in row Project 7.",ParseContext(),previous:.auto)
        XCTAssertEqual(turn.scope,.guide)
        XCTAssertEqual(turn.parsed.commands,[.atRow(label:"Preview",within:"Project 7",point:true)])
    }

    func testMissingValuesStayOnThisDevice() throws {
        for (line,name) in [("请把我的邮编也顺便填上。","邮编"),("Can you fill in my email address?","email address")] {
            let t = try Skills.resolve(line, ParseContext(), previous:.auto)
            XCTAssertEqual(t.scope,.form)
            XCTAssertTrue(t.parsed.unresolved.isEmpty)
            XCTAssertEqual(t.parsed.commands,[.requestField(name)])
        }
    }

    func testLiteralFieldsRunWithoutNeedingAPaidProvider() throws {
        let t = try Skills.resolve("姓名填入林青，工号填入「00042」，先不要提交。",ParseContext(),previous:.auto)
        guard case let .fill(fields, sheet, _) = t.parsed.commands.first else { return XCTFail("not local") }
        XCTAssertEqual(t.scope,.form)
        XCTAssertFalse(sheet)
        XCTAssertEqual(fields.map(\.text),["林青","00042"])
        XCTAssertTrue(t.parsed.unresolved.isEmpty)
    }
}
