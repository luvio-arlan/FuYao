/// Application fields can depend on each other. Both filling and restoring
/// a group must check every target before the first write, recheck the next
/// one after each await, and verify the final group. A failed edit is never
/// retried here. External applications don't provide atomic rollback.
@MainActor
enum CheckedEdits {
    enum Outcome {
        case unchanged
        case verified(String)
        case stopped
    }

    struct Check {
        var writes: [String] = []
        var changed: [Int] = []
    }

    static func run<Edit>(
        _ edits: [Edit],
        ready: (Edit) -> Bool,
        perform: @MainActor (Edit) async throws -> Outcome,
        matches: (Edit) -> Bool
    ) async throws -> Check? {
        for edit in edits {
            try Task.checkCancellation()
            guard ready(edit) else { throw AX.Failure.changed }
        }
        var result = Check()
        for (i, edit) in edits.enumerated() {
            try Task.checkCancellation()
            if i > 0, !ready(edit) { throw AX.Failure.changed }
            switch try await perform(edit) {
            case .unchanged: break
            case .verified(let id): result.writes.append(id)
            case .stopped: return nil
            }
        }
        for (i, edit) in edits.enumerated() {
            try Task.checkCancellation()
            if !matches(edit) { result.changed.append(i) }
        }
        return result
    }
}
