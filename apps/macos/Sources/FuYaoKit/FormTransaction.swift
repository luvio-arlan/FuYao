import Foundation

/// Supplied by an explicitly registered adapter, never inferred from captions
/// or model prose. These values are ephemeral and must not enter the ledger.
struct FormSnapshot: Decodable, Sendable {
    var instance: String
    var manual: Bool
    var submitted: Int
    var saves: Int
    var values: [String: String]
    var choices: [String: [String]]
    var saved: [String: String]?

    static func equal(_ lhs: [String: String]?, _ rhs: [String: String]?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.count == rhs.count && lhs.allSatisfy { key, value in
            rhs[key]?.utf8.elementsEqual(value.utf8) == true
        }
    }

    var usable: Bool {
        manual && !instance.isEmpty && submitted >= 0 && (0..<Int.max).contains(saves)
            && (saves == 0 ? saved == nil : saved?.keys == values.keys)
            && (1...24).contains(values.count) && !values.keys.contains("")
            && choices.keys.allSatisfy { values[$0] != nil }
    }

    func sameForm(_ live: FormSnapshot) -> Bool {
        live.usable && instance.utf8.elementsEqual(live.instance.utf8) && submitted == live.submitted
            && values.keys == live.values.keys && choices.keys == live.choices.keys
            && choices.allSatisfy { key, options in
                guard let current = live.choices[key], current.count == options.count else { return false }
                return zip(current, options).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
            }
    }
}

struct FormChange: Decodable, Sendable {
    let id: String
    let from: String
    let to: String
}

/// A prefix of this plan is valid only if all requested and untouched fields
/// still agree. Undo creates its own checks. No action is automatically retried.
struct FormTransaction: Sendable {
    let before: FormSnapshot
    let changes: [FormChange]
    let expected: [String: String]

    init?(before: FormSnapshot?, changes: [FormChange]) {
        self.init(before: before, changes: changes, restoring: false)
    }

    /// A form may initially have no selection. A blank is not an eligible
    /// new choice. Only a verified undo can restore that exact pre-image.
    func reversing(after live: FormSnapshot) -> FormTransaction? {
        guard ready(live, completed: changes.count) || saved(live) else { return nil }
        let undo = changes.reversed().compactMap { change -> FormChange? in
            guard !change.from.utf8.elementsEqual(change.to.utf8) else { return nil }
            return FormChange(id: change.id, from: change.to, to: change.from)
        }
        return FormTransaction(before: live, changes: undo, restoring: true)
    }

    private init?(before: FormSnapshot?, changes: [FormChange], restoring: Bool) {
        guard let before, before.usable, changes.count <= before.values.count else { return nil }
        var seen = Set<String>()
        var values = before.values
        for edit in changes {
            guard seen.insert(edit.id).inserted, values[edit.id]?.utf8.elementsEqual(edit.from.utf8) == true else { return nil }
            if !restoring, let options = before.choices[edit.id] {
                guard options.filter({ $0.utf8.elementsEqual(edit.to.utf8) }).count == 1 else { return nil }
            }
            values[edit.id] = edit.to
        }
        self.before = before
        self.changes = changes
        expected = values
    }

    func ready(_ state: FormSnapshot?, completed: Int) -> Bool {
        guard (0...changes.count).contains(completed), let state, before.sameForm(state),
              before.saves == state.saves, FormSnapshot.equal(before.saved, state.saved) else { return false }
        var prefix = before.values
        for edit in changes.prefix(completed) { prefix[edit.id] = edit.to }
        return FormSnapshot.equal(prefix, state.values)
    }

    /// Separate AX reads and the adapter snapshot must describe the same
    /// allowed prefix. An unreadable AX value can only earn partial credit.
    func acceptsReadback(_ state: FormSnapshot?, values: [String?], allowSave: Bool) -> Bool {
        guard let state, values.count == changes.count else { return false }
        for (edit, value) in zip(changes, values) {
            if let value, state.values[edit.id]?.utf8.elementsEqual(value.utf8) != true { return false }
        }
        if allowSave && saved(state) { return true }
        return (0...changes.count).reversed().contains { ready(state,completed:$0) }
    }

    func saved(_ state: FormSnapshot?) -> Bool {
        guard let state, before.sameForm(state), FormSnapshot.equal(expected, state.values),
              FormSnapshot.equal(expected, state.saved) else { return false }
        let alreadySaved = FormSnapshot.equal(expected, before.saved)
        return state.saves == before.saves + (alreadySaved ? 0 : 1)
    }
}
