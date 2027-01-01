import XCTest
@testable import FuYaoKit

final class GuidedStepsTests: XCTestCase {
    private let path = [Parsed.Command.point("Title"), .point("Body"), .point("Send")]

    func testOnlyWholeLabelSequencesAreAccepted() {
        XCTAssertNil(GuidedSteps([]))
        XCTAssertNil(GuidedSteps([.point("Title")]))
        XCTAssertNil(GuidedSteps([.point("Title"),.click("Save")]))
        XCTAssertNil(GuidedSteps([.point("Title"),.typeText("Text")]))
        XCTAssertNil(GuidedSteps([.point(""),.point("Save")]))
        XCTAssertNil(GuidedSteps([.point("A\nB"),.point("Save")]))
        XCTAssertNil(GuidedSteps(Array(repeating: .point("Title"), count: 13)))
        XCTAssertEqual(GuidedSteps(path)?.labels, ["Title","Body","Send"])
    }

    func testStepIDsAreSingleUseAndOldReleasesCannotSkipControls() throws {
        var plan = try XCTUnwrap(GuidedSteps(path))
        let first = UUID()
        plan.displayed(first)
        XCTAssertTrue(plan.consume(first))
        XCTAssertFalse(plan.consume(first))
        XCTAssertTrue(plan.move(.walkNext))
        XCTAssertEqual(plan.label,"Body")
        let second = UUID()
        plan.displayed(second)
        XCTAssertFalse(plan.consume(first))
        XCTAssertTrue(plan.move(.walkRepeat))
        XCTAssertNil(plan.marker)
        XCTAssertEqual(plan.ordinal,2)
        XCTAssertFalse(plan.consume(second))
        XCTAssertTrue(plan.move(.walkBack))
        XCTAssertTrue(plan.move(.walkBack))
        XCTAssertEqual(plan.ordinal,1)
        XCTAssertTrue(plan.move(.walkNext))
        XCTAssertTrue(plan.move(.walkNext))
        XCTAssertEqual(plan.label,"Send")
        XCTAssertFalse(plan.move(.walkNext))
        XCTAssertFalse(plan.move(.walkEnd))
        XCTAssertEqual(plan.label,"Send")
    }

    func testClickMustStartAndEndAtTheSameTargetWithoutDragging() throws {
        let id = UUID(), frame = CGRect(x:-230, y:88, width:100, height:36)
        let start = CGPoint(x:-198, y:100), end = CGPoint(x:-199,y:102)
        let press = try XCTUnwrap(GuidePress(marker:id, at:start, in:frame))
        XCTAssertNil(GuidePress(marker:id, at: .init(x:-231,y:89), in:frame))
        XCTAssertNil(press.released(at:.init(x:-165,y:98),in:frame,marker:id))
        XCTAssertNil(press.released(at:end,in:frame.offsetBy(dx:2,dy:0),marker:id))
        XCTAssertNil(press.released(at:end,in:frame,marker:UUID()))
        XCTAssertNil(press.released(at:end,in:frame,marker:nil))
        XCTAssertEqual(press.released(at:end,in:frame,marker:id),id)
    }

    func testChineseAndEnglishTravelThroughTheSharedRouter() throws {
        for request in ["依次指给我看：Title、Body、Send", "Show me in order: Title, Body, then Send"] {
            let turn = try Skills.resolve(request,.init(),previous:.ask)
            XCTAssertEqual(turn.scope,.guide)
            XCTAssertEqual(turn.parsed.commands,path)
        }
        var ctx = ParseContext()
        ctx.walking = true
        for (request, desired) in [("下一步",Guide.walkNext),("Go back",.walkBack),("再指一次",.walkRepeat),("End guide",.walkEnd)] {
            let turn = try Skills.resolve(request,ctx,previous:.guide)
            XCTAssertEqual(turn.scope,.guide)
            XCTAssertEqual(turn.parsed.commands,[.guide(desired)])
        }
    }
}
