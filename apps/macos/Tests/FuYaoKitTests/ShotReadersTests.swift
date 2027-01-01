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

    func testPulseDurationInSecondsAndReturnToDifferentScene() async throws {
        for (fps, maximum) in [(15, 2), (30, 4), (60, 9)] {
            let p = 2 * fps
            var rgb = Data(repeating: 35, count: 16 * 16 * 3 * p)
            rgb.append(Data(repeating: 255, count: 16 * 16 * 3 * maximum))
            rgb.append(Data(repeating: 37, count: 16 * 16 * 3 * p))
            rgb.append(Data(repeating: 255, count: 16 * 16 * 3 * (maximum + 1)))
            rgb.append(Data(repeating: 36, count: 16 * 16 * 3 * p))
            let film = try ShotFilm(rgb: rgb, width: 16, height: 16, fps: fps)
            let map = try await ShotReaders.read(film, workers: 4, chunk: 3)
            XCTAssertEqual(map.cuts, [2 * p + maximum, 2 * p + 2 * maximum + 1])
            XCTAssertEqual(map.blocked, Array(p..<(p + maximum)))
            let options = try map.propose(length: fps, roles: [.detail])
            XCTAssertTrue(options.allSatisfy { $0.end <= p || $0.start >= p + maximum })
        }
    }

    func testSmallBackgroundStepWithSubjectRelocationVersusMotionAlone() async throws {
        func frame(gray: UInt8, top: Bool) -> Data {
            let mark = Data(repeating: 228, count: 3 * 16)
            let field = Data(repeating: gray, count: 3 * 16 * 15)
            return top ? mark + field : field + mark
        }
        // The subject jumps between distant areas, with and without a
        // concurrent low-contrast change across the rest of the frame.
        for (tone, expected) in [(UInt8(105), [Int]()), (108, [20])] {
            var rgb = Data()
            for _ in 0..<20 { rgb.append(frame(gray: 105, top: true)) }
            for _ in 0..<20 { rgb.append(frame(gray: tone, top: false)) }
            let map = try await ShotReaders.read(ShotFilm(rgb: rgb, width: 16, height: 16, fps: 20), workers: 2)
            XCTAssertEqual(map.cuts, expected)
        }
        let drift = try await ShotReaders.read(film([105,109,106,110,106]), workers: 2)
        XCTAssertTrue(drift.cuts.isEmpty)
    }

    func testNestedPulsesAreBlockedExactlyOnceInSourceOrder() async throws {
        var rgb = Data()
        for (gray, n) in [(20,12),(190,3),(50,3),(190,3),(20,12)] {
            rgb.append(Data(repeating: UInt8(gray), count: n * 16 * 16 * 3))
        }
        let film = try ShotFilm(rgb: rgb, width: 16, height: 16, fps: 60)
        let map = try await ShotReaders.read(film, workers: 4, chunk: 2)
        XCTAssertEqual(map.cuts, [])
        XCTAssertEqual(map.blocked, Array(12..<21))
        let ids = try map.propose(length: 12, roles: [.detail]).map(\.id)
        XCTAssertEqual(ids, [0,21])
    }

    func testFourLogicalCursorsEachStayInTheirOwnSourceInterval() async throws {
        let source = try film([25,128,245,68,184], hold: 219)
        let log = ReadLog()
        _ = try await ShotReaders.read(source, workers: 4, chunk: 16) { await log.append($0) }
        let events = await log.events
        let plan = try ShotReaders.Schedule(film: source, workers: 4, chunk: 16)
        var coverage = plan
        var flat = [Int]()
        for (i, section) in plan.sections.enumerated() {
            let sequence = events.filter { $0.lane == i }
            XCTAssertEqual(sequence.flatMap(\.range), Array(section))
            flat.append(contentsOf: section)
        }
        XCTAssertEqual(plan.sections.count, 4)
        XCTAssertEqual(flat, Array(0..<source.count))
        for event in events.dropLast() { try coverage.accept(event) }
        XCTAssertFalse(coverage.complete)
        try coverage.accept(XCTUnwrap(events.last))
        XCTAssertTrue(coverage.complete)
        XCTAssertThrowsError(try coverage.accept(XCTUnwrap(events.last)))
        var partial = plan
        let first = try XCTUnwrap(events.first)
        try partial.accept(first)
        XCTAssertThrowsError(try partial.accept(first))
        let mismatches = [
            ShotReaders.Progress(source: UUID(), lane: 0, range: 0..<16, completed: 16, total: source.count),
            .init(source: source.id, lane: 4, range: 0..<16, completed: 16, total: source.count),
            .init(source: source.id, lane: 0, range: 0..<16, completed: 16, total: 100),
            .init(source: source.id, lane: 0, range: 1..<17, completed: 16, total: source.count),
            .init(source: source.id, lane: 0, range: 0..<16, completed: 17, total: source.count),
            .init(source: source.id, lane: 0, range: 0..<17, completed: 17, total: source.count)
        ]
        for mismatch in mismatches {
            var clean = plan
            XCTAssertThrowsError(try clean.accept(mismatch))
            XCTAssertEqual(clean.completed, 0)
        }
    }
}
