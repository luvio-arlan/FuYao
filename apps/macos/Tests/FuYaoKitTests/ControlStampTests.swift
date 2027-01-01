import AppKit
import XCTest
@testable import FuYaoKit

/// Pure AX attribute tests do not depend on an unlocked desktop.
final class ControlStampTests: XCTestCase {
    private func fixture(_ value: String) -> [AnyObject] {
        ["AXTextField", "", "First name", "", value, "user", "input003", "", "", "", "", "Name"] as [NSString]
    }

    func testOverlayRoleAndScanUseTheSameSemanticControl() {
        for (role,sub,semantic) in [
            ("AXTextField", "AXSearchField", "AXSearchField"), ("AXRadioButton", "AXTabButton", "AXTab"),
            ("AXCheckBox", "AXSwitch", "AXSwitch"), ("AXRow", "AXOutlineRow", "AXOutlineRow"),
            ("AXWindow", "AXSystemDialog", "AXDialog"), ("AXTextField", "AXSecureTextField", "AXTextField"),
            ("AXLink", "", "AXLink"), ("AXButton", "AXUnknownSubrole", "AXButton")
        ] {
            let identity = [role, sub, "Title", "", "a", "", ""]
            XCTAssertEqual(ControlStamp.role(of: identity), semantic)
            XCTAssertEqual(Scan.role(role, subrole: sub), semantic)
        }
        XCTAssertNil(ControlStamp.role(of: []))
        XCTAssertNil(ControlStamp.role(of: Array(repeating:"",count:7)))
    }

    func testSameObservationRequiresEveryIdentityAttribute() throws {
        let original = fixture("01234")
        let seal = try XCTUnwrap(ControlStamp(observed: original, editable: true))
        let fields = [0, 1, 2, 3, 6, 11, 5].map { original[$0] as? String ?? "" }
        XCTAssertTrue(seal.agrees(with: fields, initial: "01234", typing: true))
        XCTAssertFalse(seal.agrees(with: fields, initial: "1234", typing: true))
        XCTAssertFalse(seal.agrees(with: fields, initial: nil, typing: true))
        for i in fields.indices {
            var changed = fields
            changed[i] += "x"
            XCTAssertFalse(seal.agrees(with: changed, initial: "01234", typing: false))
        }
        XCTAssertNil(ControlStamp(observed: Array(original.prefix(11)), editable: true))
    }

    func testFocusOnlyDoesNotRequireTextAndShortcutsCannotTypeIntoButtons() throws {
        let seal = try XCTUnwrap(ControlStamp(observed: fixture(""), editable: false))
        let fields = ["AXTextField", "", "First name", "", "input003", "Name", "user"]
        XCTAssertTrue(seal.agrees(with: fields, initial: nil, typing: false))
        XCTAssertFalse(seal.agrees(with: fields, initial: "", typing: true))
    }

    func testTruncatedPrefixesCannotHideNameOrValueChanges() throws {
        let prefix = String(repeating: "z", count: 3000)
        var attributes = fixture(prefix + "a")
        attributes[2] = (prefix + "B") as NSString
        let seal = try XCTUnwrap(ControlStamp(observed: attributes, editable: true))
        let fields = ["AXTextField", "", prefix + "B", "", "input003", "Name", "user"]
        XCTAssertTrue(seal.agrees(with: fields, initial: prefix + "a", typing: true))
        XCTAssertFalse(seal.agrees(with: fields, initial: prefix + "b", typing: true))
        var changed = fields
        changed[2] = prefix + "b"
        XCTAssertFalse(seal.agrees(with: changed, initial: prefix + "a", typing: true))
    }

    func testTranslatedFieldNamesCanGuideButNeverActivateOrUseAValue() {
        var shot = Scan.Shot()
        shot.elements = [
            .init(role: "AXTextField", label: "标题", value: "Price", edit: true),
            .init(role: "AXButton", label: "标题", press: true),
            .init(role: "AXTextField", label: "标题", edit: true, secret: true),
            .init(role: "AXTextField", label: "标题", edit: true, shown: false),
            .init(role: "AXTextField", label: "Heading", edit: true),
        ]
        shot.frames = shot.elements.indices.map { CGRect(x: 4, y: $0 * 36, width: 80, height: 24) }
        let index = ControlIndex(shot)
        XCTAssertEqual(index.matches("Title", point: true).map(\.raw), [0, 4])
        XCTAssertTrue(index.matches("Title").isEmpty)
        XCTAssertTrue(index.matches("Price", point: true).isEmpty)
        XCTAssertEqual(index.matches("标题", fields: true).map(\.raw), [0])
    }

    private func report(_ name: String, _ group: String, value: String = "", secret: Bool = false) -> Scan.Shot {
        var shot = Scan.Shot()
        shot.elements = [
            .init(role: "AXWindow"),
            .init(role: "AXRow", parent: 0),
            .init(role: "AXCell", parent: 1),
            .init(role: "AXGroup", label: group, parent: 1),
            .init(role: "AXButton", label: "Export", press: true, parent: 3),
            .init(role: "AXTextField", label: "Cost", value: value, edit: true, parent: 2),
            .init(role: "AXStaticText", value: name, secret: secret, parent: 2)
        ]
        for raw in shot.elements.indices { shot.indexCaption(raw) }
        return shot
    }

    func testAReusedButtonIdentifiesItsEnclosingGroupAndVisibleRecord() throws {
        let old = report("Library", "Operations")
        let record = try XCTUnwrap(old.guideIdentity(4))
        XCTAssertEqual(old.rootOfControl(4), [3,1,6])
        XCTAssertEqual(old.rootOfControl(1), [6])
        XCTAssertEqual(report("Library","Operations",value:"3.42").guideIdentity(4),record)
        XCTAssertNotEqual(report("Airport","Operations").guideIdentity(4),record)
        XCTAssertNotEqual(report("Library","Budget").guideIdentity(4),record)
        XCTAssertNotEqual(report("Library","Operations",secret:true).guideIdentity(4),record)
        XCTAssertNil(old.guideIdentity(-1))
        XCTAssertNil(old.guideIdentity(8))
    }

    func testRowWitnessNeverUsesAHiddenSecretOrEditableValue() {
        let a = report("Sensitive text","Box",value:"Secret 1",secret:true)
        let b = report("Other text","Box",value:"Secret 2",secret:true)
        XCTAssertEqual(a.guideIdentity(4), b.guideIdentity(4))
        XCTAssertNil(a.guideIdentity(6))
        XCTAssertEqual(a.rootOfControl(4), [3,1])
        var c = report("Sensitive text","Box")
        c.captions.removeAll()
        c.elements[6].shown = false
        c.indexCaption(6)
        XCTAssertEqual(a.guideIdentity(4), c.guideIdentity(4))
    }

    func testOnlyWellFormedClarificationsAreActionable() {
        for bad: [String: Any] in [
            ["reason": "target", "action": "click", "choices": [["raw":1],["raw":1]]],
            ["reason": "value", "action": "click", "choices": [["raw":1]]],
            ["reason": "value", "action": "type", "choices": [["raw":1],["raw":2]]],
            ["reason": "value", "action": "type", "choices": [["raw":-1]]],
            ["reason": "target", "action": "point", "choices": [["raw":3]]],
            ["reason": "anything", "action": "type", "choices":[]],
        ] { XCTAssertEqual(ControlClarification(bad).reason, .unavailable) }
        let good = ControlClarification(["reason": "value", "action":"type", "choices":[["raw":0]]])
        XCTAssertEqual(good.reason, .value)
        XCTAssertEqual(good.choices.first?.raw, 0)
    }
}
