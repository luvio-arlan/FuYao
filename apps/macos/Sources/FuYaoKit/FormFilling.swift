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

    func fillForm(_ values: [FieldValue], in window: Actuator.Window, reviewDraft: Bool = false, saving: Bool = false) async throws {
        lastForm = nil
        let form = try BoundForm(window, actuator.formAdapter)
        let index = try await self.index(window)
        guard !index.shot.partial else {
            throw Brain.Refusal(text: L("没有读完整张表单。请先说“显示输入框”，按编号选择。", "The form is incomplete. Say “show fields” to choose by number."))
        }

        // Reject a bad or ambiguous field before changing any of the others.
        let button = saving ? try form.saveButton(in: index) : nil
        var plan: [FieldEdit] = []
        var used = Set<Int>()
        let groups = index.matches(values.map(\.label), fields: true)
        guard saving || !groups.isEmpty, groups.count == values.count else { throw AX.Failure.changed }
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
        try await writeFields(plan, on: form, proposedByModel: false, button: button)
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
        let form = try BoundForm(window, actuator.formAdapter)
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
        try await writeFields(plan, on: form, proposedByModel: true)
    }

    func writeFields(_ plan: [FieldEdit], on form: BoundForm, proposedByModel: Bool,
                     button: (Target, Actuator.Binding)? = nil) async throws {
        let changes = try plan.map { try form.change($0.element, old: $0.old, to: $0.value) }
        guard let transaction = FormTransaction(before: form.initial, changes: changes),
              transaction.ready(form.read(), completed: 0) else { throw AX.Failure.changed }
        let window = form.window
        lastForm = nil
        phase = .working
        var written: [Int: String] = [:]
        // If a later cue is interrupted, never leave a stale undo button.
        defer {
            if !Task.isCancelled {
                for (i, id) in written where !actuator.canRestoreField(id) {
                    edit(id) { step in
                        step.undoable = false
                        step.note = L("核对后内容有变", "Field changed after the edit")
                    }
                    ledger.log("form_changed", ["changed": 1, "total": plan.count, "field": i])
                }
            }
        }
        let check = try await CheckedEdits.run(Array(plan.indices), ready: { i in
            plan[i].matches(plan[i].old, in: window) && button?.1.current() != false
        }, perform: { i in
            let item = plan[i]
            guard transaction.ready(form.read(), completed: i) else { throw AX.Failure.changed }
            guard !item.old.utf8.elementsEqual(item.value.utf8) else { return .unchanged }
            let entry = item.entry
            let target = item.target
            var binding = item.binding
            binding.form = FormFence(form, transaction, completed: i)
            seen(target)
            let id = propose("type", target: target, params: ["text": item.value, "replace": "true"],
                             effect: EffectID.equals([("text:\(entry.raw)", "present")]),
                             title: L("填写「\(entry.label)」", "Fill \(entry.label)"), appId: target.appId,
                             by: proposedByModel ? "model" : "fastpath", observed: binding)
            guard try await settled(id).status == .verified else { return .stopped }
            written[i] = id
            return .verified(id)
        }, matches: { i in plan[i].matches(plan[i].value, in: window) })
        try Task.checkCancellation()
        guard let check, check.changed.isEmpty, transaction.ready(form.read(), completed: plan.count) else {
            throw Brain.Refusal(text: L("表单核对未通过，已停止后续操作。请检查已填内容。", "Form verification failed. Stopped further actions. Check the fields."))
        }
        let ids = check.writes
        if !ids.isEmpty { lastForm = FormReceipt(turn: turn, pid: window.pid, ids: ids) }
        ledger.log("form_checked", ["checked": plan.count, "writes": ids.count])
        guard let (target, original) = button else {
            goalVerified = true
            ledger.log("goal_checked", ["evidence": "fields", "checked": plan.count, "total": plan.count, "outcome": "done"])
            notice = Notice(text: L("已核对 \(plan.count) 项，尚未提交。", "Checked \(plan.count) field\(plan.count == 1 ? "" : "s"). Nothing submitted."))
            ledger.trace("answer_ready", ["outcome": "done"])
            return
        }

        var verified = transaction.saved(form.read())
        if !verified {
            // Resolve on a complete second scan after the fill. The only
            // acceptable button is still the one that passed preflight.
            let fresh = try await index(window)
            let (_, current) = try form.saveButton(in: fresh)
            guard let oldButton = original.element, let newButton = current.element, CFEqual(oldButton, newButton),
                  original.current(), current.current(), transaction.ready(form.read(), completed: plan.count),
                  plan.allSatisfy({ $0.matches($0.value, in: window) }) else { throw AX.Failure.changed }
            var binding = original
            binding.form = FormFence(form, transaction, completed: plan.count)
            phase = .working
            seen(target)
            let id = propose("click", target: target, params: ["origin": "user"],
                             effect: EffectID.equals([("ui:\(window.pid)", "changed")]),
                             title: L("保存草稿", "Save draft"), appId: target.appId, observed: binding)
            verified = try await settled(id).status == .verified
        }
        try Task.checkCancellation()
        let state = form.read()
        let checked = plan.filter { $0.matches($0.value, in: window) }.count
        let complete = verified && original.sameControl() && transaction.saved(state) && checked == plan.count
        let outcome: CompletionOutcome = complete ? .done : (checked > 0 ? .partial : .failed)
        let text = complete ? L("已核对草稿内容，已保存，未提交。", "Draft contents verified. Saved without submitting.")
            : L("已核对 \(checked) 项，草稿保存或提交状态还需检查。", "Verified \(checked) fields. Check the draft and submission status.")
        goalVerified = complete
        ledger.log("goal_checked", ["evidence": "draft", "checked": checked + (state == nil ? 0 : 1) + (complete ? 1 : 0),
                                    "total": plan.count + 2, "outcome": outcome.rawValue])
        answer = Answer(text: text, outcome: outcome, unverified: complete ? 0 : 1)
        ledger.trace("answer_ready", ["outcome": outcome.rawValue])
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
        guard let fence = edits.first?.binding.form, let live = fence.form.read(),
              let restore = fence.plan.reversing(after: live), restore.changes.count == edits.count else { throw AX.Failure.changed }
        phase = .working
        let check = try await CheckedEdits.run(Array(edits.indices), ready: { actuator.canRestoreField(edits[$0].step.id) }, perform: { i in
            let item = edits[i]
            guard let element = item.binding.element, fence.form.adapter.key(element) == restore.changes[i].id,
                  restore.ready(fence.form.read(), completed: i) else { throw AX.Failure.changed }
            lastForm = nil
            guard let id = enqueueUndo(item.step) else { throw AX.Failure.changed }
            return try await settled(id).status == .verified ? .verified(id) : .stopped
        }, matches: { i in
            let binding = edits[i].binding
            guard binding.sameControl(), let e = binding.element, !AX.protected(e),
                  let old = binding.initialValue else { return false }
            return binding.form?.canRestore(e, expected: old) != false
                && (AX.attr(e, kAXValueAttribute) as String?)?.utf8.elementsEqual(old.utf8) == true
        })
        guard let check else { return }
        if !check.changed.isEmpty || !restore.ready(fence.form.read(), completed: edits.count) {
            throw Brain.Refusal(text: L("表单在恢复时发生变化，请检查。", "The form changed during undo. Check the fields."))
        }
        notice = Notice(text: L("已恢复 \(edits.count) 项。", "Restored \(edits.count) field\(edits.count == 1 ? "" : "s")."))
    }
}

@MainActor
struct FieldEdit {
    let entry: ControlIndex.Entry
    let element: AXUIElement
    let old: String
    let value: String
    var binding: Actuator.Binding
    let target: Target

    init(entry: ControlIndex.Entry, element: AXUIElement, old: String, value: String,
         shot: Scan.Shot, window: Actuator.Window) throws {
        let target = Target(kind: "element", ref: "local-\(entry.raw)", label: entry.label, role: entry.role,
                            appId: window.app.bundleIdentifier)
        guard var binding = Actuator.Binding(window.app, target: target, verb: "type", ref: element),
              binding.initialValue?.utf8.elementsEqual(old.utf8) == true, binding.matches(shot, raw: entry.raw, typing: true) else {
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
            AX.frame(element) == entry.rect && (AX.attr(element, kAXValueAttribute) as String?)?.utf8.elementsEqual(expected.utf8) == true
    }
}
