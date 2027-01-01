import Foundation

/// E11a. Compare the production allocator with a quadratic dynamic
/// program which checks *every* compatible transition. No decoding or UI.
@main struct Allocations {
    struct Generator {
        var state: UInt64 = 421955
        mutating func next(_ count: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 20) % UInt64(count))
        }
        mutating func batch(_ n: Int, slots: Int) -> [ShotChoice] {
            var output = [ShotChoice]()
            for i in 0..<n {
                let start = i * 2
                let item = ShotChoice(id: i, start: start, end: start + 1 + next(6), motif: next(7),
                                      first: UInt8(next(256)), last: UInt8(next(256)),
                                      scores: (0..<slots).map { _ in next(1000) })
                output.append(item)
                output.swapAt(i, next(i+1))
            }
            return output
        }
    }

    static func reference(_ choices: [ShotChoice], slots: Int) -> ShotSelection? {
        let a = choices.sorted { ($0.start,$0.end,$0.id) < ($1.start,$1.end,$1.id) }
        let n = a.count
        var parent = [Int](repeating: -1, count: n*slots)
        var prev = a.map { $0.scores[0] }
        for slot in 1..<slots {
            var next = [Int](repeating: Int.min, count: n)
            for (i, x) in a.enumerated() {
                var best = Int.min, from = -1
                for j in 0..<i where prev[j] != Int.min {
                    guard a[j].end+1 <= x.start, x.motif != a[j].motif else { continue }
                    let value = prev[j] - abs(Int(a[j].last)-Int(x.first))
                    if value > best { best = value; from = j }
                }
                if from >= 0 {
                    next[i] = best + x.scores[slot]
                    parent[slot*n+i] = from
                }
            }
            prev = next
        }
        guard let score = prev.max(), score != Int.min, var j = prev.firstIndex(of: score) else { return nil }
        var picks = [Int]()
        for s in (0..<slots).reversed() {
            picks.append(a[j].id)
            j = parent[s*n+j]
        }
        return ShotSelection(ids: picks.reversed(), score: score)
    }

    static func main() throws {
        var random = Generator()
        print("candidates,slots,trials,matched,independent_invalid,reference_p50_us,reference_p95_us,optimized_p50_us,optimized_p95_us")
        for count in [32, 128, 512, 1024, 4096] {
            let slots = 8, reps = 21
            var timings: [[UInt64]] = [[],[]], invalid = 0
            for i in 0...reps {
                let batch = random.batch(count, slots: slots)
                var results: [ShotSelection?] = [nil, nil]
                for m in [i%2, 1-i%2] {
                    let start = DispatchTime.now().uptimeNanoseconds
                    if m == 0 { results[m] = reference(batch, slots: slots) }
                    else { results[m] = try ShotAllocator.choose(batch, slots: slots, gap: 1) }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    if i > 0 { timings[m].append(elapsed) }
                }
                precondition(results[0] != nil && results[0] == results[1], "mismatched cut")
                let own = (0..<slots).map { k in batch.max { $0.scores[k] < $1.scores[k] }! }
                if i > 0, zip(own, own.dropFirst()).contains(where: { pair in
                    pair.0.end+1 > pair.1.start || pair.0.motif == pair.1.motif
                }) { invalid += 1 }
            }
            let quantiles = timings.flatMap { values -> [String] in
                let sorted = values.sorted()
                return [sorted[reps/2], sorted[Int(ceil(0.95 * Double(reps)))-1]].map { String(Double($0)/1000) }
            }
            print(([count, slots, reps, reps, invalid].map(String.init) + quantiles).joined(separator: ","))
        }
    }
}
