import Foundation

/// A reader can propose a source range, never move a system cursor. All
/// intervals in a batch use the same source clock and are half-open.
struct ShotChoice: Equatable, Sendable, Codable {
    let id, start, end: Int
    let motif: Int
    let first, last: UInt8
    let scores: [Int]
}

struct ShotSelection: Equatable, Sendable, Codable {
    let ids: [Int]
    let score: Int
}

/// Find the highest-scoring chronological cut. Adjacent clips must have
/// different motif keys. Changing luminance costs continuity * |out-in|.
/// A complete cut or no proposal at all, independent of worker finish order.
enum ShotAllocator {
    enum Issue: Error { case invalidBatch, staleChoice }

    private struct Rank {
        var value: Int
        let index, motif: Int

        func beats(_ other: Self?) -> Bool {
            guard let other else { return true }
            return value > other.value || (value == other.value && index < other.index)
        }
    }

    /// One motif can be forbidden per query. Keeping the best two entries
    /// with DISTINCT keys is sufficient, including after merging prefixes.
    private struct Leaders {
        var first, second: Rank?

        mutating func add(_ entry: Rank) {
            if entry.beats(first) {
                if entry.motif != first?.motif { second = first }
                first = entry
            } else if entry.motif != first?.motif && entry.beats(second) {
                second = entry
            }
        }

        func excluding(_ motif: Int) -> Rank? {
            first?.motif == motif ? second : first
        }
    }

    /// Fenwick prefix maxima, one entry per 8-bit exit level.
    private struct Levels {
        private var tree = Array(repeating: Leaders(), count: 257)

        mutating func insert(_ entry: Rank, at level: Int) {
            var i = level + 1
            while i < tree.count {
                tree[i].add(entry)
                i += i & -i
            }
        }

        func best(through level: Int, excluding motif: Int, shift: Int) -> Rank? {
            var result: Rank?
            var i = level + 1
            while i > 0 {
                if let rank = tree[i].excluding(motif), rank.beats(result) { result = rank }
                i -= i & -i
            }
            result?.value += shift
            return result
        }
    }

    static func choose(_ choices: [ShotChoice], slots: Int, gap: Int = 0, continuity: Int = 1,
                       locked: [Int:Int] = [:], excluded: Set<Int> = [], preserving: [Int]? = nil,
                       indexed: Bool = false) throws -> ShotSelection? {
        try Task.checkCancellation()
        guard choices.count <= 65_536, (1...32).contains(slots), (0...2_000_000_000).contains(gap),
              (0...4096).contains(continuity) else { throw Issue.invalidBatch }
        var ids = Set<Int>()
        for (i, c) in choices.enumerated() {
            if i.isMultiple(of: 256) { try Task.checkCancellation() }
            guard c.id >= 0, ids.insert(c.id).inserted, c.start >= 0, c.end > c.start, c.end <= 2_000_000_000,
                  c.scores.count == slots, c.scores.allSatisfy({ (-1_000_000...1_000_000).contains($0) })
            else { throw Issue.invalidBatch }
        }
        guard excluded.isSubset(of: ids), locked.allSatisfy({
            (0..<slots).contains($0.key) && ids.contains($0.value) && !excluded.contains($0.value)
        }) else { throw Issue.staleChoice }
        if let preserving {
            guard preserving.count == slots, Set(preserving).count == slots, preserving.allSatisfy(ids.contains)
            else { throw Issue.staleChoice }
        }
        // Retain as many positions as possible, then maximize the original
        // score. One more retained position dominates the full score spread.
        // At K <= 32 the weighted total fits comfortably in a 64-bit Int.
        let bonus = slots * 2_000_000 + (slots - 1) * continuity * 255 + 1
        func utility(_ x: ShotChoice, _ slot: Int) -> Int {
            x.scores[slot] + (preserving?[slot] == x.id ? bonus : 0)
        }

        let sorted = choices.filter { !excluded.contains($0.id) }.sorted {
            ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id)
        }
        let n = sorted.count
        guard n >= slots else { return nil }
        // Below the measured crossover the small linear scan is cheaper
        // than building both indexes. Both paths obey the same tie order.
        let small = n <= 128 && !indexed
        let endings = small ? [] : sorted.indices.sorted { a, b in
            let x = sorted[a].end, y = sorted[b].end
            return x < y || (x == y && a < b)
        }
        var parent = Array(repeating: Int32(-1), count: slots*n)
        var previous = [Int?](repeating: nil, count: n)
        for slot in 0..<slots {
            var low = Levels(), high = Levels(), cursor = 0
            var current = [Int?](repeating: nil, count: n)
            let required = locked[slot]
            for (i, x) in sorted.enumerated() {
                if i.isMultiple(of: 128) { try Task.checkCancellation() }
                guard required == nil || required == x.id else { continue }
                if slot == 0 { current[i] = utility(x, 0); continue }
                if small {
                    var best = Int.min, from = -1
                    for j in 0..<i {
                        guard let value = previous[j], sorted[j].end + gap <= x.start,
                              sorted[j].motif != x.motif else { continue }
                        let score = value - continuity * abs(Int(sorted[j].last) - Int(x.first))
                        if score > best { best = score; from = j }
                    }
                    if from >= 0 {
                        current[i] = best + utility(x, slot)
                        parent[slot*n+i] = Int32(from)
                    }
                    continue
                }
                // A prior shot becomes eligible exactly once per pass. Exit
                // times can be out of order for variable-length intervals.
                while cursor < n && sorted[endings[cursor]].end + gap <= x.start {
                    let j = endings[cursor]
                    cursor += 1
                    if cursor.isMultiple(of: 128) { try Task.checkCancellation() }
                    guard let value = previous[j] else { continue }
                    let last = Int(sorted[j].last), key = sorted[j].motif
                    low.insert(Rank(value: value + continuity*last, index: j, motif: key), at: last)
                    high.insert(Rank(value: value - continuity*last, index: j, motif: key), at: 255-last)
                }
                let first = Int(x.first)
                var prior = low.best(through: first, excluding: x.motif, shift: -continuity*first)
                if let brighter = high.best(through: 255-first, excluding: x.motif, shift: continuity*first),
                   brighter.beats(prior) { prior = brighter }
                if let prior {
                    current[i] = prior.value + utility(x, slot)
                    parent[slot*n+i] = Int32(prior.index)
                }
            }
            previous = current
        }
        try Task.checkCancellation()
        var best: Rank?
        for (i, entry) in previous.enumerated() {
            guard let entry else { continue }
            let rank = Rank(value: entry, index: i, motif: sorted[i].motif)
            if rank.beats(best) { best = rank }
        }
        guard let best else { return nil }
        var picks: [Int] = []
        var index = best.index
        for slot in (0..<slots).reversed() {
            picks.append(sorted[index].id)
            index = Int(parent[slot*n+index])
        }
        picks.reverse()
        let kept = picks.indices.filter { preserving?[$0] == picks[$0] }.count
        return ShotSelection(ids: picks, score: best.value - kept * bonus)
    }
}
