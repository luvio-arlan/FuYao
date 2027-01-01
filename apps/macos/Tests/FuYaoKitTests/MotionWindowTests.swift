import XCTest
@testable import FuYaoKit

final class MotionWindowTests: XCTestCase {
    private let screen = CGRect(x: -480, y: -260, width: 960, height: 520)

    private func frames(x: [Double], size: CGFloat = 12, y: CGFloat = -60) -> [MotionWindow.Frame] {
        x.enumerated().map { i, p in
            .init(key: 101, at: Double(i) * 0.02,
                  box: CGRect(x: CGFloat(p) - size/2, y: y - size/2, width: size, height: size))
        }
    }

    private func predict(_ history: [MotionWindow.Frame], error: Double = 0,
                         jitter: Double = 0, grid: Double = 1, acceleration: Double = 25_000,
                         delay: ClosedRange<Double> = 0.02...0.02) -> MotionWindow {
        .estimate(history, speed: 1_000, acceleration: acceleration, error: error, clockError: jitter,
                  early: delay.lowerBound, late: delay.upperBound, margin: 0.5, grid: grid)
    }

    func testTwoAxesCanShareAPointAndItIsOnlyAVisualHint() throws {
        // Force both axes' last velocities by the extreme displacement in the last step.
        var h = frames(x: [0, 0, 10])
        h[2].box.origin.y -= 10
        let result = predict(h)
        let common = try XCTUnwrap(result.hint(for: 101, at: 0.06, inside: screen))
        XCTAssertEqual(common, CGPoint(x: 25, y: -85))
        XCTAssertNil(result.hint(for: 102, at: 0.06, inside: screen))
        XCTAssertNil(result.hint(for: 101, at: 0.07, inside: screen))
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: screen, covered: [h[2].box.offsetBy(dx: 15, dy: -15)]))
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: screen, interrupted: true))
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: .init(x: 15, y: -95, width: 10, height: 10)))
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: .infinite))
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: screen, covered: [.null]))
    }

    func testOneUncertainAxisBlocksTheWholeHint() {
        let result = predict(frames(x: [0, 0, 10]))
        XCTAssertNotNil(result.bounds)
        XCTAssertEqual(result.hold, .ambiguous)
        XCTAssertNil(result.hint(for: 101, at: 0.06, inside: screen))
        let latency = predict(frames(x: [0, 10, 20]), acceleration: 0, delay: 0.01...0.05)
        XCTAssertEqual(latency.hold, .ambiguous)
        XCTAssertNil(latency.hint(for: 101, at: 0.06, inside: screen))
    }

    func testUncertaintyIncludesClockErrorAndScreenGrid() {
        let h = frames(x: [-45, -35, -25])
        XCTAssertNotNil(predict(h, acceleration: 0).hint(for: 101, at: 0.06, inside: screen))
        XCTAssertEqual(predict(h, error: 0.75, jitter: 0.003, acceleration: 0).hold, .ambiguous)
        let narrow = frames(x: [0.5, 0.5, 0.5], size: 2.25)
        let result = predict(narrow, error: 0.1, acceleration: 0)
        XCTAssertEqual(result.hold, .grid)
        XCTAssertNotNil(predict(narrow, error: 0.1, grid: 0.5, acceleration: 0).hint(for: 101, at: 0.06, inside: screen))
    }

    func testInvalidOrLostAuthorityNeverReusesAnEarlierHint() {
        let good = frames(x: [0, 10, 20])
        for i in 0..<8 {
            var h = good
            switch i {
            case 0: h[1].key = 202
            case 1: h[0].visible = false
            case 2: h[1].at = h[0].at
            case 3: h[0].box.size.width += 1
            case 4: h[2].box = .infinite
            case 5: h[0].at = .nan
            case 6: h.removeFirst(2)
            default: h[0].box = .null
            }
            XCTAssertEqual(predict(h, acceleration: 0).hold, .invalid)
        }
        XCTAssertEqual(predict(good, error: -0.1).hold, .invalid)
        XCTAssertEqual(predict(good, grid: 0).hold, .invalid)
        XCTAssertEqual(predict(good, jitter: .infinity).hold, .invalid)
        XCTAssertEqual(predict(good, delay: 0.2...0.3).hold, .invalid)
        XCTAssertEqual(predict(frames(x: [0, 10, -100])).hold, .inconsistent)
    }
}
