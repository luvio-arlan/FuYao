import Foundation

/// Single owner of the current edit. No pixel work or optimization runs on
/// the UI actor. The owner serializes short state changes and final publication.
@MainActor final class EditSession {
    struct Export: Sendable {
        fileprivate let id: UUID
        let timeline: EditTimeline
    }

    private var epoch = UUID()
    private var work: Task<EditBoard, Error>?
    private var reservation: UUID?
    private var board: EditBoard?
    private(set) var timeline: EditTimeline?
    var busy: Bool { work != nil || reservation != nil }
    var canUndo: Bool { board?.canUndo ?? false }
    var canRedo: Bool { board?.canRedo ?? false }

    /// Retain the last committed version. Revoke pending writes even if an
    /// encoder or a platform operation does not honor cancellation promptly.
    func stop() {
        epoch = UUID()
        reservation = nil
        work?.cancel()
        work = nil
    }

    func prepare(_ film: ShotFilm, length: Int,
                 roles: [ShotRole] = [.opening, .action, .detail, .action, .detail, .closing],
                 workers: Int = 4,
                 progress: @escaping @MainActor @Sendable (ShotReaders.Progress) async -> Void = { _ in })
        async throws -> EditTimeline {
        try Task.checkCancellation()
        stop()
        // Never allow the previous film's timecodes to be applied to a new import.
        board = nil
        timeline = nil
        let token = epoch
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let owner = self
            let map = try await ShotReaders.read(film, workers: workers) { event in
                guard let owner else { throw CancellationError() }
                try await owner.receive(event, token: token, progress: progress)
            }
            return try EditBoard(map: map, length: length, roles: roles)
        }
        return try await publish(task, token: token)
    }

    private func receive(_ event: ShotReaders.Progress, token: UUID,
                         progress: @MainActor (ShotReaders.Progress) async -> Void) async throws {
        try Task.checkCancellation()
        guard token == epoch else { throw CancellationError() }
        await progress(event)
        guard token == epoch else { throw CancellationError() }
    }

    func change(_ change: EditBoard.Change, at revision: UUID) async throws -> EditTimeline {
        try Task.checkCancellation()
        guard let board, revision == board.revision else { throw EditBoard.Issue.stale }
        stop()
        let token = epoch
        let task = Task.detached(priority: .userInitiated) {
            var next = board
            try next.apply(change, at: revision)
            return next
        }
        return try await publish(task, token: token)
    }

    private func publish(_ task: Task<EditBoard, Error>, token: UUID) async throws -> EditTimeline {
        work = task
        defer { if token == epoch { work = nil } }
        let next = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard token == epoch else { throw CancellationError() }
        let result = try next.timeline()
        board = next
        timeline = result
        return result
    }

    func beginExport(at revision: UUID) throws -> Export {
        try Task.checkCancellation()
        guard !busy, let timeline, timeline.revision == revision else { throw EditBoard.Issue.stale }
        let id = UUID()
        reservation = id
        return Export(id: id, timeline: timeline)
    }

    /// The callback must be a single non-suspending publication of a verified
    /// private file. Encoding and read-back belong before this gate.
    func finishExport(_ export: Export, publish: () throws -> Void) throws {
        guard reservation == export.id, timeline == export.timeline else { throw EditBoard.Issue.stale }
        reservation = nil
        try Task.checkCancellation()
        try publish()
    }
}
