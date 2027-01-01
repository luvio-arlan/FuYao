import Foundation

/// A checked, immutable export plan. A frame index is meaningful only within
/// this source import and version. No file name or screen data is serialized.
struct EditTimeline: Equatable, Encodable, Sendable {
    struct Clip: Equatable, Encodable, Sendable {
        let role: ShotRole
        let start, end, motif: Int
        let locked: Bool
    }
    let source, revision: UUID
    let fps, frames, score: Int
    let clips: [Clip]
}

/// Value semantics allow a proposed change to be computed off the main
/// thread. The owner must still check the version before publishing the copy.
struct EditBoard: Sendable {
    enum Issue: Error { case stale, invalid, locked, noSolution, inconsistent }
    enum Change: Sendable {
        case pin(slot: Int, id: Int)
        case unlock(slot: Int)
        case omit(slot: Int)
        case undo, redo
    }
    struct Draft: Equatable, Sendable {
        let ids: [Int]
        let score: Int
        let locked: [Int:Int]
        /// Whole source shots. Sliding a rejected clip by one frame is not a replacement.
        let omitted: Set<Int>
    }

    private let map: ShotMap
    private let roles: [ShotRole]
    private let length: Int
    private let choices: [ShotChoice]
    private let byID: [Int:Int]
    private var past = [Draft]()
    private var future = [Draft]()
    private(set) var draft: Draft
    private(set) var revision = UUID()
    var source: UUID { map.source }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    init(map: ShotMap, length: Int, roles: [ShotRole]) throws {
        self.map = map
        self.roles = roles
        self.length = length
        choices = try map.propose(length: length, roles: roles)
        byID = Dictionary(uniqueKeysWithValues: choices.enumerated().map { ($0.element.id, $0.offset) })
        guard let selection = try ShotAllocator.choose(choices, slots: roles.count) else { throw Issue.noSolution }
        draft = Draft(ids: selection.ids, score: selection.score, locked: [:], omitted: [])
        _ = try checkedClips(draft)
    }

    func timeline() throws -> EditTimeline {
        EditTimeline(source: source, revision: revision, fps: map.fps, frames: map.frames.count,
                     score: draft.score, clips: try checkedClips(draft))
    }

    /// Reconstruct the half-open source ranges and re-evaluate the raw score.
    /// This check does not reuse the optimizer's indexes or its parent chain.
    private func checkedClips(_ proposal: Draft) throws -> [EditTimeline.Clip] {
        guard roles.count == proposal.ids.count else { throw Issue.inconsistent }
        var clips = [EditTimeline.Clip]()
        var score = 0
        for (slot, id) in proposal.ids.enumerated() {
            guard let index = byID[id] else { throw Issue.inconsistent }
            let shot = choices[index]
            guard id == shot.start, id >= 0, shot.end == id + length, shot.end <= map.frames.count,
                  (0...map.cuts.count).contains(shot.motif),
                  !proposal.omitted.contains(shot.motif),
                  proposal.locked[slot] == nil || proposal.locked[slot] == id,
                  !map.blocked.contains(where: { id <= $0 && $0 < shot.end })
            else { throw Issue.inconsistent }
            let low = shot.motif == 0 ? 0 : map.cuts[shot.motif - 1]
            let high = shot.motif == map.cuts.count ? map.frames.count : map.cuts[shot.motif]
            guard low <= id, shot.end <= high else { throw Issue.inconsistent }
            if let prior = clips.last {
                guard prior.end <= id, prior.motif != shot.motif else { throw Issue.inconsistent }
                score -= abs(Int(map.frames[prior.end - 1].luma) - Int(map.frames[id].luma))
            }
            score += shot.scores[slot]
            clips.append(.init(role: roles[slot], start: id, end: shot.end, motif: shot.motif,
                               locked: proposal.locked[slot] != nil))
        }
        guard score == proposal.score else { throw Issue.inconsistent }
        return clips
    }

    mutating func apply(_ change: Change, at expected: UUID) throws {
        try Task.checkCancellation()
        guard revision == expected else { throw Issue.stale }
        var locked = draft.locked
        var omitted = draft.omitted
        switch change {
        case .undo:
            guard let prior = past.popLast() else { throw Issue.invalid }
            future.append(draft)
            draft = prior
            revision = UUID()
            return
        case .redo:
            guard let next = future.popLast() else { throw Issue.invalid }
            past.append(draft)
            draft = next
            revision = UUID()
            return
        case let .pin(slot, id):
            guard roles.indices.contains(slot), let index = byID[id], !omitted.contains(choices[index].motif)
            else { throw Issue.invalid }
            guard locked[slot] == nil else { throw Issue.locked }
            locked[slot] = id
        case .unlock(let slot):
            guard locked.removeValue(forKey: slot) != nil else { throw Issue.invalid }
        case .omit(let slot):
            guard roles.indices.contains(slot), let index = byID[draft.ids[slot]] else { throw Issue.invalid }
            guard locked[slot] == nil else { throw Issue.locked }
            omitted.insert(choices[index].motif)
        }
        let ids: [Int], score: Int
        if omitted == draft.omitted && locked.allSatisfy({ draft.ids[$0.key] == $0.value }) {
            ids = draft.ids
            score = draft.score
        } else {
            let excluded = Set(choices.lazy.filter { omitted.contains($0.motif) }.map(\.id))
            guard let revised = try ShotAllocator.choose(choices, slots: roles.count, locked: locked,
                                                         excluded: excluded, preserving: draft.ids)
            else { throw Issue.noSolution }
            ids = revised.ids
            score = revised.score
        }
        let next = Draft(ids: ids, score: score, locked: locked, omitted: omitted)
        _ = try checkedClips(next)
        try Task.checkCancellation()
        past.append(draft)
        if past.count > 64 { past.removeFirst() }
        future.removeAll()
        draft = next
        revision = UUID()
    }
}
