import AppKit
import XCTest
@testable import FuYaoKit

final class WindowIdentityTests: XCTestCase {
    private let first = WindowIdentity(pid: 31, handle: 47, title: "Notes", document: "file:///personal/Notes.md")

    func testSameWindowAndTitleCannotMigrateToAnotherDocument() {
        var shot = Scan.Shot(window: first.title, windowKey: first.localKey, pid: first.pid, identity: first)
        XCTAssertTrue(shot.matches(first))
        XCTAssertFalse(shot.windowKey.contains("Notes"))
        XCTAssertFalse(shot.windowKey.contains("personal"))
        for other in [
            WindowIdentity(pid: 23, handle: 47, title: first.title, document: first.document),
            .init(pid: 31, handle: 48, title: first.title, document: first.document),
            .init(pid: 31, handle: 47, title: "Other notes", document: first.document),
            .init(pid: 31, handle: 47, title: first.title, document: "file:///office/Notes.md"),
            .init(pid: 31, handle: 47, title: first.title, document: ""),
        ] {
            XCTAssertFalse(shot.matches(other))
        }
        shot.windowKey = "wrong"
        XCTAssertFalse(shot.matches(first))
        shot.windowKey = first.localKey
        shot.stale = true
        XCTAssertFalse(shot.matches(first))
    }

    func testAttributeAbsenceIsDistinctFromAPartialRead() throws {
        func read(_ value: AnyObject) -> WindowIdentity? {
            WindowIdentity.decode(31, handle: 47, attributes: ["Notes" as NSString, value])
        }
        XCTAssertEqual(read(first.document as NSString), first)
        XCTAssertEqual(read(try XCTUnwrap(NSURL(string: first.document))), first)
        XCTAssertNil(read(NSNumber(value: 99)))
        for kind in [AXError.noValue, .attributeUnsupported, .cannotComplete, .invalidUIElement, .failure] {
            var error = kind
            let value = try XCTUnwrap(AXValueCreate(.axError, &error))
            if kind == .noValue || kind == .attributeUnsupported {
                XCTAssertEqual(read(value)?.document, "")
            } else { XCTAssertNil(read(value)) }
        }
    }

    func testUnavailablePrintCannotTurnIntoVerificationEvidence() {
        let start = Scan.Print(windows: 2, marks: [1:20, 2:30])
        let stale = Scan.print(of: Scan.Shot(stale: true, partial: true))
        XCTAssertFalse(stale.changed(from: start))
        XCTAssertFalse(start.changed(from: stale))
        XCTAssertTrue(Scan.Print(windows: 0).changed(from: start))
    }
}

extension WindowIdentityTests {
    func testOpaqueKeyAlsoChangesForTitleOrProcessReuse() {
        var next = first
        next.instance = 2
        XCTAssertNotEqual(next.localKey, first.localKey)
        let renamed = WindowIdentity(pid: first.pid, handle: first.handle, title: "Other", document: first.document)
        XCTAssertNotEqual(renamed.localKey, first.localKey)
        XCTAssertFalse(renamed.localKey.contains("Other"))
    }
}
