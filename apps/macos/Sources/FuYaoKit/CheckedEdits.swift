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

/// One accepted or possibly accepted write exhausts the plan. Slow
/// readback never authorizes a different way of issuing the same input.
enum FieldWrite {
    enum Method { case insertion, value }
    enum Reply: CaseIterable { case accepted, pending, unsupported, denied }
    enum Decision: Equatable { case observe(Method), pending, stop, keys }

    static func choose(replace: Bool, wholeKnown: Bool, guarded: Bool,
                       write: (Method) throws -> Reply) rethrows -> Decision {
        var method: Method = replace ? .value : .insertion
        while true {
            switch try write(method) {
            case .accepted: return .observe(method)
            case .pending: return .pending
            case .denied: return .stop
            case .unsupported:
                guard !guarded else { return .stop }
                guard method == .insertion, wholeKnown else { return .keys }
                method = .value
            }
        }
    }
}

enum EditEvidence {
    /// Without an AX selection we still require one byte-exact insertion.
    /// For an insertion at i, i bytes must match on the left and n-i on
    /// the right. The remaining candidates form one interval. Searching
    /// that interval handles overlap, repeated text and combining scalars.
    static func inserted(_ text: String, into old: String, result: String) -> Bool {
        let original = old.utf8, current = result.utf8, extra = text.utf8
        guard !extra.isEmpty, current.count - original.count == extra.count else { return false }
        let last = common(original, current)
        let first = original.count - common(original.reversed(), current.reversed())
        guard first <= last else { return false }
        return current.prefix(last + extra.count).dropFirst(first).firstRange(of: extra) != nil
    }

    private static func common<A: Sequence, B: Sequence>(_ a: A, _ b: B) -> Int
        where A.Element == UInt8, B.Element == UInt8 {
        var count = 0
        for (lhs, rhs) in zip(a, b) {
            guard lhs == rhs else { break }
            count += 1
        }
        return count
    }
}
