import XCTest
@testable import FuYaoKit

final class VisualRegionTests: XCTestCase {
    private let window = CGRect(x: -1460.75, y: -531, width: 1120.5, height: 790.75)

    func testPreserveSurroundingTextIncludingLongerSuffix() throws {
        let box = CGRect(x: -950, y: -250, width: 52, height: 23)
        let region = try XCTUnwrap(VisualRegion(window: window, pixels: .init(width: 1681, height: 1186), target: box))
        XCTAssertTrue(region.bounds.contains(box.insetBy(dx: -110, dy: -44)))
        XCTAssertLessThan(region.bounds.width * region.bounds.height, window.width * window.height / 8)
        XCTAssertEqual(region.crop, region.crop.integral)
    }

    func testAllEdgesNonIntegralRetinaAndNegativeMonitors() throws {
        for w in [645, 1121, 1681, 2241, 2880] {
            let pixels = CGSize(width: w, height: Int(Double(w) * 0.706))
            for x in [window.minX, window.minX + 0.1, window.midX, window.maxX - 45] {
                for y in [window.minY, window.minY + 0.1, window.midY, window.maxY - 23] {
                    let box = CGRect(x: x, y: y, width: 45, height: 23)
                    let r = try XCTUnwrap(VisualRegion(window: window, pixels: pixels, target: box))
                    XCTAssertTrue(CGRect(origin: .zero, size: pixels).contains(r.crop))
                    XCTAssertTrue(r.bounds.contains(box))
                    XCTAssertTrue(window.contains(r.bounds))
                    let local = CGRect(x: (box.minX - r.bounds.minX) / r.bounds.width,
                                       y: (r.bounds.maxY - box.maxY) / r.bounds.height,
                                       width: box.width / r.bounds.width, height: box.height / r.bounds.height)
                    let back = VisualRegion.project(local, in: r.bounds)
                    XCTAssertEqual(back.minX, box.minX, accuracy: 1e-8)
                    XCTAssertEqual(back.maxY, box.maxY, accuracy: 1e-8)
                    XCTAssertEqual(back.width, box.width, accuracy: 1e-8)
                    XCTAssertEqual(back.height, box.height, accuracy: 1e-8)
                }
            }
        }
    }

    func testRejectMissingOrInvalidGeometry() {
        let box = CGRect(x: -950, y: -250, width: 50, height: 20)
        for size in [CGSize.zero, CGSize(width: 90.5, height: 90), CGSize(width: CGFloat.nan, height: 900)] {
            XCTAssertNil(VisualRegion(window: window, pixels: size, target: box))
        }
        for r in [CGRect.null, .infinite, .zero, box.offsetBy(dx: 600, dy: 0)] {
            XCTAssertNil(VisualRegion(window: window, pixels: window.integral.size, target: r))
        }
    }
}
