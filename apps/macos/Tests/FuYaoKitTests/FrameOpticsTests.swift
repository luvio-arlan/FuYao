import Foundation
import XCTest
@testable import FuYaoKit

final class FrameOpticsTests: XCTestCase {
    private func flat(_ grays: [UInt8], count: Int) throws -> ShotFilm {
        var pixels = Data()
        for gray in grays {
            pixels.append(Data(repeating: gray, count: count * 16 * 16 * 3))
        }
        return try ShotFilm(rgb: pixels, width: 16, height: 16, fps: 10)
    }

    func testCutIsNotAction() throws {
        let film = try flat([33,232,84], count: 20)
        let values = try film.measure(0..<60)
        XCTAssertEqual(FrameOptics.transitions(values).cuts, [20,40])
        XCTAssertEqual(values.map(\.luma), [33,232,84].flatMap { Array(repeating: $0, count: 20) } as [UInt8])
        XCTAssertEqual(values[20].delta, 199 * 100)
        XCTAssertEqual(values[39].delta, 0)
        XCTAssertEqual(try film.measure(20..<30), Array(values[20..<30]))
        XCTAssertEqual(try film.measure(40..<41), [values[40]])
        XCTAssertTrue(values.allSatisfy { $0.detail == 0 && $0.color == 0 && $0.contrast == 0 })
    }

    func testSwappingHalvesKeepsSameHistogramAndLuma() throws {
        let red = Array(repeating: [255,0,0] as [UInt8], count: 128).flatMap { $0 }
        let blue = Array(repeating: [0,0,255] as [UInt8], count: 128).flatMap { $0 }
        var pixels = Data([1,2,3,4,5])
        for pair in [red + blue, blue + red] {
            for _ in 0..<8 { pixels.append(contentsOf: pair) }
        }
        let film = try ShotFilm(rgb: pixels.dropFirst(5), width: 16, height: 16, fps: 4)
        let values = try film.measure(0..<16)
        XCTAssertEqual(FrameOptics.transitions(values).cuts, [8])
        XCTAssertEqual(values[7].luma, values[8].luma)
        XCTAssertGreaterThan(values[8].color, 0)
        XCTAssertGreaterThan(values[8].detail, 0)
        XCTAssertGreaterThan(values[8].contrast, 0)
    }

    func testSmoothDriftAndSteadyFastChangeAreNotSeriesOfHardCuts() throws {
        let film = try flat(Array(stride(from: UInt8(0), through: 250, by: 5)), count: 1)
        XCTAssertEqual(FrameOptics.transitions(try film.measure(0..<51)).cuts, [])
        let jump = try flat([0,35,70,105,140,175,210,245], count: 1)
        XCTAssertEqual(FrameOptics.transitions(try jump.measure(0..<8)).cuts, [])
        XCTAssertEqual(FrameOptics.transitions([]).cuts, [])
    }

    func testRejectsBadOrPartialFrameBuffersBeforeAccess() throws {
        let frame = Data(count: 16 * 16 * 3)
        for (w,h,f) in [(0,16,1), (16,-1,4), (16,16,0), (16,16,121), (Int.max,Int.max,1), (32,32,30)] {
            XCTAssertThrowsError(try ShotFilm(rgb: frame, width: w, height: h, fps: f))
        }
        XCTAssertThrowsError(try ShotFilm(rgb: Data(), width: 16, height: 16, fps: 60))
        XCTAssertThrowsError(try ShotFilm(rgb: frame.dropLast(), width: 16, height: 16, fps: 60))
        let film = try flat([0,100], count: 8)
        XCTAssertThrowsError(try film.measure(-1..<4))
        XCTAssertThrowsError(try film.measure(0..<17))
        XCTAssertThrowsError(try film.measure(8..<8))
    }
}
