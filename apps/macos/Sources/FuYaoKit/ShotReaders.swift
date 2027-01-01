import Foundation

/// All readers borrow the same immutable proxy. There is one collector and a
/// bounded number of tasks in flight, even when every frame is a separate job.
enum ShotReaders {
    enum Issue: Error { case invalidBudget, invalidRequest, invalidReceipt }

    struct Progress: Sendable, Codable {
        let source: UUID
        let lane: Int
        let range: Range<Int>
        let completed, total: Int
    }

    /// A cursor owns a disjoint source interval. Receipts may interleave
    /// across cursors, but each one must advance its own frontier exactly.
    struct Schedule: Sendable {
        let source: UUID
        let total, chunk: Int
        let sections: [Range<Int>]
        private(set) var positions: [Int]
        private(set) var completed = 0
        var complete: Bool { completed == total }

        init(film: ShotFilm, workers: Int, chunk: Int) throws {
            guard (1...16).contains(workers), (1...256).contains(chunk) else { throw Issue.invalidBudget }
            source = film.id
            total = film.count
            self.chunk = chunk
            let batches = (film.count + chunk - 1) / chunk
            let lanes = min(workers, batches)
            sections = (0..<lanes).map { i in
                let a = i * batches / lanes * chunk
                let b = (i + 1) * batches / lanes * chunk
                return a..<min(b, film.count)
            }
            positions = sections.map(\.lowerBound)
        }

        func next(_ lane: Int) -> Range<Int>? {
            guard sections.indices.contains(lane) else { return nil }
            let start = positions[lane], limit = sections[lane].upperBound
            return start < limit ? start..<min(limit, start + chunk) : nil
        }

        mutating func accept(_ event: Progress) throws {
            guard event.source == source, event.total == total, next(event.lane) == event.range,
                  event.completed == completed + event.range.count else { throw Issue.invalidReceipt }
            positions[event.lane] = event.range.upperBound
            completed = event.completed
        }
    }

    private struct Batch: Sendable {
        let lane, start: Int
        let frames: [FrameOptics]
    }

    static func read(_ film: ShotFilm, workers: Int, chunk: Int = 16,
                     progress: @Sendable (Progress) async throws -> Void = { _ in }) async throws -> ShotMap {
        try Task.checkCancellation()
        var schedule = try Schedule(film: film, workers: workers, chunk: chunk)
        let batchCount = (film.count + chunk - 1) / chunk
        let frames = try await withThrowingTaskGroup(of: Batch.self) { group in
            var batches = Array(repeating: [FrameOptics](), count: batchCount)
            func start(_ lane: Int) {
                guard let range = schedule.next(lane) else { return }
                group.addTask { Batch(lane: lane, start: range.lowerBound, frames: try film.measure(range)) }
            }
            for lane in schedule.sections.indices { start(lane) }
            while let batch = try await group.next() {
                try Task.checkCancellation()
                let range = batch.start..<(batch.start + batch.frames.count)
                let event = Progress(source: film.id, lane: batch.lane, range: range,
                                     completed: schedule.completed + range.count, total: film.count)
                try schedule.accept(event)
                batches[batch.start / chunk] = batch.frames
                start(batch.lane)
                try await progress(event)
                try Task.checkCancellation()
            }
            guard schedule.complete else { throw Issue.invalidReceipt }
            return batches.flatMap { $0 }
        }
        let map = try ShotMap(film: film, frames: frames)
        try Task.checkCancellation()
        return map
    }
}

enum ShotRole: String, Codable, Sendable {
    case opening, action, detail, closing

    /// Distinct, deterministic preferences for a first assembly. Scores are
    /// relative utilities, not estimated probabilities of a good edit.
    fileprivate func utility(_ v: ShotSignals, position: Int) -> Int {
        switch self {
        case .opening: 3 * v.tone + v.color + v.detail - v.motion - position * 2
        case .action:  4 * v.motion + v.tone + v.color
        case .detail:  4 * v.detail + v.tone + 2 * v.color - v.motion
        case .closing: 3 * v.tone + v.color - 2 * v.motion + position * 2
        }
    }
}

private struct ShotSignals {
    var tone = 0, color = 0, detail = 0, motion = 0, blocked = 0

    mutating func add(_ v: FrameOptics) {
        tone += 128 - abs(Int(v.luma) - 128) + min(64, v.contrast)
        color += v.color
        detail += v.detail
        motion += v.delta
    }
}

struct ShotMap: Equatable, Sendable {
    let source: UUID
    let fps: Int
    let frames: [FrameOptics]
    let cuts, blocked: [Int]

    fileprivate init(film: ShotFilm, frames: [FrameOptics]) throws {
        source = film.id
        fps = film.fps
        self.frames = frames
        (cuts, blocked) = try film.transitions(frames)
    }

    /// One id per possible start. A choice never straddles a detected cut.
    /// Prefix sums keep the cost linear in the number of output scores.
    func propose(length: Int, roles: [ShotRole]) throws -> [ShotChoice] {
        try Task.checkCancellation()
        guard length >= 2, length <= frames.count, (1...32).contains(roles.count) else {
            throw ShotReaders.Issue.invalidRequest
        }
        var sums = [ShotSignals()]
        sums.reserveCapacity(frames.count + 1)
        for (index, value) in frames.enumerated() {
            var next = sums[index]
            next.add(value)
            if next.blocked < blocked.count && blocked[next.blocked] == index { next.blocked += 1 }
            sums.append(next)
        }
        var options = [ShotChoice]()
        var first = 0
        for (motif, limit) in (cuts + [frames.count]).enumerated() {
            defer { first = limit }
            guard limit - first >= length else { continue }
            for i in first...(limit - length) {
                if i.isMultiple(of: 128) { try Task.checkCancellation() }
                let end = i + length
                let before = sums[i], after = sums[end]
                guard before.blocked == after.blocked else { continue }
                // Exclude delta[i] as its previous frame is outside this clip.
                let motion = (after.motion - sums[i + 1].motion) * fps / ((length - 1) * 100)
                let v = ShotSignals(tone: (after.tone - before.tone) / length,
                                    color: (after.color - before.color) / (100 * length),
                                    detail: min(255, (after.detail - before.detail) / (10 * length)),
                                    motion: min(255, motion))
                let t = 255 * i / max(1, frames.count - length)
                options.append(ShotChoice(id: i, start: i, end: end, motif: motif,
                                          first: frames[i].luma, last: frames[end - 1].luma,
                                          scores: roles.map { $0.utility(v, position: t) }))
            }
        }
        try Task.checkCancellation()
        return options
    }
}
