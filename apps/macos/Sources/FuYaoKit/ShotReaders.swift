import Foundation

/// All readers borrow the same immutable proxy. There is one collector and a
/// bounded number of tasks in flight, even when every frame is a separate job.
enum ShotReaders {
    enum Issue: Error { case invalidBudget, invalidRequest }

    struct Progress: Sendable, Codable {
        let source: UUID
        let range: Range<Int>
        let completed, total: Int
    }

    private struct Batch: Sendable {
        let start: Int
        let frames: [FrameOptics]
    }

    static func read(_ film: ShotFilm, workers: Int, chunk: Int = 16,
                     progress: @Sendable (Progress) async throws -> Void = { _ in }) async throws -> ShotMap {
        try Task.checkCancellation()
        guard (1...16).contains(workers), (1...256).contains(chunk) else { throw Issue.invalidBudget }
        let batchCount = (film.count + chunk - 1) / chunk
        let frames = try await withThrowingTaskGroup(of: Batch.self) { group in
            var next = 0
            var completed = 0
            var batches = Array(repeating: [FrameOptics](), count: batchCount)
            func start(_ offset: Int) {
                let range = offset..<min(film.count, offset + chunk)
                group.addTask { Batch(start: offset, frames: try film.measure(range)) }
            }
            while next < film.count && next / chunk < workers {
                start(next)
                next += chunk
            }
            while let batch = try await group.next() {
                try Task.checkCancellation()
                if next < film.count {
                    start(next)
                    next += chunk
                }
                batches[batch.start / chunk] = batch.frames
                completed += batch.frames.count
                let range = batch.start..<(batch.start + batch.frames.count)
                try await progress(.init(source: film.id, range: range, completed: completed, total: film.count))
                try Task.checkCancellation()
            }
            return batches.flatMap { $0 }
        }
        let map = ShotMap(source: film.id, fps: film.fps, frames: frames)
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

    fileprivate init(source: UUID, fps: Int, frames: [FrameOptics]) {
        self.source = source
        self.fps = fps
        self.frames = frames
        (cuts, blocked) = FrameOptics.transitions(frames)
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
