import XCTest
@testable import FuYaoKit

final class VisualTilesTests: XCTestCase {
    private let bounds = CGRect(x: -80, y: -60, width: 540, height: 352)
    private let text = CGRect(x: 158, y: 98, width: 48, height: 16)

    private func grid(_ changed: [(Int, Int)] = [], components: Int = 1,
                      shift: Double = 0, rowPad: Int = 0) throws -> VisualTiles {
        let row = 540 * components + rowPad
        var data = [UInt8](repeating: 250, count: row * 352)
        for (x, y) in changed {
            data[y * row + x * components] = 22
        }
        return try XCTUnwrap(data.withUnsafeBytes {
            VisualTiles($0, width: 540, height: 352, row: row, channels: components,
                        bounds: bounds.offsetBy(dx: shift, dy: 0))
        })
    }

    func testSameLabelOnAnotherRecordStillChangesTheSurroundings() throws {
        let first = try grid()
        let otherRow = try grid([(260, 134)])
        XCTAssertEqual(first.check(otherRow, around: text), .changed)
        let suffix = try grid([(321, 162)])
        XCTAssertEqual(first.check(suffix, around: text), .changed)
        let farTicker = try grid([(530, 20)])
        XCTAssertEqual(first.check(farTicker, around: text), .stable)
        XCTAssertEqual(first.check(try grid(rowPad: 13), around: text), .stable)
    }

    func testDifferentPixelsInTheCoreRequireIndependentTextEvidence() throws {
        let first = try grid(components: 4)
        XCTAssertEqual(first.check(try grid([(254, 162)], components: 4), around: text), .inside)
        XCTAssertEqual(first.check(try grid([(254, 162), (261, 134)], components: 4), around: text), .changed)
        XCTAssertEqual(first.check(try grid(), around: text), .unknown)
        XCTAssertEqual(first.check(try grid(components: 4, shift: 1), around: text), .unknown)
        XCTAssertEqual(first.check(first, around: bounds), .unknown)
        XCTAssertEqual(first.check(first, around: .null), .unknown)
    }

    func testInvalidAndPartialImagesCannotSupplyEvidence() {
        let pixels = [UInt8](repeating: 0, count: 540 * 352 - 1)
        pixels.withUnsafeBytes { p in
            for (w,h,row,c) in [(540,352,540,1), (540,350,20,1), (12,15,54,3),
                                (0,352,540,1), (1,1,4,4), (Int.max,352,540,1), (80,3,Int.max,1)] {
                XCTAssertNil(VisualTiles(p, width: w, height: h, row: row, channels: c, bounds: bounds))
            }
        }
    }
}
