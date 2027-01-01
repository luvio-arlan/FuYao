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

    func testGuideRequiresTwoFreshHitsOnTheSameDisplayedControl() throws {
        let id = UUID(), frame = CGRect(x:-230,y:88,width:100,height:36)
        let point = CGPoint(x:-198,y:100)
        func hit(_ at: Double, marker: UUID? = nil, since: Double = 10, now: Double? = nil,
                 dx: CGFloat = 0, shift: CGFloat = 0) -> GuideContact? {
            .init(marker:marker ?? id,at:CGPoint(x:point.x+dx,y:point.y),displayed:frame,
                  observed:frame.offsetBy(dx:shift,dy:0),since:since,event:at,now:now ?? at)
        }
        let press = try XCTUnwrap(hit(10.1))
        XCTAssertEqual(press.released(try XCTUnwrap(hit(10.4,dx:4))),id)
        XCTAssertNil(press.released(hit(10.4,marker:UUID())))
        XCTAssertNil(press.released(hit(10.4,dx:6)))
        XCTAssertNil(press.released(hit(10.4,since:10.3)))
        XCTAssertNil(press.released(hit(10.05)))
        XCTAssertNil(press.released(nil))
        XCTAssertNil(hit(10.1,shift:1))
        XCTAssertNil(hit(10.1,dx:120))
        XCTAssertNil(hit(10.1,now:10.09))
        XCTAssertNil(hit(10.1,since:10.2))
        XCTAssertNil(hit(10.1,now:10.351))
        XCTAssertNotNil(hit(10,now:10.25))
        XCTAssertNil(hit(.nan))
        XCTAssertNil(hit(.infinity))
        XCTAssertNil(hit(10.2,now:.infinity))
        XCTAssertNil(hit(10.2,since:0))
        XCTAssertNil(GuideContact(marker:id,at:point,displayed:frame,observed:nil,since:10,event:10.1,now:10.1))
        XCTAssertTrue(press.follows(point,frame:frame,marker:id))
        XCTAssertFalse(press.follows(CGPoint(x:-189,y:100),frame:frame,marker:id))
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
