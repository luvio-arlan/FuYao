import XCTest
@testable import FuYaoKit

final class WindowLayoutTests: XCTestCase {
    private let area = CGRect(x: 0, y: 30, width: 1440, height: 800)
    private let old = CGRect(x: 200, y: 100, width: 1000, height: 600)

    func testSmallerIsProportionalAndKeepsItsCenter() {
        let f = WindowLayout.smaller.frame(from: old, in: area)
        XCTAssertEqual(f.width / f.height, old.width / old.height, accuracy: 0.01)
        XCTAssertEqual(f.midX, old.midX, accuracy: 1)
        XCTAssertEqual(f.midY, old.midY, accuracy: 1)
        XCTAssertLessThan(f.width, old.width)
        XCTAssertGreaterThan(f.width, old.width / 2)
    }

    func testEveryLayoutStaysOnTheScreen() {
        let odd = [old, CGRect(x: -400, y: 700, width: 900, height: 700), CGRect(x: 1300, y: 31, width: 300, height: 200)]
        for how in [WindowLayout.smaller, .larger, .half, .fill, .left, .right] {
            for f in odd { XCTAssertTrue(area.insetBy(dx: -1, dy: -1).contains(how.frame(from: f, in: area)), "\(how) \(f)") }
        }
    }

    func testAWindowThatDidNotMoveIsNotReported() {
        for how in [WindowLayout.smaller, .larger, .half, .fill, .left] {
            let goal = how.frame(from: old, in: area)
            XCTAssertFalse(how.reached(old, from: old, goal: goal), "\(how)")
            XCTAssertTrue(how.reached(goal, from: old, goal: goal), "\(how)")
        }
        // 应用有自己的最小宽度，缩了一些也算。
        XCTAssertTrue(WindowLayout.smaller.reached(CGRect(x: 200, y: 100, width: 940, height: 580), from: old, goal: WindowLayout.smaller.frame(from: old, in: area)))
    }
}
