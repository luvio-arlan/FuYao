import Foundation
import XCTest
@testable import FuYaoKit

private actor ReadLog {
    var events = [ShotReaders.Progress]()
    func append(_ progress: ShotReaders.Progress) { events.append(progress) }
}

@MainActor final class ShotReadersTests: XCTestCase {
    private func film(_ grays: [UInt8], hold: Int = 20) throws -> ShotFilm {
        var pixels = Data()
        for gray in grays {
            pixels.append(Data(repeating: gray, count: hold * 16 * 16 * 3))
        }
        return try ShotFilm(rgb: pixels, width: 16, height: 16, fps: 10)
    }

    func testReadersPreserveEveryFrameAtArbitrarySeams() async throws {
        let source = try film([10,80,190,75,245,140,65,205], hold: 129)
        let serial = try await ShotReaders.read(source, workers: 1, chunk: 64)
        XCTAssertEqual(serial.cuts, (1..<8).map { $0 * 129 })
        for (workers, chunk) in [(4,1),(3,17),(8,43),(2,129)] {
            let log = ReadLog()
            let parallel = try await ShotReaders.read(source, workers: workers, chunk: chunk) { await log.append($0) }
            XCTAssertEqual(parallel, serial)
            let events = await log.events
            var seen = Set<Int>()
            for event in events {
                XCTAssertEqual(source.id, event.source)
                XCTAssertEqual(event.total, source.count)
                XCTAssertTrue(seen.isDisjoint(with: event.range))
                seen.formUnion(event.range)
                XCTAssertEqual(event.completed, seen.count)
                XCTAssertLessThanOrEqual(event.range.count, chunk)
            }
            XCTAssertEqual(seen, Set(0..<1032))
        }
    }

    func testEveryLegalWindowExactlyOnceAndNoFalseMotion() async throws {
        let source = try film([33,232,84])
        let map = try await ShotReaders.read(source, workers: 2)
        let roles: [ShotRole] = [.opening, .action, .closing]
        let choices = try map.propose(length: 10, roles: roles)
        XCTAssertEqual(choices.count, 33)
        XCTAssertEqual(Set(choices.map(\.id)).count, 33)
        for shot in choices {
            XCTAssertEqual(shot.motif, shot.start / 20)
            XCTAssertEqual(shot.start, shot.id)
            XCTAssertEqual(shot.end, shot.start + 10)
            XCTAssertEqual(shot.first, shot.last)
            XCTAssertEqual(shot.start / 20, (shot.end - 1) / 20)
            XCTAssertEqual(shot.scores.count, 3)
        }
        XCTAssertEqual(try map.propose(length: 20, roles: roles).map(\.id), [0,20,40])
        XCTAssertEqual(try map.propose(length: 21, roles: roles), [])
        let chosen = try XCTUnwrap(ShotAllocator.choose(choices, slots: 3))
        XCTAssertEqual(chosen.ids.map { $0 / 20 }, [0,1,2])
        XCTAssertThrowsError(try map.propose(length: 0, roles: roles))
        XCTAssertThrowsError(try map.propose(length: Int.max, roles: roles))
        XCTAssertThrowsError(try map.propose(length: 4, roles: []))
        XCTAssertThrowsError(try map.propose(length: 4, roles: Array(repeating: .detail, count: 33)))
    }

    func testActionChoosesMotionWithinAShotNotAFlashAtTheCut() async throws {
        var gray = Array(repeating: UInt8(12), count: 30)
        gray += (0..<30).map { UInt8(180 + $0 % 2 * 15) }
        gray += Array(repeating: 33, count: 30)
        let map = try await ShotReaders.read(film(gray, hold: 1), workers: 4)
        XCTAssertEqual(map.cuts, [30,60])
        let options = try map.propose(length: 20, roles: [.action])
        let winner = try XCTUnwrap(options.max { $0.scores[0] < $1.scores[0] })
        XCTAssertEqual(winner.motif, 1)
    }

    func testRejectsUnsafeFanoutAndHonorsStopDuringDelivery() async throws {
        let source = try film([5,99,235,12])
        for (workers, chunk) in [(0,1),(1000,2),(1,0),(1,Int.max)] {
            do {
                _ = try await ShotReaders.read(source, workers: workers, chunk: chunk)
                XCTFail("invalid work limits")
            } catch ShotReaders.Issue.invalidBudget {}
        }
        let log = ReadLog()
        let task = Task {
            try await ShotReaders.read(source, workers: 3, chunk: 1) { progress in
                await log.append(progress)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await task.value; XCTFail("a cancelled batch must not publish") }
        catch is CancellationError {}
        let count = await log.events.count
        XCTAssertEqual(count, 1)
        do {
            _ = try await ShotReaders.read(source, workers: 1, chunk: 100) { _ in throw CancellationError() }
            XCTFail("do not publish after the last callback rejected the result")
        } catch is CancellationError {}
    }

    func testSingleFrameCannotFillAClip() async throws {
        let map = try await ShotReaders.read(film([0], hold: 1), workers: 4)
        XCTAssertThrowsError(try map.propose(length: 2, roles: [.detail]))
    }

    func testOneFrameFlashIsAForbiddenFrameNotASecondScene() async throws {
        var gray = Array(repeating: UInt8(92), count: 60)
        gray[16] = 255
        gray[44] = 0
        let source = try film(gray, hold: 1)
        let map = try await ShotReaders.read(source, workers: 3, chunk: 17)
        XCTAssertEqual(map.cuts, [])
        let shots = try map.propose(length: 10, roles: [.action, .closing])
        XCTAssertEqual(shots.count, 31)
        XCTAssertEqual(Set(shots.map(\.motif)), [0])
        XCTAssertFalse(shots.contains { shot in [16,44].contains { (shot.start..<shot.end).contains($0) } })
        XCTAssertNil(try ShotAllocator.choose(shots, slots: 2))
    }

    func testBriefInsertBetweenTwoDifferentScenesMustKeepItsBoundaries() async throws {
        let start = Array(repeating: UInt8(95), count: 16)
        let end = Array(repeating: UInt8(205), count: 16)
        let source = try film(start + [255] + end, hold: 1)
        let map = try await ShotReaders.read(source, workers: 2, chunk: 17)
        XCTAssertEqual(map.cuts, [16,17])
    }

    func testSmallButWidespreadStepIsDetectedAgainstAQuietBackground() async throws {
        let source = try film([105,118,103,114,107,119,108,117,107])
        let map = try await ShotReaders.read(source, workers: 4, chunk: 1)
        XCTAssertEqual(map.cuts, (1..<9).map { $0 * 20 })
    }
}
