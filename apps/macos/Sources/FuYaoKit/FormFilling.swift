import AppKit

/// Only action IDs live in the receipt. Old and new values never leave the
/// actuator's in-memory undo history, even when the user asks for a group undo.
struct FormReceipt: Equatable {
    let turn: Int
    let pid: pid_t
    let ids: [String]
}

extension TaskEngine {
    /// The single arrow on a completed form restores all fields together.
    /// Activity can still undo an individual field by its exact ID.
    public var offersFormUndo: Bool {
        guard let group = lastForm, group.turn == turn, !busy else { return false }
        return !group.ids.isEmpty && group.ids.allSatisfy { id in current.contains { $0.id == id && $0.undoable } }
    }

    public func undoForm() {
        guard offersFormUndo else { return }
        submit(L("撤销表单填写", "Undo these fields"))
    }

    func fillForm(_ values: [FieldValue], in window: Actuator.Window, reviewDraft: Bool = false) async throws {
        lastForm = nil
        let index = try await self.index(window)
        guard !index.shot.partial else {
            throw Brain.Refusal(text: L("没有读完整张表单。请先说“显示输入框”，按编号选择。", "The form is incomplete. Say “show fields” to choose by number."))
        }

        // Reject a bad or ambiguous field before changing any of the others.
        var plan: [FieldEdit] = []
        var used = Set<Int>()
        let groups = index.matches(values.map(\.label), fields: true)
        guard !groups.isEmpty, groups.count == values.count else { throw AX.Failure.changed }
        for (value, matches) in zip(values, groups) {
            try Task.checkCancellation()
            guard !AX.sensitiveName(value.label) else { throw AX.Failure.secret }
            guard let entry = matches.first else { throw AX.Failure.notFound(value.label) }
            guard matches.count == 1 else { throw AX.Failure.ambiguous(value.label, matches.count) }
            guard used.insert(entry.raw).inserted else {
                throw Brain.Refusal(text: L("同一个输入框出现了两次，请只保留一个值。", "Two values refer to the same field. Keep one value per field."))
            }
            let e = index.shot.refs[entry.raw]
            guard window.contains(e), !AX.protected(e) else { throw AX.Failure.secret }
            guard let old: String = AX.attr(e, kAXValueAttribute) else { throw AX.Failure.refused }
            plan.append(try FieldEdit(entry: entry, element: e, old: old, value: value.text, shot: index.shot, window: window))
        }

        if reviewDraft {
            guard interaction == .form, (2...4).contains(plan.count) else { throw AX.Failure.refused }
            let words = plan.map { item in
                L("\(item.entry.label)填「\(item.value)」", "\(item.entry.label) with “\(item.value)”")
            }.joined(separator: L("，", ", "))
            let question = L("\(words)，不提交。确认填写吗？", "Fill \(words) without submitting?")
            try await checkSpokenDraft(question)
            try Task.checkCancellation()
            guard !DesktopSession.unavailable, actuator.workingApp == window.app,
                  window.current(), AX.may(window.app.bundleIdentifier),
                  plan.allSatisfy({ $0.matches($0.old, in: window) }) else { throw AX.Failure.changed }
        }
        try await writeFields(plan, in: window, proposedByModel: false)
    }

    struct FieldProposal: Equatable {
        let raw: Int
        let text: String
    }

    /// A model filling a draft can bind only the exact edit boxes it saw.
    /// It cannot pick a file or location by name, nor send a shortcut.
    func fillObservedFields(_ fields: [FieldProposal], shot: Scan.Shot) async throws {
        lastForm = nil
        guard interaction == .form, !textOnly, !fields.isEmpty, !shot.partial,
              let app = actuator.workingApp, let window = Actuator.Window(app), window.matches(shot)
        else { throw AX.Failure.changed }
        let entries = Dictionary(uniqueKeysWithValues: ControlIndex(shot).items.map { ($0.raw,$0) })
        var plan: [FieldEdit] = []
        for field in fields {
            guard let entry = entries[field.raw], entry.editable, !entry.label.isEmpty,
                  shot.refs.indices.contains(field.raw), !field.text.isEmpty else { throw AX.Failure.changed }
            let element = shot.refs[field.raw]
            guard !plan.contains(where: { CFEqual(element, $0.element) }),
                  !AX.protected(element), let old: String = AX.attr(element, kAXValueAttribute) else { throw AX.Failure.refused }
            plan.append(try FieldEdit(entry: entry, element: element, old: old, value: field.text, shot: shot, window: window))
        }
        try await writeFields(plan, in: window, proposedByModel: true)
    }

    private func writeFields(_ plan: [FieldEdit], in window: Actuator.Window, proposedByModel: Bool) async throws {
        phase = .working
        var written: [Int: String] = [:]
        let check = try await CheckedEdits.run(plan, ready: { $0.matches($0.old, in: window) }, perform: { item in
            guard item.old != item.value else { return .unchanged }
            let entry = item.entry
            let target = item.target
            seen(target)
            let id = propose("type", target: target, params: ["text": item.value, "replace": "true"],
                             effect: EffectID.equals([("text:\(entry.raw)", "present")]),
                             title: L("填写「\(entry.label)」", "Fill \(entry.label)"), appId: target.appId,
                             by: proposedByModel ? "model" : "fastpath", observed: item.binding)
            guard try await settled(id).status == .verified else { return .stopped }
            written[entry.raw] = id
            return .verified(id)
        }, matches: { $0.matches($0.value, in: window) })
        guard let check else { return }
        let invalid = check.changed.map { plan[$0] }
        if !invalid.isEmpty {
            for item in invalid {
                if let id = written[item.entry.raw] {
                    edit(id) { step in
                        step.undoable = false
                        step.note = L("核对后内容有变", "Field changed after the edit")
                    }
                }
            }
            ledger.log("form_changed", ["changed": invalid.count, "total": plan.count])
            throw Brain.Refusal(text: L("有 \(invalid.count) 项发生变化，请检查表单。", "\(invalid.count) field\(invalid.count == 1 ? "" : "s") changed. Please check the form."))
        }
        let ids = check.writes
        if !ids.isEmpty { lastForm = FormReceipt(turn: turn, pid: window.pid, ids: ids) }
        ledger.log("form_checked", ["checked": plan.count, "writes": ids.count])
        notice = Notice(text: L("已核对 \(plan.count) 项，尚未提交。", "Checked \(plan.count) field\(plan.count == 1 ? "" : "s"). Nothing submitted."))
    }

    func undoFields() async throws {
        guard let group = lastForm, !group.ids.isEmpty else {
            throw Brain.Refusal(text: L("没有可以撤销的表单填写。", "There’s no form fill to undo."))
        }
        guard actuator.workingApp?.processIdentifier == group.pid else { throw AX.Failure.changed }
        let edits = try group.ids.reversed().map { id -> (step: Step, binding: Actuator.Binding) in
            guard let step = steps.first(where: { $0.id == id && $0.undoable && $0.status == .verified }),
                  case let .text(binding) = actuator.before[id] else { throw AX.Failure.changed }
            return (step, binding)
        }
        phase = .working
        let check = try await CheckedEdits.run(edits, ready: { actuator.canRestoreField($0.step.id) }, perform: { item in
            lastForm = nil
            guard let id = enqueueUndo(item.step) else { throw AX.Failure.changed }
            return try await settled(id).status == .verified ? .verified(id) : .stopped
        }, matches: { item in
            let binding = item.binding
            guard binding.sameControl(), let e = binding.element, !AX.protected(e),
                  let old = binding.initialValue else { return false }
            return AX.attr(e, kAXValueAttribute) as String? == old
        })
        guard let check else { return }
        if !check.changed.isEmpty {
            throw Brain.Refusal(text: L("表单在恢复时发生变化，请检查。", "The form changed during undo. Check the fields."))
        }
        notice = Notice(text: L("已恢复 \(edits.count) 项。", "Restored \(edits.count) field\(edits.count == 1 ? "" : "s")."))
    }
}

@MainActor
private struct FieldEdit {
    let entry: ControlIndex.Entry
    let element: AXUIElement
    let old: String
    let value: String
    let binding: Actuator.Binding
    let target: Target

    init(entry: ControlIndex.Entry, element: AXUIElement, old: String, value: String,
         shot: Scan.Shot, window: Actuator.Window) throws {
        let target = Target(kind: "element", ref: "local-\(entry.raw)", label: entry.label, role: entry.role,
                            appId: window.app.bundleIdentifier)
        guard var binding = Actuator.Binding(window.app, target: target, verb: "type", ref: element),
              binding.initialValue == old, binding.matches(shot, raw: entry.raw, typing: true) else {
            throw AX.Failure.changed
        }
        self.entry = entry
        self.element = element
        self.old = old
        self.value = value
        self.target = target
        self.binding = binding
    }

    func matches(_ expected: String, in window: Actuator.Window) -> Bool {
        binding.sameControl() && binding.window.identity == window.identity && !AX.protected(element) &&
            AX.frame(element) == entry.rect && AX.attr(element, kAXValueAttribute) as String? == expected
    }
}
