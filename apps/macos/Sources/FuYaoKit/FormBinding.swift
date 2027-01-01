import AppKit

/// The right to use a form must come from its owner. An AX label, page
/// origin or matching bundle ID alone is never sufficient. No production
/// application is enrolled until its submission behavior has been tested.
@MainActor
struct FormAdapter {
    struct Wait {
        let passiveIDs: Set<String>
        let unobstructed: @MainActor (AXUIElement) -> Bool
    }
    let app: NSRunningApplication
    let read: @MainActor (Actuator.Window) -> FormSnapshot?
    let key: @MainActor (AXUIElement) -> String?
    var wait: Wait? = nil
}

@MainActor
struct BoundForm {
    let adapter: FormAdapter
    let window: Actuator.Window
    let initial: FormSnapshot

    struct Unsupported: LocalizedError {
        var errorDescription: String? {
            L("仅预览。无法排除自动提交，未操作表单。请手动填写或保存。", "Preview only. This form may submit automatically. No action taken. Fill or save it manually.")
        }
    }

    init(_ window: Actuator.Window, _ adapter: FormAdapter?) throws {
        guard let adapter, adapter.app == window.app, !adapter.app.isTerminated,
              window.current(), let state = adapter.read(window), state.usable else { throw Unsupported() }
        self.window = window
        self.adapter = adapter
        initial = state
    }

    func read() -> FormSnapshot? {
        guard !Task.isCancelled, !DesktopSession.unavailable, window.current(),
              let live = adapter.read(window), initial.sameForm(live) else { return nil }
        return live
    }

    func change(_ element: AXUIElement, old: String, to: String) throws -> FormChange {
        guard window.contains(element), !AX.protected(element),
              let key = adapter.key(element), initial.values[key]?.utf8.elementsEqual(old.utf8) == true
        else { throw AX.Failure.changed }
        return FormChange(id: key, from: old, to: to)
    }

    func saveButton(in index: ControlIndex) throws -> (Target, Actuator.Binding) {
        let hits = index.matches("保存草稿")
        guard hits.count <= 1 else { throw AX.Failure.ambiguous("保存草稿", hits.count) }
        guard let hit = hits.first, !index.shot.partial,
              hit.role == "AXButton", hit.actionable, !hit.editable,
              index.shot.refs.indices.contains(hit.raw) else { throw AX.Failure.notFound("保存草稿") }
        let element = index.shot.refs[hit.raw]
        let target = Target(kind: "element", ref: "local-\(hit.raw)", label: hit.label,
                            role: hit.role, appId: window.app.bundleIdentifier)
        guard adapter.key(element) == "save", window.contains(element), !AX.protected(element),
              Scan.actions(element).contains(kAXPressAction),
              var binding = Actuator.Binding(window.app, target: target, verb: "click", ref: element),
              binding.matches(index.shot, raw: hit.raw, typing: false) else { throw AX.Failure.changed }
        return (target, binding)
    }
}

/// A one-step assertion about a particular prefix. It follows the binding
/// through confirmation, pointer motion, focus acquisition and readback.
@MainActor
struct FormFence {
    let form: BoundForm
    let plan: FormTransaction
    let completed: Int
    private let focus: AXUIElement?

    init(_ form: BoundForm, _ plan: FormTransaction, completed: Int) {
        self.form = form
        self.plan = plan
        self.completed = completed
        focus = AX.focused(form.window.pid)
    }

    var saving: Bool { completed == plan.changes.count }

    func sameFocus() -> Bool {
        let live = AX.focused(form.window.pid)
        guard let focus, let live else { return focus == nil && live == nil }
        return CFEqual(focus, live)
    }

    func ready(_ element: AXUIElement) -> Bool {
        guard let state = form.read(), plan.ready(state, completed: completed) else { return false }
        if saving {
            return !plan.saved(state) && form.adapter.key(element) == "save"
                && Scan.actions(element).contains(kAXPressAction)
        }
        return form.adapter.key(element) == plan.changes[completed].id
    }

    func permits(text: String, replacing: Bool) -> Bool {
        guard !saving else { return false }
        let change = plan.changes[completed]
        return (replacing || change.from.isEmpty) && change.to.utf8.elementsEqual(text.utf8)
    }

    func verified() -> Bool {
        let state = form.read()
        return saving ? plan.saved(state) : plan.ready(state, completed: completed + 1)
    }

    func canRestore(_ element: AXUIElement, expected: String) -> Bool {
        guard !saving, let state = form.read(), let key = form.adapter.key(element),
              key == plan.changes[completed].id else { return false }
        return state.values[key]?.utf8.elementsEqual(expected.utf8) == true
    }
}
