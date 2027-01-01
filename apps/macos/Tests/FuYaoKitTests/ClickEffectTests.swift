import Foundation
import XCTest
@testable import FuYaoKit

final class ClickEffectTests: XCTestCase {
    private let draft = FormSnapshot(instance:"test", manual:true, submitted:0, saves:0,
                                    values:["title":"北岸","body":""], choices:[:], saved:nil)

    func testWindowChangesDoNotProveAButtonResponded() {
        let idle = ClickEffect.State()
        let button = ClickEffect(role:"AXButton",before:idle)
        XCTAssertEqual(button,.unobservable)
        XCTAssertFalse(button.matches(idle))
        XCTAssertFalse(button.matches(.init(focused:true,selected:true,expanded:true,value:1)))
        let toggle = ClickEffect(role:"AXCheckBox",before:.init(value:0))
        XCTAssertFalse(toggle.matches(.init(focused:true,selected:true,expanded:true,value:0)))
        XCTAssertFalse(toggle.matches(.init(value:2)))
        XCTAssertFalse(toggle.matches(.init()))
        XCTAssertTrue(toggle.matches(.init(value:1)))
        for role in ["AXDisclosureTriangle","AXButton","AXMenuButton"] {
            let press = ClickEffect(role:role,before:.init(expanded:false))
            XCTAssertFalse(press.matches(.init(focused:true,expanded:false)))
            XCTAssertTrue(press.matches(.init(expanded:true)))
        }
    }

    func testCheckOnlyTheSpecifiedControlState() {
        for role in ["AXTextField","AXSearchField","AXTextArea","AXComboBox"] {
            let press = ClickEffect(role:role,before:.init())
            XCTAssertFalse(press.matches(.init(focused:false,selected:true)))
            XCTAssertTrue(press.matches(.init(focused:true)))
        }
        for role in ["AXTab","AXRadioButton"] {
            let press = ClickEffect(role:role,before:.init())
            XCTAssertTrue(press.matches(.init(selected:true)))
            XCTAssertTrue(press.matches(.init(value:1)))
            XCTAssertFalse(press.matches(.init(focused:true)))
        }
        for role in ["AXSwitch","AXToggle","AXCheckBox"] {
            for old in [0,1] {
                let press = ClickEffect(role:role,before:.init(value:old))
                XCTAssertFalse(press.matches(.init(value:old)))
                XCTAssertTrue(press.matches(.init(value:1-old)))
                XCTAssertFalse(press.matches(.init(value:3)))
            }
            XCTAssertEqual(ClickEffect(role:role,before:.init(value:2)),.unobservable)
        }
    }

    func testExplicitSaveClickRequiresOneNewReceiptAndNoSubmission() {
        var live = draft
        live.saves = 1
        live.saved = live.values
        XCTAssertTrue(ClickEffect.savedOnce(draft,live))
        XCTAssertFalse(ClickEffect.savedOnce(live,live))
        XCTAssertFalse(ClickEffect.savedOnce(draft,nil))
        for mutation in ["missing","count","submit","wrong","field","owner","blur"] {
            var next = live
            switch mutation {
            case "missing": next.saved = nil
            case "count": next.saves += 1
            case "submit": next.submitted += 1
            case "wrong": next.saved?["title"] = "东岸"
            case "field": next.values["body"] = "新内容"
            case "owner": next.instance = "other"
            default: next.manual = false
            }
            XCTAssertFalse(ClickEffect.savedOnce(draft,next),mutation)
        }
    }
}
