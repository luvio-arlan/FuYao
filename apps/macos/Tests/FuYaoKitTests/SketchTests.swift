import XCTest

@testable import FuYaoKit

/// 说一句话，屏幕上就有；下一句接着改它。全程在本机，不接模型。
@MainActor
final class SketchTests: XCTestCase {
    private var drawn: [Sketchpad.Change] = []

    private func engine() -> TaskEngine {
        drawn = []
        let e = TaskEngine(support: nil)
        e.pad.onChange = { [weak self] in
            self?.drawn.append($0)
            return true
        }
        return e
    }

    private func settle(_ e: TaskEngine) async {
        for _ in 0..<300 where e.busy { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(e.busy)
    }

    private func say(_ text: String, _ e: TaskEngine) async {
        e.submit(text)
        await settle(e)
    }

    func testHeartThenBlueKeepsOneHeart() async throws {
        let e = engine()
        await say("在屏幕上画一个爱心", e)
        let heart = try XCTUnwrap(e.pad.items.first)
        XCTAssertEqual(heart.shape, .heart)
        XCTAssertEqual(heart.color, "red")
        XCTAssertTrue(CGRect(origin: .zero, size: Sketchpad.canvas).contains(heart.bounds), "整颗心都在屏幕里")

        await say("改成蓝色", e)
        XCTAssertEqual(e.pad.items.map(\.id), [heart.id], "改的是刚才那颗，不是再画一颗")
        XCTAssertEqual(e.pad.items.first?.color, "blue")
        XCTAssertEqual(e.pad.items.first?.strokes, heart.strokes)
        guard case .draw(_, redraw: false) = try XCTUnwrap(drawn.last) else { return XCTFail("改颜色不该重新落笔") }
        XCTAssertEqual(e.egressBytes, 0)
    }

    func testWrittenWordsAndErasing() async throws {
        let e = engine()
        await say("在屏幕上写你好扶摇", e)
        XCTAssertEqual(e.pad.items.first?.text, "你好扶摇")
        await say("在屏幕上画一个星星", e)
        XCTAssertEqual(e.pad.items.count, 2)
        XCTAssertFalse(e.pad.items[0].bounds.intersects(e.pad.items[1].bounds), "后画的放到空处，不压住前一样")
        e.eraseDrawing()
        XCTAssertTrue(e.pad.isEmpty)
    }

    /// 没画到屏幕上，就不能说画好了。
    func testAFailedStrokeIsNotReportedAsDrawn() async {
        let e = engine()
        e.pad.onChange = { _ in false }
        await say("在屏幕上画一个爱心", e)
        XCTAssertTrue(e.pad.isEmpty)
        XCTAssertEqual(e.notice?.kind, .attention)
    }

    func testCanvasUnitsSurviveTheRoundTrip() {
        for screen in [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: -1920, y: 40, width: 1920, height: 1080)] {
            let f = SketchFrame(screen: screen), r = CGRect(x: 300, y: 200, width: 400, height: 100)
            let a = f.point(r.origin), b = f.point(CGPoint(x: r.maxX, y: r.maxY))
            XCTAssertTrue(screen.contains(a) && screen.contains(b))
            let back = f.canvas(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
            XCTAssertEqual(back.minX, r.minX, accuracy: 0.01)
            XCTAssertEqual(back.maxY, r.maxY, accuracy: 0.01)
        }
    }
}
