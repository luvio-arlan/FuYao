import XCTest
@testable import FuYaoKit

final class PanelAvoidanceTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1300, height: 800)
    private let card = CGSize(width: 358, height: 50)
    private func box(_ top: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height)
    }

    func testFullScreenRegionDoesNotMaskSmallerControls() {
        let near = box(Spot.home.top(card: card, in: screen), size: card)
        for objects in [[near, screen], [screen, near]] {
            let top = Spot.home.top(card: card, in: screen, avoiding: objects)
            XCTAssertFalse(box(top, size: card).intersects(near))
            XCTAssertEqual(top, Spot.home.top(card: card, in: screen, avoiding: [near]))
        }
    }

    func testUnplaceableCardKeepsItsCenterVisible() {
        XCTAssertEqual(Spot.home.top(card: .init(width: 1400, height: 920), in: screen),
                       CGPoint(x: screen.midX, y: screen.maxY - 10))
    }

    func testDragIsMeasuredFromMouseDownAndNeverBecomesAnAccidentalTap() {
        let displaced = CGPoint(x: -562, y: 640)
        var press = PanelDrag(from: .init(x: -640, y: 620), top: displaced)
        XCTAssertNil(press.move(to: .init(x: -642, y: 618)))
        XCTAssertNil(press.move(to: .init(x: -640, y: 623)))
        XCTAssertFalse(press.moved)
        XCTAssertEqual(press.move(to: .init(x: -633, y: 611)), .init(x: -555, y: 631))
        XCTAssertTrue(press.moved)
        XCTAssertEqual(press.move(to: press.start), displaced)
        XCTAssertTrue(press.moved)
    }

    func testPressTakesPriorityOverNumberLabelsWhenAllCannotFit() {
        let narrow = CGRect(x: 0, y: 0, width: 470, height: 260)
        let toolbar = CGRect(x: 114, y: 197, width: 235, height: 51)
        let labels = [CGRect(x: 20, y: 8, width: 430, height: 176),
                      CGRect(x: 50, y: 16, width: 338, height: 170)]
        let top = Spot.home.top(card: card, in: narrow, avoiding: labels, protecting: toolbar)
        XCTAssertLessThanOrEqual(top.y, toolbar.minY - 12)
        XCTAssertTrue(narrow.contains(box(top, size: card)))
        XCTAssertEqual(top, Spot.home.top(card: card, in: narrow, avoiding: labels.reversed(), protecting: toolbar))
    }

    /// Exhaustive integer-grid oracle for small synthetic monitors. Include
    /// shared boundaries, negative origins and dense, overlapping controls.
    func testSweepAgreesWithIntegerGrid() {
        let view = CGRect(x: -65, y: -35, width: 96, height: 78)
        let size = CGSize(width: 22, height: 10)
        let home = Spot.home.top(card: size, in: view)
        var state: UInt64 = 20270101
        func draw(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 32) % upper
        }
        for i in 0..<35 {
            let boxes = (0..<1 + i % 8).map { _ in
                CGRect(x: draw(96) - 65, y: draw(78) - 35, width: draw(28) + 3, height: draw(20) + 3)
            }
            let action = boxes[0], rest = Array(boxes.dropFirst())
            let pick = Spot.home.top(card: size, in: view, avoiding: rest, protecting: action)
            let enlarged = boxes.map { $0.insetBy(dx: -12, dy: -12) }
            func score(_ t: CGPoint) -> (Int, Int, CGFloat) {
                let panel = box(t, size: size)
                let hits = enlarged.dropFirst().reduce(0) { n, r in n + (panel.intersects(r) ? 1 : 0) }
                return (panel.intersects(enlarged[0]) ? 1 : 0, hits, hypot(t.x - home.x, t.y - home.y))
            }
            let actual = score(pick)
            for y in -15...33 {
                for x in -44...10 {
                    let p = CGPoint(x: x, y: y)
                    if score(p) < actual { XCTFail("Case \(i) has a better spot \(p) than \(pick)"); return }
                }
            }
        }
    }

    func testTopToolbarRemainsReachableAndReturnsHome() {
        let toolbar = CGRect(x: 610, y: 730, width: 100, height: 35)
        let home = Spot.home.top(card: card, in: screen)
        let adjusted = Spot.home.top(card: card, in: screen, avoiding: [toolbar])
        let moved = box(adjusted, size: card)
        XCTAssertNotEqual(home, adjusted)
        XCTAssertEqual(adjusted.x, home.x)
        XCTAssertLessThanOrEqual(adjusted.y, toolbar.minY - 10)
        XCTAssertFalse(moved.intersects(toolbar))
        XCTAssertEqual(Spot.home.top(card: card, in: screen, avoiding: []), home)
    }

    func testNumbersAndSecondScreenRespectTheChosenSpot() {
        let chosen = Spot(x: 0.18, y: 61)
        let monitor = screen.offsetBy(dx: -1300, dy: -428)
        let old = chosen.top(card: card, in: monitor)
        let other = box(Spot.home.top(card: card, in: screen), size: card)
        XCTAssertEqual(chosen.top(card: card, in: monitor, avoiding: [other, .null, .infinite]), old)
        let targets = [box(old, size: card), CGRect(x: -1290, y: 90, width: 650, height: 188)]
        let new = chosen.top(card: card, in: monitor, avoiding: targets)
        let r = box(new, size: card)
        XCTAssertTrue(monitor.contains(r))
        XCTAssertFalse(targets.contains { $0.intersects(r) })
        XCTAssertEqual(chosen.top(card: card, in: monitor, avoiding: targets.reversed()), new)
    }

    func testDenseFormStaysInBoundsWithoutResettingTheAnchor() {
        let targets = (0..<24).map { n in
            CGRect(x: 360 + (n % 4) * 135, y: 712 - (n / 4) * 70, width: 118, height: 40)
        }
        for size in [card, CGSize(width: 90, height: 96), CGSize(width: 420, height: 340)] {
            let adjusted = Spot.home.top(card: size, in: screen, avoiding: targets)
            let r = box(adjusted, size: size)
            XCTAssertTrue(screen.contains(r))
            XCTAssertFalse(targets.contains { r.intersects($0) })
            XCTAssertEqual(Spot.home.top(card: size, in: screen, avoiding: [screen]), Spot.home.top(card: size, in: screen))
        }
    }
}
