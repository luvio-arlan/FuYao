/// Application fields can depend on each other. Both filling and restoring
/// a group must check every target before the first write, recheck both the
/// completed prefix and pending suffix after each await. A failed edit is never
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
            switch try await perform(edit) {
            case .unchanged: break
            case .verified(let id): result.writes.append(id)
            case .stopped: return nil
            }
            for j in 0...i {
                try Task.checkCancellation()
                if !matches(edits[j]) { result.changed.append(j) }
            }
            // Preserve the IDs of verified writes. A separate, explicit undo
            // may still be possible for the fields the user hasn't changed.
            if !result.changed.isEmpty { return result }
            for pending in edits.dropFirst(i + 1) {
                try Task.checkCancellation()
                guard ready(pending) else { throw AX.Failure.changed }
            }
        }
        return result
    }
}
