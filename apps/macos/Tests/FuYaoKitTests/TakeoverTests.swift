import XCTest
@testable import FuYaoKit

final class TakeoverTests: XCTestCase {
    func testDeliberateMoveDuringDesktopWorkTakesOver() {
        var sensor = TakeoverMovement()
        for i in 0..<6 {
            XCTAssertFalse(sensor.move(dx: 4, dy: 0, time: Double(i) / 60))
        }
        XCTAssertTrue(sensor.move(dx: 5, dy: 0, time: 6.0 / 60))
        XCTAssertTrue(sensor.move(dx: 0, dy: -35, time: 2))
    }

    func testTremorAndOldMovementDoNotAccumulate() {
        var sensor = TakeoverMovement()
        for i in 0..<600 {
            XCTAssertFalse(sensor.move(dx: i.isMultiple(of: 2) ? 3 : -3, dy: 0.2, time: Double(i) / 120))
        }
        XCTAssertFalse(sensor.move(dx: 15, dy: 0, time: 7))
        XCTAssertFalse(sensor.move(dx: 20, dy: 0, time: 8))
        XCTAssertFalse(sensor.move(dx: 20, dy: 0, time: 1))
    }

    func testMotionCanCrossThePreviousTimeBucket() {
        var sensor = TakeoverMovement()
        XCTAssertFalse(sensor.move(dx:1,dy:0,time:0))
        XCTAssertFalse(sensor.move(dx:16,dy:0,time:0.305))
        XCTAssertTrue(sensor.move(dx:14,dy:0,time:0.325))
        XCTAssertEqual(sensor.onset,0.305)
        XCTAssertFalse(sensor.move(dx:.nan,dy:0,time:0.4))
    }

    #if !FUYAO_PORTABLE
    @MainActor
    func testPassiveModesAndExplicitDecisionsKeepTheirFocus() {
        let engine = TaskEngine(support: nil)
        engine.phase = .thinking
        XCTAssertFalse(engine.yieldsToInput)
        engine.actuator.workingApp = .current
        XCTAssertTrue(engine.yieldsToInput)
        for i in [Interaction.ask, .guide, .web] {
            engine.interaction = i
            XCTAssertFalse(engine.yieldsToInput)
        }
        engine.interaction = .auto
        engine.textOnly = true
        XCTAssertFalse(engine.yieldsToInput)
        engine.textOnly = false
        engine.phase = .idle
        XCTAssertFalse(engine.yieldsToInput)
    }
    #endif
}
