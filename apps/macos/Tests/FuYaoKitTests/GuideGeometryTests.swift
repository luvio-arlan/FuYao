import XCTest
@testable import FuYaoKit

final class GuideGeometryTests: XCTestCase {
    func testSpokenDirectionsFollowWindowNotDisplay() throws {
        for origin in [CGPoint.zero, .init(x:-1290,y:140), .init(x:240,y:-890)] {
            let window = CGRect(origin: origin,size: .init(width:600,height:480))
            for (n, expected) in GuideLocation.allCases.enumerated() {
                let x = window.minX + 70 + CGFloat(n % 3) * 200
                let y = window.minY + 66 + CGFloat(n / 3) * 160
                let target = CGRect(x:x, y:y,width:60,height:28)
                let location = try XCTUnwrap(GuideLocation(control:target,window:window))
                XCTAssertEqual(location,expected)
                XCTAssertTrue(location.describe("Send").contains("Send"))
            }
            XCTAssertNil(GuideLocation(control:window.offsetBy(dx:650,dy:0),window:window))
            XCTAssertNil(GuideLocation(control:.infinite,window:window))
        }
    }

    func testOnCornersAndNonPrimaryMonitors() throws {
        for origin in [CGPoint.zero, .init(x: -1440, y: 267), .init(x: 540, y: -880)] {
            let screen = CGRect(origin: origin, size: .init(width: 1440, height: 880))
            for x in [screen.minX, screen.midX, screen.maxX - 28] {
                for y in [screen.minY, screen.midY, screen.maxY - 24] {
                    let target = CGRect(x: x, y: y, width: 28, height: 24)
                    let p = try XCTUnwrap(GuidePlacement(target: target, label: .init(width: 183, height: 42), screen: screen))
                    XCTAssertTrue(screen.contains(p.tag))
                    XCTAssertFalse(target.intersects(p.tag))
                    XCTAssertTrue(p.extent.contains(p.tag))
                    XCTAssertTrue(p.extent.contains(p.ring))
                    XCTAssertTrue(p.ring.contains(CGPoint(x: target.midX, y: target.midY)))
                    XCTAssertLessThanOrEqual(p.ring.maxX, screen.maxX)
                    XCTAssertGreaterThanOrEqual(p.ring.minY, screen.minY)
                    XCTAssertGreaterThan(hypot(p.tip.x - p.start.x, p.tip.y - p.start.y), 12)
                }
            }
        }
    }

    func testAvoidsEarlierCaptionsAndControlBar() throws {
        let screen = CGRect(x: 0, y: 0, width: 1024, height: 700)
        let target = CGRect(x: 450, y: 145, width: 112, height: 35)
        let bar = CGRect(x: 300, y: 30, width: 390, height: 88)
        var avoid = [bar]
        for _ in 0..<3 {
            let p = try XCTUnwrap(GuidePlacement(target: target, label: .init(width: 134, height: 34), screen: screen, avoiding: avoid))
            XCTAssertTrue(avoid.allSatisfy { !$0.intersects(p.tag) })
            XCTAssertTrue(p.tag.intersection(target).isNull)
            avoid.append(p.tag)
        }
    }

    func testInvalidBoundsAndClipping() throws {
        let s = CGRect(x: 0, y: 0, width: 1280, height: 800), label = CGSize(width: 88, height: 32)
        for rect in [CGRect.null, .infinite, .zero, CGRect(x: -120, y: 8, width: 78, height: 10)] {
            XCTAssertNil(GuidePlacement(target: rect, label: label, screen: s))
        }
        let wide = CGRect(x: -10, y: 20, width: 160, height: 60)
        let p = try XCTUnwrap(GuidePlacement(target: wide, label: label, screen: s))
        XCTAssertTrue(s.contains(p.ring))
    }

    func testCrowdedScreenDoesNotSacrificeAnotherControl() {
        let screen = CGRect(x: -320, y: 400, width: 320, height: 240)
        let button = CGRect(x: -188, y: 502, width: 56, height: 36)
        let label = CGSize(width: 152, height: 34)
        XCTAssertNotNil(GuidePlacement(target: button, label: label, screen: screen))
        let otherControls = [CGRect(x: -320, y: 400, width: 320, height: 86),
                             CGRect(x: -320, y: 554, width: 320, height: 86)]
        XCTAssertNil(GuidePlacement(target: button, label: label, screen: screen, avoiding: otherControls))
    }

    func testTranslateTheWindowOnlyWhenEveryStrokeMovesTogether() throws {
        let screen = CGRect(x: -1440, y: -800, width: 1440, height: 800)
        let target = CGRect(x: -1010, y: -430, width: 100, height: 24)
        func place(_ rect: CGRect, avoiding: [CGRect] = []) throws -> GuidePlacement {
            try XCTUnwrap(GuidePlacement(target: rect, label: .init(width: 170, height: 34),
                                         screen: screen, avoiding: [rect] + avoiding))
        }
        let original = try place(target)
        for delta in -240...480 {
            let moved = try place(target.offsetBy(dx: CGFloat(delta), dy: 21))
            XCTAssertTrue(moved.sameDrawing(as: original))
        }
        // A rounded caption may remain still while the ring moves or clips.
        XCTAssertFalse(try place(target.offsetBy(dx: 0.25, dy: 0)).sameDrawing(as: original))
        XCTAssertFalse(try place(target.insetBy(dx: 0, dy: 1)).sameDrawing(as: original))
        XCTAssertFalse(try place(target, avoiding: [original.tag]).sameDrawing(as: original))
        XCTAssertFalse(try place(target.offsetBy(dx: -470, dy: 0)).sameDrawing(as: original))
    }

    func testRefreshCoalescesBurstsAndReplacesLateProbe() throws {
        var c = GuideCadence()
        XCTAssertEqual(c.notify(at: 10, hz: 120), 10)
        for _ in 0..<100 {
            XCTAssertNil(c.notify(at: 10.0001, hz: 120))
        }
        // Some providers notify just before committing geometry.
        let tail = try XCTUnwrap(c.finished(start: 10.0002, end: 10.001, moved: false, hz: 120))
        XCTAssertGreaterThanOrEqual(tail, 10.045)
        let next = try XCTUnwrap(c.notify(at: 10.002, hz: 120))
        XCTAssertEqual(next, 10.0002 + 1.0/120, accuracy: 1e-9)
        XCTAssertLessThan(next, tail)
        XCTAssertNil(c.notify(at: 10.003, hz: 120))
        let follow = try XCTUnwrap(c.finished(start: next, end: next + 0.001, moved: true, hz: 120))
        XCTAssertEqual(follow, next + 1.0/120, accuracy: 1e-9)
        let last = try XCTUnwrap(c.finished(start: follow, end: follow + 0.001, moved: false, hz: 120))
        XCTAssertLessThanOrEqual(last, 10.063)
        XCTAssertNil(c.finished(start: last, end: last + 0.002, moved: true, hz: 120))
        XCTAssertEqual(c.notify(at: 90, hz: 60), 90)
    }

    func testSlowGeometryReadsBackOffEvenDuringNotificationStorm() throws {
        for rate in [0, 24, 60, 90, 120, 240] {
            var c = GuideCadence()
            var start = try XCTUnwrap(c.notify(at: 0, hz: rate))
            for _ in 0..<100 {
                let end = start + 0.027
                let follow = c.finished(start: start, end: end, moved: true, hz: rate)
                let scheduled = try XCTUnwrap(c.notify(at: end, hz: rate) ?? follow)
                XCTAssertGreaterThanOrEqual(scheduled - start, 0.108 - 1e-9)
                start = scheduled
            }
        }
    }

    /// Continuous translation at 600 pt/s. Each display tick signals that
    /// geometry has changed, then samples the last completed read at frame end.
    func testMovingGuideWithVirtualDisplayAndSerialReader() {
        for hz in [60, 90, 120] {
            let period = 1 / Double(hz)
            for cost in [0.001, 0.027] {
                func simulate(legacy: Bool) -> (outside: Int, reads: Int) {
                    var cadence = GuideCadence()
                    var busyUntil = 0.0, due: Double?
                    var frames: [(ready: Double, position: Double)] = [(0, 0)]
                    for tick in 0..<hz {
                        let now = max(busyUntil, Double(tick) * period)
                        if legacy {
                            if due == nil { due = now + 0.045 }
                        } else if let next = cadence.notify(at: now, hz: hz) {
                            due = next
                        }
                        while let start = due, start < Double(tick + 1) * period - 1e-9 {
                            busyUntil = start + cost
                            frames.append((busyUntil, start * 600))
                            due = legacy ? nil : cadence.finished(start: start, end: busyUntil, moved: true, hz: hz)
                        }
                    }
                    let outside = (1...hz).filter { tick in
                        let t = Double(tick) * period
                        let shown = frames.last { $0.ready <= t }?.position ?? 0
                        return t * 600 - shown > 12
                    }
                    return (outside.count, frames.count - 1)
                }
                let old = simulate(legacy: true), new = simulate(legacy: false)
                if ProcessInfo.processInfo.environment["FUYAO_MEASURE_GUIDE"] == "1" {
                    print("Guide \(hz)Hz, \(cost)s read · fixed \(old), adaptive \(new)")
                }
                if cost == 0.001 {
                    XCTAssertGreaterThanOrEqual(old.outside, hz / 2)
                    XCTAssertEqual(new.outside, 0)
                    XCTAssertLessThanOrEqual(new.reads, hz)
                } else {
                    // Slow providers cannot follow a target this small at
                    // this speed. Keep main-thread occupancy bounded.
                    XCTAssertLessThanOrEqual(new.reads, 10)
                    XCTAssertGreaterThan(new.outside, 0)
                }
            }
        }
    }
}
