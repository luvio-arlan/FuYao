import XCTest
@testable import FuYaoKit

final class ShotAllocatorTests: XCTestCase {
    private func c(_ id: Int, _ start: Int, _ end: Int, _ motif: Int, _ first: UInt8, _ last: UInt8, _ scores: [Int]) -> ShotChoice {
        ShotChoice(id: id, start: start, end: end, motif: motif, first: first, last: last, scores: scores)
    }

    func testIndependentAndGreedyReadersCanBothLoseTheEnding() throws {
        let shots = [
            c(0, 0, 4, 0, 85, 91, [99,61,34]),
            c(1, 1, 5, 0, 96, 84, [68,94,43]),
            c(2, 4, 8, 1, 112, 102, [46,90,77]),
            c(3, 5, 9, 2, 201, 195, [49,93,71]),
            c(4, 8, 12, 0, 111, 102, [34,31,98])
        ]
        XCTAssertEqual(try ShotAllocator.choose(shots, slots: 3), ShotSelection(ids: [0,2,4], score: 257))
        XCTAssertNil(try ShotAllocator.choose(shots, slots: 3, gap: 1))
        XCTAssertNil(try ShotAllocator.choose(shots, slots: 3, locked: [1:3]))
        XCTAssertNil(try ShotAllocator.choose(shots, slots: 3, excluded: [2]))
    }

    func testTheRunnerUpMustBeFromAnotherMotif() throws {
        let candidates = [
            c(10, 0, 2, 1, 252, 252, [400,0]),
            c(12, 0, 2, 1, 252, 252, [399,0]),
            c(13, 0, 2, 2, 252, 252, [50,0]),
            c(16, 0, 2, 3, 252, 0, [99,0]),
            c(22, 2, 4, 1, 255, 0, [0,600])
        ]
        XCTAssertEqual(try ShotAllocator.choose(candidates, slots: 2), .init(ids: [13,22], score: 647))
        XCTAssertEqual(try ShotAllocator.choose(candidates, slots: 2, continuity: 0), .init(ids: [16,22], score: 699))
        XCTAssertEqual(try ShotAllocator.choose(candidates, slots: 2, locked: [0:16]), .init(ids: [16,22], score: 444))
    }

    func testEmptyInvalidAndUntrustedProposals() throws {
        let a = c(1, 0, 2, 1, 20, 1, [8])
        XCTAssertNil(try ShotAllocator.choose([], slots: 1))
        XCTAssertThrowsError(try ShotAllocator.choose([a,a], slots: 1))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 0))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 2))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 1, gap: Int.max))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 1, continuity: -1))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 1, locked: [0:9]))
        XCTAssertThrowsError(try ShotAllocator.choose([a], slots: 1, locked: [0:1], excluded: [1]))
        for x in [c(0, 0, 0, 1, 0, 0, [1]), c(0, -1, 2, 1, 0, 0, [1]), c(0, 0, 1, 1, 0, 0, [Int.max])] {
            XCTAssertThrowsError(try ShotAllocator.choose([x], slots: 1))
        }
    }

    func testChangingJustTheEndingPreservesTheOpeningIfPossible() throws {
        let shots = [
            c(0, 0, 5, 0, 100,100, [100,0]), c(1, 5, 10, 1, 100,220, [100,0]),
            c(2, 10, 15, 2, 100,100, [0,120]), c(3, 15, 20, 3, 220,220, [0,90])
        ]
        let before = try XCTUnwrap(ShotAllocator.choose(shots, slots: 2))
        XCTAssertEqual(before.ids, [0,2])
        let recomputed = try ShotAllocator.choose(shots, slots: 2, locked: [1:3])
        XCTAssertEqual(recomputed, ShotSelection(ids: [1,3], score: 190))
        let revised = try ShotAllocator.choose(shots, slots: 2, locked: [1:3], preserving: before.ids)
        XCTAssertEqual(revised, ShotSelection(ids: [0,3], score: 70))
        let conflict = try ShotAllocator.choose(shots, slots: 2, locked: [1:3], excluded: [0], preserving: before.ids)
        XCTAssertEqual(conflict, recomputed)
        for invalid in [[1,1],[0,99],[1,2,3],[]] {
            XCTAssertThrowsError(try ShotAllocator.choose(shots, slots: 2, preserving: invalid))
        }
    }

    func testRetainedSlotsTakePriorityAtTheAllowedScoreLimits() throws {
        var shots = [ShotChoice]()
        for i in 0..<64 {
            let low = i.isMultiple(of: 2)
            let score = low ? -1_000_000 : 1_000_000
            shots.append(c(i, i, i+1, i, 0, low ? 255 : 0, Array(repeating: score, count: 32)))
        }
        let previous = Array(stride(from: 0, to: 64, by: 2))
        for indexed in [true, false] {
            let result = try ShotAllocator.choose(shots, slots: 32, continuity: 4096, locked: [31:63],
                                                  preserving: previous, indexed: indexed)
            XCTAssertEqual(result?.ids, Array(previous.prefix(31)) + [63])
            XCTAssertEqual(result?.score, -30_000_000 - 31 * 4096 * 255)
        }
    }

    func testRandomAssignmentsAgainstIndependentEnumeration() throws {
        var state: UInt64 = 15072
        func next(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 20) % UInt64(limit))
        }
        for i in 0..<2400 {
            let n = next(9)+1, slots = next(4)+1, gap = next(3), weight = next(7)
            var shots: [ShotChoice] = []
            for j in 0..<n {
                let start = next(12), end = start + next(4)+1
                shots.append(c(j, start, end, next(3), UInt8(next(256)), UInt8(next(256)),
                               (0..<slots).map { _ in next(i % 9 == 0 ? 1 : 120) - 40 }))
            }
            let locked = i%5 == 0 ? [next(slots):next(n)] : [:]
            let excluded: Set<Int> = i%5 == 1 ? [next(n)] : []
            let expected = enumerate(shots, slots, gap, weight, locked, excluded)
            let found = try ShotAllocator.choose(shots.reversed(), slots: slots, gap: gap, continuity: weight,
                                                 locked: locked, excluded: excluded)
            XCTAssertEqual(found, expected, "trial \(i)")
            let tree = try ShotAllocator.choose(shots, slots: slots, gap: gap, continuity: weight,
                                                locked: locked, excluded: excluded, indexed: true)
            XCTAssertEqual(tree, expected, "indexed trial \(i)")
            if n >= slots {
                let offset = i % n
                let previous = (0..<slots).map { ($0 + offset) % n }
                let stable = enumerate(shots, slots, gap, weight, locked, excluded, previous)
                for indexed in [false, true] {
                    let result = try ShotAllocator.choose(shots, slots: slots, gap: gap, continuity: weight,
                                                          locked: locked, excluded: excluded,
                                                          preserving: previous, indexed: indexed)
                    XCTAssertEqual(result, stable, "preserving trial \(i)")
                }
            }
        }
    }

    /// Independent exhaustive oracle. For tied scores, compare the last
    /// choice first, then the preceding choices, all in source order.
    private func enumerate(_ candidates: [ShotChoice], _ slots: Int, _ gap: Int, _ weight: Int,
                           _ locked: [Int:Int], _ excluded: Set<Int>, _ previous: [Int]? = nil) -> ShotSelection? {
        let choices = candidates.sorted { ($0.start,$0.end,$0.id) < ($1.start,$1.end,$1.id) }
        var best: (kept: Int, score: Int, path: [Int])?
        func visit(_ path: [Int], _ value: Int) {
            if path.count == slots {
                let kept = path.indices.filter { choices[path[$0]].id == previous?[$0] }.count
                if let old = best {
                    if kept < old.kept { return }
                    if kept == old.kept, value < old.score || (old.score == value &&
                        !path.reversed().lexicographicallyPrecedes(old.path.reversed())) { return }
                }
                best = (kept, value, path)
                return
            }
            for (index, x) in choices.enumerated() where !excluded.contains(x.id) {
                if let selected = locked[path.count], selected != x.id { continue }
                var score = value + x.scores[path.count]
                if let last = path.last {
                    let y = choices[last]
                    guard y.end+gap <= x.start, x.motif != y.motif else { continue }
                    score -= weight * abs(Int(x.first)-Int(y.last))
                }
                visit(path+[index], score)
            }
        }
        visit([], 0)
        return best.map { ShotSelection(ids: $0.path.map { choices[$0].id }, score: $0.score) }
    }
}
