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
}
